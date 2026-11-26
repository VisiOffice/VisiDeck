// The VisiDeck window as one Dagda canvas: an outline row per slide and
// the selected slide's headline, both editable through Dagda's SDL host.
//
// The host owns focus, the caret, selection, input-method composition
// and painting. This file owns what is VisiDeck's: which slide is
// selected, how a visual field maps to a deck title, and how a finished
// edit, an undo or an agent's proposal reaches the deck.
package main

import "core:fmt"
import "dagda:dagda"
import "dagda:dagda/driver"
import "dagda:dagda/sdlhost"
import deck "../deck"
import bridge "../edit_bridge"

DESKTOP_AUTHOR :: deck.Author_Id(1)
PERSON :: deck.Actor{author = DESKTOP_AUTHOR, origin = .Human}
// A local agent edits on the desktop author's behalf, so its changes
// share that author's undo history.
AGENT :: deck.Actor{author = DESKTOP_AUTHOR, origin = .Agent}

WINDOW_SIZE :: dagda.Size{width = 1180, height = 540}

// The window is two columns. The left one is the outline: a row for each
// slide, with room for the largest deck, and the status line under it.
// The right one is the slide, under a row of controls and over the line
// that says what the last save came to.
//
// Nothing scrolls, so the outline is as tall as deck.MAX_SLIDES rows:
// every slide a deck can hold has a row on screen, whichever slide is
// selected, and the controls are in the same place at any size of deck.
// A larger capacity than fits here needs an outline that scrolls.
OUTLINE_ROW :: dagda.Rect{x = 16, y = 8, width = 328, height = 36}
OUTLINE_ROW_STEP :: f32(40)
// A bar in the margin beside the selected slide's row. Rows look alike,
// and in a long outline several can read the same, so the row itself
// cannot say which slide is on the canvas.
SELECTED_MARK :: dagda.Rect{x = 4, y = 8, width = 8, height = 36}
STATUS_BOUNDS :: dagda.Rect{x = 16, y = 496, width = 328, height = 36}
// The controls, left to right over the slide: six of them, 127 wide and
// 8 apart.
ADD_SLIDE_BOUNDS :: dagda.Rect{x = 360, y = 4, width = 127, height = 36}
ADD_SLIDE_LABEL :: "Add Slide"
DUPLICATE_BOUNDS :: dagda.Rect{x = 495, y = 4, width = 127, height = 36}
DUPLICATE_LABEL :: "Duplicate"
MOVE_UP_BOUNDS :: dagda.Rect{x = 630, y = 4, width = 127, height = 36}
MOVE_DOWN_BOUNDS :: dagda.Rect{x = 765, y = 4, width = 127, height = 36}
MOVE_UP_LABEL :: "Move Up"
SAVE_BOUNDS :: dagda.Rect{x = 900, y = 4, width = 127, height = 36}
SAVE_AS_BOUNDS :: dagda.Rect{x = 1035, y = 4, width = 127, height = 36}
// What the last save came to is written under the slide.
SAVE_STATUS_BOUNDS :: dagda.Rect{x = 360, y = 500, width = 804, height = 36}
SAVE_LABEL :: "Save"
SAVE_AS_LABEL :: "Save As"
// The longest path the window keeps for its document.
MAX_PATH :: 4096
SAVED_MESSAGE :: "Saved"

// Save_Error is why a save did not happen. After any of them the
// document on disk is what it was and the deck is untouched.
Save_Error :: enum {
	None,
	// The deck could not be encoded.
	Encode_Failed,
	// The temporary file beside the document could not be created.
	Create_Failed,
	// The temporary file could not be written in full or flushed.
	Write_Failed,
	// The destination is there but could not be looked at, so the new
	// file could not be given its permissions.
	Inspect_Failed,
	// The destination is something other than an ordinary file: a
	// named pipe, a directory, a device. It is left alone.
	Not_A_File,
	// The temporary file could not be moved over the document.
	Replace_Failed,
	// Save As could not ask where to save: the chooser did not open.
	Chooser_Failed,
	// The chosen path is longer than MAX_PATH.
	Path_Too_Long,
}

