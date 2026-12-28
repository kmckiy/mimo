#!/bin/bash
# bash Engines/Whisper/build.sh /path/to/Helpers
set -euo pipefail

if [[ $# != 1 || -z "$1" ]]; then
    echo "Usage: $0 OUTPUT_DIRECTORY" >&2
    exit 2
fi
root="$(cd "$(dirname "$0")" && pwd -P)"
mkdir -p "$1"
out="$(cd "$1" && pwd -P)"
stage="$(mktemp -d "${TMPDIR:-/tmp}/mimo-whisper.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT

# Set MIMO_WHISPER_CACHE to reuse only the two checksum-verified downloads.
cache="${MIMO_WHISPER_CACHE:-$stage}"
mkdir -p "$cache"
cache="$(cd "$cache" && pwd -P)"
cd "$stage"
fetch() {
    local name="$1" digest="$2" url="$3" file="$cache/$1"
    if [[ ! -f "$file" ]]; then
        /usr/bin/curl --fail --silent --show-error --location --retry 3 \
          --proto '=https' --proto-redir '=https' --connect-timeout 20 --max-time 600 \
          "$url" --output "$stage/$name.part"
        file="$stage/$name.part"
    fi
    if [[ "$(/usr/bin/shasum -a 256 "$file" | cut -d ' ' -f1)" != "$digest" ]]; then
        echo "Checksum mismatch for $name" >&2
        exit 1
    fi
    if [[ "$file" != "$cache/$name" ]]; then
        mv "$file" "$cache/$name"
    fi
}

# Upstream whisper.cpp v1.9.6, including the bundled ggml sources.
rev=96ec4d9823e9d0211944172da35f9f29134af990
fetch "whisper-$rev.tar.gz" 4d46e659151f31535b3947e322a58b0c604d3cbe93dfb284294e989a19d25ad7 \
    "https://codeload.github.com/ggml-org/whisper.cpp/tar.gz/$rev"
# Native macOS CMake 3.31.10 from PyPI. No Python or global installation required.
fetch cmake-3.31.10.whl ad697643a00d9ba85179590a383c4f7401169b55ebf4b8b2938daf28c6bdeb6d \
    https://files.pythonhosted.org/packages/99/3b/6ed408a99709808df4014bead522e075f0e8d1100e6d886eb5bc30fee04e/cmake-3.31.10-py3-none-macosx_10_10_universal2.whl
unzip -oq "$cache/cmake-3.31.10.whl" 'cmake/data/*'
cmake="$stage/cmake/data/bin/cmake"
mkdir source
tar -xzf "$cache/whisper-$rev.tar.gz" --strip-components=1 -C source
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
"$cmake" -S "$root" -B build -G 'Unix Makefiles' \
    -DWHISPER_SRC="$stage/source" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0
"$cmake" --build build --parallel "${MIMO_BUILD_JOBS:-4}" --target mimo-whisper
strip -x build/mimo-whisper
codesign --force --sign - --timestamp=none build/mimo-whisper
install -m 755 build/mimo-whisper "$out/mimo-whisper"
