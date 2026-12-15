#!/bin/bash
# Regenerates App/Resources/AppIcon.icns (and docs/icon.png, Windows/PortKnockingClient/PortKnocker.ico)
# from tools/make-icon.swift.
set -euo pipefail
cd "$(dirname "$0")/.."

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

swift tools/make-icon.swift "$tmp/AppIcon.iconset"
mkdir -p App/Resources
iconutil -c icns -o App/Resources/AppIcon.icns "$tmp/AppIcon.iconset"
mkdir -p ../docs
cp "$tmp/AppIcon.iconset/icon_256x256@2x.png" ../docs/icon.png   # used by README.md
# Windows icon: PNG images packed into an .ico file
python3 tools/png2ico.py ../Windows/PortKnockingClient/PortKnocker.ico \
  "$tmp/AppIcon.iconset/icon_16x16.png" "$tmp/AppIcon.iconset/icon_32x32.png" \
  "$tmp/AppIcon.iconset/icon_32x32@2x.png" "$tmp/AppIcon.iconset/icon_128x128.png" \
  "$tmp/AppIcon.iconset/icon_256x256.png"
echo "Wrote App/Resources/AppIcon.icns, docs/icon.png and the Windows .ico"
