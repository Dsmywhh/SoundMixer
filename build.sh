#!/bin/bash
# Builds SoundMixer.app into ./build (ad-hoc signed, no Apple developer account needed).
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP="build/SoundMixer.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/SoundMixer "$APP/Contents/MacOS/SoundMixer"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"

echo "Built $(pwd)/$APP"
