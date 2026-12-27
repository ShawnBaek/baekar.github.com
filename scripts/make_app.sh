#!/bin/sh
# Builds BaekAR.app (macOS). Start it with `open`, so that macOS asks for the
# camera on behalf of BaekAR and not of the terminal:
#   scripts/make_app.sh && open dist/BaekAR.app --args --window Safari
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product BaekARApp
app=dist/BaekAR.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/BaekARApp" "$app/Contents/MacOS/BaekAR"
cp Info.plist "$app/Contents/Info.plist"
cp assets/marker/baekar.png "$app/Contents/Resources/"
codesign --force --sign - "$app"
echo "$app"
