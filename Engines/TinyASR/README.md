# mimo-tiny

A one-shot, local speech recognizer for Apple Silicon. The host supplies the
uncompressed model files and raw samples. The helper uses no network, microphone,
scratch files or persistent settings.

## Build

The supported toolchain starts at Rust 1.94.0. The reference build uses
`rustc 1.94.0 (4a4ef493e 2026-03-02)` with the `aarch64-apple-darwin` standard
library and Xcode Command Line Tools. The default macOS deployment target is
14.0. The shell script uses only the vendored code and the compiler. Cargo,
Rustup, Homebrew and dependency resolution are unnecessary.

From the project root, run

```bash
bash Engines/TinyASR/build.sh "$PWD/build/bin"
```

Set `RUSTC` to an absolute compiler path to use a private toolchain. Package the
resulting `mimo-tiny` as a signed helper plus `NOTICE.txt`, `vendor/tinyasr/LICENSE`
and `vendor/Silero-VAD-MIT.txt`. Provide corresponding sources with releases.

## Invocation

```bash
build/bin/mimo-tiny "$MODEL_DIRECTORY" ru < speech.f32le
```

Input is mono little-endian Float32 PCM at 16 kHz, without a header. Close
stdin after writing the last sample. Read stdout until EOF. Only the final
UTF-8 transcript goes to stdout. Silence and empty input produce zero bytes.
Invalid arguments, unreadable models, truncated samples and non-finite floats
produce a diagnostic on stderr and nonzero exit status.

Use `ru`, `en` or `uk` for one language. The `auto` setting uses the model's
highest-scoring language for each segment. It takes more time, and Russian and
Ukrainian can be confused even within one recording. Prefer an explicit language
for monolingual speech. The library uses Silero voice detection, splits longer
recordings at pauses and applies full-context decoding with beam size four.
Samples stay in memory until the last byte arrives. The helper consumes every
decoded segment in order.

## Offline validation

The following smoke test requires the macOS Milena and Samantha voices and
FFmpeg, solely to prepare two local audio fixtures. It does not record audio.
Run it from the project root with `MODEL_DIRECTORY` set to the folder holding
the two uncompressed files.

```bash
set -eo pipefail
tmp=$(mktemp -d)
say -v Milena -r 150 -o "$tmp/ru.aiff" 'Привет! Сегодня хорошая погода. Как у тебя дела?'
say -v Samantha -r 153 -o "$tmp/en.aiff" 'Hello! We are testing voice recognition on this computer.'
for lang in ru en; do
  ffmpeg -loglevel error -nostdin -i "$tmp/$lang.aiff" -af 'adelay=350,apad=pad_dur=0.5' \
    -ac 1 -ar 16000 -f f32le "$tmp/$lang.pcm"
  build/bin/mimo-tiny "$MODEL_DIRECTORY" "$lang" < "$tmp/$lang.pcm" > "$tmp/$lang.txt"
done
grep -q 'погода' "$tmp/ru.txt"
grep -q 'voice recognition' "$tmp/en.txt"
dd if=/dev/zero bs=64000 count=3 2>/dev/null | build/bin/mimo-tiny "$MODEL_DIRECTORY" auto > "$tmp/silence.txt"
test ! -s "$tmp/silence.txt"
build/bin/mimo-tiny "$MODEL_DIRECTORY" ru < /dev/null > "$tmp/empty.txt"
test ! -s "$tmp/empty.txt"
rm -f "$tmp/"{ru,en}.{aiff,pcm,txt} "$tmp/"{silence,empty}.txt
rmdir "$tmp"
```

## Provenance

The unchanged library sources, manifest, README and GPL text in
`vendor/tinyasr` come from [dkaraush/tinyasr at 5ee3fa3](https://github.com/dkaraush/tinyasr/tree/5ee3fa3c24119d34ef9789da3b27111e1c1d40c8).
The corresponding compressed models are in the [same revision](https://github.com/dkaraush/tinyasr/tree/5ee3fa3c24119d34ef9789da3b27111e1c1d40c8/models).
The host verifies and expands them outside the helper. Neither weights nor
compiled artifacts are vendored here.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `en-ru-uk.tzf.gz` | 33400935 | `5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53` |
| `silero_vad.onnx.gz` | 1936861 | `4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13` |
| `en-ru-uk.tzf` | 38257705 | `78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69` |
| `silero_vad.onnx` | 2204103 | `f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31` |