// Choose_Proc asks the person where to save, starting from current
// (empty for an untitled deck), and reports whether it could ask. It
// does not wait for the answer. The answer comes later, on the
// window's thread, as one call to window_save_as_chosen. Confirming
// that an existing file may be replaced is the chooser's business:
// a path it hands back is one the person agreed to write.
Choose_Proc :: #type proc(w: ^Window, current: string) -> bool

// Save_Proc writes the whole deck to path. It must leave the file at
// path either as it was or complete, and must not change the deck.
Save_Proc :: #type proc(doc: ^deck.Deck, path: string) -> Save_Error

save_error_message :: proc(err: Save_Error) -> string {
	switch err {
	case .None:
		return SAVED_MESSAGE
	case .Encode_Failed:
		return "Not saved: the deck could not be encoded."
	case .Create_Failed:
		return "Not saved: could not create a file beside the document."
	case .Write_Failed:
		return "Not saved: could not write the new file."
	case .Inspect_Failed:
		return "Not saved: could not read the document's permissions."
	case .Not_A_File:
		return "Not saved: that is not an ordinary file."
	case .Replace_Failed:
		return "Not saved: could not replace the document."
	case .Chooser_Failed:
		return "Not saved: the file chooser could not be opened."
	case .Path_Too_Long:
		return "Not saved: that path is too long."
	}
	return ""
}
MOVE_DOWN_LABEL :: "Move Down"
DECK_FULL_LABEL :: "Deck is full"
// The title a slide added from the window starts with.
NEW_SLIDE_TITLE :: "Untitled slide"
// The slide is a 16:9 sheet beside the outline.
SLIDE_BOUNDS :: dagda.Rect{x = 360, y = 44, width = 804, height = 452.25}
HEADLINE_BOUNDS :: dagda.Rect{x = 408, y = 104, width = 708, height = 80}

// An outline row is the document's title: it carries the deck's own
// title ID and role, and it is the only element an agent can edit. The
// headline shows the same title under an ID of its own, which no deck
// object uses and no edit is advertised for.
//
// A title ID can be any non-zero u64, so no fixed ID or offset is safe
// for the elements that are not document objects. window_sync gives
// them the lowest IDs that no title uses and that no slide added later
// will give its title, and the window finds a field's title by looking
// it up, never by arithmetic on the ID.
//
// The deck can grow while the window is open. The host is given its
// lists once, when it starts, and reads them again whenever it needs
// them; it keeps focus, the caret, the selection and a composition by
// the ID of the field they are in. So:
//
//   - the lists the host holds are as long as the largest deck needs
//     from the start, and window_sync rewrites what is in them;
//   - a field's ID never changes while the field exists. A headline's ID
//     is chosen clear of every title ID the deck will assign
//     (deck.upcoming_title_ids), so a new slide's title cannot land on
//     a field the person is typing in.
ROLE_HEADLINE :: "canvas.headline"
ROLE_SLIDE :: "canvas.slide"
ROLE_SELECTED :: "outline.selected"
ROLE_STATUS :: "deck.status"
ROLE_ADD_SLIDE :: "deck.add_slide"
ROLE_DUPLICATE :: "deck.duplicate_slide"
ROLE_MOVE_UP :: "deck.move_up"
ROLE_SAVE :: "deck.save"
ROLE_SAVE_AS :: "deck.save_as"
ROLE_SAVE_STATUS :: "deck.save_status"
ROLE_MOVE_DOWN :: "deck.move_down"

// Room for the largest deck: a row per slide, the mark beside the
// selected one, the status line, six controls, the save line, the
// slide sheet, headline and body.
BODY_BOUNDS :: dagda.Rect{x = 408, y = 200, width = 708, height = 256}
ELEMENT_COUNT :: deck.MAX_SLIDES + 12

// Field pairs a deck title with the element that shows it on the slide.
// The outline row for the title uses the title's own ID.
Field :: struct {
	title:    dagda.Object_Id,
	headline: dagda.Object_Id,
}

