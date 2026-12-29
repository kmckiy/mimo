import AppKit
import AVFoundation
import OSLog
import os

enum MimoError: String, Error, Equatable, LocalizedError {
    case microphone, changedInput = "capture_error", missing = "model_missing", timeout, cancelled
    case emptyCapture = "empty_capture", lowVolume = "low_volume", speechRejected = "speech_rejected"
    case noVerifier = "verifier_unavailable"
    case emptyTranscript = "empty_transcript", unconfirmed = "recovery_unconfirmed", engine = "engine_error"
    var retryableInput: Bool {
        switch self {
        case .emptyCapture, .lowVolume, .speechRejected, .emptyTranscript, .unconfirmed, .noVerifier: return true
        default: return false
        }
    }
    var errorDescription: String? {
        switch self {
        case .microphone: return "Проверьте доступ к микрофону"
        case .changedInput: return "Микрофон недоступен. Выберите вход в macOS."
        case .emptyCapture: return "Микрофон не успел получить звук. Повторите фразу."
        case .lowVolume: return "Слишком тихо. Повторите фразу чуть громче."
        case .speechRejected: return "Не удалось отличить речь от шума. Повторите фразу."
        case .emptyTranscript: return "Модель не распознала слова. Повторите фразу."
        case .unconfirmed: return "Не удалось подтвердить фразу. Повторите её."
        case .noVerifier: return "Повторите фразу. Для перепроверки можно скачать Parakeet."
        case .missing: return "Модель недоступна. Выберите модель в меню mimo."
        case .timeout: return "Время распознавания истекло"
        case .cancelled: return "Отменено"
        case .engine: return "Не удалось распознать. Смените модель."
        }
    }
}

#if TESTING
/// Converts file-based test fixtures to the same format as the hardware queue.
final class CaptureBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let converter: AVAudioConverter
    private let output: AVAudioFormat
    private var data = [Float]()
    private var level: Float = 0
    private var failed = false
    init(_ input: AVAudioFormat) throws {
        guard input.sampleRate > 0, input.channelCount > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(PCM.rate), channels: 1, interleaved: false),
              let converter = AVAudioConverter(from:input, to:format) else { throw MimoError.changedInput }
        self.converter = converter
        self.output = format
        data.reserveCapacity(PCM.rate * 20)
    }
    func append(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        let count = Double(buffer.frameLength) * output.sampleRate / buffer.format.sampleRate + 128
        guard let out = AVAudioPCMBuffer(pcmFormat:output,frameCapacity:AVAudioFrameCount(count)) else { return }
        var sent = false
        var error: NSError?
        let status = converter.convert(to: out, error:&error) { _, flag in
            if sent { flag.pointee = .noDataNow; return nil }
            sent = true; flag.pointee = .haveData
            return buffer
        }
        lock.lock(); defer { lock.unlock() }
        guard status != .error, error == nil, let samples = out.floatChannelData?[0] else { failed = true; return }
        let n = min(Int(out.frameLength), PCM.rate * PCM.maxSeconds - data.count)
        guard n > 0 else { return }
        let chunk = UnsafeBufferPointer(start:samples,count:n)
        data.append(contentsOf:chunk)
        level = min(1, sqrt(chunk.reduce(0) { $0 + $1 * $1 } / Float(n)) * 14)
    }
    func snapshot() -> (count:Int, level:Float, error:Bool) {
        lock.lock(); defer { lock.unlock() }
        return (data.count, level, failed)
    }
    func finish() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        let result = data
        data = []; level = 0
        return result
    }
}

#endif

/// No audio, transcripts, device identifiers, user-supplied strings or paths in diagnostics.
private let speechLog = Logger(subsystem:"io.github.kmckiy.mimo", category:"Recognition")

/// A single request owns its primary decoder and both possible recovery children.
/// Only the worker queue waits for inference. No device is opened here.
final class Recognition: @unchecked Sendable {
    enum Pass: String { case primary, retry, verify }

