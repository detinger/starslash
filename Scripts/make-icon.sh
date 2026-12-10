#!/usr/bin/env bash
# Builds the app icon from its vector source:
#   StarSlash-icon.svg  →  StarSlash-icon.png (1024 px master)  →  StarSlash.icns
#
# The SVG must already be drawn on the macOS icon grid: the tile is Apple's continuous-corner
# rounded rectangle, 824/1024 of the canvas, centred, with a 22.5 % corner radius (on the SVG's
# 2000-unit canvas: x/y 195.3125, size 1609.375, radius 362.109). macOS 26+ shows an .icns at
# full size only when its outline matches that shape; otherwise it shrinks the artwork onto a gray
# plate. Even a matching .icns gets the plate at 16 and 32 px (as every .icns app does); only an
# Icon Composer icon compiled into Assets.car avoids that.
#
# Rendering uses Quick Look (WebKit), which handles the SVG's blend modes and embedded texture;
# transparency is recovered from one rendering over black and one over white. Each icns size is
# then rasterised at its own resolution with Apple's tile shape, so the outline is crisp.
#
# Usage: Scripts/make-icon.sh [edge-colour-hex]   (default 355C9F, the rim's mid blue)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SVG="$ROOT/StarSlash-icon.svg"
EDGE="${1:-355C9F}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/starslash-icon.XXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT

[[ -f "$SVG" ]] || { echo "error: $SVG not found" >&2; exit 1; }

swiftc -O -o "$WORK/IconTools" "$ROOT/Scripts/IconTools.swift"

for backdrop in black white; do
  colour=$([[ $backdrop == black ]] && echo "#000000" || echo "#FFFFFF")
  # A full-canvas rectangle right after the opening <svg …> tag, under everything else.
  perl -0pe "s/(<svg\\b[^>]*>)/\$1\\n<rect width=\"100%\" height=\"100%\" fill=\"$colour\"\\/>/" "$SVG" > "$WORK/icon-$backdrop.svg"
  qlmanage -t -s 1024 -o "$WORK" "$WORK/icon-$backdrop.svg" >/dev/null
  [[ -f "$WORK/icon-$backdrop.svg.png" ]] || { echo "error: Quick Look did not render $backdrop" >&2; exit 1; }
done

"$WORK/IconTools" matte "$WORK/icon-black.svg.png" "$WORK/icon-white.svg.png" "$WORK/master.png"
"$WORK/IconTools" measure "$WORK/master.png"
"$WORK/IconTools" iconset "$WORK/master.png" "$WORK/StarSlash.iconset" "$EDGE"
iconutil -c icns "$WORK/StarSlash.iconset" -o "$WORK/StarSlash.icns"

cp "$WORK/master.png" "$ROOT/StarSlash-icon.png"
cp "$WORK/StarSlash.icns" "$ROOT/StarSlash.icns"
echo "wrote StarSlash-icon.png and StarSlash.icns"
