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
[[ -x "$PREFIX/bin/visideck" && -x "$PREFIX/bin/vdeck" && -s "$icon" ]]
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

# The installed vdeck converts with no display at all.
want_vdeck="vdeck $(git -C "$root" describe --tags 2>/dev/null || echo 0.1.0-alpha)"
[[ "$(env -u DISPLAY -u WAYLAND_DISPLAY -u SDL_VIDEODRIVER vdeck --version)" == "$want_vdeck" ]]
env -u DISPLAY -u WAYLAND_DISPLAY -u SDL_VIDEODRIVER vdeck convert "$fixture" --to png --width 320 -o "$scratch/slide.png"
python3 - "$scratch/slide.png" <<'PYPNG'
import struct, sys
data = open(sys.argv[1], "rb").read()
assert data[:8] == b"\x89PNG\r\n\x1a\n"
assert struct.unpack(">II", data[16:24]) == (320, 180)
PYPNG

# Verify the installed binary's About VisiDeck build ID carries the real git commit and Dagda version.
if [[ -z "${DAGDA_DIR:-}" ]]; then
  DAGDA_DIR="$root/.deps/dagda"
fi
if [[ -z "${ODIN:-}" ]]; then
  ODIN="$DAGDA_DIR/scripts/odin.sh"
fi
"$ODIN" build "$DAGDA_DIR/examples/dagda-client" -collection:dagda="$DAGDA_DIR" -out:"$scratch/dagda-client"
want_version=$(git -C "$root" describe --tags 2>/dev/null || echo 0.1.0-alpha)
want_commit=$(git -C "$root" rev-parse --short HEAD)
want_dagda=$(git -C "$DAGDA_DIR" rev-parse --short HEAD)
python3 - "$PREFIX/bin/visideck" "$scratch/dagda-client" "$scratch/about.sock" "$want_version" "$want_commit" "$want_dagda" <<'PYABOUT'
import json, os, subprocess, sys
binary, client, sock, want_version, want_commit, want_dagda = sys.argv[1:7]
env = {**os.environ, "SDL_VIDEODRIVER": "dummy", "SDL_RENDER_DRIVER": "software"}
proc = subprocess.Popen([binary, "--socket", sock, "--control-stdin"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1, env=env)
try:
    ready = proc.stdout.readline().strip()
    assert ready == f"Listening {sock}", ready
    def inspect():
        out = subprocess.check_output([client, sock, "inspect"], text=True, timeout=15).strip().splitlines()[-1]
        return json.loads(out)["elements"]
    def one(role):
        found = [e for e in inspect() if e["role"] == role]
        assert len(found) == 1, (role, found)
        return found[0]
    about_cmd = one("help.about")
    subprocess.check_output([client, sock, "invoke", str(about_cmd["id"]), "activate"], text=True, timeout=15)
    build_id = one("help.about_build_id")["text"]
    assert f"VisiDeck {want_version}" in build_id, (want_version, build_id)
    assert "0.1.0-beta" not in build_id, build_id
    assert want_commit in build_id, (want_commit, build_id)
    assert want_dagda in build_id, (want_dagda, build_id)
    assert __import__("re").search(r"format v[0-9]+\)$", build_id), build_id
    print(f"Verified installed About build ID: {build_id}")
    proc.stdin.write("quit\n"); proc.stdin.flush()
    assert proc.wait(timeout=10) == 0
finally:
    if proc.poll() is None:
        proc.kill()
PYABOUT
touch "$PREFIX/bin/keep"
"$root/scripts/uninstall.sh"
for file in "$PREFIX/bin/visideck" "$PREFIX/bin/vdeck" "$desktop" "$icon" "$definition"; do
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
