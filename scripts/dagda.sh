#!/usr/bin/env bash
# Fetch the pinned Dagda revision into .deps/dagda. The checkout is a
# read-only dependency: nothing in this repository writes to it.
#
#   DAGDA_REPO   where to clone from (a URL or a local clone)
set -euo pipefail

commit=12f7eccc6be56e2bbbabf6eca9b0fd01d0a8bbff
repo=${DAGDA_REPO:-https://github.com/dagda-framework/dagda.git}
root=$(cd "$(dirname "$0")/.." && pwd)
dest="$root/.deps/dagda"

if [[ -d "$dest/.git" ]] && [[ "$(git -C "$dest" rev-parse HEAD 2>/dev/null)" == "$commit" ]]; then
  exit 0
fi

rm -rf "$dest"
mkdir -p "$root/.deps"
git clone --quiet --no-checkout "$repo" "$dest"
git -C "$dest" -c advice.detachedHead=false checkout --quiet --detach "$commit"
echo "Dagda $commit ready in .deps/dagda" >&2
