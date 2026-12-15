package main

import "core:strings"
import "core:unicode/utf8"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Alt Text… (#28; Arrange menu, the Picture Format tab and a picture's
// context menu) opens a dialog for the selected picture's description,
// read to people who cannot see it, with Mark as decorative for a picture
// that adds nothing to the slide. OK (or Enter) saves both as one undo
// step; Cancel or Escape changes nothing. A described picture is named by
// its alt text on the slide and in the Selection Pane.

ALT_ID_PANEL :: 0
ALT_ID_TITLE :: 1
ALT_ID_LABEL :: 2
ALT_ID_FIELD :: 3
ALT_ID_DECORATIVE :: 4
ALT_ID_NOTE :: 5
ALT_ID_OK :: 6
ALT_ID_CANCEL :: 7
ALT_TEXT_VIEW_ID_COUNT :: ALT_ID_CANCEL + 1

// The field borrows Header & Footer's first slot in w.editable,
// w.placeholders and w.field_colors, as the Comments dialog does: no two of
// those dialogs are open together. The decorative toggle takes Header &
// Footer's first toggle slot, as Size and Position's lock does.
ALT_FIELD_SLOT_FROM_END :: HF_FIELD_SLOTS_FROM_END
ALT_TOGGLE_DECORATIVE :: HF_TOGGLE_DATE

ALT_TEXT_MENU_LABEL :: "Alt Text…"
ROLE_ALT_TEXT_MENU :: "picture.alt_text"
ROLE_ALT_PANEL :: "alt_text.panel"
ROLE_ALT_FIELD :: "alt_text.description"
ROLE_ALT_DECORATIVE :: "alt_text.decorative"
ROLE_ALT_NOTE :: "alt_text.note"
ROLE_ALT_OK :: "alt_text.ok"
ROLE_ALT_CANCEL :: "alt_text.cancel"

Alt_Text_Dialog :: struct {
	view_ids:   [ALT_TEXT_VIEW_ID_COUNT]dagda.Object_Id,
	open:       bool,
	picture:    dagda.Object_Id,
	// The description as typed. The field is one line, so line breaks in
	// an imported description show as spaces and are kept unless the
	// description is edited.
	buf:        [deck.MAX_ALT_TEXT_BYTES]u8,
	len:        int,
	edited:     bool,
	decorative: bool,
	invalid:    bool,
}

alt_id :: proc(w: ^Window, slot: int) -> dagda.Object_Id {
	return w.alt_text.view_ids[slot]
}

// alt_text_picture is the one selected picture the dialog can describe.
alt_text_picture :: proc(w: ^Window) -> ^deck.Shape {
	if w.file.prompt != .None || w.presenting || w.sorter.active || w.master_view.active || w.choosing != .None { return nil }
	sel := selected_objects(w)
	if len(sel) != 1 { return nil }
	s, sh, _ := deck.find_shape(w.doc, sel[0])
	if sh == nil || sh.kind != .Picture || s.id != w.selected { return nil }
	return sh
}

alt_text_available :: proc(w: ^Window) -> bool {
	return alt_text_picture(w) != nil
}

alt_text_open :: proc(w: ^Window) -> bool {
	sh := alt_text_picture(w)
	if sh == nil { return false }
	crop_commit(w)
	d := &w.alt_text
	d.open, d.picture, d.edited, d.invalid = true, sh.id, false, false
	d.decorative = sh.decorative
	d.len = copy(d.buf[:], sh.alt_text)
	for &b in d.buf[:d.len] { if b == '\n' || b == '\t' { b = ' ' } }
	return true
}

alt_text_close :: proc(w: ^Window) -> bool {
	if !w.alt_text.open { return false }
	w.alt_text.open = false
	w.notes_toggle[ALT_TOGGLE_DECORATIVE] = {}
	return true
}

alt_text_key :: proc(w: ^Window, key: sdlhost.Key, mods: sdlhost.Key_Mods) -> bool {
	if !w.alt_text.open || mods != {} { return false }
	#partial switch key {
	case .Escape: return alt_text_close(w)
	case .Enter: return alt_text_apply(w)
	}
	return false
}

