// Responsive editor chrome: Dagda row/column region layout, dagda/controls
// light & dark tokens, 1x chrome typography scaled by system text_scale,
// ghost/primary button styles, resizable split panes, toolbar focus scopes,
// and placeholder framing.
package main

import "core:fmt"
import "core:math"
import "dagda:dagda"
import "dagda:dagda/controls"
import "dagda:dagda/sdlhost"
import deck "../deck"

DEFAULT_WINDOW_SIZE :: dagda.Size{width = 1180, height = 612}

CONTROL_FONT_BASE :: f32(13)
SMALL_FONT_BASE :: f32(12)
BUTTON_HEIGHT_BASE :: f32(28)
TOOLBAR_HEIGHT_BASE :: f32(40)
STATUS_HEIGHT_BASE :: f32(28)

RAIL_DEFAULT_WIDTH :: f32(220)
RAIL_MIN_WIDTH :: f32(160)
RAIL_MAX_WIDTH :: f32(320)
RAIL_PAD :: f32(12)
THUMB_GAP :: f32(12)

NOTES_DEFAULT_HEIGHT :: f32(96)
NOTES_MIN_HEIGHT :: f32(64)
SPLIT_DIVIDER_HIT :: f32(6)
STAGE_MARGIN :: f32(24)

CHROME_GRAPHICS_CAP :: 64
CHROME_LABELS_CAP :: 64
CHROME_BUTTONS_CAP :: 64
CHROME_A11Y_CAP :: 32
MAX_PLACEHOLDER_DASHES :: 80
PLACEHOLDER_DASH_LEN :: f32(10)
PLACEHOLDER_DASH_GAP :: f32(6)

ROLE_SPLIT_RAIL :: "split.rail"
ROLE_SPLIT_NOTES :: "split.notes"
ROLE_TOOLBAR_LAYOUT :: "toolbar.layout"
ROLE_TOOLBAR_LAYOUT_OPTION :: "toolbar.layout.option"

CHROME_ID_COUNT :: 23 + OUTLINE_PAGE_SIZE + 8 + 4

Split_Drag :: enum {
	None,
	Rail,
	Notes,
}

Chrome_State :: struct {
	tokens:  controls.Tokens,
	palette: dagda.Palette,

	// Scaled chrome metrics for the current frame.
	text_scale:    f32,
	control_px:    f32,
	small_px:      f32,
	button_h:      f32,
	toolbar_row_h: f32,
	status_row_h:  f32,

	// Resizable split state (kept for the session).
	rail_width:   f32,
	notes_height: f32,
	split_drag:   Split_Drag,
	split_press:  dagda.Point,
	split_origin: f32,

	// Computed region rectangles (from dagda.layout_column / layout_row).
	toolbar_rect:   dagda.Rect,
	rail_rect:      dagda.Rect,
	rail_div_rect:  dagda.Rect,
	stage_rect:     dagda.Rect,
	slide_rect:     dagda.Rect,
	notes_div_rect: dagda.Rect,
	notes_rect:     dagda.Rect,
	status_rect:    dagda.Rect,
	rail_shown:     bool,
	toolbar_rows:   int,
	status_rows:    int,

	// Hover feedback for thumbnail cards and filled placeholders.
	hovered_id:          dagda.Object_Id,
	hovered_thumb:       deck.Slide_Id,
	hovered_placeholder: dagda.Object_Id,

	// Allocated chrome element IDs (assigned in sync_view_ids).
	toolbar_bg_id:        dagda.Object_Id,
	toolbar_border_id:    dagda.Object_Id,
	toolbar_div_ids:      [3]dagda.Object_Id,
	layout_btn_id:        dagda.Object_Id,
	layout_chevron_ids:   [2]dagda.Object_Id,
	layout_btn_rect:      dagda.Rect,
	layout_menu_open:     bool,
	layout_popover_id:    dagda.Object_Id,
	layout_option_ids:    [4]dagda.Object_Id,
	rail_bg_id:           dagda.Object_Id,
	rail_divider_id:      dagda.Object_Id,
	rail_divider_line_id: dagda.Object_Id,
	slide_border_id:      dagda.Object_Id,
	notes_bg_id:          dagda.Object_Id,
	notes_divider_id:     dagda.Object_Id,
	notes_divider_line_id: dagda.Object_Id,
	status_bg_id:         dagda.Object_Id,
	status_border_id:     dagda.Object_Id,
	thumb_frame_ids:      [OUTLINE_PAGE_SIZE]dagda.Object_Id,
	placeholder_mask_ids: [2][4]dagda.Object_Id,
	// Base ID for dashed placeholder decorations (disjoint range via dash_base).
	dash_base_id:         dagda.Object_Id,

	// Toolbar focus scopes: History, Slide, Context, Present.
	scope_ids:     [4]dagda.Object_Id,
	scope_members: [4][20]dagda.Object_Id,
	dialog_members: [8]dagda.Object_Id,
	scopes:        [5]dagda.Focus_Scope, // four toolbar groups and the active modal

	// Borrowed per-frame tables for sdlhost.App.
	button_styles:      []dagda.Button_Style_Entry,
	button_styles_used: int,
	a11y_nodes:         []sdlhost.Accessibility_Node,
	a11y_used:          int,
	graphics_used:      int,
	labels_used:        int,
	measure_label_id:   dagda.Object_Id,
}

