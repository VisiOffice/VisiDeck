// Presenter View UI and multi-window show orchestration (#26).
//
// In two-display mode (with "Use Presenter View" enabled), Present keeps the
// editor window as Window 1 and opens two dedicated windows via Dagda's
// sdlhost.open_window:
//   - Audience window (fullscreen, same build_audience_canvas as Present today,
//     never showing notes or presenter controls);
//   - Presenter window (current slide, next slide or "End of presentation",
//     scrollable speaker notes with A-/A+, slide position, elapsed timer with
//     Pause/Resume & Reset, wall clock, and Previous/Next/Black Screen/End Show).
//
// In single-display mode, the same build_presenter_canvas renders inside the
// editor window when the person swaps between Audience and Presenter views
// with P (present.swap_view) or the command palette.
package main

import "core:fmt"
import "core:math"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

ROLE_PRESENTER_BG :: "presenter.bg"
ROLE_PRESENTER_TOPBAR :: "presenter.topbar"
ROLE_PRESENTER_ELAPSED :: "presenter.elapsed"
ROLE_PRESENTER_CLOCK :: "presenter.clock"
ROLE_PRESENTER_POSITION :: "presenter.position"
ROLE_PRESENTER_CURRENT_LABEL :: "presenter.current_label"
ROLE_PRESENTER_CURRENT_SLIDE :: "presenter.current_slide"
ROLE_PRESENTER_CURRENT_TITLE :: "presenter.current_title"
ROLE_PRESENTER_CURRENT_BODY :: "presenter.current_body"
ROLE_PRESENTER_CURRENT_BOX :: "presenter.current_text_box"
ROLE_PRESENTER_CURRENT_SHAPE_TEXT :: "presenter.current_shape_text"
ROLE_PRESENTER_CURRENT_PLACEHOLDER :: "presenter.current_placeholder"
ROLE_PRESENTER_CURRENT_END :: "presenter.current_end"
ROLE_PRESENTER_NEXT_LABEL :: "presenter.next_label"
ROLE_PRESENTER_NEXT_SLIDE :: "presenter.next_slide"
ROLE_PRESENTER_NEXT_TITLE :: "presenter.next_title"
ROLE_PRESENTER_NEXT_BODY :: "presenter.next_body"
ROLE_PRESENTER_NEXT_BOX :: "presenter.next_text_box"
ROLE_PRESENTER_NEXT_SHAPE_TEXT :: "presenter.next_shape_text"
ROLE_PRESENTER_NEXT_PLACEHOLDER :: "presenter.next_placeholder"
ROLE_PRESENTER_NEXT_END :: "presenter.next_end"
ROLE_PRESENTER_NOTES_CARD :: "presenter.notes_card"
ROLE_PRESENTER_NOTES_LABEL :: "presenter.notes_label"
ROLE_PRESENTER_NOTES_SCROLL :: "presenter.notes_scroll"
ROLE_PRESENTER_NOTES :: "presenter.notes"
ROLE_PRESENTER_PREVIOUS :: "presenter.previous"
ROLE_PRESENTER_NEXT :: "presenter.next"
ROLE_PRESENTER_BLACK :: "presenter.black"
ROLE_PRESENTER_END_SHOW :: "presenter.end_show"
ROLE_PRESENTER_TIMER_PAUSE :: "presenter.timer_pause"
ROLE_PRESENTER_TIMER_RESET :: "presenter.timer_reset"
ROLE_PRESENTER_NOTES_SMALLER :: "presenter.notes_smaller"
ROLE_PRESENTER_NOTES_LARGER :: "presenter.notes_larger"
ROLE_PRESENTER_SWAP_VIEW :: "presenter.swap_view"

PRESENTER_DEFAULT_SIZE :: dagda.Size{width = 1200, height = 720}

// Dark console palette for Presenter View.
PRES_BG :: dagda.Color{24, 26, 31, 255}
PRES_SURFACE :: dagda.Color{33, 36, 44, 255}
PRES_BORDER :: dagda.Color{54, 58, 70, 255}
PRES_TEXT :: dagda.Color{236, 240, 246, 255}
PRES_TEXT_MUTED :: dagda.Color{156, 164, 180, 255}
PRES_BTN_FILL :: dagda.Color{46, 50, 62, 255}
PRES_BTN_HOVER :: dagda.Color{60, 66, 82, 255}
PRES_BTN_PRESSED :: dagda.Color{38, 42, 52, 255}
PRES_ACCENT :: dagda.Color{42, 108, 224, 255}
PRES_ACCENT_HOVER :: dagda.Color{58, 124, 238, 255}
PRES_ACCENT_PRESSED :: dagda.Color{34, 92, 198, 255}
PRES_DANGER :: dagda.Color{168, 48, 56, 255}
PRES_DANGER_HOVER :: dagda.Color{194, 58, 66, 255}
PRES_DANGER_PRESSED :: dagda.Color{142, 38, 46, 255}

SHOW_ACTION_COUNT :: 14

// Slots for one slide drawn by present_slide_elements (box_style_start 2).
// Art text from the master and layout takes up to BACKDROP_ART_CAP more.
SHOW_SLIDE_STYLES :: 2 + deck.MAX_LAYERS + deck.MAX_SLIDE_SHAPES + FOOTER_IDS + BACKDROP_ART_CAP
SHOW_SLIDE_ELEMENTS :: 1 + deck.MAX_LAYERS + deck.MAX_SLIDE_SHAPES + BACKDROP_SLOTS + FOOTER_IDS + BACKDROP_ART_CAP
// One graphic per shape, the sheet, and a run for the backdrop; images
// share the indices.
SHOW_SLIDE_GRAPHICS :: deck.MAX_SLIDE_SHAPES + 1 + BACKDROP_IDS

// The show windows reuse the editor's view IDs (w.present's sheet, title,
// body, position, controls and presenter_ids) and its text box and shape
// text masks. view_ids keeps all of them apart from every document ID, so
// they cannot collide with a slide's shapes in another window either.

Audience_Window_State :: struct {
	window:           ^Window,
	rebuild_handle:   sdlhost.Rebuild_Handle,
	// The display the window was opened on and asked to fill.
	target:           sdlhost.Display_Id,
	fullscreen:       bool,
	controls_shown:   bool,
	controls_hide_at: i64,
	hide_timer:       sdlhost.Timer_Id,
	position_buf:     [32]u8,
	bullets:          Bullet_Layout,
	picture_views:    Picture_Views,
	links:            Present_Links,
	actions:          [SHOW_ACTION_COUNT]dagda.Named_Action,
	elements:         [SHOW_SLIDE_ELEMENTS + PRESENT_ELEMENT_COUNT]dagda.Canvas_Element,
	graphics:         [SHOW_SLIDE_GRAPHICS]sdlhost.Graphic,
	images:           [SHOW_SLIDE_GRAPHICS]sdlhost.Image_Source,
	label_styles:     [SHOW_SLIDE_STYLES]dagda.Label_Style_Entry,
	styled:           [SHOW_SLIDE_STYLES]dagda.Styled_Text_Entry,
	wraps:            [SHOW_SLIDE_STYLES]dagda.Object_Id,
	families:         [SHOW_SLIDE_STYLES]sdlhost.Text_Family_Entry,
	span_storage:     [SHOW_SLIDE_STYLES][dynamic]dagda.Text_Style_Span,
	aligns:           [SHOW_SLIDE_STYLES][dynamic]dagda.Text_Paragraph_Align,
	footer_texts:     Footer_Texts,
	user_keymap_path: string,
	shape_paths:      Shape_Path_Storage(deck.MAX_SLIDE_SHAPES + BACKDROP_ART_CAP),
	paths:            Shape_Paths,
}

