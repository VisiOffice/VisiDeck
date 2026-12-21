#!/usr/bin/env bash
# Run the headless deck tests natively against the pinned Dagda and
# office-formats, then the save, load and open scenarios as js_wasm32.
#
#   ODIN                  the Odin compiler to use (default: odin on PATH)
#   DAGDA_REPO            see scripts/dagda.sh
#   OFFICE_FORMATS_REPO   see scripts/office-formats.sh
#   NODE         the Node.js that runs the js_wasm32 build (default: node
#                on PATH; without one the build still runs, the run is
#                reported as skipped)
#   VDECK_STATIC 1 builds the static vdeck (scripts/vdeck-static.sh, which
#                needs podman or docker) and runs it in a FROM scratch
#                container; CONTAINER picks the engine (default: podman)
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
"$root/scripts/dagda.sh"
"$root/scripts/office-formats.sh"
office="$root/.deps/office-formats"
mkdir -p "$root/build"
cd "$root"
for suite in deck edit_bridge export; do
  "${ODIN:-odin}" test "tests/$suite" -collection:dagda=.deps/dagda -collection:office=.deps/office-formats -out:"build/${suite}_test" -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true "$@"
done

if command -v pdftotext >/dev/null; then
  ODIN="${ODIN:-odin}" DAGDA_DIR="$root/.deps/dagda" OFFICE_FORMATS_DIR="$office" python3 tests/export_pdf/test_export_pdf.py
else
  echo "PDF CLI pdftotext test SKIPPED: 'pdftotext' was not found." >&2
fi

ODIN="${ODIN:-odin}" DAGDA_DIR="$root/.deps/dagda" OFFICE_FORMATS_DIR="$office" python3 tests/export_pptx/test_export_pptx.py

# The Windows editor and vdeck type-check here too, so a POSIX-only call
# shows up before the Windows build (.github/workflows/windows.yml) runs.
# A check does not link, so it needs nothing from Windows.
for define in VISIDECK_VDECK=false VISIDECK_VDECK=true; do
  "${ODIN:-odin}" check native -collection:dagda=.deps/dagda -collection:office=.deps/office-formats -target:windows_amd64 -define:"$define"
done

# vdeck, the command-line converter, built as the package builds it and
# run with no display.
ODIN="${ODIN:-odin}" DAGDA_DIR="$root/.deps/dagda" OFFICE_FORMATS_DIR="$office" "$root/scripts/native.sh" vdeck
python3 tests/vdeck/test_vdeck.py build/vdeck

# The static vdeck for server images must behave as build/vdeck does.
# Building it needs a container, so that is asked for with VDECK_STATIC=1;
# otherwise a build/vdeck-static already made from this commit is checked
# with env -i, which takes seconds, and one from another commit is skipped.
if [[ "${VDECK_STATIC:-}" == 1 ]]; then
  ODIN="${ODIN:-odin}" DAGDA_DIR="$root/.deps/dagda" OFFICE_FORMATS_DIR="$office" "$root/scripts/vdeck-static.sh"
  python3 tests/vdeck/test_vdeck_static.py build/vdeck build/vdeck-static --container "${CONTAINER:-podman}"
elif [[ -x build/vdeck-static ]]; then
  python3 tests/vdeck/test_vdeck_static.py build/vdeck build/vdeck-static --if-current
fi

# Hostile and broken .pptx files are refused, or imported within the
# importer's limits, without a crash, hang or leak. PPTX_HOSTILE_ASAN=1
# runs them again under -sanitize:address, which takes a few minutes.
ODIN="${ODIN:-odin}" DAGDA_DIR="$root/.deps/dagda" OFFICE_FORMATS_DIR="$office" python3 tests/pptx_hostile/run.py
if [[ "${PPTX_HOSTILE_ASAN:-}" == 1 ]]; then
  ODIN="${ODIN:-odin}" DAGDA_DIR="$root/.deps/dagda" OFFICE_FORMATS_DIR="$office" python3 tests/pptx_hostile/run.py --sanitize
fi

# The codec and the bridge's open must behave the same in the browser
# build. Extra arguments are for the native test runner and are not
# passed on.
"${ODIN:-odin}" build tests/codec_wasm -target:js_wasm32 -no-entry-point -collection:dagda=.deps/dagda -out:build/codec_scenario.wasm
node=${NODE:-node}
if command -v "$node" >/dev/null; then
  "$node" tests/codec_wasm/run.mjs build/codec_scenario.wasm
else
  echo "js_wasm32 scenarios SKIPPED: built, but '$node' was not found to run it." >&2
fi
