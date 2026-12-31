#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="dist/WindowShelf.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .build/WindowShelf.iconset
plutil -lint Resources/Info.plist
cp Resources/Info.plist "$app/Contents/"
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
xcrun swift Tools/Icon.swift .build/WindowShelf.iconset
iconutil -c icns .build/WindowShelf.iconset -o "$app/Contents/Resources/WindowShelf.icns"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -O -parse-as-library \
    Sources/*.swift -o "$app/Contents/MacOS/WindowShelf"
# The hardened runtime keeps other programs from loading code into the app,
# where it could use the Accessibility permission.
codesign --force --options runtime --sign "${CODE_SIGN_IDENTITY:--}" "$app"
codesign --verify --strict --verbose "$app"
echo "Built $app"
