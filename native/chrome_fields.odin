// Chrome text fields (#99): the comment box, the Selection Pane's search
// and rename boxes, the find bar, the symbol search and the fields of the
// Header & Footer and Size and Position dialogs.
//
// Dagda paints a plain editable field at 24 logical pixels unless the app
// gives it a size (App.field_styles), whatever the labels around it use, so
// typed text and placeholders came out about twice the chrome's control
// text. Every chrome field takes the chrome's control text size here, in
// one place: the desktop's body size while following Omarchy, else
// VisiDeck's own, times the system text scale (chrome_refresh_tokens).
// Slide text keeps its own sizes (styled text, format.odin).
package main

import "dagda:dagda"

// The chrome's fields take the last slots of w.editable, counted from the
// end: the find bar's two, the symbol search, Header & Footer's two (which
// the Comments and Size and Position dialogs borrow), the Selection Pane's
// rename and search boxes, and Size and Position's other two.
CHROME_FIELD_SLOTS :: SELECTION_PANE_SEARCH_SLOT_FROM_END + 2

#assert(CHROME_FIELD_SLOTS >= HF_FIELD_SLOTS_FROM_END)

// chrome_field_styles_sync sizes every chrome field on screen at the
// chrome's control text size. A tail slot not used by a chrome field holds
// a slide field (the body) and is left to its slide sizes.
chrome_field_styles_sync :: proc(w: ^Window) {
	w.field_styles = {}
	n := 0
	slide := w.editable[:len(w.editable) - CHROME_FIELD_SLOTS]
	shape_view := w.shape_text.editing != 0 ? shape_text_view_id(w, w.shape_text.editing) : 0
	tail: for k in 1 ..= CHROME_FIELD_SLOTS {
		id := w.editable[len(w.editable) - k]
		if id == 0 || id == shape_view { continue }
		for sid in slide { if sid == id { continue tail } }
		for i in 0 ..< n { if w.field_styles[i].id == id { continue tail } }
		w.field_styles[n] = {id = id, font_size = w.chrome.control_px}
		n += 1
	}
}

// chrome_field_px is the size a chrome field's text is drawn at.
chrome_field_px :: proc(w: ^Window) -> f32 {
	return w.chrome.control_px
}

// chrome_field_label styles a chrome field's label at the same size, for
// while it is not editable (a modal dialog over the find bar or the
// Selection Pane), when Dagda draws it as a plain label.
chrome_field_label :: proc(w: ^Window, id: dagda.Object_Id) {
	chrome_add_label_style(w, id, {box = .Box, color = w.chrome.tokens.text, font_size = chrome_field_px(w), align = .Left, valign = .Middle})
}
