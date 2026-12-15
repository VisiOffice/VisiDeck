package main

import "core:fmt"
import "core:strconv"
import "core:strings"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Format > Size and Position… (#82; also on the Picture Format and Shape
// Format tabs and the object context menu) opens a dialog with the
// selection's width, height and position on the slide, in inches (cm,
// mm, pt and px are understood too). Lock aspect ratio, on for pictures,
// makes a width or height given alone scale the other side. Apply sets
// what was changed on every selected object or group as one undo step;
// Cancel or Escape changes nothing. The model has no rotation.

SIZE_ID_PANEL :: 0
SIZE_ID_TITLE :: 1
SIZE_ID_LABELS :: 2 // four
SIZE_ID_FIELDS :: SIZE_ID_LABELS + 4 // four: width, height, x, y
SIZE_ID_LOCK :: SIZE_ID_FIELDS + 4
SIZE_ID_NOTE :: SIZE_ID_LOCK + 1
SIZE_ID_APPLY :: SIZE_ID_NOTE + 1
SIZE_ID_CANCEL :: SIZE_ID_APPLY + 1
SIZE_VIEW_ID_COUNT :: SIZE_ID_CANCEL + 1

// The four fields take slots counted from the end of w.editable,
// w.placeholders and w.field_colors: Header & Footer's two, which no other
// modal dialog can be using, and two of the dialog's own after the
// selection pane's rename and search fields (the find bar and the pane
// can be open behind this dialog, so their slots stay theirs).
SIZE_FIELD_SLOTS_FROM_END :: [4]int{HF_FIELD_SLOTS_FROM_END, HF_FIELD_SLOTS_FROM_END - 1, SELECTION_PANE_SEARCH_SLOT_FROM_END + 1, SELECTION_PANE_SEARCH_SLOT_FROM_END + 2}
// The Lock aspect ratio toggle's slot in w.notes_toggle: Header & Footer's
// first, as that dialog cannot be open with this one.
SIZE_TOGGLE_LOCK :: HF_TOGGLE_DATE

SIZE_DIALOG_MENU_LABEL :: "Size and Position…"
ROLE_SIZE_PANEL :: "size.panel"
ROLE_SIZE_LOCK :: "size.lock_aspect"
ROLE_SIZE_APPLY :: "size.apply"
ROLE_SIZE_CANCEL :: "size.cancel"
SIZE_FIELD_ROLES :: [4]string{"size.width", "size.height", "size.x", "size.y"}
SIZE_FIELD_NAMES :: [4]string{"Width", "Height", "Horizontal position", "Vertical position"}



Size_Dialog :: struct {
	view_ids:    [SIZE_VIEW_ID_COUNT]dagda.Object_Id,
	open:        bool,
	slide:       deck.Slide_Id,
	targets:     [deck.MAX_LAYERS]dagda.Action_Target,
	count:       int,
	// The first target's rectangle, for the aspect ratio shown while typing.
	first:       deck.Box_Rect,
	bufs:        [4][32]u8,
	lens:        [4]int,
	edited:      [4]bool,
	lock_aspect: bool,
	invalid:     bool,
}

size_id :: proc(w: ^Window, slot: int) -> dagda.Object_Id {
	return w.size_dialog.view_ids[slot]
}

// size_targets are the selected objects and groups on the selected slide.
size_targets :: proc(w: ^Window, out: []dagda.Action_Target) -> int {
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil { return 0 }
	n := 0
	for id in selected_objects(w) {
		if n >= len(out) { break }
		field, ok := box_snapshot(w, id)
		if !ok || field.slide != s.id || field.object.role == deck.ROLE_NOTES { continue }
		out[n] = deck.target_of(field)
		n += 1
	}
	return n
}

size_dialog_available :: proc(w: ^Window) -> bool {
	if w.file.prompt != .None || w.presenting || w.sorter.active || w.master_view.active || w.choosing != .None { return false }
	buf: [deck.MAX_LAYERS]dagda.Action_Target
	return size_targets(w, buf[:]) > 0
}

// size_format writes emu as inches, without trailing zeros.
size_format :: proc(buf: []u8, emu: i64) -> int {
	text := fmt.bprintf(buf, "%.2f", f64(emu) / EMU_PER_INCH)
	text = strings.trim_right(text, "0")
	text = strings.trim_right(text, ".")
	if text == "-0" { text = "0" }
	n := len(text)
	n += copy(buf[n:], "\"")
	return n
}

// size_parse reads a length: a number, optionally followed by in or ",
// cm, mm, pt or px. A plain number is inches.
size_parse :: proc(text: string) -> (emu: i64, ok: bool) {
	t := strings.trim_space(text)
	unit := f64(EMU_PER_INCH)
	for suffix in ([?]struct{s: string, emu: f64}{{"in", EMU_PER_INCH}, {"\"", EMU_PER_INCH}, {"cm", 360_000}, {"mm", 36_000}, {"pt", 12_700}, {"px", 9_525}}) {
		if strings.has_suffix(t, suffix.s) {
			t = strings.trim_space(t[:len(t) - len(suffix.s)])
			unit = suffix.emu
			break
		}
	}
	v, parsed := strconv.parse_f64(t)
	if !parsed || v != v { return 0, false }
	e := v * unit
	if e > f64(max(i32)) || e < f64(min(i32)) { return 0, false }
	return i64(e + (e >= 0 ? 0.5 : -0.5)), true
}

size_dialog_open :: proc(w: ^Window) -> bool {
	if !size_dialog_available(w) { return false }
	crop_commit(w)
	d := &w.size_dialog
	d.count = size_targets(w, d.targets[:])
	if d.count == 0 { return false }
	d.open, d.slide, d.invalid = true, w.selected, false
	d.edited = {}
	s := deck.slide_by_id(w.doc, w.selected)
	// Pictures keep their proportions unless asked not to.
	d.lock_aspect = true
	for t in d.targets[:d.count] {
		if _, sh, _ := deck.find_shape(w.doc, t.id); sh == nil || sh.kind != .Picture { d.lock_aspect = false }
	}
	// A field shows the selection's value when every object agrees.
	values: [4]i64
	same := [4]bool{true, true, true, true}
	for t, i in d.targets[:d.count] {
		r, _ := deck.object_rect(w.doc, s, t.id)
		v := [4]i64{i64(r.width), i64(r.height), i64(r.x), i64(r.y)}
		if i == 0 { values = v; d.first = r; continue }
		for k in 0 ..< 4 { if v[k] != values[k] { same[k] = false } }
	}
	for k in 0 ..< 4 {
		d.lens[k] = same[k] ? size_format(d.bufs[k][:], values[k]) : 0
	}
	return true
}

size_dialog_close :: proc(w: ^Window) -> bool {
	if !w.size_dialog.open { return false }
	w.size_dialog.open = false
	w.notes_toggle[SIZE_TOGGLE_LOCK] = {}
	return true
}

size_dialog_key :: proc(w: ^Window, key: sdlhost.Key, mods: sdlhost.Key_Mods) -> bool {
	if !w.size_dialog.open || mods != {} { return false }
	#partial switch key {
	case .Escape: return size_dialog_close(w)
	case .Enter: return size_dialog_apply(w)
	}
	return false
}