chrome_init :: proc(w: ^Window, storage: ^Canvas_Storage) {
	c := &w.chrome
	c.rail_width = RAIL_DEFAULT_WIDTH
	c.notes_height = NOTES_DEFAULT_HEIGHT
	c.button_styles = storage.button_styles[:]
	c.a11y_nodes = storage.a11y_nodes[:]
	w.viewport = DEFAULT_WINDOW_SIZE
	chrome_refresh_tokens(w)
}

chrome_view_ids :: proc(w: ^Window, out: []^dagda.Object_Id) -> (n: int) {
	c := &w.chrome
	add :: proc(out: []^dagda.Object_Id, n: ^int, id: ^dagda.Object_Id) {
		out[n^] = id
		n^ += 1
	}
	add(out, &n, &c.toolbar_bg_id)
	add(out, &n, &c.toolbar_border_id)
	for &id in c.toolbar_div_ids { add(out, &n, &id) }
	add(out, &n, &c.layout_btn_id)
	add(out, &n, &c.layout_chevron_ids[0])
	add(out, &n, &c.layout_chevron_ids[1])
	add(out, &n, &c.layout_popover_id)
	for &id in c.layout_option_ids { add(out, &n, &id) }
	add(out, &n, &c.rail_bg_id)
	add(out, &n, &c.rail_divider_id)
	add(out, &n, &c.rail_divider_line_id)
	add(out, &n, &c.slide_border_id)
	add(out, &n, &c.notes_bg_id)
	add(out, &n, &c.notes_divider_id)
	add(out, &n, &c.notes_divider_line_id)
	add(out, &n, &c.status_bg_id)
	add(out, &n, &c.status_border_id)
	add(out, &n, &c.measure_label_id)
	for &id in c.thumb_frame_ids { add(out, &n, &id) }
	for &group in c.placeholder_mask_ids {
		for &id in group { add(out, &n, &id) }
	}
	for &id in c.scope_ids { add(out, &n, &id) }
	return
}

// Allocate a contiguous disjoint block of decoration IDs for empty-placeholder dashes.
chrome_assign_dash_base :: proc(w: ^Window, used: map[dagda.Object_Id]bool) {
	span :: u64(2 * MAX_PLACEHOLDER_DASHES)
	base := w.chrome.dash_base_id
	if base == 0 {
		base = dagda.Object_Id(1 << 40)
	}
	for {
		ok := true
		for i in u64(0) ..< span {
			if used[base + dagda.Object_Id(i)] {
				ok = false
				break
			}
		}
		if ok {
			w.chrome.dash_base_id = base
			return
		}
		base += dagda.Object_Id(span)
	}
}

