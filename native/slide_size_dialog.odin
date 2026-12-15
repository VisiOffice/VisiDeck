package main

import "core:fmt"
import "core:os"
import "core:strings"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Design > Slide Size > Custom Size… opens a small dialog for any slide
// size the engine takes: a width and a height in inches or centimetres,
// six presets (Widescreen 16:9, Standard 4:3, 16:10, A4 and Letter
// landscape, Square), and Landscape and Portrait, which swap the two
// sides. It opens showing the deck's size; OK gives the deck the size
// entered with the same adaptation as the two presets on the menu
// (deck.set_slide_size), as one undo step. A size outside 1 to 56 inches
// is refused with a message saying so; Cancel or Escape changes nothing.
//
// The unit is the one last chosen in this window, else the locale's:
// inches where the territory measures in inches (US, Liberia, Myanmar) or
// none is set, centimetres anywhere else. A plain number is in the chosen
// unit; in, ", cm, mm and pt are understood too. Values keep their exact
// EMU until typed over, so a preset shown in centimetres and applied is
// the preset exactly.

SSD_ID_PANEL :: 0
SSD_ID_TITLE :: 1
SSD_ID_PRESETS :: 2 // one per Slide_Size_Dialog_Preset
SSD_ID_WIDTH_LABEL :: SSD_ID_PRESETS + len(Slide_Size_Dialog_Preset)
SSD_ID_WIDTH :: SSD_ID_WIDTH_LABEL + 1
SSD_ID_HEIGHT_LABEL :: SSD_ID_WIDTH + 1
SSD_ID_HEIGHT :: SSD_ID_HEIGHT_LABEL + 1
SSD_ID_UNIT_LABEL :: SSD_ID_HEIGHT + 1
SSD_ID_INCHES :: SSD_ID_UNIT_LABEL + 1
SSD_ID_CM :: SSD_ID_INCHES + 1
SSD_ID_ORIENT_LABEL :: SSD_ID_CM + 1
SSD_ID_LANDSCAPE :: SSD_ID_ORIENT_LABEL + 1
SSD_ID_PORTRAIT :: SSD_ID_LANDSCAPE + 1
SSD_ID_NOTE :: SSD_ID_PORTRAIT + 1
SSD_ID_OK :: SSD_ID_NOTE + 1
SSD_ID_CANCEL :: SSD_ID_OK + 1
SLIDE_SIZE_DIALOG_VIEW_ID_COUNT :: SSD_ID_CANCEL + 1

// The two fields take Header & Footer's slots in w.editable,
// w.placeholders and w.field_colors, as Size and Position does: no two of
// these modal dialogs are open at once.
SSD_FIELD_SLOTS_FROM_END :: [2]int{HF_FIELD_SLOTS_FROM_END, HF_FIELD_SLOTS_FROM_END - 1}
// Its toggles take Header & Footer's slots in w.notes_toggle.
SSD_TOGGLE_PRESETS :: HF_TOGGLE_DATE
SSD_TOGGLE_INCHES :: SSD_TOGGLE_PRESETS + len(Slide_Size_Dialog_Preset)
SSD_TOGGLE_CM :: SSD_TOGGLE_INCHES + 1
SSD_TOGGLE_LANDSCAPE :: SSD_TOGGLE_CM + 1
SSD_TOGGLE_PORTRAIT :: SSD_TOGGLE_LANDSCAPE + 1
SSD_TOGGLE_END :: SSD_TOGGLE_PORTRAIT + 1
#assert(SSD_TOGGLE_END <= HF_TOGGLE_END)

ROLE_SLIDE_SIZE_CUSTOM :: "design.slide_size_custom"
ROLE_SSD_PANEL :: "slide_size.panel"
ROLE_SSD_WIDTH :: "slide_size.width"
ROLE_SSD_HEIGHT :: "slide_size.height"
ROLE_SSD_INCHES :: "slide_size.inches"
ROLE_SSD_CM :: "slide_size.cm"
ROLE_SSD_LANDSCAPE :: "slide_size.landscape"
ROLE_SSD_PORTRAIT :: "slide_size.portrait"
ROLE_SSD_NOTE :: "slide_size.note"
ROLE_SSD_OK :: "slide_size.ok"
ROLE_SSD_CANCEL :: "slide_size.cancel"

