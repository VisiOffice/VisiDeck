#!/usr/bin/env bash
# One-command runner for #13: builds the normal VisiDeck binary + dagda-client,
# generates the reproducible 100-slide picture deck into build/beta/, and runs
# the timing, memory, autosave-latency, and SIGKILL recovery benchmark.
#
#   ODIN              Odin compiler (default: odin on PATH)
#   DAGDA_REPO        optional local Dagda clone (for scripts/dagda.sh)
#   SDL_VIDEODRIVER   SDL video driver (default: dummy)
#   SDL_RENDER_DRIVER SDL render driver (default: software)
#   SEED              fixed generator seed (default: 20261206)
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
"$root/scripts/dagda.sh"
dagda="$root/.deps/dagda"
odin=${ODIN:-odin}
out="$root/build/beta"
mkdir -p "$out"

"$odin" build "$root/native" -collection:dagda="$dagda" -out:"$out/visideck"
"$odin" build "$dagda/examples/dagda-client" -collection:dagda="$dagda" -out:"$out/dagda-client"

seed=${SEED:-20261206}
deck="$out/picture-deck-100.vdeck"
manifest="$out/picture-deck-100.json"
python3 "$root/tests/beta/generate_picture_deck.py" --seed "$seed" --out "$deck" --manifest "$manifest"

export SDL_VIDEODRIVER="${SDL_VIDEODRIVER:-dummy}"
export SDL_RENDER_DRIVER="${SDL_RENDER_DRIVER:-software}"
export DAGDA_CARET_BLINK="${DAGDA_CARET_BLINK:-0}"

exec python3 "$root/tests/beta/measure_picture_deck.py" \
  --binary "$out/visideck" \
  --client "$out/dagda-client" \
  --deck "$deck" \
  --manifest "$manifest" \
  --report "$out/picture-bench-report.json"