    /// Core ML can spend tens of seconds preparing a model in a new app bundle.
    /// Never leave a short watchdog that interrupts every cold preparation.
    private static let parakeetReady = OSAllocatedUnfairLock(initialState:false)
    static func budget(_ pass:Pass, model:SpeechModel, frames:Int, prepared:Bool) -> TimeInterval {
        switch pass {
        case .primary: return model.budget + 0.9*Double(frames)/Double(PCM.rate)
        case .retry: return 5
        case .verify: return prepared ? 5 : 45
        }
    }

    private let lock = NSLock()
    private var processes = [UUID:Process]()
    private var failure: MimoError?
    private let root: URL
    private let directories:[SpeechModel:URL]
    init(contents: URL = Bundle.main.bundleURL.appendingPathComponent("Contents"),
         models: [SpeechModel:URL]? = nil) {
        root = contents
        // The production controller always supplies a verified snapshot.
        // File-based integration tests can also exercise a full offline bundle.
        directories = models ?? Dictionary(uniqueKeysWithValues:SpeechModel.allCases.map {
            ($0,contents.appendingPathComponent("Resources/Models/" + $0.rawValue))
        })
    }

    #if TESTING
    typealias Decoder = (Pass, [Float], SpeechModel, String) throws -> String
    private var substitute: Decoder?
    convenience init(modelsForTesting:[SpeechModel:URL]? = nil, testDecoder: @escaping Decoder) {
        self.init(models:modelsForTesting)
        substitute = testDecoder
    }
    #endif

    func cancel(_ reason: MimoError = .cancelled) {
        stop(reason, ifRunning:nil)
    }
    private func stop(_ reason:MimoError, ifRunning id:UUID?) {
        lock.lock(); defer { lock.unlock() }
        // A cancelled timer for a completed pass must not kill its successors.
        if let id, processes[id]?.isRunning != true { return }
        if failure == nil { failure = reason }
        for child in processes.values where child.isRunning { child.terminate() }
    }
    private func checkCancellation() throws {
        lock.lock(); defer { lock.unlock() }
        if let failure { throw failure }
    }

    func run(samples:[Float], model:SpeechModel, language:String, textRules:DictationText = DictationText()) throws -> String {
        try checkCancellation()
        let duration = samples.count * 1000 / PCM.rate
        let prepared: PreparedSpeech
        do {
            prepared = try PreparedSpeech.prepare(samples)
        } catch {
            let code = (error as? MimoError ?? .engine).rawValue
            let levels = PreparedSpeech.levels(samples)
            speechLog.notice("input=\(code,privacy:.public) durationMs=\(duration,privacy:.public) rmsDB=\(levels.rmsDB,privacy:.public) peakDB=\(levels.peakDB,privacy:.public)")
            throw error
        }
        let gain = Int((prepared.gain * 100).rounded())
        speechLog.notice("input=ready durationMs=\(duration,privacy:.public) rmsDB=\(prepared.rmsDB,privacy:.public) peakDB=\(prepared.peakDB,privacy:.public) gainPercent=\(gain,privacy:.public)")
        let primary = try decode(.primary, prepared.samples, model, model.language(language))
        let confirmed:String
        if !primary.isEmpty {
            confirmed = primary
        } else if model == .tiny && prepared.isShort {
            // Tiny is a complete standalone model. Never fetch a missing verifier
            // while processing speech, and never deliver an unverified retry.
            guard directories[.parakeet] != nil else { throw MimoError.noVerifier }
            confirmed = try recover(prepared,language:model.language(language))
        } else {
            throw MimoError.emptyTranscript
        }
        try checkCancellation()
        // The dictionary must never turn two conflicting raw results into a match.
        return textRules.apply(confirmed)
    }

    private final class Verification: @unchecked Sendable {
        private let group = DispatchGroup()
        private var value: Result<String,Error>?
        init(_ body:@escaping @Sendable () throws -> String) {
            group.enter()
            DispatchQueue.global(qos:.userInitiated).async { [self] in
                value = Result { try body() }
                group.leave()
            }
        }
        func finish() throws -> String {
            group.wait()
            guard let value else { throw MimoError.engine }
            return try value.get()
        }
    }

