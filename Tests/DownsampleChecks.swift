import Foundation

struct DownsampleChecks {
    static func run(_ check: (Bool, String) -> Void) throws {
        check(try Downsample.to16k([]).isEmpty, "empty capture remains empty")
        for n in [1, 2, 3, 4, 5, 7, 31, 127, 128, 257, 1024, 12287, 12288, 12289, 24578] {
            var input = [Float](repeating: 0, count: n)
            input[0] = 1
            input[n - 1] = 1
            let result = try Downsample.to16k(input)
            check(result.count == (n + 2) / 3 && result.allSatisfy(\.isFinite),
                  "48 kHz partial groups and block edges (\(n) frames)")
            check(abs(result.first ?? 0) > 0.05 && abs(result.last ?? 0) > 0.05,
                  "first and last impulses survive (\(n) frames)")
        }

        // A continuous tone exposes resets, duplicated samples and filter delay
        // at every internal buffer boundary. Exclude only the two outer edges.
        func tone(_ frequency: Double) -> [Float] {
            let step = 2 * Double.pi * frequency / 48_000
            return (0..<48_000).map { Float(0.5 * sin(Double($0) * step)) }
        }
        let speech = try Downsample.to16k(tone(1000))
        var maxError: Float = 0
        for i in 128..<(speech.count - 128) {
            let expected = Float(0.5 * sin(Double(i) * Double.pi / 8))
            maxError = max(maxError, abs(speech[i] - expected))
        }
        check(maxError < 0.001, "continuous passband tone stays in phase across blocks")
        let ultrasonic = try Downsample.to16k(tone(12_000))
        check(ultrasonic.dropFirst(128).dropLast(128).allSatisfy { abs($0) < 0.001 },
              "out-of-band tone does not alias into speech")
        check(try Downsample.to16k([Float](repeating: 0, count: 48_001)).allSatisfy { $0 == 0 },
              "no audio carried over from a previous recording")
        for bad in [Float.infinity, -Float.infinity, Float.nan] {
            do {
                _ = try Downsample.to16k([0, 0, bad, 0, 0])
                check(false, "invalid samples must not reach recognition")
            } catch {
                check(true, "reject non-finite input")
            }
        }

        let count = 48_000 * 600
        var long = [Float](repeating: 0, count: count)
        long[0] = 1
        long[count / 2] = -1
        long[count - 1] = 1
        let converted = try Downsample.to16k(long)
        check(converted.count == 16_000 * 600, "full ten-minute recording has exact duration")
        check(converted[0] > 0.05 && converted[count / 6] < -0.05 && converted.last! > 0.05,
              "ten-minute recording retains aligned beginning, middle and end")
    }
}
