#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
prefix=${PREFIX:-"$HOME/.local"}
source "$root/packaging/linux/files.sh"

if [[ -z "${DAGDA_DIR:-}" ]]; then
  "$root/scripts/dagda.sh"
  export DAGDA_DIR="$root/.deps/dagda"
fi
if [[ -z "${ODIN:-}" ]]; then
  bash "$DAGDA_DIR/scripts/setup-odin.sh"
  export ODIN="$DAGDA_DIR/scripts/odin.sh"
fi

"$root/scripts/native.sh" build
install_visideck_files "$root" "$prefix"
refresh_visideck_databases "$prefix"
printf 'Installed VisiDeck in %s\n' "$prefix"
