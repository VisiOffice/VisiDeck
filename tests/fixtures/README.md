# Fixtures

Saved `.vdeck` documents the tests load. The layout of all format
versions is at the top of `deck/codec.odin`. IDs below are decimal;
`MAX` is 18446744073709551615, the largest u64.

## four-slides-v1.vdeck

Format version 1 (titles only), 191 bytes. It is what the engine wrote
before slides had bodies and is never rewritten: it is the check that
old documents still open.

| Position | Slide ID | Title ID | Title |
| --- | --- | --- | --- |
| 1 | 5 | 6 | `Troisième — café` |
| 2 | 3 | 4 | `Renamed with a target from before the adds` |
| 3 | 1 | 2 | `Quarterly results` |
| 4 | 7 | 8 | `Fourth slide` |

Opened by an engine with bodies, each slide has an empty body. The body
IDs are not in the file: they are assigned on load, highest free ID
first in presentation order, so MAX, MAX-1, MAX-2, MAX-3 for positions
1 to 4.

## four-slides-v2.vdeck

Format version 2, 239 bytes, written by `tests/add_slide_fixture`. The
same four slides, titles and order as above, every body empty. Here the
body IDs follow the order the slides were created in, not their
position: slide 1 has body MAX, slide 3 MAX-1, slide 5 MAX-2, slide 7
MAX-3.

## two-slides-body-v2.vdeck

Format version 2, 173 bytes. This one was not written by the engine. Its
bytes were laid out by hand from the documented layout, and
`tests/body_scenario` checks the corresponding v3 bytes
after opening the two-slide version 1 document, writing a body, renaming
a title and moving the slide to the front.

| Position | Slide ID | Title ID | Title | Body ID | Body |
| --- | --- | --- | --- | --- | --- |
| 1 | 1 | 2 | `Results, renamed` | MAX-1 | two lines, below |
| 2 | 3 | 4 | `Résumé — Q4 café` | MAX | empty (0 bytes) |

The body of slide 1 is 52 bytes of UTF-8, two lines separated by one
line feed (0x0A), with no line feed at the end:

```
Première ligne — café ✓
Second line: 日本語
```

Line 1 is `Première ligne — café ✓`: precomposed è (U+00E8) and é
(U+00E9), an em dash (U+2014) and a check mark (U+2713), 29 bytes. Line 2
is `Second line: 日本語`, ending in U+65E5 U+672C U+8A9E, 22 bytes.

## six-slides-v2.vdeck

Format version 2, 484 bytes. Like the two-slide body fixture, this one
was not written by the engine: its bytes were laid out from the
documented layout, and `tests/six_slide_scenario` checks the corresponding
v3 bytes. The scenario starts a new deck of two slides,
adds four, writes every title and body through the edit bridge, and
moves the last slide, Risks, to second place. The native acceptance run
opens the same file in the window.

It holds more slides than a reader built when a deck held four can
open. Such a reader reports `Unsupported_Slide_Count`, or
`Unsupported_Version` if it is from before bodies.

| Position | Slide ID | Title ID | Title | Body ID | Body |
| --- | --- | --- | --- | --- | --- |
| 1 | 1 | 2 | `Project update — November` | MAX | `Status: on track` / `Owner: Zoë` |
| 2 | 11 | 12 | `Risks` | MAX-5 | `Vendor delay — 2 weeks` / `Mitigation: second source ✓` |
| 3 | 3 | 4 | `Progress` | MAX-1 | `Shipped: outline, save, bodies` |
| 4 | 5 | 6 | `Schedule` | MAX-2 | `Bêta: 12 déc.` / `Launch: janvier` |
| 5 | 7 | 8 | `Budget` | MAX-3 | `Spent €48k of €60k` |
| 6 | 9 | 10 | `Next steps` | MAX-4 | `1. Review` / `2. 日本語 localisation` / `3. Ship` |

A `/` in the Body column is one line feed (0x0A); no body ends with one.
The dashes are em dashes (U+2014). Titles are 27, 5, 8, 8, 6 and 10
bytes of UTF-8 in file order, and bodies 28, 54, 30, 31, 22 and 43.

## master-art-v10.vdeck

Format version 10, 1764 bytes, written by `tests/master_art_fixture`
(`odin build tests/master_art_fixture -collection:dagda=.deps/dagda`,
then run it with the path). Three slides, `Master art`, `Second slide`
and `Third slide`, on the default master, none with a background of its
own. The master's art is one rectangle, a green (20, 160, 40) band along
the bottom of every slide at (0, 6400800) EMU, 12192000 by 457200. The
first slide's layout adds a red (200, 10, 10) ellipse at (11125200,
152400), 762000 across. The background acceptance checks open it to test
Hide Background Graphics and Apply to All, and `tests/deck` checks it
still opens with that art.

## standard.pptx

A 4:3 presentation (9144000 by 6858000 EMU), 43239 bytes, the same file
as visideck-cloud's `private-browser-open/fixtures/standard.pptx`. Slide 1
has a title, `Quarterly review — Q4`, placed by its layout, and a subtitle,
`Revenue up 18%` / `Owner: Zoë`, with its own rectangle (900000, 2800000,
7125000 by 3000000); the master anchors both at the top. The slide also
has a rounded rectangle and a picture on its right half. The window
acceptance check for text placement (#107) opens it as an imported deck.
