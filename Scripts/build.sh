#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
full=0
offline=0
for flag in "$@"; do
    case "$flag" in
        --full) full=1 ;;
        --offline) offline=1 ;;
        *) echo "Usage: bash Scripts/build.sh [--offline] [--full]" >&2; exit 2 ;;
    esac
done
root=$PWD
out="$root/.build"
stage=$(mktemp -d "$out-stage.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
[[ "$(uname -m)" == arm64 ]] || { echo 'Apple silicon required.' >&2; exit 1; }
mkdir -p "$out"/{modules/release,helpers}
if (( ! offline )); then
    for engine in TinyASR Parakeet Whisper; do
        bash "Engines/$engine/build.sh" "$out/helpers"
    done
    if (( full )); then python3 Scripts/models.py "$out/models"; fi
fi
if (( full )); then python3 Scripts/models.py "$out/models" --verify-only; fi
app="$stage/mimo.app"
contents="$app/Contents"
res="$contents/Resources"
mkdir -p "$contents"/{MacOS,Helpers} "$res/Licenses"
python3 Scripts/models.py --write-catalog "$res/ModelCatalog.json"
if (( full )); then mkdir -p "$res/Models"; fi
target=arm64-apple-macosx14.0
export CLANG_MODULE_CACHE_PATH="$out/modules/release"
flags=(-swift-version 5 -target "$target" -module-cache-path "$CLANG_MODULE_CACHE_PATH" -Osize -whole-module-optimization)
# Keep the native object and the icon generator local to this invocation.
clang -std=c11 -O2 -target "$target" -c Sources/HALCore.c -o "$stage/HALCore.o"
swiftc "${flags[@]}" -import-objc-header Sources/HALCore.h Sources/*.swift "$stage/HALCore.o" \
    -framework AudioToolbox -framework CoreAudio -o "$contents/MacOS/mimo"
strip -x "$contents/MacOS/mimo"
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
done
if (( full )); then
    # Copy only the listed files, never unrelated files in the local model cache.
    python3 - "$res" "$out/models" <<'PYFULL'
import json, shutil, sys
from pathlib import Path
res, src = map(Path, sys.argv[1:])
for entry in json.loads((res/"ModelCatalog.json").read_text()):
    path = Path(entry["model"], entry["path"])
    dst = res / "Models" / path
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(src/path, dst)
PYFULL
fi
codesign "${sign[@]}" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
if [[ -d "$out/mimo.app" ]]; then mv "$out/mimo.app" "$stage/previous.app"; fi
mv "$app" "$out/mimo.app"
echo "Built $out/mimo.app"
