#!/usr/bin/env bash
# Render the ribbon icons from their SVG sources.
#
#   scripts/icons.sh
#
# Each native/icons/src/<size>/<name>.svg (a black glyph on transparent,
# drawn on a <size> px grid) becomes native/icons/png/<size>/<name>@1x.png
# at <size> px and <name>@2x.png at twice that. Only the alpha channel
# matters: the app tints the glyph with the chrome's text colour. PNGs for
# sources that no longer exist are removed. The PNGs are committed, so a
# build does not need rsvg-convert; run this after changing an SVG.
#
#   RSVG_CONVERT   the rsvg-convert to use (default: rsvg-convert on PATH)
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
rsvg=${RSVG_CONVERT:-rsvg-convert}
if ! command -v "$rsvg" >/dev/null 2>&1; then
  echo "icons.sh: rsvg-convert not found (set RSVG_CONVERT)" >&2
  exit 1
fi

src="$root/native/icons/src"
png="$root/native/icons/png"
count=0
for dir in "$src"/*/; do
  size=$(basename "$dir")
  mkdir -p "$png/$size"
  for svg in "$dir"*.svg; do
    [[ -e "$svg" ]] || continue
    name=$(basename "$svg" .svg)
    for scale in 1 2; do
      px=$((size * scale))
      "$rsvg" --width "$px" --height "$px" --format png \
        --output "$png/$size/$name@${scale}x.png" "$svg"
    done
    count=$((count + 1))
  done
done

# Drop renders whose source is gone.
for out in "$png"/*/*.png; do
  [[ -e "$out" ]] || continue
  size=$(basename "$(dirname "$out")")
  name=$(basename "$out" .png)
  name=${name%@*}
  [[ -e "$src/$size/$name.svg" ]] || rm -f "$out"
done
echo "icons.sh: rendered $count icons"