Presenter_Window_State :: struct {
	window:            ^Window,
	links:             Present_Links, // the audience view's links (#24)
	rebuild_handle:    sdlhost.Rebuild_Handle,
	tick_timer:        sdlhost.Timer_Id,
	viewport:          dagda.Size,
	// Used if the audience display disconnects and the user swaps this
	// surviving window into Audience View.
	fullscreen:        bool,
	controls_shown:    bool,
	controls_hide_at:  i64,
	hide_timer:        sdlhost.Timer_Id,
	position_buf:      [32]u8,
	elapsed_buf:       [32]u8,
	clock_buf:         [16]u8,
	bullets:           Bullet_Layout,
	next_bullets:      Bullet_Layout,
	picture_views:     Picture_Views,
	actions:           [SHOW_ACTION_COUNT]dagda.Named_Action,
	elements:          [2 * SHOW_SLIDE_ELEMENTS + 48]dagda.Canvas_Element,
	graphics:          [2 * SHOW_SLIDE_GRAPHICS + 32]sdlhost.Graphic,
	images:            [2 * SHOW_SLIDE_GRAPHICS + 32]sdlhost.Image_Source,
	label_styles:      [2 * SHOW_SLIDE_STYLES + 32]dagda.Label_Style_Entry,
	button_styles:     [16]dagda.Button_Style_Entry,
	styled:            [2 * SHOW_SLIDE_STYLES + 8]dagda.Styled_Text_Entry,
	wraps:             [2 * SHOW_SLIDE_STYLES + 8]dagda.Object_Id,
	families:          [2 * SHOW_SLIDE_STYLES + 8]sdlhost.Text_Family_Entry,
	span_storage:      [2 * SHOW_SLIDE_STYLES + 8][dynamic]dagda.Text_Style_Span,
	aligns:            [2 * SHOW_SLIDE_STYLES + 8][dynamic]dagda.Text_Paragraph_Align,
	// The current and next slides' date and number text.
	footer_texts:      [2]Footer_Texts,
	scroll_containers: [1]dagda.Scroll_Container,
	scroll_child:      [1]dagda.Object_Id,
	a11y_nodes:        [32]sdlhost.Accessibility_Node,
	user_keymap_path:  string,
	shape_paths:       Shape_Path_Storage(2 * (deck.MAX_SLIDE_SHAPES + BACKDROP_ART_CAP)),
	paths:             Shape_Paths,
}

show_actions_sync :: proc(w: ^Window, out: ^[SHOW_ACTION_COUNT]dagda.Named_Action) {
	swap_disabled := !w.presenting || w.present.two_window
	out^ = {
		{"navigate.left", "Previous slide", !w.presenting},
		{"navigate.right", "Next slide", !w.presenting},
		{"navigate.page_up", "Previous slide", !w.presenting},
		{"navigate.page_down", "Next slide", !w.presenting},
		{"navigate.advance", "Next slide", !w.presenting},
		{"navigate.first", "First slide", !w.presenting},
		{"navigate.last", "Last slide", !w.presenting},
		{"navigate.cancel", "End show", !w.presenting},
		{"navigate.confirm", "Confirm slide jump", !w.presenting},
		{"present.black", "Black screen", !w.presenting},
		{"present.white", "White screen", !w.presenting},
		{"present.digit", "Enter slide number", !w.presenting},
		{"present.jump", "Go to numbered slide", !w.presenting},
		{ROLE_PRESENT_SWAP_VIEW, "Switch Presenter / Audience View", swap_disabled},
	}
}

// --- Dedicated Audience Window ---

audience_window_destroy :: proc(a: ^Audience_Window_State) {
	if a == nil {
		return
	}
	if a.hide_timer != 0 {
		sdlhost.cancel_timer(a.hide_timer)
		a.hide_timer = 0
	}
	for spans in a.span_storage {
		delete(spans)
	}
	for aligns in a.aligns {
		delete(aligns)
	}
	bullet_layout_destroy(&a.bullets)
	release_picture_views(&a.picture_views)
	delete(a.user_keymap_path)
	free(a)
}

audience_controls_visible :: proc(a: ^Audience_Window_State) -> bool {
	if a == nil || a.window == nil || !a.window.presenting {
		return false
	}
	if !a.fullscreen {
		return true
	}
	if !a.controls_shown {
		return false
	}
	if a.controls_hide_at - present_now_ms(a.window) <= 0 {
		a.controls_shown = false
		return false
	}
	return true
}

audience_hide_timer_fired :: proc(data: rawptr, id: sdlhost.Timer_Id) -> bool {
	a := (^Audience_Window_State)(data)
	if a == nil || a.hide_timer != id {
		return false
	}
	a.hide_timer = 0
	a.controls_shown = false
	return true
}

audience_show_controls :: proc(a: ^Audience_Window_State) {
	was_shown := a.controls_shown
	a.controls_shown = true
	a.controls_hide_at = present_now_ms(a.window) + i64(PRESENT_CONTROLS_TIMEOUT_MS)
	if a.hide_timer != 0 {
		sdlhost.cancel_timer(a.hide_timer)
		a.hide_timer = 0
	}
	if a.window.present.clock == nil {
		a.hide_timer = sdlhost.set_timer(PRESENT_CONTROLS_TIMEOUT_MS, audience_hide_timer_fired, a)
	}
	if !was_shown && a.rebuild_handle.id != 0 {
		_ = sdlhost.request_rebuild(a.rebuild_handle)
	}
}

audience_window_ready :: proc(ud: rawptr, handle: sdlhost.Rebuild_Handle) {
	a := (^Audience_Window_State)(ud)
	a.rebuild_handle = handle
	_ = sdlhost.request_fullscreen_on_display(handle, true, a.target)
}

// audience_window_fullscreen records the full screen state the host
// observed and where the window is now; the presenter shows it.
audience_window_fullscreen :: proc(ud: rawptr, fullscreen: bool) -> bool {
	a := (^Audience_Window_State)(ud)
	a.fullscreen = fullscreen
	if on, ok := sdlhost.current_window_display(); ok {
		a.window.present.displays.audience_on = on
	}
	if p := a.window.present.presenter; p != nil && p.rebuild_handle.id != 0 {
		_ = sdlhost.request_rebuild(p.rebuild_handle)
	}
	a.controls_shown = false
	a.controls_hide_at = 0
	if a.hide_timer != 0 {
		sdlhost.cancel_timer(a.hide_timer)
		a.hide_timer = 0
	}
	return true
}

audience_window_hover :: proc(ud: rawptr, ev: sdlhost.Hover_Event) {
	a := (^Audience_Window_State)(ud)
	if !a.window.presenting || !a.fullscreen {
		return
	}
	if !ev.has_target && ev.point == {} {
		return
	}
	audience_show_controls(a)
}

audience_window_pointer_shape :: proc(ud: rawptr, _: sdlhost.Hover_Event) -> sdlhost.Pointer_Shape {
	a := (^Audience_Window_State)(ud)
	if a.window.presenting && a.fullscreen && !audience_controls_visible(a) {
		return .Hidden
	}
	return .Auto
}

