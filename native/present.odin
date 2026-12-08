// Present mode: the deck shown one slide at a time filling a 16:9 canvas,
// with the editor's menus, toolbar and outline put away.
//
// A presentation starts on the first or selected slide and keeps its own place,
// a slide ID, apart from the editor's selection. Forward past the last slide
// shows an "End of slide show" screen; one more forward press, or Escape,
// exits back to the editor on the slide it ended on. Nothing here edits the
// deck: entering, moving through and leaving a presentation leave the deck's
// revision and undo history as they were.
//
// Hidden slides are skipped by Next, Previous, Home and End, and Present from
// First Slide starts on the first shown slide (or straight on the end screen
// when every slide is hidden). Presenting from a hidden slide, or typing its
// number and Enter, still shows it. The position reads the slide's number in
// the whole deck.
//
// In borderless full screen the corner control bar and system pointer start
// hidden, appear on pointer motion (App.on_hover / App.pointer_shape) and hide
// again PRESENT_CONTROLS_TIMEOUT_MS after motion stops. If the compositor
// declines or exits full screen, the bar and pointer stay visible in the
// window. Keys navigate regardless of bar visibility.
//
// Slide titles, slide bodies and the "End of slide show" text use Dagda's
// App.label_styles with box = .None so slide text renders without widget boxes
// or borders, sized relative to the 16:9 canvas. Slide shapes and pictures
// render in back-to-front slide order behind and around the text. The end
// screen fills the canvas pure black using a full-screen .Rectangle behind
// centred grey text.
package main

import "core:fmt"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

PRESENT_LABEL :: "Present"
PRESENT_FIRST_LABEL :: "Present from First Slide"
PREVIOUS_LABEL :: "Previous"
NEXT_LABEL :: "Next"
EXIT_LABEL :: "Exit"
END_OF_SHOW_LABEL :: "End of slide show"
END_POSITION_LABEL :: "End"

ROLE_PRESENT_SLIDE :: "present.slide"
ROLE_PRESENT_TITLE :: "present.title"
ROLE_PRESENT_BODY :: "present.body"
ROLE_PRESENT_END_BG :: "present.end_bg"
ROLE_PRESENT_END :: "present.end"
ROLE_PRESENT_POSITION :: "present.position"
ROLE_PRESENT_PREVIOUS :: "present.previous"
ROLE_PRESENT_NEXT :: "present.next"
ROLE_PRESENT_EXIT :: "present.exit"

// The Present button's place among the toolbar's.
TOOLBAR_PRESENT :: 4

// How long the fullscreen control bar stays visible after pointer motion stops.
// Overridable at compile time for acceptance tests; production defaults to 2s.
PRESENT_CONTROLS_TIMEOUT_MS :: #config(VISIDECK_PRESENT_CONTROLS_TIMEOUT_MS, 2000)

// The canvas itself is the 16:9 slide so the host scales it to fill the
// display, with thin bands only when the screen aspect differs from 16:9.
PRESENT_CANVAS_SIZE :: dagda.Size{width = 920, height = 517.5}
PRESENT_SHEET :: dagda.Rect{x = 0, y = 0, width = 920, height = 517.5}
PRESENT_TITLE :: dagda.Rect{x = 48, y = 40, width = 824, height = 88}
PRESENT_BODY :: dagda.Rect{x = 48, y = 152, width = 824, height = 320}
PRESENT_END :: dagda.Rect{x = 48, y = 214, width = 824, height = 88}

// One compact bar tucked into the bottom-right margin below the body.
// All four elements share .Button so Dagda renders them in one text size.
PRESENT_PREVIOUS :: dagda.Rect{x = 534, y = 478, width = 104, height = 30}
PRESENT_POSITION :: dagda.Rect{x = 644, y = 478, width = 108, height = 30}
PRESENT_NEXT :: dagda.Rect{x = 758, y = 478, width = 72, height = 30}
PRESENT_EXIT :: dagda.Rect{x = 836, y = 478, width = 68, height = 30}

// Slide typography in canvas units (scales with the fitted 16:9 canvas).
// Body stays at 24 so bullet wrapping in native/bullets.odin matches.
PRESENT_TITLE_FONT_SIZE :: f32(40)
PRESENT_BODY_FONT_SIZE :: f32(24)
PRESENT_END_FONT_SIZE :: f32(28)

