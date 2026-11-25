#!/usr/bin/env bash
# Run the headless deck tests natively against the pinned Dagda.
#
#   ODIN         the Odin compiler to use (default: odin on PATH)
#   DAGDA_REPO   see scripts/dagda.sh
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
"$root/scripts/dagda.sh"
mkdir -p "$root/build"
cd "$root"
exec "${ODIN:-odin}" test tests/deck -collection:dagda=.deps/dagda -out:build/deck_test -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true "$@"
