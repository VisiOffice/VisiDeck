// Speaker-notes pane in the editor: an optional collapsible, resizable
// multiline notes field below the slide stage. While shown, the stage shrinks
// and keeps the slide centred at 16:9 with at least 24 px margin.
// When the selected slide's notes are empty, a muted placeholder hint prompts
// "Click to add notes". The pane is hidden in Present mode, and its toggle
// state and height are kept for the session.
package main

import "core:math"
import "dagda:dagda"
import deck "../deck"

NOTES_LABEL :: "Notes"
NOTES_PLACEHOLDER_TEXT :: "Click to add notes"

ROLE_TOGGLE_NOTES :: "view.toggle_notes"
ROLE_STATUS_NOTES :: "status.notes"
ROLE_NOTES_PLACEHOLDER :: "notes.placeholder"

// editor_slide_bounds returns the live 16:9 slide sheet rectangle centred in
// the editor stage with at least 24 px margin on every side.
editor_slide_bounds :: proc(w: ^Window) -> dagda.Rect {
	if w.chrome.slide_rect.width <= 0 || w.chrome.slide_rect.height <= 0 {
		bar_h := w.toolbar_hidden ? f32(0) : w.chrome.toolbar_row_h
		chrome_compute_layout(w, bar_h, w.chrome.status_row_h)
	}
	return w.chrome.slide_rect
}

// notes_pane_elements appends the selected slide's speaker-notes field (and
// its empty-state placeholder label) when the notes pane is showing.
notes_pane_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	if !w.notes_shown || w.presenting || w.sorter.active {
		w.label_styles[2] = {}
		return 0
	}
	notes, err := deck.find_notes(w.doc, w.selected)
	if err != .None {
		w.label_styles[2] = {}
		return 0
	}
	pane := w.chrome.notes_rect
	if pane.width <= 16 || pane.height <= 16 {
		w.label_styles[2] = {}
		return 0
	}
	t := w.chrome.tokens
	pad_x := f32(12)
	pad_y := f32(8)
	field_top := pane.y + pad_y
	if len(notes.text) == 0 {
		cap_h := math.ceil(w.chrome.small_px) + 6
		w.label_styles[2] = {
			id = w.notes_placeholder_id,
			style = {
				box       = .None,
				color     = t.text_muted,
				font_size = w.chrome.small_px,
				align     = .Left,
				valign    = .Middle,
			},
		}
		out[n] = {
			info   = {id = w.notes_placeholder_id, role = ROLE_NOTES_PLACEHOLDER},
			kind   = .Label,
			text   = NOTES_PLACEHOLDER_TEXT,
			bounds = {pane.x + pad_x, pane.y + 4, max(16, pane.width - 2 * pad_x), cap_h},
		}
		n += 1
		field_top = pane.y + 4 + cap_h + 2
	} else {
		w.label_styles[2] = {}
	}
	field_h := max(f32(28), pane.y + pane.height - pad_y - field_top)
	out[n] = {
		info   = notes.object,
		kind   = .Label,
		text   = notes.text,
		bounds = {pane.x + pad_x, field_top, max(16, pane.width - 2 * pad_x), field_h},
	}
	chrome_add_a11y(w, {id = notes.object.id, role = .Text_Field, name = "Speaker notes"})
	n += 1
	return n
}
