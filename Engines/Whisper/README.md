# Whisper for mimo

On a Mac with Apple Command Line Tools, run this from the repository root.

```bash
bash Engines/Whisper/build.sh "$PWD/build/helpers"
```

The build pins [whisper.cpp v1.9.6](https://github.com/ggml-org/whisper.cpp/tree/96ec4d9823e9d0211944172da35f9f29134af990) and CMake 3.31.10. It verifies both downloads before extracting them into temporary storage. To reuse those downloads across builds, set `MIMO_WHISPER_CACHE` to a persistent cache directory. Set `MIMO_BUILD_JOBS` to adjust the default four parallel build jobs.

The only executable to bundle is `mimo-whisper` for macOS 14+ on Apple Silicon. It links whisper.cpp and ggml statically and embeds the Metal shader source. It uses system Accelerate if Metal is unavailable. The build signs the executable ad hoc. Sign it with the app's identity during distribution and include both `LICENSE-*.txt` files in the app resources.

## Input and output

```bash
build/helpers/mimo-whisper "$MODEL_DIRECTORY" ru < speech.f32le
```

The caller supplies the [Whisper large-v3-turbo Q5_0 model](https://huggingface.co/ggerganov/whisper.cpp/blob/main/ggml-large-v3-turbo-q5_0.bin) in the model directory and verifies its SHA-256 before use. The expected file is `ggml-large-v3-turbo-q5_0.bin`, 574041195 bytes, with SHA-256 `394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2`. The helper performs no network requests.

Pass a Whisper language code or `auto`. Write a single utterance of 16 kHz mono little-endian Float32 PCM to standard input, then close the stream. The helper holds the recording in memory and lets Whisper segment long recordings. Read the resulting UTF-8 bytes from standard output until EOF. Silence may give an empty transcript. Errors go to standard error and return a nonzero exit status.

## Local smoke test

This optional test uses macOS `say` with the Milena and Samantha voices and requires `ffmpeg` to create the audio fixtures. It covers English, Russian, automatic language selection, a recording over 30 seconds, and malformed input.

```bash
bash Engines/Whisper/smoke.sh "$PWD/build/helpers/mimo-whisper" "$MODEL_DIRECTORY"
```