audience_window_canvas :: proc(ud: rawptr) -> dagda.Canvas {
	a := (^Audience_Window_State)(ud)
	w := a.window
	show_actions_sync(w, &a.actions)
	a.picture_views.frame += 1
	defer prune_picture_views(&a.picture_views)
	for &g in a.graphics { g = {} }
	for &im in a.images { im = {} }
	for &ls in a.label_styles { ls = {} }
	for &st in a.styled { st = {} }
	defer sync_wrap_targets(a.styled[:], a.wraps[:])
	for &fm in a.families { fm = {} }
	shape_paths_reset(&a.paths)
	return show_audience_canvas(w, a.elements[:], a.graphics[:], a.images[:], a.label_styles[:], a.styled[:], a.families[:], a.span_storage[:], a.aligns[:], &a.picture_views, &a.bullets, a.position_buf[:], audience_controls_visible(a), &a.footer_texts, &a.paths, &a.links)
}

// show_audience_canvas draws the audience view into a show window's own
// buffers with the editor's view IDs.
show_audience_canvas :: proc(
	w: ^Window,
	elements: []dagda.Canvas_Element,
	graphics: []sdlhost.Graphic,
	images: []sdlhost.Image_Source,
	label_styles: []dagda.Label_Style_Entry,
	styled: []dagda.Styled_Text_Entry,
	families: []sdlhost.Text_Family_Entry,
	span_storage: [][dynamic]dagda.Text_Style_Span,
	aligns: [][dynamic]dagda.Text_Paragraph_Align,
	picture_views: ^Picture_Views,
	bullets: ^Bullet_Layout,
	position_buf: []u8,
	show_controls: bool,
	footer_texts: ^Footer_Texts,
	paths: ^Shape_Paths = nil,
	links: ^Present_Links = nil,
) -> dagda.Canvas {
	target := Present_Slide_Target{
		links           = links,
		footer_texts    = footer_texts,
		paths           = paths,
		sheet_id        = w.present.sheet_id,
		title_id        = w.present.title_id,
		body_id         = w.present.body_id,
		box_mask        = w.thumbs.mask,
		text_mask       = w.shape_text.mask,
		align_storage   = aligns,
		window          = w,
		picture_scale   = 1,
		box_style_start = 2,
		elements        = elements,
		graphics        = graphics,
		images          = images,
		label_styles    = label_styles,
		styled_texts    = styled,
		text_families   = families,
		span_storage    = span_storage,
		bullets         = bullets,
		picture_views   = picture_views,
	}
	// The audience's run follows the sheet's graphic, as in a Presenter slide.
	if len(graphics) >= SHOW_SLIDE_GRAPHICS && len(images) >= SHOW_SLIDE_GRAPHICS {
		target.backdrop_graphics = graphics[deck.MAX_SLIDE_SHAPES + 1:][:BACKDROP_IDS]
		target.backdrop_images = images[deck.MAX_SLIDE_SHAPES + 1:][:BACKDROP_IDS]
		target.backdrop_base = w.backdrop_base
		target.backdrop_text_base = w.backdrop_base + BACKDROP_TEXT_OFFSET
	}
	return build_audience_canvas(w, &target, w.present.position_id, w.present.control_ids, position_buf, show_controls)
}

// show_audience_action handles the corner bar's Previous, Next and Exit in
// a show window that draws the audience view.
show_audience_action :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	switch id {
	case w.present.control_ids[.Previous]:
		return present_control_available(w, .Previous) && present_step(w, -1)
	case w.present.control_ids[.Next]:
		return present_control_available(w, .Next) && present_step(w, +1)
	case w.present.control_ids[.Exit]:
		return present_exit(w)
	}
	return false
}

audience_window_action :: proc(ud: rawptr, id: dagda.Object_Id, action: dagda.Action) -> bool {
	if action != .Activate {
		return false
	}
	a := (^Audience_Window_State)(ud)
	w := a.window
	origin := sdlhost.current_action_origin()
	if origin == .Driver {
		return false
	}
	if id == w.present.position_id {
		if a.fullscreen && a.controls_shown {
			audience_show_controls(a)
		}
		return false
	}
	if changed, handled := present_link_action(w, &a.links, id, origin); handled { return changed }
	if a.fullscreen && a.controls_shown && id != w.present.control_ids[.Exit] {
		audience_show_controls(a)
	}
	return show_audience_action(w, id)
}

audience_window_on_action :: proc(ud: rawptr, inv: sdlhost.Action_Invocation) -> bool {
	a := (^Audience_Window_State)(ud)
	return present_handle_action(a.window, inv)
}

audience_window_app :: proc(a: ^Audience_Window_State) -> sdlhost.App {
	show_actions_sync(a.window, &a.actions)
	shape_paths_bind(&a.paths, &a.shape_paths)
	return {
		title            = "VisiDeck — Slide Show",
		width            = i32(PRESENT_CANVAS_SIZE.width),
		height           = i32(math.ceil(PRESENT_CANVAS_SIZE.height)),
		user_data        = a,
		canvas           = audience_window_canvas,
		handle           = audience_window_action,
		actions          = a.actions[:],
		on_action        = audience_window_on_action,
		keymap           = DEFAULT_KEYMAP,
		user_keymap_path = a.user_keymap_path,
		on_ready         = audience_window_ready,
		on_fullscreen    = audience_window_fullscreen,
		on_hover         = audience_window_hover,
		pointer_shape    = audience_window_pointer_shape,
		rebuild_handle   = &a.rebuild_handle,
		graphics         = a.graphics[:],
		paths            = a.paths.entries,
		rotations        = a.paths.rotations,
		images           = a.images[:],
		label_styles     = a.label_styles[:],
		styled_texts     = a.styled[:],
		wrap_text_targets = a.wraps[:],
		text_links       = a.links.table[:],
		text_families    = a.families[:],
	}
}

// --- Shared Presenter View Layout & Controls ---

Presenter_Canvas_Target :: struct {
	slide:             Show_Canvas_Target,
	button_styles:     []dagda.Button_Style_Entry,
	button_used:       int,
	scroll_containers: []dagda.Scroll_Container,
	scroll_child:      []dagda.Object_Id,
	a11y_nodes:        []sdlhost.Accessibility_Node,
	a11y_used:         int,
	ids:               []dagda.Object_Id,
	position_buf:      []u8,
	elapsed_buf:       []u8,
	clock_buf:         []u8,
	next_bullets:      ^Bullet_Layout,
	viewport:          dagda.Size,
}

presenter_ctrl_id :: proc(ids: []dagda.Object_Id, ctrl: Presenter_Control) -> dagda.Object_Id {
	return ids[PRES_ID_CONTROLS_BASE + int(ctrl)]
}

presenter_add_gfx :: proc(t: ^Presenter_Canvas_Target, g: sdlhost.Graphic) {
	if t.slide.gfx_used < len(t.slide.graphics) {
		t.slide.graphics[t.slide.gfx_used] = g
		t.slide.gfx_used += 1
	}
}

presenter_add_label_style :: proc(t: ^Presenter_Canvas_Target, id: dagda.Object_Id, style: dagda.Label_Style) {
	if t.slide.style_used < len(t.slide.label_styles) {
		t.slide.label_styles[t.slide.style_used] = {id = id, style = style}
		t.slide.style_used += 1
	}
}

presenter_add_button_style :: proc(t: ^Presenter_Canvas_Target, id: dagda.Object_Id, style: dagda.Button_Style) {
	if t.button_used < len(t.button_styles) {
		t.button_styles[t.button_used] = {id = id, style = style}
		t.button_used += 1
	}
}

presenter_add_a11y :: proc(t: ^Presenter_Canvas_Target, node: sdlhost.Accessibility_Node) {
	if t.a11y_used < len(t.a11y_nodes) {
		t.a11y_nodes[t.a11y_used] = node
		t.a11y_used += 1
	}
}