Window :: struct {
	doc:        ^deck.Deck,
	bridge:     bridge.Bridge,
	selected:   deck.Slide_Id,
	// How many slides the deck had at the last window_sync. Only the
	// first count entries of fields are in use.
	count:      int,
	// One entry per title, in presentation order.
	fields:     [deck.MAX_SLIDES]Field,
	// The slide sheet and the status line.
	slide_id:   dagda.Object_Id,
	status_id:  dagda.Object_Id,
	// The Add Slide control.
	add_id:     dagda.Object_Id,
	// Move Up and Move Down, for the selected slide.
	up_id:      dagda.Object_Id,
	down_id:    dagda.Object_Id,
	// Save and the line that says what the last save came to.
	save_id:    dagda.Object_Id,
	save_status_id: dagda.Object_Id,
	save_as_id: dagda.Object_Id,
	// The mark beside the selected slide's row.
	mark_id:    dagda.Object_Id,
	// The Duplicate control, for the selected slide.
	dup_id:     dagda.Object_Id,
	// Where Save writes: the file the deck was opened from, or the one
	// the last Save As that worked wrote. Empty for a deck that has
	// neither, which Save cannot save. The window keeps its own copy,
	// in path_buf.
	path:       string,
	path_buf:   [MAX_PATH]u8,
	// What writes the deck to a path, and what asks for a path.
	save:       Save_Proc,
	choose:     Choose_Proc,
	// A chooser is open and has not answered.
	choosing:   bool,
	// What the last Save came to, and the deck revision it wrote.
	save_tried: bool,
	save_error: Save_Error,
	saved_revision: dagda.Revision,
	// Every field the host may edit: each outline row, each headline, and the selected
	// slide's body. Only the selected slide's headline is on screen.
	// The host holds the whole array, so the entries a smaller deck
	// does not need repeat the first one, which changes nothing.
	multiline: [1]dagda.Object_Id,
	editable:   [2 * deck.MAX_SLIDES + 1]dagda.Object_Id,
	// Agent targets include every title and the currently displayed body. The host
	// holds the whole array here too, and the spare entries repeat the
	// first: Dagda counts only the first declaration of an edit.
	advertised: [deck.MAX_SLIDES + 1]dagda.Advertised_Edit,
	elements:   [ELEMENT_COUNT]dagda.Canvas_Element,
	status_buf: [64]u8,
}

// headline_id is the element that shows a title on the slide, or zero
// when the deck has no such title.
headline_id :: proc(w: ^Window, title: dagda.Object_Id) -> dagda.Object_Id {
	for field in w.fields[:w.count] {
		if field.title == title {
			return field.headline
		}
	}
	return 0
}

// is_title reports whether an element ID is an outline row, which is to
// say a title of the deck.
is_title :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	for field in w.fields[:w.count] {
		if field.title == id {
			return true
		}
	}
	return false
}

// view_id_free reports whether a new view element may take this ID:
// nothing the window draws uses it, and no title has it or will be
// given it by a slide added later.
view_id_free :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	if id == 0 || id == w.slide_id || id == w.status_id || id == w.add_id || id == w.up_id || id == w.down_id || id == w.save_id || id == w.save_as_id || id == w.save_status_id || id == w.mark_id || id == w.dup_id || field_now_or_later(w, id) {
		return false
	}
	for field in w.fields[:w.count] {
		if field.headline == id {
			return false
		}
	}
	return true
}

// Reserve both existing and upcoming document fields when assigning view IDs.
field_now_or_later :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	if _, err := deck.snapshot(w.doc, id); err == .None {
		return true
	}
	bodies, remaining := deck.upcoming_body_ids(w.doc)
	for body in bodies[:remaining] {
		if body == id {
			return true
		}
	}
	upcoming, n := deck.upcoming_title_ids(w.doc)
	for later in upcoming[:n] {
		if later == id {
			return true
		}
	}
	return false
}

// new_view_id is the lowest free ID. There are far fewer IDs in use or
// spoken for than there are IDs, so the search cannot run out.
new_view_id :: proc(w: ^Window) -> dagda.Object_Id {
	id := dagda.Object_Id(1)
	for !view_id_free(w, id) {
		id += 1
	}
	return id
}

