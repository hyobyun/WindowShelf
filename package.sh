#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
app="dist/WindowShelf.app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
name="WindowShelf-$version-$(uname -m)"
stage=$(mktemp -d .build/dmg.XXXXXX)
chmod 755 "$stage"
ditto "$app" "$stage/WindowShelf.app"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -ov -volname WindowShelf -fs HFS+ -srcfolder "$stage" \
    -format UDZO "dist/$name.dmg"
hdiutil verify -quiet "dist/$name.dmg"
ditto -c -k --keepParent --norsrc "$app" "dist/$name.zip"
cd dist
shasum -a 256 "$name.dmg" "$name.zip" > SHA256SUMS
cat SHA256SUMS