chrome_refresh_tokens :: proc(w: ^Window) {
	c := &w.chrome
	app := sdlhost.system_appearance()
	scale := app.text_scale
	if !(scale > 0) || math.is_nan(scale) || math.is_inf(scale) {
		scale = 1.0
	}
	scale = clamp(scale, 1.0, dagda.APPEARANCE_MAX_TEXT_SCALE)
	scheme := controls.scheme_for(app)
	hc := app.contrast == .High
	t := controls.tokens(scheme, scale, hc)
	c.tokens = t
	c.text_scale = scale
	c.control_px = CONTROL_FONT_BASE * scale
	c.small_px = SMALL_FONT_BASE * scale
	c.button_h = max(BUTTON_HEIGHT_BASE, math.ceil(c.control_px) + 12)
	c.toolbar_row_h = max(TOOLBAR_HEIGHT_BASE, c.button_h + 12)
	c.status_row_h = max(STATUS_HEIGHT_BASE, math.ceil(c.small_px) + 12)

	pal := controls.palette_of(t)
	pal.sheet = t.sheet
	pal.letterbox = t.sheet
	pal.button_fill = dagda.Color{}
	pal.button_hover = t.hover
	pal.button_pressed = t.control_pressed
	pal.button_border = dagda.Color{}
	pal.button_text = t.text
	c.palette = pal
}

chrome_frame_reset :: proc(w: ^Window) {
	c := &w.chrome
	c.button_styles_used = 0
	c.a11y_used = 0
	c.graphics_used = 0
	c.labels_used = 0
	for &b in c.button_styles { b = {} }
	for &a in c.a11y_nodes { a = {} }
	for &s in c.scopes { s = {} }
	for i in CHROME_GRAPHICS_START ..< len(w.shapes.graphics) {
		w.shapes.graphics[i] = {}
	}
	for i in CHROME_LABELS_START ..< len(w.label_styles) {
		w.label_styles[i] = {}
	}
	chrome_refresh_tokens(w)
}

chrome_add_graphic :: proc(w: ^Window, g: sdlhost.Graphic) {
	c := &w.chrome
	idx := CHROME_GRAPHICS_START + c.graphics_used
	if idx < len(w.shapes.graphics) {
		w.shapes.graphics[idx] = g
		c.graphics_used += 1
	}
}

chrome_add_label_style :: proc(w: ^Window, id: dagda.Object_Id, style: dagda.Label_Style) {
	c := &w.chrome
	idx := CHROME_LABELS_START + c.labels_used
	if idx < len(w.label_styles) - 1 { // reserve final slot for text measurement
		w.label_styles[idx] = {id = id, style = style}
		c.labels_used += 1
	}
}

chrome_add_button_style :: proc(w: ^Window, id: dagda.Object_Id, style: dagda.Button_Style) {
	c := &w.chrome
	if c.button_styles_used < len(c.button_styles) {
		c.button_styles[c.button_styles_used] = {id = id, style = style}
		c.button_styles_used += 1
	}
}

chrome_add_a11y :: proc(w: ^Window, node: sdlhost.Accessibility_Node) {
	c := &w.chrome
	if c.a11y_used < len(c.a11y_nodes) {
		c.a11y_nodes[c.a11y_used] = node
		c.a11y_used += 1
	}
}

// Measure single-line text width at exact logical point size px using the
// host's loaded font when inside a live builder, falling back to a safe
// estimate in headless unit tests.
chrome_measure_text :: proc(w: ^Window, text: string, px: f32) -> f32 {
	if len(text) == 0 {
		return 0
	}
	slot := len(w.label_styles) - 1
	id := w.chrome.measure_label_id
	if id == 0 {
		id = ~dagda.Object_Id(0)
	}
	w.label_styles[slot] = {id = id, style = {font_size = px}}
	sz, ok := sdlhost.measure_canvas_element({info = {id = id}, kind = .Label, text = text})
	w.label_styles[slot] = {}
	if ok && sz.width > 0 {
		// measure_canvas_element_with_font adds 2 * 16 horizontal pad for .Label.
		return max(0, sz.width - 32)
	}
	return math.ceil(f32(len(text)) * px * 0.62)
}

// Style presets matching the spec: one ghost button style and one primary
// (Present) button style, all from dagda/controls tokens.
chrome_ghost_button_style :: proc(w: ^Window, active := false, font_px: f32 = 0) -> dagda.Button_Style {
	t := w.chrome.tokens
	px := font_px > 0 ? font_px : w.chrome.control_px
	if active {
		return {
			fill          = t.selection,
			hover         = t.selection,
			pressed       = t.control_pressed,
			border        = t.high_contrast ? t.accent : dagda.Color{},
			text          = t.selection_text,
			corner_radius = 6,
			font_size     = px,
		}
	}
	return {
		fill          = dagda.Color{},
		hover         = t.hover,
		pressed       = t.control_pressed,
		border        = t.high_contrast ? t.border_strong : dagda.Color{},
		text          = t.text,
		corner_radius = 6,
		font_size     = px,
	}
}