// window_sync brings the window's fields into line with the deck as it
// is now: a field per title in presentation order, and the lists the
// host and an agent read. It runs before every frame is described, so
// a slide added since the last frame is on screen, editable and
// discoverable in the next one.
//
// A title that was there before keeps its headline's ID, and with it
// whatever the host holds for that field: focus, caret, selection,
// composition. A new title gets a new headline ID. The one case in
// which an existing view element is given a new ID is a document opened
// over the deck whose titles use it; nothing of the old document's
// editing state means anything then.
window_sync :: proc(w: ^Window) {
	order, count := deck.slide_order(w.doc)
	fresh: [deck.MAX_SLIDES]Field
	for slide, i in order[:count] {
		title, _ := deck.find_title(w.doc, slide, deck.ROLE_TITLE)
		fresh[i] = {title = title.object.id, headline = headline_id(w, title.object.id)}
	}
	w.fields = fresh
	w.count = count

	// A view element whose ID a title has taken, or will, moves off it.
	for &field in w.fields[:count] {
		if field.headline != 0 && field_now_or_later(w, field.headline) {
			field.headline = 0
		}
	}
	if field_now_or_later(w, w.slide_id) {
		w.slide_id = 0
	}
	if field_now_or_later(w, w.status_id) {
		w.status_id = 0
	}
	if field_now_or_later(w, w.add_id) {
		w.add_id = 0
	}
	if field_now_or_later(w, w.up_id) {
		w.up_id = 0
	}
	if field_now_or_later(w, w.down_id) {
		w.down_id = 0
	}
	if field_now_or_later(w, w.save_id) {
		w.save_id = 0
	}
	if field_now_or_later(w, w.save_as_id) {
		w.save_as_id = 0
	}
	if field_now_or_later(w, w.save_status_id) {
		w.save_status_id = 0
	}
	if field_now_or_later(w, w.mark_id) {
		w.mark_id = 0
	}
	if field_now_or_later(w, w.dup_id) {
		w.dup_id = 0
	}
	for &field in w.fields[:count] {
		if field.headline == 0 {
			field.headline = new_view_id(w)
		}
	}
	if w.slide_id == 0 {
		w.slide_id = new_view_id(w)
	}
	if w.status_id == 0 {
		w.status_id = new_view_id(w)
	}
	if w.add_id == 0 {
		w.add_id = new_view_id(w)
	}
	if w.up_id == 0 {
		w.up_id = new_view_id(w)
	}
	if w.down_id == 0 {
		w.down_id = new_view_id(w)
	}
	if w.save_id == 0 {
		w.save_id = new_view_id(w)
	}
	if w.save_as_id == 0 {
		w.save_as_id = new_view_id(w)
	}
	if w.save_status_id == 0 {
		w.save_status_id = new_view_id(w)
	}
	if w.mark_id == 0 {
		w.mark_id = new_view_id(w)
	}
	if w.dup_id == 0 {
		w.dup_id = new_view_id(w)
	}

	// The selected slide is still there unless a document was opened.
	if _, err := deck.find_title(w.doc, w.selected, deck.ROLE_TITLE); err != .None && count > 0 {
		w.selected = order[0]
	}

	for &id in w.editable {
		id = w.fields[0].title
	}
	for field, i in w.fields[:count] {
		w.editable[i] = field.title
		w.editable[count + i] = field.headline
	}
	// Every outline title is visible, along with the selected slide's body.
	body, _ := deck.find_body(w.doc, w.selected)
	w.multiline[0] = body.object.id
	w.editable[2 * count] = body.object.id
	edits := bridge.advertised_edits(&w.bridge)
	if len(edits) == 0 {
		return
	}
	for &edit, i in w.advertised {
		edit = edits[i < count ? 2 * i : 0]
	}
	for i in 0 ..< count {
		if order[i] == w.selected {
			w.advertised[count] = edits[2 * i + 1]
			break
		}
	}
}

window_init :: proc(w: ^Window, doc: ^deck.Deck) -> bool {
	w^ = {}
	if bridge.init(&w.bridge, doc) != .None {
		return false
	}
	w.doc = doc
	order, count := deck.slide_order(doc)
	if count == 0 {
		return false
	}
	w.selected = order[0]
	window_sync(w)
	return true
}

