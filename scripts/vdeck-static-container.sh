#!/bin/sh
# The container half of scripts/vdeck-static.sh; run that, not this. It runs
# in the pinned Alpine toolchain image, with no network, as POSIX sh (Alpine
# has no bash).
#
#   vdeck-static-container.sh deps <sources> <prefix>
#       build SDL3 and FreeType from the checked tarballs in <sources> as
#       static musl libraries, installed under <prefix>
#   vdeck-static-container.sh link <work> <prefix>
#       link <work>/vdeck.o and <work>/kb_text_shape.a against musl and the
#       libraries in <prefix>, writing <work>/vdeck-static
set -eu

: "${SDL_VERSION:?}" "${FREETYPE_VERSION:?}"

# The same paths and timestamps every time, so the same inputs give the
# same libraries and executable.
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-0}"
CFLAGS="-O2 -ffile-prefix-map=/build=."
export CFLAGS

case "${1:-}" in
deps)
  src=$2 prefix=$3
  rm -rf /build && mkdir -p /build && cd /build
  tar xzf "$src/SDL3-$SDL_VERSION.tar.gz"
  tar xJf "$src/freetype-$FREETYPE_VERSION.tar.xz"

  # vdeck only paints on an SDL surface with the software renderer
  # (Dagda's sdlhost.render_png); it starts no subsystem. SDL's Render
  # subsystem needs Video to be built, so Video stays, with only the
  # dummy and offscreen drivers. Everything that talks to a display,
  # GPU, sound card, input device or desktop service is left out, and
  # nothing is loaded at run time (a static executable cannot dlopen).
  # SDL_UNIX_CONSOLE_BUILD is SDL's documented way to agree to a Unix
  # build with no X11 or Wayland.
  cmake -S "SDL3-$SDL_VERSION" -B sdl -G Ninja -DSDL_UNIX_CONSOLE_BUILD=ON \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_INSTALL_LIBDIR=lib \
    -DSDL_SHARED=OFF -DSDL_STATIC=ON -DSDL_TEST_LIBRARY=OFF -DSDL_TESTS=OFF -DSDL_EXAMPLES=OFF \
    -DSDL_INSTALL_DOCS=OFF -DSDL_DEPS_SHARED=OFF -DSDL_DLOPEN_NOTES=OFF -DSDL_RPATH=OFF -DSDL_CCACHE=OFF \
    -DSDL_VIDEO=ON -DSDL_RENDER=ON -DSDL_DUMMYVIDEO=ON -DSDL_OFFSCREEN=ON \
    -DSDL_AUDIO=OFF -DSDL_GPU=OFF -DSDL_CAMERA=OFF -DSDL_JOYSTICK=OFF -DSDL_HAPTIC=OFF \
    -DSDL_HIDAPI=OFF -DSDL_POWER=OFF -DSDL_SENSOR=OFF -DSDL_DIALOG=OFF -DSDL_TRAY=OFF \
    -DSDL_X11=OFF -DSDL_WAYLAND=OFF -DSDL_KMSDRM=OFF -DSDL_OPENGL=OFF -DSDL_OPENGLES=OFF \
    -DSDL_VULKAN=OFF -DSDL_OPENVR=OFF -DSDL_DBUS=OFF -DSDL_IBUS=OFF -DSDL_LIBUDEV=OFF \
    -DSDL_LIBURING=OFF -DSDL_PIPEWIRE=OFF
  cmake --build sdl
  cmake --install sdl

  # Dagda loads TrueType and OpenType files by path. Compressed fonts
  # (zlib, bzip2, brotli), PNG colour glyphs and HarfBuzz autohinting are
  # not needed for that, so FreeType is built without those libraries.
  cmake -S "freetype-$FREETYPE_VERSION" -B freetype -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_INSTALL_LIBDIR=lib \
    -DBUILD_SHARED_LIBS=OFF -DFT_DISABLE_ZLIB=ON -DFT_DISABLE_BZIP2=ON -DFT_DISABLE_PNG=ON \
    -DFT_DISABLE_HARFBUZZ=ON -DFT_DISABLE_BROTLI=ON
  cmake --build freetype
  cmake --install freetype
  ;;
link)
  work=$2 prefix=$3
  # The libraries are those Odin's own link line names for vdeck
  # (odin build -print-linker-flags): its object, Dagda's image decoders,
  # kb_text_shape, SDL3, FreeType, and libc, libm, libpthread and libdl,
  # which musl has in one libc.a. Alpine's gcc makes -static a static PIE
  # unless told -no-pie; an ordinary static executable is what file(1) and
  # ldd recognise as one. -s drops the symbol table.
  # Dagda's image decoders (GIF, WebP, SVG) are C, vendored in Dagda;
  # its own build makes a glibc archive, so they are compiled again here
  # against musl, with the flags Dagda's build_unix.sh uses.
  cc -O2 -fPIC -c "$work/imgdec/dagda_imgdec.c" -o "$work/dagda_imgdec.o"
  cc -static -no-pie -s -Wl,-z,relro -Wl,-z,now -o "$work/vdeck-static" \
    "$work/vdeck.o" "$work/dagda_imgdec.o" "$work/kb_text_shape.a" \
    -L"$prefix/lib" -lSDL3 -lfreetype -lm -lpthread
  if readelf -d "$work/vdeck-static" | grep -q NEEDED; then
    echo "vdeck-static-container.sh: the executable still needs shared libraries" >&2
    exit 1
  fi
  ;;
*)
  echo "usage: vdeck-static-container.sh deps <sources> <prefix> | link <work> <prefix>" >&2
  exit 2
  ;;
esac