presenter_btn_style :: proc(fill, hover, pressed, text: dagda.Color, px: f32 = 14) -> dagda.Button_Style {
	return {
		fill          = fill,
		hover         = hover,
		pressed       = pressed,
		border        = PRES_BORDER,
		text          = text,
		corner_radius = 6,
		font_size     = px,
		align         = .Center,
		inset         = 8,
	}
}

// fit_aspect_rect centres the largest 16:9 rectangle inside container.
fit_aspect_rect :: proc(container: dagda.Rect) -> dagda.Rect {
	if container.width <= 0 || container.height <= 0 {
		return {}
	}
	w := container.width
	h := w * 9.0 / 16.0
	if h > container.height {
		h = container.height
		w = h * 16.0 / 9.0
	}
	return {
		x      = container.x + (container.width - w) * 0.5,
		y      = container.y + (container.height - h) * 0.5,
		width  = w,
		height = h,
	}
}

// estimate_wrapped_height estimates a generous scrollable height for speaker
// notes rendered at px inside width avail_w.
estimate_wrapped_height :: proc(text: string, px, avail_w: f32) -> f32 {
	line_h := math.ceil(px * 1.42)
	usable_w := max(f32(80), avail_w - 16)
	avg_char := max(f32(4), px * 0.56)
	chars_per_line := max(f32(8), usable_w / avg_char)
	lines := 0
	start := 0
	for i := 0; i <= len(text); i += 1 {
		at_end := i == len(text)
		if !at_end && text[i] != '\n' {
			continue
		}
		seg_len := i - start
		wrapped := max(1, int(math.ceil(f32(max(1, seg_len)) / chars_per_line)))
		lines += wrapped
		start = i + 1
	}
	return f32(max(1, lines)) * line_h + 24
}

// presenter_control_action handles Presenter View button clicks/activations.
presenter_control_action :: proc(w: ^Window, id: dagda.Object_Id, ids: []dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	for ctrl in Presenter_Control {
		if id != presenter_ctrl_id(ids, ctrl) {
			continue
		}
		if origin == .Driver {
			return false, true
		}
		switch ctrl {
		case .Previous:
			return present_control_available(w, .Previous) && present_step(w, -1), true
		case .Next:
			return present_control_available(w, .Next) && present_step(w, +1), true
		case .Black:
			return present_toggle_blank(w, .Black), true
		case .End_Show:
			return present_exit(w), true
		case .Timer_Pause:
			return present_timer_toggle_pause(w), true
		case .Timer_Reset:
			return present_timer_reset(w), true
		case .Notes_Smaller:
			return present_notes_smaller(w), true
		case .Notes_Larger:
			return present_notes_larger(w), true
		case .Swap_View:
			return present_swap_view(w), true
		}
	}
	return false, false
}