// window_add_slide appends a slide to the deck as the given actor, the
// person at the desk unless the caller says otherwise. Which IDs it
// gets, what the add does to revisions and that it is not part of undo
// are the deck's rules. The selection does not move. The new row is in
// the next frame; the caller reports the change to the host, or asks it
// to rebuild.
window_add_slide :: proc(w: ^Window, title: string, actor := PERSON) -> (deck.Title_Snapshot, deck.Error) {
	return bridge.add_slide(&w.bridge, title, actor)
}

// window_duplicate_selected inserts a copy of the selected slide right
// after it with deck.duplicate_slide, for an activation that came from
// origin, and reports whether it did. What is copied, which IDs the copy
// gets, what that does to revisions and that it is not part of undo are
// the deck's rules. The copy holds the committed title and body: a
// composition still open in a field is not text yet and is not copied.
//
// Selection follows Add Slide. The person's own activation selects the
// copy, so its headline and body are on the slide to edit. A driver's
// leaves the selection where it is: the selected slide keeps its row,
// its headline and body keep their IDs, and whatever the person is
// typing or composing there stays. A full deck is left as it was.
window_duplicate_selected :: proc(w: ^Window, origin: sdlhost.Action_Origin) -> bool {
	copy, err := bridge.duplicate_slide(&w.bridge, w.selected, action_actor(origin))
	if err != .None {
		return false
	}
	if origin == .Local {
		w.selected = copy.slide
	}
	return true
}

// action_actor is who an activation is recorded as. Dagda says where
// the activation came from; what that means for authorship is decided
// here. An activation a driver sent over the socket is the desktop
// author's agent, as an agent's rename is. Anything else, the person's
// click or key, is the person. Both are the same author.
action_actor :: proc(origin: sdlhost.Action_Origin) -> deck.Actor {
	return origin == .Driver ? AGENT : PERSON
}

// selected_position is where the selected slide is in the presentation
// order, and how many slides there are.
selected_position :: proc(w: ^Window) -> (index: int, count: int, found: bool) {
	order, n := deck.slide_order(w.doc)
	for slide, i in order[:n] {
		if slide == w.selected {
			return i, n, true
		}
	}
	return 0, n, false
}

// window_move_selected moves the selected slide one place up (step -1)
// or down (step +1) with deck.move_slide, and reports whether it moved.
// What a move does to revisions and that it is not part of undo are
// the deck's rules. The selection is a slide ID, so it goes with the
// slide: the same slide is selected afterwards, the same headline is on
// the canvas under the same ID, and whatever is being typed there
// stays. At the first position there is no up and at the last no down;
// such a move changes nothing.
window_move_selected :: proc(w: ^Window, step: int, actor := PERSON) -> bool {
	index, count, found := selected_position(w)
	to := index + step
	if !found || to < 0 || to >= count {
		return false
	}
	return deck.move_slide(w.doc, w.selected, to, actor) == .None
}

// window_adopt_path makes path the document Save writes to. The
// window copies it. A path longer than MAX_PATH is refused and the
// previous one stays.
window_adopt_path :: proc(w: ^Window, path: string) -> bool {
	if len(path) > len(w.path_buf) {
		return false
	}
	// path may be the window's own copy.
	n := copy(w.path_buf[:], path)
	w.path = string(w.path_buf[:n])
	return true
}

// window_set_document tells the window where its deck was opened from
// (empty for an untitled deck) and how a deck is written to a path.
// With a path, Save is available. A window that is never told cannot
// save at all.
window_set_document :: proc(w: ^Window, path: string, save: Save_Proc) -> bool {
	w.save = save
	return window_adopt_path(w, path)
}

// window_set_chooser gives the window a way to ask where to save,
// which makes Save As available, for an untitled deck as well.
window_set_chooser :: proc(w: ^Window, choose: Choose_Proc) {
	w.choose = choose
}

window_can_save :: proc(w: ^Window) -> bool {
	return w.path != "" && w.save != nil
}

