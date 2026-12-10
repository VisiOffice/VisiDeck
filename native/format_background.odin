package main

import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Design > Format Background… (also on the slide's context menu) opens a
// dialog for the selected slide's background: a theme colour or any colour
// from More Colours…, a picture that fills or fits the slide, Hide
// Background Graphics, Reset Background (follow the layout again) and
// Apply to All. Each change is one undo step, made as the person at the
// desk, and the slide behind the dialog shows it at once.

FB_ID_PANEL :: 0
FB_ID_TITLE :: 1
FB_ID_COLOR_LABEL :: 2
FB_ID_SWATCH :: 3 // one per FB_ROLES
FB_ID_MORE :: FB_ID_SWATCH + len(FB_ROLES)
FB_ID_PICTURE_LABEL :: FB_ID_MORE + 1
FB_ID_PICTURE :: FB_ID_PICTURE_LABEL + 1
FB_ID_FILL :: FB_ID_PICTURE + 1
FB_ID_FIT :: FB_ID_FILL + 1
FB_ID_HIDE :: FB_ID_FIT + 1
FB_ID_RESET :: FB_ID_HIDE + 1
FB_ID_APPLY_ALL :: FB_ID_RESET + 1
FB_ID_CLOSE :: FB_ID_APPLY_ALL + 1
FB_ID_PICKER_SWATCH :: FB_ID_CLOSE + 1 // one per FB_ROLES, in More Colours…
FORMAT_BACKGROUND_VIEW_ID_COUNT :: FB_ID_PICKER_SWATCH + len(FB_ROLES)

// Slots in w.notes_toggle and w.appearance.pickers.
FB_TOGGLE_FILL :: 14
FB_TOGGLE_FIT :: 15
FB_TOGGLE_HIDE :: 16
FB_PICKER :: 3

FB_ROLES :: [?]deck.Color_Role{.Bg1, .Tx1, .Bg2, .Tx2, .Accent1, .Accent2, .Accent3, .Accent4, .Accent5, .Accent6}
FB_ROLE_NAMES :: [?]string{"Background 1", "Text 1", "Background 2", "Text 2", "Accent 1", "Accent 2", "Accent 3", "Accent 4", "Accent 5", "Accent 6"}
FB_SWATCH_ROLES :: [?]string{
	"background.swatch.bg1", "background.swatch.tx1", "background.swatch.bg2", "background.swatch.tx2",
	"background.swatch.accent1", "background.swatch.accent2", "background.swatch.accent3",
	"background.swatch.accent4", "background.swatch.accent5", "background.swatch.accent6",
}

ROLE_FORMAT_BACKGROUND :: "design.format_background"
ROLE_BACKGROUND_PANEL :: "background.panel"
ROLE_BACKGROUND_MORE :: "background.more_colors"
ROLE_BACKGROUND_PICTURE_BUTTON :: "background.picture"
ROLE_BACKGROUND_FILL :: "background.fill"
ROLE_BACKGROUND_FIT :: "background.fit"
ROLE_BACKGROUND_HIDE :: "background.hide_graphics"
ROLE_BACKGROUND_RESET :: "background.reset"
ROLE_BACKGROUND_APPLY_ALL :: "background.apply_all"
ROLE_BACKGROUND_CLOSE :: "background.close"
FORMAT_BACKGROUND_LABEL :: "Format Background…"
HIDE_BACKGROUND_GRAPHICS_LABEL :: "Hide Background Graphics"

Format_Background_State :: struct {
	// Design > Format Background…'s menu item.
	command:  dagda.Object_Id,
	view_ids: [FORMAT_BACKGROUND_VIEW_ID_COUNT]dagda.Object_Id,
	open:     bool,
	slide:    deck.Slide_Id,
	// How the next picture is placed, until the slide has one.
	fit:      deck.Background_Fit,
	swatches: [len(FB_ROLES)]dagda.Color_Swatch,
}

fb_id :: proc(w: ^Window, slot: int) -> dagda.Object_Id {
	return w.format_bg.view_ids[slot]
}

format_background_available :: proc(w: ^Window) -> bool {
	return w.file.prompt == .None && w.choosing == .None && !w.presenting && w.selected != 0 && deck.slide_by_id(w.doc, w.selected) != nil
}

format_background_open :: proc(w: ^Window) -> bool {
	if !format_background_available(w) { return false }
	w.format_bg.open = true
	w.format_bg.slide = w.selected
	s := deck.slide_by_id(w.doc, w.selected)
	w.format_bg.fit = s.background.kind == .Picture ? s.background.fit : .Fill
	return true
}

format_background_close :: proc(w: ^Window) -> bool {
	if !w.format_bg.open { return false }
	w.format_bg.open = false
	w.format_bg.slide = 0
	w.notes_toggle[FB_TOGGLE_FILL] = {}
	w.notes_toggle[FB_TOGGLE_FIT] = {}
	w.notes_toggle[FB_TOGGLE_HIDE] = {}
	w.appearance.pickers[FB_PICKER] = {}
	return true
}

format_background_key :: proc(w: ^Window, key: sdlhost.Key, mods: sdlhost.Key_Mods) -> bool {
	if !w.format_bg.open { return false }
	if key == .Escape && mods == {} { return format_background_close(w) }
	return false
}

// format_background_slide is the slide the open dialog formats, or nil
// when the dialog is closed or that slide has gone.
format_background_slide :: proc(w: ^Window) -> ^deck.Slide {
	if !w.format_bg.open { return nil }
	return deck.slide_by_id(w.doc, w.format_bg.slide)
}

format_background_set :: proc(w: ^Window, bg: deck.Background, actor: deck.Actor, picture: []u8 = nil) -> bool {
	s := format_background_slide(w)
	if s == nil { return false }
	res := deck.set_slide_background(w.doc, s.id, bg, actor, picture)
	#partial switch res.err {
	case .None:
	case .Picture_Too_Large:
		w.shapes.picture_too_large = true
		w.shapes.picture_error_revision = w.doc.revision
		file_set_message(w, "")
	case .Invalid_Position:
		file_set_message(w, picture != nil ? "That file is not a PNG or JPEG picture." : "Could not set the background.")
	case:
		file_set_message(w, "Could not set the background.")
	}
	return res.changed
}

