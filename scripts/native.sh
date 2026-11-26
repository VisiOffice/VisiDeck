#!/usr/bin/env bash
# Build or test the Linux native window.
#
#   scripts/native.sh test    test the window's deck wiring, then drive the
#                             running window and a separate dagda-client
#   scripts/native.sh build   build build/visideck
#
#   ODIN                  the Odin compiler to use (default: odin on PATH)
#   DAGDA_DIR             a Dagda checkout to build against
#                         (default: .deps/dagda, see scripts/dagda.sh)
#   SDL_VIDEODRIVER       video driver for the running window (default: dummy)
#   VISIDECK_CAPTURE_DIR  if set, the acceptance run saves its PNGs there
#
# Needs SDL3, FreeType and a sans-serif TrueType font, as Dagda's SDL
# host does, and python3 for the acceptance run. Set DAGDA_FONT to use a
# particular font file.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
if [[ -z "${DAGDA_DIR:-}" ]]; then
  "$root/scripts/dagda.sh"
  DAGDA_DIR="$root/.deps/dagda"
fi
odin=${ODIN:-odin}
mkdir -p "$root/build"
cd "$root"

case "${1:-}" in
  test)
    shift
    "$odin" test native -collection:dagda="$DAGDA_DIR" -out:build/native_test \
      -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true "$@"
    "$odin" build native -collection:dagda="$DAGDA_DIR" -out:build/visideck "$@"
    "$odin" build "$DAGDA_DIR/examples/dagda-client" -collection:dagda="$DAGDA_DIR" -out:build/dagda-client
    "$odin" build tests/native_window/measure -collection:dagda="$DAGDA_DIR" -out:build/measure
    export SDL_VIDEODRIVER="${SDL_VIDEODRIVER:-dummy}"
    export SDL_RENDER_DRIVER="${SDL_RENDER_DRIVER:-software}"
    exec python3 tests/native_window/acceptance.py build/visideck build/dagda-client build/measure \
      ${VISIDECK_CAPTURE_DIR:+"$VISIDECK_CAPTURE_DIR"}
    ;;
  build)
    shift
    exec "$odin" build native -collection:dagda="$DAGDA_DIR" -out:build/visideck "$@"
    ;;
  *)
    echo "usage: scripts/native.sh test|build [odin flags]" >&2
    exit 2
    ;;
esac
