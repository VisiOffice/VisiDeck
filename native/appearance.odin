package main

import "core:fmt"
import "core:math"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

Appearance :: enum {Family, Size, Text, Fill, Outline, Default}
APPEARANCE_NAMES := [6]string{"Font Family", "Point Size", "Text Colour", "Shape Fill", "Shape Outline", "Default Font"}
APPEARANCE_SHORT := [6]string{"Font", "Size", "Colour", "Fill", "Outline", "Default Font"}
FAMILIES :: [?]string{"Liberation Sans", "Liberation Serif", "Liberation Mono", "DejaVu Sans", "DejaVu Serif", "Noto Sans"}
SIZES :: [?]string{"8", "9", "10", "11", "12", "14", "16", "18", "20", "22", "24", "28", "32", "36", "40", "44", "48", "54", "60", "72", "96"}
OPTION_CAP :: 1 + len(FAMILIES) + deck.MAX_FAMILIES
APPEARANCE_CONTROL_IDS :: 7 + 3 * OPTION_CAP + 3 * 9
TOOLBAR_LAYOUT_DROPDOWN_SLOT :: 3

Appearance_View :: struct {
	menu_ids:       [Appearance]dagda.Object_Id,
	ids:            [APPEARANCE_CONTROL_IDS]dagda.Object_Id,
	panel:          Maybe(Appearance),
	dropdowns:      [4]dagda.Dropdown,
	options:        [4][OPTION_CAP]dagda.Dropdown_Option,
	pickers:        [4]dagda.Color_Picker, // text, fill, outline; FB_PICKER
	swatches:       [3][9]dagda.Color_Swatch,
	value_text:     [32]u8,
	pending_family: Maybe(string),
	preview:        struct {
		id:         dagda.Object_Id,
		property:   Appearance,
		start, end: int,
		color:      dagda.Color,
	},
}

appearance_kind :: proc(command: Command) -> Appearance {
	if command == .Default_Font { return .Default }
	return Appearance(int(command) - int(Command.Font_Family))
}

appearance_selection :: proc(w: ^Window) -> (f: ^deck.Field, lo, hi: int) {
	if w.box.multi.count > 1 && w.box.selected != 0 && sdlhost.current_action_origin() != .Driver {
		for id in selected_objects(w) { if _, field := deck.field_by_id(w.doc, id); field != nil { return field, 0, len(field.text) } }
	}
	f, lo, hi = format_selection(w)
	if w.box.selected != 0 && (f == nil || f.info.id != w.box.selected) {
		// A selected rectangle or ellipse is a shape until its text is open.
		if w.shape_text.editing == w.box.selected { _, f = deck.text_field_by_id(w.doc, w.box.selected) } else { _, f = deck.field_by_id(w.doc, w.box.selected) }
		if f == nil { return nil, 0, 0 }
		return f, 0, len(f.text)
	}
	return
}

appearance_available_for :: proc(w: ^Window, id: dagda.Object_Id, k: Appearance) -> bool {
	if w.master_view.active { return w.file.prompt == .None && !w.presenting && master_view_appearance_available(w, k) }
	if w.file.prompt != .None || w.sorter.active || w.presenting { return false }
	if k == .Default { return true }
	if k == .Fill || k == .Outline {
		_, sh, _ := deck.find_shape(w.doc, id)
		return sh != nil && sh.kind != .Picture && (k == .Outline || sh.kind != .Line)
	}
	f, _, _ := appearance_selection(w)
	return f != nil
}

appearance_available :: proc(w: ^Window, k: Appearance) -> bool {
	return appearance_available_for(w, w.box.selected, k)
}

appearance_swatch_palette :: proc(theme: deck.Theme, k: Appearance) -> (colors: [9]dagda.Color, names: [9]string, count: int) {
	p := deck.palette(theme)
	colors = {p.title, p.body, p.accent, p.outline, p.line, p.background, {0, 0, 0, 255}, {255, 255, 255, 255}, {}}
	names = {"Theme title", "Theme body", "Accent", "Accent outline", "Line", "Background", "Black", "White", k == .Fill ? "No Fill" : "No Outline"}
	count = k == .Text ? 8 : 9
	return
}