// alt_text_commit takes the host's text for the description field.
alt_text_commit :: proc(w: ^Window, id: dagda.Object_Id, text: string) -> (accepted, handled: bool) {
	d := &w.alt_text
	if !d.open || id == 0 || id != alt_id(w, ALT_ID_FIELD) { return false, false }
	if len(text) > len(d.buf) { return false, true }
	d.len = copy(d.buf[:], text)
	d.edited, d.invalid = true, false
	return true, true
}

alt_text_apply :: proc(w: ^Window) -> bool {
	d := &w.alt_text
	if !d.open { return false }
	_, sh, _ := deck.find_shape(w.doc, d.picture)
	if sh == nil { return alt_text_close(w) }
	text := string(sh.alt_text)
	if d.edited { text = strings.trim_space(string(d.buf[:d.len])) }
	actor := action_actor(sdlhost.current_action_origin())
	res := deck.set_picture_alt(w.doc, {sh.id, sh.revision}, text, d.decorative, actor)
	if res.err != .None {
		d.invalid = true
		return true
	}
	alt_text_close(w)
	return true
}

alt_text_action :: proc(w: ^Window, id: dagda.Object_Id) -> (changed, handled: bool) {
	d := &w.alt_text
	if !d.open || id == 0 { return false, false }
	switch id {
	case alt_id(w, ALT_ID_DECORATIVE):
		d.decorative = !d.decorative
		d.invalid = false
		return true, true
	case alt_id(w, ALT_ID_OK):
		return alt_text_apply(w), true
	case alt_id(w, ALT_ID_CANCEL):
		return alt_text_close(w), true
	}
	return false, false
}

alt_text_sync :: proc(w: ^Window) {
	if !w.alt_text.open || w.presenting || w.alt_text.decorative { return }
	w.editable[len(w.editable) - ALT_FIELD_SLOT_FROM_END] = alt_id(w, ALT_ID_FIELD)
}

