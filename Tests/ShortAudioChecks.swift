import Foundation

enum ShortAudioChecks {
    static func run(_ check: (Bool, String) -> Void) throws {
        func rejected(_ input: [Float], _ expected: MimoError, _ name: String) {
            do {
                _ = try PreparedSpeech.prepare(input)
                check(false, name)
            } catch {
                check((error as? MimoError) == expected, name)
            }
        }
        let block = PCM.rate / 100
        let quiet = [Float](repeating: 0, count: 6 * block)
        func tone(_ amplitudes: [Float]) -> [Float] {
            var result: [Float] = []
            for amplitude in amplitudes {
                for i in 0..<block {
                    result.append(amplitude * Float(sin(Double(i) * .pi / 40)))
                }
            }
            return result
        }
        var state: UInt32 = 2026
        func noise(_ count: Int, _ scale: Float) -> [Float] {
            (0..<count).map { _ in
                state = state &* 1664525 &+ 1013904223
                return (Float(state >> 8) / 8388608 - 1) * scale
            }
        }

        rejected([], .emptyCapture, "empty recording")
        rejected(quiet, .lowVolume, "digital silence")
        rejected([.nan] + quiet, .engine, "NaN input")
        rejected(quiet + [.infinity], .engine, "infinite input")
        let safe = PreparedSpeech.levels([.nan, .infinity, -.infinity])
        check(safe.rmsDB == -120 && safe.peakDB == -120, "finite diagnostics for invalid input")
        let reference = PreparedSpeech.levels([0.5, -0.5])
        check(reference == (-6, -6), "levels in dBFS")
        rejected(Array(repeating: 0.02, count: PCM.rate), .lowVolume, "DC is not speech")
        rejected(quiet + [1, -1] + quiet, .speechRejected, "click at frame boundary")
        rejected(quiet + tone([0.1, 0.1, 0.1]) + quiet, .speechRejected, "brief transient")
        rejected(quiet + tone([0.001, 0.001, 0.001, 0.001, 0.001]) + quiet,
                 .speechRejected, "low steady hum with edge silence")
        let mains = (0..<(PCM.rate / 2)).map { Float(sin(Double($0) * .pi * 120 / Double(PCM.rate))) * 0.004 }
        rejected(mains, .speechRejected, "60 Hz hum is not a modulated syllable")
        let background = noise(PCM.rate, 0.0025)
        rejected(background, .speechRejected, "steady background hiss")
        rejected(background + [1] + background.dropLast(), .speechRejected, "key click over hiss")
        for rms: Float in [0.009, 0.02, 0.1, 0.35] {
            let hiss = noise(PCM.rate, rms * sqrt(3))
            rejected(hiss, .speechRejected, "stationary white noise at RMS \(rms)")
            rejected(quiet + hiss + quiet, .speechRejected, "padded stationary noise at RMS \(rms)")
        }
        rejected(noise(PCM.rate, 0.0003), .lowVolume, "very quiet noise")

        // A short, weak consonant-like noise burst followed by a voiced segment.
        let consonant = noise(2 * block, 0.00038)
        let syllable = tone([0.001, 0.0016, 0.003, 0.004, 0.0025, 0.0011])
        let soft = consonant + syllable + quiet
        let voice = try PreparedSpeech.prepare(soft)
        check(voice.isShort && voice.samples.count == soft.count && voice.gain == 4,
              "quiet 60 ms syllable gets bounded gain")
        check(voice.samples == soft.map { $0 * 4 }, "preserve consonant, silence and every original frame")
        check(voice.retrySamples() == voice.samples, "retry cannot double the maximum gain")
        check(voice.peakDB == PreparedSpeech.levels(soft).peakDB, "diagnostics reflect original signal")

        let words = consonant + tone([0.03, 0.08, 0.15, 0.25, 0.04, 0.01, 0.015, 0.02]) + quiet
        let main = try PreparedSpeech.prepare(words)
        check(main.samples == words && main.gain == 1, "leave ordinary levels untouched")
        let retry = main.retrySamples()
        check(retry.count == words.count && retry.map(abs).max() == 0.75, "retry targets peak without resampling")
        let mild = words.map { $0 * 0.18 }
        let raised = try PreparedSpeech.prepare(mild)
        check(raised.gain > 1 && raised.gain < 4, "moderate gain before retry")
        check(zip(mild, raised.retrySamples()).allSatisfy { abs($1) <= abs($0) * 4 },
              "retry multiplier bounded relative to input")
        var loud = words
        loud[23] = -1.02
        let limited = try PreparedSpeech.prepare(loud)
        check(limited.samples.allSatisfy { abs($0) <= 1 } && limited.retrySamples().allSatisfy { abs($0) <= 1 },
              "do not clip overshoots")
        let two = words + Array(repeating: Float(0), count: 2 * PCM.rate - words.count)
        let boundary = try PreparedSpeech.prepare(two)
        check(boundary.isShort && boundary.samples.count == two.count, "two seconds inclusive")
        let longer = two + [0]
        let normal = try PreparedSpeech.prepare(longer)
        check(!normal.isShort && normal.samples == PCM.voiced(longer) && normal.gain == 1,
              "longer than two seconds preserves PCM.voiced")
        check(normal.retrySamples() == normal.samples, "long recording has no automatic retry gain")
        let longPause = Array(repeating: Float(0),count:PCM.rate/2)
        let softStart = tone(Array(repeating:Float(0.001),count:14)) + longPause
        let full = softStart + Array(repeating:words,count:16).flatMap { $0 }
        let long = try PreparedSpeech.prepare(full)
        check(!long.isShort && long.samples.starts(with:softStart), "retain a quiet first word separated by a pause on longer takes")
        rejected([1] + Array(repeating:0,count:33000),.speechRejected,"long isolated click")
        rejected(Array(repeating:0,count:33000),.lowVolume,"long silence")
    }
}
