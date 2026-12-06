#!/usr/bin/env bash
# One-command runner for #12 set-up: builds the weekly-update generator/verifier,
# writes build/beta/weekly-update/weekly-update.{vdeck,pdf,pptx} (+ notes PDF),
# verifies LibreOffice opens the PPTX without a repair prompt, and verifies
# VisiDeck PPTX reimport keeps text, styles, alignments, and speaker notes.
#
#   ODIN         Odin compiler (default: odin on PATH)
#   DAGDA_REPO   optional local Dagda clone (for scripts/dagda.sh)
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
"$root/scripts/dagda.sh"
dagda="$root/.deps/dagda"
odin=${ODIN:-odin}
out="$root/build/beta/weekly-update"
mkdir -p "$out"

tool="$out/weekly-update"
"$odin" build "$root/tests/beta/weekly_update" -collection:dagda="$dagda" -out:"$tool"

exec python3 "$root/tests/beta/check_weekly_update.py" --tool "$tool" --out-dir "$out"