// build_presenter_canvas describes the full Presenter View console into t.
build_presenter_canvas :: proc(w: ^Window, t: ^Presenter_Canvas_Target) -> dagda.Canvas {
	vp := t.viewport
	if vp.width < 480 { vp.width = PRESENTER_DEFAULT_SIZE.width }
	if vp.height < 320 { vp.height = PRESENTER_DEFAULT_SIZE.height }
	index, count := present_place(w)

	// Record current displayed second/minute for the 1s redraw check.
	elapsed_ms := present_elapsed_ms(w)
	w.present.last_shown_sec = elapsed_ms / 1000
	hour, minute, clock_ok := present_wall_clock(w)
	w.present.last_shown_min = clock_ok ? (hour * 60 + minute) : -2

	ids := t.ids
	el := &t.slide

	// 1. Full background & top header bar.
	presenter_add_gfx(t, {id = ids[PRES_ID_BG], fill = PRES_BG})
	el.elements[el.elem_used] = {
		info   = {id = ids[PRES_ID_BG], role = ROLE_PRESENTER_BG},
		kind   = .Rectangle,
		bounds = {0, 0, vp.width, vp.height},
	}
	el.elem_used += 1

	top_h := f32(52)
	presenter_add_gfx(t, {id = ids[PRES_ID_TOPBAR], fill = PRES_SURFACE, stroke = PRES_BORDER, stroke_width = 1})
	el.elements[el.elem_used] = {
		info   = {id = ids[PRES_ID_TOPBAR], role = ROLE_PRESENTER_TOPBAR},
		kind   = .Rectangle,
		bounds = {0, 0, vp.width, top_h},
	}
	el.elem_used += 1

	// Top bar left: Elapsed timer, Pause/Resume, Reset, Wall clock.
	pad := f32(16)
	btn_y := f32(10)
	btn_h := f32(32)
	lx := pad

	elapsed_text := present_format_elapsed(elapsed_ms, t.elapsed_buf)
	elapsed_w := f32(96)
	el.elements[el.elem_used] = {
		info   = {id = ids[PRES_ID_ELAPSED], role = ROLE_PRESENTER_ELAPSED},
		kind   = .Label,
		text   = elapsed_text,
		bounds = {lx, btn_y, elapsed_w, btn_h},
	}
	el.elem_used += 1
	presenter_add_label_style(t, ids[PRES_ID_ELAPSED], {
		box = .None, color = PRES_TEXT, font_size = 18, align = .Left, valign = .Middle,
	})
	presenter_add_a11y(t, {id = ids[PRES_ID_ELAPSED], role = .Label, name = "Elapsed time"})
	lx += elapsed_w + 8

	pause_id := presenter_ctrl_id(ids, .Timer_Pause)
	pause_label := w.present.timer_paused ? "Resume" : "Pause"
	pause_w := f32(78)
	el.elements[el.elem_used] = {
		info   = {id = pause_id, role = ROLE_PRESENTER_TIMER_PAUSE},
		kind   = .Button,
		text   = pause_label,
		bounds = {lx, btn_y, pause_w, btn_h},
	}
	el.elem_used += 1
	presenter_add_button_style(t, pause_id, presenter_btn_style(
		w.present.timer_paused ? PRES_ACCENT : PRES_BTN_FILL,
		w.present.timer_paused ? PRES_ACCENT_HOVER : PRES_BTN_HOVER,
		w.present.timer_paused ? PRES_ACCENT_PRESSED : PRES_BTN_PRESSED,
		PRES_TEXT, 14,
	))
	lx += pause_w + 6

	reset_id := presenter_ctrl_id(ids, .Timer_Reset)
	reset_w := f32(66)
	el.elements[el.elem_used] = {
		info   = {id = reset_id, role = ROLE_PRESENTER_TIMER_RESET},
		kind   = .Button,
		text   = "Reset",
		bounds = {lx, btn_y, reset_w, btn_h},
	}
	el.elem_used += 1
	presenter_add_button_style(t, reset_id, presenter_btn_style(PRES_BTN_FILL, PRES_BTN_HOVER, PRES_BTN_PRESSED, PRES_TEXT, 14))
	lx += reset_w + 16

	clock_text := present_format_clock(hour, minute, clock_ok, t.clock_buf)
	clock_w := f32(68)
	el.elements[el.elem_used] = {
		info   = {id = ids[PRES_ID_CLOCK], role = ROLE_PRESENTER_CLOCK},
		kind   = .Label,
		text   = clock_text,
		bounds = {lx, btn_y, clock_w, btn_h},
	}
	el.elem_used += 1
	presenter_add_label_style(t, ids[PRES_ID_CLOCK], {
		box = .None, color = PRES_TEXT_MUTED, font_size = 16, align = .Left, valign = .Middle,
	})
	presenter_add_a11y(t, {id = ids[PRES_ID_CLOCK], role = .Label, name = "Clock time"})
	lx += clock_w + 16

	// Top bar right: Position, Black Screen, [Audience View in single-display], End Show.
	rx_right := vp.width - pad

	end_id := presenter_ctrl_id(ids, .End_Show)
	end_w := f32(96)
	rx_right -= end_w
	el.elements[el.elem_used] = {
		info   = {id = end_id, role = ROLE_PRESENTER_END_SHOW},
		kind   = .Button,
		text   = "End Show",
		bounds = {rx_right, btn_y, end_w, btn_h},
	}
	el.elem_used += 1
	presenter_add_button_style(t, end_id, presenter_btn_style(PRES_DANGER, PRES_DANGER_HOVER, PRES_DANGER_PRESSED, PRES_TEXT, 14))
	rx_right -= 8

	if !w.present.two_window {
		swap_id := presenter_ctrl_id(ids, .Swap_View)
		swap_w := f32(124)
		rx_right -= swap_w
		el.elements[el.elem_used] = {
			info   = {id = swap_id, role = ROLE_PRESENTER_SWAP_VIEW},
			kind   = .Button,
			text   = "Audience View",
			bounds = {rx_right, btn_y, swap_w, btn_h},
		}
		el.elem_used += 1
		presenter_add_button_style(t, swap_id, presenter_btn_style(PRES_BTN_FILL, PRES_BTN_HOVER, PRES_BTN_PRESSED, PRES_TEXT, 14))
		rx_right -= 8
	}

	black_id := presenter_ctrl_id(ids, .Black)
	black_w := f32(114)
	rx_right -= black_w
	black_on := w.present.blank == .Black
	el.elements[el.elem_used] = {
		info   = {id = black_id, role = ROLE_PRESENTER_BLACK},
		kind   = .Button,
		text   = "Black Screen",
		bounds = {rx_right, btn_y, black_w, btn_h},
	}
	el.elem_used += 1
	presenter_add_button_style(t, black_id, presenter_btn_style(
		black_on ? PRES_ACCENT : PRES_BTN_FILL,
		black_on ? PRES_ACCENT_HOVER : PRES_BTN_HOVER,
		black_on ? PRES_ACCENT_PRESSED : PRES_BTN_PRESSED,
		PRES_TEXT, 14,
	))
	rx_right -= 12

	position := w.present.at_end ? END_POSITION_LABEL : fmt.bprintf(t.position_buf, "%d of %d", index + 1, count)
	pos_w := f32(88)
	rx_right -= pos_w
	el.elements[el.elem_used] = {
		info   = {id = ids[PRES_ID_POSITION], role = ROLE_PRESENTER_POSITION},
		kind   = .Label,
		text   = position,
		bounds = {rx_right, btn_y, pos_w, btn_h},
	}
	el.elem_used += 1
	presenter_add_label_style(t, ids[PRES_ID_POSITION], {
		box = .None, color = PRES_TEXT, font_size = 15, align = .Right, valign = .Middle,
	})

	// Between them: where the audience window is, as Dagda observed it.
	if w.present.two_window && rx_right - 16 - lx > 60 {
		el.elements[el.elem_used] = {
			info   = {id = ids[PRES_ID_AUDIENCE_DISPLAY], role = ROLE_PRESENTER_AUDIENCE_DISPLAY},
			kind   = .Label,
			text   = present_audience_status(w),
			bounds = {lx, btn_y, rx_right - 16 - lx, btn_h},
		}
		el.elem_used += 1
		presenter_add_label_style(t, ids[PRES_ID_AUDIENCE_DISPLAY], {
			box = .None, color = PRES_TEXT_MUTED, font_size = 13, align = .Left, valign = .Middle,
		})
	}

	// 2. Main two-column area.
	gap := f32(16)
	body_top := top_h + 14
	body_bottom := vp.height - pad
	body_h := max(f32(180), body_bottom - body_top)
	left_w := clamp((vp.width - 2 * pad - gap) * 0.58, f32(280), max(f32(280), vp.width - 2 * pad - gap - 260))
	right_x := pad + left_w + gap
	right_w := max(f32(220), vp.width - right_x - pad)

	// --- Left column: Current Slide + Previous / Next navigation ---
	cur_header := "Current Slide"
	if w.present.blank == .Black {
		cur_header = "Current Slide — Black Screen"
	} else if w.present.blank == .White {
		cur_header = "Current Slide — White Screen"
	}
	el.elements[el.elem_used] = {
		info   = {id = ids[PRES_ID_CURRENT_LABEL], role = ROLE_PRESENTER_CURRENT_LABEL},
		kind   = .Label,
		text   = cur_header,
		bounds = {pad, body_top, left_w, 22},
	}
	el.elem_used += 1
	presenter_add_label_style(t, ids[PRES_ID_CURRENT_LABEL], {
		box = .None, color = PRES_TEXT_MUTED, font_size = 13, align = .Left, valign = .Middle,
	})

	nav_h := f32(36)
	nav_y := body_bottom - nav_h
	cur_area := dagda.Rect{pad, body_top + 28, left_w, max(f32(100), nav_y - (body_top + 28) - 14)}
	cur_sheet := fit_slide_ratio(w.doc, cur_area)

	presenter_add_gfx(t, {id = ids[PRES_ID_CURRENT_BORDER], fill = dagda.Color{}, stroke = PRES_BORDER, stroke_width = 1.5, corner_radius = 2})
	el.elements[el.elem_used] = {
		info   = {id = ids[PRES_ID_CURRENT_BORDER]},
		kind   = .Rectangle,
		bounds = {cur_sheet.x - 1.5, cur_sheet.y - 1.5, cur_sheet.width + 3, cur_sheet.height + 3},
	}
	el.elem_used += 1

	if w.present.at_end {
		presenter_add_gfx(t, {id = ids[PRES_ID_CURRENT_SHEET], fill = {0, 0, 0, 255}})
		el.elements[el.elem_used] = {
			info   = {id = ids[PRES_ID_CURRENT_SHEET], role = ROLE_PRESENTER_CURRENT_SLIDE},
			kind   = .Rectangle,
			bounds = cur_sheet,
		}
		el.elem_used += 1
		el.elements[el.elem_used] = {
			info   = {id = ids[PRES_ID_CURRENT_TITLE], role = ROLE_PRESENTER_CURRENT_END},
			kind   = .Label,
			text   = END_OF_SHOW_LABEL,
			bounds = cur_sheet,
		}
		el.elem_used += 1
		presenter_add_label_style(t, ids[PRES_ID_CURRENT_TITLE], {
			box = .None, color = PRESENT_END_COLOR, font_size = max(f32(14), 22 * sheet_wide_width(w.doc, cur_sheet) / PRESENT_SHEET.width), align = .Center, valign = .Middle,
		})
	} else {
		show_render_slide(
			&t.slide,
			w.present.slide,
			cur_sheet,
			ids[PRES_ID_CURRENT_SHEET],
			ids[PRES_ID_CURRENT_TITLE],
			ids[PRES_ID_CURRENT_BODY],
			{ROLE_PRESENTER_CURRENT_SLIDE, ROLE_PRESENTER_CURRENT_TITLE, ROLE_PRESENTER_CURRENT_BODY, ROLE_PRESENTER_CURRENT_BOX, ROLE_PRESENTER_CURRENT_SHAPE_TEXT, ROLE_PRESENTER_CURRENT_PLACEHOLDER},
			t.slide.bullets,
		)
	}

	// Bottom nav buttons centred under current slide.
	prev_id := presenter_ctrl_id(ids, .Previous)
	next_id := presenter_ctrl_id(ids, .Next)
	nav_btn_w := f32(108)
	nav_gap := f32(12)
	nav_x := pad + (left_w - (2 * nav_btn_w + nav_gap)) * 0.5
	prev_avail := present_control_available(w, .Previous)
	el.elements[el.elem_used] = {
		info   = {id = prev_id, role = ROLE_PRESENTER_PREVIOUS},
		kind   = .Button,
		text   = PREVIOUS_LABEL,
		bounds = {nav_x, nav_y, nav_btn_w, nav_h},
	}
	el.elem_used += 1
	presenter_add_button_style(t, prev_id, presenter_btn_style(
		prev_avail ? PRES_BTN_FILL : PRES_SURFACE,
		prev_avail ? PRES_BTN_HOVER : PRES_SURFACE,
		prev_avail ? PRES_BTN_PRESSED : PRES_SURFACE,
		prev_avail ? PRES_TEXT : PRES_TEXT_MUTED,
		14,
	))

	el.elements[el.elem_used] = {
		info   = {id = next_id, role = ROLE_PRESENTER_NEXT},
		kind   = .Button,
		text   = NEXT_LABEL,
		bounds = {nav_x + nav_btn_w + nav_gap, nav_y, nav_btn_w, nav_h},
	}
	el.elem_used += 1
	presenter_add_button_style(t, next_id, presenter_btn_style(PRES_ACCENT, PRES_ACCENT_HOVER, PRES_ACCENT_PRESSED, PRES_TEXT, 14))

	// --- Right column top: Next Slide (or "End of presentation") ---
	next_section_h := max(f32(120), body_h * 0.38)
	el.elements[el.elem_used] = {
		info   = {id = ids[PRES_ID_NEXT_LABEL], role = ROLE_PRESENTER_NEXT_LABEL},
		kind   = .Label,
		text   = "Next Slide",
		bounds = {right_x, body_top, right_w, 22},
	}
	el.elem_used += 1
	presenter_add_label_style(t, ids[PRES_ID_NEXT_LABEL], {
		box = .None, color = PRES_TEXT_MUTED, font_size = 13, align = .Left, valign = .Middle,
	})

	next_area := dagda.Rect{right_x, body_top + 28, right_w, max(f32(80), next_section_h - 32)}
	next_sheet := fit_slide_ratio(w.doc, next_area)
	presenter_add_gfx(t, {id = ids[PRES_ID_NEXT_BORDER], fill = dagda.Color{}, stroke = PRES_BORDER, stroke_width = 1, corner_radius = 2})
	el.elements[el.elem_used] = {
		info   = {id = ids[PRES_ID_NEXT_BORDER]},
		kind   = .Rectangle,
		bounds = {next_sheet.x - 1, next_sheet.y - 1, next_sheet.width + 2, next_sheet.height + 2},
	}
	el.elem_used += 1

	if next_slide_id, has_next := present_next_slide(w); has_next {
		show_render_slide(
			&t.slide,
			next_slide_id,
			next_sheet,
			ids[PRES_ID_NEXT_SHEET],
			ids[PRES_ID_NEXT_TITLE],
			ids[PRES_ID_NEXT_BODY],
			{ROLE_PRESENTER_NEXT_SLIDE, ROLE_PRESENTER_NEXT_TITLE, ROLE_PRESENTER_NEXT_BODY, ROLE_PRESENTER_NEXT_BOX, ROLE_PRESENTER_NEXT_SHAPE_TEXT, ROLE_PRESENTER_NEXT_PLACEHOLDER},
			t.next_bullets,
		)
	} else {
		presenter_add_gfx(t, {id = ids[PRES_ID_NEXT_SHEET], fill = {16, 18, 22, 255}})
		el.elements[el.elem_used] = {
			info   = {id = ids[PRES_ID_NEXT_SHEET], role = ROLE_PRESENTER_NEXT_SLIDE},
			kind   = .Rectangle,
			bounds = next_sheet,
		}
		el.elem_used += 1
		el.elements[el.elem_used] = {
			info   = {id = ids[PRES_ID_NEXT_TITLE], role = ROLE_PRESENTER_NEXT_END},
			kind   = .Label,
			text   = END_OF_PRESENTATION_LABEL,
			bounds = next_sheet,
		}
		el.elem_used += 1
		presenter_add_label_style(t, ids[PRES_ID_NEXT_TITLE], {
			box = .None, color = PRES_TEXT_MUTED, font_size = 16, align = .Center, valign = .Middle,
		})
	}

	// --- Right column bottom: Speaker Notes (scrollable, with A-/A+) ---
	notes_card_y := body_top + next_section_h + 12
	notes_card_h := max(f32(100), body_bottom - notes_card_y)
	presenter_add_gfx(t, {id = ids[PRES_ID_NOTES_CARD], fill = PRES_SURFACE, stroke = PRES_BORDER, stroke_width = 1, corner_radius = 6})
	el.elements[el.elem_used] = {
		info   = {id = ids[PRES_ID_NOTES_CARD], role = ROLE_PRESENTER_NOTES_CARD},
		kind   = .Rectangle,
		bounds = {right_x, notes_card_y, right_w, notes_card_h},
	}
	el.elem_used += 1

	nh_pad := f32(12)
	nh_y := notes_card_y + 8
	nh_h := f32(28)
	sz_btn_w := f32(36)
	larger_id := presenter_ctrl_id(ids, .Notes_Larger)
	smaller_id := presenter_ctrl_id(ids, .Notes_Smaller)
	larger_x := right_x + right_w - nh_pad - sz_btn_w
	smaller_x := larger_x - 6 - sz_btn_w

	el.elements[el.elem_used] = {
		info   = {id = ids[PRES_ID_NOTES_LABEL], role = ROLE_PRESENTER_NOTES_LABEL},
		kind   = .Label,
		text   = "Speaker Notes",
		bounds = {right_x + nh_pad, nh_y, max(f32(60), smaller_x - (right_x + nh_pad) - 8), nh_h},
	}
	el.elem_used += 1
	presenter_add_label_style(t, ids[PRES_ID_NOTES_LABEL], {
		box = .None, color = PRES_TEXT_MUTED, font_size = 13, align = .Left, valign = .Middle,
	})

	notes_px := present_notes_font_px(w)
	can_smaller := notes_px > PRESENTER_NOTES_MIN_PX
	can_larger := notes_px < PRESENTER_NOTES_MAX_PX

	el.elements[el.elem_used] = {
		info   = {id = smaller_id, role = ROLE_PRESENTER_NOTES_SMALLER},
		kind   = .Button,
		text   = "A-",
		bounds = {smaller_x, nh_y, sz_btn_w, nh_h},
	}
	el.elem_used += 1
	presenter_add_button_style(t, smaller_id, presenter_btn_style(
		can_smaller ? PRES_BTN_FILL : PRES_SURFACE,
		can_smaller ? PRES_BTN_HOVER : PRES_SURFACE,
		can_smaller ? PRES_BTN_PRESSED : PRES_SURFACE,
		can_smaller ? PRES_TEXT : PRES_TEXT_MUTED,
		13,
	))
	presenter_add_a11y(t, {id = smaller_id, role = .Button, name = "Smaller notes text"})

	el.elements[el.elem_used] = {
		info   = {id = larger_id, role = ROLE_PRESENTER_NOTES_LARGER},
		kind   = .Button,
		text   = "A+",
		bounds = {larger_x, nh_y, sz_btn_w, nh_h},
	}
	el.elem_used += 1
	presenter_add_button_style(t, larger_id, presenter_btn_style(
		can_larger ? PRES_BTN_FILL : PRES_SURFACE,
		can_larger ? PRES_BTN_HOVER : PRES_SURFACE,
		can_larger ? PRES_BTN_PRESSED : PRES_SURFACE,
		can_larger ? PRES_TEXT : PRES_TEXT_MUTED,
		13,
	))
	presenter_add_a11y(t, {id = larger_id, role = .Button, name = "Larger notes text"})

	notes_vp := dagda.Rect{
		x      = right_x + nh_pad,
		y      = nh_y + nh_h + 8,
		width  = max(f32(60), right_w - 2 * nh_pad),
		height = max(f32(40), notes_card_y + notes_card_h - (nh_y + nh_h + 8) - 10),
	}
	notes_text := ""
	notes_format: deck.Formatting
	has_notes := false
	if !w.present.at_end {
		if s := deck.slide_by_id(w.doc, w.present.slide); s != nil && len(s.notes.text) > 0 {
			notes_text = string(s.notes.text)
			notes_format = s.notes.format
			has_notes = true
		}
	}
	display_notes := has_notes ? notes_text : "No speaker notes"
	est_h := has_notes ? max(notes_vp.height, estimate_wrapped_height(display_notes, notes_px, notes_vp.width)) : notes_vp.height

	notes_id := ids[PRES_ID_NOTES_TEXT]
	el.elements[el.elem_used] = {
		info   = {id = notes_id, role = ROLE_PRESENTER_NOTES},
		kind   = .Label,
		text   = display_notes,
		bounds = {0, 0, notes_vp.width, est_h},
	}
	el.elem_used += 1
	presenter_add_label_style(t, notes_id, {
		box       = .None,
		color     = has_notes ? PRES_TEXT : PRES_TEXT_MUTED,
		font_size = has_notes ? notes_px : 14,
		align     = .Left,
		valign    = .Top,
	})
	if has_notes {
		set_styled_into(w.doc, t.slide.styled, t.slide.families, t.slide.span_storage, t.slide.styled_used, notes_id, notes_format, 1.0, keep_run_sizes = false)
		t.slide.styled_used += 1
	}
	presenter_add_a11y(t, {id = notes_id, role = .Label, name = "Speaker notes"})

	if len(t.scroll_child) > 0 && len(t.scroll_containers) > 0 {
		t.scroll_child[0] = notes_id
		t.scroll_containers[0] = {
			id           = ids[PRES_ID_NOTES_SCROLL],
			role         = ROLE_PRESENTER_NOTES_SCROLL,
			viewport     = notes_vp,
			content_size = {notes_vp.width, est_h},
			child_ids    = t.scroll_child[:1],
		}
	}

	return {size = vp, elements = el.elements[:el.elem_used]}
}

