# VisiDeck native window (Linux)

The side panel previews the deck beside the selected slide. Each numbered
thumbnail shows the theme, text boxes, shapes and embedded pictures. A blue
frame marks the selection. The current slide’s pictures appear on its first
frame. Other visible slides show a solid placeholder while their previews are
being built. The editor keeps the visible previews at thumbnail size.
If a picture is damaged, the editor reports it and preserves existing files
when Save, Export or a recovery write encounters it. Autosave captures slide
edits on the window thread. Its writer retains the immutable picture bytes
until it has checked and written its recovery copy.

- Click a thumbnail to select its slide. Up/Down and Left/Right step through the
  deck, Home and End select its endpoints, and Page Up and Page Down skip
  twelve slides. Tab to a slide number and press Enter to select it.
- Click the headline on the slide to edit its title. Its thumbnail updates
  as you type.
- Click the body below the headline to edit its text. Enter splits a line,
  Backspace at the beginning of a line joins it, and Ctrl+V pastes multiple
  lines in one undo step. The body retains its document ID across moves.
- The window has a menu bar (File, Edit, View, Slide) over a short toolbar
  (Save, Undo, Add Slide, Present). Hover over a toolbar button for its name.
  Save also shows its bound shortcut. Click a menu's title to open it and an item to run
  it, or press F10 (the first menu) or Alt and a title's first letter. Up and
  Down move through the items, skipping unavailable ones; Left and Right move
  between menus; Enter runs the item; Escape closes the menu. A click on the
  title again, or anywhere else, closes it. However a menu closes, the
  keyboard is back where it was, with the caret and any composition.
- Right-click a rail thumbnail or Slide Sorter tile, or press Shift+F10 (or
  Menu) on a focused thumbnail/tile or slide number, for Cut, Copy, Paste, New
  Slide, Duplicate Slide, Delete Slide, Layout ▸, Reset Slide, Hide Slide, Move
  Up, Move Down, and Present from This Slide. Opening the menu leaves the current slide
  selected; choosing an item locally selects the right-clicked slide first and
  acts on it.
- Add Slide, on the toolbar and in the Slide menu, appends a slide titled
  "Untitled slide". It is selected, so its headline is on the slide to click
  and type in. A deck holds 200 slides. At 200 the toolbar's control
  reads "Deck is full" and neither it nor the menu's item does anything.
- Slide > Duplicate inserts a copy of the selected slide right after it, with
  the same title and body. The copy is selected. It is a slide of its own:
  editing either one leaves the other alone. In a full deck it does nothing.
- Slide > Move Up and Move Down move the selected slide one place. On a rail or
  sorter context menu they select that slide first and move it one place.
- Slide > Hide Slide (also on the rail, Slide Sorter and slide context menus)
  hides the slide, or shows it again, in one undo step; the item is checked
  while the slide is hidden. A hidden slide stays in the deck, the rail and
  the sorter, dimmed with its number struck through (an element with role
  `thumbnail.hidden` and text "Hidden slide" names it for a driver), and the
  go-to-slide palette lists it as hidden. Present skips it and PDF export
  leaves it out; PPTX export keeps it marked hidden (`show="0"`) and PPTX
  import reads the mark. Slides keep their numbers: a hidden slide still
  counts in the rail and in Present's position. An agent sets the flag with
  the slide's advertised `set_hidden` edit (`true` or `false`).
- Design > Format Background… (also **Format Background…** on the slide
  context menu) opens a dialog for the selected slide's background. Ten
  swatches set a theme colour (Background 1 and 2, Text 1 and 2, Accent 1
  to 6), which follows a later theme change; **More Colours…** opens the
  host's colour picker for any colour. **Picture…** sets a PNG or JPEG
  picture that fills the slide (cropped to cover it) or, with **Fit**,
  fits inside it on the background colour; **Fill** and **Fit** re-place
  the current picture. **Hide Background Graphics** takes the master's and
  layout's art off this slide. **Reset Background** goes back to the
  layout's background and **Apply to All** gives every slide this slide's
  background and Hide Background Graphics setting. Every change is one
  undo step and the slide behind the dialog shows it at once; Escape or
  **Close** closes it. Reset Slide keeps the background.
- Backgrounds resolve slide, then layout, then master (format v10 §1.5),
  and the master's and layout's art (shapes and pictures, the layout's
  above the master's) draws behind the slide's content in the editor, the
  rail, Slide Sorter, Present, Presenter View (current and next slide, and
  the audience window), PNG export and PDF. A picture background is
  decoded once and kept in the window's picture cache, not per frame. On
  the editor's slide the backdrop sits under a clear surface that carries
  the slide's own ID and role, so a click or right-click on a background
  picture or on master art is a click on the slide. Drivers see the
  backdrop as `slide.sheet`, `slide.background_picture` and
  `slide.background_art` (`thumbnail.*` and `present.*` likewise). A deck
  with no picture background and no art draws exactly what it did before.
  An agent uses the slide's advertised `set_background` (`inherit`,
  `#RRGGBB`, `scheme accent1 [tint]`, or `picture fill|fit <sha256>` of a
  picture the deck holds), `set_hide_background_graphics` (`true` or
  `false`) and `apply_background_to_all` (no argument) edits.
- PPTX export writes each slide's resolved background as `p:bg`: a solid
  colour, or the picture as `a:blipFill`, cropped with `a:srcRect` to fill
  or inset with `a:fillRect` to fit; Hide Background Graphics is
  `showMasterSp="0"`. Import reads a slide's own `p:bg` (an sRGB or theme
  colour, or a picture) and `showMasterSp`, and a PowerPoint template's
  master and layout backgrounds and art (see "Opening PowerPoint
  templates"). A deck with a template of its own exports its masters' and
  layouts' backgrounds and art too (see "Exporting templates to
  PowerPoint").
- Insert > Comment… (Ctrl+Alt+M, also on the ribbon's Insert tab) opens
  the Comments dialog for the selected slide, ready to comment on what is
  selected: the selected text of a title, body, text box or shape, else the
  selected object, else the slide. View > Comments… opens the same dialog
  to read. It lists the slide's threads, one row each (where it is, who
  started it, the first line, how many replies, whether it is resolved),
  then any threads whose object or slide has been deleted, marked
  Detached; the selected thread's conversation shows below, with each
  author and time. Type in the field and choose **Comment** to start a
  thread, or **Reply** to answer the selected one; **Resolve** (or
  **Reopen**) and **Delete** act on the selected thread. Each is one undo
  step; Close or Escape closes the dialog. The desk's comments carry the
  login name and the stable ID `desktop`. Threads are saved in the deck
  (format v10 `cmnt`); duplicating or pasting objects or slides does not
  copy them. Drivers find the dialog's parts as `comments.panel`,
  `comments.thread`, `comments.conversation`, `comments.input`,
  `comments.add`, `comments.reply`, `comments.resolve`, `comments.delete`
  and `comments.close`.
- Insert > Header & Footer… opens a dialog for the selected slide's date,
  footer and slide number; **Date and Time…** and **Slide Number…** open
  the same dialog with that item focused. The date updates by itself in
  one of five formats (each button shows today's date in it) or is
  **Fixed** text; the footer is text; **Don't show on title slide** keeps
  all three off slides with a Title Slide layout. A small slide shows which
  items are on. Nothing changes until **Apply** (this slide gets settings
  of its own) or **Apply to All** (they become the deck's and every slide
  follows them), each one undo step; **Cancel** or Escape closes it
  changing nothing. Tab and Shift+Tab move through it and Space turns the
  focused item on or off.
- The resolved date, footer and slide number draw as labels in the
  layout's (or master's) date, footer and slide-number placeholders,
  aligned and sized as they say (left, centre and right in 12-point text
  by default), beneath the slide's own content: in the editor (under the
  clear slide surface, so clicks still reach the slide), the rail, Slide
  Sorter, Present, Presenter View (current and next slide, and the audience
  window), PNG export and PDF. Slide numbers count hidden slides. Drivers
  see `slide.date`, `slide.footer` and `slide.number`
  (`thumbnail.slide_*` and `present.slide_*` likewise). A deck with no
  header or footer settings draws, saves and exports exactly what it did
  before. An agent uses the slide's advertised `set_header_footer`
  (`inherit`, or items such as `date=auto:long;footer=on:Text;number=on;title=hide`)
  and `apply_header_footer_to_all` edits.
- PPTX export of a deck with header or footer settings writes `dt`, `ftr`
  and `sldNum` placeholders on each slide that shows them, the slide number
  as an `a:fld type="slidenum"` and an updating date as a `datetime` field;
  the master gets the deck's own settings in its placeholders and `p:hf`,
  with "Don't show on title slide" in a VisiDeck extension. Import reads
  them back, giving a slide settings of its own only where it differs from
  the master's, so a VisiDeck round trip gives the same file.
- Slide > Delete Slide removes the selection. The next slide is selected,
  or the previous slide at the end. Ctrl+Z restores and selects the deleted
  slide. Delete Slide (and slide Cut) are disabled on the last remaining slide.
- File holds New, Open, Save, Save As and Export ▸ (Export PDF, Export
  PowerPoint, and Current Slide as PNG…), and Edit holds Undo and Redo.
  New starts a fresh untitled deck. Open shows the platform file picker
  filtered to VisiDeck documents. The File menu also lists recent paths.
  All three actions ask about unsaved changes first. Ctrl+S (Save),
  Ctrl+Shift+S (Save As), Ctrl+O (Open) and Ctrl+N (New) are bound
  through Dagda's `App.menu_shortcuts`, Command on macOS. A shortcut
  leaves the keyboard where it was: with the caret in a field, Save As
  dismissed or answered, typing goes on at the caret.
  Ctrl+Shift+Z (Ctrl+Y on Windows) redoes through `App.on_redo`, and a
  focused field's redo through `App.on_text_redo`; redo is per author in
  the deck, like undo. Closing a window with unsaved changes is refused
  through `App.on_close_request` and asks Save, Discard or Cancel in the
  window. Save on an untitled deck opens the Save As picker. Canceling the
  picker returns to the prompt. A failed save shows its reason there and
  leaves the requested action pending. Save or Discard finishes a deferred
  close with `request_close`.
- **File > Export > Current Slide as PNG…** (also in the command palette as
  `deck.export_png`) opens a size dialog offering 1920×1080 by default, as well
  as 1280×720 and 3840×2160 (the same widths at the deck’s own shape, such as
  1920×1440 for a 4:3 deck), and then
  asks for a destination file through the same save dialog flow as PDF and
  PowerPoint export. The slide is rendered offscreen via `sdlhost.render_png`
  through Present’s slide-drawing path (theme, fonts, formatted text, bullets,
  alignment, shapes, pictures, and layer order) with no editor chrome, Present
  controls, or blank screens and nothing drawn for empty placeholders. Output is
  written through `atomic_write` so an existing file is never left half-written,
  corrupt pictures are refused before replacing a file, errors report on the
  status bar like other exports, and the editor keeps its focus, caret and
  selection through both successful and failed exports.
- The bottom status bar shows the selected slide’s position, the file state, the
  zoom percentage readout (click to fit the slide), and a Notes toggle button.
  Clicking a status label, zoom readout, or the empty bar keeps the active
  text field, selection and IME composition. A restored deck reads “Recovered, not saved yet” until saved.
- View > Hide Toolbar takes the toolbar away and moves the outline and slide
  up into its room. View > Show Toolbar puts it back.
- View > Toolbar Layout chooses **Compact** (the default) or **Ribbon**:
  tabs (Home, Insert, Design, Slide Show and View) over captioned groups of
  the same commands the menus run. **Ctrl+F1** (View > Toolbar
  Layout > Collapse Ribbon) collapses the ribbon to its tabs; clicking a tab
  then shows its commands until one is used. The layout and whether the
  ribbon is collapsed are kept in `~/.config/visideck/toolbar.txt` and change
  the window at once, keeping the selection, the caret and undo. A headless
  run starts in Compact unless `VISIDECK_TOOLBAR_SETTINGS` names a file to
  use instead.
- Each ribbon button runs its command through the same handler as its menu
  item, is enabled exactly when that item is, and shows the same on state
  (Bold, alignment, Gridlines, the theme in use). As the window narrows,
  groups shrink from the right a step at a time: large buttons become small,
  small buttons lose their labels, then a group becomes one button that lists
  its commands. Groups that still don't fit are hidden from the right behind
  a **More** button that lists them by name, and tabs that don't fit go
  behind a **»** button (fixed tabs first, so a contextual tab stays
  visible; the chosen tab is always shown). Layout, Audience Display, Select
  and Grid Spacing open a list of their menu items. An icon-only button is
  named by its tooltip and its accessible name. As in Compact, pressing a
  tab, a list or a text or arrange button keeps the caret in the text being
  edited.
- Every command on the menus is on the ribbon except File, Help, the
  appearance and toolbar layout settings, slide move and delete, object
  delete and duplicate, and Insert Placeholder (Slide Master view only);
  `test_compact_and_ribbon_offer_the_same_commands` lists each with its
  reason and fails if the layouts drift apart.