appearance_apply_shape_color :: proc(w: ^Window, id: dagda.Object_Id, k: Appearance, color: dagda.Color, actor: deck.Actor) -> (changed: bool, ok: bool) {
	if !appearance_available_for(w, id, k) { return false, false }
	_, sh, pos := deck.find_shape(w.doc, id)
	if sh == nil { return false, false }
	next := sh^
	if k == .Fill {
		next.fill = deck.color_from_rgba(color)
	} else {
		next.outline = deck.color_from_rgba(color)
		if color.a != 0 && next.outline_width == 0 { next.outline_width = default_shape(sh.kind, w.doc.theme).outline_width }
	}
	res := deck.modify_shape(w.doc, {sh.id, sh.revision}, next, pos, actor)
	return res.changed, res.err == .None
}

appearance_value :: proc(w: ^Window, k: Appearance) -> (value: deck.Character, mixed: bool) {
	f, lo, hi := appearance_selection(w)
	if f == nil { return }
	if w.box.multi.count > 1 && (k == .Text || k == .Size || k == .Family) {
		seen := false
		for id in selected_objects(w) {
			_, field := deck.text_field_by_id(w.doc, id)
			if field == nil { continue }
			for at := 0; at < len(field.text); {
				c, next := deck.character_segment(field.format, at, len(field.text))
				if seen && (k == .Size && c.size != value.size || k == .Text && c.ink != value.ink || k == .Family && c.family != value.family) { return value, true }
				value, seen, at = c, true, next
			}
		}
		return
	}
	if lo == hi { return w.format.typing.? or_else deck.character_at(f.format, max(0, lo - 1)), false }
	value = deck.character_at(f.format, lo)
	for at := lo; at < hi; {
		c, next := deck.character_segment(f.format, at, hi)
		if k == .Family && c.family != value.family || k == .Size && c.size != value.size || k == .Text && c.ink != value.ink { return value, true }
		at = next
	}
	return
}

appearance_font_names :: proc(w: ^Window, out: []string) -> (n: int) {
	add :: proc(out: []string, n: ^int, name: string) {
		if n^ >= len(out) { return }
		for existing in out[:n^] { if existing == name { return } }
		out[n^] = name
		n^ += 1
	}
	add(out, &n, "Default")
	for name in FAMILIES { add(out, &n, name) }
	for i in 0 ..< w.doc.fonts.count { add(out, &n, deck.font_name(&w.doc.fonts, i + 1)) }
	return
}

appearance_current_text_family :: proc(w: ^Window) -> (value: string, mixed: bool) {
	c: deck.Character
	c, mixed = appearance_value(w, .Family)
	value = "Default"
	if c.family != 0 { value = deck.font_name(&w.doc.fonts, c.family) }
	if w.format.typing != nil {
		value = w.appearance.pending_family.? or_else value
		if value == "" { value = "Default" }
	}
	return
}

appearance_current_text_size :: proc(w: ^Window, buf: []u8) -> (value: string, mixed: bool) {
	c: deck.Character
	c, mixed = appearance_value(w, .Size)
	value = "Default"
	if c.size != 0 {
		value = c.size % 100 == 0 ? fmt.bprintf(buf, "%d", c.size / 100) : fmt.bprintf(buf, "%.2f", f32(c.size) / 100)
	}
	return
}

appearance_current_text_color :: proc(w: ^Window) -> (color: dagda.Color, mixed: bool) {
	c: deck.Character
	c, mixed = appearance_value(w, .Text)
	p := deck.palette(w.doc.theme)
	base := p.body
	if f, _, _ := appearance_selection(w); f != nil && f.info.role == deck.ROLE_TITLE { base = p.title }
	color = deck.ink_color(c.ink, base)
	return
}

