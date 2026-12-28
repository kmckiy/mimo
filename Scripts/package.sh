#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/.build/mimo.app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
file="$PWD/.build/mimo-$version-arm64.dmg"
stage=$(mktemp -d "$PWD/.build/release.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
codesign --verify --deep --strict "$app"
python3 Scripts/models.py "$app/Contents/Resources/Models" --verify-only
cp -Rc "$app" "$stage/mimo.app" || ditto "$app" "$stage/mimo.app"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -ov -volname "mimo $version" -srcfolder "$stage" -fs APFS -format UDZO "$file"
hdiutil verify "$file" >/dev/null
cd .build
shasum -a 256 "$(basename "$file")" > "$(basename "$file").sha256"
cat "$(basename "$file").sha256"
