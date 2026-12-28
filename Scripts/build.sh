#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
out="$root/.build"
stage=$(mktemp -d "$out-stage.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
[[ "$(uname -m)" == arm64 ]] || { echo 'Apple silicon required.' >&2; exit 1; }
mkdir -p "$out"/{modules/release,helpers,models}
if [[ "${1:-}" != --offline ]]; then
    for engine in TinyASR Parakeet Whisper; do
        bash "Engines/$engine/build.sh" "$out/helpers"
    done
    python3 Scripts/models.py "$out/models"
fi
python3 Scripts/models.py "$out/models" --verify-only
app="$stage/mimo.app"
contents="$app/Contents"
res="$contents/Resources"
mkdir -p "$contents"/{MacOS,Helpers} "$res"/{Models,Licenses}
target=arm64-apple-macosx14.0
export CLANG_MODULE_CACHE_PATH="$out/modules/release"
flags=(-swift-version 5 -target "$target" -module-cache-path "$CLANG_MODULE_CACHE_PATH" -O)
# Keep the native object and the icon generator local to this invocation.
clang -std=c11 -O2 -target "$target" -c Sources/HALCore.c -o "$stage/HALCore.o"
swiftc "${flags[@]}" -import-objc-header Sources/HALCore.h Sources/*.swift "$stage/HALCore.o" \
    -framework AudioToolbox -framework CoreAudio -o "$contents/MacOS/mimo"
swiftc "${flags[@]}" Sources/Brand.swift Scripts/Icon.swift -o "$stage/Render"
"$stage/Render" "$stage/mimo.iconset"
iconutil --convert icns "$stage/mimo.iconset" -o "$res/mimo.icns"
cp Resources/Info.plist "$contents/Info.plist"
plutil -lint "$contents/Info.plist"
cp Engines/Parakeet/Licenses/*.txt Engines/Whisper/LICENSE-*.txt Engines/TinyASR/vendor/Silero-VAD-MIT.txt "$res/Licenses/"
cp Engines/TinyASR/vendor/tinyasr/LICENSE "$res/Licenses/TinyASR-GPL-3.0.txt"
cp Engines/TinyASR/NOTICE.txt "$res/Licenses/TinyASR-NOTICE.txt"
sign=(-s "${SIGN_ID:--}" --force)
if [[ "${SIGN_ID:--}" == "-" ]]; then sign+=(--timestamp=none); else sign+=(--timestamp --options runtime); fi
for model in parakeet tiny whisper; do
    helper="$contents/Helpers/mimo-$model"
    install -m 755 "$out/helpers/mimo-$model" "$helper"
    codesign "${sign[@]}" "$helper"
    cp -Rc "$out/models/$model" "$res/Models/" || ditto "$out/models/$model" "$res/Models/$model"
done
find "$res/Models" -name .DS_Store -delete
codesign "${sign[@]}" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
if [[ -d "$out/mimo.app" ]]; then mv "$out/mimo.app" "$stage/previous.app"; fi
mv "$app" "$out/mimo.app"
echo "Built $out/mimo.app"
