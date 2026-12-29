import Foundation

/// Drive the complete policy without an audio device, model downloads, user settings or pasteboard.
enum RecognitionChecks {
    private final class Probes: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [Recognition.Pass:Int] = [:]
        func hit(_ pass:Recognition.Pass) {
            lock.lock(); defer { lock.unlock() }
            counts[pass,default:0] += 1
        }
        var values:[Recognition.Pass:Int] {
            lock.lock(); defer { lock.unlock() }
            return counts
        }
    }

    static func run(_ check:(Bool,String)->Void) throws {
        func fails(_ expected:MimoError, _ note:String, _ task:() throws -> String) {
            do {
                _ = try task()
                check(false,note)
            } catch { check((error as? MimoError) == expected, note) }
        }
        let speech = (0..<8000).map { i -> Float in
            let amplitude: Float = (i / 160) % 4 == 0 ? 0.1 : 0.02
            return amplitude * Float(sin(Double(i) * 0.15))
        }
        check(Recognition.budget(.verify,model:.parakeet,frames:8000,prepared:false) == 45 &&
              Recognition.budget(.verify,model:.parakeet,frames:8000,prepared:true) == 5 &&
              Recognition.budget(.retry,model:.tiny,frames:8000,prepared:false) == 5,
              "allow first Core ML preparation without extending warm retries")
        let primary = Probes()
        let healthy = Recognition { pass, _, _, _ in primary.hit(pass); return "Уже еду." }
        for model in SpeechModel.allCases {
            let text = try healthy.run(samples:speech,model:model,language:"ru")
            check(text == "Уже еду.", "success uses original transcript for " + model.rawValue)
        }
        check(primary.values == [.primary:3],"no recovery when primary succeeds")

        let empty = Probes()
        let silent = Recognition { pass, _, _, _ in empty.hit(pass); return " \n " }
        fails(.emptyCapture,"no buffers is not Esc") { try silent.run(samples:[],model:.tiny,language:"ru") }
        fails(.lowVolume,"digital silence never reaches a helper") {
            try silent.run(samples:[Float](repeating:0,count:6000),model:.tiny,language:"ru")
        }
        fails(.speechRejected,"click cannot trigger recovery") {
            try silent.run(samples:[1,-1] + Array(repeating:0,count:8000),model:.tiny,language:"ru")
        }
        check(empty.values.isEmpty,"filter precedes the first decoder")
        for model in [SpeechModel.parakeet,.whisper] {
            fails(.emptyTranscript,"non-Tiny empty transcript: " + model.rawValue) {
                try silent.run(samples:speech,model:model,language:"auto")
            }
        }
        fails(.emptyTranscript,"no fallback on long Tiny take") {
            try silent.run(samples:Array(repeating:speech,count:5).flatMap { $0 },model:.tiny,language:"ru")
        }
        check(empty.values == [.primary:3],"recovery only for short Tiny takes")
        fails(.emptyTranscript,"both decoders empty") {
            try silent.run(samples:speech,model:.tiny,language:"ru")
        }
        check(empty.values == [.primary:4,.retry:1,.verify:1],"whitespace triggers one bounded retry")
        let attempts = Probes()
        let amplified = try PreparedSpeech.prepare(speech).retrySamples()
        let a = DispatchSemaphore(value:0), b = DispatchSemaphore(value:0)
        let agreement = Recognition { pass, audio, model, language in
            attempts.hit(pass)
            switch pass {
            case .primary:
                guard model == .tiny, language == "ru", audio == speech else { throw MimoError.engine }
                return ""
            case .retry:
                a.signal()
                guard b.wait(timeout:.now()+3) == .success, model == .tiny, language == "ru",
                      audio == amplified, audio != speech else { throw MimoError.engine }
                return "Открой телеграм."
            case .verify:
                b.signal()
                guard a.wait(timeout:.now()+3) == .success, model == .parakeet, language == "auto",
                      audio == speech else { throw MimoError.engine }
                return "открой телеграм"
            }
        }
        let recovered = try agreement.run(samples:speech,model:.tiny,language:"ru")
        check(recovered == "Открой Telegram.", "parallel recovery matches before shared spelling rules")
        check(attempts.values == [.primary:1,.retry:1,.verify:1],"one primary, one retry, one verifier")
        for (one,two) in [("Понял тебя.","Я не понял тебя."),("Отправь","Не отправь"),("","Можно?"),
                          ("Хорошо.",""),("Открой телеграм.","Открой Telegram."),("В 12:45","В 12:46")] {
            let mismatch = Recognition { pass,_,_,_ in
                pass == .primary ? "" : (pass == .retry ? one : two)
            }
            fails(.unconfirmed,"unconfirmed text cannot reach delivery or history") {
                try mismatch.run(samples:speech,model:.tiny,language:"ru")
            }
        }
        let failure = Probes()
        let broken = Recognition { pass,_,_,_ in failure.hit(pass); throw MimoError.engine }
        fails(.engine,"engine failure is not an empty transcript") {
            try broken.run(samples:speech,model:.tiny,language:"ru")
        }
        check(failure.values == [.primary:1],"no fallback on a crashed engine")
        for error in [MimoError.timeout,.missing,.engine] {
            let failedCheck = Recognition { pass,_,_,_ in
                if pass == .verify { throw error }
                return pass == .retry ? "Привет" : ""
            }
            fails(error,"failed verifier never releases unverified words") {
                try failedCheck.run(samples:speech,model:.tiny,language:"ru")
            }
        }
        let limit = speech.map { $0 * 0.05 }
        let prepared = try PreparedSpeech.prepare(limit)
        let capped = Recognition { pass,audio,_,_ in
            if pass == .primary { return "" }
            if pass == .retry && (audio.count != limit.count + 256 || Array(audio.dropFirst(256)) != prepared.samples) {
                throw MimoError.engine
            }
            return "Да."
        }
        let atCeiling = try capped.run(samples:limit,model:.tiny,language:"ru")
        check(atCeiling == "Да.", "gain ceiling moves VAD window with digital silence only")
        let untouched = Recognition { _,_,_,_ in throw MimoError.engine }
        untouched.cancel()
        fails(.cancelled,"cancel before capture prevents any helper") {
            try untouched.run(samples:speech,model:.tiny,language:"ru")
        }
        let pending = DispatchSemaphore(value:0), finish = DispatchSemaphore(value:0)
        let late = Recognition { pass,_,_,_ in
            if pass == .primary { return "" }
            pending.signal()
            guard finish.wait(timeout:.now()+3) == .success else { throw MimoError.engine }
            return "Да"
        }
        DispatchQueue.global().async {
            _ = pending.wait(timeout:.now()+3)
            _ = pending.wait(timeout:.now()+3)
            late.cancel()
            finish.signal(); finish.signal()
        }
        fails(.cancelled,"cancel during concurrent retries suppresses late matched text") {
            try late.run(samples:speech,model:.tiny,language:"ru")
        }
        check([MimoError.emptyCapture,.lowVolume,.speechRejected,.emptyTranscript,.engine].map(\.rawValue) ==
              ["empty_capture","low_volume","speech_rejected","empty_transcript","engine_error"],
              "stable diagnostic reasons")
        check(Insertion.Outcome.failed.diagnosticCode == "paste_failed" &&
              Insertion.Outcome.pasteRequested.diagnosticCode == "pasteRequested" &&
              Insertion.Outcome.protected.diagnosticCode == "paste_blocked",
              "separate failed, blocked and requested paste")
    }
}
