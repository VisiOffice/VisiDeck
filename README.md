# VisiDeck engine

The headless document model for VisiDeck, written in Odin on top of
[Dagda](https://github.com/dagda-framework/dagda)'s core identity types.

## Using VisiDeck

### Install on Linux

From this checkout on x86-64 Linux, install Git, Clang, SDL3, FreeType,
a TrueType font such as Liberation Sans, Python 3, curl and tar. On Arch,
the SDL3 and FreeType packages are `sdl3` and `freetype2`. Then run

```sh
./scripts/install.sh
```

The installer fetches the pinned Dagda checkout and its verified Odin compiler,
builds VisiDeck, and installs it for your user. To use an existing matching
compiler, set `ODIN` to its absolute path. Make sure `~/.local/bin` is on your
desktop session’s `PATH` so the launcher and file manager can find `visideck`.

### Make and present a first deck

1. Launch **VisiDeck** from your applications menu or run `~/.local/bin/visideck`.
   The untitled deck starts with two slides.
2. Click the first headline and replace it with your title. Click the body
   below to add text. Select the second slide in the outline to edit it, or
   choose **Slide > Add Slide** to add another.
3. Choose **File > Save As** and enter a filename such as
   `First deck.vdeck` in the folder of your choice. **Ctrl+S** saves later
   changes to that file. Reopen it with **File > Open**, your file manager’s
   **Open With > VisiDeck**, or `visideck "/path/to/First deck.vdeck"`.
4. Click **Present** to start full screen at the selected slide, or choose
   **View > Present from First Slide**. Space, Right or Page Down go on;
   Left or Page Up go back; Home and End jump to the ends. Escape returns to
   the editor on the slide you stopped at.

### Where files go

Decks live wherever you save them. Save As adds `.vdeck` when you enter a name
without an extension. Older `.visideck` files still open and Ctrl+S saves them at
their original paths.

The executable is `~/.local/bin/visideck`.
Its launcher, icon and MIME registration live under `~/.local/share`.
Run `./scripts/uninstall.sh` from the checkout to remove the app and its
desktop integration. Your saved decks stay in place.

**Never lose work.** About two seconds after your last edit, VisiDeck writes a
private recovery copy in `$XDG_STATE_HOME/visideck/recovery/` (by default,
`~/.local/state/visideck/recovery/`). After a crash, reopen the same file, or
start without a file for an untitled deck. Choose **Restore** to resume editing,
**Discard** to delete the copy, or **Decide Later** to keep it for another start.
Save the restored deck to keep your changes in the document you choose.

Both scripts accept a `PREFIX` environment variable for a different install
root. Run `./tests/packaging/install.sh` to exercise installation, file launch
and removal in a temporary prefix. The `visideck-git` Arch package recipe is
in [packaging/aur](packaging/aur/).

## What is here

`deck/` holds one to 200 slides, each with a title and a body. A new
deck starts with two slides. `add_slide` appends a slide, `duplicate_slide`
inserts a copy after its source, and `delete_slide` removes a slide by ID.
Deleting the last slide returns `Last_Slide`.

- **Identity.** Slides and titles get their IDs once. Reordering slides never
  changes them. A title is discovered by its slide ID and the role
  `slide.title`.
- **Revisions.** Each title has its own revision. A proposal goes stale only
  when that same title really changes, and a stale rejection reports the
  current revision to retry against.
- **Preview.** A preview is an owned copy of the proposed text. The deck keeps
  no record of it, so discarding it changes nothing.
- **Authors and origin.** Every change records an author and, separately,
  whether a human or an agent produced it. An agent acting for an author shares
  that author's undo history.
- **Undo and redo.** Undo is per author. It is refused when another change has since
  landed on the same title, so it never overwrites someone else's work.
  Redo reapplies an author's own undone changes in order, with the same
  refusal when the field has since moved on; a new commit by that author
  drops their redo entries, and loading a document clears both histories.
  Undoing a delete restores the slide, title and body with their original IDs
  and text. Redo removes that same slide even if its position has changed.
  A text redo waits while its slide is deleted. If the deck has since filled
  up, the delete stays in history until there is room to restore it.

Ownership of every returned string is documented on the type that carries it in
`deck/deck.odin`.

## Saving and loading

`deck/codec.odin` turns a deck into bytes and back (`save`, `save_into`,
`load`). It touches memory only, so the same code and the same bytes serve the
native build and `js_wasm32`; reading and writing files is the caller's job.

Format version 2 is little-endian binary: the magic `VISIDECK`, the format
version, the slide count, then one record per slide in presentation order
(slide ID, title ID, title length, UTF-8 title bytes, body ID, body length,
UTF-8 body bytes), and a CRC-32 of everything before it. The 32-bit count
already accommodates 200 slides. Readers with a lower capacity report
`Unsupported_Slide_Count` for files above their limit. The exact layout is at
the top of `deck/codec.odin`.

Version 1, from before slides had bodies, is the same without the three body
fields. `save` writes version 2 only. `load` reads both: a version 1 document
opens with the slide IDs, title IDs, titles and order it holds, and an empty
body on every slide. Those bodies take the highest IDs the document does not
use, in presentation order, and saving writes them down. A reader from before
bodies refuses a version 2 document as an unsupported version.

A document keeps slide order, slide IDs, title IDs, body IDs and the exact
bytes of every title and body. On reopen:

- **Revisions restart.** They are not saved. A load counts as one change: the
  deck revision advances by one and every title starts at that revision, so a
  deck loaded fresh has every revision at 1. When a document is loaded over an
  open deck, any target taken before the load is rejected as stale.
- **Undo history is empty.** History and authors are not saved. Nothing from
  before the save, or from the deck that was open, can be undone.
- **Observers stay attached** and get no event for the load.

`load` checks the whole document before changing anything. A truncated or
damaged document, a zero or repeated ID, invalid UTF-8, another slide count or
an unknown format version returns a `Codec_Error` and leaves the open deck
exactly as it was.

`edit_bridge/` exposes a `replace_text` action for each title and each body through Dagda, a slide's title before its body. Preview checks the field's current revision and text validity. Commit checks again before recording a change.

`edit_bridge.open` opens a saved document over the bridge's live deck. It is
`deck.load` followed by re-advertising the loaded titles, so discovery can
resume at once on the same bridge. After a successful open, callers refresh
title and slide IDs, take new targets (old ones answer `Stale_Revision` or
`Unknown_Object`), and re-read anything shown from the deck; text borrowed from
snapshots and events before the open has expired. A refused open changes
nothing. The full list is on `open` in `edit_bridge/edit_bridge.odin`.

## Test

The tests need an Odin compiler matching the one Dagda pins (`dagda.lock` in the
Dagda repository; `dev-2026-12` for the revision used here).

```sh
./scripts/test.sh
```

The script clones Dagda at the pinned commit into `.deps/dagda` and runs the
native suites in `tests/deck` and `tests/edit_bridge`. It then builds the save
and load acceptance (`tests/codec_scenario`) and the open regression
(`tests/open_scenario`) for `js_wasm32` and runs it under
Node.js. These environment variables adjust it:

| Variable | Meaning |
|---|---|
| `ODIN` | Compiler to run. Defaults to `odin` on `PATH`. |
| `DAGDA_REPO` | Where to clone Dagda from. Defaults to the public repository; a local clone works too. |
| `NODE` | Node.js to run the `js_wasm32` build with. Defaults to `node` on `PATH`. Without one the build still runs and the run is reported as skipped. |

The Dagda commit is pinned in `scripts/dagda.sh`.

## License

VisiDeck is available under the GNU Affero General Public License, version 3 or later, with a public plugin API exception. Commercial licensing is also available. See the [license notice](LICENSE) and [full license text](COPYING).
