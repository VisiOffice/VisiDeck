package main

import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"
import exporter "../export"

// Insert > Header & Footer… opens a dialog for the selected slide's date,
// footer and slide number: the date updating by itself in one of five
// formats or fixed text, footer text, the slide number, and "Don't show on
// title slide". A small slide shows which of the three are on. Apply gives
// the selected slide these settings; Apply to All makes them every slide's;
// each is one undo step made as the person at the desk, and closes the
// dialog. Cancel or Escape closes it changing nothing. Insert > Date and
// Time… and Insert > Slide Number… open the same dialog at that item.

HF_ID_PANEL :: 0
HF_ID_TITLE :: 1
HF_ID_DATE :: 2
HF_ID_AUTO :: 3
HF_ID_FIXED :: 4
HF_ID_FORMAT :: 5 // one per Date_Format
HF_ID_DATE_TEXT :: HF_ID_FORMAT + len(deck.Date_Format)
HF_ID_NUMBER :: HF_ID_DATE_TEXT + 1
HF_ID_FOOTER :: HF_ID_NUMBER + 1
HF_ID_FOOTER_TEXT :: HF_ID_FOOTER + 1
HF_ID_NOT_ON_TITLE :: HF_ID_FOOTER_TEXT + 1
HF_ID_PREVIEW :: HF_ID_NOT_ON_TITLE + 1
HF_ID_PREVIEW_DATE :: HF_ID_PREVIEW + 1
HF_ID_PREVIEW_FOOTER :: HF_ID_PREVIEW_DATE + 1
HF_ID_PREVIEW_NUMBER :: HF_ID_PREVIEW_FOOTER + 1
HF_ID_APPLY :: HF_ID_PREVIEW_NUMBER + 1
HF_ID_APPLY_ALL :: HF_ID_APPLY + 1
HF_ID_CANCEL :: HF_ID_APPLY_ALL + 1
HEADER_FOOTER_VIEW_ID_COUNT :: HF_ID_CANCEL + 1

// Slots in w.notes_toggle, after Format Background's.
HF_TOGGLE_DATE :: 17
HF_TOGGLE_AUTO :: 18
HF_TOGGLE_FIXED :: 19
HF_TOGGLE_FORMAT :: 20 // one per Date_Format
HF_TOGGLE_NUMBER :: HF_TOGGLE_FORMAT + len(deck.Date_Format)
HF_TOGGLE_FOOTER :: HF_TOGGLE_NUMBER + 1
HF_TOGGLE_NOT_ON_TITLE :: HF_TOGGLE_FOOTER + 1
HF_TOGGLE_END :: HF_TOGGLE_NOT_ON_TITLE + 1

// The dialog's two text fields take these slots in w.editable,
// w.placeholders and w.field_colors, counted from the end.
HF_FIELD_SLOTS_FROM_END :: 5

ROLE_HEADER_FOOTER_MENU :: "insert.header_footer"
ROLE_DATE_TIME_MENU :: "insert.date_time"
ROLE_SLIDE_NUMBER_MENU :: "insert.slide_number"
ROLE_HF_PANEL :: "header_footer.panel"
ROLE_HF_DATE :: "header_footer.date"
ROLE_HF_AUTO :: "header_footer.date_auto"
ROLE_HF_FIXED :: "header_footer.date_fixed"
ROLE_HF_DATE_TEXT :: "header_footer.date_text"
ROLE_HF_NUMBER :: "header_footer.slide_number"
ROLE_HF_FOOTER :: "header_footer.footer"
ROLE_HF_FOOTER_TEXT :: "header_footer.footer_text"
ROLE_HF_NOT_ON_TITLE :: "header_footer.not_on_title"
ROLE_HF_PREVIEW :: "header_footer.preview"
ROLE_HF_APPLY :: "header_footer.apply"
ROLE_HF_APPLY_ALL :: "header_footer.apply_all"
ROLE_HF_CANCEL :: "header_footer.cancel"
HF_FORMAT_ROLES :: [deck.Date_Format]string{
	.ISO = "header_footer.format.iso", .Long = "header_footer.format.long", .Short_US = "header_footer.format.short_us",
	.Short_EU = "header_footer.format.short_eu", .Month_Year = "header_footer.format.month_year",
}
HF_PREVIEW_ROLES :: [3]string{"header_footer.preview.date", "header_footer.preview.footer", "header_footer.preview.number"}
HEADER_FOOTER_LABEL :: "Header & Footer…"
// A menu shows "&&" as "&"; a single '&' would mark the access key.
HEADER_FOOTER_MENU_TEXT :: "Header && Footer…"
DATE_TIME_LABEL :: "Date and Time…"
SLIDE_NUMBER_LABEL :: "Slide Number…"