Slide_Size_Unit :: enum u8 {
	Unset,
	Inches,
	Centimetres,
}

Slide_Size_Dialog_Preset :: enum u8 {
	Wide,
	Standard,
	Sixteen_Ten,
	A4,
	Letter,
	Square,
}

Slide_Size_Dialog_Preset_Info :: struct {
	label, role: string,
	size:        [2]i32, // EMU, landscape
}

SLIDE_SIZE_DIALOG_PRESETS :: [Slide_Size_Dialog_Preset]Slide_Size_Dialog_Preset_Info {
	.Wide        = {"Widescreen (16:9)", "slide_size.preset_16_9", {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU}}, // 13.333 × 7.5 in
	.Standard    = {"Standard (4:3)", "slide_size.preset_4_3", {deck.SLIDE_4_3_WIDTH_EMU, deck.SLIDE_4_3_HEIGHT_EMU}}, // 10 × 7.5 in
	.Sixteen_Ten = {"16:10", "slide_size.preset_16_10", {9_144_000, 5_715_000}},                    // 10 × 6.25 in
	.A4          = {"A4 Landscape", "slide_size.preset_a4", {10_692_000, 7_560_000}},             // 297 × 210 mm
	.Letter      = {"Letter Landscape", "slide_size.preset_letter", {10_058_400, 7_772_400}},     // 11 × 8.5 in
	.Square      = {"Square", "slide_size.preset_square", {6_858_000, 6_858_000}},                // 7.5 × 7.5 in
}

// Why OK was refused, shown in the note.
Slide_Size_Problem :: enum u8 {
	None,
	Not_A_Number,
	Out_Of_Range,
	Failed,
}

Slide_Size_Dialog :: struct {
	view_ids: [SLIDE_SIZE_DIALOG_VIEW_ID_COUNT]dagda.Object_Id,
	open:     bool,
	unit:     Slide_Size_Unit, // Unset until first opened
	// Width and height in EMU, exact while not typed over.
	emu:      [2]i64,
	bufs:     [2][32]u8,
	lens:     [2]int,
	edited:   [2]bool,
	problem:  Slide_Size_Problem,
}

ssd_id :: proc(w: ^Window, slot: int) -> dagda.Object_Id {
	return w.slide_size_dialog.view_ids[slot]
}

// slide_size_locale_unit is the unit the locale measures in: LC_ALL, then
// LC_MEASUREMENT, then LANG.
slide_size_locale_unit :: proc() -> Slide_Size_Unit {
	for name in ([?]string{"LC_ALL", "LC_MEASUREMENT", "LANG"}) {
		value, set := os.lookup_env(name, context.temp_allocator)
		if !set || value == "" { continue }
		return slide_size_unit_for_locale(value)
	}
	return .Inches
}

// slide_size_unit_for_locale reads a locale name such as en_GB.UTF-8: its
// territory measures in inches or centimetres. No territory means inches.
slide_size_unit_for_locale :: proc(locale: string) -> Slide_Size_Unit {
	l := locale
	if i := strings.index_any(l, ".@"); i >= 0 { l = l[:i] }
	under := strings.index_byte(l, '_')
	if under < 0 { return .Inches }
	switch l[under + 1:] {
	case "US", "LR", "MM", "": return .Inches
	}
	return .Centimetres
}

slide_size_unit_emu :: proc(unit: Slide_Size_Unit) -> f64 {
	return unit == .Centimetres ? 360_000 : f64(EMU_PER_INCH)
}

slide_size_unit_name :: proc(unit: Slide_Size_Unit) -> string {
	return unit == .Centimetres ? "cm" : "in"
}

// slide_size_format writes emu in unit to three decimals, without
// trailing zeros or a unit: 13.333, 33.867, 7.5.
slide_size_format :: proc(buf: []u8, emu: i64, unit: Slide_Size_Unit) -> int {
	text := fmt.bprintf(buf, "%.3f", f64(emu) / slide_size_unit_emu(unit))
	if strings.contains_rune(text, '.') {
		text = strings.trim_right(text, "0")
		text = strings.trim_right(text, ".")
	}
	return len(text)
}