// presenter_canvas_in_editor renders Presenter View inside the editor window
// (single-display mode when swapped with P / present.swap_view).
presenter_canvas_in_editor :: proc(w: ^Window) -> dagda.Canvas {
	vp := w.viewport
	if vp.width <= 0 || vp.height <= 0 {
		vp = PRESENTER_DEFAULT_SIZE
	}
	target := Presenter_Canvas_Target{
		slide = {
			window        = w,
			elements      = w.elements,
			graphics      = w.shapes.graphics,
			images        = w.shapes.images,
			label_styles  = w.label_styles,
			styled        = w.format.styled,
			families      = w.format.families,
			span_storage  = w.span_storage[:],
			aligns        = w.shape_text.aligns[:],
			picture_views = w.shapes.picture_views,
			paths         = &w.shape_paths,
			bullets       = &w.present.bullets,
			box_mask      = w.thumbs.mask,
			text_mask     = w.shape_text.mask,
			footer_texts  = w.footer_texts[:2],
		},
		button_styles     = w.chrome.button_styles,
		scroll_containers = w.chrome.scroll_containers[:],
		scroll_child      = w.present.notes_scroll_child[:],
		a11y_nodes        = w.chrome.a11y_nodes,
		ids               = w.present.presenter_ids[:],
		position_buf      = w.present.position_buf[:],
		elapsed_buf       = w.present.elapsed_buf[:],
		clock_buf         = w.present.clock_buf[:],
		next_bullets      = &w.present.next_bullets,
		viewport          = vp,
	}
	canvas := build_presenter_canvas(w, &target)
	w.chrome.button_styles_used = target.button_used
	w.chrome.a11y_used = target.a11y_used
	if target.slide.gfx_used > THUMB_GRAPHIC_START {
		w.thumbs.graphics_used = max(w.thumbs.graphics_used, target.slide.gfx_used - THUMB_GRAPHIC_START)
	}
	if target.slide.style_used > CHROME_LABELS_START {
		w.chrome.labels_used = max(w.chrome.labels_used, target.slide.style_used - CHROME_LABELS_START)
	}
	return canvas
}