Header_Footer_Focus :: enum { Date, Slide_Number }

Header_Footer_Dialog :: struct {
	// Insert > Header & Footer…, Date and Time… and Slide Number….
	commands:     [3]dagda.Object_Id,
	view_ids:     [HEADER_FOOTER_VIEW_ID_COUNT]dagda.Object_Id,
	open:         bool,
	slide:        deck.Slide_Id,
	focus:        Header_Footer_Focus,
	// The settings being edited; DATE_AUTO is kept apart so switching the
	// date off and on keeps the choice.
	flags:        u8,
	auto:         bool,
	format:       deck.Date_Format,
	date_buf:     [deck.MAX_FOOTER_BYTES]u8,
	date_len:     int,
	footer_buf:   [deck.MAX_FOOTER_BYTES]u8,
	footer_len:   int,
	// Each format's look today, for its button.
	format_texts: [len(deck.Date_Format)][32]u8,
	format_lens:  [len(deck.Date_Format)]int,
}

hf_id :: proc(w: ^Window, slot: int) -> dagda.Object_Id {
	return w.hf.view_ids[slot]
}

// command_menu_text is a command's label as its menu item shows it.
command_menu_text :: proc(w: ^Window, command: Command) -> string {
	return command == .Header_Footer ? HEADER_FOOTER_MENU_TEXT : command_label(w, command)
}

header_footer_available :: proc(w: ^Window) -> bool {
	return w.file.prompt == .None && w.choosing == .None && !w.presenting && !w.sorter.active && w.selected != 0 && deck.slide_by_id(w.doc, w.selected) != nil
}

header_footer_open :: proc(w: ^Window, focus := Header_Footer_Focus.Date) -> bool {
	if !header_footer_available(w) { return false }
	hf, _, err := deck.slide_header_footer(w.doc, w.selected)
	if err != .None { return false }
	d := &w.hf
	d.open, d.slide, d.focus = true, w.selected, focus
	d.flags = hf.flags & ~deck.FOOTER_DATE_AUTO
	// A date never set up updates by itself, as a new one does.
	d.auto = hf.flags & deck.FOOTER_DATE_AUTO != 0 || (hf.flags & deck.FOOTER_SHOW_DATE == 0 && len(hf.date_text) == 0)
	d.format = hf.date_format
	d.date_len = copy(d.date_buf[:], hf.date_text)
	d.footer_len = copy(d.footer_buf[:], hf.footer_text)
	today := exporter.local_today()
	for format in deck.Date_Format {
		d.format_lens[int(format)] = len(deck.format_date(d.format_texts[int(format)][:], today, format))
	}
	return true
}

header_footer_close :: proc(w: ^Window) -> bool {
	if !w.hf.open { return false }
	w.hf.open = false
	w.hf.slide = 0
	for &toggle in w.notes_toggle[HF_TOGGLE_DATE:HF_TOGGLE_END] { toggle = {} }
	return true
}

header_footer_key :: proc(w: ^Window, key: sdlhost.Key, mods: sdlhost.Key_Mods) -> bool {
	if !w.hf.open { return false }
	if key == .Escape && mods == {} { return header_footer_close(w) }
	return false
}

// header_footer_settings is what the dialog would apply. Its texts point
// into the dialog.
header_footer_settings :: proc(w: ^Window) -> deck.Header_Footer {
	d := &w.hf
	hf := deck.Header_Footer{flags = d.flags, date_format = d.format}
	if d.auto { hf.flags |= deck.FOOTER_DATE_AUTO }
	hf.date_text = d.date_buf[:d.date_len]
	hf.footer_text = d.footer_buf[:d.footer_len]
	return hf
}

// header_footer_field is the dialog's date or footer text field with this
// view ID, or nil.
header_footer_field :: proc(w: ^Window, id: dagda.Object_Id) -> (buf: []u8, length: ^int) {
	if !w.hf.open || id == 0 { return nil, nil }
	if id == hf_id(w, HF_ID_DATE_TEXT) { return w.hf.date_buf[:], &w.hf.date_len }
	if id == hf_id(w, HF_ID_FOOTER_TEXT) { return w.hf.footer_buf[:], &w.hf.footer_len }
	return nil, nil
}

