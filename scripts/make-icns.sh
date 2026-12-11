#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

ICONSET="Resources/AppIcon.iconset"
TMP_PNG="$(mktemp /tmp/slate-icon-XXXXXX.png)"
trap 'rm -f "$TMP_PNG"' EXIT

swift scripts/make-icon.swift "$TMP_PNG"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"

for sz in 16 32 128 256 512; do
  sips -z $sz $sz "$TMP_PNG" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
  sz2=$((sz * 2))
  sips -z $sz2 $sz2 "$TMP_PNG" --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
done

iconutil -c icns "$ICONSET" -o Resources/AppIcon.icns
rm -rf "$ICONSET"
echo "Generated Resources/AppIcon.icns"