chrome_primary_button_style :: proc(w: ^Window) -> dagda.Button_Style {
	t := w.chrome.tokens
	return {
		fill          = t.accent,
		hover         = t.accent_hover,
		pressed       = t.accent_pressed,
		border        = dagda.Color{},
		text          = t.text_on_accent,
		corner_radius = 6,
		font_size     = w.chrome.control_px,
	}
}

chrome_disabled_label_style :: proc(w: ^Window, font_px: f32 = 0, align := dagda.Label_H_Align.Center) -> dagda.Label_Style {
	t := w.chrome.tokens
	px := font_px > 0 ? font_px : w.chrome.control_px
	return {
		box       = .None,
		color     = t.text_muted,
		font_size = px,
		align     = align,
		valign    = .Middle,
	}
}

// Compute the largest 16:9 slide rectangle centred inside stage with at least
// STAGE_MARGIN (24 px) on every side.
chrome_fit_slide :: proc(stage: dagda.Rect) -> dagda.Rect {
	margin := STAGE_MARGIN
	if stage.width < 2 * margin + 16 {
		margin = max(4, (stage.width - 16) * 0.5)
	}
	if stage.height < 2 * margin + 9 {
		margin = max(4, (stage.height - 9) * 0.5)
	}
	avail_w := max(16, stage.width - 2 * margin)
	avail_h := max(9, stage.height - 2 * margin)
	w := avail_w
	h := w * 9.0 / 16.0
	if h > avail_h {
		h = avail_h
		w = h * 16.0 / 9.0
	}
	return {
		x      = math.floor(stage.x + (stage.width - w) * 0.5),
		y      = math.floor(stage.y + (stage.height - h) * 0.5),
		width  = w,
		height = h,
	}
}

