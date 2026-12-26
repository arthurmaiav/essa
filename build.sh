#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
app="dist/stillroom.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .build/stillroom.iconset
cp Info.plist "$app/Contents/"
install -m 755 "$(swift build -c release --show-bin-path)/Stillroom" "$app/Contents/MacOS/stillroom"
swift Scripts/Icon.swift .build/stillroom.iconset
iconutil -c icns .build/stillroom.iconset -o "$app/Contents/Resources/stillroom.icns"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
