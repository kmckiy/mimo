#!/bin/bash
# bash Engines/Parakeet/build.sh /path/to/Helpers
# Build the standalone helper with Swift 6.2 or newer in a separate workspace.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

if [[ $# != 1 || -z "$1" ]]; then
    echo "Usage: $0 OUTPUT_DIRECTORY" >&2
    exit 2
fi

src="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$1"
out="$(cd "$1" && pwd)"
if [[ -n "${PARAKEET_BUILD_DIR:-}" ]]; then
    build="$PARAKEET_BUILD_DIR"
    mkdir -p "$build"
else
    build="$(mktemp -d "${TMPDIR:-/tmp}/mimo-parakeet.XXXXXXXX")"
    trap 'rm -rf -- "$build"' EXIT
fi
build="$(cd "$build" && pwd)"
cd "$build"

revision=e0c6103bc87a88d25276cad491c86e757f58c865
sha256=63176f1de095889049da835e45fae61b844c462e04860b4fe71e99c7ffffcd30
archive="FluidAudio-$revision.tar.gz"
if [[ ! -f "$archive" ]]; then
    curl -fsSL --retry 3 --proto '=https' --proto-redir '=https' --connect-timeout 20 --max-time 300 \
        "https://codeload.github.com/FluidInference/FluidAudio/tar.gz/$revision" -o "$archive.part"
    printf '%s  %s\n' "$sha256" "$archive.part" | shasum -a 256 -c -
    mv "$archive.part" "$archive"
else
    printf '%s  %s\n' "$sha256" "$archive" | shasum -a 256 -c -
fi
mkdir -p FluidAudio Sources .cache/modules
tar -xzf "$archive" --strip-components=1 -C FluidAudio
cp "$src/Package.swift" .
cp "$src/Sources/Parakeet.swift" Sources/
export CLANG_MODULE_CACHE_PATH="$build/.cache/modules"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"

options=(--configuration release --cache-path "$build/.cache/spm"
         --config-path "$build/.cache/config" --security-path "$build/.cache/security"
         --manifest-cache local)
swift build "${options[@]}" --product mimo-parakeet --jobs "${MIMO_BUILD_JOBS:-4}" -Xlinker -dead_strip
products="$(swift build "${options[@]}" --show-bin-path)"
strip -x -o "$out/mimo-parakeet" "$products/mimo-parakeet"
codesign --force --sign - --timestamp=none "$out/mimo-parakeet"