// Compute all top-level window regions using Dagda's layout_column and layout_row.
chrome_compute_layout :: proc(w: ^Window, toolbar_height, status_height: f32) {
	c := &w.chrome
	vp := w.viewport
	if vp.width <= 0 || vp.height <= 0 {
		vp = DEFAULT_WINDOW_SIZE
		w.viewport = vp
	}

	// Hide the thumbnail rail only on ultra-narrow viewports (e.g. 360px verify)
	// where rail + stage cannot both remain usable.
	c.rail_shown = !w.sorter.active && vp.width >= RAIL_MIN_WIDTH + 240
	rail_w := clamp(c.rail_width, RAIL_MIN_WIDTH, min(RAIL_MAX_WIDTH, max(RAIL_MIN_WIDTH, vp.width - 240)))

	// Region indices in the scratch layout canvas:
	// 0: menu bar spacer, 1: toolbar, 2: rail, 3: rail divider,
	// 4: slide stage, 5: notes divider, 6: notes pane, 7: status bar.
	region_els: [8]dagda.Canvas_Element
	scratch := dagda.Canvas{size = vp, elements = region_els[:]}

	body_h_est := max(1, vp.height - MENU_BAR_HEIGHT - toolbar_height - status_height)
	notes_h: f32
	if w.notes_shown && !w.sorter.active {
		min_nh := max(NOTES_MIN_HEIGHT, math.ceil(c.small_px) + 52)
		max_nh := max(min_nh, body_h_est * 0.5)
		notes_h = clamp(c.notes_height, min_nh, max_nh)
	}

	right_children: [3]dagda.Layout_Node
	right_n := 0
	right_children[right_n] = dagda.layout_element(4, grow = 1)
	right_n += 1
	if w.notes_shown && !w.sorter.active {
		right_children[right_n] = dagda.layout_element(5, height = dagda.layout_fixed(SPLIT_DIVIDER_HIT))
		right_n += 1
		right_children[right_n] = dagda.layout_element(6, height = dagda.layout_fixed(notes_h))
		right_n += 1
	}
	right_col := dagda.layout_column(right_children[:right_n], align = .Stretch, grow = 1)

	body_children: [3]dagda.Layout_Node
	body_n := 0
	if c.rail_shown {
		body_children[body_n] = dagda.layout_element(2, width = dagda.layout_fixed(rail_w))
		body_n += 1
		body_children[body_n] = dagda.layout_element(3, width = dagda.layout_fixed(SPLIT_DIVIDER_HIT))
		body_n += 1
	}
	body_children[body_n] = right_col
	body_n += 1
	body_row := dagda.layout_row(body_children[:body_n], align = .Stretch, grow = 1)

	top_children: [4]dagda.Layout_Node
	top_n := 0
	top_children[top_n] = dagda.layout_element(0, height = dagda.layout_fixed(MENU_BAR_HEIGHT))
	top_n += 1
	if toolbar_height > 0 {
		top_children[top_n] = dagda.layout_element(1, height = dagda.layout_fixed(toolbar_height))
		top_n += 1
	}
	top_children[top_n] = body_row
	top_n += 1
	top_children[top_n] = dagda.layout_element(7, height = dagda.layout_fixed(status_height))
	top_n += 1

	root := dagda.layout_column(top_children[:top_n], width = dagda.layout_fixed(vp.width), height = dagda.layout_fixed(vp.height), align = .Stretch)
	_ = dagda.layout_compute(&scratch, root, allocator = context.temp_allocator)

	c.toolbar_rect = toolbar_height > 0 ? region_els[1].bounds : dagda.Rect{0, MENU_BAR_HEIGHT, vp.width, 0}
	c.rail_rect = c.rail_shown ? region_els[2].bounds : dagda.Rect{}
	c.rail_div_rect = c.rail_shown ? region_els[3].bounds : dagda.Rect{}
	c.stage_rect = region_els[4].bounds
	c.notes_div_rect = (w.notes_shown && !w.sorter.active) ? region_els[5].bounds : dagda.Rect{}
	c.notes_rect = (w.notes_shown && !w.sorter.active) ? region_els[6].bounds : dagda.Rect{}
	c.status_rect = region_els[7].bounds
	c.slide_rect = chrome_fit_slide(c.stage_rect)
}

// Emit background surfaces and draggable split-pane dividers for the rail and notes pane.
chrome_backdrop_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	c := &w.chrome
	t := c.tokens
	if c.rail_shown {
		chrome_add_graphic(w, {id = c.rail_bg_id, fill = t.surface})
		out[n] = {info = {id = c.rail_bg_id}, kind = .Rectangle, bounds = c.rail_rect}
		n += 1

		line_x := c.rail_div_rect.x + math.floor(c.rail_div_rect.width * 0.5)
		chrome_add_graphic(w, {id = c.rail_divider_line_id, fill = t.border})
		out[n] = {info = {id = c.rail_divider_line_id}, kind = .Rectangle, bounds = {line_x, c.rail_div_rect.y, 1, c.rail_div_rect.height}}
		n += 1

		out[n] = {info = {id = c.rail_divider_id, role = ROLE_SPLIT_RAIL}, kind = .Button, text = "", bounds = c.rail_div_rect}
		chrome_add_button_style(w, c.rail_divider_id, {
			fill          = dagda.Color{},
			hover         = t.hover,
			pressed       = t.control_pressed,
			border        = dagda.Color{},
			corner_radius = 0,
		})
		chrome_add_a11y(w, {id = c.rail_divider_id, role = .Button, name = "Resize slide list"})
		n += 1
	}
	if w.notes_shown && !w.sorter.active && !w.presenting {
		chrome_add_graphic(w, {id = c.notes_bg_id, fill = t.surface})
		out[n] = {info = {id = c.notes_bg_id}, kind = .Rectangle, bounds = c.notes_rect}
		n += 1

		line_y := c.notes_div_rect.y + math.floor(c.notes_div_rect.height * 0.5)
		chrome_add_graphic(w, {id = c.notes_divider_line_id, fill = t.border})
		out[n] = {info = {id = c.notes_divider_line_id}, kind = .Rectangle, bounds = {c.notes_div_rect.x, line_y, c.notes_div_rect.width, 1}}
		n += 1

		out[n] = {info = {id = c.notes_divider_id, role = ROLE_SPLIT_NOTES}, kind = .Button, text = "", bounds = c.notes_div_rect}
		chrome_add_button_style(w, c.notes_divider_id, {
			fill          = dagda.Color{},
			hover         = t.hover,
			pressed       = t.control_pressed,
			border        = dagda.Color{},
			corner_radius = 0,
		})
		chrome_add_a11y(w, {id = c.notes_divider_id, role = .Button, name = "Resize speaker notes"})
		n += 1
	}
	return n
}

