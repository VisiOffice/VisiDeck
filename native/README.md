# VisiDeck native window (Linux)

A window over the headless deck in `../deck`: an outline row for every
slide's title, beside a fixed-aspect slide showing the selected slide's
headline and multiline body. Dagda's SDL host (`sdlhost.run`) runs the window. VisiDeck describes
the deck to it and takes finished edits back.

- Click an outline row to select that slide and edit its title there.
- Click the headline on the slide to edit the same title there.
- Click the body below the headline to edit its text. Enter splits a line,
  Backspace at the beginning of a line joins it, and Ctrl+V pastes multiple
  lines in one undo step. The body retains its document ID across moves.
- The window has a menu bar (File, Edit, View, Slide) over a short toolbar
  (Save, Undo, Add Slide). Click a menu's title to open it and an item to run
  it. A click on the title again, or anywhere else, closes it.
- Add Slide, on the toolbar and in the Slide menu, appends a slide titled
  "Untitled slide". It is selected, so its headline is on the slide to click
  and type in. A deck holds twelve slides; at twelve the toolbar's control
  reads "Deck is full" and neither it nor the menu's item does anything.
- Slide > Duplicate inserts a copy of the selected slide right after it, with
  the same title and body. The copy is selected. It is a slide of its own:
  editing either one leaves the other alone. In a full deck it does nothing.
- Slide > Move Up and Move Down move the selected slide one place.
- File holds Save and Save As, and Edit holds Undo.
- View > Hide Toolbar takes the toolbar away and moves the outline and slide
  up into its room. View > Show Toolbar puts it back.
- A bar in the margin marks the row of the slide that is on the canvas.
- The caret goes to the character boundary nearest the click, in either field.
- Type, or use an input method. Left, Right, Home and End move the caret, with
  Shift to select. Ctrl+A selects all. Backspace and Delete remove a character
  or the selection.
- Ctrl+Z undoes the desktop author's most recent change, whether a person or a
  local agent made it.
- Escape cancels a composition.
- A click in the field being composed cancels the composition and places the
  caret. A click in another field leaves the composition where it is.

## Who owns what

The deck owns each title's committed text, its revision, the author of every
change and the undo history. The window keeps no copy: each frame borrows the
text from the deck.

Dagda's host owns editing: keyboard focus, the caret, the selection,
input-method composition and its preedit, click-to-caret, and painting. There
is no editing code in this directory.

VisiDeck owns the rest, in `window.odin`:

- the selected slide;
- the window's layout, as one Dagda canvas that scales to fit the window;
- which deck title a field edits;
- committing a finished edit at the title's current revision as the desktop
  author, and asking the deck to undo;
- what a local agent may edit.

## One title, two fields

An outline row carries the deck's own title ID and the role `slide.title`. It
advertises `replace_text`, so an agent can find each title once. The selected
slide's body uses its document ID and role `slide.body` and advertises its
own revision-checked `replace_text`.

The headline shows the same title under an element ID of its own, with the role
`canvas.headline`. It is a second place to type, not a second object. Asking for
its edits answers `Unknown_Object`.

A title ID can be any non-zero 64-bit number, so the window does not derive the
headline's ID from the title's. When it starts it gives each headline, the
slide sheet and the status line the lowest IDs that no title in the deck uses,
and it finds the title behind a field by looking the field up.

`build/visideck --open <file>` starts the window on a saved document instead of
the built-in two slides. There is no file picker yet.

A document holds two to twelve slides (`deck.MAX_SLIDES`). The outline is as
tall as twelve rows and does not scroll, so every slide a deck can hold has a
row on screen whichever slide is selected, and the menu bar and toolbar sit
above it where a growing outline cannot reach them. A capacity above twelve
needs an outline that scrolls. The window shows a row for each slide, in
presentation order, and offers every title and the selected body to an agent. The host receives a row
and a headline per title plus the selected body. Only the body is multiline. A slide added
to the deck while the window is open is in the next frame: its row, its
headline, and its title for an agent. A field the person is typing or composing
in is not disturbed.

## The Compact layout

This is the first of two layouts named as VisiGrid names its own: Compact, a
classic menu bar over a short toolbar, and Ribbon, which is not built yet.
`menu.odin` holds it.

