# vdeck

`vdeck` converts and inspects presentations from the command line. It opens no
window and needs no display, so it runs on a server, in a container or from a
file browser's preview hook. It ships beside `visideck` in the same package.

```sh
vdeck convert talk.pptx --to pdf -o talk.pdf
vdeck convert talk.pptx --to png --slide 3 --width 640 > slide3.png
cat talk.pptx | vdeck convert - --from pptx --to visideck -o talk.vdeck
vdeck info talk.pptx
```

`vdeck --help`, `vdeck help convert` and `vdeck help info` print the full
usage. `vdeck --version` prints `vdeck <version>`.

## Formats

| Format | Read | Write | Notes |
|---|---|---|---|
| `pptx` | yes | yes | Presentation files. What could not be brought across exactly is reported as notes. |
| `visideck` | yes | yes | VisiDeck's own format, in `.vdeck` or `.visideck` files. `vdeck` is accepted as the same name. |
| `pdf` | | yes | One page per slide. Hidden slides are left out, as in the editor's Export. |
| `png` | | yes | One slide: `--slide N` (from 1, hidden slides counted; default 1) at `--width W` pixels (16 to 8192; default 1920). The height follows the slide's shape. |

The old binary `.ppt` format is not supported. A `.ppt` file, recognised by its
contents or its name, fails with status 1 and says so, so a caller can hand it
to another converter.

Without `--from`, the input format is taken from the file's contents, then
its name. Reading standard input (`-`) needs `--from`. Without `--to`, the
output format is taken from the `-o` file's name. Without `-o`, or with `-o -`,
the result goes to standard output; vdeck refuses to write it to a terminal.
A named output file is replaced atomically, so a reader never sees half a file.

## `vdeck info`

Prints one JSON object on one line:

```json
{"format":"pptx","slide_count":3,
 "slide_size":{"width_emu":12192000,"height_emu":6858000},
 "slides":[{"index":1,"title":"Q3 plan","hidden":false}],
 "notes":["2 tables, charts or diagrams left out (first on slide 2)"],
 "partial":true}
```

| Key | Meaning |
|---|---|
| `format` | The input's format: `pptx` or `visideck`. |
| `slide_count` | How many slides there are, hidden ones included. |
| `slide_size` | The deck's slide size, in EMU (914400 to the inch): 16:9 is 12192000 × 6858000 and 4:3 is 9144000 × 6858000. A .pptx keeps its own size; only one outside 1 to 56 inches is stretched to 16:9, and a note says so. PDF pages, PNG images and .pptx output follow it. |
| `slides` | Each slide in order. `index` counts from 1; `title` is `""` when the slide has none. |
| `notes` | Each kind of thing the import simplified or left out, as a sentence. Always empty for a VisiDeck file. |
| `partial` | `true` when there is any note. |

## Notes and exit statuses

`vdeck convert` prints the same notes on standard error, one per line, each
starting `note: `, and still exits 0. A caller can show a partial preview or
refuse it.

| Status | Meaning |
|---|---|
| 0 | Done, possibly with notes. |
| 1 | The input is unreadable, invalid or unsupported (including `.ppt`), or the output could not be written. |
| 2 | Usage error, including `--slide` past the last slide. |
| 3 | A size, time or memory limit was exceeded. |

On any non-zero status, standard error has exactly one line, starting `vdeck: `.

A status 3 line names the limit that was met. vdeck's own limits give their
option and value; a file the PPTX importer refuses gives the importer's limit
by name. No option raises the importer's limits.

| Line (after `vdeck: `) | Limit |
|---|---|
| `<input>: the file is larger than the input limit of 100 MiB (--max-input)` | `--max-input` (also "the input is larger" for standard input) |
| `the memory limit of 1024 MiB (--max-memory) was exceeded` | `--max-memory` |
| `the time limit of 60 s (--timeout) was exceeded` | `--timeout` |
| `<input>: refused at the importer's Entries limit: more than 10000 parts in the file` | `Entries` |
| `<input>: refused at the importer's Part_Size limit: one part over 16 MiB` | `Part_Size` |
| `<input>: refused at the importer's Part_Elements limit: one part with more than 500000 tags` | `Part_Elements` |
| `<input>: refused at the importer's Bytes limit: more than 256 MiB of text to read in all` | `Bytes` |