// Emit subtle 1px border around the slide sheet so light slides separate cleanly
// from light chrome backgrounds.
chrome_slide_border_element :: proc(w: ^Window, slide: dagda.Rect, out: []dagda.Canvas_Element) -> int {
	c := &w.chrome
	t := c.tokens
	outer := dagda.Rect{slide.x - 1, slide.y - 1, slide.width + 2, slide.height + 2}
	chrome_add_graphic(w, {id = c.slide_border_id, fill = dagda.Color{}, stroke = t.border_strong, stroke_width = 1})
	out[0] = {info = {id = c.slide_border_id}, kind = .Rectangle, bounds = outer}
	return 1
}

// Emit placeholder border overlays for title (slot 0) and body (slot 1):
// - Focused or box-selected: keep Dagda's focus border / selection frame.
// - Empty unfocused placeholder: mask Dagda's hardcoded dark 1px field outline
//   with slide_bg and paint a light dashed frame on top.
// - Filled unfocused placeholder: mask Dagda's outline with slide_bg (no frame),
//   or with a subtle hover border when hovered.
chrome_placeholder_overlays :: proc(
	w: ^Window,
	s: ^deck.Slide,
	headline: dagda.Object_Id,
	title_bounds, body_bounds: dagda.Rect,
	out: []dagda.Canvas_Element,
) -> (n: int) {
	c := &w.chrome
	p := deck.palette(w.doc.theme)
	slide_bg := p.background
	// Choose subtle hover/dash visibility suited to the slide's own lightness.
	slide_dark := int(slide_bg.r) + int(slide_bg.g) + int(slide_bg.b) < 380
	hover_col := slide_dark ? dagda.Color{130, 142, 164, 255} : dagda.Color{176, 184, 198, 255}
	dash_role := slide_dark ? sdlhost.Decoration_Color_Role.Muted : sdlhost.Decoration_Color_Role.Default

	fields := [2]struct {
		view_id: dagda.Object_Id,
		doc_id:  dagda.Object_Id,
		empty:   bool,
		bounds:  dagda.Rect,
		visible: bool,
	}{
		{headline, s.title.info.id, len(s.title.text) == 0, title_bounds, deck.layer_visible(s, s.title.info.id)},
		{s.body.info.id, s.body.info.id, len(s.body.text) == 0, body_bounds, deck.layer_visible(s, s.body.info.id)},
	}

	for info, slot in fields {
		if !info.visible || info.view_id == 0 {
			continue
		}
		if w.box.selected == info.doc_id {
			continue
		}
		if w.format.selection.active && w.format.selection.id == info.view_id {
			continue
		}
		r := info.bounds
		if r.width < 4 || r.height < 4 {
			continue
		}
		hovered := c.hovered_placeholder == info.view_id
		edge_fill := (!info.empty && hovered) ? hover_col : slide_bg
		// Straddle fractional pixel edges with 2px strips so SDL's 1px RenderRect
		// outline is completely masked at every window size (1180/1920/2560).
		rx0 := math.floor(r.x)
		ry0 := math.floor(r.y)
		rx1 := math.ceil(r.x + r.width)
		ry1 := math.ceil(r.y + r.height)
		edges := [4]dagda.Rect{
			{rx0 - 0.5, ry0 - 0.5, rx1 - rx0 + 1, 2},
			{rx0 - 0.5, ry1 - 1.5, rx1 - rx0 + 1, 2},
			{rx0 - 0.5, ry0 - 0.5, 2, ry1 - ry0 + 1},
			{rx1 - 1.5, ry0 - 0.5, 2, ry1 - ry0 + 1},
		}
		for edge, ei in edges {
			if n >= len(out) { break }
			id := c.placeholder_mask_ids[slot][ei]
			chrome_add_graphic(w, {id = id, fill = edge_fill})
			out[n] = {info = {id = id}, kind = .Rectangle, bounds = edge}
			n += 1
		}
		// Empty placeholders get a light dashed frame (decorations never intercept input).
		if info.empty {
			rw := max(1, rx1 - rx0)
			rh := max(1, ry1 - ry0)
			perim := 2 * (rw + rh)
			dash_len := max(PLACEHOLDER_DASH_LEN, perim / f32(MAX_PLACEHOLDER_DASHES - 8) * 0.6)
			dash_gap := max(PLACEHOLDER_DASH_GAP, dash_len * 0.65)
			step := dash_len + dash_gap
			used := 0
			base := c.dash_base_id + dagda.Object_Id(slot * MAX_PLACEHOLDER_DASHES)
			emit_dash :: proc(out: []dagda.Canvas_Element, n, used: ^int, base: dagda.Object_Id, rect: dagda.Rect) {
				if used^ >= MAX_PLACEHOLDER_DASHES || n^ >= len(out) {
					return
				}
				out[n^] = {info = {id = base + dagda.Object_Id(used^)}, kind = .Frame, bounds = rect}
				used^ += 1
				n^ += 1
			}
			// Top & bottom horizontal dashes.
			for x := rx0; x < rx1; x += step {
				dw := min(dash_len, rx1 - x)
				if dw <= 0 { break }
				emit_dash(out, &n, &used, base, {x, ry0, dw, 1})
				emit_dash(out, &n, &used, base, {x, ry1 - 1, dw, 1})
			}
			// Left & right vertical dashes.
			for y := ry0 + step * 0.5; y < ry1 - 1; y += step {
				dh := min(dash_len, ry1 - 1 - y)
				if dh <= 0 { break }
				emit_dash(out, &n, &used, base, {rx0, y, 1, dh})
				emit_dash(out, &n, &used, base, {rx1 - 1, y, 1, dh})
			}
			_ = dash_role
		}
	}
	return n
}