// header_footer_commit takes the host's text for one of the dialog's fields.
// Typing a fixed date or footer turns that item on.
header_footer_commit :: proc(w: ^Window, id: dagda.Object_Id, text: string) -> (accepted, handled: bool) {
	buf, length := header_footer_field(w, id)
	if buf == nil { return false, false }
	if !deck.header_footer_text_ok(text) { return false, true }
	length^ = copy(buf, text)
	if id == hf_id(w, HF_ID_DATE_TEXT) {
		w.hf.flags |= deck.FOOTER_SHOW_DATE
		w.hf.auto = false
	} else {
		w.hf.flags |= deck.FOOTER_SHOW_FOOTER
	}
	return true, true
}

header_footer_action :: proc(w: ^Window, id: dagda.Object_Id) -> (changed: bool, handled: bool) {
	if !w.hf.open || id == 0 { return false, false }
	d := &w.hf
	if deck.slide_by_id(w.doc, d.slide) == nil {
		if id == hf_id(w, HF_ID_CANCEL) { return header_footer_close(w), true }
		return false, false
	}
	for format in deck.Date_Format {
		if id == hf_id(w, HF_ID_FORMAT + int(format)) {
			d.format, d.auto = format, true
			d.flags |= deck.FOOTER_SHOW_DATE
			return true, true
		}
	}
	actor := action_actor(sdlhost.current_action_origin())
	switch id {
	case hf_id(w, HF_ID_DATE):
		d.flags ~= deck.FOOTER_SHOW_DATE
		return true, true
	case hf_id(w, HF_ID_AUTO), hf_id(w, HF_ID_FIXED):
		d.auto = id == hf_id(w, HF_ID_AUTO)
		d.flags |= deck.FOOTER_SHOW_DATE
		return true, true
	case hf_id(w, HF_ID_NUMBER):
		d.flags ~= deck.FOOTER_SHOW_SLIDE_NUMBER
		return true, true
	case hf_id(w, HF_ID_FOOTER):
		d.flags ~= deck.FOOTER_SHOW_FOOTER
		return true, true
	case hf_id(w, HF_ID_NOT_ON_TITLE):
		d.flags ~= deck.FOOTER_DONT_SHOW_ON_TITLE
		return true, true
	case hf_id(w, HF_ID_APPLY), hf_id(w, HF_ID_APPLY_ALL):
		settings := header_footer_settings(w)
		res := id == hf_id(w, HF_ID_APPLY) ? deck.set_slide_header_footer(w.doc, d.slide, settings, actor) : deck.apply_header_footer_to_all(w.doc, d.slide, settings, actor)
		if res.err != .None {
			file_set_message(w, "Could not set the header and footer.")
			return false, true
		}
		header_footer_close(w)
		return true, true
	case hf_id(w, HF_ID_CANCEL):
		return header_footer_close(w), true
	}
	return false, false
}

// header_footer_sync puts the dialog's text fields in the window's
// editable, placeholder and colour tables while it is open.
header_footer_sync :: proc(w: ^Window) {
	if !w.hf.open || w.presenting { return }
	for i in 0 ..< 2 {
		w.editable[len(w.editable) - HF_FIELD_SLOTS_FROM_END + i] = hf_id(w, i == 0 ? HF_ID_DATE_TEXT : HF_ID_FOOTER_TEXT)
	}
}

