# Beta Fixtures and Benchmarks (#13 and #12 Set-Up)

This directory contains reproducible fixture generators and harnesses for beta readiness. Only the generators and checks are committed; generated decks, exports, and reports are written under `build/beta/`.

## One-command runners

- **#13 — 100-slide picture-heavy deck benchmark & crash recovery**:
  ```sh
  ./tests/beta/run_picture_bench.sh
  ```
  Generates a deterministic 100-slide format v7 `.vdeck` from fixed seed `20261206` (mix of 3–5 MB baseline JPEG phone photos, PNG screenshots, and small PNG icons, both distinct and repeated, plus title/body on every slide), then drives the normal `visideck` executable via Dagda's `--socket` and `--control-stdin` to record cold open, time to first editable slide, baseline and during-autosave typing/drag latency, peak memory (`VmHWM`), save time, and `SIGKILL` crash recovery.

- **#12 — Five-slide weekly update fixture, exports & LibreOffice/reimport check**:
  ```sh
  ./tests/beta/run_weekly_update.sh
  ```
  Generates `build/beta/weekly-update/weekly-update.vdeck`, exports `weekly-update.pdf`, `weekly-update-notes.pdf`, and `weekly-update.pptx`, verifies LibreOffice opens the `.pptx` without a repair prompt (checking slides, photo, shapes, and speaker notes), and verifies VisiDeck's own PPTX reimport preserves every slide's text, character styles, paragraph alignments, and styled speaker notes while leaving the original `.pptx` intact.

## #12 Five-Slide Weekly Update: Current Coverage and Format Gaps

The fixture models the five-slide weekly update described in [#12](https://github.com/VisiOffice/VisiDeck/issues/12) as closely as format v7 allows:

1. **Slide 1**: Full-slide 16:9 photo, bold centred caption (in the slide title box), italic centred photo credit (in the slide body box), and styled speaker notes.
2. **Slide 2**: Styled text (`bold`, `italic`, `underline`, combined `bold` + `underline`) and `left`, `center`, and `right` paragraph alignments with UTF-8 (`€48k`, `Zoë`, `café`), plus styled speaker notes.
3. **Slide 3**: Three-level nested bullets with inline styled spans and styled speaker notes.
4. **Slide 4**: Resized left-column body text with a moved rounded rectangle, an ellipse, and a connecting line on the right, plus styled speaker notes.
5. **Slide 5**: Centred bold heading, structured action bullets with underline/italic emphasis, and centred/bold speaker notes.

### What the deck cannot express yet

- **Separate caption and credit text boxes / Blank layout** — tracked in [#1](https://github.com/VisiOffice/VisiDeck/issues/1). Each slide currently provides only one `title` and one `body` placeholder, so Slide 1 repurposes `title` for the caption and `body` for the credit rather than placing independent text boxes on a Blank slide.
- **Explicit white caption text (and text/shape color controls)** — tracked in [#3](https://github.com/VisiOffice/VisiDeck/issues/3). Format v7 stores character styles (`bold`, `italic`, `underline`) and a deck-wide theme palette, but not per-run or per-field text color. Slide 1 cannot render an explicitly white caption over a dark photo while the rest of the deck keeps the Ocean theme; the fixture uses a light lower band on the hero photo so dark theme text stays readable.
- **Aspect-ratio-preserving resize and Fill Slide** — tracked in [#5](https://github.com/VisiOffice/VisiDeck/issues/5). Format v7 cannot scale and crop an arbitrary portrait or landscape photo to cover the slide edge-to-edge without distorting it, so the generator supplies a pre-cropped 16:9 hero JPEG.

### PPTX import coverage (`export/pptx_import.odin`)

- **Imported**: `title` / `ctrTitle`, `body` / `subTitle` / `obj` / untyped content placeholders, and `notesSlide` `body` placeholders; inline `bold`, `italic`, and `underline` runs; paragraph `left` / `center` / `right` alignment; bullet nesting levels (`lvl`, normalized to `• `).
- **Omitted on import**: shapes (`p:sp` without a text placeholder), embedded pictures (`p:pic`), deck theme colors, custom placeholder geometry/positions, font sizes/colors, and non-placeholder text boxes. The original `.pptx` file is never modified.