// The chooser's answer for Picture…: the picture becomes the slide's
// background with the dialog's Fill or Fit.
format_background_picture_chosen :: proc(w: ^Window, path: string) {
	if format_background_slide(w) == nil { return }
	bytes, ok := read_picture_file(w, path)
	if !ok { return }
	defer delete(bytes)
	_ = format_background_set(w, deck.picture_background({}, w.format_bg.fit), PERSON, bytes)
}

format_background_action :: proc(w: ^Window, id: dagda.Object_Id) -> (changed: bool, handled: bool) {
	if !w.format_bg.open || id == 0 { return false, false }
	actor := action_actor(sdlhost.current_action_origin())
	s := format_background_slide(w)
	if s == nil {
		if id == fb_id(w, FB_ID_CLOSE) { return format_background_close(w), true }
		return false, false
	}
	for role, i in FB_ROLES {
		if id == fb_id(w, FB_ID_SWATCH + i) {
			return format_background_set(w, deck.solid_background(deck.color_scheme(role)), actor), true
		}
	}
	switch id {
	case fb_id(w, FB_ID_PICTURE):
		return window_choose_file(w, .Background_Picture), true
	case fb_id(w, FB_ID_FILL), fb_id(w, FB_ID_FIT):
		fit: deck.Background_Fit = id == fb_id(w, FB_ID_FIT) ? .Fit : .Fill
		w.format_bg.fit = fit
		if s.background.kind == .Picture && s.background.fit != fit {
			bg := s.background
			bg.fit = fit
			format_background_set(w, bg, actor)
		}
		return true, true
	case fb_id(w, FB_ID_HIDE):
		return deck.set_hide_background_graphics(w.doc, s.id, s.show_master_shapes, actor).changed, true
	case fb_id(w, FB_ID_RESET):
		return format_background_set(w, {kind = .Inherit}, actor), true
	case fb_id(w, FB_ID_APPLY_ALL):
		return deck.apply_background_to_all(w.doc, s.id, actor).changed, true
	case fb_id(w, FB_ID_CLOSE):
		return format_background_close(w), true
	}
	return false, false
}

// format_background_color takes More Colours…'s choice. A theme swatch
// keeps its theme role, so the background follows a later theme change.
format_background_color :: proc(w: ^Window, event: sdlhost.Color_Event) -> (result: sdlhost.Color_Result, handled: bool) {
	if !w.format_bg.open || event.picker_id != fb_id(w, FB_ID_MORE) { return .Refused, false }
	if event.kind != .Commit { return .Accepted, true }
	color, ok := event.color.?
	if !ok { return .Refused, true }
	bg := deck.solid_background(deck.color_from_rgba({color.r, color.g, color.b, 255}))
	if swatch, chosen := event.swatch_id.?; chosen {
		for role, i in FB_ROLES {
			if swatch == fb_id(w, FB_ID_PICKER_SWATCH + i) { bg = deck.solid_background(deck.color_scheme(role)) }
		}
	}
	actor := action_actor(sdlhost.current_action_origin())
	if format_background_slide(w) == nil { return .Refused, true }
	_ = format_background_set(w, bg, actor)
	return .Accepted, true
}