window_can_save_as :: proc(w: ^Window) -> bool {
	return w.save != nil && w.choose != nil
}

// window_save_as opens the chooser. Nothing is written and nothing
// about the document changes until it answers. While one chooser is
// open another is not opened.
window_save_as :: proc(w: ^Window) -> bool {
	if !window_can_save_as(w) || w.choosing {
		return false
	}
	if !w.choose(w, w.path) {
		w.save_error = .Chooser_Failed
		w.save_tried = true
		return true
	}
	w.choosing = true
	return true
}

// window_save_as_chosen is the chooser's answer, given on the window's
// thread: the path the person chose, or chosen = false if they
// cancelled.
//
// Cancelling changes nothing at all: the document Save writes to, the
// deck and the line under the slide are as they were. A chosen path is
// written with the same save as Save. Only if that works does the path
// become the document: the next Save goes there. If it fails, the
// previous path is still the document, the deck is untouched, and the
// line under the slide says why.
window_save_as_chosen :: proc(w: ^Window, path: string, chosen: bool) -> Save_Error {
	w.choosing = false
	if !chosen || w.save == nil {
		return .None
	}
	err := Save_Error.Path_Too_Long
	if len(path) > 0 && len(path) <= len(w.path_buf) {
		err = w.save(w.doc, path)
	}
	if err == .None {
		window_adopt_path(w, path)
	}
	w.save_error = err
	w.save_tried = true
	w.saved_revision = w.doc.revision
	return err
}

// window_save writes the deck to the file it was opened from and
// remembers how that went for the line under the slide. Saving is not
// an edit: selection, revisions and the undo history are as they were,
// whether it worked or not.
window_save :: proc(w: ^Window) -> Save_Error {
	if !window_can_save(w) {
		return .None
	}
	w.save_error = w.save(w.doc, w.path)
	w.save_tried = true
	w.saved_revision = w.doc.revision
	return w.save_error
}

// save_status is the line under the slide: nothing until Save is used,
// then "Saved" until the deck next changes, or why the save failed
// until a later save works.
save_status :: proc(w: ^Window) -> string {
	if !w.save_tried {
		return ""
	}
	if w.save_error == .None && w.doc.revision != w.saved_revision {
		return ""
	}
	return save_error_message(w.save_error)
}

// window_action is what the host calls when an element is activated: a
// click on it, Enter or Space with the keyboard on it, or a driver's
// invoke. The buttons are Save, Save As, Add Slide, Duplicate, Move Up
// and Move Down.
//
// A local Add Slide or Duplicate activation selects the new slide.
// Driver activation preserves the person's selection and the identity
// of their editable field. A move never changes which slide is
// selected, whoever asks.
window_action :: proc(user_data: rawptr, id: dagda.Object_Id, action: dagda.Action) -> bool {
	w := (^Window)(user_data)
	if action != .Activate {
		return false
	}
	origin := sdlhost.current_action_origin()
	switch id {
	case w.save_id:
		// Handled whether or not the file was written: a failure is
		// something to show, in the line under the slide.
		if !window_can_save(w) {
			return false
		}
		window_save(w)
		return true
	case w.save_as_id:
		return window_save_as(w)
	case w.up_id:
		return window_move_selected(w, -1, action_actor(origin))
	case w.down_id:
		return window_move_selected(w, +1, action_actor(origin))
	case w.dup_id:
		return window_duplicate_selected(w, origin)
	case w.add_id:
		added, err := window_add_slide(w, NEW_SLIDE_TITLE, action_actor(origin))
		if err != .None {
			return false
		}
		if origin == .Local {
			w.selected = added.slide
		}
		return true
	}
	return false
}

// field_snapshot maps the body, outline row, or headline to the deck
// field it edits.
field_snapshot :: proc(w: ^Window, field: dagda.Object_Id) -> (deck.Title_Snapshot, bool) {
	if field == w.multiline[0] {
		body, err := deck.snapshot(w.doc, field)
		return body, err == .None
	}
	for known in w.fields[:w.count] {
		if field == known.title || field == known.headline {
			title, err := deck.snapshot(w.doc, known.title)
			return title, err == .None
		}
	}
	return {}, false
}