- Contextual tabs follow the fixed tabs, marked by accent text and an accent
  line above them, while the selection calls for them: **Shape Format** while
  every selected object is a shape, text box or placeholder; **Picture
  Format** while every one is a picture; **Text** while a box's or
  placeholder's text is being edited (not speaker notes). A selection that
  mixes pictures with other objects shows neither format tab. Selecting an
  object never changes the tab; when the chosen contextual tab's selection
  goes, by a click, undo or redo, the ribbon returns to the fixed tab last
  chosen.
- View > Zoom In (**Ctrl+=** or **Ctrl++**), View > Zoom Out (**Ctrl+-**), and
  View > Fit Slide (**Ctrl+0**) zoom the slide between 25% and 400% relative to
  its 960×540 logical point size without changing the document, undo history,
  Present mode, or exported files. **Ctrl+scroll wheel** over the slide stage
  (or a trackpad pinch) zooms around the pointer. Fit automatically refits the
  slide on window resize and when the rail, toolbar, or speaker-notes pane
  changes size. When zoomed past Fit, scrollbars appear on the slide stage and
  plain scroll wheel (or two-finger trackpad scroll) pans vertically while
  **Shift+scroll wheel** (or horizontal trackpad scroll) pans horizontally. All
  three commands are also in the command palette.
- View > Selection Pane opens a resizable right-hand panel listing every visible
  object on the current slide in layer order (top of the list = front), taking
  room from the slide area so the slide refits without overlap. Clicking a row
  selects that object on the canvas, Ctrl/Shift-click (or Ctrl+Space /
  Shift+Space / Shift+Up/Down) multi-selects, and canvas selection and text
  editing are reflected in the pane. Dragging a row to the insertion marker,
  clicking Move Up/Down, or pressing Alt+Up/Down reorders the object in one undo
  step. The pane follows slide changes, undo/redo, and collaborator edits, and
  its open/closed state persists for the window session only.
- Search objects by typing part of a name in the field at the top of the pane.
  Search ignores case and shows each match with its parent groups. **Ctrl+F**
  focuses the field while the pane has focus. **Enter** moves focus to the first
  result. **Escape** clears the filter and restores the previous tree.
- Click a group's triangle to collapse or expand it. With a row focused,
  **Left** collapses an expanded group or moves to its parent. **Right**
  expands a collapsed group or moves to its first visible child. The window
  remembers collapsed groups on each slide until the document closes.
- **Lock** or **Unlock** beside a row changes just that object or all the
  objects in that group in one undo step. **Ctrl+Shift+L** does the same
  for the focused row. A group shows **Unlock** once every member is locked.
  Shift selects a range of displayed rows. A selected group represents its
  descendants once on the canvas. Each row’s accessible name and driver-tree
  tooltip include its full name, level, lock and visibility state. Group rows
  also announce whether they are expanded or collapsed.
