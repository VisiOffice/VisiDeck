# VisiDeck native window (Linux)

An SDL3 window over the headless deck in `../deck`: an outline listing every
slide's title, beside a fixed-aspect canvas showing the selected slide's
headline.

- Click an outline row to select that slide and edit its title there.
- Click the headline on the canvas to edit the same title there.
- The caret goes to the character boundary nearest the click, in either view.
  A click during an input-method composition leaves the composition in place.
- Type, or use an input method. Left, Right, Home and End move the caret, with
  Shift to select. Ctrl+A selects all. Backspace and Delete remove a character
  or the selection.
- Ctrl+Z undoes the desktop author's most recent change.
- Escape cancels a composition, then clears the selection, then leaves the
  title.

## Who owns what

The deck owns each title's committed text, its revision and the undo history.
The window keeps no copy. Each layout borrows the text from the deck, and the
deck's observer triggers a new layout after every change, including changes the
window did not make.

The window owns view state only: the selected slide, which view has the
keyboard, and one `dagda.Text_Session` with the caret, the selection and any
input-method composition. A composition is shown in the focused view and is not
sent to the deck until it is committed.

An outline row and the canvas headline for the same slide carry the deck's own
title ID and role, so both views resolve to one title.

## Build and test

Needs SDL3, FreeType and a sans-serif TrueType font, the same as Dagda's SDL
host, and an Odin compiler matching the one Dagda pins.

```sh
./scripts/native.sh test     # drive a real SDL window through its event queue
./scripts/native.sh build    # build/visideck
```

The tests push mouse, key and text events with `SDL_PushEvent` and let the
window's own loop body take them off the queue. They use SDL's `offscreen`
video driver unless `SDL_VIDEODRIVER` says otherwise, so they run without a
display. Set `VISIDECK_CAPTURE_DIR` to save PNGs of the window at each step.

`DAGDA_DIR` points the build at a Dagda checkout other than the one
`scripts/dagda.sh` fetches.

## Not here yet

- Dragging does not select text.
- Titles are edited as a single line.
- Slides cannot be reordered from the window, though the outline follows a
  reorder made through the deck.
