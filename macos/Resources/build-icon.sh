#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out="$1"
work="$2"
mkdir -p "$work/AppIcon.iconset"
xcrun swift -module-cache-path "$work" render-icon.swift AppIcon.svg "$work/AppIcon.png"
for size in 16 32 128 256 512; do
    /usr/bin/sips -z "$size" "$size" "$work/AppIcon.png" --out "$work/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
    double=$((size*2))
    /usr/bin/sips -z "$double" "$double" "$work/AppIcon.png" --out "$work/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
/usr/bin/iconutil -c icns "$work/AppIcon.iconset" -o "$out"