// window_canvas describes the window from the deck as it is now. The
// title text is borrowed from the deck, so the host must resolve a new
// frame after every change; it does so whenever a callback here reports
// one.
window_canvas :: proc(user_data: rawptr) -> dagda.Canvas {
	w := (^Window)(user_data)
	window_sync(w)
	n := 0
	// The order is a copy taken for this frame: a row for each slide the
	// deck holds now, and none for the unused entries after count.
	order, count := deck.slide_order(w.doc)
	for slide, i in order[:count] {
		title, _ := deck.find_title(w.doc, slide, deck.ROLE_TITLE)
		row := OUTLINE_ROW
		row.y += f32(i) * OUTLINE_ROW_STEP
		w.elements[n] = {info = title.object, kind = .Label, text = title.text, bounds = row}
		n += 1
	}
	status := fmt.bprintf(
		w.status_buf[:],
		"revision %d, undo depth %d",
		u64(w.doc.revision),
		deck.history_len(w.doc),
	)
	w.elements[n] = {
		info   = {id = w.status_id, role = ROLE_STATUS},
		kind   = .Label,
		text   = status,
		bounds = STATUS_BOUNDS,
	}
	n += 1
	// While there is room the control is a button. When the deck is
	// full it is the same element as a label: Dagda offers Activate for
	// buttons only, so a click, the keyboard and an agent's invoke all
	// find nothing to activate.
	if count < deck.MAX_SLIDES {
		w.elements[n] = {info = {id = w.add_id, role = ROLE_ADD_SLIDE}, kind = .Button, text = ADD_SLIDE_LABEL, bounds = ADD_SLIDE_BOUNDS}
	} else {
		w.elements[n] = {info = {id = w.add_id, role = ROLE_ADD_SLIDE}, kind = .Label, text = DECK_FULL_LABEL, bounds = ADD_SLIDE_BOUNDS}
	}
	n += 1
	// Duplicate is a button while there is room for the copy. In a full
	// deck it is the same element as a label, with nothing to activate.
	duplicate: dagda.Element_Kind = count < deck.MAX_SLIDES ? .Button : .Label
	w.elements[n] = {info = {id = w.dup_id, role = ROLE_DUPLICATE}, kind = duplicate, text = DUPLICATE_LABEL, bounds = DUPLICATE_BOUNDS}
	n += 1
	// Move Up and Move Down are buttons while the selected slide has
	// somewhere to go that way. At the first position Move Up, and at
	// the last Move Down, is the same element as a label, with nothing
	// to activate.
	index, _, selected_found := selected_position(w)
	if selected_found {
		mark := SELECTED_MARK
		mark.y += f32(index) * OUTLINE_ROW_STEP
		w.elements[n] = {info = {id = w.mark_id, role = ROLE_SELECTED}, kind = .Label, bounds = mark}
		n += 1
	}
	up: dagda.Element_Kind = selected_found && index > 0 ? .Button : .Label
	down: dagda.Element_Kind = selected_found && index < count - 1 ? .Button : .Label
	// Save is a button for a deck that has a file and a label for one
	// that does not: an untitled deck is given a file with Save As.
	save_as_kind: dagda.Element_Kind = window_can_save_as(w) ? .Button : .Label
	w.elements[n] = {info = {id = w.save_as_id, role = ROLE_SAVE_AS}, kind = save_as_kind, text = SAVE_AS_LABEL, bounds = SAVE_AS_BOUNDS}
	n += 1
	save_kind: dagda.Element_Kind = window_can_save(w) ? .Button : .Label
	w.elements[n] = {info = {id = w.save_id, role = ROLE_SAVE}, kind = save_kind, text = SAVE_LABEL, bounds = SAVE_BOUNDS}
	n += 1
	w.elements[n] = {info = {id = w.save_status_id, role = ROLE_SAVE_STATUS}, kind = .Label, text = save_status(w), bounds = SAVE_STATUS_BOUNDS}
	n += 1
	w.elements[n] = {info = {id = w.up_id, role = ROLE_MOVE_UP}, kind = up, text = MOVE_UP_LABEL, bounds = MOVE_UP_BOUNDS}
	n += 1
	w.elements[n] = {info = {id = w.down_id, role = ROLE_MOVE_DOWN}, kind = down, text = MOVE_DOWN_LABEL, bounds = MOVE_DOWN_BOUNDS}
	n += 1
	w.elements[n] = {info = {id = w.slide_id, role = ROLE_SLIDE}, kind = .Label, bounds = SLIDE_BOUNDS}
	n += 1
	title, err := deck.find_title(w.doc, w.selected, deck.ROLE_TITLE)
	if headline := headline_id(w, title.object.id); err == .None && headline != 0 {
		w.elements[n] = {
			info   = {id = headline, role = ROLE_HEADLINE},
			kind   = .Label,
			text   = title.text,
			bounds = HEADLINE_BOUNDS,
		}
		n += 1
	}
	body, _ := deck.find_body(w.doc, w.selected)
	w.elements[n] = {info = body.object, kind = .Label, text = body.text, bounds = BODY_BOUNDS}
	n += 1
	return {size = WINDOW_SIZE, elements = w.elements[:n]}
}