size_field_slot :: proc(w: ^Window, id: dagda.Object_Id) -> int {
	if !w.size_dialog.open || id == 0 { return -1 }
	for k in 0 ..< 4 { if id == size_id(w, SIZE_ID_FIELDS + k) { return k } }
	return -1
}

// size_dialog_commit takes the host's text for a field. With the aspect
// ratio locked and one size to show, typing one side shows the other.
size_dialog_commit :: proc(w: ^Window, id: dagda.Object_Id, text: string) -> (accepted, handled: bool) {
	k := size_field_slot(w, id)
	if k < 0 { return false, false }
	d := &w.size_dialog
	if len(text) > len(d.bufs[k]) { return false, true }
	d.lens[k] = copy(d.bufs[k][:], text)
	d.edited[k] = true
	d.invalid = false
	if k < 2 && d.lock_aspect && d.first.width > 0 && d.first.height > 0 {
		if v, ok := size_parse(text); ok && v > 0 {
			other := 1 - k
			r := deck.sized_rect(d.first, k == 0 ? {width = i32(v), set_width = true, lock_aspect = true} : {height = i32(v), set_height = true, lock_aspect = true})
			d.lens[other] = size_format(d.bufs[other][:], other == 0 ? i64(r.width) : i64(r.height))
			d.edited[other] = false
		}
	}
	return true, true
}

size_dialog_request :: proc(w: ^Window) -> (req: deck.Size_Request, ok: bool) {
	d := &w.size_dialog
	req.lock_aspect = d.lock_aspect
	for k in 0 ..< 4 {
		if !d.edited[k] { continue }
		v, parsed := size_parse(string(d.bufs[k][:d.lens[k]]))
		if !parsed { return {}, false }
		switch k {
		case 0: req.width, req.set_width = i32(v), true
		case 1: req.height, req.set_height = i32(v), true
		case 2: req.x, req.set_x = i32(v), true
		case 3: req.y, req.set_y = i32(v), true
		}
	}
	return req, true
}

size_dialog_apply :: proc(w: ^Window) -> bool {
	d := &w.size_dialog
	if !d.open { return false }
	req, ok := size_dialog_request(w)
	if !ok { d.invalid = true; return true }
	actor := action_actor(sdlhost.current_action_origin())
	res := deck.size_objects(w.doc, d.slide, d.targets[:d.count], req, actor)
	if res.err != .None {
		d.invalid = true
		return true
	}
	size_dialog_close(w)
	return true
}

size_dialog_action :: proc(w: ^Window, id: dagda.Object_Id) -> (changed, handled: bool) {
	d := &w.size_dialog
	if !d.open || id == 0 { return false, false }
	switch id {
	case size_id(w, SIZE_ID_LOCK):
		d.lock_aspect = !d.lock_aspect
		return true, true
	case size_id(w, SIZE_ID_APPLY):
		return size_dialog_apply(w), true
	case size_id(w, SIZE_ID_CANCEL):
		return size_dialog_close(w), true
	}
	return false, false
}

