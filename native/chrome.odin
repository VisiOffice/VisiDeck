// Responsive editor chrome: Dagda row/column region layout, dagda/controls
// light & dark tokens, 1x chrome typography scaled by system text_scale,
// ghost/primary button styles, resizable split panes, toolbar focus scopes,
// and placeholder framing.
package main

import "core:c"
import "core:fmt"
import "core:math"
import "dagda:dagda"
import "dagda:dagda/controls"
import "dagda:dagda/sdlhost"
import sdl "vendor:sdl3"
import deck "../deck"

DEFAULT_WINDOW_SIZE :: dagda.Size{width = 1180, height = 612}

CONTROL_FONT_BASE :: f32(13)
SMALL_FONT_BASE :: f32(12)
BUTTON_HEIGHT_BASE :: f32(28)
TOOLBAR_HEIGHT_BASE :: f32(40)
STATUS_HEIGHT_BASE :: f32(28)
// Room above and below a control's line of text.
CONTROL_PAD_Y :: f32(6)

RAIL_DEFAULT_WIDTH :: f32(220)
RAIL_MIN_WIDTH :: f32(160)
RAIL_MAX_WIDTH :: f32(320)
RAIL_PAD :: f32(12)
THUMB_GAP :: f32(12)

NOTES_DEFAULT_HEIGHT :: f32(96)
NOTES_MIN_HEIGHT :: f32(64)
SPLIT_DIVIDER_HIT :: f32(6)
STAGE_MARGIN :: f32(24)

CHROME_GRAPHICS_CAP :: deck.MAX_SLIDE_SHAPES + 1 + LAYERS_GRAPHICS + RIBBON_GRAPHICS + 82 + deck.MAX_LAYERS + 2*OUTLINE_PAGE_SIZE + GUIDE_GRAPHIC_COUNT + SNAP_GRAPHIC_COUNT + RULER_GRAPHIC_COUNT + (CHROME_FACE_PARTS - 1) * CHROME_FACES_CAP
CHROME_LABELS_CAP :: 202 + RIBBON_LABELS + SNAP_LABEL_COUNT + RULER_LABEL_CAP + 1
CHROME_BUTTONS_CAP :: LAYERS_BUTTONS + REVIEW_BUTTONS + RIBBON_BUTTONS + 74 + SELECTION_PANE_ROWS + SELECTION_PANE_ROW_CONTROLS
// Dagda looks each element up in the whole accessibility table on every
// frame. Reserve a name for every pane row (including its tree state).
// Auxiliary buttons and named shapes share the optional budget.
CHROME_A11Y_OPTIONAL :: 48
CHROME_A11Y_CAP :: LAYERS_A11Y + REVIEW_A11Y + 112 + RIBBON_A11Y + CHROME_A11Y_OPTIONAL + SELECTION_PANE_ROWS + 2
SELECTION_PANE_SCOPE_INDEX :: 5
PLACEHOLDER_DASH_LEN :: f32(8)
PLACEHOLDER_DASH_GAP :: f32(5)

ROLE_SPLIT_RAIL :: "split.rail"
ROLE_SPLIT_NOTES :: "split.notes"
ROLE_TOOLBAR_LAYOUT :: "toolbar.layout"
ROLE_TOOLBAR_LAYOUT_OPTION :: "toolbar.layout.option"

CHROME_ID_COUNT :: 23 + 3*OUTLINE_PAGE_SIZE + 2 + MAX_LAYOUT_CHOICES

Split_Drag :: enum {
	None,
	Rail,
	Notes,
	Selection_Pane,
}