    private func recover(_ audio:PreparedSpeech,language:String) throws -> String {
        try checkCancellation()
        var adjusted = audio.retrySamples()
        // At the gain ceiling, move the VAD window by half a 32 ms block
        // instead of running the exact same input again. This is digital silence.
        if adjusted == audio.samples { adjusted.insert(contentsOf:repeatElement(0,count:PCM.rate*16/1000),at:0) }
        let verifier = Verification { [self] in try decode(.verify, audio.samples, .parakeet, "auto") }
        let retry = Result { try decode(.retry, adjusted, .tiny, language) }
        let verification = Result { try verifier.finish() }
        try checkCancellation()
        let a = try retry.get(), b = try verification.get()
        guard RecoveryAgreement.accepts(tiny:a,parakeet:b) else {
            if a.isEmpty && b.isEmpty { throw MimoError.emptyTranscript }
            throw MimoError.unconfirmed
        }
        speechLog.notice("recovery=confirmed")
        return a
    }

    private func decode(_ pass:Pass,_ samples:[Float],_ model:SpeechModel,_ language:String) throws -> String {
        try checkCancellation()
        let started = ProcessInfo.processInfo.systemUptime
        let raw:String
        do {
            #if TESTING
            if let substitute { raw = try substitute(pass,samples,model,language) }
            else { raw = try launch(pass,samples,model,language) }
            #else
            raw = try launch(pass,samples,model,language)
            #endif
            try checkCancellation()
        } catch {
            let code = (error as? MimoError ?? .engine).rawValue
            speechLog.notice("pass=\(pass.rawValue,privacy:.public) model=\(model.rawValue,privacy:.public) result=\(code,privacy:.public)")
            throw error
        }
        let text = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        let code = text.isEmpty ? MimoError.emptyTranscript.rawValue : "ok"
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - started)*1000)
        speechLog.notice("pass=\(pass.rawValue,privacy:.public) model=\(model.rawValue,privacy:.public) result=\(code,privacy:.public) elapsedMs=\(elapsed,privacy:.public)")
        return text
    }

    private func launch(_ pass:Pass,_ samples:[Float],_ model:SpeechModel,_ language:String) throws -> String {
        let p = Process()
        let id = UUID()
        let file = root.appendingPathComponent("Helpers/mimo-" + model.rawValue)
        guard let dir = directories[model],
              FileManager.default.isExecutableFile(atPath:file.path),
              FileManager.default.fileExists(atPath:dir.path) else { throw MimoError.missing }
        p.executableURL = file
        p.arguments = [dir.path, language]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)
        lock.lock()
        if let failure { lock.unlock(); throw failure }
        do { try p.run() } catch { lock.unlock(); throw MimoError.engine }
        processes[id] = p
        lock.unlock()
        let alarm = DispatchWorkItem { [weak self] in self?.stop(.timeout,ifRunning:id) }
        // Bound recovery separately so a stuck fallback cannot delay the queue for minutes.
        let deadline = Self.budget(pass,model:model,frames:samples.count,
                                   prepared:Self.parakeetReady.withLock { $0 })
        DispatchQueue.global().asyncAfter(deadline:.now()+deadline,execute:alarm)
        defer { alarm.cancel() }
        var writeFailed = false
        do { try input.fileHandleForWriting.write(contentsOf:samples.withUnsafeBytes { Data($0) }) }
        catch { writeFailed = true }
        try? input.fileHandleForWriting.close()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        lock.lock(); processes.removeValue(forKey:id); let problem = failure; lock.unlock()
        if let problem { throw problem }
        guard !writeFailed, p.terminationReason == .exit, p.terminationStatus == 0,
              let text = String(data:bytes,encoding:.utf8) else { throw MimoError.engine }
        if model == .parakeet { Self.parakeetReady.withLock { $0 = true } }
        return text
    }
}