appearance_apply_text_family :: proc(w: ^Window, name: string, actor: deck.Actor) -> bool {
	f, lo, hi := format_selection(w)
	if f == nil { return false }
	if lo == hi {
		w.appearance.pending_family = name
		w.format.typing = caret_character(w, f, lo)
		return true
	}
	return deck.edit_family(w.doc, {f.info.id, f.revision}, lo, hi, name, actor).changed
}

appearance_apply_text_size :: proc(w: ^Window, name: string, actor: deck.Actor) -> bool {
	f, lo, hi := format_selection(w)
	if f == nil { return false }
	size, _ := deck.parse_points(name)
	if lo == hi {
		c := caret_character(w, f, lo)
		c.size = size
		w.format.typing = c
		return true
	}
	return deck.edit_format(w.doc, {f.info.id, f.revision}, {start = lo, end = hi, property = .Size, value = {size = size}}, actor).changed
}

appearance_apply_text_color :: proc(w: ^Window, color: dagda.Color, actor: deck.Actor) -> bool {
	f, lo, hi := format_selection(w)
	if f == nil { return false }
	ink := deck.ink_value(color)
	if lo == hi {
		c := caret_character(w, f, lo)
		c.ink = ink
		w.format.typing = c
		return true
	}
	return deck.edit_format(w.doc, {f.info.id, f.revision}, {start = lo, end = hi, property = .Ink, value = {ink = ink}}, actor).changed
}

appearance_options :: proc(w: ^Window, k: Appearance, slot: int, current: string, mixed: bool) {
	a := &w.appearance
	opts := &a.options[slot]
	n := 0
	add :: proc(opts: ^[OPTION_CAP]dagda.Dropdown_Option, n: ^int, ids: []dagda.Object_Id, text: string) {
		for o in opts[:n^] { if o.text == text { return } }
		opts[n^] = {info = {id = ids[n^], role = "appearance.option"}, text = text}
		n^ += 1
	}
	ids := a.ids[7 + slot * OPTION_CAP:][:OPTION_CAP]
	if k == .Size {
		add(opts, &n, ids, "Default")
		for text in SIZES { add(opts, &n, ids, text) }
	} else {
		names: [OPTION_CAP]string
		count := appearance_font_names(w, names[:])
		for name in names[:count] { add(opts, &n, ids, name) }
	}
	selected: Maybe(dagda.Object_Id)
	if !mixed { for o in opts[:n] { if o.text == current { selected = o.info.id; break } } }
	a.dropdowns[slot] = {id = a.ids[int(k)], kind = .List, options = opts[:n], selected = selected, disabled = !appearance_available(w, k)}
}

// Configure slot 3 of w.appearance.dropdowns as the toolbar's Add-Slide layout picker.
appearance_layout_dropdown_sync :: proc(w: ^Window) {
	a := &w.appearance
	layout_choices_sync(w)
	count := w.slide_layout.count
	opts := &a.options[TOOLBAR_LAYOUT_DROPDOWN_SLOT]
	s := deck.slide_by_id(w.doc, w.selected)
	selected: Maybe(dagda.Object_Id)
	for i in 0 ..< count {
		id := w.chrome.layout_option_ids[i]
		opts[i] = {info = {id = id, role = ROLE_TOOLBAR_LAYOUT_OPTION}, text = w.slide_layout.items[i].text}
		if s != nil && s.layout_id == w.slide_layout.layouts[i] {
			selected = id
		}
	}
	a.dropdowns[TOOLBAR_LAYOUT_DROPDOWN_SLOT] = {
		id       = w.chrome.layout_btn_id,
		kind     = .List,
		options  = opts[:count],
		selected = selected,
		disabled = !command_available(w, .Add_Slide),
	}
}