- Each Selection Pane row shows the object's name: the one it was given, else
  a default such as "Rectangle 3" or "Text Box 1: first words". Double-click a
  row, or press **F2** on the focused row, to rename it in place: the name is
  selected, **Enter** keeps the new one (as does clicking elsewhere), and
  **Escape** cancels. An empty name, or the default left as it was, stores
  nothing. A stored name is also the object's accessible name on the canvas.
  An unnamed picture with alt text shows its first words ("Picture 1: Sales
  chart…"), and a decorative one "Picture 1 (decorative)"; on the canvas a
  picture's alt text is its accessible name, ahead of any stored name.
- Each row has a **Hide**/**Show** button, and the pane has **Show All** and
  **Hide All** for the slide. **Ctrl+Shift+H** (`selection_pane.toggle_hidden`)
  hides or shows the focused row, or else the selected objects. A hidden object
  stays in the pane, dimmed and announced as hidden, and can be selected there,
  but the canvas, thumbnails, Present, Presenter View, PNG and PDF export do not
  draw it, and canvas clicks, Select All and Tab skip it. Every rename, hide,
  show, Show All and Hide All is one undo step for its author. Agents rename and
  hide any title, body, placeholder, text box or shape through the advertised
  `set_object_name` (the name; empty clears it) and `set_object_hidden` (`true`
  or `false`) edits. PPTX export writes each name, and `hidden="1"`, on the
  object's `cNvPr`; PPTX import reads both back, dropping PowerPoint's own
  generated names ("Rectangle 3", "TextBox 4") so those objects keep their
  defaults.
- Edit > Select ▸ All selects every object on the slide (or all text while a
  text field is focused, matching Ctrl+A); Edit > Select ▸ Objects leaves any
  active text edit and selects every visible object on the slide. Both are also
  named actions (`object.select_all`, `object.select_objects`) in the command
  palette.
- Press **F6** / **Shift+F6** to cycle keyboard focus between open editor
  regions (slide canvas, speaker notes, Selection Pane, and slide rail). The
  Selection Pane is also reachable by **Tab** as one vertical list stop: Up/Down
  and Home/End move through rows, Enter/Space selects, Alt+Up/Down reorders, F2
  renames and Ctrl+Shift+H hides or shows.
- Present, on the toolbar and in the View menu, presents the deck in the
  window, starting on the selected slide; see Present mode.
- A bar in the margin marks the row of the slide that is on the canvas.
- The caret goes to the character boundary nearest the click, in either field.
- Type, or use an input method. Left, Right, Home and End move the caret, with
  Shift to select. Ctrl+Up and Ctrl+Down (Option+Up and Option+Down on macOS)
  move between hard paragraphs, with Shift to extend the selection, in titles,
  bodies, independent text boxes and speaker notes. Ctrl+A selects all.
  Backspace and Delete remove a character or the selection.
- Ctrl+Z undoes the desktop author's most recent change, whether a person or a
  local agent made it.
- Escape cancels an active IME composition. When not composing and no dialog,
  menu, popup, command palette, Format Painter or placement mode is open, Escape
  ends text editing in a title, body, placeholder or text box and frame-selects
  that box (so arrow keys nudge it and Delete removes a text box); a second
  Escape clears the selection. In speaker notes, Escape leaves the notes field
  and returns keyboard focus to the slide canvas with nothing selected.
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
own revision-checked `replace_text`. Both document IDs also advertise
`set_rect` in slide EMU, with the same revision as their text.

Click the title or body border to select its box. Drag the border to move it,
or drag one of the eight handles to resize it. Escape cancels a drag.
Releasing the mouse records one undo step. Click the slide background to
clear the selection. Text inside the box stays editable during a drag.

**Shift+click** or **Ctrl+click** (**Cmd+click** on macOS) on a shape, picture,
text box or placeholder toggles that object in or out of a multi-selection
(marquee dragging on the slide background and **Ctrl+A** with no text field
focused also select multiple objects). **Ctrl+click** inside an editable text
box or placeholder selects it as an object and leaves text editing instead of
placing the caret; **Shift+click** inside an unfocused text box does the same,
while **Shift+click** inside the field currently being edited keeps extending
its text selection. Plain clicks inside editable text boxes still place the
caret as before. Multi-selected objects can be moved, aligned, distributed,
formatted, copied or deleted together in one undo step.

With a box selected and text editing inactive, each arrow key moves it by
one pixel at 96 dpi. Hold Shift for ten pixels. Undo reverses one nudge.
Clicking into another field clears the selection frame. The title, body and
speaker notes follow the slide theme as soon as it changes.

**Arrange > Lock** (**Ctrl+Shift+L**, `arrange.lock`) locks the selected
objects so a finished logo, background picture or caption cannot be moved by
accident; with every selected object already locked the same item reads
**Unlock**. Each object's context menu has the same Lock or Unlock item for
that object. Locking or unlocking is one undo step, from the person or a
driver. A selected locked object shows a dashed frame with a small padlock
above its top-right corner instead of the eight resize handles, and the pointer
over its border stays the default arrow. Drags, handles, arrow-key nudges,
Bring/Send, Align, Distribute, Fill Slide, Delete and Cut leave a locked object
unchanged, and those commands are unavailable while it is the selection; in a
multi-selection they act on the unlocked objects only (a locked member still
anchors Align, and stays selected after Delete). A locked object can still be
selected, copied, its text edited and its formatting changed. Reset Slide and
layout changes keep a locked title or body where it is. An undo or redo that
would move or remove a locked object is refused until it is unlocked. Locks are
saved with the deck (older files open with nothing locked); duplicating a slide
keeps them, while pasted objects and Duplicate Text Box copies start unlocked.
PowerPoint export writes the no-move and no-resize locks, and import locks any
object that has either. Present, thumbnails, PDF and PNG never show the lock.

**Arrange > Group** (**Ctrl+G**, `arrange.group`) puts two or more selected
objects or groups into a new group named "Group N"; **Arrange > Ungroup**
(**Ctrl+Shift+G**, `arrange.ungroup`) takes the selected groups apart and
selects what was in them. Both are one undo step and are also on the ribbon's
Group panel, with icons of their own, and on every object's right-click menu:
**Group** there is on when the object is one of two or more selected, and
groups the selection (Ctrl+G); **Ungroup** is on for a group, or for an object
selected with groups. Right-clicking a selected group's frame (or Shift+F10
with the group selected) opens the object menu for the group: Cut, Copy,
Paste, Bring to Front ▸, Send to Back ▸, Align ▸, Group, Ungroup, Lock and
Delete, each acting on the whole group. Grouping objects that are not next to each other in the stacking
order brings them together at the frontmost one; a locked object that would
have to move refuses the group. A click on an object in a group selects the
group: one frame and handles around all of it (driver role `slide.group`, its
ID the group's). Dragging moves the whole group; a handle resizes it, scaling
each object's box in proportion while text keeps its font size. A
double-click enters the group and selects the object or inner group under the
pointer; while inside, clicks select its children. **Escape** steps out to the
group holding the selection, then clears it; a click outside the group leaves
it. Bring/Send act on a group as one object among its siblings, Align and
Distribute use its bounds, Copy, Cut, Paste and Delete carry everything in
it, and a pasted or duplicated group gets a new ID. Locking or hiding a group
locks or hides every object in it; a group with any locked object cannot be
moved, resized, restacked or deleted. Comments stay on the objects they were
made on. The Selection Pane lists each group above its objects, indented by
depth: click a group row to select the group, rename it with a double-click
or **F2**, hide it with its Hide button, and move a row among its siblings with
**Alt+Up**/**Alt+Down**. Dragging a row moves the object or group in the tree:
dropped on the middle of a group's row (outlined in the accent colour) it goes
into that group, in front of its objects; dropped between two rows it goes in
front of the row below, in that row's group, so a drop between a group's
children joins the group and one below its last child leaves it; dropped below
the last row it goes to the back of the slide. The insertion marker is
indented to the depth the row would land at. Each drop is one undo step; a
locked object, or a move that would shift one in the stacking order, is
refused with a message, and a group a drop leaves empty goes.

**Arrange > Stack Layout…** (`arrange.stack_layout`, also on the ribbon's
Group panel) opens a small dialog (driver role `stack.panel`) for the selected
group, or for the stack holding the selected object: **Direction** None, Row
or Column; **Align** Start, Center or End across the stack; **Gap** and
**Padding** in points (− and + step by 4 pt); and **Fit to contents**
Width and Height, which make the group hug its children each way. **Apply**
sets them as one undo step and lays the stack out (Row or Column on a group
that had no stack starts it at its current bounds plus the padding);
**Cancel** or **Escape** changes nothing, and **None** takes the stack off,
leaving everything where it is. A group holding a locked object is refused
with a message. Once you have entered a stack's group, dragging one of its
children moves it to the place in the stack nearest where it is dropped,
reordering it in one undo step; it does not stay where it was let go.
Resizing a child sets its size, and the stack then sizes it again along any
axis it hugs or fills.

The Insert menu adds graphics above the text boxes. Each shape has its own
stable object ID and revision. The driver advertises `set_rect`, `delete_shape`,
`bring_forward`, and `send_backward`. Filled shapes accept `set_fill`; outlines
accept `set_outline` and `set_outline_width`. Colors use `#RRGGBBAA` and
dimensions use decimal EMU. Rectangles also accept `set_corner_radius`.
For a line, `set_line_points` takes four comma-separated EMU coordinates in
start-x, start-y, end-x, end-y order. All edits support preview and stale-target
checks. The native editor and Present draw the stored graphics through Dagda.
A level or upright line is stored 1 EMU tall or wide; the editor, thumbnails,
Present and PNG export hand Dagda a zero-height or zero-width box for it, which
Dagda (v0.17 and later) draws at the line's stroke width.
Press **Delete** or choose **Edit > Delete** to remove a selected shape.

**Insert > Shapes ▸** (`insert.shapes`, also on the ribbon's Insert and Shape
Format tabs) offers Rounded Rectangle, Triangle, Right, Left, Up and Down
Arrow, Chevron, Star and Speech Bubble (`insert.rounded_rectangle`,
`insert.triangle`, `insert.right_arrow`, `insert.left_arrow`,
`insert.up_arrow`, `insert.down_arrow`, `insert.chevron`, `insert.star`,
`insert.callout`). Each is a rectangle with another outline: it takes fill,
outline, text, layer order, nudging, snapping, grouping, locking and undo as
a rectangle does, and is drawn as its outline in the editor, thumbnails,
Present, PNG, PDF and .pptx (as the matching preset). In the editor the
shape's element (`shape.rectangle`) stays its box for selecting and resizing,
with its outline (`shape.outline`, a path) right under it. While one unlocked
preset is the only thing selected, a yellow handle (`shape.adjust_handle`)
sets the rounded rectangle's corner, the triangle's apex, an arrow's head and
shaft, the chevron's point, the star's inner points or the speech bubble's
tail; dragging it previews the change and letting go is one undo step. The
Selection Pane names them by outline ("Triangle 2"). Agents insert any shape
with `insert_shape` on the slide (`triangle` or `star 914400,914400,1828800,1828800`:
a name, then optionally `x,y,width,height` in EMU; the names are
`rectangle`, `rounded_rectangle`, `ellipse`, `triangle`, `right_arrow`,
`left_arrow`, `up_arrow`, `down_arrow`, `chevron`, `star` and `callout`) and
change a preset's adjustment with `set_shape_adjust` (one to three
comma-separated values in the .pptx preset's 1/100000 units); `insert_art`
takes the same names on a master or layout. The object list an agent reads gives a preset's
`kind` by its name.

Rectangles (presets included) and ellipses hold text; lines and pictures do not. Double-click a
rectangle or ellipse, press **Enter** or **F2** while it is selected, or choose
**Edit Text** from its right-click menu to type in it. **Esc** ends editing and
leaves the shape selected. While the text is not being edited, a click on it
selects and drags the shape, and its right-click menu is the shape's. The text
wraps inside the shape less a small inset; in an ellipse it wraps inside the
largest rectangle the ellipse contains. It is centred by default, 18 pt, and its
colour contrasts with the fill (light text on dark or accent fills, dark text on
light or transparent ones) unless a run sets a colour. Bold, italic, underline,
alignment, font, size, colour, Larger/Smaller Text, Find and
Replace and spell check work on it as on a text box. **Format > Vertical
Alignment ▸ Text at Top**, **Text in Middle** and **Text at Bottom** place it
vertically in the shape, and the menu checks the current one.
Every change is one undo step, and the text moves, copies, groups, restacks and
deletes with its shape. Thumbnails, Present, PNG, PDF and PPTX export draw it,
and PPTX import reads it back.

Drivers edit a shape's text through the shape's ID: rectangles and ellipses
advertise `replace_text`, `set_character_style`, `set_paragraph_alignment`,
`set_font_family`, `set_character_size`, `set_font_size` (the default size), `set_text_color` and `set_text_valign`
(`top`, `middle` or `bottom`), with preview and stale-target checks like every
other edit. The text is drawn as a label with the role `shape.text` under an
element ID of its own, so the shape keeps its ID for selection and handles.

Typing while a shape is merely selected does not yet start editing its text:
the host passes typed text only to a focused field.

The headline shows the same title under an element ID of its own, with the role
`canvas.headline`. It is a second place to type, not a second object. Asking for
its edits answers `Unknown_Object`.

Document IDs can use the full non-zero 64-bit range. The window assigns its
own element IDs clear of live slides and fields, deleted slides reserved for
undo, and IDs the deck will allocate as it grows. It checks those reservations
again after deletion and restoration.

`build/visideck --open <file>` (or `build/visideck <file>`) starts the window
on a saved document instead of the built-in two slides. The same document
can be reopened from the recent files in the File menu. Open and Save As
use the platform file picker. Save As suggests `.vdeck` and adds it to a name
without an extension. Older `.visideck` files still open and Save keeps their
original paths.

A document holds 1 to 200 slides. The panel shows up to twelve previews in presentation
order, filling one column before the next. For larger decks, Page Up and Page Down select the
corresponding row on the adjacent page, stopping at the last slide on a
short final page. Each button is disabled at its end of the deck. The page
follows the selection after adding, moving, deleting or restoring a slide.
The driver can edit every title by ID across pages and the selected body.

## The Compact layout

This is the first of two layouts named as VisiGrid names its own: Compact, a
classic menu bar over a short toolbar, and Ribbon, tabs over the same
commands. `menu.odin` holds the commands and the Compact toolbar;
`toolbar_layout.odin` holds the choice and the ribbon's tab row, and
`ribbon.odin` holds each tab's groups, how they shrink, and the lists that
collapsed groups and submenu buttons open.

Dagda buttons draw text only, and an image drawn over a button would take
its clicks. So a ribbon button is a transparent Button over its own
background, icon and label, which are drawn beneath it. The button keeps the
clicks, hover, focus, tooltip and accessible name; the ribbon repaints its
face when the pointer moves on or off it.

A command is one entry in `Command`. It has one role, one availability rule
(`command_available`) and one place it runs (`command_run`). The toolbar and
the menus only decide where a command is shown, so a toolbar button and a
menu item cannot disagree about whether the deck is full or whether there is
anything to undo.

| Menu | Command | Role | Available |
| --- | --- | --- | --- |
| File | New | `file.new` | always (asks about unsaved changes) |
| File | Open | `file.open` | always (asks about unsaved changes) |
| File | Save | `deck.save` | the deck has a file |
| File | Save As | `deck.save_as` | the window can save and has a file chooser |
| File | Export ▸ Export PDF | `deck.export_pdf` | editing, with an exporter and file chooser |
| File | Export ▸ Export PowerPoint | `deck.export_pptx` | editing, with an exporter and file chooser |
| File | Export ▸ Current Slide as PNG… | `deck.export_png` | editing, with an exporter and file chooser |
| Edit | Undo | `deck.undo` | the history has an entry |
| Edit | Cut / Copy | `edit.cut` / `edit.copy` | the focused field has selected text, a slide object is selected, or a slide is targeted in the rail or Slide Sorter |
| Edit | Paste | `edit.paste` | the focused field can paste clipboard text, or the clipboard holds VisiDeck slides, objects, or a picture |
| Edit | Paste as Plain Text | `edit.paste_plain` | a text field is focused, not composing, and the clipboard holds text |
| Edit | Format Painter | `edit.format_painter` | a text field or non-picture slide object is selected, or Format Painter is active |
| Edit | Find… | `edit.find` | in Normal View |
| Edit | Replace… | `edit.replace` | in Normal View |
| Edit | Review Agent Edits (check mark) | `edit.review_agents` | not presenting and no prompt open; a person only |
| Edit | Redo | `deck.redo` | the desktop author has an undone change |
| View | Hide Toolbar / Show Toolbar | `view.toggle_toolbar` | always |
| View | Toolbar Layout ▸ Compact / Ribbon | `view.toolbar_compact` / `view.toolbar_ribbon` | always (the person's, not a driver's) |
| View | Toolbar Layout ▸ Collapse Ribbon | `view.collapse_ribbon` | the ribbon is shown |
| View | Notes | `view.toggle_notes` | in Normal View |
| View | Zoom In | `view.zoom_in` | in Normal View, below 400% |
| View | Zoom Out | `view.zoom_out` | in Normal View, above 25% |
| View | Fit Slide | `view.zoom_fit` | in Normal View |
| View | Present | `view.present` | editing |
| View | Present from First Slide | `view.present_first` | editing |
| View | Use Presenter View | `view.use_presenter_view` | always (checked by default with two displays) |
| View | Audience Display ▸ Automatic, or a display | `view.audience_display.*` | always |
| View | Slide Master / Close Master View | `view.slide_master` | editing, not in a dialog |
| Insert | Placeholder ▸ Title, Content, Text, Picture, Date, Footer, Slide Number | `insert.placeholder_*` | in Slide Master view; a master holds one of each kind |
| View | Ruler | `view.ruler` | in Normal View (the person's, not a driver's) |
| View | Snap While Dragging ▸ To Objects / To Slide Edges and Centre / To Guides / To Grid | `view.snap_objects` / `view.snap_slide` / `view.snap_guides` / `view.snap_grid` | in Normal View (the person's, not a driver's) |
| View | Grid and Guides ▸ Show Grid | `view.show_grid` | in Normal View |
| View | Grid and Guides ▸ Show Guides | `view.show_guides` | in Normal View |
| View | Grid and Guides ▸ Grid Spacing ▸ | `view.grid_spacing.*` | in Normal View |
| View | Grid and Guides ▸ Add Vertical Guide | `view.add_vertical_guide` | in Normal View, fewer than 32 guides |
| View | Grid and Guides ▸ Add Horizontal Guide | `view.add_horizontal_guide` | in Normal View, fewer than 32 guides |
| Slide | Delete Slide | `deck.delete_slide` | more than one slide |
| Slide | Add Slide | `deck.add_slide` | fewer than 200 slides |
| Slide | Duplicate | `deck.duplicate_slide` | fewer than 200 slides |
| Slide | Move Up | `deck.move_up` | not the first slide |
| Slide | Move Down | `deck.move_down` | not the last slide |
| Slide | Hide Slide (checked while hidden) | `slide.hide` | editing, no modal prompt or file dialog |
| Design | Format Background… | `design.format_background` | in Normal View, editing, no modal prompt or file dialog |
| Insert | Symbol… | `insert.symbol` | a text field (title, body, text box or speaker notes) has caret focus |
| Insert | Header & Footer… | `insert.header_footer` | in Normal View, a slide selected, no modal prompt or file dialog |
| Insert | Date and Time… | `insert.date_time` | as Header & Footer… |
| Insert | Slide Number… | `insert.slide_number` | as Header & Footer… |

Save, Undo, Add Slide and Present are also on the toolbar. Present mode hides the editor menus.

The menus are the host's: `App.menus` for the menu bar and
`App.context_menus` for the rows. The host draws them over the canvas,
opens and closes them, handles the pointer and the keyboard while one is
open, and gives the keyboard back to where it was when one closes, with the
caret, the selection and any composition. A menu and its items are not
canvas elements and not Tab stops. An item reaches `window_action` as an
ordinary `Activate`, from the person (`.Local`) or a driver (`.Driver`).
Both slices are borrowed for the whole run from `Window.menus`;
`menus_sync`, which runs in the frame builder, keeps each item's ID, text
and availability up to date there.

A driver finds every command by its role whether or not its menu is open:
the host lists each item with its role, a button with `activate` while it is
available and a label without it otherwise, and with empty bounds while its
menu is closed. A command's role is its menu item's. The toolbar's buttons
have roles of their own (`toolbar.save`, `toolbar.undo`,
`toolbar.add_slide`, `toolbar.present`), so each command role names exactly one element. The
host also lists each menu title, role `menu.title`, under an ID it makes up.

A driver's activation runs the command and nothing else: it does not open,
close or move the person's menu, and it cannot hide the toolbar, change its
layout or collapse the ribbon, or start,
move or end a presentation, which are the person's view and not the deck.

### Layouts and placeholders

**Slide > Layout ▸** (and the slide canvas menu's Layout ▸) lists the deck's
own layouts, in the order its master holds them, with the slide's layout
checked; up to twelve are listed. A new deck has seven: Title and Content,
Title Slide, Section Header, Blank, Title Only, Two Content and Comparison. A
deck saved by an earlier VisiDeck keeps the four it had. Each item's role is
`layout.title_content`, `layout.title_slide`, `layout.section_header`,
`layout.blank`, `layout.title_only`, `layout.two_content`, `layout.comparison`
or `layout.picture_caption` for the first layout of that kind, and
`layout.choice_N` (its place in the list) for any other.

The rail's and Slide Sorter's Layout ▸ submenus, the toolbar's New Slide
layout picker (`toolbar.layout.option`) and its layout dropdown list the same
layouts with the same labels. A rail item's role is the Layout menu role behind
`outline.` (`outline.layout.two_content`) and a sorter or slide-number item's
behind `thumbnail.`; the rail and sorter check the slide's own layout. A slide
added from the picker gets that layout and an empty placeholder for each of its
placeholders after the title and body, in one undo step.

Choosing a layout keeps the slide's content, in one undo step. The title goes
to the layout's title and the body to its first body, subtitle or content
placeholder; every other placeholder goes to the layout placeholder with the
same type and index, or failing that to one of the same kind (body, subtitle
and content count as one kind), those with text first. A matched placeholder
moves to where the layout puts it unless it is locked. One the layout has no
place for stays where it is if it has text, a picture or a lock, and goes
otherwise. Each layout placeholder left over arrives as a new, empty
placeholder. Undo puts back the old layout, and redo the same placeholders
with the same IDs.

A placeholder after the title and body (role `slide.placeholder`, named in the
Selection Pane by its type and index, such as "Body 2") edits, formats, moves,
resizes, locks, restacks and undoes like a text box, with the size its layout
gives its text, and shows "Click to add text" while empty. Thumbnails
(`thumbnail.placeholder`), Present (`present.placeholder`), PNG and PDF export
draw it, PPTX export writes it as a placeholder of its type and index, and PPTX
import keeps the text of every title, body, subtitle and content placeholder
on a slide. A driver can `replace_text`, `set_rect`, `restack` and apply the
character and paragraph formatting edits to it. A body, subtitle or content
placeholder edits as a list like the body: its text menu has Bullets and
Indent, Tab and Shift+Tab indent there, Return continues a bullet, and the
Format Painter carries list formatting into it. A title placeholder has the
text box's menu.

### Slide Master view

**View > Slide Master** (`view.slide_master`) edits the deck's master and
its layouts in place. The rail (`master.row`) lists the master and, indented
under it, each layout with the slides that use it ("Title and Content ·
slide 2, 3" or "· unused"); the canvas shows the one selected, opening on
the selected slide's layout, with its background, the master's art under a
layout's, its own art (`master.art`, `master.text_box`, `master.art_text`;
the master's art on a layout is `master.inherited_art`) and its
placeholders (`master.placeholder`, with "Click to edit title style" and
the other prompts drawn in the style the slides get, in a grey
`master.placeholder_frame`).

- Click a placeholder or art object to select it (`master.frame` and eight
  `master.handle`s); drag it or its edges to move or resize it, or use the
  arrow keys (Shift for ten steps); Delete removes it. Escape ends a rename
  or drag, then clears the selection, then closes the view. With nothing
  selected Up, Down, Home and End move through the rail.
- The toolbar's Font, Size, B, I, U and Text Colour, and Format's Bold,
  Italic, Underline, Strikethrough, Larger and Smaller Text, set the selected placeholder's
  style on the master or layout (the master's title style, or its body
  style for the other placeholders); Fill and Outline colour an art shape.
  Design's themes apply to the master. Insert's Rectangle, Ellipse, Line,
  Picture and Text Box add art, and Insert > Placeholder ▸ adds a
  placeholder. A selected art text box is typed into in place.
- Right-click a rail row for **Add Layout**, **Duplicate Layout**, **Rename
  Layout** (typed into the row, Enter to keep it) and **Delete Layout**
  (`master.add_layout` and so on). The master's row only adds. Deleting a
  layout moves its slides to the nearest remaining layout with their
  content, the way Slide > Layout does; undo puts them back.
- Every change is one undo step and shows at once on every slide that
  uses the master or layout, in the editor, the rail, Slide Sorter,
  Present and exports. Slide commands, Find, Zoom, Slide Sorter and the
  Format Painter wait for Normal View.
- **Close Master View** (`master.close`), the same View item, or Escape
  returns to Normal View on the slide that was selected. **Present** closes
  Slide Master view first and presents from that slide.

An agent edits a master or layout through the edits it advertises in the
edit bridge (`add_layout`, `insert_placeholder`, `insert_art`,
`set_text_style`, `apply_theme`, `set_background`, `rename_layout`,
`duplicate_layout`, `delete_layout`, `move_layout`,
`set_show_master_shapes`, and `set_rect`, `delete`, `set_text`, `set_fill`
and `set_outline` on its objects); each is the same one undo step a person
gets. A deck whose master was never edited draws, saves and exports
exactly as before.

### Opening PowerPoint templates

File > Open of a `.pptx` whose template is its own (any file VisiDeck did
not write) brings the template across: each theme's colours, colour map and
heading and body fonts; every master (up to eight) with its background,
title, body and other text styles for levels 1 to 9, placeholders and art
(shapes, pictures, lines and text boxes); and every layout (up to 32 a
master) with its name, placeholders, art, background, colour map override
and "show master shapes". Slide > Layout, the toolbar's Layout menu and the
rail's menus list those layouts by name, and a slide added from one takes
its placeholders and styles. Each slide keeps the layout PowerPoint gave
it; its placeholders are matched to the layout's by `idx`, then by type,
and one without a place or style of its own takes the layout's, then the
master's. The body font becomes the deck's default font. A file VisiDeck
exported, or one with no master, opens on the built-in master as before.

What VisiDeck cannot draw becomes the closest thing it can: a gradient its
first colour, a pattern its foreground colour, a picture-filled shape a
rectangular picture, a group on a master or layout its objects (a group
on a slide stays a group), a rotated object upright, a
numbered list bullets, and a slide size outside 1 to 56 inches stretched to
16:9. Any other size, 4:3 included, is kept (see Slide size).
Shadows and other effects, 3-D, dashes and arrowheads are left off, and
tables, charts, custom shapes and pictures that are not PNG or JPEG are
left out. A small panel at the top of the slide (`import.notice`) says
what came across ("Imported 1 master and 4 layouts from PowerPoint with 1
difference", `import.summary`); **Details** (`import.details`) lists each
kind of difference with how many there were and where the first was
(`import.lines`), and **×** (`import.dismiss`) closes it. It does not
block editing and does not come back for that file.

### Exporting templates to PowerPoint

Export PowerPoint of a deck whose template is its own (one opened from a
PowerPoint template, or whose master was edited) writes that template: a
`slideMaster` part for every master, with its background, art,
placeholders, colour map and title, body and other text styles for levels
1 to 9; a theme for each master with its colours and heading and body
fonts; and a `slideLayout` part for every layout, with its name, type,
placeholders, art, background, colour map override and "show master
shapes". Each slide names its own layout. A placeholder a slide inherits
is written with no place or style of its own, so moving it on the layout
in PowerPoint moves it on the slide; one the slide moved or restyled keeps
its place, list style and runs. Scheme colours stay scheme colours, lines
are connectors, and hidden slides and dates, footers and slide numbers work
as before. Opening the exported file brings the same masters, layouts,
theme and slides back.

A deck on the built-in master, in any theme, still exports the single
generic master and layout it always has, at the same size and speed.

Some things are not written: a picture placeholder's picture, gradients,
effects and other PowerPoint features VisiDeck has no model for. The
slide size is the deck's (`type="screen4x3"` for 4:3). Text boxes and shapes on masters and
layouts are written with their look in full rather than inherited, and a
master named exactly "VisiDeck Theme" with one layout and no art opens
again on the built-in master.

### Rail and Slide Sorter menus

Every visible slide thumbnail in the side rail and every tile in the Slide
Sorter share the same context menu: **Cut**, **Copy**, **Paste**, **New Slide**,
**Duplicate Slide**, **Delete Slide**, **Layout ▸** (the deck's layouts, as
Slide > Layout lists them, with the slide's own layout checked),
**Reset Slide**, **Hide Slide** (checked while the slide is hidden), **Move
Up**, **Move Down**, and **Present from This Slide**
(roles `outline.cut_slide`, `outline.copy_slide`, `outline.paste_slide`,
`outline.new_slide`, `outline.duplicate_slide`, `outline.delete_slide`,
`outline.layout_menu`, `outline.reset_slide`, `outline.hide_slide`, `outline.move_up`,
`outline.move_down`, `outline.present`, with `thumbnail.*` aliases on each
slide number button). The window binds menus to the visible thumbnails/tiles
and slide numbers; the thumbnail/tile targets the slide's title ID and its
commands and Layout submenu items keep their IDs across reordering and paging.
Dagda closes a popup if its slide leaves the page.

Opening the menu (by right-click, or by Shift+F10 / Menu key on a focused slide
number, rail thumbnail, or sorter tile) leaves the current slide and any text
editing session untouched. Choosing an item locally selects that slide first
and acts on it; a driver's activation acts on that slide without moving the
person's selection (unless the selected slide itself is deleted or cut).

| Item | One activation | Available |
| --- | --- | --- |
| Cut | copies the whole slide (`application/x-visideck-slide`, format v9) and deletes it in one undo step | more than one slide |
| Copy | copies the whole slide (text, formatting, notes, layout, objects, pictures) to the system clipboard for pasting in this or another VisiDeck window | always while editing |
| Paste | inserts the clipboard slide right after this slide in one undo step; local activation selects it | slide on clipboard and fewer than 200 slides |
| New Slide | inserts a new slide right after this slide in one undo step; local activation selects it | fewer than 200 slides |
| Duplicate Slide | inserts a copy right after this slide in one undo step; local activation selects it | fewer than 200 slides |
| Delete Slide | removes this slide in one undo step | more than one slide |
| Layout ▸ | applies the chosen layout to this slide in one undo step, keeping its content | no modal prompt or file dialog |
| Reset Slide | puts every unlocked placeholder back where the slide's layout has it, clears their text-body overrides and shows the master's graphics again, in one undo step | no modal prompt or file dialog |
| Hide Slide | hides this slide from Present and PDF export, or shows it again, in one undo step | no modal prompt or file dialog |
| Move Up | moves this slide one place earlier in one undo step | not the first slide |
| Move Down | moves this slide one place later in one undo step | not the last slide |
| Present from This Slide | starts Present mode on this slide (local activation only) | at least one slide |

Items whose action has a keyboard shortcut (`Ctrl+X`, `Ctrl+C`, `Ctrl+V`,
`Ctrl+M`, `Ctrl+D`, `Shift+F5`) display it via Dagda's `action_controls`, and
the same commands are reachable from the keyboard and the command palette.
Unavailable commands stay visible in disabled form. Twelve visible slots share
each role, as they share the title role; a driver acting on the selected slide
uses the Slide menu's commands.

Add Slide, as a toolbar button or a menu item (role `deck.add_slide`), is
reached by a click, Enter or Space with the keyboard on it, and an agent's
`invoke`, and all of them reach `window_action`. The handler reads `sdlhost.current_action_origin()` during
dispatch. A local activation selects the appended slide. A driver activation
keeps the current slide, editable field, caret, and any active composition.
The same reading decides who the add is recorded as: a driver activation is
the desktop author's agent, a local one is the person, under one author ID.
At 200 slides the control becomes a label.

Save (role `deck.save`) writes a deck opened with `--open <path>` back to that
path as a version 8 document. `save_document` in `save.odin` first looks at the destination by its metadata
alone, without opening it, and refuses anything that is not an ordinary file
(a named pipe, a directory, a device). It then encodes the whole
deck, writes it to a new temporary file created exclusively in the same
directory and readable by its owner alone, then gives that file the
destination's permission bits (a destination that has gone leaves the new file
owner-only; any other trouble reading them stops the save), flushes and closes
it, and renames it over the destination, so the file is always the old document or the
new one. If any step fails the temporary file this save created is removed, and nothing else is, the file and the deck
are as they were, and the status bar (role `deck.save_status`) says
why. It reads "Saved" after a save and "Unsaved changes" after another edit. Saving is not an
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
place of the chooser. Open and Save As read the chosen path from `<file>`.
A missing or empty file cancels the dialog. The normal build has no such flag.

Duplicate (role `deck.duplicate_slide`) is a button in the same way and calls
`deck.duplicate_slide` on the selected slide. The copy takes the committed
title and body; a composition still open in a field is not text yet and is not
copied. Selection follows Add Slide: a local activation selects the copy, and
a driver activation keeps the current slide, its headline and body elements,
the caret and any active composition, and is recorded as the desktop author's
agent. Each duplicate adds one undo step. Undo removes the copy and redo
restores it with its original slide and field IDs. At 200 slides the control becomes a label.

Move Up and Move Down (roles `deck.move_up`, `deck.move_down`) move the
selected slide one place with `deck.move_slide`. The selection is a slide ID,
so it goes with the slide: the same headline stays on the canvas under the same
element ID, with its caret. A direction with nowhere to go, up at the first
position or down at the last, is the same element as a label and offers no
action. Panel and sorter moves each add one undo entry for the desktop author.
A driver move is recorded with agent origin.
 A person who clicks the button
while composing gives up the
composition: the host cancels the preedit when the press lands outside the
field, and text the input method commits afterwards has no field to land in.
Add Slide can also be undone. Undo reverses a later rename first, then the insertion.

The tests also add a slide the way another participant would, without input,
through `--test-add-slide <file>`: while the window is open, writing a title to that
file adds a slide with that title, without any keyboard or mouse input. The
flag and its file watcher (`test_add_slide.odin`) are compiled only with
`-define:VISIDECK_TEST_ADD_SLIDE=true`. `build/visideck` has neither and
refuses the flag like any unknown argument.

The host is handed two lists when it starts, the fields it may edit and the
edits an agent is offered, and reads them again each time it needs them. Both
are as long as a full 200-slide deck needs from the start, and the window rewrites
their contents before each frame; spare entries repeat the first, which Dagda
ignores. The host keeps focus, selection and a composition by a field's ID, so
no field changes its ID while it exists: the window keeps its own elements off
the title IDs the deck will assign next (`deck.upcoming_title_ids`).

During composition, an external rename with an outdated revision returns
`Stale_Revision`. A current rename of the composing title returns
`Busy_Composing` from either field. Previews and edits to other titles remain
available.

## Present mode

`present.odin` presents the deck in the existing window. Present, on the
toolbar or in the View menu, starts on the selected slide. View > Present
from First Slide (F5) starts on the first slide that is not hidden. The
window sets `App.menus_hidden` while presenting. The canvas shows the
committed title and the complete body in a single read-only label. Dagda
renders hard line breaks and clips overflow to the body bounds. Previous,
Next, the slide position and Exit appear below the slide. Entering asks
Dagda for borderless fullscreen on the window's current display
(`sdlhost.request_fullscreen`), and ending gives it back. If the
compositor declines it, or takes it away while presenting, the
presentation carries on in the window (`App.on_fullscreen`).

| Element | Role |
| --- | --- |
| The slide | `present.slide` |
| Its title | `present.title` |
| Its body | `present.body` |
| Where it is in the deck | `present.position` |
| Previous, Next, Exit | `present.previous`, `present.next`, `present.exit` |

- Previous and Next stop at the first and last slides: there they are
  labels and do nothing.
- Hidden slides are skipped by Next, Previous, Home and End, and by Present
  from First Slide. Present from This Slide on a hidden slide shows it, and
  typing a hidden slide's number and Enter still goes to it. With every slide
  hidden, Present from First Slide opens on "End of slide show". The position
  keeps counting every slide ("4 of 5").
- The presentation keeps its own place, a slide ID, while it runs. If the
  order changes while presenting, it stays on its slide. Ending it selects
  that slide in the editor: started on slide 3, moved on with Space and
  ended with Escape, the editor is on slide 4.
- With no control focused, Right, Space and Page Down go on one slide;
  Left and Page Up go back one; Home and End go to the first and last.
  Repeated or modified keys do nothing. Escape or Exit returns to the
  editor. Returning to the slide you were editing restores its field and
  caret or selection. Space on a focused Previous or Next activates that button.
- Entering, moving and ending a presentation never change the deck: its
  revision and undo history are what they were. While presenting, Ctrl+Z
  does nothing.
- A composition left open in a field is not text yet and is not shown; the
  host drops it when the click on Present lands outside the field.
- The keyboard reaches the controls as it reaches any button: Tab to one,
  then Enter or Space.

### Presenter view

VisiDeck runs on Dagda's multi-window host, `sdlhost.run_multi`, for every
session: desktop, `--control-stdin`, `--socket`, `--script`, `--trace` and the
headless `--snap` / `--tree` / `--final-frame` runs that `dagda verify` uses.
The editor is window 1; headless captures are taken from it.

When two or more displays are connected and **View > Use Presenter View**
(`view.use_presenter_view`, checked by default with two displays) is enabled,
starting Present opens two windows alongside the editor (`presenter.odin`):

- **Audience window** (`VisiDeck — Slide Show`): opens on the audience
  display and asks for borderless full screen there. It renders only the slide
  (black/white screens, "End of slide show", and the auto-hiding corner bar)
  through the same `build_audience_canvas` and `present_slide_elements` as
  Present in one window and PNG export. It never shows speaker notes or
  presenter controls.
- **Presenter window** (`VisiDeck — Presenter View`): opens on the editor's
  display and shows the current slide (large), the next slide Next would show
  (or "End of presentation"), both drawn by `present_slide_elements` with
  their pictures, text boxes, further placeholders and shape text, scrollable speaker notes with
  **A-** / **A+** text size buttons, the slide position ("N of M", counting
  every slide, hidden ones too, as Present does), elapsed time since Present
  started (using Dagda's `sdlhost.set_interval`, redrawing at most once a
  second and only while presenting) with **Pause**/**Resume** and **Reset**,
  the local clock time, where the audience window is ("Audience: Projector",
  as Dagda observed it, not as asked), and **Previous**, **Next**,
  **Black Screen**, and **End Show** buttons.

**View > Audience Display** (`view.audience_display`) lists **Automatic** and
every display Dagda reports (`sdlhost.displays`), the primary one marked. The
audience window opens on the checked one: Automatic picks the first display
other than the presenter's, preferring one that is not primary. If the chosen
display is the editor's, the presenter window opens on another display. The
choice lasts for the session; while the chosen display is unplugged,
Automatic applies. Choosing a display during a show moves the audience window
there. A compositor may refuse placement or full screen; VisiDeck reports
where the window actually is (`sdlhost.window_display`) rather than where it
asked.

Advancing, going back, number+Enter jumps, **B**/**W** blank screens, and
**Escape** work from either window and update both once. Ending the show closes
both show windows and returns focus to the editor on the slide the show ended
on. Display changes arrive as Dagda's display events
(`Multi_App.on_display_changed`):

- If the audience display is unplugged and fewer than two displays remain,
  the audience window closes and the show continues in the presenter window
  without losing slide position, elapsed time or blank state. With two or
  more left, the audience window moves to the next automatic display.
- If a display is plugged in while the show is down to the presenter window,
  the audience window opens on it again, on the current slide.
- Closing the audience window by hand also leaves the show in the presenter
  window.

On a single display, **Use Presenter View** defaults off and Present runs in
the existing window as before; press **P** (`present.swap_view`, also in the
command palette) or click **Audience View** in Presenter View to swap that
window between audience and presenter views.

The acceptance suite tests all of this on `run_multi` with Dagda's driver
display simulation (`{"op":"display-sim"}` to add and unplug displays and
`{"op":"displays"}` to read where each window is and whether it is full
screen), so no real display setting is touched.

### Bulleted body text

While editing a body, Enter continues a `- ` or `• ` item with its marker and
indentation. Enter on an empty item ends the list on that line. Tab adds two
spaces to the current or selected lines, and Shift+Tab removes up to two.
Each operation is one undo step. Pasted line breaks remain literal. In a
title, Tab moves focus.

Present recognizes an ASCII hyphen or a bullet followed by a space at the
start of a body line. Each pair of leading spaces adds one level. Long
items wrap under their text. VisiDeck measures the glyphs using the Dagda
font and keeps the displayed line breaks separate from the stored body.
Saving and reopening preserves the original markers, spaces and line breaks.

### Numbered lists and paragraph formatting

**Format > Bullets and Numbering ▸ Numbering** (`format.numbering`, also the
Compact toolbar's **1.** toggle, KeyTip **TE**) numbers the selected
paragraphs: `1.` at the first level, `a.` at the second, `i.` at the third,
then again. A count continues past deeper items and starts again after a
plain paragraph or a bullet at the same or a shallower level. The numbers are
in the text, like `- `, and the paragraph's style marks them as numbers.
Enter after an item adds the next number, Tab and Shift+Tab move an item to
another level, and in each case the rest of the list is numbered again in the
same undo step. Bullets turns numbered items into bullets and Numbering turns
them back; with both kinds selected the toggles show mixed. Present, PDF and
PPTX draw a number with later lines hanging under its text; PPTX writes it as
`buAutoNum` and reads it back.

**Format > Strikethrough** (`format.strikethrough`, also on the ribbon's
Home and Text tabs) draws a line through the selection, or the text typed
next, and takes it off when all of the selection has it; the menu checks it
and the ribbon button shows mixed for a mixed selection. The editor,
thumbnails, Present, PNG and PDF draw it, PPTX writes it as
`strike="sngStrike"` and reads it back, HTML paste keeps `<s>`, `<del>`
and `line-through`, and agents set it with `set_character_style`
(`<start>,<end>,strikethrough,on|off`).

**Format > Highlight** (`format.highlight`, toolbar **H**, KeyTip **TH**)
marks the selection, or the text typed next, with a yellow highlighter, and
takes it off when all of the selection has one. **Format > Clear Formatting**
(`format.clear_formatting`) returns the selected characters to the field's
defaults and their paragraphs to the master's alignment, keeping list
markers. **Format > Change Case ▸** Sentence case, lowercase, UPPERCASE and
Capitalize Each Word (`format.sentence_case`, `format.lowercase`,
`format.uppercase`, `format.capitalize_words`) rewrite selected text and keep
each letter's style; list markers stay as they are. **Format > Vertical
Alignment ▸** (`format.text_top`, `format.text_middle`, `format.text_bottom`)
now also applies to text boxes and placeholders, showing a mixed selection
unchecked. Each is one undo step and reaches the command palette;
Strikethrough, Highlight, Clear Formatting and Vertical Alignment also apply
to every selected box at once.

### Clipboard and paste

Dagda's text editor reads and writes plain UTF-8 text on the clipboard
(`SDL_GetClipboardText` / `SDL_SetClipboardText`, or an in-memory clipboard
under `--control-stdin`), and exposes read-only binary MIME reads on desktop
through `sdlhost.has_clipboard_data` / `sdlhost.clipboard_data`
(`SDL_HasClipboardData` / `SDL_GetClipboardData`). Because Dagda does not
expose a desktop MIME write API or a copy hook for `Ctrl+C`, copying or cutting
text inside VisiDeck places plain UTF-8 text on the clipboard without carrying
styled runs.

- **Ordinary Paste (`Ctrl+V` or Edit > Paste).**
  - When an external application places `text/html` alongside `text/plain` on
    the desktop clipboard, VisiDeck parses the HTML fragment and **keeps** bold,
    italic, underline, line breaks (collapsed to spaces in a single-line title),
    and unordered list items (`- ` in multiline fields), converts tabs to two
    spaces, and **drops** font families, font sizes, text and background
    colours, paragraph alignment, hyperlinks, images, CSS stylesheets, scripts,
    and table or layout markup. The text and kept styles commit in one undo
    step.
  - When only `text/plain` is on the clipboard (including text copied inside
    VisiDeck or from a plain-text editor), VisiDeck keeps line breaks
    (normalizing CR/CRLF to LF in multiline fields) and applies the destination
    caret/selection's formatting or active typing style in one undo step.
  - With no text field focused, Paste centres a clipboard PNG or JPEG picture
    on the selected slide in one undo step.
- **Paste as Plain Text (`Ctrl+Shift+V` or Edit > Paste as Plain Text).**
  - Inserts the clipboard's plain UTF-8 text into the focused text field
    (title, body, independent text box, or speaker notes) with no character
    formatting—ignoring both external `text/html` styles and any destination or
    pending typing style at the caret or selection—in one undo step.
  - Disabled in the Edit menu and does nothing when no text field is focused
    (never inserts a clipboard picture).
- Keyboard shortcuts (`Ctrl+V`, `Ctrl+Shift+V`) and the corresponding Edit menu
  commands share the same paste path and produce the same result on the same
  selection.

### Format Painter

Format Painter copies formatting from the current text selection or selected
slide object and applies it to targets in one undo step (for both local and
driver activations).

- **Entry points.** Available as a toggle button on the toolbar
  (`toolbar.format_painter`, KeyTip **C**), in **Edit > Format Painter**
  (`edit.format_painter`), and in the command palette alongside **Copy
  Formatting** (`edit.copy_format`) and **Paste Formatting**
  (`edit.paste_format`).
- **Keyboard pair.** Because `Ctrl+Shift+V` is already bound to **Paste as
  Plain Text**, Copy Formatting and Paste Formatting use **Ctrl+Alt+C** and
  **Ctrl+Alt+V** (`Cmd+Alt+C` / `Cmd+Alt+V` on macOS).
- **Single-shot and sticky modes.** Clicking Format Painter once copies the
  current selection's formatting, applies it to the next object clicked or text
  selected (drag-selecting a range or clicking a word), and then turns off.
  Double-clicking or activating Format Painter twice within 500 ms locks it in
  sticky mode until **Escape** or clicking Format Painter again. Switching
  slides via the thumbnail rail keeps Format Painter active. While active, the
  pointer changes to a crosshair tool cursor over the slide canvas (keeping
  normal cursors elsewhere) and the status bar shows whether Format Painter is
  active or locked.
- **What is copied and applied:**
  - **Text → Text:** replaces character formatting (bold, italic, underline,
    font family, point size, and text colour) on the selected range or clicked
    word, and sets paragraph alignment (plus bullet and indent level when both
    source and target are slide bodies).
  - **Object → Object:** for shapes, copies fill (except onto/from a line),
    outline, outline width, and corner radius (rectangle to rectangle); for
    text objects (title, body, text box), copies the object's text and
    paragraph formatting across the whole target text (and updates an empty
    text box's default point size). Pictures are ignored as targets and cannot
    be copied as sources.
  - **Text ↔ Object across kinds:**
    - Text selection ↔ text object (border click): applies character and
      paragraph formatting (and body bullet/indent when both are bodies) across
      the target word/selection or whole text object.
    - Graphic shape → text (selection or text object): applies the shape's
      visible colour (opaque fill, or opaque outline when fill is transparent)
      as text colour only, keeping existing font, size, emphasis, and paragraph
      formatting.
    - Text (selection or text object) → graphic shape: applies the text's
      effective colour as the fill of a rectangle or ellipse, or the outline of
      a line.

### Reviewing an agent's plan

When an agent proposes a plan (`propose_plan`, see the top-level README), a
review bar opens above the stage: who proposes how many changes, Accept All
and Reject All. Each change is a chip, its label with Accept (✓) and Reject
(×): beside its object on the slide in view (above it, else below, else just
inside its top, so it does not sit on the object's text), or in the bar for a
background, a new slide, or a change on another slide. Chips use the chrome's
opaque colours, so they read the same over any slide in light and dark, and
they keep their size and follow their object through zoom, scroll and resize.

Hovering or focusing a chip previews its change on the stage from a copy of
the deck; the deck, its revisions and its undo history are untouched.
Activating a chip's label pins the preview and shows the slide it is on. A
change whose object was edited since says "Stale ·" and cannot be accepted.
Accepting is the person's: changes land as the person's edits marked as the
agent's, and the changes of one plan accepted one after another are one undo
step. F6 reaches the chips; Tab moves through them and Enter accepts or
rejects. Each button's accessible name says the change ("Accept change:
Title → Inter Bold"). A driver's `invoke` of Accept or Reject acts as the
agent and is refused; keys and clicks are the person's.

**Edit > Review Agent Edits** (`edit.review_agents`, a check mark) is the
session's `Review.agents`. Unchecked, the default, agents edit the deck
directly. Checked, an agent's direct edit (any advertised edit but
`propose_plan`) does not change the deck: it becomes a chip, as
a plan's change does, for the person to accept or reject. Only a person can
change it: a driver's `invoke` of the item is an agent's and is refused. It
lasts for the window's session, across opening another document, starts
unchecked at each launch, and is not saved in the file. It sits in Edit
because it decides how edits reach the deck; there is no Review menu.

### Layers

**View > Layers** (`view.layers`, also on the ribbon's View tab, and **F4**)
pulls the selected slide apart into a cascade of cards, back to front: the
background, the master's art, the layout's art, each header and footer item,
then the slide's own objects in stacking order. Each card's tab says what it
is and where it comes from ("Master background · Master", "Layout art ·
Layout: Title and Content", "Title · Placeholder, Layout: Title and Content",
"Picture 3 · Slide", "Footer · Header & Footer"), and its accessible name says
the same ("Picture 3, from Slide, hidden"). The background card is named for
whichever of the slide, layout or master gives the slide its background. A
top-level group is one card named for the group ("Diagram · Group of 3"); its
nested groups and objects are on it, since they select and move as one. A
hidden object (or a group whose objects are all hidden) is drawn on its card
under a veil; a locked one shows a padlock on its tab.

The cards are the editor's own slide, laid out at card size, with its
elements sorted onto the cards, so each card shows exactly its layer as the
slide draws it, and a closed view costs nothing but a flag test. The cards
are all one size (text is laid out once, at the slide's size); when there are
too many to show at once the cascade keeps the card in focus in view. They fan
out over 180 ms and fold back on closing; with reduced motion they appear and
go at once.

- **Hover** a card to outline its object above the cards in front of it.
- **Click** a card to select its object (or group) and return to the slide.
  A master art or layout art card (or a background the master or layout gives)
  opens Slide Master view on that master or layout; the slide's own
  background opens Format Background, and a footer item Header & Footer.
- **Drag** an object's card along the cascade to change its place in the
  stacking order, one undo step; a locked object, or a move past one, is
  refused with a message. Undo and redo leave the cards out to show the change.
- **Keyboard:** the cascade is a modal focus scope, so Tab stays on the tabs.
  Arrows, Home and End move between cards, Enter picks one, Escape closes.
- **F4** opens the view. Held for more than 300 ms it is a peek: letting go
  puts the slide back. A tap leaves it open until F4 or Escape. (A focused
  dropdown keeps F4 for opening its list, as before.) Any other command closes
  the view first. The driver cannot open or close it (`view.layers` is the
  person's), but it reads the cards as `layers.card` buttons.

### Find and Replace

**Edit > Find…** (**Ctrl+F**, `edit.find`) and **Edit > Replace…** (**Ctrl+H**, `edit.replace`) open a non-modal Find bar docked above the slide stage.

- **Search across the deck.** Searches every slide's title, body, live independent text boxes (in slide order then layer order) and speaker notes, wrapping at the end. Visible matches on the current slide are highlighted in yellow, with the current match highlighted in amber while the search field keeps focus. Matches are cached and recomputed only when the query, options, or document revision change, and never while an IME composition is active in the Find or Replace fields.
- **Stepping and options.** **Enter** / **Shift+Enter** in the search field, **F3** / **Shift+F3** (`edit.find_next`, `edit.find_previous`), or the **Prev** / **Next** buttons jump to each match's slide, open the speaker-notes pane if the match is in notes, focus the field, and select the matched text in place. **Aa** toggles case-sensitive matching and **Word** toggles whole-word matching; matching respects Unicode grapheme boundaries so combining marks and multi-codepoint emoji are never split. If nothing matches, the bar shows **No matches** without moving.
- **Replace and Replace All.** **Replace** (or **Enter** in the Replace field) replaces the current match and advances to the next. **Replace All** replaces every match across the whole deck in one undo step (`Ctrl+Z`) and reports how many were replaced. Replaced text inherits the character style of the first replaced character while preserving surrounding formatting and paragraph alignments.
- **Closing and focus restoration.** **Escape** or **×** closes the bar, clears highlights, and returns to the slide, field, selection, and scroll position left before opening Find.
- **Drivers.** `edit.find`, `edit.replace`, `edit.find_next`, and `edit.find_previous` are available through the command palette, shortcut sheet, and driver `perform`. Drivers can also run deck-wide replacements directly via the advertised `replace_all` edit on a slide ID (`{"find":"…","replace":"…","match_case":false,"whole_word":false}`), recorded with agent origin as one undo step.

### Slide size

**Design > Slide Size** offers **Widescreen (16:9)** and **Standard (4:3)**
(`design.slide_size`, `design.slide_size_16_9`, `design.slide_size_4_3`;
also on the ribbon's Design tab). The checked one is the deck's size. A
deck of another size, such as one opened from a 16:10 file, checks
neither. Choosing one changes the deck's size and adapts what is on it,
as one undo step on the deck's ordinary history; Undo puts every object,
master and guide back exactly. Agents use `set_slide_size` (see the
README).

**Custom Size…** (`design.slide_size_custom`, the submenu's third item,
also in the ribbon's Slide Size list) opens a small dialog
(`slide_size.panel`) for any other size:

- **Width** and **Height** (`slide_size.width`, `slide_size.height`) open
  showing the deck's size, and the line under them says what it is
  ("Current size: 33.867 × 19.05 cm (16:9)", `slide_size.note`). A plain
  number is in the chosen unit; `in`, `"`, `cm`, `mm` and `pt` are
  understood too.
- **Units**: **Inches** or **Centimetres** (`slide_size.inches`,
  `slide_size.cm`) shows both values in that unit without changing them.
  The first time, the unit is the locale's (`LC_ALL`, `LC_MEASUREMENT`,
  then `LANG`): inches for the US, Liberia and Myanmar or when no
  territory is set, centimetres anywhere else. After that the window
  keeps the last one chosen.
- **Presets**: Widescreen (16:9, 13.333 × 7.5 in), Standard (4:3, 10 × 7.5
  in), 16:10 (10 × 6.25 in), A4 Landscape (297 × 210 mm), Letter Landscape
  (11 × 8.5 in) and Square (7.5 × 7.5 in) (`slide_size.preset_16_9`,
  `_4_3`, `_16_10`, `_a4`, `_letter`, `_square`). One fills in both
  fields; the preset the fields match, either way round, shows pressed.
- **Orientation**: **Landscape** and **Portrait** (`slide_size.landscape`,
  `slide_size.portrait`) swap width and height; the current one shows
  pressed (neither for a square).
- **OK** (`slide_size.ok`) applies the size with the same adaptation as
  the two presets, as one undo step; the deck's own size changes
  nothing. A value that is not a number, or a side outside 1 to 56
  inches (2.54 to 142.24 cm, the file format's limits), is refused and
  the note says why, in the dialog's unit. **Cancel** (`slide_size.cancel`)
  or **Escape** closes it changing nothing.

A value keeps its exact size until it is typed over, so a preset shown in
centimetres (25.4 × 15.875 for 16:10) applies as that preset exactly. A
deck of a custom size checks neither Widescreen nor Standard. The width
field has focus when the dialog opens; Tab goes on to the height, the
unit and orientation buttons, OK and Cancel, and every field and button
has a name for screen readers (the fields say their unit: "Width
(centimetres)"). The buttons show their state as toggles.

The editor, the rail, the Slide Sorter, Slide Master view, Presenter View,
the audience window, PDF pages, PNG images and exported files all take the
deck's shape, whatever it is (a 16:10 deck exports 1920 × 1200 PNGs and
720 × 450 pt PDF pages, and writes `<p:sldSz cx="9144000" cy="5715000"/>`
with no type to a .pptx). A 4:3 slide is as tall as a 16:9 one (7.5 in) and narrower,
so type keeps its size against the slide's height: 24 pt text is the same
fraction of the slide's height on either.

How things adapt when the size changes (`deck/slide_size.odin`). The rule
is close to "Ensure Fit" in other presentation apps: everything stays on
the slide and nothing grows past it, and text stays readable.

- **Text containers** (title, body and other placeholders with a place of
  their own, text boxes, and every placeholder on masters and layouts)
  scale each edge to the new width and height. Font sizes stay the same,
  so text keeps its size and rewraps in the narrower box; going back to
  16:9 gives the same rectangles again.
- **Shapes, pictures and lines** keep their proportions. Each is scaled by
  the smaller of the two scales about its centre, and its centre moves
  with the slide. A circle stays a circle and a photo is not squashed.
  Crops are kept as they are (they are fractions of the image).
- **Groups and stacks** move and scale as one piece the way shapes do, so
  their arrangement is unchanged; a stack's frame, gap and padding scale
  with it.
- **Placeholders a slide inherits** follow their layout, which adapted.
- **Guides** stay at the same fraction of the slide; the grid keeps its
  spacing. Backgrounds fill the new slide.
- **Locked objects** adapt too: the lock stops edits on the slide, not the
  slide's own size.

Why one rule rather than a choice of "Maximize" and "Ensure Fit": going
from 16:9 to 4:3 the slide gets narrower and keeps its height, so
Maximize would push content off the sides. Ensure Fit is what people
want there, and with text containers scaled per axis nothing is
shrunk that does not have to be. Going back from 4:3 to 16:9 text
containers return to where they were; shapes and pictures, which were
made smaller to fit, stay smaller (Undo restores them).

### Grid and guides

**View > Grid and Guides ▸** (also **Grid and Guides ▸** on the empty-slide
context menu) holds **Show Grid** (**Shift+F9**), **Show Guides**
(**Alt+F9**), **Grid Spacing ▸** (0.25, 0.5 or 1 inch; 0.5, 1 or 2 cm),
**Add Vertical Guide** and **Add Horizontal Guide**. All of them are in the
command palette and the shortcut sheet.

- **The grid** is drawn over the slide in Normal View at the deck's spacing
  (half an inch unless chosen otherwise), one device pixel wide and on whole
  device pixels at every display scale. Lines closer than 4 pixels on screen
  are thinned out rather than drawn as a solid tint.
- **Guides** are amber lines across the whole slide. Adding one puts it at the
  slide's centre. Point at a guide and the pointer becomes a resize arrow;
  drag it to move it, with its position in inches shown beside the pointer.
  Drag it off the slide (the readout says **Remove guide**) to delete it.
  **Escape** during the drag puts it back. A deck holds up to 32 guides.
- **What is saved.** Guide positions and the grid spacing are part of the
  deck: each add, move, removal or spacing choice is one undo step and marks
  the file changed. Whether the grid and guides are shown is view state: the
  toggles never mark the file changed or enter undo, the grid starts hidden
  and guides start shown whenever the deck has any. A driver cannot toggle
  them.
- **Where they appear.** Only on the editor's slide, under selection frames
  and handles and never catching a click meant for an object. Present, the
  rail and Slide Sorter thumbnails, and PDF, PNG and PPTX exports never draw
  them.
- **Drivers.** The shown slide advertises `add_guide` (`vertical` or
  `horizontal`, optionally followed by a position in EMU; the centre by
  default), `move_guide` (`<index> <position>`), `remove_guide` (`<index>`)
  and `set_grid_spacing` (`<spacing>` in EMU, `0` for the default) against the
  slide's revision. Each is one undo step recorded with the driver's origin.

### Snapping, smart guides and the ruler

While an object, a group or a multiple selection is dragged or resized on
the slide, it snaps into place and shows how it sits (#87, #91).

- **What it snaps to.** **View > Snap While Dragging ▸** switches each
  target on or off: **To Objects** (other objects' and groups' edges and
  centres, and equal spacing), **To Slide Edges and Centre**, **To Guides**
  (while guides are shown) and **To Grid** (whether or not the grid is
  shown). All but the grid start on. On the ribbon's View tab, **Snap**
  (in Guides) lists the same targets and **Ruler** is in Show.
- **The rules.** Moving, the left edge, centre and right edge are tried
  against vertical targets and the top, middle and bottom against
  horizontal ones; resizing tries only the edges being dragged and never
  makes the object smaller than its handles need. A line snaps when it
  comes within 6 screen pixels of a target, at any zoom. On each axis the
  nearest target wins; on a tie a guide beats an object, an object beats
  the slide and the slide beats equal spacing. The grid is a fallback: when
  nothing else is within reach, the nearer dragged edge always lands on a
  grid line.
- **Smart guides.** Magenta lines show every edge or centre the object
  lines up with exactly, across the objects involved or, for the slide and
  guides, the whole slide.
- **Distances.** Readouts give the distance in points (whole points, or to
  a tenth) to the nearest object on each side that overlaps it across, or
  to the slide's edge. They follow the window's theme and keep their size
  at every zoom.
- **Equal spacing.** Moving among objects in the same group (or on the
  slide itself), the object snaps to a gap already between two of them, or
  to the middle between its two neighbours, and every equal gap is marked.
- **Free dragging.** Hold **Alt** while dragging to place an object without
  snapping; the distances still show. Arrow-key nudges never snap.
- **Groups.** A selected group snaps as one box, and the objects inside a
  group being moved are never targets.

**View > Ruler** shows a ruler along the top and left of the slide area, in
inches, or in centimetres when the grid spacing is metric, counted from the
slide's top-left corner. It follows zoom and scrolling and shades the
extent of the selection, live while it is dragged. Drag from the top ruler
onto the slide to make a horizontal guide, or from the left ruler for a
vertical one; the readout gives its position, the release adds it in one
undo step, and Escape or a release off the slide adds none.

The snap targets and the ruler are the person's view, kept in
`$XDG_CONFIG_HOME/visideck/view.txt` (normally `~/.config/visideck/view.txt`),
never in the deck; they never mark the file changed or enter undo, and a
driver cannot change them. A headless run keeps them for the session unless
`VISIDECK_VIEW_SETTINGS` names a file. None of it appears in Present,
thumbnails or exports. The snapping maths is `deck/snap.odin`, tested
headless in `tests/deck/snap_test.odin`.

### Appearance and the desktop theme

**View > Appearance ▸** (access key **A**) holds **Follow System** (the
default), **Light** and **Dark**, with a check mark on the current one. The
choice is remembered in `$XDG_CONFIG_HOME/visideck/appearance.txt` (normally
`~/.config/visideck/appearance.txt`); a driver cannot change it.

- **Follow System on Omarchy.** VisiDeck reads the current theme from
  `~/.local/state/omarchy/current/theme/colors.toml` and maps it the way
  Strata does: the window is `background`, bars, rail and panes
  `dark_background`, hover `lighter_background`, borders `muted`, plus
  `selection`, `accent` and `red`. Keys a theme leaves out are derived from
  `background` and `foreground`. Text is raised to 4.5:1 against every
  surface it sits on, and borders, the accent and the focus ring to 3:1, so a
  low-contrast theme stays readable. The toolbar, rail, panes, dialogs and the
  host's menus, dropdowns and colour pickers (through `App.palette`) all take
  these colours.
- **Theme switches.** A worker thread stats `theme.generation`,
  `theme/colors.toml` and the state directory at most once a second and
  rereads only when one changes; the chrome restyles without a restart. A
  file that does not parse (Omarchy rewriting it) keeps the last good palette.
  The frame path does one atomic load. If the state directory disappears,
  Follow System falls back to the system's light/dark.
- **Follow System elsewhere.** Without Omarchy it is the system's light or
  dark scheme with the system accent, as before.
- **Interface font.** In a windowed run on Omarchy the host follows the
  desktop's interface font (`App.follow_desktop_font`,
  [Dagda #307](https://github.com/dagda-framework/dagda/issues/307)), the
  family `omarchy font set` chose. The whole chrome is drawn in it: menus,
  buttons, toolbar and ribbon labels, dropdowns, fields, dialogs, panes, the
  status bar, tooltips and the command palette. Its sizes are Omarchy's own
  (the shell's type scale in the theme's `shell.toml`: body text at
  `[font] base-size`, 12 pixels by default, small text at 11), and the host's
  menus are sized to match (`App.chrome_font`), so menus are no bigger than
  the toolbar. When the desktop's font changes the host loads the new one and
  the window restyles without a restart. The host picks its face once, at
  start, so the font and sizes hold for the run whatever View > Appearance
  picks, which chooses colours only. Elsewhere, and in headless runs, the
  chrome keeps the host's UI font at VisiDeck's own sizes.
- **Sized from the face's line.** Rows are sized from the line of the face
  the chrome is drawn in (its ascender plus descender at the size in use, as
  FreeType rounds them; `chrome_text.odin`), not from the font size. Buttons,
  the compact toolbar, the ribbon's rows and group labels, dialogs, editable
  chrome fields, the status bar and the Selection pane grow with a tall face
  such as JetBrains Mono, so nothing is cropped at Omarchy's sizes, and keep
  their old heights in the host's own face. Dagda centres a line's em box,
  which puts a tall face's text low; until it centres the line box, a pass
  over each frame moves each chrome label to centre its line and paints each
  styled chrome button's face and text under a transparent Dagda button,
  which keeps its role, name, hit area, focus ring and a dropdown's chevron.
  A colour picker's text sits above its value bar.
- **Text fields are control text.** Text typed into a chrome field, and its
  placeholder, is drawn at the chrome's control text size, the size of the
  labels and buttons around it (`chrome_fields.odin`, #99): the Comments
  dialog's field, the Selection Pane's search and rename boxes, the find
  bar, the symbol search, and the Header & Footer, Size and Position and
  Alt Text fields. It follows the desktop's type size and the system text scale as
  the rest of the chrome does; slide text keeps its own sizes.
- **Unavailable commands** are drawn in the theme's text faded halfway to the
  pane, then lifted back to 4.5:1 if it needs it (`text_disabled`), so they
  read as off rather than in the theme's `muted` colour, which some themes make
  a strong blue. VisiDeck's own Light, Dark and High Contrast keep their grey.
- **Omarchy chrome hierarchy.** While following an Omarchy desktop palette
  (not high contrast), fields, drop-downs and neutral dialog buttons sit on
  the theme's lighter control surface with a thin edge and 4 px corners,
  ribbon group captions sit smaller and muted beneath their controls, and
  spacing and dividers follow Strata's quiet rhythm. Without Omarchy, or when
  Light or Dark is chosen explicitly, VisiDeck keeps its own look apart from
  the cropping and centring fixes.
- **Slides keep their face.** While the host draws in the desktop's font,
  every piece of slide text names a family (`content_font.odin`): the deck's
  when it is installed, else the face slides were drawn in before, which is
  fontconfig's `sans-serif` (a deck with no font of its own, or one that is not
  installed, looks as it did). The prompts of empty placeholders ("Click to add
  text") are drawn by Dagda in the host's face and so take the desktop's font;
  they never show in thumbnails, Present or exports.
- **What never changes.** Slides, their text, thumbnails, Present (sheet and
  letterbox), Presenter View's slides and every export keep the deck's own
  look whatever the appearance.
- **Testing.** `VISIDECK_OMARCHY_STATE` points VisiDeck at another state
  directory (a fake theme); set but empty, it ignores Omarchy. Headless runs
  (`SDL_VIDEODRIVER=dummy` or `offscreen`) ignore the desktop unless it is set.
  `desktop_palette` in `desktop.odin` is the one place the palette comes from.
  Dagda v0.17 reports Omarchy's palette too
  ([Dagda #308](https://github.com/dagda-framework/dagda/issues/308)), but VisiDeck
  keeps its own reader: Dagda's palette has no `darker_background` (VisiDeck's
  fields), lifts short text straight to black or white rather than making the
  least change that reaches 4.5:1, does not lift borders, the accent or the focus
  ring to 3:1, misses an edit of `colors.toml` that does not bump
  `theme.generation`, and on a headless run reads a theme only from a whole
  state root named by `DAGDA_OMARCHY_STATE_HOME`, not from
  `VISIDECK_OMARCHY_STATE`.

### Insert Symbol

**Insert > Symbol…** (`insert.symbol`, also in the command palette) opens a
modal symbol picker when a text field — a slide title, body, empty placeholder,
independent text box, or speaker notes — has caret focus. Without an active
caret, the command is disabled and the command palette explains why.

- **Search and categories.** Type in the search field to filter by Unicode name
  (such as `arrow`, `euro`, `degree`, or `alpha`), category, or code point
  (`U+2192` / `2192`). Category tabs filter across Arrows, Currency, Maths,
  Greek, Latin accented letters, Punctuation, Shapes/bullets, and Fractions.
  The footer shows the selected symbol's glyph, Unicode name, and code point.
- **Recently used.** Up to 20 recently inserted symbols appear first in a
  **Recently used** row and persist in `$XDG_CONFIG_HOME/visideck/recent_symbols.txt`
  (normally `~/.config/visideck/recent_symbols.txt`).
- **Keyboard navigation.** Opening the picker focuses the search field so
  typing filters immediately and **Enter** inserts the selected match. **Tab**
  steps through the category bar (**Left**/**Right** arrows), the symbol grid
  (**Left**/**Right**/**Up**/**Down**/**Home**/**End**/**Page Up**/**Page Down**,
  **Enter** to insert), **Insert**, and **Cancel**. **Escape** from anywhere in
  the picker (including the search field) closes it without changing the deck
  and restores the previous text field and selection.
- **Insertion and undo.** Inserting replaces any selection at the caret,
  inherits the caret position's formatting (or pending typing style), and
  commits as one undo step (`Ctrl+Z`).
- **Font fallback.** Characters absent from the active font fall back through
  Dagda's system font fallback chain in both the editor and Present. PDF export
  embeds subsetted TrueType fallback fonts (checking standard symbol/math faces
  and querying fontconfig on Linux for any remaining glyphs) so inserted
  symbols print cleanly; PPTX keeps the UTF-8 character as text.

## Ribbon icons

Each ribbon command has a monochrome icon: 16 px for small buttons and, for
large buttons (Paste, New Slide, Shapes, Picture, Text Box, Present), 32 px
as well. The glyphs are black on transparent. `icon_rgba` in `icons.odin`
paints a glyph in the colour it is given (the chrome's text colour), so one
asset works in every appearance. The PNGs are built into the executable with
`#load`, so packaging installs nothing extra.

To add or change an icon:

1. Edit or add `native/icons/src/16/<name>.svg` (and, for a large button,
   `native/icons/src/32/<name>.svg`). Draw each size on its own pixel grid:
   1 px strokes on half-pixel coordinates at 16, 2 px strokes on whole
   coordinates at 32. Use black only; no fonts (draw letters as paths).
2. Run `scripts/icons.sh` (needs `rsvg-convert`). It writes
   `native/icons/png/<size>/<name>@1x.png` and `@2x.png`, and removes PNGs
   whose SVG is gone. Commit the PNGs with the SVG.
3. For a new icon, add its `Icon` member, its `ICON_NAMES` entry, its
   `#load` lines in `icon_png_small` (and `icon_png_large`), and its
   `COMMAND_ICONS` entry. For a new large button, add the command to
   `LARGE_ICON_COMMANDS` in `icons_test.odin`.

`icons_test.odin` checks that every command in `COMMAND_ICONS` has both
16 px PNGs, that the large buttons have 32 px ones, that each PNG decodes at
its size with ink and empty space, and that tinting is exact.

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
`scripts/dagda.sh` fetches, and `OFFICE_FORMATS_DIR` at an office-formats
checkout other than the one `scripts/office-formats.sh` fetches.

The pinned host draws an outline around the row whose context menu is open.
The native acceptance suite checks that the outline follows the row through
a reorder and clears on Escape while the editor keeps its caret.
Run the same checks with the offscreen driver using
`SDL_VIDEODRIVER=offscreen ./scripts/native.sh test`.

`dagda verify` checks the ribbon for clipped text and accessible names in
light and dark, at normal and the largest text scale. Build the tool from
the Dagda checkout (`./scripts/odin.sh build tools/dagda -collection:dagda=.
-out:build/dagda` there), write `ribbon` to a file, and run it once for the
first frame, once for each tab, and once for the More list:

```sh
echo ribbon > build/ribbon.txt
export VISIDECK_TOOLBAR_SETTINGS=$PWD/build/ribbon.txt
dagda verify native --dagda .deps/dagda
dagda verify native --dagda .deps/dagda --widths app,1280 \
  $(for f in tests/ribbon_verify/{insert,design,slide-show,view,shape-format,text}.dtest; do echo --script $f; done)
dagda verify native --dagda .deps/dagda --widths 360 --script tests/ribbon_verify/more.dtest
```

Add `DAGDA_APPEARANCE_CONTRAST=high` for high contrast. The scripts can't
choose the layout themselves: the layout is the person's choice and refuses
a driver.

## Known gaps

- **Drawing editable bullets.** Type `- a` and open Present. The slide shows
  `• a`; returning to edit shows the two original marker bytes. The host
  uses `Canvas_Element.text` for paint, hit-testing, selection, clipboard
  and IME. Formatted editing needs a layout mapping those source offsets to
  the painted rows.
- The host lays out one canvas per window and paints every element itself. The
  outline therefore scales with the slide, and both fields use one text size.
- Titles are edited as a single line, and text wider than its field is not
  clipped.
- The editor's slide and the rail's thumbnails share 128 labels a frame for
  master and layout art text; past that, thumbnails leave the rest of it
  out (shapes and pictures still draw).
- Slide text wraps at its box, and a justified paragraph (from a .pptx,
  the web editor or an agent's `set_paragraph_alignment` with `justify`)
  is drawn justified in the editor, its thumbnails, Present and PNG export,
  and written back as `algn="just"`. The desktop has no Justify command
  yet, PDF export draws a justified paragraph left aligned, and Present's
  bullet items, which it breaks into lines itself, are not justified.
  Character spacing, line spacing and space before and after paragraphs
  are kept but not drawn yet. Highlight uses one colour, yellow; an
  imported highlight keeps its own colour.
- Text taller than its box is cut off at the box's bottom edge rather
  than running past it.
- Dagda's editable text always lays out from the top, so the editor draws a
  text box's or placeholder's text at the top whatever its Vertical
  Alignment; thumbnails, Present, PDF and PPTX place it.
- An imported template's paragraph spacing and
  indents are kept in the deck but not drawn, and a level's bullet is
  written into the text as "• " rather than drawn from the style, so text
  typed later into an imported body has no bullet until Bullets is
  turned on. A placeholder after the title and body draws at its
  physical size, which is smaller than the title and body, as before.
- PDF export draws a placeholder in its master's colour, size and base
  bold, italic, underline and strikethrough, but not in the master's font
  family. PPTX
  export writes an edited master and all its layouts (see "Exporting
  templates to PowerPoint").
- The menu titles' IDs are the host's, chosen from the top of the ID range,
  which is where the deck allocates body IDs; a title's ID can change when a
  body with that ID comes on screen.
- **Desktop appearance.** The host's menus draw at a fixed 15 px and only
  label elements take a font family, so menus, buttons and fields keep the UI
  font and size ([Dagda #307](https://github.com/dagda-framework/dagda/issues/307)).
  Dagda's `System_Appearance` reports light/dark and accent but no palette,
  so VisiDeck reads Omarchy's files itself
  ([Dagda #308](https://github.com/dagda-framework/dagda/issues/308)). There is
  no window-focus callback, so a theme change is noticed by the once-a-second
  poll rather than on focus.

### Transparent editable field backgrounds

Dagda v0.6.0 composites an editable caption over the picture when its field background is transparent. The captioned-photo acceptance check samples the picture inside both the focused and unfocused field. [Dagda #206](https://github.com/dagda-framework/dagda/issues/206)

### Keyboard bindings and spelling

VisiDeck ships its app bindings in [keymap.json](keymap.json). On Linux, put
overrides in `$XDG_CONFIG_HOME/visideck/keymap.json` (normally
`~/.config/visideck/keymap.json`). Dagda reloads this file while VisiDeck is
running. For example, to move Add Slide to Ctrl+Alt+M:

```json
{"bindings": [
  {"keys": "primary-m", "action": null},
  {"keys": "primary-alt-m", "action": "deck.add_slide"}
]}
```

Use the driver's `actions` operation to read action names, arguments, availability
and active bindings. `primary` is Ctrl on Linux and Windows and Cmd on macOS.
Ctrl+M adds a slide, Ctrl+D duplicates it, F5 presents from the start,
Shift+F5 presents from the current slide, and F4 shows the slide's layers
(held, a peek). Ctrl+L/E/R aligns text and
Ctrl+Shift+comma/period decreases/increases its size. In Present, B and W
toggle black and white screens, P swaps Presenter and Audience views on a
single display, and typing a slide number followed by Enter jumps to that slide.

Press **Ctrl+Shift+P** (`Cmd+Shift+P` on macOS) to open the **command palette**,
which searches every VisiDeck action and runs it in the current context. Type
`:` to switch to the **Go to slide** search mode, filter slides by number or
title, and select the chosen slide. Press **Ctrl+/** (`Cmd+/`) for the live
**shortcut sheet**, grouped by menu and updated whenever `keymap.json` changes.

Tap **Alt** on Linux and Windows (**Ctrl+F2** on macOS) for menu-bar focus,
underlined menu mnemonics (File **F**, Edit **E**, View **V**, Slide **S**,
Insert **I**, Design **D**, Format **O**, Arrange **A**, Help **H**), and
toolbar **KeyTips** (**Z** Undo, **Y** Redo, **N** Add Slide, **L** Layout,
**P** Present, **M** Speaker Notes, **T…** text formatting, **G…** object
arrangement). `Alt+<letter>` opens a top-level menu directly, and typing an
item's mnemonic chooses it.

In canvas object-selection mode (after clicking the slide background or
selecting an object on the canvas, with no text field focused and no toolbar or
chrome control focused), **Tab** and **Shift+Tab** cycle the slide's visible
objects in layer order. Inside a multiline body or a further body, subtitle or
content placeholder, **Tab** and **Shift+Tab** keep
indenting and outdenting bullets; everywhere else — including when focus is on
the toolbar even while an object stays selected on the slide — **Tab** and
**Shift+Tab** perform normal keyboard focus traversal. **Ctrl+Enter**
(`Cmd+Enter` on macOS) moves editing focus to the next visible text field on the
slide (title, body, then any independent text boxes) via
`sdlhost.request_text_focus`, placing the caret at the end of its text.
**Ctrl+Up** and **Ctrl+Down** (`Option+Up/Down` on macOS), with optional
**Shift** to extend the selection, navigate by hard paragraph in titles, bodies,
independent text boxes and speaker notes.

Menu-bar rows, toolbar tooltips, and right-click context menus whose items map
to a named action (such as Duplicate Slide on an outline row, or Cut, Copy,
Paste, Edit Text and Delete on a slide object) show the active binding and
follow live user keymap edits.

Right-clicking a text box, title or body's border (or pressing Shift+F10 or
Menu while border-selected with no text caret) opens its object context menu:
Cut, Copy, Paste, Edit Text (**F2**), **Bring to Front ▸** (Bring to Front,
Bring Forward), **Send to Back ▸** (Send to Back, Send Backward), **Align ▸**
(Center on Slide, Middle on Slide), **Group** and **Ungroup**, **Fill ▸** and **Outline ▸** (same palette
choices as Format > Shape Fill and Shape Outline), and Delete. Commands that do
not apply to the object (such as Cut, Delete, Fill and Outline on placeholders,
or Paste when the object clipboard is empty) stay visible in disabled form.
Rectangles, ellipses and lines share the same menu without Edit Text (with
Fill and Outline enabled as applicable). Right-clicking a picture opens its
context menu: Cut, Copy, Paste, **Change Picture…**, **Save as Picture…**,
**Bring to Front ▸**, **Send to Back ▸**, **Align ▸**, **Group**, **Ungroup**,
**Crop**, **Fill Slide**, **Size and Position…**, **Alt Text…**, Lock and Delete (other objects have Size and
Position… too). Change Picture replaces the image in the same frame (fitting the new
image's proportions and resetting any off-slide crop) in one undo step, and
Save as Picture writes the stored PNG or JPEG bytes verbatim with the matching
file extension. Both commands are also available from the command palette
(`picture.change`, `picture.save_as`).

**Crop** (Arrange > Crop and Fit, the Picture Format tab or the picture's
context menu) shows the whole picture with the parts outside its frame
dimmed. Drag a handle to crop a side or corner, or drag the picture to move
it inside the frame; **Enter** or clicking away keeps the crop as one undo
step, **Escape** leaves it as it was. The original image is always kept:
**Crop to Fill** fills the frame with the picture at its own proportions,
**Fit Picture** shows all of it inside the frame, **Crop to 1:1** … **9:16**
crop to an aspect ratio, and **Reset Picture** shows the whole image again;
each works on every selected picture in one undo step. Thumbnails, Present,
PDF, PNG and .pptx show the same crop.

**Size and Position…** (Arrange, the Picture and Shape Format tabs or the
context menu) sets an exact width, height and position for the selected
pictures, shapes or groups in inches (`5"`, `12.7 cm`, `40 mm`, `72 pt` and
`96 px` are understood too). **Lock aspect ratio**, on for pictures, keeps
the proportions when one side is typed. A field is blank when the selected
objects differ; leaving it blank keeps each object's value. Apply (or
**Enter**) is one undo step; Cancel or **Escape** changes nothing. Objects
have no rotation in VisiDeck, so the dialog has none.

**Alt Text…** (Arrange, the Picture Format tab's Accessibility group or the
picture's context menu; #28) describes the selected picture for people who
cannot see it. Type a description (driver role `alt_text.description`), or
press **Mark as decorative** (`alt_text.decorative`, a toggle) for a picture
that adds nothing, such as a border; a decorative picture has no
description. **OK** (`alt_text.ok`) or **Enter** in the field saves both as
one undo step; **Cancel** or **Escape** changes nothing. The field is one
line: line breaks in an imported description show as spaces and are kept
unless the description is edited. The description is the picture's element
text in the editor and Present, which drivers read and screen readers
announce, and travels into .pptx (`descr`) and PDF exports. Alt text can be
set on a locked picture; Slide Master view does not offer the dialog.

**Link…** (Insert menu, **Ctrl+K**, or the text context menu; #24) links
the selected text, or edits the link around the caret, to a web page or an
email address. Type the address (driver role `link.url`): `example.com`
becomes `https://example.com` and `name@example.com` becomes a `mailto:`
link. **OK** (`link.ok`) or **Enter** saves it as one undo step; **Remove
Link** (`link.remove`, also on the Insert and text context menus) clears
it; **Cancel** or **Escape** changes nothing. Linked text is underlined in
the theme's hyperlink colour. **Open Link** on the text context menu opens
the link under the caret. In Present each link is a Dagda text link (role
`present.link`): a click, or **Enter** after **Tab**, opens it in the
browser or mail app. Only `http`, `https` and `mailto` links open; another
scheme, such as a `file:` link from a .pptx, only sets the message "Only
http, https and mailto links open", and a driver's activation opens nothing.
Speaker notes take no links.

Right-clicking inside any visible text field (a title, body, independent text
box or speaker notes) focuses it if needed, moves the caret to the click
(keeping an existing selection if the click lands inside it), and opens the
text editing context menu; pressing **Shift+F10** or the **Menu** key with the
caret in a text field opens the same menu below the caret. On a misspelled
word, Dagda's spelling suggestions (or "No suggestions"), **Ignore** and **Add
to Dictionary** appear at the top of the same menu, separated above VisiDeck's
text items: Cut (**Ctrl+X**), Copy (**Ctrl+C**), Paste (**Ctrl+V**), Paste as
Plain Text (**Ctrl+Shift+V**), Select All (**Ctrl+A**), Bold (**Ctrl+B**),
Italic (**Ctrl+I**), Underline (**Ctrl+U**), Bullets, Increase Indent and
Decrease Indent (in the slide body and further body, subtitle and content
placeholders only), and **Font ▸**, **Size ▸** and
**Text Color ▸** submenus offering the same choices as Format. Bold, Italic,
Underline, Bullets and the Font/Size/Text Color choices show checked states,
formatting changes apply at the caret or to the selection in one undo step, and
commands that do not currently apply (such as Cut/Copy without a selection,
Paste on an empty clipboard, Select All on an empty field, or Decrease Indent
on unindented lines) stay visible in disabled form. Single-line titles,
independent text boxes and speaker notes omit Bullets and Indent. During an
IME composition, Shift+F10, Menu, and right-clicks on document text fields open
no menu and leave the composition intact.

Right-clicking empty slide space opens the slide context menu: **Paste**
(objects or a clipboard picture onto the slide, matching Edit > Paste with
nothing selected), **Select All**, **New Slide** (inserts after the current
slide), **Duplicate Slide**, **Delete Slide** (disabled on a one-slide deck),
**Layout ▸** (reusing Slide > Layout), **Reset Slide**, **Hide Slide**,
**Format Background…** (reusing Design > Format Background…),
**Grid and Guides ▸** (reusing View > Grid and Guides), and **Present from
This Slide** (**Shift+F5**). Choosing a command clears any object selection first,
and every deck-changing command runs in one undo step from either local input
or a driver. With keyboard focus on the slide canvas, **Shift+F10** or the
**Menu** key opens the selected object's context menu when a single object is
border-selected (no text caret), and otherwise clears any selection and opens
this slide menu; on a rail thumbnail or Slide Sorter tile they open that
slide's context menu; in Present and when focus is on the toolbar or speaker
notes, those keys keep their existing behaviour.

Titles, bodies, independent text boxes and notes use Dagda's spelling checker.
Right-click a marked word (including in an unfocused field), or press Shift+F10
or Menu with the caret in it, to choose a correction, Ignore, Add to
Dictionary, or any text formatting command from the combined menu. A spelling
replacement is one undoable text edit.