PRESENT_END_COLOR :: dagda.Color{164, 170, 182, 255}

Present_Control :: enum {
	Previous,
	Next,
	Exit,
}

// The sheet, the title, the body, the position and the three controls.
PRESENT_ELEMENT_COUNT :: 4 + len(Present_Control)

Blank_Screen :: enum {None, Black, White}

Presentation :: struct {
	blank: Blank_Screen,
	number: int,
	// The slide on screen. It is a slide ID, so it stays with its slide if
	// the order changes while the deck is presented.
	slide:            deck.Slide_Id,
	// True after stepping forward past the last slide ("End of slide show").
	at_end:           bool,
	// The presentation's elements, given IDs with the window's other view
	// elements; see view_ids.
	sheet_id:         dagda.Object_Id,
	title_id:         dagda.Object_Id,
	position_id:      dagda.Object_Id,
	control_ids:      [Present_Control]dagda.Object_Id,
	body_id:          dagda.Object_Id,
	position_buf:     [32]u8,
	bullets:          Bullet_Layout,
	// The window's actual fullscreen state, from App.on_fullscreen.
	fullscreen:       bool,
	// Fullscreen auto-hide control bar state.
	controls_shown:   bool,
	controls_hide_at: i64,
	hide_timer: sdlhost.Timer_Id,
	// Optional monotonic millisecond clock for deterministic unit tests;
	// nil uses the host clock.
	clock:            proc() -> i64,
	// Per-ID styles borrowed by sdlhost.App.label_styles; refreshed in
	// present_canvas on every Present rebuild.
	label_styles:     [2]dagda.Label_Style_Entry,
}

present_now_ms :: proc(w: ^Window) -> i64 {
	if w.present.clock != nil { return w.present.clock() }
	return i64(sdlhost.host_now_ms())
}

present_timer_fired :: proc(data: rawptr, id: sdlhost.Timer_Id) -> bool {
	w := (^Window)(data)
	if w.present.hide_timer != id { return false }
	w.present.hide_timer = 0
	w.present.controls_shown = false
	return true
}

present_timer_cancel :: proc(w: ^Window) {
	if w.present.hide_timer != 0 {
		sdlhost.cancel_timer(w.present.hide_timer)
		w.present.hide_timer = 0
	}
}

present_show_controls :: proc(w: ^Window) {
	was_shown := w.present.controls_shown
	w.present.controls_shown = true
	w.present.controls_hide_at = present_now_ms(w) + i64(PRESENT_CONTROLS_TIMEOUT_MS)
	present_timer_cancel(w)
	if w.present.clock == nil {
		w.present.hide_timer = sdlhost.set_timer(PRESENT_CONTROLS_TIMEOUT_MS, present_timer_fired, w)
	}
	if !was_shown && w.file.handle.id != 0 {
		_ = sdlhost.request_rebuild(w.file.handle)
	}
}

present_controls_visible :: proc(w: ^Window) -> bool {
	if !w.presenting {
		return false
	}
	if !w.present.fullscreen {
		return true
	}
	if !w.present.controls_shown {
		return false
	}
	remaining := w.present.controls_hide_at - present_now_ms(w)
	if remaining <= 0 {
		w.present.controls_shown = false
		return false
	}
	return true
}

// present_hover is App.on_hover: passive pointer motion in fullscreen reveals
// the corner control bar and resets its auto-hide deadline. Window leave
// reports no target and zero point, so it does not wake the bar.
present_hover :: proc(user_data: rawptr, ev: sdlhost.Hover_Event) {
	w := (^Window)(user_data)
	if !w.presenting || !w.present.fullscreen {
		return
	}
	if !ev.has_target && ev.point == {} {
		return
	}
	present_show_controls(w)
}

// present_pointer_shape is App.pointer_shape: in full-screen Present, hide the
// pointer whenever the corner controls bar is hidden, and restore it on motion
// or after leaving Present (or full screen).
present_pointer_shape :: proc(user_data: rawptr, _: sdlhost.Hover_Event) -> sdlhost.Pointer_Shape {
	w := (^Window)(user_data)
	if w.presenting && w.present.fullscreen && !present_controls_visible(w) {
		return .Hidden
	}
	return .Auto
}