alt_text_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	d := &w.alt_text
	if !d.open { return 0 }
	if _, sh, _ := deck.find_shape(w.doc, d.picture); w.presenting || sh == nil {
		alt_text_close(w)
		return 0
	}
	t := w.chrome.tokens
	bh := max(f32(28), w.chrome.button_h)
	fh := chrome_field_h(w)
	px := w.chrome.control_px
	title_h := max(f32(32), chrome_line_h(w, px * 1.25) + 8)
	label_h := max(f32(24), chrome_line_h(w, px) + 4)
	note_h := 28 + 2.4 * px * 0.9
	gap, pad := f32(10), f32(20)
	panel_h := 2 * pad + title_h + 12 + label_h + 4 + fh + gap + bh + gap + note_h + gap + bh
	panel := dialog_bounds(w, 480, panel_h)
	dialog_surface(w, out, {id = alt_id(w, ALT_ID_PANEL), role = ROLE_ALT_PANEL}, panel)
	n = 2
	x, y := panel.x + pad, panel.y + pad
	width := panel.width - 2 * pad
	dialog_element(out, &n, alt_id(w, ALT_ID_TITLE), "alt_text.title", .Label, "Alt Text", {x, y, width, title_h})
	dialog_label(w, out[n - 1], px * 1.25)
	row := y + title_h + 12

	dialog_element(out, &n, alt_id(w, ALT_ID_LABEL), "alt_text.label", .Label, "Description", {x, row, width, label_h})
	dialog_label(w, out[n - 1], px, muted = d.decorative)
	row += label_h + 4

	fid := alt_id(w, ALT_ID_FIELD)
	text := d.decorative ? "" : string(d.buf[:d.len])
	dialog_element(out, &n, fid, ROLE_ALT_FIELD, .Label, text, {x, row, width, fh})
	chrome_add_a11y(w, {id = fid, role = .Text_Field, name = "Alt text description"})
	chrome_field_label(w, fid)
	ph := chrome_muted_text(w)
	hint := d.decorative ? "Not needed for a decorative picture" : "Describe the picture in a sentence or two"
	w.placeholders[len(w.placeholders) - ALT_FIELD_SLOT_FROM_END] = {id = fid, text = hint, color = {ph.r, ph.g, ph.b, ph.a}}
	fill := d.decorative ? t.surface_raised : t.control
	w.field_colors[len(w.field_colors) - ALT_FIELD_SLOT_FROM_END] = {
		id         = fid,
		text       = {t.text.r, t.text.g, t.text.b, t.text.a},
		background = {fill.r, fill.g, fill.b, fill.a},
		border     = {t.border.r, t.border.g, t.border.b, t.border.a},
	}
	row += fh + gap

	dec := alt_id(w, ALT_ID_DECORATIVE)
	dialog_element(out, &n, dec, ROLE_ALT_DECORATIVE, .Button, "Mark as decorative", {x, row, min(width, 220), bh})
	dialog_button(w, out[n - 1], false)
	w.notes_toggle[ALT_TOGGLE_DECORATIVE] = {id = dec, state = d.decorative ? .On : .Off}
	if c := &w.chrome; d.decorative && c.button_styles_used > 0 && c.button_styles[c.button_styles_used - 1].id == dec {
		entry := &c.button_styles[c.button_styles_used - 1]
		entry.style.fill, entry.style.border, entry.style.hover = t.control_pressed, t.accent, t.control_pressed
	}
	row += bh + gap

	note := "Screen readers read this to people who can't see the picture.\nIt also goes into PDF and .pptx exports."
	if d.decorative { note = "Screen readers skip decorative pictures,\nsuch as borders and background patterns." }
	if d.invalid { note = "This description can't be saved.\nRemove control characters or shorten it." }
	dialog_element(out, &n, alt_id(w, ALT_ID_NOTE), ROLE_ALT_NOTE, .Label, note, {x, row, width, note_h})
	dialog_label(w, out[n - 1], px * 0.9, muted = !d.invalid, valign = .Top)

	btn_y := panel.y + panel.height - pad - bh
	ok_w, cancel_w := f32(100), f32(100)
	dialog_element(out, &n, alt_id(w, ALT_ID_OK), ROLE_ALT_OK, .Button, "OK", {x + width - ok_w - cancel_w - gap, btn_y, ok_w, bh})
	dialog_button(w, out[n - 1], true)
	dialog_element(out, &n, alt_id(w, ALT_ID_CANCEL), ROLE_ALT_CANCEL, .Button, "Cancel", {x + width - cancel_w, btn_y, cancel_w, bh})
	dialog_button(w, out[n - 1], false)

	dialog_scope(w, out[:n], d.decorative ? dec : fid)
	return n
}

// picture_a11y_name is a picture's accessible name on the slide: its alt
// text when it has some (cut to fit), else its Selection Pane name.
picture_a11y_name :: proc(w: ^Window, s: ^deck.Slide, sh: deck.Shape) -> string {
	alt := deck.picture_alt_text(sh)
	sp := &w.selection_pane
	if alt == "" || sp.storage == nil || sp.a11y_names_used >= len(sp.storage.a11y_names) { return object_a11y_name(w, s, sh.id, "") }
	buf := sp.storage.a11y_names[sp.a11y_names_used][:]
	sp.a11y_names_used += 1
	return clip_label(alt, buf)
}

// clip_label copies text into buf, line breaks and tabs as spaces, cut on
// a character boundary with an ellipsis when it does not fit.
clip_label :: proc(text: string, buf: []u8) -> string {
	if len(buf) < 4 { return "" }
	n := 0
	for ch, i in text {
		c := ch == '\n' || ch == '\t' ? ' ' : ch
		enc, size := utf8.encode_rune(c)
		// The rest fits whole, or this character and an ellipsis must.
		if n + len(text) - i > len(buf) && n + size > len(buf) - 3 {
			n += copy(buf[n:], "…")
			break
		}
		n += copy(buf[n:], enc[:size])
	}
	return string(buf[:n])
}
