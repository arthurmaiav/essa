#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
app="dist/essa.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .build/essa.iconset
cp Info.plist "$app/Contents/"
install -m 755 "$(swift build -c release --show-bin-path)/Essa" "$app/Contents/MacOS/essa"
swift Scripts/Icon.swift .build/essa.iconset
iconutil -c icns .build/essa.iconset -o "$app/Contents/Resources/essa.icns"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
