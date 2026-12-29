import Foundation

/// Prepare 16 kHz mono PCM. A short utterance keeps its original sample boundaries.
/// Diagnostics describe the unmodified input, even when gain is applied.
struct PreparedSpeech {
    let samples: [Float]
    let isShort: Bool
    let rmsDB: Int
    let peakDB: Int
    let gain: Float
    // Keep an unscaled copy-on-write reference only when a stronger retry is
    // possible. One multiplication avoids rounding past the 4x ceiling.
    private let retryInput: [Float]?
    private let retryGain: Float

    private struct Signal {
        var rms: Double
        var peak: Double
        var valid: Bool

        init(_ input: [Float]) {
            var power = 0.0, highest = 0.0
            valid = true
            for sample in input {
                guard sample.isFinite else { valid = false; continue }
                let x = Double(sample)
                power += x * x
                highest = max(highest, abs(x))
            }
            rms = sqrt(power / Double(max(1, input.count)))
            peak = highest
        }

        // Floor silence at -120 dBFS so diagnostic values remain finite.
        var db: (rmsDB: Int, peakDB: Int) {
            func dbFS(_ level: Double) -> Int {
                Int((20 * log10(max(level, 0.000001))).rounded())
            }
            return (dbFS(rms), dbFS(peak))
        }
    }

    static func levels(_ samples: [Float]) -> (rmsDB: Int, peakDB: Int) {
        Signal(samples).db
    }

    static func prepare(_ samples: [Float]) throws -> PreparedSpeech {
        guard !samples.isEmpty else { throw MimoError.emptyCapture }
        let signal = Signal(samples)
        guard signal.valid else { throw MimoError.engine }
        let levels = signal.db
        if samples.count > PCM.rate * 2 {
            guard let voiced = PCM.voiced(samples) else {
                throw signal.peak < 0.0015 ? MimoError.lowVolume : MimoError.speechRejected
            }
            return PreparedSpeech(samples: voiced, isShort: false, rmsDB: levels.rmsDB,
                                  peakDB: levels.peakDB, gain: 1, retryInput: nil, retryGain: 1)
        }

        try checkActivity(samples)
        // Base the first pass on total RMS, but keep headroom for a stronger
        // second pass. Do not normalize already loud speech or clip transients.
        let safePeak = 0.75 / signal.peak
        let first = signal.peak > 1 ? 0.99 / signal.peak : min(4, max(1, min(0.016 / signal.rms, safePeak)))
        let retry = Float(max(first, min(4, safePeak)))
        let gain = Float(first)
        let output = gain == 1 ? samples : samples.map { $0 * gain }
        return PreparedSpeech(samples: output, isShort: true, rmsDB: levels.rmsDB,
                              peakDB: levels.peakDB, gain: gain,
                              retryInput: retry > gain ? samples : nil, retryGain: retry)
    }

    /// Reject isolated clicks, DC, digital silence and steady noise at any level.
    /// This is a gate for the entire take, never a request to cut individual words.
    private static func checkActivity(_ samples: [Float]) throws {
        let block = PCM.rate / 100 // 10 ms
        let floor = 0.00035
        var levels = [Double]()
        var run = 0, longest = 0
        for offset in stride(from: 0, to: samples.count, by: block) {
            let end = min(offset + block, samples.count)
            let n = Double(end - offset)
            var sum = 0.0, power = 0.0
            for i in offset..<end {
                let x = Double(samples[i])
                sum += x
                power += x * x
            }
            let mean = sum / n
            let ac = sqrt(max(0, power / n - mean * mean))
            if ac >= floor {
                run += end - offset
                longest = max(longest, run)
                // Use uncentered RMS for the envelope. Subtracting a separate
                // mean from each 10 ms block makes steady 50–70 Hz hum appear
                // to pulse as the phase moves relative to the frame boundary.
                levels.append(sqrt(power / n))
            } else {
                run = 0
            }
        }
        guard !levels.isEmpty else { throw MimoError.lowVolume }
        guard longest >= 4 * block else { throw MimoError.speechRejected }

        // Ignore quiet padding when judging a steady noise floor. Robust
        // percentiles keep a single key click from opening the gate on hiss.
        levels.sort()
        let upper = levels[(levels.count - 1) * 9 / 10]
        let lower = levels[(levels.count - 1) / 5]
        guard upper >= lower * 1.35 else { throw MimoError.speechRejected }
    }

    /// A retry uses a single uniform gain. Neither time stretching nor extra
    /// silence is needed here. Scaling is capped relative to the original input.
    func retrySamples() -> [Float] {
        guard let retryInput else { return samples }
        return retryInput.map { $0 * retryGain }
    }
}
