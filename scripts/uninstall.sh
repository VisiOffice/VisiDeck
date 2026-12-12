#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
prefix=${PREFIX:-"$HOME/.local"}
source "$root/packaging/linux/files.sh"

rm -f -- "$prefix/bin/visideck" "$prefix/bin/vdeck" \
  "$prefix/share/applications/visideck.desktop" \
  "$prefix/share/icons/hicolor/scalable/apps/visideck.svg" \
  "$prefix/share/mime/packages/visideck.xml"
refresh_visideck_databases "$prefix"
printf 'Removed VisiDeck from %s\n' "$prefix"
