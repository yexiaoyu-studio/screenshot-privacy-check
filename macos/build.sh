#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
# The destination must not exist; each build writes only to this new folder.
out="${1:-}"
if [[ -z "$out" ]]; then
  out="$(mktemp -d "${TMPDIR:-/tmp}/privacy-build.XXXXXXXX")"
else
  mkdir -m 700 -- "$out"
fi
out="$(cd "$out" && pwd -P)"
app="$out/发截图前.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$out/cache"
cp "Info.plist" "$app/Contents/Info.plist"
/bin/bash Resources/build-icon.sh "$app/Contents/Resources/AppIcon.icns" "$out/icon"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
xcrun swiftc -O -swift-version 5 -module-cache-path "$out/cache" \
  -target "$(uname -m)-apple-macos13.0" \
  Sources/Engine.swift Sources/Model.swift Sources/PrivacyWindow.swift Sources/Verify.swift \
  -o "$app/Contents/MacOS/PrivacyCheck"
/usr/bin/codesign --force --sign - --timestamp=none "$app"
/usr/bin/codesign --verify --strict "$app"
printf '\nApplication: %s\n' "$app"

