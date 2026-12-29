#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/.build"
target=arm64-apple-macosx14.0
export CLANG_MODULE_CACHE_PATH="$out/modules/checks"
mkdir -p "$CLANG_MODULE_CACHE_PATH"
python3 Scripts/models.py --write-catalog "$out/ModelCatalog.json"
stage=$(mktemp -d "$out/checks.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
clang -std=c11 -O2 -target "$target" -c Sources/HALCore.c -o "$stage/HALCore.o"
swiftc -D TESTING -swift-version 5 -target "$target" -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    -warnings-as-errors -import-objc-header Sources/HALCore.h Sources/*.swift Tests/*.swift \
    "$stage/HALCore.o" -framework AudioToolbox -framework CoreAudio -o "$stage/Checks"
# Publish the documented executable atomically. Concurrent checks run their own binary.
ln "$stage/Checks" "$stage/publish"
mv -f "$stage/publish" "$out/Checks"
if [[ "${1:-}" = --speech ]]; then
    say -v Milena -o "$stage/ru.aiff" 'Привет, как дела? Давай обсудим проект завтра утром.'
    say -v Samantha -o "$stage/en.aiff" 'Hello, how are you? Let us discuss the project tomorrow morning.'
    "$stage/Checks" "$out/mimo.app" "$stage/ru.aiff" "$stage/en.aiff"
else
    "$stage/Checks" "$@"
fi
