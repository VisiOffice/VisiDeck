#!/usr/bin/env bash
# Render the application icon from packaging/linux/visideck.svg, and the
# 16 px icon from packaging/icons/visideck-16.svg (a simpler drawing that
# stays sharp at that size).
#
#   scripts/app-icon.sh
#
# Writes packaging/icons/visideck-<size>.png at every size the package
# manifest (packaging/package.json) lists, and packaging/windows/visideck.ico
# from the PNGs of 256 px and below, which the Windows build embeds in
# visideck.exe (packaging/windows/visideck.rc). The PNGs and the .ico are
# committed, so a build needs neither rsvg-convert nor this script; run it
# after changing the SVG.
#
#   RSVG_CONVERT   the rsvg-convert to use (default: rsvg-convert on PATH)
#   DAGDA_DIR      a Dagda checkout (default: .deps/dagda, see scripts/dagda.sh)
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
rsvg=${RSVG_CONVERT:-rsvg-convert}
if ! command -v "$rsvg" >/dev/null 2>&1; then
  echo "app-icon.sh: rsvg-convert not found (set RSVG_CONVERT)" >&2
  exit 1
fi
if [[ -z "${DAGDA_DIR:-}" ]]; then
  "$root/scripts/dagda.sh"
  DAGDA_DIR="$root/.deps/dagda"
fi

svg="$root/packaging/linux/visideck.svg"
out="$root/packaging/icons"
mkdir -p "$out"
"$rsvg" --width 16 --height 16 --format png --output "$out/visideck-16.png" "$out/visideck-16.svg"
for size in 32 48 64 128 256 512; do
  "$rsvg" --width "$size" --height "$size" --format png --output "$out/visideck-$size.png" "$svg"
done

# The same .ico writer the packager uses for the installer and shortcuts.
PYTHONPATH="$DAGDA_DIR/scripts" python3 -I -c '
import sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
from dagda_package.icons import write_ico
out = Path(sys.argv[2])
write_ico({s: out / f"visideck-{s}.png" for s in (16, 32, 48, 64, 128, 256)}, Path(sys.argv[3]))
' "$DAGDA_DIR/scripts" "$out" "$root/packaging/windows/visideck.ico"
echo "app-icon.sh: wrote $out/visideck-*.png and packaging/windows/visideck.ico"
