#!/usr/bin/env bash
# Build build/vdeck-static: vdeck as one static x86_64 Linux executable, for
# server images that have no libc, no shared libraries, no fonts and no shell.
#
#   scripts/vdeck-static.sh
#
# The Odin code is compiled here by the pinned Odin, as scripts/native.sh
# vdeck compiles it, but to one object file (native.sh vdeck-object). That
# is linked with musl, SDL3 and FreeType in an Alpine container pinned by
# digest; SDL3 and FreeType are built in it from release tarballs whose
# SHA-256 is checked below. Nothing of this machine's own libraries goes
# into the executable. Dagda's foreign imports name "system:SDL3" and
# "system:freetype", which are plain -lSDL3 and -lfreetype, so the static
# archives on the container's library path satisfy them; Dagda is unchanged.
#
#   ODIN, DAGDA_DIR,      as for scripts/native.sh
#   OFFICE_FORMATS_DIR
#   CONTAINER             podman or docker (default: podman, else docker)
#   VDECK_STATIC_SOURCES  a directory that already holds the tarballs, to
#                         build without downloading them
#
# Writes build/vdeck-static and build/vdeck-static.manifest, which records
# what went in: image, packages, sources, compiler and the executable's
# SHA-256. Work, the downloads and the built libraries are kept in
# build/vdeck-static.d; the toolchain image is kept by the container engine.
# The first run needs the network (image, packages, tarballs); later runs
# reuse all three, and the builds themselves run with no network.
set -euo pipefail

# The toolchain. A digest, not just a tag, so a rebuilt tag cannot change
# it. Its packages come from that Alpine release's repository when the
# image is first made; the manifest lists the versions used.
ALPINE_IMAGE="docker.io/library/alpine:3.25@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc"
ALPINE_PACKAGES="build-base cmake samurai linux-headers file"

# The libraries, at the versions the dynamic build is tested with. The
# hashes were checked against the sha512 and BLAKE2 sums Arch Linux
# publishes for the same tarballs.
SDL_VERSION=3.4.22
SDL_URL="https://github.com/libsdl-org/SDL/releases/download/release-$SDL_VERSION/SDL3-$SDL_VERSION.tar.gz"
SDL_SHA256=60311d7eb782ba4db8dcf29c01c25e04071973a464a31dd96016dcdbe3ec9427
FREETYPE_VERSION=2.15.0
FREETYPE_URL="https://download.savannah.gnu.org/releases/freetype/freetype-$FREETYPE_VERSION.tar.xz"
FREETYPE_SHA256=93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5

root=$(cd "$(dirname "$0")/.." && pwd)
if [[ -z "${DAGDA_DIR:-}" ]]; then
  "$root/scripts/dagda.sh"
  DAGDA_DIR="$root/.deps/dagda"
fi
export DAGDA_DIR
if [[ -z "${OFFICE_FORMATS_DIR:-}" ]]; then
  "$root/scripts/office-formats.sh"
  OFFICE_FORMATS_DIR="$root/.deps/office-formats"
fi
export OFFICE_FORMATS_DIR
odin=${ODIN:-odin}
engine=${CONTAINER:-}
if [[ -z "$engine" ]]; then
  if command -v podman >/dev/null; then engine=podman; elif command -v docker >/dev/null; then engine=docker; fi
fi
if [[ -z "$engine" ]] || ! command -v "$engine" >/dev/null; then
  echo "vdeck-static.sh: needs podman or docker (set CONTAINER)" >&2
  exit 1
fi
if [[ "$(uname -m)" != x86_64 ]]; then
  echo "vdeck-static.sh: builds an x86_64 executable on an x86_64 machine only" >&2
  exit 1
fi

work="$root/build/vdeck-static.d"
mkdir -p "$work/sources"