// --- Dedicated Presenter Window ---

presenter_window_destroy :: proc(p: ^Presenter_Window_State) {
	if p == nil {
		return
	}
	if p.tick_timer != 0 {
		sdlhost.cancel_timer(p.tick_timer)
		p.tick_timer = 0
	}
	if p.hide_timer != 0 {
		sdlhost.cancel_timer(p.hide_timer)
		p.hide_timer = 0
	}
	for spans in p.span_storage {
		delete(spans)
	}
	for aligns in p.aligns {
		delete(aligns)
	}
	bullet_layout_destroy(&p.bullets)
	bullet_layout_destroy(&p.next_bullets)
	release_picture_views(&p.picture_views)
	delete(p.user_keymap_path)
	free(p)
}

presenter_window_tick :: proc(data: rawptr, id: sdlhost.Timer_Id) -> bool {
	p := (^Presenter_Window_State)(data)
	if p == nil || p.tick_timer != id {
		return false
	}
	if p.window == nil || !p.window.presenting {
		sdlhost.cancel_timer(id)
		p.tick_timer = 0
		return false
	}
	return present_tick_check(p.window)
}

presenter_window_ready :: proc(ud: rawptr, handle: sdlhost.Rebuild_Handle) {
	p := (^Presenter_Window_State)(ud)
	p.rebuild_handle = handle
	// Start elapsed timer on the presenter window's host clock so both wall
	// time and --driven-clock targeting the presenter window stay aligned.
	present_timer_start(p.window)
	if p.window.present.clock == nil && p.tick_timer == 0 {
		p.tick_timer = sdlhost.set_interval(1000, presenter_window_tick, p)
	}
}

presenter_window_canvas :: proc(ud: rawptr) -> dagda.Canvas {
	p := (^Presenter_Window_State)(ud)
	w := p.window
	show_actions_sync(w, &p.actions)
	if vp, ok := sdlhost.current_viewport(); ok && vp.width > 0 && vp.height > 0 {
		p.viewport = vp
	} else if p.viewport.width <= 0 || p.viewport.height <= 0 {
		p.viewport = PRESENTER_DEFAULT_SIZE
	}
	p.picture_views.frame += 1
	defer prune_picture_views(&p.picture_views)
	for &g in p.graphics { g = {} }
	for &im in p.images { im = {} }
	for &ls in p.label_styles { ls = {} }
	for &bs in p.button_styles { bs = {} }
	for &st in p.styled { st = {} }
	defer sync_wrap_targets(p.styled[:], p.wraps[:])
	for &fm in p.families { fm = {} }
	shape_paths_reset(&p.paths)
	for &sc in p.scroll_containers { sc = {} }
	for &an in p.a11y_nodes { an = {} }
	present_links_reset(&p.links)

	// After an audience display disconnect, the surviving window can swap
	// between Presenter View and Audience View with P / present.swap_view.
	if !w.present.two_window && w.present.view == .Audience {
		return show_audience_canvas(w, p.elements[:], p.graphics[:], p.images[:], p.label_styles[:], p.styled[:], p.families[:], p.span_storage[:], p.aligns[:], &p.picture_views, &p.bullets, p.position_buf[:], !p.fullscreen || p.controls_shown, &p.footer_texts[0], &p.paths, &p.links)
	}

	target := Presenter_Canvas_Target{
		slide = {
			window        = w,
			elements      = p.elements[:],
			graphics      = p.graphics[:],
			images        = p.images[:],
			label_styles  = p.label_styles[:],
			styled        = p.styled[:],
			families      = p.families[:],
			span_storage  = p.span_storage[:],
			aligns        = p.aligns[:],
			picture_views = &p.picture_views,
			paths         = &p.paths,
			bullets       = &p.bullets,
			box_mask      = w.thumbs.mask,
			text_mask     = w.shape_text.mask,
			footer_texts  = p.footer_texts[:],
		},
		button_styles     = p.button_styles[:],
		scroll_containers = p.scroll_containers[:],
		scroll_child      = p.scroll_child[:],
		a11y_nodes        = p.a11y_nodes[:],
		ids               = w.present.presenter_ids[:],
		position_buf      = p.position_buf[:],
		elapsed_buf       = p.elapsed_buf[:],
		clock_buf         = p.clock_buf[:],
		next_bullets      = &p.next_bullets,
		viewport          = p.viewport,
	}
	return build_presenter_canvas(w, &target)
}

