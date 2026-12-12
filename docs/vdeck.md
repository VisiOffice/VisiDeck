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
| `slide_size` | The size every slide is drawn at, in EMU (914400 to the inch). A file of another shape is stretched to it, and a note says so. |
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

## Limits

Every run is bounded, because vdeck is meant for files nobody has checked:

| Option | Default | What it bounds |
|---|---|---|
| `--max-input <MiB>` | 100 | The input's size. A file is refused before it is read; standard input stops being read past the limit. |
| `--max-memory <MiB>` | 1024 | Memory held at once by the reading, unzipping, document and export work. |
| `--timeout <seconds>` | 60 | Wall-clock time for the whole run, including waiting on standard input. |

vdeck fetches nothing. A presentation file's parts are read only from inside
the file: links it marks as external, such as a picture on a web server, are
ignored. PDF and PNG output
use the installed fonts, as the editor does; set `DAGDA_FONT` to a TrueType
file to choose the PDF's primary font.

## How it is built

`vdeck` is built from the same package as the editor (`native/`) with
`-define:VISIDECK_VDECK=true`; `scripts/native.sh build` makes both, and
`scripts/native.sh vdeck` makes only `build/vdeck`. A PNG is drawn by the code
that draws Present and Export as PNG, so it matches what the editor shows. Only
code reachable from vdeck's entry point is compiled in, so the executable holds
none of the window, menus or event loop.

`tests/vdeck/test_vdeck.py <vdeck>` checks this interface end to end with no
display; `scripts/test.sh` runs it.