present_enter :: proc(w: ^Window, slide: deck.Slide_Id) -> bool {
	if w.presenting {
		return false
	}
	if _, _, found := slide_position(w, slide); !found {
		return false
	}
	w.present.blank, w.present.number = .None, 0
	painter_cancel(w)
	find_reset(w)
	w.presenting = true
	w.keyboard.canvas_active = false
	w.present.slide = slide
	w.present.at_end = false
	w.present.controls_shown = false
	w.present.controls_hide_at = 0
	w.present.label_styles = {}
	for &style in w.label_styles { style = {} }
	present_timer_cancel(w)
	present_request_fullscreen(w, true)
	return true
}

// present_exit ends the presentation on the slide it was showing: that
// slide becomes the editor's selection, as in other presentation apps.
// Selection is view state, so the deck's revision and history stay as
// they were.
present_exit :: proc(w: ^Window) -> bool {
	if !w.presenting {
		return false
	}
	if _, _, found := slide_position(w, w.present.slide); found {
		w.selected = w.present.slide
	}
	w.presenting = false
	w.present.slide = 0
	w.present.at_end = false
	w.present.controls_shown = false
	w.present.controls_hide_at = 0
	w.present.label_styles = {}
	for &style in w.label_styles { style = {} }
	present_timer_cancel(w)
	present_request_fullscreen(w, false)
	return true
}

// Present asks for borderless fullscreen on the window's current display
// and gives it back on exit. The request is only a request: SDL or the
// compositor may decline it, and a window with no host yet (the unit
// tests) has no handle. The presentation works either way.
present_request_fullscreen :: proc(w: ^Window, on: bool) {
	if w.file.handle.id != 0 {
		_ = sdlhost.request_fullscreen(w.file.handle, on)
	}
}

// present_fullscreen is App.on_fullscreen: the window's actual state.
// Entering full screen hides the corner bar until pointer motion; if the
// compositor takes full screen away, the bar stays visible in the window.
present_fullscreen :: proc(user_data: rawptr, fullscreen: bool) -> bool {
	w := (^Window)(user_data)
	w.present.fullscreen = fullscreen
	w.present.controls_shown = false
	w.present.controls_hide_at = 0
	w.present.label_styles = {}
	for &style in w.label_styles { style = {} }
	present_timer_cancel(w)
	return true
}

// present_shown finds the nearest slide a show does not skip, starting at
// index from and moving by step (+1 or -1). found is false past either end.
present_shown :: proc(doc: ^deck.Deck, from, step: int) -> (index: int, found: bool) {
	order, count := deck.slide_order(doc)
	for i := from; i >= 0 && i < count; i += step {
		if s := deck.slide_by_id(doc, order[i]); s != nil && !s.hidden {
			return i, true
		}
	}
	return 0, false
}

// present_first_shown is where Present from First Slide starts: the first
// slide that is not hidden. ok is false when every slide is hidden.
present_first_shown :: proc(doc: ^deck.Deck) -> (slide: deck.Slide_Id, ok: bool) {
	order, _ := deck.slide_order(doc)
	at, found := present_shown(doc, 0, 1)
	if !found {
		return order[0], false
	}
	return order[at], true
}

// present_jump moves the presentation to the first (to_end = false) or
// last shown slide.
present_jump :: proc(w: ^Window, to_end: bool) -> bool {
	index, count := present_place(w)
	if !w.presenting || count == 0 {
		return false
	}
	to, found := present_shown(w.doc, to_end ? count - 1 : 0, to_end ? -1 : 1)
	if !found {
		return false
	}
	if !w.present.at_end && to == index {
		return false
	}
	order, _ := deck.slide_order(w.doc)
	w.present.slide = order[to]
	w.present.at_end = false
	return true
}

// present_place is where the presentation is in the deck now. A slide
// that is gone (the deck was replaced) leaves it on the first slide.
present_place :: proc(w: ^Window) -> (index: int, count: int) {
	found: bool
	index, count, found = slide_position(w, w.present.slide)
	if !found && count > 0 {
		order, _ := deck.slide_order(w.doc)
		w.present.slide = order[0]
		index = 0
	}
	return
}

present_control_available :: proc(w: ^Window, control: Present_Control) -> bool {
	if !w.presenting {
		return false
	}
	index, count := present_place(w)
	switch control {
	case .Previous:
		_, found := present_shown(w.doc, w.present.at_end ? count - 1 : index - 1, -1)
		return found
	case .Next:
		return count > 0
	case .Exit:
		return true
	}
	return false
}