// window_commit takes the host's proposed replacement for a field and
// commits it to the document field it shows, at that field's current
// revision, as the person at the desk.
window_commit :: proc(user_data: rawptr, field: dagda.Object_Id, new_text: string) -> bool {
	w := (^Window)(user_data)
	snapshot, found := field_snapshot(w, field)
	if !found {
		return false
	}
	res := deck.commit(w.doc, deck.target_of(snapshot), new_text, PERSON)
	return res.err == .None && res.changed
}

window_undo :: proc(user_data: rawptr) -> bool {
	w := (^Window)(user_data)
	return deck.undo(w.doc, PERSON).err == .None
}

window_field_undo :: proc(user_data: rawptr, _: dagda.Object_Id) -> bool {
	return window_undo(user_data)
}

// window_pointer selects a slide when its outline row is pressed.
window_pointer :: proc(user_data: rawptr, ev: sdlhost.Pointer_Event) -> bool {
	w := (^Window)(user_data)
	if ev.phase != .Press || !ev.has_target || !is_title(w, ev.target_id) {
		return false
	}
	title, err := deck.snapshot(w.doc, ev.target_id)
	if err != .None || title.slide == w.selected {
		return false
	}
	w.selected = title.slide
	return true
}

window_agent_edit :: proc(
	user_data: rawptr,
	target: dagda.Action_Target,
	edit: string,
	arg: dagda.Edit_Argument,
) -> dagda.Edit_Result {
	w := (^Window)(user_data)
	revision, found := window_revision_of(w, target.id)
	if !found {
		return .Unknown_Object
	}
	if target.base_revision != revision {
		return .Stale_Revision
	}
	comp := sdlhost.current_composition()
	if comp.active {
		if title, ok := field_snapshot(w, comp.field_id); ok && title.object.id == target.id {
			return .Busy_Composing
		}
	}
	return bridge.commit(&w.bridge, target, edit, arg, AGENT).result
}

window_revision_of :: proc(user_data: rawptr, id: dagda.Object_Id) -> (dagda.Revision, bool) {
	w := (^Window)(user_data)
	title, err := deck.snapshot(w.doc, id)
	return title.revision, err == .None
}

// window_app is the whole of VisiDeck's contract with the host. w must
// outlive the returned value.
window_app :: proc(w: ^Window) -> sdlhost.App {
	return {
		title                 = "VisiDeck",
		width                 = i32(WINDOW_SIZE.width),
		height                = i32(WINDOW_SIZE.height),
		user_data             = w,
		canvas                = window_canvas,
		handle                = window_action,
		on_pointer            = window_pointer,
		on_undo               = window_undo,
		edits                 = driver.Edit_Source {
			edits = w.advertised[:],
			handler = window_agent_edit,
			user_data = w,
			revision_of = window_revision_of,
		},
		text_edit             = {enabled = true, on_commit = window_commit, on_undo = window_field_undo},
		editable_text_targets = w.editable[:],
		multiline_text_targets = w.multiline[:],
	}
}