Chrome_State :: struct {
	tokens:  controls.Tokens,
	palette: dagda.Palette,
	// The text of a command that is not available (desktop.odin).
	text_disabled: dagda.Color,
	// True while following an Omarchy desktop palette (not high contrast).
	omarchy_look:  bool,

	// Scaled chrome metrics for the current frame.
	text_scale:    f32,
	control_px:    f32,
	small_px:      f32,
	button_h:      f32,
	toolbar_row_h: f32,
	status_row_h:  f32,
	// The line of the chrome's face at control_px and small_px
	// (chrome_text.odin): every row is sized from these.
	control_line:  Chrome_Line,
	small_line:    Chrome_Line,
	face:          Chrome_Face,

	// Resizable split state (kept for the session).
	rail_width:           f32,
	notes_height:         f32,
	selection_pane_width: f32,
	split_drag:           Split_Drag,
	split_press:          dagda.Point,
	split_origin:         f32,

	// Computed region rectangles (from dagda.layout_column / layout_row).
	toolbar_rect:            dagda.Rect,
	find_rect:               dagda.Rect,
	rail_rect:               dagda.Rect,
	rail_div_rect:           dagda.Rect,
	stage_rect:              dagda.Rect,
	slide_rect:              dagda.Rect,
	notes_div_rect:          dagda.Rect,
	notes_rect:              dagda.Rect,
	selection_pane_div_rect: dagda.Rect,
	selection_pane_rect:     dagda.Rect,
	status_rect:             dagda.Rect,
	review_rect:             dagda.Rect, // the review bar above the stage (review.odin)
	rail_shown:              bool,
	selection_pane_shown:    bool,
	toolbar_rows:            int,
	status_rows:             int,

	// Hover feedback for thumbnail cards.
	hovered_id:    dagda.Object_Id,
	hovered_thumb: deck.Slide_Id,

	// Optional display-scale override for headless unit tests (0 = query SDL).
	device_scale_override: f32,

	// Allocated chrome element IDs (assigned in sync_view_ids).
	toolbar_bg_id:        dagda.Object_Id,
	toolbar_border_id:    dagda.Object_Id,
	toolbar_div_ids:      [3]dagda.Object_Id,
	layout_btn_id:        dagda.Object_Id,
	layout_chevron_ids:   [2]dagda.Object_Id,
	layout_btn_rect:      dagda.Rect,
	layout_menu_open:     bool,
	layout_popover_id:    dagda.Object_Id,
	layout_option_ids:    [MAX_LAYOUT_CHOICES]dagda.Object_Id,
	rail_bg_id:           dagda.Object_Id,
	rail_divider_id:      dagda.Object_Id,
	rail_divider_line_id: dagda.Object_Id,
	slide_border_id:      dagda.Object_Id,
	notes_bg_id:          dagda.Object_Id,
	notes_divider_id:     dagda.Object_Id,
	notes_divider_line_id: dagda.Object_Id,
	status_bg_id:         dagda.Object_Id,
	status_border_id:     dagda.Object_Id,
	thumb_frame_ids:       [OUTLINE_PAGE_SIZE]dagda.Object_Id,
	// A hidden slide's thumbnail is dimmed and its number struck through.
	thumb_hidden_ids:      [OUTLINE_PAGE_SIZE]dagda.Object_Id,
	thumb_strike_ids:      [OUTLINE_PAGE_SIZE]dagda.Object_Id,
	placeholder_frame_ids: [2]dagda.Object_Id,

	// Toolbar focus scopes: History, Slide, Context, Present, plus modal dialog, Selection Pane, Symbol categories, and Find bar.
	scope_ids:         [4]dagda.Object_Id,
	scope_members:     [4][20]dagda.Object_Id,
	dialog_members:    []dagda.Object_Id,
	scopes:            [RIBBON_SCOPE_BASE + RIBBON_SCOPES + 2]dagda.Focus_Scope, // the last two: review.odin, layers_view.odin
	scroll_containers: [2]dagda.Scroll_Container, // 0: Help shortcuts, 1: Selection Pane list

	// Borrowed per-frame tables for sdlhost.App.
	button_styles:      []dagda.Button_Style_Entry,
	button_styles_used: int,
	a11y_nodes:         []sdlhost.Accessibility_Node,
	a11y_used:          int,
	a11y_optional_used: int,
	graphics_used:      int,
	labels_used:        int,
	measure_label_id:   dagda.Object_Id,
	// Family entries for chrome labels that show the deck's text, after
	// the slide's in text_families.
	families:           []sdlhost.Text_Family_Entry,
	families_used:      int,
	// The pass that centres the chrome's text (chrome_text.odin): its
	// output, and the buttons whose faces it painted this frame.
	faced_out:          []dagda.Canvas_Element,
	faced:              [CHROME_FACES_CAP]dagda.Object_Id,
	faced_count:        int,
}

chrome_init :: proc(w: ^Window, storage: ^Canvas_Storage) {
	c := &w.chrome
	c.rail_width = RAIL_DEFAULT_WIDTH
	c.notes_height = NOTES_DEFAULT_HEIGHT
	c.selection_pane_width = SELECTION_PANE_DEFAULT_WIDTH
	c.button_styles = storage.button_styles[:]
	c.a11y_nodes = storage.a11y_nodes[:]
	c.dialog_members = storage.dialog_members[:]
	c.families = storage.families[LAYER_STYLES:]
	c.faced_out = storage.faced[:]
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
	for &id in c.thumb_hidden_ids { add(out, &n, &id) }
	for &id in c.thumb_strike_ids { add(out, &n, &id) }
	for &id in c.placeholder_frame_ids { add(out, &n, &id) }
	for &id in c.scope_ids { add(out, &n, &id) }
	return
}