// Emit the dialog when open. Does no work when closed.
format_background_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	s := format_background_slide(w)
	if s == nil || w.presenting {
		if w.format_bg.open && s == nil { format_background_close(w) }
		return 0
	}
	t := w.chrome.tokens
	bh := max(f32(30), w.chrome.button_h)
	title_h := max(f32(32), chrome_line_h(w, w.chrome.control_px * 1.25) + 8)
	sec_h := max(f32(22), chrome_line_h(w, w.chrome.small_px) + 6)
	gap := f32(8)
	pad := f32(20)
	panel_h := max(f32(316), 2 * pad + title_h + 8 + sec_h + 4 + bh + 14 + sec_h + 4 + bh + 16 + bh + 20 + bh)
	panel := dialog_bounds(w, 560, panel_h)
	dialog_surface(w, out, {id = fb_id(w, FB_ID_PANEL), role = ROLE_BACKGROUND_PANEL}, panel)
	n = 2
	x, y := panel.x + pad, panel.y + pad
	width := panel.width - 2 * pad

	dialog_element(out, &n, fb_id(w, FB_ID_TITLE), "background.title", .Label, "Format Background", {x, y, width, title_h})
	dialog_label(w, out[n - 1], w.chrome.control_px * 1.25)

	row := y + title_h + 8
	dialog_element(out, &n, fb_id(w, FB_ID_COLOR_LABEL), "background.color_label", .Label, "Solid colour", {x, row, width, sec_h})
	dialog_label(w, out[n - 1], w.chrome.small_px, muted = true)
	row += sec_h + 4
	resolved := deck.resolve_background(w.doc, s)
	sw := f32(36)
	names := FB_ROLE_NAMES
	roles := FB_SWATCH_ROLES
	for role, i in FB_ROLES {
		id := fb_id(w, FB_ID_SWATCH + i)
		color := deck.resolve_color(w.doc, s, deck.color_scheme(role))
		current := s.background.kind == .Solid && s.background.color == deck.color_scheme(role)
		dialog_element(out, &n, id, roles[i], .Button, "", {x + f32(i) * (sw + 6), row, sw, bh})
		chrome_add_button_style(w, id, {fill = color, hover = color, pressed = color, border = current ? t.accent : t.border, corner_radius = 4})
		chrome_add_a11y(w, {id = id, role = .Button, name = names[i]})
		w.format_bg.swatches[i] = {info = {id = fb_id(w, FB_ID_PICKER_SWATCH + i), role = "background.picker_swatch"}, name = names[i], color = color}
	}
	more_x := x + f32(len(FB_ROLES)) * (sw + 6) + 4
	more_id := fb_id(w, FB_ID_MORE)
	dialog_element(out, &n, more_id, ROLE_BACKGROUND_MORE, .Button, "More Colours…", {more_x, row, x + width - more_x, bh})
	dialog_button(w, out[n - 1], false)
	w.appearance.pickers[FB_PICKER] = {id = more_id, kind = .Full, swatches = w.format_bg.swatches[:], value = resolved.color}

	row += bh + 14
	dialog_element(out, &n, fb_id(w, FB_ID_PICTURE_LABEL), "background.picture_label", .Label, "Picture", {x, row, width, sec_h})
	dialog_label(w, out[n - 1], w.chrome.small_px, muted = true)
	py := row + sec_h + 4
	dialog_element(out, &n, fb_id(w, FB_ID_PICTURE), ROLE_BACKGROUND_PICTURE_BUTTON, .Button, "Picture…", {x, py, 120, bh})
	out[n - 1].disabled = w.choose == nil || w.choosing != .None
	dialog_button(w, out[n - 1], false)
	fit := s.background.kind == .Picture ? s.background.fit : w.format_bg.fit
	for mode, i in ([2]deck.Background_Fit{.Fill, .Fit}) {
		id := fb_id(w, FB_ID_FILL + i)
		dialog_element(out, &n, id, i == 0 ? ROLE_BACKGROUND_FILL : ROLE_BACKGROUND_FIT, .Button, i == 0 ? "Fill" : "Fit", {x + 128 + f32(i) * (88 + gap), py, 88, bh})
		dialog_button(w, out[n - 1], false)
		w.notes_toggle[FB_TOGGLE_FILL + i] = {id = id, state = fit == mode ? .On : .Off}
	}

	hide_id := fb_id(w, FB_ID_HIDE)
	dialog_element(out, &n, hide_id, ROLE_BACKGROUND_HIDE, .Button, HIDE_BACKGROUND_GRAPHICS_LABEL, {x, py + bh + 16, 260, bh})
	dialog_button(w, out[n - 1], false)
	w.notes_toggle[FB_TOGGLE_HIDE] = {id = hide_id, state = s.show_master_shapes ? .Off : .On}

	btn_y := panel.y + panel.height - 20 - bh
	reset_w, apply_w, close_w := f32(170), f32(130), f32(100)
	dialog_element(out, &n, fb_id(w, FB_ID_RESET), ROLE_BACKGROUND_RESET, .Button, "Reset Background", {x, btn_y, reset_w, bh})
	out[n - 1].disabled = s.background.kind == .Inherit
	dialog_button(w, out[n - 1], false)
	dialog_element(out, &n, fb_id(w, FB_ID_APPLY_ALL), ROLE_BACKGROUND_APPLY_ALL, .Button, "Apply to All", {x + reset_w + gap, btn_y, apply_w, bh})
	dialog_button(w, out[n - 1], false)
	close_id := fb_id(w, FB_ID_CLOSE)
	dialog_element(out, &n, close_id, ROLE_BACKGROUND_CLOSE, .Button, "Close", {x + width - close_w, btn_y, close_w, bh})
	dialog_button(w, out[n - 1], true)

	dialog_scope(w, out[:n], close_id)
	return n
}
