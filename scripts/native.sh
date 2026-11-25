#!/usr/bin/env bash
# Build or test the Linux native window.
#
#   scripts/native.sh test    run native/ tests through a real SDL window
#   scripts/native.sh build   build build/visideck
#
#   ODIN                  the Odin compiler to use (default: odin on PATH)
#   DAGDA_DIR             a Dagda checkout to build against
#                         (default: .deps/dagda, see scripts/dagda.sh)
#   SDL_VIDEODRIVER       video driver for the tests (default: offscreen)
#   VISIDECK_CAPTURE_DIR  if set, the tests save PNGs of the window there
#
# Needs SDL3, FreeType and a sans-serif TrueType font, as Dagda's SDL
# host does. Set DAGDA_FONT to use a particular font file.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
if [[ -z "${DAGDA_DIR:-}" ]]; then
  "$root/scripts/dagda.sh"
  DAGDA_DIR="$root/.deps/dagda"
fi
mkdir -p "$root/build"
cd "$root"

case "${1:-}" in
  test)
    shift
    export SDL_VIDEODRIVER="${SDL_VIDEODRIVER:-offscreen}"
    export SDL_RENDER_DRIVER="${SDL_RENDER_DRIVER:-software}"
    if [[ -n "${VISIDECK_CAPTURE_DIR:-}" ]]; then
      mkdir -p "$VISIDECK_CAPTURE_DIR"
    fi
    # One SDL window at a time: the tests share SDL's global state.
    exec "${ODIN:-odin}" test native -collection:dagda="$DAGDA_DIR" -out:build/native_test \
      -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true "$@"
    ;;
  build)
    shift
    exec "${ODIN:-odin}" build native -collection:dagda="$DAGDA_DIR" -out:build/visideck "$@"
    ;;
  *)
    echo "usage: scripts/native.sh test|build [odin flags]" >&2
    exit 2
    ;;
esac