// present_step moves the presentation one slide back (-1) or forward (+1).
// Forward from the last slide shows the "End of slide show" screen; one more
// forward press exits. Back from the end screen returns to the last slide.
present_step :: proc(w: ^Window, step: int) -> bool {
	if !w.presenting {
		return false
	}
	index, count := present_place(w)
	if count == 0 {
		return false
	}
	order, _ := deck.slide_order(w.doc)
	if w.present.at_end {
		if step > 0 {
			return present_exit(w)
		}
		if step < 0 {
			last, found := present_shown(w.doc, count - 1, -1)
			if !found {
				return false
			}
			w.present.at_end = false
			w.present.slide = order[last]
			return true
		}
		return false
	}
	if step == 0 {
		return false
	}
	to, found := present_shown(w.doc, index + step, step > 0 ? 1 : -1)
	if !found {
		if step < 0 {
			return false
		}
		w.present.at_end = true
		return true
	}
	w.present.slide = order[to]
	return true
}

// Dagda offers these keys after its menu, text and IME handlers.
present_key :: proc(user_data: rawptr, key: sdlhost.Key, mods: sdlhost.Key_Mods, repeat: bool) -> bool {
	w := (^Window)(user_data)
	if !w.presenting || mods != {} || repeat {
		return false
	}
	// Dagda offers Space only when no button or field has it, so a focused
	// Previous or Next still activates on Space as any button does.
	for bind in PRESENT_KEY_BINDINGS {
		if bind.key != key {
			continue
		}
		switch bind.action {
		case .Prev:  return present_step(w, -1)
		case .Next:  return present_step(w, 1)
		case .First: return present_jump(w, false)
		case .Last:  return present_jump(w, true)
		case .Exit:  return present_exit(w)
		}
	}
	return false
}

// present_action handles Previous, Next and Exit. Like the toolbar, the
// presentation is the person's view: a driver's activation changes
// nothing. handled is false for any other ID.
present_action :: proc(w: ^Window, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	if id == w.present.position_id {
		if origin == .Local && w.present.fullscreen && w.present.controls_shown {
			present_show_controls(w)
		}
		return false, true
	}
	for control in Present_Control {
		if id != w.present.control_ids[control] {
			continue
		}
		if origin == .Driver {
			return false, true
		}
		if origin == .Local && w.present.fullscreen && w.present.controls_shown && control != .Exit {
			present_show_controls(w)
		}
		if !present_control_available(w, control) {
			return false, true
		}
		switch control {
		case .Previous:
			return present_step(w, -1), true
		case .Next:
			return present_step(w, +1), true
		case .Exit:
			return present_exit(w), true
		}
	}
	return false, false
}

// Present_Slide_Target holds the borrowed per-frame buffers filled by
// present_slide_elements. Both Present mode (backed by Window's buffers) and
// PNG export (backed by its own offscreen buffers) draw through the same
// slide-building path without duplicating layout or style logic.
Present_Slide_Target :: struct {
	doc:             ^deck.Deck,
	slide:           deck.Slide_Id,
	sheet_id:        dagda.Object_Id,
	title_id:        dagda.Object_Id,
	body_id:         dagda.Object_Id,
	box_mask:        dagda.Object_Id,
	// Output pixel scale relative to PRESENT_CANVAS_SIZE for sampling cropped
	// pictures (1 for the live Present canvas; out_width/920 for PNG export).
	picture_scale:   f32,
	// Style table slot where independent text boxes begin (THUMB_STYLES_START +
	// 2*OUTLINE_PAGE_SIZE in Window; 2 in standalone export).
	box_style_start: int,
	elements:        []dagda.Canvas_Element,
	graphics:        []sdlhost.Graphic,
	images:          []sdlhost.Image_Source,
	label_styles:    []dagda.Label_Style_Entry,
	styled_texts:    []dagda.Styled_Text_Entry,
	text_families:   []dagda.Text_Family_Entry,
	span_storage:    [][dynamic]dagda.Text_Style_Span,
	// Shape text labels use the shape's ID XOR text_mask, and per-slot
	// paragraph alignments from align_storage. window, when there is one,
	// measures bottom-aligned text.
	text_mask:       dagda.Object_Id,
	align_storage:   [][dynamic]dagda.Text_Paragraph_Align,
	window:          ^Window,
	bullets:         ^Bullet_Layout,
	picture_views:   ^Picture_Views,
}

