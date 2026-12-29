#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/.build/mimo.app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
res="$app/Contents/Resources"
flavor=""
if [[ -d "$res/Models" ]]; then flavor="-full"; fi
file="$PWD/.build/mimo-$version$flavor-arm64.dmg"
stage=$(mktemp -d "$PWD/.build/release.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
codesign --verify --deep --strict "$app"
python3 Scripts/models.py --write-catalog "$PWD/.build/ModelCatalog.json"
cmp "$res/ModelCatalog.json" "$PWD/.build/ModelCatalog.json"
if [[ -n "$flavor" ]]; then
    python3 Scripts/models.py "$res/Models" --verify-only
elif [[ "$(du -sk "$app" | awk '{print $1}')" -gt 24576 ]]; then
    echo "Unexpected files in the lightweight build" >&2
    exit 1
fi
cp -Rc "$app" "$stage/mimo.app" || ditto "$app" "$stage/mimo.app"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -ov -volname "mimo $version" -srcfolder "$stage" -fs APFS -format ULMO "$file"
hdiutil verify "$file" >/dev/null
cd .build
shasum -a 256 "$(basename "$file")" > "$(basename "$file").sha256"
cat "$(basename "$file").sha256"
