#!/bin/zsh
# Rebuilds Vexi/Resources/AppIcon.icns from Design/AppIcon-1024.png.
# To redraw that PNG first: swift Scripts/render-app-icon.swift Design/AppIcon-1024.png
set -euo pipefail
cd "${0:A:h}/.."
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

ICONSET="$WORK/AppIcon.iconset"
mkdir "$ICONSET"
for points in 16 32 128 256 512; do
  sips -z $points $points Design/AppIcon-1024.png --out "$ICONSET/icon_${points}x${points}.png" >/dev/null
  double=$((points * 2))
  sips -z $double $double Design/AppIcon-1024.png --out "$ICONSET/icon_${points}x${points}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o Vexi/Resources/AppIcon.icns
echo "==> Vexi/Resources/AppIcon.icns"
