// Speaker-notes pane in the editor: an optional multiline notes field below
// the slide sheet. While shown, the slide sheet shrinks while keeping 16:9.
// When the selected slide's notes are empty, a muted placeholder hint prompts
// "Click to add notes". The pane is hidden in Present mode, and its toggle
// state is kept for the session.
package main

import "dagda:dagda"
import deck "../deck"

NOTES_LABEL :: "Notes"
NOTES_PLACEHOLDER_TEXT :: "Click to add notes"

ROLE_TOGGLE_NOTES :: "view.toggle_notes"
ROLE_STATUS_NOTES :: "status.notes"
ROLE_NOTES_PLACEHOLDER :: "notes.placeholder"

// Shrunk 16:9 slide sheet (592 / 333 == 16 / 9), centred horizontally in the
// 804-wide slide column, leaving room below for the speaker-notes pane.
SLIDE_BOUNDS_WITH_NOTES :: dagda.Rect{x = 466, y = 80, width = 592, height = 333}

// Muted placeholder caption shown directly above the notes box when empty.
NOTES_PLACEHOLDER_BOUNDS :: dagda.Rect{x = 360, y = 424, width = 804, height = 22}
// Editable multiline notes field below the shrunk slide sheet.
NOTES_BOUNDS :: dagda.Rect{x = 360, y = 446, width = 804, height = 112}

NOTES_PLACEHOLDER_FONT_SIZE :: f32(15)
NOTES_PLACEHOLDER_COLOR :: dagda.Color{138, 146, 162, 255}

// editor_slide_bounds returns the slide sheet rectangle in the editor: full
// width when notes are hidden, shrunk to keep 16:9 when notes are shown.
editor_slide_bounds :: proc(w: ^Window) -> dagda.Rect {
	return w.notes_shown ? SLIDE_BOUNDS_WITH_NOTES : SLIDE_BOUNDS
}

// notes_pane_elements appends the selected slide's speaker-notes field (and
// its empty-state placeholder label) when the notes pane is showing.
notes_pane_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	if !w.notes_shown || w.presenting {
		w.label_styles[2] = {}
		return 0
	}
	notes, err := deck.find_notes(w.doc, w.selected)
	if err != .None {
		w.label_styles[2] = {}
		return 0
	}
	if len(notes.text) == 0 {
		w.label_styles[2] = {
			id = w.notes_placeholder_id,
			style = {
				box       = .None,
				color     = NOTES_PLACEHOLDER_COLOR,
				font_size = NOTES_PLACEHOLDER_FONT_SIZE,
				align     = .Left,
				valign    = .Middle,
			},
		}
		out[n] = {
			info   = {id = w.notes_placeholder_id, role = ROLE_NOTES_PLACEHOLDER},
			kind   = .Label,
			text   = NOTES_PLACEHOLDER_TEXT,
			bounds = NOTES_PLACEHOLDER_BOUNDS,
		}
		n += 1
	} else {
		w.label_styles[2] = {}
	}
	out[n] = {
		info   = notes.object,
		kind   = .Label,
		text   = notes.text,
		bounds = NOTES_BOUNDS,
	}
	n += 1
	return n
}