## Limits

Every run is bounded, because vdeck is meant for files nobody has checked:

| Option | Default | What it bounds |
|---|---|---|
| `--max-input <MiB>` | 100 | The input's size. A file is refused before it is read; standard input stops being read past the limit. |
| `--max-memory <MiB>` | 1024 | Memory held at once by the reading, unzipping, document and export work. |
| `--timeout <seconds>` | 60 | Wall-clock time for the whole run, including waiting on standard input. |

vdeck fetches nothing. A presentation file's parts are read only from inside
the file: links it marks as external, such as a picture on a web server, are
ignored.

## Fonts

PDF and PNG output need a TrueType font. vdeck uses `DAGDA_FONT` when it names
one, else a Liberation Sans, DejaVu Sans or Noto Sans file at one of the
usual paths under `/usr/share/fonts`. A PNG also uses fonts fontconfig
finds for the families a deck names; the static build below has no
fontconfig, so it draws all text in that one font. With no usable font, both
fail with status 1 and the same line:

```
vdeck: no TrueType font found for the png; install one or set DAGDA_FONT
```

## How it is built

`vdeck` is built from the same package as the editor (`native/`) with
`-define:VISIDECK_VDECK=true`; `scripts/native.sh build` makes both, and
`scripts/native.sh vdeck` makes only `build/vdeck`. A PNG is drawn by the code
that draws Present and Export as PNG, so it matches what the editor shows. Only
code reachable from vdeck's entry point is compiled in, so the executable holds
none of the window, menus or event loop.

`tests/vdeck/test_vdeck.py <vdeck>` checks this interface end to end with no
display; `scripts/test.sh` runs it.

## Static build for servers

`scripts/vdeck-static.sh` builds `build/vdeck-static`: the same vdeck as one
static x86_64 Linux executable. It needs no libc, shared library, fontconfig,
shell or writable directory, so it runs in a `FROM scratch` image. It needs
podman or docker, and the network the first time.

```sh
scripts/vdeck-static.sh
VDECK_STATIC=1 scripts/test.sh   # build it, compare it with build/vdeck, run it in a scratch container
```

How it is made:

- The pinned Odin compiles vdeck on the host, with the release flags, to one
  object file (`scripts/native.sh vdeck-object`).
- In an Alpine 3.25 container pinned by digest, SDL3 3.4.22 and FreeType
  2.15.0 are built from their release tarballs, whose SHA-256 the script
  checks. They are linked with that object and musl's `libc.a` using
  `cc -static -no-pie`. The container runs with no network.
- SDL keeps only its software renderer and the dummy and offscreen video
  drivers. vdeck paints a slide on an SDL surface and never starts a video
  or any other subsystem. Audio, GPU, X11, Wayland, KMSDRM, OpenGL, Vulkan,
  D-Bus, udev and input devices are not built.
- FreeType is built without zlib, bzip2, PNG, HarfBuzz and Brotli. vdeck
  loads `.ttf` and `.otf` files by path, which needs none of them.
- Dagda is not changed. Its foreign imports are `system:SDL3` and
  `system:freetype`, which Odin passes to the linker as `-lSDL3` and
  `-lfreetype`, so the static archives on the container's library path
  satisfy them. Odin's own link line (`odin build -print-linker-flags`)
  lists every library the link needs.

`build/vdeck-static.manifest` records the executable's SHA-256 and what went
in: the image digest, its package versions, the tarballs' hashes, the Odin
and Dagda versions and `file`'s description. The same commit builds the same
bytes. The version is part of the executable, so each commit has its own
SHA-256: publish the one from the manifest beside the executable.

`tests/vdeck/test_vdeck_static.py` checks that the executable is static. It
then runs it with `env -i` in an empty directory, with only `DAGDA_FONT` set,
and requires byte-for-byte the same info JSON, PDF, PNG of every slide, PPTX,
visideck output, standard error and exit status as `build/vdeck` on every
fixture, bad input and limit. `build/vdeck` runs there with
`DAGDA_FONT_SYSTEM=0`, since fontconfig is the one difference. The test also
runs the executable in a `FROM scratch` image as uid 65534 with a read-only
root, a tmpfs `/tmp`, no network and no capabilities, and checks that it
fails clearly when there is no font.