A command is one entry in `Command`. It has one role, one availability rule
(`command_available`) and one place it runs (`command_run`). The toolbar and
the menus only decide where a command is shown, so a toolbar button and a
menu item cannot disagree about whether the deck is full or whether there is
anything to undo.

| Menu | Command | Role | Available |
| --- | --- | --- | --- |
| File | Save | `deck.save` | the deck has a file |
| File | Save As | `deck.save_as` | the window can save and has a file chooser |
| Edit | Undo | `deck.undo` | the history has an entry |
| View | Hide Toolbar / Show Toolbar | `view.toggle_toolbar` | always |
| Slide | Add Slide | `deck.add_slide` | under twelve slides |
| Slide | Duplicate | `deck.duplicate_slide` | under twelve slides |
| Slide | Move Up | `deck.move_up` | not the first slide |
| Slide | Move Down | `deck.move_down` | not the last slide |

Save, Undo and Add Slide are also on the toolbar. Native Open and Present
are not built and have no entry.

The host has no menus, so these are made of what it has. A title is a button
(role `menu.title`). An open menu is a column of elements declared last in
the frame, which puts them on top for painting and for clicks. An available
item is a button and an unavailable one is a label, as the controls were
before. `window_pointer` closes the open menu on a press anywhere but on a
menu; the press still does what it does where it landed.

Every command but the View toggle is in every frame exactly once under its
own role, whether or not anything shows it. One that neither the toolbar nor
the open menu shows is declared beside the canvas, where it is not painted
and cannot be clicked, so an agent finds and invokes it by role as before
with no menu open. `inspect` reports such an element with a null
`visible_canvas_bounds`. When the toolbar already shows a command, the
menu's item for it is a second element with role `menu.item`.

A driver's activation runs the command and nothing else: it does not open or
close the person's menu, and it cannot open a menu or hide the toolbar. Those
are the person's view, not the deck.

What the keyboard does today is what the host does for any button: Tab
reaches a title, Enter or Space opens it, Tab moves into the open menu, and
Enter runs the item. See Known gaps for the rest.

The Add Slide button is a Dagda button (role `deck.add_slide`), so a click,
Enter or Space with the keyboard on it, and an agent's `invoke` all reach
`window_action`. The handler reads `sdlhost.current_action_origin()` during
dispatch. A local activation selects the appended slide. A driver activation
keeps the current slide, editable field, caret, and any active composition.
The same reading decides who the add is recorded as: a driver activation is
the desktop author's agent, a local one is the person, under one author ID.
At twelve slides the control becomes a label.

Save (role `deck.save`) writes a deck opened with `--open <path>` back to that
path as a version 1 document. `save_document` in `save.odin` first looks at the destination by its metadata
alone, without opening it, and refuses anything that is not an ordinary file
(a named pipe, a directory, a device). It then encodes the whole
deck, writes it to a new temporary file created exclusively in the same
directory and readable by its owner alone, then gives that file the
destination's permission bits (a destination that has gone leaves the new file
owner-only; any other trouble reading them stops the save), flushes and closes
it, and renames it over the destination, so the file is always the old document or the
new one. If any step fails the temporary file this save created is removed, and nothing else is, the file and the deck
are as they were, and the line under the slide (role `deck.save_status`) says
why; it reads "Saved" after a save until the deck next changes. Saving is not an
edit: selection, revisions and the undo history do not move. A deck that was not
opened from a file has nowhere for Save to write until Save As gives it one, and
until then its Save control is a label with no action.

Save As (role `deck.save_as`) is there for an untitled deck as well. It opens
the platform's file chooser through SDL (`save_as.odin`), which is what asks
before an existing file is replaced. The chosen path is written with the same
`save_document`, and only when that works does it become the document: the
next Save goes there, and for an untitled deck Save becomes available.
Cancelling changes nothing. A write that fails leaves the previous document in
place and says why under the slide. The chooser answers later, possibly on
another thread, so the answer is parked and taken on the window's thread before
the next frame; one chooser is open at a time.

The acceptance executable has `--test-save-as <file>`, which the tests use in
place of the chooser: each Save As reads the chosen path from `<file>`, and no
file is a cancel. The normal build has no such flag.