// slide_size_parse reads a length: a plain number is in unit; one with a
// unit of its own (in, ", cm, mm, pt) is read as size_parse reads it.
slide_size_parse :: proc(text: string, unit: Slide_Size_Unit) -> (emu: i64, ok: bool) {
	t := strings.trim_space(text)
	if t == "" { return 0, false }
	last := t[len(t) - 1]
	if last >= '0' && last <= '9' || last == '.' {
		buf: [48]u8
		if len(t) + 3 > len(buf) { return 0, false }
		return size_parse(fmt.bprintf(buf[:], "%s %s", t, slide_size_unit_name(unit)))
	}
	return size_parse(t)
}

slide_size_dialog_available :: proc(w: ^Window) -> bool {
	return slide_size_command_available(w, .Slide_Size_Custom) && !dialog_open(w)
}

@(private = "file")
ssd_show :: proc(d: ^Slide_Size_Dialog, size: [2]i64) {
	d.emu = size
	for k in 0 ..< 2 {
		d.lens[k] = slide_size_format(d.bufs[k][:], size[k], d.unit)
		d.edited[k] = false
	}
}

slide_size_dialog_open :: proc(w: ^Window) -> bool {
	if !slide_size_dialog_available(w) { return false }
	crop_commit(w)
	d := &w.slide_size_dialog
	if d.unit == .Unset { d.unit = slide_size_locale_unit() }
	sw, sh := deck.slide_dimensions(w.doc)
	ssd_show(d, {i64(sw), i64(sh)})
	d.open, d.problem = true, .None
	return true
}

slide_size_dialog_close :: proc(w: ^Window) -> bool {
	if !w.slide_size_dialog.open { return false }
	w.slide_size_dialog.open = false
	for &toggle in w.notes_toggle[SSD_TOGGLE_PRESETS:SSD_TOGGLE_END] { toggle = {} }
	return true
}

// slide_size_dialog_values is the width and height as entered, in EMU.
slide_size_dialog_values :: proc(d: ^Slide_Size_Dialog) -> (size: [2]i64, ok: bool) {
	size = d.emu
	for k in 0 ..< 2 {
		if !d.edited[k] { continue }
		size[k] = slide_size_parse(string(d.bufs[k][:d.lens[k]]), d.unit) or_return
	}
	return size, true
}

// slide_size_dialog_check is the entered size if the engine takes it, or
// why not.
slide_size_dialog_check :: proc(d: ^Slide_Size_Dialog) -> (size: [2]i32, problem: Slide_Size_Problem) {
	v, ok := slide_size_dialog_values(d)
	if !ok { return {}, .Not_A_Number }
	lo, hi := i64(deck.MIN_SLIDE_DIM_EMU), i64(deck.MAX_SLIDE_DIM_EMU)
	if v[0] < lo || v[0] > hi || v[1] < lo || v[1] > hi { return {}, .Out_Of_Range }
	return {i32(v[0]), i32(v[1])}, .None
}

slide_size_dialog_apply :: proc(w: ^Window) -> bool {
	d := &w.slide_size_dialog
	if !d.open { return false }
	size, problem := slide_size_dialog_check(d)
	if problem != .None {
		d.problem = problem
		return true
	}
	actor := action_actor(sdlhost.current_action_origin())
	if res := deck.set_slide_size(w.doc, size.x, size.y, actor); res.err != .None {
		d.problem = .Failed
		return true
	}
	slide_size_dialog_close(w)
	return true
}

slide_size_dialog_key :: proc(w: ^Window, key: sdlhost.Key, mods: sdlhost.Key_Mods) -> bool {
	if !w.slide_size_dialog.open || mods != {} { return false }
	#partial switch key {
	case .Escape: return slide_size_dialog_close(w)
	case .Enter: return slide_size_dialog_apply(w)
	}
	return false
}

