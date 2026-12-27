#!/bin/bash
# Builds Macord.app, a disk image and a zip in dist/.
# Usage: scripts/bundle.sh [version]
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:-$(cat VERSION)}"
APP=dist/Macord.app
rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"

swift build -c release --arch arm64 --product Macord
swift build -c release --arch arm64 --product MacordLogin
BIN="$(swift build -c release --arch arm64 --show-bin-path)"
cp "$BIN/Macord" "$APP/Contents/MacOS/"
cp "$BIN/MacordLogin" "$APP/Contents/Helpers/"
strip -x "$APP/Contents/MacOS/Macord" "$APP/Contents/Helpers/MacordLogin"

swift scripts/icon.swift dist/Macord.iconset
iconutil -c icns dist/Macord.iconset -o "$APP/Contents/Resources/Macord.icns"
sed "s/@VERSION@/$VERSION/g" scripts/Info.plist > "$APP/Contents/Info.plist"
plutil -lint -s "$APP/Contents/Info.plist"

# "-" signs without an identity. Set SIGN_IDENTITY to use a Developer ID.
codesign --force --sign "${SIGN_IDENTITY:--}" "$APP/Contents/Helpers/MacordLogin"
codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"

mkdir dist/image
cp -R "$APP" dist/image/
ln -s /Applications dist/image/Applications
hdiutil create -quiet -volname Macord -srcfolder dist/image -format ULFO -ov dist/Macord.dmg
ditto -c -k --keepParent "$APP" dist/Macord.zip
rm -rf dist/image dist/Macord.iconset
(cd dist && shasum -a 256 Macord.dmg Macord.zip > SHA256SUMS.txt)
du -sh "$APP" dist/Macord.dmg dist/Macord.zip