// Resolve a placeholder border-mask strip ID back to its owning editable field.
chrome_placeholder_for_mask :: proc(w: ^Window, id: dagda.Object_Id) -> (view_id: dagda.Object_Id, ok: bool) {
	if id == 0 { return 0, false }
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil { return 0, false }
	for slot in 0 ..< 2 {
		for mid in w.chrome.placeholder_mask_ids[slot] {
			if mid == id {
				if slot == 0 {
					return headline_id(w, s.title.info.id), true
				}
				return s.body.info.id, true
			}
		}
	}
	return 0, false
}

// Compute edge region for a point on a placeholder's border-mask strip.
chrome_edge_region_for_point :: proc(r: dagda.Rect, p: dagda.Point) -> sdlhost.Edge_Region {
	for region in ([?]sdlhost.Edge_Region{.NW, .NE, .SE, .SW, .N, .E, .S, .W}) {
		if dagda.contains(sdlhost.edge_handle_bounds(r, BOX_HANDLE_SIZE, region), p) {
			return region
		}
	}
	return .Border
}

// Handle pointer drag on the rail and notes split dividers.
chrome_split_pointer :: proc(w: ^Window, ev: sdlhost.Pointer_Event) -> bool {
	c := &w.chrome
	switch ev.phase {
	case .Press:
		if !ev.has_target { return false }
		if ev.target_id == c.rail_divider_id {
			c.split_drag = .Rail
			c.split_press = ev.point
			c.split_origin = c.rail_width
			return true
		}
		if ev.target_id == c.notes_divider_id {
			c.split_drag = .Notes
			c.split_press = ev.point
			c.split_origin = c.notes_height
			return true
		}
		return false
	case .Move, .Release:
		if c.split_drag == .None { return false }
		switch c.split_drag {
		case .Rail:
			max_w := min(RAIL_MAX_WIDTH, max(RAIL_MIN_WIDTH, w.viewport.width - 240))
			c.rail_width = clamp(c.split_origin + (ev.point.x - c.split_press.x), RAIL_MIN_WIDTH, max_w)
		case .Notes:
			body_h := max(1, w.viewport.height - MENU_BAR_HEIGHT - c.toolbar_rect.height - c.status_rect.height)
			min_nh := max(NOTES_MIN_HEIGHT, math.ceil(c.small_px) + 52)
			max_nh := max(min_nh, body_h * 0.5)
			c.notes_height = clamp(c.split_origin - (ev.point.y - c.split_press.y), min_nh, max_nh)
		case .None:
		}
		if ev.phase == .Release {
			c.split_drag = .None
		}
		return true
	case .Cancel:
		if c.split_drag == .None { return false }
		switch c.split_drag {
		case .Rail:  c.rail_width = c.split_origin
		case .Notes: c.notes_height = c.split_origin
		case .None:
		}
		c.split_drag = .None
		return true
	}
	return false
}

