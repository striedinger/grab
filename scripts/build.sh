#!/bin/zsh
# Builds build/Grab.app
set -euo pipefail
cd "${0:A:h}/.."
swift build -c release --product Grab
app=build/Grab.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/Grab" "$app/Contents/MacOS/"
strip -x "$app/Contents/MacOS/Grab"
cp Resources/Info.plist "$app/Contents/"
# A stable identity lets macOS remember the Screen Recording permission between builds.
id=$(security find-identity -v -p codesigning | awk '/Apple Development|Developer ID/ {print $2; exit}')
codesign --force --sign "${id:--}" "$app"
du -sh "$app"