slide_size_field_slot :: proc(w: ^Window, id: dagda.Object_Id) -> int {
	if !w.slide_size_dialog.open || id == 0 { return -1 }
	if id == ssd_id(w, SSD_ID_WIDTH) { return 0 }
	if id == ssd_id(w, SSD_ID_HEIGHT) { return 1 }
	return -1
}

slide_size_dialog_commit :: proc(w: ^Window, id: dagda.Object_Id, text: string) -> (accepted, handled: bool) {
	k := slide_size_field_slot(w, id)
	if k < 0 { return false, false }
	d := &w.slide_size_dialog
	if len(text) > len(d.bufs[k]) { return false, true }
	if text == string(d.bufs[k][:d.lens[k]]) { return true, true }
	d.lens[k] = copy(d.bufs[k][:], text)
	d.edited[k] = true
	d.problem = .None
	return true, true
}

// slide_size_dialog_set_unit shows both values in unit, keeping them.
slide_size_dialog_set_unit :: proc(w: ^Window, unit: Slide_Size_Unit) -> bool {
	d := &w.slide_size_dialog
	if d.unit == unit { return false }
	size, ok := slide_size_dialog_values(d)
	d.unit = unit
	if !ok {
		// Keep what was typed; it is read in the new unit.
		return true
	}
	ssd_show(d, size)
	return true
}

// slide_size_dialog_orient turns the size to landscape or portrait.
slide_size_dialog_orient :: proc(w: ^Window, portrait: bool) -> bool {
	d := &w.slide_size_dialog
	size, ok := slide_size_dialog_values(d)
	if !ok {
		d.problem = .Not_A_Number
		return true
	}
	if (size[1] > size[0]) == portrait || size[0] == size[1] { return false }
	ssd_show(d, {size[1], size[0]})
	d.problem = .None
	return true
}

slide_size_dialog_preset :: proc(w: ^Window, p: Slide_Size_Dialog_Preset) -> bool {
	d := &w.slide_size_dialog
	presets := SLIDE_SIZE_DIALOG_PRESETS
	ssd_show(d, {i64(presets[p].size.x), i64(presets[p].size.y)})
	d.problem = .None
	return true
}

slide_size_dialog_action :: proc(w: ^Window, id: dagda.Object_Id) -> (changed, handled: bool) {
	d := &w.slide_size_dialog
	if !d.open || id == 0 { return false, false }
	for p in Slide_Size_Dialog_Preset {
		if id == ssd_id(w, SSD_ID_PRESETS + int(p)) { return slide_size_dialog_preset(w, p), true }
	}
	switch id {
	case ssd_id(w, SSD_ID_INCHES): return slide_size_dialog_set_unit(w, .Inches), true
	case ssd_id(w, SSD_ID_CM): return slide_size_dialog_set_unit(w, .Centimetres), true
	case ssd_id(w, SSD_ID_LANDSCAPE): return slide_size_dialog_orient(w, false), true
	case ssd_id(w, SSD_ID_PORTRAIT): return slide_size_dialog_orient(w, true), true
	case ssd_id(w, SSD_ID_OK): return slide_size_dialog_apply(w), true
	case ssd_id(w, SSD_ID_CANCEL): return slide_size_dialog_close(w), true
	}
	return false, false
}

slide_size_dialog_sync :: proc(w: ^Window) {
	if !w.slide_size_dialog.open || w.presenting { return }
	slots := SSD_FIELD_SLOTS_FROM_END
	w.editable[len(w.editable) - slots[0]] = ssd_id(w, SSD_ID_WIDTH)
	w.editable[len(w.editable) - slots[1]] = ssd_id(w, SSD_ID_HEIGHT)
}

// slide_size_dialog_note is the line under the fields: the deck's size,
// or why OK was refused.
@(private = "file")
ssd_note_buf: [160]u8

