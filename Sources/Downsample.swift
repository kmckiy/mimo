import AVFoundation

/// Batch conversion after AUHAL has stopped. No audio devices or files are opened.
enum Downsample {
    private struct ConversionError: LocalizedError {
        var errorDescription: String? { "Не удалось преобразовать аудиозапись." }
    }

    static func to16k(_ input: [Float]) throws -> [Float] {
        guard !input.isEmpty else { return [] }
        let block = 4096
        let ratio = 3
        guard let source = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1),
              let destination = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let converter = AVAudioConverter(from: source, to: destination),
              let incoming = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(block * ratio)),
              let outgoing = AVAudioPCMBuffer(pcmFormat: destination, frameCapacity: AVAudioFrameCount(block)),
              let src = incoming.floatChannelData?[0], let dst = outgoing.floatChannelData?[0]
        else { throw ConversionError() }

        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        // Normal priming uses lookahead and compensates the filter delay. Keep
        // one filter state across blocks and signal EOF to drain its tail.
        converter.primeMethod = .normal
        let frames = (input.count + ratio - 1) / ratio
        let padded = frames * ratio
        var result: [Float] = []
        result.reserveCapacity(frames)
        var cursor = 0
        try input.withUnsafeBufferPointer { samples in
            guard let start = samples.baseAddress else { throw ConversionError() }
            while result.count < frames {
                var error: NSError?
                outgoing.frameLength = 0
                let status = converter.convert(to: outgoing, error: &error) { requested, flag in
                    let count = min(Int(requested), Int(incoming.frameCapacity), padded - cursor)
                    guard count > 0 else {
                        flag.pointee = .endOfStream
                        return nil
                    }
                    let available = min(count, max(0, samples.count - cursor))
                    if available > 0 { src.update(from: start + cursor, count: available) }
                    // Finish the final three-sample group without discarding a
                    // partial group or adding a whole block of silence.
                    for i in available..<count { src[i] = 0 }
                    incoming.frameLength = AVAudioFrameCount(count)
                    cursor += count
                    flag.pointee = .haveData
                    return incoming
                }
                let count = min(Int(outgoing.frameLength), frames - result.count)
                guard error == nil, status != .error, count > 0 else { throw ConversionError() }
                let chunk = UnsafeBufferPointer(start: dst, count: count)
                guard chunk.allSatisfy({ $0.isFinite }) else { throw ConversionError() }
                result.append(contentsOf: chunk)
            }
        }
        guard cursor >= input.count else { throw ConversionError() }
        return result
    }
}
