// One utterance per process. stdin is 16 kHz, mono, little-endian Float32.
// stdout is reserved for the final UTF-8 transcript. No files are written.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "whisper.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <limits>
#include <memory>
#include <stdexcept>
#include <string>
#include <sys/stat.h>
#include <vector>

namespace {
constexpr char modelName[] = "ggml-large-v3-turbo-q5_0.bin";
constexpr off_t modelBytes = 574041195;
constexpr int rate = WHISPER_SAMPLE_RATE;
static_assert(sizeof(float) == 4 && rate == 16000);

void logError(enum ggml_log_level level, const char *message, void *) {
    if (level == GGML_LOG_LEVEL_ERROR) std::fputs(message, stderr);
}

// Some restricted processes can enumerate the GPU but cannot allocate buffers.
// Check before calling ggml, which can abort on that first allocation.
bool canUseMetal() {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    id<MTLBuffer> probe = [device newBufferWithLength:8 * 1024 * 1024
                                             options:MTLResourceStorageModePrivate];
    bool available = probe != nil;
    [probe release];
    [device release];
    return available;
}

std::vector<float> readAudio() {
    std::vector<float> audio;
    std::array<float, 4096> block;
    while (const size_t bytes = std::fread(block.data(), 1, sizeof(block), stdin)) {
        if (bytes % sizeof(float)) throw std::runtime_error("Incomplete Float32 sample");
        const size_t count = bytes / sizeof(float);
        // whisper_full uses a signed sample count and adds padding internally.
        if (audio.size() + count > std::numeric_limits<int>::max() - rate * 60) {
            throw std::runtime_error("Recording is too long");
        }
        for (size_t i = 0; i < count; ++i) {
            if (!std::isfinite(block[i])) throw std::runtime_error("Non-finite audio sample");
            block[i] = std::clamp(block[i], -1.0f, 1.0f);
        }
        audio.insert(audio.end(), block.begin(), block.begin() + count);
    }
    if (std::ferror(stdin)) throw std::runtime_error("Failed to read audio");
    if (audio.empty()) throw std::runtime_error("Empty audio input");
    if (audio.size() < rate) audio.resize(rate, 0.0f);
    return audio;
}

std::string transcribe(const char *directory, const char *language) {
    whisper_log_set(logError, nullptr);
    if (std::strcmp(language, "auto") != 0 && whisper_lang_id(language) < 0) {
        throw std::runtime_error("Unsupported Whisper language");
    }

    auto audio = readAudio();
    const auto file = std::string(directory) + "/" + modelName;
    struct stat info{};
    if (stat(file.c_str(), &info) || !S_ISREG(info.st_mode) || info.st_size != modelBytes) {
        throw std::runtime_error("Missing or incomplete ggml-large-v3-turbo-q5_0.bin");
    }
    if (std::all_of(audio.begin(), audio.end(), [](float x) { return x == 0; })) return {};

    auto options = whisper_context_default_params();
    options.use_gpu = canUseMetal();
    using Context = std::unique_ptr<whisper_context, decltype(&whisper_free)>;
    Context ctx(whisper_init_from_file_with_params(file.c_str(), options), whisper_free);
    if (!ctx && options.use_gpu) {
        options.use_gpu = false;
        ctx.reset(whisper_init_from_file_with_params(file.c_str(), options));
    }
    if (!ctx) throw std::runtime_error("Cannot initialize Whisper");

    auto params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    params.language = language;
    params.translate = false;
    params.print_progress = params.print_realtime = params.print_timestamps = false;
    params.suppress_nst = true;
    // Keep timestamp decoding enabled: whisper_full advances through long audio
    // using the segment boundaries. Only segment text is returned to the app.
    if (whisper_full(ctx.get(), params, audio.data(), static_cast<int>(audio.size())) != 0) {
        throw std::runtime_error("Whisper transcription failed");
    }

    std::string text;
    const int count = whisper_full_n_segments(ctx.get());
    for (int i = 0; i < count; ++i) {
        if (const char *segment = whisper_full_get_segment_text(ctx.get(), i)) text += segment;
    }
    const auto first = text.find_first_not_of(" \t\r\n");
    if (first == std::string::npos) return {};
    return text.substr(first, text.find_last_not_of(" \t\r\n") - first + 1);
}
} // namespace

int main(int argc, char **argv) {
    if (argc != 3 || !*argv[1] || !*argv[2]) {
        std::fputs("Usage: mimo-whisper MODEL_DIRECTORY LANGUAGE\n", stderr);
        return 2;
    }
    @autoreleasepool {
        try {
            const auto result = transcribe(argv[1], argv[2]);
            if (std::fwrite(result.data(), 1, result.size(), stdout) != result.size() ||
                std::fflush(stdout) != 0) {
                throw std::runtime_error("Cannot write transcript");
            }
        } catch (const std::exception &error) {
            std::fprintf(stderr, "mimo-whisper: %s\n", error.what());
            return 1;
        }
    }
    return 0;
}