size_dialog_sync :: proc(w: ^Window) {
	if !w.size_dialog.open || w.presenting { return }
	slots := SIZE_FIELD_SLOTS_FROM_END
	for k in 0 ..< 4 { w.editable[len(w.editable) - slots[k]] = size_id(w, SIZE_ID_FIELDS + k) }
}

size_dialog_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	d := &w.size_dialog
	if !d.open { return 0 }
	if w.presenting || deck.slide_by_id(w.doc, d.slide) == nil {
		size_dialog_close(w)
		return 0
	}
	t := w.chrome.tokens
	bh := max(f32(28), w.chrome.button_h)
	fh := chrome_field_h(w)
	title_h := max(f32(32), chrome_line_h(w, w.chrome.control_px * 1.25) + 8)
	gap, pad := f32(10), f32(20)
	row_h := max(fh, bh)
	panel_h := 2 * pad + title_h + 12 + 4 * (row_h + gap) + (bh + gap) + 24 + bh + 8
	panel := dialog_bounds(w, 440, panel_h)
	dialog_surface(w, out, {id = size_id(w, SIZE_ID_PANEL), role = ROLE_SIZE_PANEL}, panel)
	n = 2
	x, y := panel.x + pad, panel.y + pad
	width := panel.width - 2 * pad
	dialog_element(out, &n, size_id(w, SIZE_ID_TITLE), "size.title", .Label, "Size and Position", {x, y, width, title_h})
	dialog_label(w, out[n - 1], w.chrome.control_px * 1.25)

	label_w := f32(190)
	names := SIZE_FIELD_NAMES
	roles := SIZE_FIELD_ROLES
	slots := SIZE_FIELD_SLOTS_FROM_END
	hints := [4]string{"Width", "Height", "From left", "From top"}
	row := y + title_h + 12
	for k in 0 ..< 4 {
		if k == 2 {
			lock := size_id(w, SIZE_ID_LOCK)
			dialog_element(out, &n, lock, ROLE_SIZE_LOCK, .Button, "Lock aspect ratio", {x + label_w, row, width - label_w, bh})
			dialog_button(w, out[n - 1], false)
			w.notes_toggle[SIZE_TOGGLE_LOCK] = {id = lock, state = d.lock_aspect ? .On : .Off}
			if c := &w.chrome; d.lock_aspect && c.button_styles_used > 0 && c.button_styles[c.button_styles_used - 1].id == lock {
				entry := &c.button_styles[c.button_styles_used - 1]
				entry.style.fill, entry.style.border, entry.style.hover = t.control_pressed, t.accent, t.control_pressed
			}
			row += bh + gap
		}
		text := k < 2 ? names[k] : (k == 2 ? "Horizontal position" : "Vertical position")
		dialog_element(out, &n, size_id(w, SIZE_ID_LABELS + k), "size.label", .Label, text, {x, row, label_w - gap, row_h})
		dialog_label(w, out[n - 1], w.chrome.control_px)
		id := size_id(w, SIZE_ID_FIELDS + k)
		dialog_element(out, &n, id, roles[k], .Label, string(d.bufs[k][:d.lens[k]]), {x + label_w, row, width - label_w, fh})
		chrome_add_a11y(w, {id = id, role = .Text_Field, name = names[k]})
		chrome_add_label_style(w, id, {box = .Box, color = t.text, font_size = w.chrome.control_px, align = .Left, valign = .Middle})
		ph := chrome_muted_text(w)
		from_end := slots[k]
		w.placeholders[len(w.placeholders) - from_end] = {id = id, text = hints[k], color = {ph.r, ph.g, ph.b, ph.a}}
		w.field_colors[len(w.field_colors) - from_end] = {
			id         = id,
			text       = {t.text.r, t.text.g, t.text.b, t.text.a},
			background = {t.control.r, t.control.g, t.control.b, t.control.a},
			border     = {t.border.r, t.border.g, t.border.b, t.border.a},
		}
		row += row_h + gap
	}
	note := d.invalid ? "Enter sizes and a position that keep the objects on the slide." : "Position is from the slide's top left corner."
	dialog_element(out, &n, size_id(w, SIZE_ID_NOTE), "size.note", .Label, note, {x, row, width, 24})
	dialog_label(w, out[n - 1], w.chrome.control_px * 0.9, muted = !d.invalid)

	btn_y := panel.y + panel.height - pad - bh
	apply_w, cancel_w := f32(100), f32(100)
	dialog_element(out, &n, size_id(w, SIZE_ID_APPLY), ROLE_SIZE_APPLY, .Button, "Apply", {x + width - apply_w - cancel_w - gap, btn_y, apply_w, bh})
	dialog_button(w, out[n - 1], true)
	dialog_element(out, &n, size_id(w, SIZE_ID_CANCEL), ROLE_SIZE_CANCEL, .Button, "Cancel", {x + width - cancel_w, btn_y, cancel_w, bh})
	dialog_button(w, out[n - 1], false)

	dialog_scope(w, out[:n], size_id(w, SIZE_ID_FIELDS))
	return n
}