// Keyboard resizing when a split divider has focus.
chrome_split_key :: proc(w: ^Window, key: sdlhost.Key, mods: sdlhost.Key_Mods) -> bool {
	if mods != {} { return false }
	path, focused := sdlhost.current_focus_path()
	if !focused || path.count == 0 { return false }
	fid := path.entries[0].id
	c := &w.chrome
	step :: f32(16)
	if fid == c.rail_divider_id {
		max_w := min(RAIL_MAX_WIDTH, max(RAIL_MIN_WIDTH, w.viewport.width - 240))
		if key == .Left {
			c.rail_width = clamp(c.rail_width - step, RAIL_MIN_WIDTH, max_w)
			return true
		}
		if key == .Right {
			c.rail_width = clamp(c.rail_width + step, RAIL_MIN_WIDTH, max_w)
			return true
		}
	}
	if fid == c.notes_divider_id {
		body_h := max(1, w.viewport.height - MENU_BAR_HEIGHT - c.toolbar_rect.height - c.status_rect.height)
		min_nh := max(NOTES_MIN_HEIGHT, math.ceil(c.small_px) + 52)
		max_nh := max(min_nh, body_h * 0.5)
		if key == .Up {
			c.notes_height = clamp(c.notes_height + step, min_nh, max_nh)
			return true
		}
		if key == .Down {
			c.notes_height = clamp(c.notes_height - step, min_nh, max_nh)
			return true
		}
	}
	return false
}

// App.on_appearance callback: tokens refresh on the next frame build.
window_appearance_changed :: proc(user_data: rawptr, _: dagda.System_Appearance) {
	w := (^Window)(user_data)
	chrome_refresh_tokens(w)
}

// App.on_hover callback: routes to Present auto-hide while presenting, and tracks
// thumbnail and placeholder hover states in the editor.
window_hover :: proc(user_data: rawptr, ev: sdlhost.Hover_Event) {
	w := (^Window)(user_data)
	if w.presenting {
		present_hover(user_data, ev)
		return
	}
	c := &w.chrome
	target := ev.has_target ? ev.target_id : 0
	next_thumb: deck.Slide_Id
	next_ph: dagda.Object_Id

	if target != 0 && !w.sorter.active && w.file.prompt == .None {
		if view_id, is_mask := chrome_placeholder_for_mask(w, target); is_mask {
			next_ph = view_id
		} else if s := deck.slide_by_id(w.doc, w.selected); s != nil {
			hl := headline_id(w, s.title.info.id)
			if target == hl || target == s.body.info.id {
				next_ph = target
			}
		}
		// Thumbnail card hover (hit target is s.title.info.id or masked notes/bg).
		if next_ph == 0 {
			if s, f := deck.field_by_id(w.doc, target); f != nil && f == &s.title {
				next_thumb = s.id
			} else if unmasked := target ~ w.thumbs.mask; unmasked != 0 {
				if s, f := deck.field_by_id(w.doc, unmasked); f != nil && f == &s.notes {
					next_thumb = s.id
				} else if s2 := deck.slide_by_id(w.doc, deck.Slide_Id(unmasked)); s2 != nil {
					next_thumb = s2.id
				}
			}
		}
	}

	changed := next_thumb != c.hovered_thumb || next_ph != c.hovered_placeholder
	c.hovered_id = target
	c.hovered_thumb = next_thumb
	c.hovered_placeholder = next_ph
	if changed && w.file.handle.id != 0 {
		_ = sdlhost.request_rebuild(w.file.handle)
	}
}