chrome_refresh_tokens :: proc(w: ^Window) {
	c := &w.chrome
	app := sdlhost.system_appearance()
	scale := app.text_scale
	if !(scale > 0) || math.is_nan(scale) || math.is_inf(scale) {
		scale = 1.0
	}
	scale = clamp(scale, 1.0, dagda.APPEARANCE_MAX_TEXT_SCALE)
	hc := app.contrast == .High
	// View > Appearance and the desktop's theme (desktop.odin). Taking
	// the watcher's news is one atomic load on a frame without any.
	_ = desktop_take(w)
	content_font_refresh()
	t := desktop_chrome_tokens(w, app, scale, hc)
	c.tokens = t
	c.text_disabled = desktop_disabled_text(w, app, t)
	c.omarchy_look = desktop_omarchy_look(w, app, hc)
	c.text_scale = scale
	// While the host follows the desktop's font, its sizes are the desktop's.
	d := &w.desktop
	c.control_px = (d.follow_font && d.body_px > 0 ? d.body_px : CONTROL_FONT_BASE) * scale
	c.small_px = (d.follow_font && d.small_px > 0 ? d.small_px : SMALL_FONT_BASE) * scale
	// Rows are sized from the face's line, not its pixel size: a face
	// with a tall ascender or deep descender needs more room than its
	// size says (chrome_text.odin).
	chrome_face_sync(w)
	c.control_line = chrome_line(w, c.control_px)
	c.small_line = chrome_line(w, c.small_px)
	c.button_h = max(BUTTON_HEIGHT_BASE, chrome_grid(math.ceil(c.control_line.height) + 2 * CONTROL_PAD_Y))
	c.toolbar_row_h = max(TOOLBAR_HEIGHT_BASE, c.button_h + 12)
	c.status_row_h = max(STATUS_HEIGHT_BASE, chrome_grid(math.ceil(c.small_line.height) + 2 * CONTROL_PAD_Y))

	// Adopt Dagda v0.10.0 host chrome theming (#238) and disabled button tokens (#243):
	// controls.palette_of fills chrome_bar, chrome_surface, chrome_border, chrome_text,
	// chrome_highlight, chrome_highlight_text, accent, and neutral control colours so
	// the menu bar, menus, dropdowns, and colour pickers follow VisiDeck's light/dark tokens.
	pal := controls.palette_of(t)
	pal.sheet = t.sheet
	// The letterbox is only seen around Present's fitted slide, which
	// keeps the system's light/dark whatever the chrome follows.
	pal.letterbox = controls.tokens(controls.scheme_for(app), scale, hc).sheet
	// Leave field_caret unset so Dagda derives the caret from each slide field's
	// own ink colour (e.g. dark caret on a light slide in dark chrome).
	pal.field_caret = nil
	pal.button_disabled_fill = dagda.Color{}
	pal.button_disabled_border = dagda.Color{}
	pal.button_disabled_text = c.text_disabled
	c.palette = pal
}

