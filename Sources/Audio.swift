import AppKit
import AVFoundation

enum MimoError: Error, Equatable, LocalizedError {
    case microphone, changedInput, silence, missing, timeout, cancelled, engine
    var errorDescription: String? {
        switch self {
        case .microphone: return "Проверьте доступ к микрофону"
        case .changedInput: return "Микрофон недоступен. Выберите вход в macOS."
        case .silence: return "Не удалось расслышать речь"
        case .missing: return "Файлы модели не найдены"
        case .timeout: return "Время распознавания истекло"
        case .cancelled: return "Отменено"
        case .engine: return "Не удалось распознать. Смените модель."
        }
    }
}

/// A new buffer and converter for every take. Text and audio never go to disk.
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

final class Microphone {
    private var engine: AVAudioEngine?
    private var buffer: CaptureBuffer?
    var state: (count:Int, level:Float, error:Bool) { buffer?.snapshot() ?? (0,0,false) }
    var running: Bool { engine?.isRunning == true }
    func start() throws {
        guard engine == nil else { return }
        let e = AVAudioEngine()
        let input = e.inputNode
        let format = input.outputFormat(forBus:0)
        let buffer = try CaptureBuffer(format)
        input.installTap(onBus:0, bufferSize:1024, format:format) { chunk, _ in buffer.append(chunk) }
        e.prepare()
        do { try e.start() }
        catch { input.removeTap(onBus:0); throw MimoError.changedInput }
        self.buffer = buffer
        engine = e
    }
    @discardableResult
    func stop() -> [Float] {
        guard let engine else { return [] }
        engine.inputNode.removeTap(onBus:0)
        engine.stop()
        self.engine = nil
        let samples = buffer?.finish() ?? []
        self.buffer = nil
        return samples
    }
    deinit { stop() }
}

/// Each transcription gets one short-lived signed child process. No shell, paths
/// from the app bundle only. Cancellation drops the result even if the child exits late.
final class Recognition: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var failure: MimoError?
    private let root: URL
    init(contents: URL = Bundle.main.bundleURL.appendingPathComponent("Contents")) { root = contents }
    func cancel(_ reason: MimoError = .cancelled) {
        lock.lock(); defer { lock.unlock() }
        failure = reason
        if let process, process.isRunning { process.terminate() }
    }
    func run(samples: [Float], model: SpeechModel, language: String) throws -> String {
        guard let voiced = PCM.voiced(samples) else { throw MimoError.silence }
        let p = Process()
        let file = root.appendingPathComponent("Helpers/mimo-" + model.rawValue)
        let dir = root.appendingPathComponent("Resources/Models/" + model.rawValue)
        guard FileManager.default.isExecutableFile(atPath:file.path),
              FileManager.default.fileExists(atPath:dir.path) else { throw MimoError.missing }
        p.executableURL = file
        p.arguments = [dir.path, model.language(language)]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        // Prevent a broken pipe from taking down the menu bar if a helper fails to start.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)
        lock.lock()
        if let failure { lock.unlock(); throw failure }
        process = p
        do { try p.run() } catch { process = nil; lock.unlock(); throw MimoError.engine }
        lock.unlock()
        let alarm = DispatchWorkItem { [weak self] in self?.cancel(.timeout) }
        let deadline = model.budget + 0.9 * Double(voiced.count)/Double(PCM.rate)
        DispatchQueue.global().asyncAfter(deadline:.now()+deadline, execute:alarm)
        defer { alarm.cancel() }
        do { try input.fileHandleForWriting.write(contentsOf:voiced.withUnsafeBytes { Data($0) }) }
        catch { /* The process exit code carries the error. */ }
        try? input.fileHandleForWriting.close()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        lock.lock(); let problem = failure; process = nil; lock.unlock()
        if let problem { throw problem }
        guard p.terminationStatus == 0 else { throw MimoError.engine }
        let result = String(decoding: bytes,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
        guard !result.isEmpty else { throw MimoError.silence }
        return result
    }
}