// Bind a single appearance dropdown or colour picker and return its toolbar
// button metadata. Called from toolbar layout and the inline panel.
appearance_prepare_control :: proc(w: ^Window, k: Appearance, compact := false) -> (id: dagda.Object_Id, role: string, text: string, available: bool) {
	a := &w.appearance
	p := deck.palette(w.doc.theme)
	c, mixed := appearance_value(w, k)
	id = a.ids[int(k)]
	available = appearance_available(w, k)
	roles := [6]string{"toolbar.font_family", "toolbar.point_size", "toolbar.text_color", "toolbar.fill", "toolbar.outline", "design.font_chooser"}
	role = roles[k]
	w.tooltips[len(TOOLBAR_COMMANDS) + int(k)] = {id = id, text = APPEARANCE_NAMES[k], command = a.menu_ids[k]}
	label := compact ? APPEARANCE_SHORT[k] : APPEARANCE_SHORT[k]
	switch k {
	case .Family, .Size, .Default:
		slot := k == .Default ? 2 : int(k)
		value := "Default"
		if k == .Size {
			if c.size != 0 {
				value = fmt.bprintf(a.value_text[:], "%.2f", f32(c.size) / 100)
				if c.size % 100 == 0 {
					value = fmt.bprintf(a.value_text[:], "%d", c.size / 100)
				}
			}
		} else {
			fid := k == .Default ? w.doc.fonts.default_family : c.family
			if fid != 0 { value = deck.font_name(&w.doc.fonts, fid) }
			if k == .Family && w.format.typing != nil {
				value = a.pending_family.? or_else value
				if value == "" { value = "Default" }
			}
		}
		appearance_options(w, k, slot, value, mixed)
		if value != "Default" { label = value }
	case .Text, .Fill, .Outline:
		slot := int(k) - int(Appearance.Text)
		colors, names, count := appearance_swatch_palette(w.doc.theme, k)
		for color, i in colors[:count] {
			a.swatches[slot][i] = {info = {id = a.ids[7 + 3 * OPTION_CAP + slot * 9 + i], role = "appearance.swatch"}, name = names[i], color = color}
		}
		value: Maybe(dagda.Color)
		if k == .Text && !mixed {
			base := p.body
			if f, _, _ := appearance_selection(w); f != nil && f.info.role == deck.ROLE_TITLE { base = p.title }
			value = deck.ink_color(c.ink, base)
		} else if owner, sh, _ := deck.find_shape(w.doc, w.box.selected); sh != nil && k != .Text {
			value = deck.resolve_color(w.doc, owner, k == .Fill ? sh.fill : sh.outline)
		}
		a.pickers[slot] = {id = id, kind = .Full, swatches = a.swatches[slot][:count], value = value, alpha = k != .Text, disabled = !available}
	}
	if mixed { label = "Mixed" }
	text = label
	return
}

// Inline appearance chooser shown when a Design/Format menu command opens a
// dedicated panel (e.g. Design > Default Font).
appearance_panel_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	a := &w.appearance
	panel, open := a.panel.?
	if !open || w.presenting || w.sorter.active || w.file.prompt != .None {
		return 0
	}
	bar := toolbar_body_rect(w)
	if bar.height <= 0 {
		bar = {0, MENU_BAR_HEIGHT, w.viewport.width, w.chrome.toolbar_row_h}
	}
	t := w.chrome.tokens
	chrome_add_graphic(w, {id = w.chrome.toolbar_bg_id, fill = t.surface})
	out[n] = {info = {id = w.chrome.toolbar_bg_id}, kind = .Rectangle, bounds = bar}
	n += 1
	chrome_add_graphic(w, {id = w.chrome.toolbar_border_id, fill = t.border})
	out[n] = {info = {id = w.chrome.toolbar_border_id}, kind = .Rectangle, bounds = {bar.x, bar.y + bar.height - 1, bar.width, 1}}
	n += 1

	id, role, label, avail := appearance_prepare_control(w, panel)
	bh := max(w.chrome.button_h, f32(28))
	y := bar.y + (bar.height - bh) * 0.5
	w_ctrl := max(f32(160), math.ceil(chrome_measure_text(w, label, w.chrome.control_px)) + 40)
	done_w := max(f32(64), math.ceil(chrome_measure_text(w, "Done", w.chrome.control_px)) + 24)
	x := bar.x + 12
	out[n] = {info = {id = id, role = role}, kind = .Button, text = label, bounds = {x, y, min(w_ctrl, max(64, bar.width - done_w - 32)), bh}, disabled = !avail}
	chrome_add_button_style(w, id, chrome_dropdown_button_style(w))
	n += 1
	done_x := x + out[n - 1].bounds.width + 8
	out[n] = {info = {id = a.ids[6], role = "appearance.done"}, kind = .Button, text = "Done", bounds = {done_x, y, done_w, bh}}
	chrome_add_button_style(w, a.ids[6], chrome_ghost_button_style(w))
	n += 1
	return n
}

