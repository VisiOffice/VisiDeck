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
ROLE_HEADLINE :: "canvas.headline"
ROLE_SLIDE :: "canvas.slide"
ROLE_STATUS :: "deck.status"

HEADLINE_ID_BASE :: dagda.Object_Id(1 << 32)
SLIDE_ELEMENT_ID :: dagda.Object_Id(2 << 32)
STATUS_ELEMENT_ID :: dagda.Object_Id(3 << 32)

ELEMENT_COUNT :: deck.SLIDE_COUNT + 3

Window :: struct {
	doc:        ^deck.Deck,
	bridge:     bridge.Bridge,
	selected:   deck.Slide_Id,
	// Every field the host may edit: each slide's outline row, then each
	// slide's headline. Only the selected slide's headline is on screen.
	editable:   [2 * deck.SLIDE_COUNT]dagda.Object_Id,
	elements:   [ELEMENT_COUNT]dagda.Canvas_Element,
	status_buf: [64]u8,
}

headline_id :: proc(title: dagda.Object_Id) -> dagda.Object_Id {
	return HEADLINE_ID_BASE + title
}

window_init :: proc(w: ^Window, doc: ^deck.Deck) -> bool {
	w^ = {}
	if bridge.init(&w.bridge, doc) != .None {
		return false
	}
	w.doc = doc
	order := deck.slide_order(doc)
	w.selected = order[0]
	for slide, i in order {
		title, err := deck.find_title(doc, slide, deck.ROLE_TITLE)
		if err != .None {
			return false
		}
		w.editable[i] = title.object.id
		w.editable[deck.SLIDE_COUNT + i] = headline_id(title.object.id)
	}
	return true
}

// title_of maps a visual field, outline row or headline, to the deck
// title it edits.
title_of :: proc(w: ^Window, field: dagda.Object_Id) -> (deck.Title_Snapshot, bool) {
	id := field
	if id >= HEADLINE_ID_BASE {
		id -= HEADLINE_ID_BASE
	}
	title, err := deck.snapshot(w.doc, id)
	return title, err == .None
}

// window_canvas describes the window from the deck as it is now. The
// title text is borrowed from the deck, so the host must resolve a new
// frame after every change; it does so whenever a callback here reports
// one.
window_canvas :: proc(user_data: rawptr) -> dagda.Canvas {
	w := (^Window)(user_data)
	n := 0
	for slide, i in deck.slide_order(w.doc) {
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
		info   = {id = STATUS_ELEMENT_ID, role = ROLE_STATUS},
		kind   = .Label,
		text   = status,
		bounds = STATUS_BOUNDS,
	}
	n += 1
	w.elements[n] = {info = {id = SLIDE_ELEMENT_ID, role = ROLE_SLIDE}, kind = .Label, bounds = SLIDE_BOUNDS}
	n += 1
	if title, err := deck.find_title(w.doc, w.selected, deck.ROLE_TITLE); err == .None {
		w.elements[n] = {
			info   = {id = headline_id(title.object.id), role = ROLE_HEADLINE},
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
	if ev.phase != .Press || !ev.has_target || ev.target_id >= HEADLINE_ID_BASE {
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
		editable_text_targets = w.editable[:],
	}
}