presenter_window_action :: proc(ud: rawptr, id: dagda.Object_Id, action: dagda.Action) -> bool {
	if action != .Activate {
		return false
	}
	p := (^Presenter_Window_State)(ud)
	w := p.window
	origin := sdlhost.current_action_origin()
	if origin == .Driver {
		return false
	}
	if !w.present.two_window && w.present.view == .Audience {
		if changed, handled := present_link_action(w, &p.links, id, origin); handled { return changed }
		return show_audience_action(w, id)
	}
	changed, _ := presenter_control_action(w, id, w.present.presenter_ids[:], origin)
	return changed
}

presenter_window_on_action :: proc(ud: rawptr, inv: sdlhost.Action_Invocation) -> bool {
	p := (^Presenter_Window_State)(ud)
	return present_handle_action(p.window, inv)
}

presenter_window_app :: proc(p: ^Presenter_Window_State) -> sdlhost.App {
	show_actions_sync(p.window, &p.actions)
	shape_paths_bind(&p.paths, &p.shape_paths)
	return {
		title               = "VisiDeck — Presenter View",
		width               = i32(PRESENTER_DEFAULT_SIZE.width),
		height              = i32(PRESENTER_DEFAULT_SIZE.height),
		user_data           = p,
		canvas              = presenter_window_canvas,
		handle              = presenter_window_action,
		actions             = p.actions[:],
		on_action           = presenter_window_on_action,
		keymap              = DEFAULT_KEYMAP,
		user_keymap_path    = p.user_keymap_path,
		command_palette     = {enabled = true},
		on_ready            = presenter_window_ready,
		rebuild_handle      = &p.rebuild_handle,
		graphics            = p.graphics[:],
		paths               = p.paths.entries,
		rotations           = p.paths.rotations,
		images              = p.images[:],
		label_styles        = p.label_styles[:],
		button_styles       = p.button_styles[:],
		styled_texts        = p.styled[:],
		wrap_text_targets   = p.wraps[:],
		text_links          = p.links.table[:],
		text_families       = p.families[:],
		scroll_containers   = p.scroll_containers[:],
		accessibility_nodes = p.a11y_nodes[:],
	}
}

// --- Two-Window Lifecycle ---

present_open_two_windows :: proc(w: ^Window, session: ^sdlhost.Window_Session) -> bool {
	editor_on, _ := sdlhost.window_display(session, w.editor_window_id)
	audience_on, presenter_on, ok := present_show_displays(w, editor_on)
	if !ok {
		return false
	}
	pres, pres_err := new(Presenter_Window_State)
	if pres_err != nil {
		return false
	}
	pres.window = w
	pres.viewport = PRESENTER_DEFAULT_SIZE
	pres.user_keymap_path = user_keymap_file()
	w.present.presenter = pres

	if !present_open_audience(w, session, audience_on) {
		w.present.presenter = nil
		presenter_window_destroy(pres)
		return false
	}

	pres_id, pres_handle, pres_ok := sdlhost.open_window_on_display(session, presenter_window_app(pres), presenter_on)
	if !pres_ok {
		w.present.closing_audience_id = w.present.audience_id
		_ = sdlhost.close_window(session, w.present.audience_id, force = true)
		w.present.audience_id = 0
		w.present.presenter = nil
		presenter_window_destroy(pres)
		return false
	}
	pres.rebuild_handle = pres_handle
	w.present.presenter_id = pres_id
	present_note_window_displays(w, session)

	_ = sdlhost.focus_window(session, pres_id)
	return true
}

// present_open_audience opens the audience window on display target, where
// it asks for full screen once ready.
present_open_audience :: proc(w: ^Window, session: ^sdlhost.Window_Session, target: sdlhost.Display_Id) -> bool {
	aud, aud_err := new(Audience_Window_State)
	if aud_err != nil {
		return false
	}
	aud.window = w
	aud.target = target
	aud.user_keymap_path = user_keymap_file()
	w.present.audience = aud
	aud_id, aud_handle, aud_ok := sdlhost.open_window_on_display(session, audience_window_app(aud), target)
	if !aud_ok {
		w.present.audience = nil
		audience_window_destroy(aud)
		return false
	}
	aud.rebuild_handle = aud_handle
	w.present.audience_id = aud_id
	w.present.displays.audience_target = target
	return true
}

// present_reopen_audience brings the audience window back when a display is
// added to a show that fell back to the presenter window.
present_reopen_audience :: proc(w: ^Window, session: ^sdlhost.Window_Session) -> bool {
	if !w.presenting || !w.present.show_windows || w.present.two_window || w.present.audience != nil || w.present.presenter_id == 0 {
		return false
	}
	presenter_on, _ := sdlhost.window_display(session, w.present.presenter_id)
	target, _, ok := present_show_displays(w, presenter_on)
	if !ok || !present_open_audience(w, session, target) {
		return false
	}
	w.present.two_window = true
	w.present.view = .Presenter
	present_note_window_displays(w, session)
	_ = sdlhost.focus_window(session, w.present.presenter_id)
	return true
}

present_close_show_windows :: proc(w: ^Window, session: ^sdlhost.Window_Session) {
	aud_id := w.present.audience_id
	pres_id := w.present.presenter_id
	w.present.audience_id = 0
	w.present.presenter_id = 0

	if session != nil {
		if aud_id != 0 {
			w.present.closing_audience_id = aud_id
			_ = sdlhost.close_window(session, aud_id, force = true)
		}
		if pres_id != 0 {
			w.present.closing_presenter_id = pres_id
			_ = sdlhost.close_window(session, pres_id, force = true)
		}
		// Any state whose window wasn't open can be freed immediately; live
		// windows are freed safely in present_on_window_closed after
		// multi_window_destroy finishes.
		if aud_id == 0 && w.present.audience != nil {
			audience_window_destroy(w.present.audience)
			w.present.audience = nil
		}
		if pres_id == 0 && w.present.presenter != nil {
			presenter_window_destroy(w.present.presenter)
			w.present.presenter = nil
		}
		return
	}
	present_free_show_windows(w)
}

present_free_show_windows :: proc(w: ^Window) {
	if w.present.audience != nil {
		audience_window_destroy(w.present.audience)
		w.present.audience = nil
	}
	if w.present.presenter != nil {
		presenter_window_destroy(w.present.presenter)
		w.present.presenter = nil
	}
}
