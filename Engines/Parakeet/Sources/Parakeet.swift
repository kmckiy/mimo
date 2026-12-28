import Darwin
import FluidAudio
import Foundation

/// One recognition per process. The host owns recording, model installation and UI.
@main
struct Parakeet {
    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data(("mimo-parakeet: " + message + "\n").utf8))
        exit(EXIT_FAILURE)
    }

    private static func readSamples() throws -> [Float] {
        // macOS uses native little-endian Float32. Copy rather than binding a possibly
        // unaligned Data buffer directly to Float.
        guard let raw = try FileHandle.standardInput.readToEnd(), !raw.isEmpty,
              raw.count.isMultiple(of: MemoryLayout<Float>.size) else {
            fail("Expected 16 kHz mono float32 little-endian PCM on stdin.")
        }
        var samples = [Float](repeating: 0, count: raw.count / MemoryLayout<Float>.size)
        _ = samples.withUnsafeMutableBytes { raw.copyBytes(to: $0) }
        for i in samples.indices {
            guard samples[i].isFinite else { fail("Non-finite PCM sample.") }
            samples[i] = min(1, max(-1, samples[i]))
        }
        // Core ML rejects inputs under 300 ms. Preserve very short utterances.
        let minimum = ASRConstants.minimumRequiredSamples(forSampleRate: ASRConstants.sampleRate)
        if samples.count < minimum {
            samples.append(contentsOf: repeatElement(0, count: minimum - samples.count))
        }
        return samples
    }

    static func main() async {
        let arguments = CommandLine.arguments
        guard arguments.count == 3, !arguments[1].isEmpty else {
            fail("Usage: mimo-parakeet <model-directory> <auto|language-code>")
        }
        let code = arguments[2].lowercased()
        let hint = Language(rawValue: code)
        guard code == "auto" || hint != nil else { fail("Unsupported language hint.") }

        // Reserve the original pipe solely for the transcript. Any framework output
        // intended for the console must not become text in the user's frontmost app.
        let descriptor = dup(STDOUT_FILENO)
        guard descriptor >= 0, dup2(STDERR_FILENO, STDOUT_FILENO) >= 0 else {
            fail("Could not open the transcript pipe.")
        }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        AppLogger.minimumLevel = .error
        AppLogger.mirrorsToConsole = false

        do {
            let samples = try readSamples()
            let folder = URL(fileURLWithPath: arguments[1], isDirectory: true)
            let models = try AsrModels.loadLocal(from: folder, version: .v3)
            guard samples.contains(where: { $0 != 0 }) else { return }
            let recognizer = AsrManager(config: .default)
            try await recognizer.loadModels(models)
            var state = try TdtDecoderState()
            let result = try await recognizer.transcribe(samples, decoderState: &state, language: hint)
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            try output.write(contentsOf: Data(text.utf8))
        } catch {
            fail(error.localizedDescription)
        }
    }
}