slide_size_dialog_note :: proc(w: ^Window) -> string {
	d := &w.slide_size_dialog
	unit := slide_size_unit_name(d.unit)
	lo, hi: [16]u8
	min_text := lo[:slide_size_format(lo[:], i64(deck.MIN_SLIDE_DIM_EMU), d.unit)]
	max_text := hi[:slide_size_format(hi[:], i64(deck.MAX_SLIDE_DIM_EMU), d.unit)]
	switch d.problem {
	case .Not_A_Number:
		return fmt.bprintf(ssd_note_buf[:], "Enter the width and height as numbers, in %s.", unit == "in" ? "inches" : "centimetres")
	case .Out_Of_Range:
		return fmt.bprintf(ssd_note_buf[:], "Width and height must each be between %s and %s %s.", string(min_text), string(max_text), unit)
	case .Failed:
		return "The slide size could not be changed."
	case .None:
	}
	sw, sh := deck.slide_dimensions(w.doc)
	a, b: [16]u8
	wt := a[:slide_size_format(a[:], i64(sw), d.unit)]
	ht := b[:slide_size_format(b[:], i64(sh), d.unit)]
	shape := ""
	switch deck.slide_size_preset(w.doc) {
	case .Wide: shape = " (16:9)"
	case .Standard: shape = " (4:3)"
	case .Custom:
	}
	return fmt.bprintf(ssd_note_buf[:], "Current size: %s × %s %s%s", string(wt), string(ht), unit, shape)
}

