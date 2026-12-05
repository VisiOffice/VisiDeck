#!/usr/bin/env bash
# Run from any directory. Uses the same build inputs as scripts/install.sh.
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export PREFIX="$scratch/install prefix"
export XDG_DATA_HOME="$PREFIX/share"
export XDG_CACHE_HOME="$scratch/cache"
export XDG_STATE_HOME="$scratch/state"
export XDG_CONFIG_HOME="$scratch/config"
desktop="$PREFIX/share/applications/visideck.desktop"
icon="$PREFIX/share/icons/hicolor/scalable/apps/visideck.svg"
mime="$PREFIX/share/mime"
definition="$mime/packages/visideck.xml"

"$root/scripts/install.sh"
[[ -x "$PREFIX/bin/visideck" && -s "$icon" ]]
if command -v desktop-file-validate >/dev/null; then
  desktop-file-validate "$desktop"
fi
python3 - "$desktop" "$definition" "$icon" <<'PY'
import configparser
import sys
import xml.etree.ElementTree as ET

entry_file, mime_file, icon_file = sys.argv[1:]
config = configparser.ConfigParser(interpolation=None)
config.optionxform = str
with open(entry_file, encoding="utf-8") as stream:
    config.read_file(stream)
entry = config["Desktop Entry"]
assert entry["Type"] == "Application" and entry["Exec"] == "visideck %f"
assert entry["Icon"] == "visideck" and "application/x-visideck" in entry["MimeType"].split(";")
assert ET.parse(icon_file).getroot().tag == "{http://www.w3.org/2000/svg}svg"

namespace = {"m": "http://www.freedesktop.org/standards/shared-mime-info"}
root = ET.parse(mime_file).getroot()
assert root.tag == "{%s}mime-info" % namespace["m"]
mime = root.find("m:mime-type[@type='application/x-visideck']", namespace)
assert mime is not None
assert [g.get("pattern") for g in mime.findall("m:glob", namespace)] == ["*.vdeck", "*.visideck"]
assert mime.find("m:magic/m:match[@type='string'][@offset='0'][@value='VISIDECK']", namespace) is not None
PY
if command -v update-desktop-database >/dev/null; then
  grep -Fqx 'application/x-visideck=visideck.desktop;' "$PREFIX/share/applications/mimeinfo.cache"
fi
fixture="$root/tests/fixtures/four-slides-v1.vdeck"
if command -v update-mime-database >/dev/null; then
  grep -Fqx '50:application/x-visideck:*.vdeck' "$mime/globs2"
  grep -Fqx '49:application/x-visideck:*.visideck' "$mime/globs2"
  python3 - "$mime/magic" <<'PYMAGIC'
from pathlib import Path
import sys

assert b"[50:application/x-visideck]\n>0=\x00\x08VISIDECK\n" in Path(sys.argv[1]).read_bytes()
PYMAGIC
  if command -v gio >/dev/null; then
    cp -- "$fixture" "$scratch/extensionless"
    LC_ALL=C gio info -a standard::content-type "$scratch/extensionless" | grep -Fq 'standard::content-type: application/x-visideck'
  fi
fi

docs=("$scratch/First deck.vdeck" "$scratch/Legacy deck.visideck")
export PATH="$PREFIX/bin:$PATH"
for doc in "${docs[@]}"; do
  cp -- "$fixture" "$doc"
  SDL_VIDEODRIVER=dummy SDL_RENDER_DRIVER=software visideck "$doc" --control-stdin <<< quit
done
touch "$PREFIX/bin/keep"
"$root/scripts/uninstall.sh"
for file in "$PREFIX/bin/visideck" "$desktop" "$icon" "$definition"; do
  [[ ! -e "$file" ]]
done
for doc in "${docs[@]}"; do
  cmp -- "$fixture" "$doc"
done
[[ -f "$PREFIX/bin/keep" ]]
for cache in "$mime/globs2" "$PREFIX/share/applications/mimeinfo.cache"; do
  if [[ -f "$cache" ]] && grep -Fq application/x-visideck "$cache"; then
    echo "VisiDeck association survived removal in $cache" >&2
    exit 1
  fi
done
echo 'Install, file launch, desktop and MIME registration, and uninstall passed.'