chrome_frame_reset :: proc(w: ^Window) {
	c := &w.chrome
	c.button_styles_used = 0
	c.a11y_used = 0
	c.a11y_optional_used = 0
	w.selection_pane.a11y_names_used = 0
	c.graphics_used = 0
	c.labels_used = 0
	for &b in c.button_styles { b = {} }
	for &a in c.a11y_nodes { a = {} }
	for &s in c.scopes { s = {} }
	c.scroll_containers = {}
	for i in CHROME_GRAPHICS_START ..< len(w.shapes.graphics) {
		w.shapes.graphics[i] = {}
	}
	for i in CHROME_LABELS_START ..< len(w.label_styles) {
		w.label_styles[i] = {}
	}
	for &entry in c.families { entry = {} }
	c.families_used = 0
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

// A chrome label is drawn in the host's face, the desktop's interface font
// while the host follows it (desktop.odin), unless slide_font is set, as
// for the symbol grid's glyphs, which show the face slides are drawn in.
chrome_add_label_style :: proc(w: ^Window, id: dagda.Object_Id, style: dagda.Label_Style, slide_font := false) {
	c := &w.chrome
	idx := CHROME_LABELS_START + c.labels_used
	// The slots after these hold painted buttons' text (chrome_text.odin),
	// then one for text measurement.
	if idx < CHROME_FACE_LABELS_START {
		w.label_styles[idx] = {id = id, style = style}
		c.labels_used += 1
	}
	if slide_font { chrome_add_slide_family(w, id) }
}

// chrome_add_slide_family names the slide face for a label of slide text
// that names no family of its own, so it is not drawn in the desktop's
// font while the host follows it (content_font.odin).
chrome_add_slide_family :: proc(w: ^Window, id: dagda.Object_Id) {
	c := &w.chrome
	if family := content_family(""); family != "" && c.families_used < len(c.families) {
		c.families[c.families_used] = {id = id, family = family}
		c.families_used += 1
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

// chrome_add_optional_a11y adds a node from the CHROME_A11Y_OPTIONAL budget,
// so it never takes the place of one the window always has.
chrome_add_optional_a11y :: proc(w: ^Window, node: sdlhost.Accessibility_Node) -> bool {
	c := &w.chrome
	if c.a11y_optional_used >= CHROME_A11Y_OPTIONAL { return false }
	c.a11y_optional_used += 1
	chrome_add_a11y(w, node)
	return true
}

// Measure single-line text width at exact logical point size px using the
// host's loaded font when inside a live builder, falling back to a safe
// estimate in headless unit tests. The host's face is the one the chrome
// is drawn in, the desktop's interface font while it follows it.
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

chrome_control_radius :: proc(w: ^Window) -> f32 {
	return w.chrome.omarchy_look ? f32(4) : f32(6)
}

chrome_divider_color :: proc(w: ^Window) -> dagda.Color {
	t := w.chrome.tokens
	return w.chrome.omarchy_look ? desktop_mix(t.border, t.surface, 0.45) : t.border
}

chrome_muted_text :: proc(w: ^Window) -> dagda.Color {
	return w.chrome.omarchy_look ? w.chrome.text_disabled : w.chrome.tokens.text_muted
}

// Style presets matching the spec: ghost, dropdown/picker, and primary (Present)
// button styles, all from dagda/controls tokens with #243 disabled colours.
chrome_ghost_button_style :: proc(w: ^Window, active := false, font_px: f32 = 0) -> dagda.Button_Style {
	t := w.chrome.tokens
	px := font_px > 0 ? font_px : w.chrome.control_px
	r := chrome_control_radius(w)
	if active {
		return {
			fill            = t.selection,
			hover           = t.selection,
			pressed         = t.control_pressed,
			border          = t.high_contrast ? t.accent : dagda.Color{},
			text            = t.selection_text,
			corner_radius   = r,
			font_size       = px,
			disabled_fill   = dagda.Color{},
			disabled_border = dagda.Color{},
			disabled_text   = w.chrome.text_disabled,
		}
	}
	return {
		fill            = dagda.Color{},
		hover           = t.hover,
		pressed         = t.control_pressed,
		border          = t.high_contrast ? t.border_strong : dagda.Color{},
		text            = t.text,
		corner_radius   = r,
		font_size       = px,
		disabled_fill   = dagda.Color{},
		disabled_border = dagda.Color{},
		disabled_text   = w.chrome.text_disabled,
	}
}

chrome_dropdown_button_style :: proc(w: ^Window) -> dagda.Button_Style {
	t := w.chrome.tokens
	disabled_fill := w.chrome.omarchy_look ? desktop_mix(t.surface, t.control, 0.65) : t.surface_sunken
	disabled_border := w.chrome.omarchy_look ? chrome_divider_color(w) : t.border
	return {
		fill            = t.control,
		hover           = t.control_hover,
		pressed         = t.control_pressed,
		border          = t.border,
		text            = t.text,
		corner_radius   = chrome_control_radius(w),
		font_size       = w.chrome.control_px,
		inset           = 8,
		disabled_fill   = disabled_fill,
		disabled_border = disabled_border,
		disabled_text   = w.chrome.text_disabled,
	}
}

chrome_primary_button_style :: proc(w: ^Window) -> dagda.Button_Style {
	t := w.chrome.tokens
	return {
		fill            = t.accent,
		hover           = t.accent_hover,
		pressed         = t.accent_pressed,
		border          = dagda.Color{},
		text            = t.text_on_accent,
		corner_radius   = chrome_control_radius(w),
		font_size       = w.chrome.control_px,
		disabled_fill   = t.surface_sunken,
		disabled_border = dagda.Color{},
		disabled_text   = w.chrome.text_disabled,
	}
}

chrome_disabled_label_style :: proc(w: ^Window, font_px: f32 = 0, align := dagda.Label_H_Align.Center) -> dagda.Label_Style {
	t := w.chrome.tokens
	px := font_px > 0 ? font_px : w.chrome.control_px
	return {
		box       = .None,
		color     = w.chrome.text_disabled,
		font_size = px,
		align     = align,
		valign    = .Middle,
	}
}

// Compute the largest slide rectangle of the deck's shape (16:9 unless the
// deck says otherwise) centred inside stage with at least STAGE_MARGIN
// (24 px) on every side.
chrome_fit_slide :: proc(stage: dagda.Rect, d: ^deck.Deck = nil) -> dagda.Rect {
	across, down := f32(16), f32(9)
	if d != nil { across, down = slide_ratio(d) }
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
	h := w * down / across
	if h > avail_h {
		h = avail_h
		w = h * across / down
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
	c.selection_pane_shown = w.selection_pane.open && !w.sorter.active && !w.presenting && vp.width >= SELECTION_PANE_MIN_WIDTH + 160
	rail_used := c.rail_shown ? (rail_w + SPLIT_DIVIDER_HIT) : f32(0)
	max_sel_w := min(SELECTION_PANE_MAX_WIDTH, max(SELECTION_PANE_MIN_WIDTH, vp.width - rail_used - 200))
	sel_w := clamp(c.selection_pane_width, SELECTION_PANE_MIN_WIDTH, max_sel_w)

	// Region indices in the scratch layout canvas:
	// 0: menu bar spacer, 1: toolbar, 2: rail, 3: rail divider,
	// 4: slide stage, 5: notes divider, 6: notes pane, 7: status bar,
	// 8: selection pane divider, 9: selection pane, 10: find bar.
	region_els: [11]dagda.Canvas_Element
	scratch := dagda.Canvas{size = vp, elements = region_els[:]}

	menu_h := sdlhost.menu_bar_height()
	find_h := find_bar_height(w)
	body_h_est := max(1, vp.height - menu_h - toolbar_height - status_height - find_h)
	notes_h: f32
	if w.notes_shown && !w.sorter.active {
		min_nh := max(NOTES_MIN_HEIGHT, math.ceil(c.small_px) + 52)
		max_nh := max(min_nh, body_h_est * 0.5)
		notes_h = clamp(c.notes_height, min_nh, max_nh)
	}

	right_children: [4]dagda.Layout_Node
	right_n := 0
	if find_h > 0 {
		right_children[right_n] = dagda.layout_element(10, height = dagda.layout_fixed(find_h))
		right_n += 1
	}
	right_children[right_n] = dagda.layout_element(4, grow = 1)
	right_n += 1
	if w.notes_shown && !w.sorter.active {
		right_children[right_n] = dagda.layout_element(5, height = dagda.layout_fixed(SPLIT_DIVIDER_HIT))
		right_n += 1
		right_children[right_n] = dagda.layout_element(6, height = dagda.layout_fixed(notes_h))
		right_n += 1
	}
	right_col := dagda.layout_column(right_children[:right_n], align = .Stretch, grow = 1)

	body_children: [5]dagda.Layout_Node
	body_n := 0
	if c.rail_shown {
		body_children[body_n] = dagda.layout_element(2, width = dagda.layout_fixed(rail_w))
		body_n += 1
		body_children[body_n] = dagda.layout_element(3, width = dagda.layout_fixed(SPLIT_DIVIDER_HIT))
		body_n += 1
	}
	body_children[body_n] = right_col
	body_n += 1
	if c.selection_pane_shown {
		body_children[body_n] = dagda.layout_element(8, width = dagda.layout_fixed(SPLIT_DIVIDER_HIT))
		body_n += 1
		body_children[body_n] = dagda.layout_element(9, width = dagda.layout_fixed(sel_w))
		body_n += 1
	}
	body_row := dagda.layout_row(body_children[:body_n], align = .Stretch, grow = 1)

	top_children: [4]dagda.Layout_Node
	top_n := 0
	top_children[top_n] = dagda.layout_element(0, height = dagda.layout_fixed(menu_h))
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

	c.toolbar_rect = toolbar_height > 0 ? region_els[1].bounds : dagda.Rect{0, menu_h, vp.width, 0}
	c.find_rect = find_h > 0 ? region_els[10].bounds : dagda.Rect{}
	c.rail_rect = c.rail_shown ? region_els[2].bounds : dagda.Rect{}
	c.rail_div_rect = c.rail_shown ? region_els[3].bounds : dagda.Rect{}
	c.stage_rect = region_els[4].bounds
	c.review_rect = {}
	if rh := review_bar_height(w); rh > 0 && c.stage_rect.height > rh + 160 {
		c.review_rect = {c.stage_rect.x, c.stage_rect.y, c.stage_rect.width, rh}
		c.stage_rect.y += rh
		c.stage_rect.height -= rh
	}
	c.notes_div_rect = (w.notes_shown && !w.sorter.active) ? region_els[5].bounds : dagda.Rect{}
	c.notes_rect = (w.notes_shown && !w.sorter.active) ? region_els[6].bounds : dagda.Rect{}
	c.selection_pane_div_rect = c.selection_pane_shown ? region_els[8].bounds : dagda.Rect{}
	c.selection_pane_rect = c.selection_pane_shown ? region_els[9].bounds : dagda.Rect{}
	c.status_rect = region_els[7].bounds
	c.slide_rect = chrome_fit_slide(c.stage_rect, w.doc)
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
	if c.selection_pane_shown && !w.sorter.active && !w.presenting {
		sp := &w.selection_pane
		chrome_add_graphic(w, {id = sp.bg_id, fill = t.surface})
		out[n] = {info = {id = sp.bg_id}, kind = .Rectangle, bounds = c.selection_pane_rect}
		n += 1

		line_x := c.selection_pane_div_rect.x + math.floor(c.selection_pane_div_rect.width * 0.5)
		chrome_add_graphic(w, {id = sp.divider_line_id, fill = t.border})
		out[n] = {info = {id = sp.divider_line_id}, kind = .Rectangle, bounds = {line_x, c.selection_pane_div_rect.y, 1, c.selection_pane_div_rect.height}}
		n += 1

		out[n] = {info = {id = sp.divider_id, role = ROLE_SPLIT_SELECTION_PANE}, kind = .Button, text = "", bounds = c.selection_pane_div_rect}
		chrome_add_button_style(w, sp.divider_id, {
			fill          = dagda.Color{},
			hover         = t.hover,
			pressed       = t.control_pressed,
			border        = dagda.Color{},
			corner_radius = 0,
		})
		chrome_add_a11y(w, {id = sp.divider_id, role = .Button, name = "Resize selection pane"})
		n += 1
	}
	return n
}

// Emit subtle 1px border around the slide sheet so light slides separate cleanly
// from light chrome backgrounds.
chrome_slide_border_element :: proc(w: ^Window, slide: dagda.Rect, out: []dagda.Canvas_Element) -> int {
	c := &w.chrome
	t := c.tokens
	z := zoom_canvas_scale(w)
	pad := 1.0 / z
	outer := dagda.Rect{slide.x - pad, slide.y - pad, slide.width + 2 * pad, slide.height + 2 * pad}
	chrome_add_graphic(w, {id = c.slide_border_id, fill = dagda.Color{}, stroke = t.border_strong, stroke_width = pad})
	out[0] = {info = {id = c.slide_border_id}, kind = .Rectangle, bounds = outer}
	return 1
}

// Query the active SDL window's logical-to-device pixel scale, matching Dagda's
// host_render_scale (output pixels / logical viewport points). Falls back to 1
// when running headless without an SDL window.
chrome_device_scale :: proc(w: ^Window) -> (sx, sy: f32) {
	if w.chrome.device_scale_override > 0 {
		return w.chrome.device_scale_override, w.chrome.device_scale_override
	}
	if w.viewport.width > 0 && w.viewport.height > 0 && sdl.WasInit({.VIDEO}) != {} {
		count: c.int
		wins := sdl.GetWindows(&count)
		if wins != nil {
			defer sdl.free(wins)
			for i in 0 ..< int(count) {
				win := wins[i]
				if win == nil { continue }
				if ren := sdl.GetRenderer(win); ren != nil {
					out_w, out_h: c.int
					if sdl.GetCurrentRenderOutputSize(ren, &out_w, &out_h) && out_w > 0 && out_h > 0 {
						return f32(out_w) / w.viewport.width, f32(out_h) / w.viewport.height
					}
				}
				if d := sdl.GetWindowPixelDensity(win); d > 0 {
					return d, d
				}
			}
		}
	}
	return 1, 1
}

// Snap a nominal logical stroke width to a whole number of device pixels at
// `scale` so all four edges of a frame draw with identical device-pixel
// thickness at 1x, 1.25x, 1.5x and 2x display scale.
chrome_snap_stroke_width :: proc(nominal_px, scale: f32) -> f32 {
	s := scale > 0 ? scale : 1
	dev_px := max(f32(1), math.floor(nominal_px * s + 0.5))
	return dev_px / s
}

// Snap a rectangle's four edges to exact device-pixel boundaries at (sx, sy)
// so 1 px dashed strokes sit squarely on device pixel rows/columns across
// software and GPU renderers.
chrome_snap_rect_device :: proc(r: dagda.Rect, sx, sy: f32) -> dagda.Rect {
	ix := sx > 0 ? sx : 1
	iy := sy > 0 ? sy : 1
	x0 := math.floor(r.x * ix) / ix
	y0 := math.floor(r.y * iy) / iy
	x1 := math.ceil((r.x + r.width) * ix) / ix
	y1 := math.ceil((r.y + r.height) * iy) / iy
	return {x0, y0, max(1 / ix, x1 - x0), max(1 / iy, y1 - y0)}
}

// Emit placeholder frame decorations for title (slot 0) and body (slot 1):
// Dagda #239 drops the hardcoded unfocused text-field border (Field_Editing_Colors.border = {0,0,0,0}),
// so VisiDeck draws its own token-styled .Frame decorations (#240) with zero mask strips,
// matching PowerPoint:
// - Focused or box-selected: skip (focus border / box_decorations accent frame replaces it).
// - Empty and idle: dashed stroke frame using VisiDeck tokens (whole-pixel device stroke).
// - Filled and idle (including hovered): no frame.
chrome_placeholder_overlays :: proc(
	w: ^Window,
	s: ^deck.Slide,
	headline: dagda.Object_Id,
	title_bounds, body_bounds: dagda.Rect,
	out: []dagda.Canvas_Element,
) -> (n: int) {
	c := &w.chrome
	slide_bg := backdrop_color(w.doc, s)
	slide_dark := int(slide_bg.r) + int(slide_bg.g) + int(slide_bg.b) < 380
	// Pick frame tokens matching the slide surface's own lightness (a light slide
	// inside a dark window still needs light-surface border tokens and vice versa).
	slide_tokens := controls.tokens(slide_dark ? .Dark : .Light, c.text_scale, c.tokens.high_contrast)
	dash_col := slide_tokens.border_strong
	if !slide_tokens.high_contrast {
		dash_col = {
			u8((int(slide_tokens.border.r) + int(slide_tokens.border_strong.r)) / 2),
			u8((int(slide_tokens.border.g) + int(slide_tokens.border_strong.g)) / 2),
			u8((int(slide_tokens.border.b) + int(slide_tokens.border_strong.b)) / 2),
			255,
		}
	}
	sx, sy := chrome_device_scale(w)
	z := zoom_canvas_scale(w)
	eff_sx, eff_sy := sx * z, sy * z
	dash_stroke := chrome_snap_stroke_width(1, (eff_sx + eff_sy) * 0.5) / z
	dash_len := PLACEHOLDER_DASH_LEN / z
	dash_gap := PLACEHOLDER_DASH_GAP / z

	fields := [2]struct {
		view_id: dagda.Object_Id,
		doc_id:  dagda.Object_Id,
		empty:   bool,
		bounds:  dagda.Rect,
		visible: bool,
	}{
		{headline, deck.title_field(s).info.id, len(deck.title_field(s).text) == 0, title_bounds, deck.layer_shown(s, deck.title_field(s).info.id)},
		{deck.body_field(s).info.id, deck.body_field(s).info.id, len(deck.body_field(s).text) == 0, body_bounds, deck.layer_shown(s, deck.body_field(s).info.id)},
	}

	for info, slot in fields {
		if !info.visible || info.view_id == 0 || !info.empty {
			continue
		}
		if object_selected(w, info.doc_id) {
			continue
		}
		if w.format.selection.active && w.format.selection.id == info.view_id {
			continue
		}
		r := info.bounds
		if r.width < 4 || r.height < 4 || n >= len(out) {
			continue
		}
		r = chrome_snap_rect_device(r, eff_sx, eff_sy)
		fid := c.placeholder_frame_ids[slot]
		chrome_add_graphic(w, {
			id           = fid,
			stroke       = dash_col,
			stroke_width = dash_stroke,
			dash_length  = dash_len,
			dash_gap     = dash_gap,
		})
		out[n] = {info = {id = fid}, kind = .Frame, bounds = r}
		n += 1
	}
	return n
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
		if ev.target_id == w.selection_pane.divider_id {
			c.split_drag = .Selection_Pane
			c.split_press = ev.point
			c.split_origin = c.selection_pane_width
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
			body_h := max(1, w.viewport.height - sdlhost.menu_bar_height() - c.toolbar_rect.height - c.status_rect.height)
			min_nh := max(NOTES_MIN_HEIGHT, math.ceil(c.small_px) + 52)
			max_nh := max(min_nh, body_h * 0.5)
			c.notes_height = clamp(c.split_origin - (ev.point.y - c.split_press.y), min_nh, max_nh)
		case .Selection_Pane:
			rail_used := c.rail_shown ? (c.rail_rect.width + SPLIT_DIVIDER_HIT) : f32(0)
			max_w := min(SELECTION_PANE_MAX_WIDTH, max(SELECTION_PANE_MIN_WIDTH, w.viewport.width - rail_used - 200))
			c.selection_pane_width = clamp(c.split_origin - (ev.point.x - c.split_press.x), SELECTION_PANE_MIN_WIDTH, max_w)
		case .None:
		}
		if ev.phase == .Release {
			c.split_drag = .None
		}
		return true
	case .Cancel:
		if c.split_drag == .None { return false }
		switch c.split_drag {
		case .Rail:           c.rail_width = c.split_origin
		case .Notes:          c.notes_height = c.split_origin
		case .Selection_Pane: c.selection_pane_width = c.split_origin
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
		body_h := max(1, w.viewport.height - sdlhost.menu_bar_height() - c.toolbar_rect.height - c.status_rect.height)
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
	if fid == w.selection_pane.divider_id {
		rail_used := c.rail_shown ? (c.rail_rect.width + SPLIT_DIVIDER_HIT) : f32(0)
		max_w := min(SELECTION_PANE_MAX_WIDTH, max(SELECTION_PANE_MIN_WIDTH, w.viewport.width - rail_used - 200))
		if key == .Left {
			c.selection_pane_width = clamp(c.selection_pane_width + step, SELECTION_PANE_MIN_WIDTH, max_w)
			return true
		}
		if key == .Right {
			c.selection_pane_width = clamp(c.selection_pane_width - step, SELECTION_PANE_MIN_WIDTH, max_w)
			return true
		}
	}
	return false
}

// App.on_appearance callback: tokens refresh on the next frame build.
// Follow System follows a light/dark or accent change here.
window_appearance_changed :: proc(user_data: rawptr, _: dagda.System_Appearance) {
	w := (^Window)(user_data)
	chrome_refresh_tokens(w)
}

// App.on_hover callback: routes to Present auto-hide while presenting, and tracks
// thumbnail hover state in the editor.
window_hover :: proc(user_data: rawptr, ev: sdlhost.Hover_Event) {
	w := (^Window)(user_data)
	if w.presenting {
		present_hover(user_data, ev)
		return
	}
	c := &w.chrome
	target := ev.has_target ? ev.target_id : 0
	next_thumb: deck.Slide_Id

	if target != 0 && !w.sorter.active && w.file.prompt == .None {
		// Thumbnail card hover (hit target is the title ID or masked notes/bg).
		if s, f := deck.field_by_id(w.doc, target); f != nil && f == deck.title_field(s) {
			next_thumb = s.id
		} else if unmasked := target ~ w.thumbs.mask; unmasked != 0 {
			if s, f := deck.field_by_id(w.doc, unmasked); f != nil && f == &s.notes {
				next_thumb = s.id
			} else if s2 := deck.slide_by_id(w.doc, deck.Slide_Id(unmasked)); s2 != nil {
				next_thumb = s2.id
			}
		}
	}

	changed := next_thumb != c.hovered_thumb
	// A ribbon button draws its own hover beneath it.
	if target != c.hovered_id && w.layout == .Ribbon && (ribbon_is_control(w, target) || ribbon_is_control(w, c.hovered_id)) {
		changed = true
	}
	// So does a button whose face the chrome paints (chrome_text.odin).
	if target != c.hovered_id && (chrome_text_faced(w, target) || chrome_text_faced(w, c.hovered_id)) {
		changed = true
	}
	if review_hover(w, target) { changed = true }
	if layers_hover(w, target) { changed = true }
	c.hovered_id = target
	c.hovered_thumb = next_thumb
	if changed && w.file.handle.id != 0 {
		_ = sdlhost.request_rebuild(w.file.handle)
	}
}
