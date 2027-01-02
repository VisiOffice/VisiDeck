# VisiDeck engine

The headless document model for VisiDeck, written in Odin on top of
[Dagda](https://github.com/dagda-framework/dagda)'s core identity types.

## Using VisiDeck

### Install on Linux

From this checkout on x86-64 Linux, install Git, Clang, SDL3, FreeType, fontconfig,
a TrueType font such as Liberation Sans, Python 3, curl and tar. On Arch,
the SDL3 and FreeType packages are `sdl3` and `freetype2`. Then run

```sh
./scripts/install.sh
```

The installer fetches the pinned Dagda checkout and its verified Odin compiler,
builds VisiDeck, and installs it for your user. To use an existing matching
compiler, set `ODIN` to its absolute path. Make sure `~/.local/bin` is on your
desktop session’s `PATH` so the launcher and file manager can find `visideck`.

### Install on Windows

Download `visideck-<version>-windows-x64-setup.exe` from a
[release](https://github.com/VisiOffice/VisiDeck/releases) and run it. It
installs VisiDeck for your user, adds it to the Start menu, opens
`.vdeck` and `.visideck` files in VisiDeck, and adds VisiDeck to **Open
with** for `.pptx` files. A newer setup.exe
upgrades it in place; uninstall it from the Apps list. How the installer
is built: [docs/windows.md](docs/windows.md).

### Make and present a first deck

1. Launch **VisiDeck** from your applications menu or run `~/.local/bin/visideck`.
   The untitled deck starts with two slides.
2. Click the first headline and replace it with your title. Click the body
   below to add text. Click the second numbered thumbnail to select its slide, or
   choose **Slide > Add Slide** to add another.
3. Choose **File > Save As** and enter a filename such as
   `First deck.vdeck` in the folder of your choice. **Ctrl+S** saves later
   changes to that file. Reopen it with **File > Open**, your file manager’s
   **Open With > VisiDeck**, or `visideck "/path/to/First deck.vdeck"`.
4. Click **Present** to start full screen at the selected slide, or choose
   **View > Present from First Slide**. Space, Right or Page Down go on;
   Left or Page Up go back; Home and End jump to the ends. Escape returns to
   the editor on the slide you stopped at.

A new deck begins with a Title Slide. Added slides use Title and Content.
Choose **Slide > Layout** for either preset, Section Header, or Blank. After
moving a box, **Slide > Reset Slide** restores both boxes to the slide’s
preset. Undo reverses either command in one step. Empty fields have grey
editor hints. Pictures inserted from a file may be up to 25 MB each.

**Insert > Shapes** adds a rounded rectangle, triangle, arrows, chevron, star
or speech bubble; each holds text like a rectangle, and the yellow handle on a
selected one reshapes it.

**Arrange > Rotate** holds Rotate Right 90° (Alt+Right), Rotate Left 90°
(Alt+Left), Flip Horizontally and Flip Vertically; they turn or mirror the selected
shapes, pictures, lines and text boxes (a group turns as a whole), each in one
undo step. Text turns with its object but is never mirrored. Rotation and flips
from a .pptx are kept, drawn in the editor, Present, PNG and PDF, and written
back on export; placeholders are drawn upright.

For a captioned photo, choose Blank on an empty slide, insert a picture and
choose **Arrange > Send to Back**. Choose **Insert > Text Box** and click to
place the caption, or drag across the slide to size it. Click inside to type,
and use the border and handles to move or resize it. Add another box for the
credit and choose **Format > Smaller Text**. Objects also have arrangement
commands on their right-click menus.

Choose **View > Slide Sorter** to arrange slides in a thumbnail grid. Drag
a slide to the insertion marker, or use Move Up and Move Down. **Ctrl+Z**
undoes a move. Arrow keys select a slide, and Page Up and Page Down change
pages, including during a drag. Double-click a slide, or choose **Open Slide**,
to return to the editor.
PowerPoint exports include a notes page for every slide and preserve the
character styles and paragraph alignment of speaker notes.

Choose a palette from **Design**. The current theme is marked in the menu.
Changing it updates every slide and sets the default colours for new shapes.
Shapes already in the deck keep their individual colours.

Select text in a title, body or speaker note and use **Ctrl+B**, **Ctrl+I** or
**Ctrl+U** to format it. The Format menu also aligns whole paragraphs.
File > Open can import title, body and notes placeholders from a PowerPoint
presentation, including these styles and alignments. Save As gives the
imported text its own VisiDeck file.

### Where files go

Decks live wherever you save them. Save As adds `.vdeck` when you enter a name
without an extension. Older `.visideck` files still open and Ctrl+S saves them at
their original paths.

The executable is `~/.local/bin/visideck`, with `~/.local/bin/vdeck` beside it.
Its launcher, icon and MIME registration live under `~/.local/share`.
Run `./scripts/uninstall.sh` from the checkout to remove the app and its
desktop integration. Your saved decks stay in place.

### Convert from the command line

`vdeck` converts and inspects presentations with no window or display, so
scripts and servers can use it:

```sh
vdeck convert talk.pptx --to pdf -o talk.pdf
vdeck convert talk.pptx --to png --slide 3 --width 640 > slide3.png
vdeck info talk.pptx
```

It reads `.pptx`, `.vdeck` and `.visideck` files, or standard input with
`--from`, and writes PPTX, VisiDeck, PDF or PNG. `vdeck --help` lists every
option; [docs/vdeck.md](docs/vdeck.md) describes the JSON, exit statuses and
limits other programs can rely on. `scripts/vdeck-static.sh` builds it as one
static executable for server images with no libc or fonts; see
[docs/vdeck.md](docs/vdeck.md#static-build-for-servers).

Use **Insert** to add a rectangle, ellipse, line, or PNG or JPEG picture. Drag a
shape to move it or drag a handle to resize it. **Edit > Bring Forward** and
**Send Backward** move it one place in the drawing order. **Edit > Delete**
removes the selected shape. Each operation can be undone with **Ctrl+Z**.
Drop a PNG or JPEG on the slide to place it there, or on a thumbnail to center
it on that slide. With no text field focused, Ctrl+V or **Edit > Paste** centers
a clipboard picture on the selected slide. Each insertion takes one undo step.
Pictures are embedded, so the deck travels with its images.

**Never lose work.** About two seconds after your last edit, VisiDeck writes a
private recovery copy in `$XDG_STATE_HOME/visideck/recovery/` (by default,
`~/.local/state/visideck/recovery/`). After a crash, reopen the same file, or
start without a file for an untitled deck. Choose **Restore** to resume editing,
**Discard** to delete the copy, or **Decide Later** to keep it for another start.
Save the restored deck to keep your changes in the document you choose.

Both scripts accept a `PREFIX` environment variable for a different install
root. Run `./tests/packaging/install.sh` to exercise installation, file launch
and removal in a temporary prefix. Arch package recipes for releases (`visideck`) and for `main`
(`visideck-git`) are in [packaging/aur](packaging/aur/).

Text can inherit the deck font (Design → Default Font) or use an explicit family, point size and colour. Format controls apply to selected text or the next text typed at the caret. An independent box’s size is the default for its runs. A shape can have a transparent fill or outline. These settings save in document format v9.

PPTX stores typeface names. When a recipient lacks the requested face, their presentation software chooses a locally installed substitute, which can change wrapping. The editor, thumbnails and Present use the deck default and each run’s installed font family. Dagda uses its UI font for a missing family. On Linux, PDF export uses fontconfig to find the requested TrueType face and embeds its glyphs. If the face is missing or unsupported, the exporter uses its configured primary font and glyph fallbacks.

## What is here

`deck/` holds one to 200 slides, each with a title box, a body box and speaker notes. A new
deck starts with two slides. `add_slide` appends a slide, `duplicate_slide`
inserts a copy after its source, and `delete_slide` removes a slide by ID.
Deleting the last slide returns `Last_Slide`.

- **Identity.** Slides and titles get their IDs once. Reordering slides never
  changes them. A title is discovered by its slide ID and the role
  `slide.title`.
- **Revisions.** Each field has its own revision. A proposal goes stale
  when that field changes, and a stale rejection reports the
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
  Add Slide, Duplicate and Move each take one undo step. Redo restores an
  inserted slide with the same IDs.
  Undoing a delete restores the slide and all its fields with their original IDs,
  text and geometry. Redo removes that same slide even if its position has changed.
  A text redo waits while its slide is deleted. If the deck has since filled
  up, the delete stays in history until there is room to restore it.

Ownership of every returned string is documented on the type that carries it in
`deck/deck.odin`.

### Comments

`deck/comments.odin` holds comment threads (#90). A thread hangs on a slide,
an object on a slide, or a range of an object's text, and holds the comment
and its replies, each with the author's stable user ID and display name and
the time it was written or last edited. A thread is resolved (recording who
and when) and reopened. `add_comment`, `reply_comment`, `edit_comment` (own
messages only), `delete_comment` (own messages only; the last one takes the
thread), `delete_comment_thread`, `resolve_comment` and `reopen_comment` each
take one step in the acting author's undo history; undo and redo refuse
when someone else has changed the thread since. Callers pass the time, so the
engine never reads a clock. `comments_on_slide`, `comments_on_object`,
`detached_comments`, `comment_thread` and `comments_json` read them; the JSON
follows VisiWrite's thread shape.

Anchors keep up with edits. Text typed inside a range joins it, text at
its edges does not, deleted text leaves it, and a range whose text is all
deleted collapses but keeps its thread; an undo that restores the text
restores the range. Deleting the object or slide detaches the thread rather
than deleting it, and undoing the delete attaches it again; a thread saved
while detached is kept as an orphan. Duplicating or pasting never copies
threads. Threads are saved in the optional `cmnt` section, which older files
do not have.

### Agent plans

`edit_bridge/plan.odin` lets an agent propose a set of edits for the person
to review (#78), after VisiWrite's suggestions. Each slide advertises
`propose_plan` (text) and `add_slide` (text: the new slide's title, added
after that slide). A plan is JSON:

```json
{"agent": "Layout helper", "summary": "Tidy the opening slide",
 "changes": [{"label": "optional", "edits": [EDIT, ...]}],
 "edits": [EDIT, ...]}
```

`changes` groups edits that are accepted together; each entry of `edits` is a
change of its own. An `EDIT` is `{"object": "<id>", "revision": "<rev>",
"edit": "<advertised edit>", "text": "…"}` or with `"rect": {"x", "y",
"width", "height"}` for a rectangle argument; IDs and revisions may be
numbers or decimal strings. Every edit must be one the deck advertises for
its object, at the revision the agent read, and pass that edit's own checks;
otherwise the whole plan is refused with the edit's own result.

- A pending plan never changes the deck or what it saves, and plans are not
  saved: they live for the session, and opening or starting another
  document drops them. There is no file-format change.
- Each change gets a short label ("Title → Inter Bold", "Background →
  #0B1E3A", "Move picture left", "New slide after 3") and a place: on an
  object, on the slide as a whole, or a new slide. `preview_change` makes one
  change on a copy of the deck, with revisions far above the live deck's.
- An agent proposes; only a person (`origin == .Human`) accepts or rejects.
  `plan_accept` applies the chosen changes through their ordinary edits as
  the person's author with origin Agent, sealed into one batch: one undo
  step, which `deck.undo` and `deck.redo` take whole and which restores the
  deck's saved bytes exactly (`deck/batch.odin`). Accepting more of the same
  plan straight after joins that step. `plan_reject` decides against
  changes without touching the deck.
- A change whose object has been edited or deleted since the plan came is
  stale and is never applied. A background change is judged by the
  background alone, a new slide by its slide still being there, so other
  edits to the slide leave them fitting.
- `Review.agents` is the session's review setting: `.Edit` (the default)
  lets agents edit directly as before; `.Propose`, which only a person may
  set, turns an agent's direct edits into a plan for review. On the desktop
  it is **Edit > Review Agent Edits**.

## Saving and loading

`deck/codec.odin` turns a deck into bytes and back (`save`, `save_into`,
`load`). It touches memory only, so the same code and the same bytes serve the
native build and `js_wasm32`; reading and writing files is the caller's job.

Pictures resize proportionally. Arrange > Fill Slide centers the full picture and
scales it until it covers the slide. Moving the picture changes which part is
visible. Undo restores its previous position and size. The original image stays
in the deck.

Crop is non-destructive (#82): a picture keeps its whole image and a crop is
stored as insets (`deck.Picture_Crop`, in 1/100000 of the image, the units of a
.pptx source rectangle), so it can be changed or reset at any time and scales
with the frame. `deck.set_picture_crop` sets a frame and crop,
`deck.crop_pictures` applies Crop to Fill, Fit Picture, a crop to an aspect
ratio or Reset Picture to the selected pictures, and `deck.size_objects` sets
exact widths, heights and positions of pictures, shapes and groups (with an
optional locked aspect ratio); each is one undo step. Every renderer and the
.pptx exporter draw and write the crop, and .pptx import reads `a:srcRect`
back as a crop. Agents use the bridge: every shape and group advertises
`set_size` (`{"width":…,"height":…,"x":…,"y":…,"lock_aspect":true}` in EMU,
any field optional), and pictures advertise `crop_picture` (`fill`, `fit`,
`reset` or a ratio such as `16:9`) and `set_picture_crop`
(`left,top,right,bottom` insets; the image stays put and the frame moves);
`edit_bridge.picture_crop` reads a picture's frame, image and crop as JSON.

A picture can carry alt text, or be marked decorative, for screen readers
(#28). `deck.set_picture_alt` sets either as one undo step; it saves in a
`PICTURE_ALT` sub-tag only when used, so other decks save as before. .pptx
export writes the description as the picture's `descr` and the decorative
mark as its decorative extension, and import reads both back; the PDF puts
the description on the picture's marked content as `/Alt` and marks a
decorative picture as an artifact (the PDF has no structure tree, so this is
not a fully tagged PDF). Agents use the bridge: pictures advertise
`set_alt_text` (the description, empty to remove it) and `set_decorative`
(`true` or `false`), and `edit_bridge.picture_alt` reads
`{"alt_text":…,"decorative":…}`. On the desktop a picture's element text is
its alt text, so a driver's `inspect` shows it.

Text can link to a web page or an email address (#24). A link is a
character property, so it stays on its characters through typing, paste,
find and replace and undo; `deck.set_link` links a range (or, at a caret,
retargets or removes the link around it) as one undo step. It saves in a
`TEXT_LINKS` sub-tag only when used, and a reader from before links keeps
the text. .pptx export and import carry links as `a:hlinkClick` with
external hyperlink relationships; the PDF underlines linked text and adds a
link annotation for each one. Any scheme is stored, but only `http`,
`https` and `mailto` links are ever opened or annotated: a `file:` or
`javascript:` link from an imported file stays in the deck and does
nothing. Agents use the bridge: text advertises `set_link`
(`start,end,url`, an empty URL to remove), and `edit_bridge.text_links`
reads `[{"start":…,"end":…,"url":…,"opens":…}]`.

Design > Slide Size switches a deck between 16:9 and 4:3 (#23) as one undo
step; objects, masters and guides adapt as native/README.md's "Slide size"
describes. Agents use `set_slide_size`, offered on every slide, with `16:9`,
`4:3` or `<width> <height>` in EMU. PDF pages, PNG images, .pptx `sldSz` and
every view follow the deck's size, and a .pptx opens at its own size.

Saves write format version 10 (see [docs/format-v10.md](docs/format-v10.md)), a sectioned container (`SLSZ`, `FONT`, `MSTR`, `HDRF`, `SLDS`, `gude`, `ASET`) with slide masters, layouts, per-slide placeholders, backgrounds, headers/footers, guides, object locks, shape text, and a trailing CRC-32. Pictures reference PNG or JPEG bytes by SHA-256 and each referenced image is stored once in `ASET`. Rectangles use signed 32-bit English Metric Units (EMU) measured from the top left of a 12,192,000 × 6,858,000 (16:9) slide by default. The file starts with `VISIDECK`, a version and a slide count, and ends with a CRC-32. Integers are little-endian.

Opening any v1–v9 document migrates it to a synthesized master for its theme and the four built-in layouts with zero visual movement, preserving IDs, order, text, formatting, geometry, shapes, pictures, and layers. Earlier desktop readers (v1–v9) report `Unsupported_Version` for v10 files.

On reopen:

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

The native editor opens with `picture_check=.On_Use`. It verifies the document
structure, CRC-32 and asset SHA-256 digests before replacing the deck. It
defers image decompression until display or save. A picture with matching
checksums but damaged image data is reported when decoded. Save, recovery
writes and export check every referenced picture before replacing a file.

`edit_bridge/` advertises `replace_text` for titles, bodies and speaker notes.
Title and body IDs also advertise `set_rect`. Pass a Dagda `rect` argument
with whole EMU coordinates and positive width and height. At least part of
the box must lie on the slide. Text and geometry share the box's revision
and the author's undo history. Preview checks the proposal without changing
the deck. Commit checks its base revision again.

Groups (#85) are nodes in a slide's object tree: a group has a stable ID from
the object ID space, a name ("Group 1" when none is given) and a parent (the
slide or another group), and holds objects and groups. Its place in the
stacking order is that of its objects, which grouping closes up at the
frontmost member. `deck.group_objects`, `deck.ungroup`, `deck.group_restack`,
`deck.group_move` (an object or group into another group, or out to the
slide, at a given place among its new siblings; a group it leaves empty goes)
and renaming are each one undo step for their author; moving or resizing a
group (`set_rect` on its ID) scales its objects' boxes proportionally and keeps
their font sizes; deleting, copying and duplicating a group carry its objects.
Lock and hidden state live on objects only: locking or hiding a group sets it
on every object in it, a group reads as locked or hidden when all its objects
are, and any locked object in a group stops the group being moved, resized,
restacked or deleted, and no tree move shifts a locked object in the stacking
order. Comments anchor to objects, never to groups, and keep
their anchors through grouping and ungrouping. Agents reach groups through the
bridge: each slide advertises `group_objects` (`{"name":"…","objects":["…"]}`,
each object a decimal ID or a name), each group advertises `set_rect`,
`set_object_name`, `set_object_hidden`, `ungroup`, `bring_forward`,
`send_backward` and `delete_group`; `edit_bridge.object_tree` lists a slide's
tree as JSON (front to back, with parent and depth) and
`edit_bridge.find_object` finds an object or group by name or ID. On a slide
with groups, an object's `bring_forward` and `send_backward` step past a whole
group. Saving and PPTX are described in `docs/format-v10.md`.

Stacks (#86) lay a group's children out as a row or a column
(`deck/stack.odin`). The children go in stacking order, back to front, with a
gap between them and padding inside the group (both in points, stored in
EMU), aligned across the stack to its start, centre or end. Each child sizes
each way as fixed (its own size), hug (text fits its box: its longest line
across, its wrapped lines down; a stack inside a stack fits its own children)
or fill (an equal share of the room a fixed-size stack has left, or the
stack's full inner size across it); by default text hugs its height and
everything else is fixed. Pictures, lines and plain groups keep their size.
The stack's frame, padding included, is the group's bounds; it hugs its
children each way or keeps its size, and resizing it stops it hugging along
the axes the resize changed. Hidden children take no space; a stack holding a
locked object is frozen and its settings cannot change; stacks nest. After
every change the deck lays out the stacks of the slide it touched, and what
moves is part of the change's undo step for its author: a text edit that
reflows a row undoes in one step, and so do setting a stack, sizing a child
and reordering one (`deck.stack_move`, which moves it in the stacking order).
Undo and redo lay the stacks out again, so two authors editing one stack
converge. Every child's laid-out rectangle is saved as its own, so PDF, PNG,
the browser build, `.pptx` export (an ordinary group shape; the stack settings
are not exported) and readers without stacks show each object where it is.
Hugging text is measured with the PDF layout's fonts once a host calls
`export.install_stack_measure` (the desktop does), and otherwise
estimated. Each group advertises `set_stack`, `set_stack_child`,
`stack_move` and `add_to_group` to agents; `edit_bridge.stack_settings` reads
a stack (see `edit_bridge/stack.odin`).

`edit_bridge.open` opens a saved document over the bridge's live deck. It is
`deck.load` followed by re-advertising the loaded titles, so discovery can
resume at once on the same bridge. After a successful open, callers refresh
title and slide IDs, take new targets (old ones answer `Stale_Revision` or
`Unknown_Object`), and re-read anything shown from the deck; text borrowed from
snapshots and events before the open has expired. A refused open changes
nothing. The full list is on `open` in `edit_bridge/edit_bridge.odin`.

## Test

The tests need an Odin compiler matching the one Dagda pins (`dagda.lock` in the
Dagda repository; `dev-2026-12a` for the revision used here).

```sh
./scripts/test.sh
```

The script clones Dagda and office-formats at their pinned commits into
`.deps/dagda` and `.deps/office-formats` and runs the
native suites in `tests/deck` and `tests/edit_bridge`. It then builds the save
and load acceptance (`tests/codec_scenario`) and the open regression
(`tests/open_scenario`) for `js_wasm32` and runs it under
Node.js. It also builds `build/vdeck` and runs `tests/vdeck/test_vdeck.py`
against it with no display.
`tests/pptx_hostile` generates about a hundred hostile and broken
`.pptx` files (truncated archives, ZIP bombs, deep XML, relationship cycles and
escapes, absurd counts, bad pictures) and imports each in a process of its own,
checking it is refused or imported within time and memory bounds, without a
crash or a leak. These environment variables adjust it:

| Variable | Meaning |
|---|---|
| `ODIN` | Compiler to run. Defaults to `odin` on `PATH`. |
| `DAGDA_REPO` | Where to clone Dagda from. Defaults to the public repository; a local clone works too. |
| `OFFICE_FORMATS_REPO` | Where to clone office-formats from. Defaults to the public repository; a local clone works too. |
| `NODE` | Node.js to run the `js_wasm32` build with. Defaults to `node` on `PATH`. Without one the build still runs and the run is reported as skipped. |
| `PPTX_HOSTILE_ASAN` | `1` also imports the hostile `.pptx` files in a `-sanitize:address` build. It takes a few minutes. |
| `VDECK_STATIC` | `1` also builds the static `build/vdeck-static` (needs podman or docker), compares it with `build/vdeck` and runs it in a `FROM scratch` container. Without it, a `build/vdeck-static` built from the same commit is still compared. |

The Dagda commit is pinned in `scripts/dagda.sh`, and the office-formats
commit in `scripts/office-formats.sh`. office-formats
(https://github.com/VisiOffice/office-formats, AGPL-3.0) holds the hardened
ZIP, OPC and XML readers and the ZIP writer that every `.pptx` import and
export goes through; its README lists the limits it enforces.

## License

VisiDeck is available under the GNU Affero General Public License, version 3 or later, with a public plugin API exception. Commercial licensing is also available. See the [license notice](LICENSE) and [full license text](COPYING).