### What to ship with it

Ship one font: **Liberation Sans Regular 2.1.5**, the file
`LiberationSans-Regular.ttf` from the upstream release
`liberation-fonts-ttf-2.1.5.tar.gz`
(<https://github.com/liberationfonts/liberation-fonts/releases/tag/2.1.5>,
tarball SHA-256 `7191c669bf38899f73a2094ed00f7b800553364f90e2637010a69c0e268f25d0`,
font SHA-256 `76d04c18ea243f426b7de1f3ad208e927008f961dc5945e5aad352d0dfde8ee8`).
The repository holds the same file in `tests/fixtures/fonts/`. It is licensed
under the SIL Open Font License 1.1, which allows bundling it with software.
Ship the license with it: `LICENSE` from the same tarball, kept in the
repository as `tests/fixtures/fonts/LiberationSans-LICENSE.txt`. The OFL
requires the copyright notice and license to go with the font, and the font
must not be sold on its own.

Text needing glyphs Liberation Sans lacks, such as Arabic or CJK, is drawn
with fallback fonts. Those are loaded only from fixed paths, for example
`/usr/share/fonts/noto/NotoSansArabic-Regular.ttf`; Dagda's
`DEFAULT_FALLBACK_FONT_PATHS` lists them. A server that previews such decks
can put those fonts at those paths.

### Environment for a server

| Variable | Value |
|---|---|
| `DAGDA_FONT` | Required: the font's absolute path, for example `/usr/share/fonts/visideck/LiberationSans-Regular.ttf`. Without it, vdeck looks only in `/usr/share/fonts`, as above. |

Nothing else is read: no `HOME`, `TMPDIR`, locale, `PATH` or display
variable is needed. vdeck writes nothing but its output, so it runs on a
read-only root; `-o` replaces a file through a temporary one in the same
directory, so that directory must be writable (a tmpfs `/tmp` will do).
Standard output needs nothing.

Under rlimits, give vdeck its own limits inside them, so it stops with status
3 and a line naming the limit before the kernel stops it. Under an
`RLIMIT_AS` of 1 GiB, pass `--max-memory 768`, which leaves room for the
executable, its stacks, and SDL's and FreeType's own memory, which the
budget does not count. Pass `--timeout` a little under the caller's own wall
clock. Under those limits a slide at 800 px wide takes about 20 ms and 20 MiB.

### Releases

Releases are tags with notes (`gh release list`); none has attached files
yet. To add the static vdeck to a release, without changing how the rest is
made:

1. On a clean checkout of the tag, run `VDECK_STATIC=1 scripts/test.sh`, which
   builds `build/vdeck-static` and checks it.
2. Name the files for the release and platform, and write the checksum:

   ```sh
   v=v0.3.0
   cp build/vdeck-static "vdeck-static-$v-linux-x86_64"
   sha256sum "vdeck-static-$v-linux-x86_64" > "vdeck-static-$v-linux-x86_64.sha256"
   cp build/vdeck-static.manifest "vdeck-static-$v-linux-x86_64.manifest"
   ```

3. Attach them, with the font and its license:

   ```sh
   gh release upload "$v" "vdeck-static-$v-linux-x86_64" "vdeck-static-$v-linux-x86_64.sha256" \
     "vdeck-static-$v-linux-x86_64.manifest" \
     tests/fixtures/fonts/LiberationSans-Regular.ttf tests/fixtures/fonts/LiberationSans-LICENSE.txt
   ```

4. Give the SHA-256 in the release notes. Anyone can check it by building the
   tag with `scripts/vdeck-static.sh` and comparing.

Only x86_64 is built. An arm64 build would need the Odin object built with
`-target:linux_arm64`, `kb_text_shape` compiled for arm64 (Odin ships it for
x86_64 only), and an arm64 Alpine image.
