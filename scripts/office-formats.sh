#!/usr/bin/env bash
# Fetch the pinned office-formats revision into .deps/office-formats: the
# hardened ZIP, OPC and XML readers every .pptx import and export goes
# through. The checkout is a read-only dependency: nothing in this
# repository writes to it.
#
#   OFFICE_FORMATS_REPO   where to clone from (a URL or a local clone)
set -euo pipefail

commit=743417fc6816ddfc4264e10467f8b09b8416614b
repo=${OFFICE_FORMATS_REPO:-https://github.com/VisiOffice/office-formats.git}
root=$(cd "$(dirname "$0")/.." && pwd)
dest="$root/.deps/office-formats"

if [[ -e "$dest/.git" ]] && [[ "$(git -C "$dest" rev-parse HEAD 2>/dev/null)" == "$commit" ]]; then
  exit 0
fi

rm -rf "$dest"
mkdir -p "$root/.deps"
git clone --quiet --no-checkout "$repo" "$dest"
git -C "$dest" -c advice.detachedHead=false checkout --quiet --detach "$commit"
echo "office-formats $commit ready in .deps/office-formats" >&2