# --- Sources: downloaded once, never used unless the hash matches. ---
fetch() {
  local url=$1 sha=$2 name
  name=$(basename "$url")
  if [[ ! -f "$work/sources/$name" ]]; then
    if [[ -n "${VDECK_STATIC_SOURCES:-}" ]]; then
      cp "$VDECK_STATIC_SOURCES/$name" "$work/sources/$name.part"
    else
      curl -fL --proto '=https' --tlsv1.2 -sS -o "$work/sources/$name.part" "$url"
    fi
    mv "$work/sources/$name.part" "$work/sources/$name"
  fi
  if ! echo "$sha  $work/sources/$name" | sha256sum -c --quiet -; then
    echo "vdeck-static.sh: $name does not have the pinned SHA-256; removed it" >&2
    rm -f "$work/sources/$name"
    exit 1
  fi
}
fetch "$SDL_URL" "$SDL_SHA256"
fetch "$FREETYPE_URL" "$FREETYPE_SHA256"

# --- The toolchain image, named by what it is made from. ---
containerfile="FROM $ALPINE_IMAGE
RUN apk add --no-cache $ALPINE_PACKAGES"
image="localhost/visideck-vdeck-static:$(printf '%s' "$containerfile" | sha256sum | cut -c1-16)"
if ! "$engine" image inspect "$image" >/dev/null 2>&1; then
  empty=$(mktemp -d)
  printf '%s\n' "$containerfile" | "$engine" build -q -t "$image" -f - "$empty" >/dev/null
  rmdir "$empty"
fi

in_container() {
  "$engine" run --rm --network=none \
    -e SDL_VERSION="$SDL_VERSION" -e FREETYPE_VERSION="$FREETYPE_VERSION" \
    -v "$work:/work:z" "$image" sh /work/container.sh "$@"
}
cp "$root/scripts/vdeck-static-container.sh" "$work/container.sh"

# --- SDL3 and FreeType, rebuilt only when what they are made from changes. ---
deps_key=$(printf '%s\n' "$image" "$SDL_SHA256" "$FREETYPE_SHA256" | cat - "$work/container.sh" | sha256sum | cut -c1-16)
deps="deps-$deps_key"
if [[ ! -f "$work/$deps/lib/libSDL3.a" || ! -f "$work/$deps/lib/libfreetype.a" ]]; then
  # FreeType is installed after SDL3, so a build that stopped part way is
  # never taken for a finished one.
  rm -rf "$work/$deps"
  in_container deps /work/sources "/work/$deps" >"$work/deps.log" 2>&1 || {
    echo "vdeck-static.sh: building SDL3 and FreeType failed; see $work/deps.log" >&2
    exit 1
  }
fi

# --- vdeck itself, then the link. ---
"$root/scripts/native.sh" vdeck-object "$work/vdeck.o" >"$work/odin.log" 2>&1 || {
  cat "$work/odin.log" >&2
  exit 1
}
odin_root=$("$odin" root)
cp "$odin_root/vendor/kb_text_shape/lib/kb_text_shape.a" "$work/kb_text_shape.a"
rm -rf "$work/imgdec"
mkdir "$work/imgdec"
cp "$DAGDA_DIR"/dagda/sdlhost/imgdec/*.c "$DAGDA_DIR"/dagda/sdlhost/imgdec/*.h "$work/imgdec/"
rm -f "$work/vdeck-static"
in_container link /work "/work/$deps"

description=$(file -b "$work/vdeck-static")
if [[ "$description" != *"statically linked"* ]]; then
  echo "vdeck-static.sh: the result is not a static executable: $description" >&2
  exit 1
fi
mv "$work/vdeck-static" "$root/build/vdeck-static"

{
  echo "vdeck-static $(sha256sum "$root/build/vdeck-static" | cut -d' ' -f1)"
  echo "visideck $(git -C "$root" describe --tags --always --dirty 2>/dev/null || echo unknown)"
  echo "odin $("$odin" version | sed 's/^.* version //')"
  echo "dagda $(git -C "$DAGDA_DIR" rev-parse HEAD 2>/dev/null || echo unknown)"
  echo "office-formats $(git -C "$OFFICE_FORMATS_DIR" rev-parse HEAD 2>/dev/null || echo unknown)"
  echo "image $ALPINE_IMAGE"
  echo "SDL3 $SDL_VERSION $SDL_SHA256"
  echo "freetype $FREETYPE_VERSION $FREETYPE_SHA256"
  echo "file $description"
  echo "packages:"
  "$engine" run --rm --network=none "$image" apk info -v 2>/dev/null | sort | sed 's/^/  /'
} >"$root/build/vdeck-static.manifest"
echo "build/vdeck-static: $description"
