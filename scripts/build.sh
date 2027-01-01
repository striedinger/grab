#!/bin/zsh
# Builds build/Grab.app. With --install, also puts it in Applications and opens it.
set -euo pipefail
cd "${0:A:h}/.."
[[ $# -eq 0 || "$1" == "--install" ]] || { echo "usage: scripts/build.sh [--install]" >&2; exit 2; }

swift build -c release --product Grab
app=build/Grab.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Grab" "$app/Contents/MacOS/"
strip -rSTx "$app/Contents/MacOS/Grab"
cp Resources/Info.plist "$app/Contents/"
cp Resources/Grab.icns "$app/Contents/Resources/"
# A stable identity lets macOS remember the Screen Recording permission between builds.
id=$(security find-identity -v -p codesigning | awk '/Apple Development|Developer ID/ {print $2; exit}')
codesign --force --sign "${id:--}" "$app"
du -sh "$app"

if [[ "${1:-}" == "--install" ]]; then
  to="${INSTALL_DIR:-/Applications}/Grab.app"
  if pgrep -xq Grab; then echo "Grab is open. Quit it from its menu, then run this again." >&2; exit 1; fi
  rm -rf "$to"
  ditto "$app" "$to"
  open "$to"
  echo "Installed $to"
fi