appearance_dropdown :: proc(data: rawptr, choice: sdlhost.Dropdown_Choice) -> sdlhost.Dropdown_Result {
	w := (^Window)(data)
	a := &w.appearance
	for dropdown, slot in a.dropdowns {
		if dropdown.kind == .None || dropdown.id != choice.dropdown_id || dropdown.disabled { continue }
		if sdlhost.current_action_origin() == .Local {
			w.keyboard.canvas_active = false
		}
		actor := action_actor(sdlhost.current_action_origin())
		if slot == TOOLBAR_LAYOUT_DROPDOWN_SLOT {
			for o, i in dropdown.options {
				if o.info.id != choice.option_id { continue }
				added, err := add_slide_with_layout_choice(w, i, actor)
				if err != .None { return .Refused }
				if sdlhost.current_action_origin() == .Local {
					w.selected = added.slide
				}
				return .Accepted
			}
			return .Refused
		}
		k := slot == 2 ? Appearance.Default : Appearance(slot)
		for o in dropdown.options {
			if o.info.id != choice.option_id { continue }
			name := o.text == "Default" ? "" : o.text
			if k == .Default { if deck.set_default_font(w.doc, name, actor).err != .None { return .Refused }; return .Accepted }
			if w.master_view.active {
				ok := k == .Family ? master_view_apply_family(w, name, actor) : master_view_apply_size(w, name, actor)
				return ok ? .Accepted : .Refused
			}
			f, lo, hi := appearance_selection(w)
			if f == nil { return .Refused }
			target := dagda.Action_Target{f.info.id, f.revision}
			c := caret_character(w, f, lo)
			if k == .Family {
				if actor == PERSON && w.box.multi.count > 1 {
					prior := w.doc.fonts
					family, ok := deck.intern_font(&w.doc.fonts, name)
					if !ok { return .Refused }
					result := deck.group_format(w.doc, w.selected, selected_objects(w), {property = .Family, value = {family = family}}, actor)
					if !result.changed { w.doc.fonts = prior }
					if result.err != .None { return .Refused }
				} else if lo == hi { a.pending_family = name; w.format.typing = c }
				else if deck.edit_family(w.doc, target, lo, hi, name, actor).err != .None { return .Refused }
			} else {
				size, _ := deck.parse_points(name)
				if actor == PERSON && w.box.multi.count > 1 {
					if deck.group_format(w.doc, w.selected, selected_objects(w), {property = .Size, value = {size = size}}, actor).err != .None { return .Refused }
				} else if lo == hi { c.size = size; w.format.typing = c }
				else if deck.edit_format(w.doc, target, {start = lo, end = hi, property = .Size, value = {size = size}}, actor).err != .None { return .Refused }
			}
			return .Accepted
		}
	}
	return .Refused
}

caret_character :: proc(w: ^Window, f: ^deck.Field, at: int) -> deck.Character {
	return w.format.typing.? or_else deck.character_at(f.format, max(0, at - 1))
}

