#!/bin/sh
# Renders macos/AppIcon.svg into macos/Footy.icns. Run it after editing the
# SVG and commit both files; the build only copies the .icns.
#
# usage: tools/make-app-icon.sh   (needs rsvg-convert: brew install librsvg)
set -eu

cd "$(dirname "$0")/.."
command -v rsvg-convert >/dev/null || { echo "rsvg-convert not found (brew install librsvg)" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
iconset=$tmp/Footy.iconset
mkdir "$iconset"

for size in 16 32 128 256 512; do
	rsvg-convert -w "$size" -h "$size" macos/AppIcon.svg -o "$iconset/icon_${size}x${size}.png"
	rsvg-convert -w $((size * 2)) -h $((size * 2)) macos/AppIcon.svg -o "$iconset/icon_${size}x${size}@2x.png"
done
iconutil -c icns -o macos/Footy.icns "$iconset"