Duplicate (role `deck.duplicate_slide`) is a button in the same way and calls
`deck.duplicate_slide` on the selected slide. The copy takes the committed
title and body; a composition still open in a field is not text yet and is not
copied. Selection follows Add Slide: a local activation selects the copy, and
a driver activation keeps the current slide, its headline and body elements,
the caret and any active composition, and is recorded as the desktop author's
agent. One activation advances the deck revision once and adds nothing to
undo: Ctrl+Z goes on reverting text, in the copy back to what was copied, and
never removes the copy. At twelve slides the control becomes a label.

Move Up and Move Down (roles `deck.move_up`, `deck.move_down`) move the
selected slide one place with `deck.move_slide`. The selection is a slide ID,
so it goes with the slide: the same headline stays on the canvas under the same
element ID, with its caret. A direction with nowhere to go, up at the first
position or down at the last, is the same element as a label and offers no
action. A move is one deck revision, changes no title revision and is not in
the undo history. A driver's move is recorded as the desktop author's agent,
a local one as the person.
 A person who clicks the button
while composing gives up the
composition: the host cancels the preedit when the press lands outside the
field, and text the input method commits afterwards has no field to land in.
An add is not in the undo history:
Ctrl+Z undoes a rename of the new title and leaves the slide.

The tests also add a slide the way another participant would, without input,
through `--test-add-slide <file>`: while the window is open, writing a title to that
file adds a slide with that title, without any keyboard or mouse input. The
flag and its file watcher (`test_add_slide.odin`) are compiled only with
`-define:VISIDECK_TEST_ADD_SLIDE=true`. `build/visideck` has neither and
refuses the flag like any unknown argument.

The host is handed two lists when it starts, the fields it may edit and the
edits an agent is offered, and reads them again each time it needs them. Both
are as long as a full twelve-slide deck needs from the start, and the window rewrites
their contents before each frame; spare entries repeat the first, which Dagda
ignores. The host keeps focus, selection and a composition by a field's ID, so
no field changes its ID while it exists: the window keeps its own elements off
the title IDs the deck will assign next (`deck.upcoming_title_ids`).

During composition, an external rename with an outdated revision returns
`Stale_Revision`. A current rename of the composing title returns
`Busy_Composing` from either field. Previews and edits to other titles remain
available.

## Build and test

Needs SDL3, FreeType and a sans-serif TrueType font, the same as Dagda's SDL
host, an Odin compiler matching the one Dagda pins, and `python3` for the
acceptance run.

```sh
./scripts/native.sh test     # deck wiring, then the running window
./scripts/native.sh build    # build/visideck
```

`test` first runs `window_test.odin`, which needs no window. It then builds
its own executables under `build/acceptance`, leaving `build/visideck` alone,
starts `build/acceptance/visideck-acceptance` and drives it from `tests/native_window/acceptance.py`:
mouse, key, text and preedit events are pushed onto SDL's queue through the
host's `--control-stdin` channel, and a separate `dagda-client` process reads
and edits the deck over the window's socket. Each result is checked in the
pixels of both fields and in what the client sees.

The run uses SDL's `dummy` video driver unless `SDL_VIDEODRIVER` says
otherwise, so it needs no display. Set `VISIDECK_CAPTURE_DIR` to keep its PNGs.
`DAGDA_DIR` points the build at a Dagda checkout other than the one
`scripts/dagda.sh` fetches.

## Known gaps

- The host lays out one canvas per window and paints every element itself. The
  outline therefore scales with the slide, both fields use one text size, and
  the selected slide's row is not marked unless it has the keyboard.
- Titles are edited as a single line, and text wider than its field is not
  clipped.
- Dragging does not select text.
- The menus have no arrow keys and no Escape, no key opens them, and closing
  one does not give the keyboard back to the field it came from: a click on a
  title takes the keyboard from the field as a click on any button does. The
  host exposes no key events, no focus to save and restore, and no overlay,
  and this window does not work around that. The request to Dagda is the
  vault note `Projects/Dagda/Menu Bar Request.md`. `menu_keyboard_gaps` in the
  acceptance script prints what happens today.
- An unavailable menu item is drawn as a label, larger and centred, because
  the host has no disabled button.
- The commands kept beside the canvas are still Tab stops, so Tab passes
  through places with nothing drawn after the last menu title.
- A click outside an open menu both closes it and acts where it landed.