// Emit the dialog when open. Does no work when closed.
header_footer_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	d := &w.hf
	if !d.open { return 0 }
	if w.presenting || deck.slide_by_id(w.doc, d.slide) == nil {
		header_footer_close(w)
		return 0
	}
	t := w.chrome.tokens
	bh := max(f32(28), w.chrome.button_h)
	fh := chrome_field_h(w)
	title_h := max(f32(32), chrome_line_h(w, w.chrome.control_px * 1.25) + 8)
	gap := f32(8)
	sub_gap := f32(4)
	sec_gap := f32(16)
	pad := f32(20)
	panel_h := max(f32(460), 2 * pad + title_h + 12 + (bh + gap) + (bh + sub_gap) + (2 * bh + sub_gap + gap) + (fh + sec_gap) + (bh + gap) + (fh + sec_gap) + bh + 20 + bh)
	panel := dialog_bounds(w, 640, panel_h)
	dialog_surface(w, out, {id = hf_id(w, HF_ID_PANEL), role = ROLE_HF_PANEL}, panel)
	n = 2
	x, y := panel.x + pad, panel.y + pad
	width := panel.width - 2 * pad
	left_w := width - 156

	dialog_element(out, &n, hf_id(w, HF_ID_TITLE), "header_footer.title", .Label, "Header and Footer", {x, y, width, title_h})
	dialog_label(w, out[n - 1], w.chrome.control_px * 1.25)

	toggle :: proc(w: ^Window, out: []dagda.Canvas_Element, n: ^int, slot, toggle_slot: int, role, text: string, on: bool, bounds: dagda.Rect) {
		id := hf_id(w, slot)
		dialog_element(out, n, id, role, .Button, text, bounds)
		dialog_button(w, out[n^ - 1], false)
		w.notes_toggle[toggle_slot] = {id = id, state = on ? .On : .Off}
		// A styled button draws no toggle bar, so one that is on is
		// pressed in, with an accent edge (or uses the selection surface on
		// Omarchy, matching Strata).
		if c := &w.chrome; on && c.button_styles_used > 0 && c.button_styles[c.button_styles_used - 1].id == id {
			t := c.tokens
			entry := &c.button_styles[c.button_styles_used - 1]
			if c.omarchy_look {
				entry.style.fill, entry.style.border, entry.style.hover, entry.style.text = t.selection, t.accent, t.selection, t.selection_text
			} else {
				entry.style.fill, entry.style.border, entry.style.hover = t.control_pressed, t.accent, t.control_pressed
			}
		}
	}
	field :: proc(w: ^Window, out: []dagda.Canvas_Element, n: ^int, slot, from_end: int, role, text, hint, name: string, bounds: dagda.Rect) {
		t := w.chrome.tokens
		id := hf_id(w, slot)
		dialog_element(out, n, id, role, .Label, text, bounds)
		chrome_add_a11y(w, {id = id, role = .Text_Field, name = name})
		chrome_add_label_style(w, id, {box = .Box, color = t.text, font_size = w.chrome.control_px, align = .Left, valign = .Middle})
		ph_col := chrome_muted_text(w)
		w.placeholders[len(w.placeholders) - from_end] = {id = id, text = hint, color = {ph_col.r, ph_col.g, ph_col.b, ph_col.a}}
		w.field_colors[len(w.field_colors) - from_end] = {
			id         = id,
			text       = {t.text.r, t.text.g, t.text.b, t.text.a},
			background = {t.control.r, t.control.g, t.control.b, t.control.a},
			border     = {t.border.r, t.border.g, t.border.b, t.border.a},
		}
	}

	row := y + title_h + 12
	preview_y := row
	toggle(w, out, &n, HF_ID_DATE, HF_TOGGLE_DATE, ROLE_HF_DATE, "Date and time", d.flags & deck.FOOTER_SHOW_DATE != 0, {x, row, 200, bh})
	row += bh + gap
	toggle(w, out, &n, HF_ID_AUTO, HF_TOGGLE_AUTO, ROLE_HF_AUTO, "Update automatically", d.auto, {x + 24, row, 200, bh})
	row += bh + sub_gap
	// The formats, as today's date in each, three to a row.
	roles := HF_FORMAT_ROLES
	fw := (left_w - 24 - 2 * sub_gap) / 3
	for format in deck.Date_Format {
		i := int(format)
		text := string(d.format_texts[i][:d.format_lens[i]])
		at := dagda.Rect{x + 24 + f32(i % 3) * (fw + sub_gap), row + f32(i / 3) * (bh + sub_gap), fw, bh}
		toggle(w, out, &n, HF_ID_FORMAT + i, HF_TOGGLE_FORMAT + i, roles[format], text, d.auto && d.format == format, at)
	}
	row += 2 * bh + sub_gap + gap
	fixed_btn_y := row + (fh - bh) * 0.5
	toggle(w, out, &n, HF_ID_FIXED, HF_TOGGLE_FIXED, ROLE_HF_FIXED, "Fixed", !d.auto, {x + 24, fixed_btn_y, 90, bh})
	field(w, out, &n, HF_ID_DATE_TEXT, HF_FIELD_SLOTS_FROM_END, ROLE_HF_DATE_TEXT, string(d.date_buf[:d.date_len]), "Date text", "Fixed date", {x + 24 + 90 + gap, row, left_w - 24 - 90 - gap, fh})
	row += fh + sec_gap
	toggle(w, out, &n, HF_ID_NUMBER, HF_TOGGLE_NUMBER, ROLE_HF_NUMBER, "Slide number", d.flags & deck.FOOTER_SHOW_SLIDE_NUMBER != 0, {x, row, 200, bh})
	row += bh + gap
	footer_btn_y := row + (fh - bh) * 0.5
	toggle(w, out, &n, HF_ID_FOOTER, HF_TOGGLE_FOOTER, ROLE_HF_FOOTER, "Footer", d.flags & deck.FOOTER_SHOW_FOOTER != 0, {x, footer_btn_y, 90, bh})
	field(w, out, &n, HF_ID_FOOTER_TEXT, HF_FIELD_SLOTS_FROM_END - 1, ROLE_HF_FOOTER_TEXT, string(d.footer_buf[:d.footer_len]), "Footer text", "Footer text", {x + 90 + gap, row, left_w - 90 - gap, fh})
	row += fh + sec_gap
	toggle(w, out, &n, HF_ID_NOT_ON_TITLE, HF_TOGGLE_NOT_ON_TITLE, ROLE_HF_NOT_ON_TITLE, "Don't show on title slide", d.flags & deck.FOOTER_DONT_SHOW_ON_TITLE != 0, {x, row, 260, bh})

	// The preview: a small slide with the three places, filled when on.
	pw := f32(128)
	across, down := slide_ratio(w.doc)
	preview := dagda.Rect{x + width - pw, preview_y, pw, pw * down / across}
	pid := hf_id(w, HF_ID_PREVIEW)
	dialog_element(out, &n, pid, ROLE_HF_PREVIEW, .Rectangle, "", preview)
	chrome_add_graphic(w, {id = pid, fill = t.surface, stroke = t.border_strong, stroke_width = 1, corner_radius = 2})
	on := [3]bool{d.flags & deck.FOOTER_SHOW_DATE != 0, d.flags & deck.FOOTER_SHOW_FOOTER != 0, d.flags & deck.FOOTER_SHOW_SLIDE_NUMBER != 0}
	rects := [3]deck.Box_Rect{deck.DEFAULT_DATE_RECT, deck.DEFAULT_FOOTER_RECT, deck.DEFAULT_SLIDE_NUMBER_RECT}
	if m, l := deck.slide_master_layout(w.doc, deck.slide_by_id(w.doc, d.slide)); m != nil {
		for kind, i in ([3]deck.Placeholder_Type{.Date, .Footer, .Slide_Number}) { rects[i] = deck.layout_placeholder_rect(m, l, kind, 0) }
	}
	preview_roles := HF_PREVIEW_ROLES
	for i in 0 ..< 3 {
		id := hf_id(w, HF_ID_PREVIEW_DATE + i)
		dialog_element(out, &n, id, preview_roles[i], .Rectangle, "", deck.slide_bounds(rects[i], preview, deck.slide_size_of(w.doc)))
		chrome_add_graphic(w, on[i] ? {id = id, fill = t.accent, corner_radius = 1} : {id = id, fill = {}, stroke = t.border, stroke_width = 1, corner_radius = 1})
	}

	btn_y := panel.y + panel.height - 20 - bh
	all_w, apply_w, cancel_w := f32(130), f32(100), f32(100)
	dialog_element(out, &n, hf_id(w, HF_ID_APPLY_ALL), ROLE_HF_APPLY_ALL, .Button, "Apply to All", {x + width - all_w - apply_w - cancel_w - 2 * gap, btn_y, all_w, bh})
	dialog_button(w, out[n - 1], true)
	dialog_element(out, &n, hf_id(w, HF_ID_APPLY), ROLE_HF_APPLY, .Button, "Apply", {x + width - apply_w - cancel_w - gap, btn_y, apply_w, bh})
	dialog_button(w, out[n - 1], false)
	dialog_element(out, &n, hf_id(w, HF_ID_CANCEL), ROLE_HF_CANCEL, .Button, "Cancel", {x + width - cancel_w, btn_y, cancel_w, bh})
	dialog_button(w, out[n - 1], false)

	dialog_scope(w, out[:n], hf_id(w, d.focus == .Slide_Number ? HF_ID_NUMBER : HF_ID_DATE))
	return n
}
