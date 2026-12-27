#!/usr/bin/env bash
# Build or test the Linux native window.
#
#   scripts/native.sh test    test the window's deck wiring, then drive the
#                             running window and a separate dagda-client
#                             (includes Present keys and menu visibility)
#   scripts/native.sh build   build build/visideck and build/vdeck
#   scripts/native.sh vdeck   build only build/vdeck, the command-line tool
#   scripts/native.sh vdeck-object <file.o>
#                             build vdeck as one object file, for
#                             scripts/vdeck-static.sh to link statically
#   scripts/native.sh windows build build/visideck.exe on Windows: a
#                             GUI-subsystem program (no console window)
#                             with the app icon of packaging/windows/
#                             visideck.rc built in. Run it from Git Bash
#                             with ODIN set to the pinned odin.exe; see
#                             docs/windows.md
#
# test never writes build/visideck. It builds its own executables under
# build/acceptance: visideck-acceptance, which has the test-only
# --test-add-slide flag, and visideck, built exactly as build does, to
# check that the normal executable has no such flag.
#
#   ODIN                  the Odin compiler to use (default: odin on PATH)
#   DAGDA_DIR             a Dagda checkout to build against
#                         (default: .deps/dagda, see scripts/dagda.sh)
#   OFFICE_FORMATS_DIR    an office-formats checkout to build against
#                         (default: .deps/office-formats, see
#                         scripts/office-formats.sh)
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
if [[ -z "${OFFICE_FORMATS_DIR:-}" ]]; then
  "$root/scripts/office-formats.sh"
  OFFICE_FORMATS_DIR="$root/.deps/office-formats"
fi
odin=${ODIN:-odin}
mkdir -p "$root/build"
cd "$root"

version=$(git -C "$root" describe --tags 2>/dev/null || echo 0.1.0-alpha)
commit=$(git -C "$root" rev-parse --short HEAD 2>/dev/null || echo unknown)
dagda_tag=$(git -C "$DAGDA_DIR" describe --tags --exact-match 2>/dev/null || true)
dagda_sha=$(git -C "$DAGDA_DIR" rev-parse --short HEAD 2>/dev/null || echo unknown)
if [[ -n "$dagda_tag" ]]; then
  dagda_ver="${dagda_tag} (${dagda_sha})"
else
  dagda_ver="$dagda_sha"
fi
build_defines=(
  # office-formats reads and writes every .pptx (export/pptx_import.odin).
  "-collection:office=$OFFICE_FORMATS_DIR"
  # Leave out Dagda's bundled Inter. Without it every host, including
  # the one PNG export builds, uses the system face as before: slide text
  # that names no family, Present's bullet wrapping and the chrome metrics
  # in native/chrome_text.odin all assume that face.
  "-define:DAGDA_BUNDLED_FONT=false"
  "-define:VISIDECK_VERSION=$version"
  "-define:VISIDECK_COMMIT=$commit"
  "-define:VISIDECK_DAGDA_VERSION=$dagda_ver"
)

release_flags=(-o:speed "${build_defines[@]}")
# vdeck is the same package with a different entry point (native/vdeck.odin).
vdeck_flags=("${release_flags[@]}" -define:VISIDECK_VDECK=true)

case "${1:-}" in
  test)
    shift
    "$odin" test native -collection:dagda="$DAGDA_DIR" -out:build/native_test \
      -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true "${build_defines[@]}" "$@"
    out=build/acceptance
    mkdir -p "$out"
    "$odin" build native -collection:dagda="$DAGDA_DIR" -out:"$out/visideck-acceptance" \
      -define:VISIDECK_TEST_ADD_SLIDE=true \
      -define:VISIDECK_PRESENT_CONTROLS_TIMEOUT_MS=1500 "${build_defines[@]}" "$@"
    "$odin" build native -collection:dagda="$DAGDA_DIR" -out:"$out/visideck" "${release_flags[@]}" "$@"
    "$odin" build "$DAGDA_DIR/examples/dagda-client" -collection:dagda="$DAGDA_DIR" -out:"$out/dagda-client"
    # measure must use the app's face, so it shares DAGDA_BUNDLED_FONT=false.
    "$odin" build tests/native_window/measure -collection:dagda="$DAGDA_DIR" -out:"$out/measure" -define:DAGDA_BUNDLED_FONT=false
    export SDL_VIDEODRIVER="${SDL_VIDEODRIVER:-dummy}"
    export SDL_RENDER_DRIVER="${SDL_RENDER_DRIVER:-software}"
    # A steady caret, so screenshots do not depend on the blink phase.
    export DAGDA_CARET_BLINK="${DAGDA_CARET_BLINK:-0}"
    exec python3 tests/native_window/acceptance.py "$out/visideck-acceptance" "$out/visideck" \
      "$out/dagda-client" "$out/measure" \
      ${VISIDECK_CAPTURE_DIR:+"$VISIDECK_CAPTURE_DIR"}
    ;;
  build)
    shift
    "$odin" build native -collection:dagda="$DAGDA_DIR" -out:build/visideck "${release_flags[@]}" "$@"
    exec "$odin" build native -collection:dagda="$DAGDA_DIR" -out:build/vdeck "${vdeck_flags[@]}" "$@"
    ;;
  vdeck)
    shift
    exec "$odin" build native -collection:dagda="$DAGDA_DIR" -out:build/vdeck "${vdeck_flags[@]}" "$@"
    ;;
  vdeck-object)
    shift
    out=${1:?usage: scripts/native.sh vdeck-object <file.o> [odin flags]}
    shift
    exec "$odin" build native -collection:dagda="$DAGDA_DIR" -out:"$out" -build-mode:obj "${vdeck_flags[@]}" "$@"
    ;;
  windows)
    shift
    # /STACK: Windows gives threads 1 MiB of stack by default, Linux 8 MiB.
    # Opening a deck keeps large values on the stack and overflowed 1 MiB
    # (exit 0xC00000FD), so Windows threads get the same 8 MiB as Linux.
    exec "$odin" build native -collection:dagda="$DAGDA_DIR" -out:build/visideck.exe "${release_flags[@]}" \
      -subsystem:windows -resource:packaging/windows/visideck.rc \
      -extra-linker-flags:/STACK:8388608 "$@"
    ;;
  *)
    echo "usage: scripts/native.sh test|build|vdeck|vdeck-object|windows [odin flags]" >&2
    exit 2
    ;;
esac