appearance_color :: proc(data: rawptr, event: sdlhost.Color_Event) -> sdlhost.Color_Result {
	w := (^Window)(data)
	w.appearance.preview = {}
	if result, handled := format_background_color(w, event); handled { return result }
	if event.kind == .Cancel { return .Accepted }
	color, ok := event.color.?
	if !ok { return event.kind == .Preview ? .Accepted : .Refused }
	actor := action_actor(sdlhost.current_action_origin())
	if sdlhost.current_action_origin() == .Local {
		w.keyboard.canvas_active = false
	}
	for picker, i in w.appearance.pickers[:FB_PICKER] {
		if picker.kind == .None || picker.disabled || picker.id != event.picker_id { continue }
		if w.master_view.active {
			if event.kind == .Preview { return .Accepted }
			return master_view_apply_color(w, Appearance(int(Appearance.Text) + i), color, actor) ? .Accepted : .Refused
		}
		if event.kind == .Preview {
			id := w.box.selected
			lo, hi := 0, 0
			if i == 0 {
				f: ^deck.Field
				f, lo, hi = appearance_selection(w)
				if f == nil { return .Accepted }
				id = f.info.id
			}
			w.appearance.preview = {id, Appearance(int(Appearance.Text) + i), lo, hi, color}
			return .Accepted
		}
		if i == 0 {
			f, lo, hi := appearance_selection(w)
			if f == nil { return .Refused }
			ink := deck.ink_value(color)
			if actor == PERSON && w.box.multi.count > 1 {
				if deck.group_format(w.doc, w.selected, selected_objects(w), {property = .Ink, value = {ink = ink}}, actor).err != .None { return .Refused }
			} else if lo == hi { c := caret_character(w, f, lo); c.ink = ink; w.format.typing = c }
			else if deck.edit_format(w.doc, {f.info.id, f.revision}, {start = lo, end = hi, property = .Ink, value = {ink = ink}}, actor).err != .None { return .Refused }
		} else {
			if _, ok := appearance_apply_shape_color(w, w.box.selected, i == 1 ? .Fill : .Outline, color, actor); !ok { return .Refused }
		}
		return .Accepted
	}
	return .Refused
}

step_font_size :: proc(w: ^Window, grow: bool, actor: deck.Actor) -> bool {
	f, lo, hi := appearance_selection(w)
	if f == nil { return false }
	s := deck.slide_by_id(w.doc, w.selected)
	box := deck.text_box(s, f.info.id)
	_, shape, _ := deck.find_shape(w.doc, f.info.id)
	step := grow ? 2 : -2
	if box != nil && lo == hi && len(f.format.runs) == 0 && w.format.typing == nil {
		return deck.set_box_size(w.doc, {f.info.id, f.revision}, clamp(int(deck.box_points(box))+step, 1, 400), actor).changed
	}
	if shape != nil && lo == hi && len(f.format.runs) == 0 && w.format.typing == nil {
		return deck.set_shape_text_size(w.doc, {f.info.id, f.revision}, clamp(int(deck.shape_text_points(shape))+step, 1, 400), actor).changed
	}
	c := lo == hi ? caret_character(w, f, lo) : deck.character_at(f.format, lo)
	size := int(c.size)
	if size == 0 {
		size = box != nil ? int(box.default_size != 0 ? box.default_size : 2200) : shape != nil ? int(deck.shape_text_points(shape)) * 100 : f == deck.title_field(s) ? 3600 : f == &s.notes ? 1200 : 2200
	}
	c.size = u16(clamp(size+step*100, 100, 40000))
	if actor == PERSON && w.box.multi.count > 1 { return deck.group_format(w.doc, w.selected, selected_objects(w), {property = .Size, value = c}, actor).changed }
	if lo == hi {
		w.format.typing = c
		return true
	}
	return deck.edit_format(w.doc, {f.info.id, f.revision}, {start=lo, end=hi, property=.Size, value=c}, actor).changed
}
