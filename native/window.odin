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

OUTLINE_ROW :: dagda.Rect{x = 16, y = 16, width = 328, height = 56}
OUTLINE_ROW_STEP :: f32(64)
STATUS_BOUNDS :: dagda.Rect{x = 16, y = 476, width = 328, height = 48}
// The slide is a 16:9 sheet beside the outline.
SLIDE_BOUNDS :: dagda.Rect{x = 360, y = 44, width = 804, height = 452.25}
HEADLINE_BOUNDS :: dagda.Rect{x = 408, y = 104, width = 708, height = 80}

// An outline row is the document's title: it carries the deck's own
// title ID and role, and it is the only element an agent can edit. The
// headline shows the same title under an ID of its own, which no deck
// object uses and no edit is advertised for.
//
// A title ID can be any non-zero u64, so no fixed ID or offset is safe
// for the elements that are not document objects. window_init gives
// them the lowest IDs no title in the deck uses, and the window finds a
// field's title by looking it up, never by arithmetic on the ID.
ROLE_HEADLINE :: "canvas.headline"
ROLE_SLIDE :: "canvas.slide"
ROLE_STATUS :: "deck.status"

// Room for the largest deck: a row per slide, the status line, the
// slide sheet and one headline.
ELEMENT_COUNT :: deck.MAX_SLIDES + 3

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
	// How many slides the deck had at window_init. The arrays below have
	// room for the largest deck; only the first count entries of fields,
	// and the first 2 * count of editable, are in use.
	count:      int,
	// One entry per title, in the order the slides had at window_init.
	fields:     [deck.MAX_SLIDES]Field,
	// The slide sheet and the status line.
	slide_id:   dagda.Object_Id,
	status_id:  dagda.Object_Id,
	// Every field the host may edit: each slide's outline row, then each
	// slide's headline. Only the selected slide's headline is on screen.
	editable:   [2 * deck.MAX_SLIDES]dagda.Object_Id,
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

// next_view_id returns the lowest ID from next upward that no title
// uses, and moves next past it. Zero is never given out.
next_view_id :: proc(w: ^Window, next: ^dagda.Object_Id) -> dagda.Object_Id {
	for is_title(w, next^) {
		next^ += 1
	}
	id := next^
	next^ += 1
	return id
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
	w.count = count
	w.selected = order[0]
	for slide, i in order[:count] {
		title, err := deck.find_title(doc, slide, deck.ROLE_TITLE)
		if err != .None {
			return false
		}
		w.fields[i].title = title.object.id
	}
	// There are fewer of these than there are IDs below 2^64 not taken
	// by a title, so the search cannot run out.
	next := dagda.Object_Id(1)
	for &field, i in w.fields[:count] {
		field.headline = next_view_id(w, &next)
		w.editable[i] = field.title
		w.editable[count + i] = field.headline
	}
	w.slide_id = next_view_id(w, &next)
	w.status_id = next_view_id(w, &next)
	return true
}

// title_of maps a visual field, outline row or headline, to the deck
// title it edits.
title_of :: proc(w: ^Window, field: dagda.Object_Id) -> (deck.Title_Snapshot, bool) {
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
	return {size = WINDOW_SIZE, elements = w.elements[:n]}
}

// window_commit takes the host's proposed replacement for a field and
// commits it to the title that field shows, at the title's current
// revision, as the person at the desk.
window_commit :: proc(user_data: rawptr, field: dagda.Object_Id, new_text: string) -> bool {
	w := (^Window)(user_data)
	title, found := title_of(w, field)
	if !found {
		return false
	}
	res := deck.commit(w.doc, deck.target_of(title), new_text, PERSON)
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
		if title, ok := title_of(w, comp.field_id); ok && title.object.id == target.id {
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
		on_pointer            = window_pointer,
		on_undo               = window_undo,
		edits                 = driver.Edit_Source {
			edits = bridge.advertised_edits(&w.bridge),
			handler = window_agent_edit,
			user_data = w,
			revision_of = window_revision_of,
		},
		text_edit             = {enabled = true, on_commit = window_commit, on_undo = window_field_undo},
		editable_text_targets = w.editable[:2 * w.count],
	}
}