slide_size_dialog_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	d := &w.slide_size_dialog
	if !d.open { return 0 }
	if w.presenting {
		slide_size_dialog_close(w)
		return 0
	}
	t := w.chrome.tokens
	bh := max(f32(28), w.chrome.button_h)
	fh := chrome_field_h(w)
	title_h := max(f32(32), chrome_line_h(w, w.chrome.control_px * 1.25) + 8)
	gap, pad := f32(10), f32(20)
	row_h := max(fh, bh)
	note_h := max(f32(24), chrome_line_h(w, w.chrome.control_px * 0.9) + 4)
	panel_h := 2 * pad + title_h + 12 + 2 * (bh + gap) + 8 + 4 * (row_h + gap) + note_h + gap + bh
	panel := dialog_bounds(w, 560, panel_h)
	dialog_surface(w, out, {id = ssd_id(w, SSD_ID_PANEL), role = ROLE_SSD_PANEL}, panel)
	n = 2
	x, y := panel.x + pad, panel.y + pad
	width := panel.width - 2 * pad

	dialog_element(out, &n, ssd_id(w, SSD_ID_TITLE), "slide_size.title", .Label, "Slide Size", {x, y, width, title_h})
	dialog_label(w, out[n - 1], w.chrome.control_px * 1.25)

	toggle :: proc(w: ^Window, out: []dagda.Canvas_Element, n: ^int, slot, toggle_slot: int, role, text: string, on: bool, bounds: dagda.Rect) {
		id := ssd_id(w, slot)
		dialog_element(out, n, id, role, .Button, text, bounds)
		dialog_button(w, out[n^ - 1], false)
		w.notes_toggle[toggle_slot] = {id = id, state = on ? .On : .Off}
		// Pressed in with an accent edge while on, as Header & Footer's are.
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

	// Presets, three to a row; the one the values match (either way round)
	// is on.
	values, values_ok := slide_size_dialog_values(d)
	presets := SLIDE_SIZE_DIALOG_PRESETS
	row := y + title_h + 12
	col_w := (width - 2 * gap) / 3
	for p in Slide_Size_Dialog_Preset {
		i := int(p)
		size := [2]i64{i64(presets[p].size.x), i64(presets[p].size.y)}
		on := values_ok && (values == size || values == [2]i64{size[1], size[0]})
		toggle(w, out, &n, SSD_ID_PRESETS + i, SSD_TOGGLE_PRESETS + i, presets[p].role, presets[p].label, on,
			{x + f32(i % 3) * (col_w + gap), row + f32(i / 3) * (bh + gap), col_w, bh})
	}
	row += 2 * (bh + gap) + 8

	label_w := f32(150)
	field_names := d.unit == .Centimetres ? [2]string{"Width (centimetres)", "Height (centimetres)"} : [2]string{"Width (inches)", "Height (inches)"}
	labels := [2]string{"Width", "Height"}
	roles := [2]string{ROLE_SSD_WIDTH, ROLE_SSD_HEIGHT}
	label_slots := [2]int{SSD_ID_WIDTH_LABEL, SSD_ID_HEIGHT_LABEL}
	field_slots := [2]int{SSD_ID_WIDTH, SSD_ID_HEIGHT}
	from_end := SSD_FIELD_SLOTS_FROM_END
	field_w := min(f32(180), width - label_w)
	for k in 0 ..< 2 {
		dialog_element(out, &n, ssd_id(w, label_slots[k]), "slide_size.label", .Label, labels[k], {x, row, label_w - gap, row_h})
		dialog_label(w, out[n - 1], w.chrome.control_px)
		id := ssd_id(w, field_slots[k])
		dialog_element(out, &n, id, roles[k], .Label, string(d.bufs[k][:d.lens[k]]), {x + label_w, row, field_w, fh})
		chrome_add_a11y(w, {id = id, role = .Text_Field, name = field_names[k]})
		chrome_field_label(w, id)
		ph := chrome_muted_text(w)
		slot := from_end[k]
		w.placeholders[len(w.placeholders) - slot] = {id = id, text = slide_size_unit_name(d.unit), color = {ph.r, ph.g, ph.b, ph.a}}
		w.field_colors[len(w.field_colors) - slot] = {
			id         = id,
			text       = {t.text.r, t.text.g, t.text.b, t.text.a},
			background = {t.control.r, t.control.g, t.control.b, t.control.a},
			border     = {t.border.r, t.border.g, t.border.b, t.border.a},
		}
		row += row_h + gap
	}

	pair_w := (width - label_w - gap) / 2
	dialog_element(out, &n, ssd_id(w, SSD_ID_UNIT_LABEL), "slide_size.label", .Label, "Units", {x, row, label_w - gap, row_h})
	dialog_label(w, out[n - 1], w.chrome.control_px)
	toggle(w, out, &n, SSD_ID_INCHES, SSD_TOGGLE_INCHES, ROLE_SSD_INCHES, "Inches", d.unit != .Centimetres, {x + label_w, row, pair_w, bh})
	toggle(w, out, &n, SSD_ID_CM, SSD_TOGGLE_CM, ROLE_SSD_CM, "Centimetres", d.unit == .Centimetres, {x + label_w + pair_w + gap, row, pair_w, bh})
	row += row_h + gap

	dialog_element(out, &n, ssd_id(w, SSD_ID_ORIENT_LABEL), "slide_size.label", .Label, "Orientation", {x, row, label_w - gap, row_h})
	dialog_label(w, out[n - 1], w.chrome.control_px)
	landscape := values_ok && values[0] > values[1]
	portrait := values_ok && values[1] > values[0]
	toggle(w, out, &n, SSD_ID_LANDSCAPE, SSD_TOGGLE_LANDSCAPE, ROLE_SSD_LANDSCAPE, "Landscape", landscape, {x + label_w, row, pair_w, bh})
	toggle(w, out, &n, SSD_ID_PORTRAIT, SSD_TOGGLE_PORTRAIT, ROLE_SSD_PORTRAIT, "Portrait", portrait, {x + label_w + pair_w + gap, row, pair_w, bh})
	row += row_h + gap

	dialog_element(out, &n, ssd_id(w, SSD_ID_NOTE), ROLE_SSD_NOTE, .Label, slide_size_dialog_note(w), {x, row, width, note_h})
	dialog_label(w, out[n - 1], w.chrome.control_px * 0.9, muted = d.problem == .None)

	btn_y := panel.y + panel.height - pad - bh
	ok_w, cancel_w := f32(100), f32(100)
	dialog_element(out, &n, ssd_id(w, SSD_ID_OK), ROLE_SSD_OK, .Button, "OK", {x + width - ok_w - cancel_w - gap, btn_y, ok_w, bh})
	dialog_button(w, out[n - 1], true)
	dialog_element(out, &n, ssd_id(w, SSD_ID_CANCEL), ROLE_SSD_CANCEL, .Button, "Cancel", {x + width - cancel_w, btn_y, cancel_w, bh})
	dialog_button(w, out[n - 1], false)

	dialog_scope(w, out[:n], ssd_id(w, SSD_ID_WIDTH))
	return n
}