@(private = "file")
present_set_styled :: proc(target: ^Present_Slide_Target, slot: int, id: dagda.Object_Id, f: deck.Formatting, scale: f32) {
	spans := &target.span_storage[slot]
	clear(spans)
	for run in f.runs {
		append(spans, dagda.Text_Style_Span{run.start, run.end, canvas_character(run.style, scale, &target.doc.fonts)})
	}
	target.text_families[slot] = {id = id, family = deck.font_name(&target.doc.fonts, target.doc.fonts.default_family)}
	target.styled_texts[slot] = {id = id, spans = spans[:], paragraph_aligns = f.aligns[:]}
}

// present_slide_elements builds the 16:9 Present slide into target: theme
// background, shapes, pictures, title, body (with Present bullet wrapping),
// and independent text boxes in document layer order. Empty placeholders emit
// box = .None labels with empty text so they draw nothing, and no Present
// corner controls, blank/end screens, or editor chrome are added.
present_slide_elements :: proc(target: ^Present_Slide_Target) -> (count: int, corrupt_picture: bool) {
	doc := target.doc
	s := deck.slide_by_id(doc, target.slide)
	if s == nil {
		return 0, false
	}
	sheet := PRESENT_SHEET
	colors := deck.palette(doc.theme)
	emu_scale := sheet.width / deck.SLIDE_WIDTH_EMU
	text_scale := sheet.width / 960
	pic_scale := target.picture_scale > 0 ? target.picture_scale : f32(1)

	n := 0
	target.graphics[deck.MAX_SLIDE_SHAPES] = {id = target.sheet_id, fill = colors.background}
	target.elements[n] = {info = {id = target.sheet_id, role = ROLE_PRESENT_SLIDE}, kind = .Rectangle, bounds = sheet}
	n += 1

	first_layer := n
	roles := deck.SHAPE_ROLES
	kinds := [deck.Shape_Kind]dagda.Element_Kind{.Rectangle = .Rectangle, .Ellipse = .Ellipse, .Line = .Line, .Picture = .Image}
	for sh, i in s.shapes {
		bounds := deck.slide_bounds(sh.rect, sheet)
		target.elements[n] = {info = {id = sh.id, role = roles[sh.kind]}, kind = kinds[sh.kind], bounds = bounds}
		g := sdlhost.Graphic{
			id            = sh.id,
			fill          = deck.resolve_color(doc, s, sh.fill),
			stroke        = deck.resolve_color(doc, s, sh.outline),
			stroke_width  = f32(sh.outline_width) * emu_scale,
			corner_radius = f32(sh.corner_radius) * emu_scale,
			start         = {f32(sh.line_ends & 1), f32((sh.line_ends >> 1) & 1)},
			end           = {f32((sh.line_ends >> 2) & 1), f32((sh.line_ends >> 3) & 1)},
		}
		if sh.kind == .Picture {
			pic := deck.picture_by_hash(doc, sh.image)
			visible := deck.visible_picture_rect(sh.rect)
			bounds = deck.slide_bounds(visible, sheet)
			target.elements[n].bounds = bounds
			source: sdlhost.Image_Source
			was_pending := pic != nil && pic.validation == .Pending
			if pic != nil && pic.validation != .Invalid {
				sample_bounds := dagda.Rect{
					x      = bounds.x * pic_scale,
					y      = bounds.y * pic_scale,
					width  = bounds.width * pic_scale,
					height = bounds.height * pic_scale,
				}
				source = picture_view(target.picture_views, pic, sh.rect, visible, sample_bounds)
			}
			if was_pending && pic.validation == .Invalid {
				corrupt_picture = true
			}
			if len(source.bytes) == 0 {
				target.elements[n].kind = .Rectangle
				g.fill = colors.outline
			}
			target.images[i] = source
			g.image_id = source.id
		}
		target.graphics[i] = g
		n += 1
	}

	// Text inside rectangles and ellipses, ordered above each shape below.
	labels := 0
	box_idx := 0
	if target.text_mask != 0 {
		for &sh in s.shapes {
			if !deck.shape_takes_text(sh.kind) || !sh.has_text || len(sh.text.text) == 0 { continue }
			id := sh.id ~ target.text_mask
			at := target.box_style_start + box_idx
			box_idx += 1
			px := max(4, f32(deck.shape_text_points(&sh)) * text_scale)
			area := deck.slide_bounds(deck.shape_text_rect(doc, s, &sh, sh.rect), sheet)
			text := string(sh.text.text)
			bounds, valign := shape_text_bounds(target.window, area, shape_text_valign(doc, s, &sh), text, px, false)
			target.label_styles[at] = {id = id, style = {box = .None, color = deck.shape_text_color(doc, s, &sh), font_size = px, valign = valign, align = .Center, inset = 0}}
			present_set_styled(target, at, id, sh.text.format, text_scale)
			if at < len(target.align_storage) {
				target.styled_texts[at].paragraph_aligns = shape_text_aligns(sh.text.format, text, &target.align_storage[at])
			}
			target.elements[n] = {info = {id = id, role = "present.shape_text"}, kind = .Label, text = text, bounds = bounds}
			n += 1
			labels += 1
		}
	}

	target.label_styles[0] = {
		id = target.title_id,
		style = {
			box       = .None,
			color     = colors.title,
			font_size = PRESENT_TITLE_FONT_SIZE,
			align     = .Left,
			valign    = .Middle,
		},
	}
	present_set_styled(target, 0, target.title_id, deck.title_field(s).format, text_scale)
	title_bounds := deck.project_box(deck.title_field(s).rect, deck.DEFAULT_TITLE_RECT, sheet, PRESENT_TITLE)
	target.elements[n] = {info = {id = target.title_id, role = ROLE_PRESENT_TITLE}, kind = .Label, text = string(deck.title_field(s).text), bounds = title_bounds}
	n += 1

	body_bounds := deck.project_box(deck.body_field(s).rect, deck.DEFAULT_BODY_RECT, sheet, PRESENT_BODY)
	body_label := bullet_label(target.bullets, string(deck.body_field(s).text), body_bounds.width, deck.body_field(s).format)
	body_format := target.bullets.transformed ? target.bullets.format : deck.body_field(s).format
	target.label_styles[1] = {
		id = target.body_id,
		style = {
			box       = .None,
			color     = colors.body,
			font_size = PRESENT_BODY_FONT_SIZE,
			align     = .Left,
			valign    = .Top,
		},
	}
	present_set_styled(target, 1, target.body_id, body_format, text_scale)
	target.elements[n] = {info = {id = target.body_id, role = ROLE_PRESENT_BODY}, kind = .Label, text = body_label, bounds = body_bounds}
	n += 1

	it := 0
	for t in deck.next_free_text(doc, s, &it) {
		f := t.field
		id := f.info.id ~ target.box_mask
		bounds := deck.slide_bounds(f.rect, sheet)
		at := target.box_style_start + box_idx
		box_idx += 1
		target.label_styles[at] = {
			id = id,
			style = {
				box       = .None,
				color     = colors.body,
				font_size = max(4, (f32(t.default_size) / 100.0) * text_scale),
				valign    = .Top,
				align     = .Left,
			},
		}
		present_set_styled(target, at, id, f.format, text_scale)
		target.elements[n] = {info = {id = id, role = t.box != nil ? "present.text_box" : "present.placeholder"}, kind = .Label, text = string(f.text), bounds = bounds}
		n += 1
	}

	ordered: [deck.MAX_LAYERS + deck.MAX_SLIDE_SHAPES]dagda.Canvas_Element
	k := 0
	for i in 0 ..< deck.layer_count(s) {
		id := deck.layer_id(s, i)
		if !deck.layer_visible(s, id) {
			continue
		}
		view_id := id
		if id == deck.title_field(s).info.id {
			view_id = target.title_id
		} else if id == deck.body_field(s).info.id {
			view_id = target.body_id
		} else if target.box_mask != 0 && deck.is_free_text(s, id) {
			view_id = id ~ target.box_mask
		}
		for e in target.elements[first_layer:n] {
			if e.info.id == view_id {
				ordered[k] = e
				k += 1
				break
			}
		}
		if labels > 0 && view_id == id && id != deck.title_field(s).info.id && id != deck.body_field(s).info.id && !deck.is_free_text(s, id) {
			for e in target.elements[first_layer:n] {
				if e.info.id == id ~ target.text_mask && e.kind == .Label {
					ordered[k] = e
					k += 1
					labels -= 1
					break
				}
			}
		}
	}
	copy(target.elements[first_layer:], ordered[:k])
	return first_layer + k, corrupt_picture
}

// present_canvas describes the presentation: a 16:9 canvas filled by the
// slide (or the "End of slide show" screen), plus the compact corner control
// bar when windowed or while pointer motion keeps it visible in full screen.
present_canvas :: proc(w: ^Window) -> dagda.Canvas {
	index, count := present_place(w)
	if w.present.blank != .None {
		color: dagda.Color = w.present.blank == .White ? {255,255,255,255} : {0,0,0,255}
		w.shapes.graphics[0] = {id=w.present.sheet_id, fill=color}
		w.elements[0] = {info={id=w.present.sheet_id, role="present.blank"}, kind=.Rectangle, bounds=PRESENT_SHEET}
		return {size=PRESENT_CANVAS_SIZE, elements=w.elements[:1]}
	}
	n := 0
	if w.present.at_end {
		w.present.label_styles = {
			{
				id = w.present.title_id,
				style = {
					box       = .None,
					color     = PRESENT_END_COLOR,
					font_size = PRESENT_END_FONT_SIZE,
					align     = .Center,
					valign    = .Middle,
				},
			},
			{},
		}
		w.shapes.graphics[0] = {id = w.present.sheet_id, fill = {0, 0, 0, 255}}
		w.elements[n] = {
			info   = {id = w.present.sheet_id, role = ROLE_PRESENT_END_BG},
			kind   = .Rectangle,
			bounds = PRESENT_SHEET,
		}
		n += 1
		w.elements[n] = {
			info   = {id = w.present.title_id, role = ROLE_PRESENT_END},
			kind   = .Label,
			text   = END_OF_SHOW_LABEL,
			bounds = PRESENT_END,
		}
		n += 1
	} else {
		target := Present_Slide_Target{
			doc             = w.doc,
			slide           = w.present.slide,
			sheet_id        = w.present.sheet_id,
			title_id        = w.present.title_id,
			body_id         = w.present.body_id,
			box_mask        = w.thumbs.mask,
			text_mask       = w.shape_text.mask,
			align_storage   = w.shape_text.aligns[:],
			window          = w,
			picture_scale   = 1,
			box_style_start = THUMB_STYLES_START + 2 * OUTLINE_PAGE_SIZE,
			elements        = w.elements,
			graphics        = w.shapes.graphics,
			images          = w.shapes.images,
			label_styles    = w.label_styles,
			styled_texts    = w.format.styled,
			text_families   = w.format.families,
			span_storage    = w.span_storage[:],
			bullets         = &w.present.bullets,
			picture_views   = w.shapes.picture_views,
		}
		corrupt: bool
		n, corrupt = present_slide_elements(&target)
		if corrupt {
			file_set_message(w, CORRUPT_PICTURE_MESSAGE)
		}
		w.present.label_styles[0] = w.label_styles[0]
		w.present.label_styles[1] = w.label_styles[1]
	}
	w.label_styles[0] = w.present.label_styles[0]
	w.label_styles[1] = w.present.label_styles[1]
	w.label_styles[2] = {}
	if present_controls_visible(w) && w.present.number == 0 {
		position := w.present.at_end ? END_POSITION_LABEL : fmt.bprintf(w.present.position_buf[:], "%d of %d", index + 1, count)
		w.elements[n] = {
			info   = {id = w.present.control_ids[.Previous], role = ROLE_PRESENT_PREVIOUS},
			kind   = .Button,
			text   = PREVIOUS_LABEL,
			bounds = PRESENT_PREVIOUS,
		}
		n += 1
		w.elements[n] = {
			info   = {id = w.present.position_id, role = ROLE_PRESENT_POSITION},
			kind   = .Button,
			text   = position,
			bounds = PRESENT_POSITION,
		}
		n += 1
		w.elements[n] = {
			info   = {id = w.present.control_ids[.Next], role = ROLE_PRESENT_NEXT},
			kind   = .Button,
			text   = NEXT_LABEL,
			bounds = PRESENT_NEXT,
		}
		n += 1
		w.elements[n] = {
			info   = {id = w.present.control_ids[.Exit], role = ROLE_PRESENT_EXIT},
			kind   = .Button,
			text   = EXIT_LABEL,
			bounds = PRESENT_EXIT,
		}
		n += 1
	}
	return {size = PRESENT_CANVAS_SIZE, elements = w.elements[:n]}
}
