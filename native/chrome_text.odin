// Chrome text: the line every row of the chrome is sized from, and text
// centred on it.
//
// Dagda places a single-line label's or button's text with the top of its
// em box at y + (h - px) / 2 and the baseline one ascender below that, so
// it centres the em box, not the line the face draws in. A face with a tall
// ascender sits low: JetBrains Mono's line runs 1.02 em above the baseline
// and 0.30 below it, so at 12 px its capitals sit about 2 px below the
// middle of a row, where Liberation Sans's sit under 1 px low. Rows tuned
// for a sans face also crop the mono face's descenders.
//
// So the chrome measures the line of the face the host draws it in
// (chrome_line: the ascender and descender FreeType gives at that pixel
// size, as Dagda draws with) and sizes its rows from that, and a last pass
// over each frame (chrome_text_canvas) centres that line in every control:
// it moves each single-line chrome label so its line box is centred, and
// paints each styled chrome button's face and text itself, under a
// transparent Dagda button that keeps the text, role, hit area, focus
// ring, accessibility and a trigger's chevron. The ribbon's own buttons
// already work this way. When Dagda centres the line box itself, the pass
// can go.
//
// Dagda clips a label to its bounds, centred on the em box, so text near
// the top of a short control (a colour picker's, above its value bar)
// needs bounds that reach above the control. Labels are hit targets, so
// such a label goes under the buttons it reaches into (chrome_text_put).
package main

import "core:math"
import "dagda:dagda"
import "dagda:dagda/sdlhost"

// Chrome_Line is the line a face draws text in at one pixel size: the
// ascender above the baseline and the descender below it, in whole pixels
// as FreeType rounds them (ascender up, descender down).
Chrome_Line :: struct {
	ascent:  f32,
	descent: f32,
	height:  f32, // ascent + descent
}

CHROME_LINE_CACHE :: 97 // one entry per whole pixel size, 1 to 96

// Liberation Sans's ascender and descender in em, the host's sans face:
// the line when there is no host face to measure, as in unit tests.
CHROME_FALLBACK_ASCENT :: f32(0.905)
CHROME_FALLBACK_DESCENT :: f32(0.212)

// Chrome_Face measures the face the host draws the chrome in: its primary
// font, which is the desktop's interface font while the host follows it.
Chrome_Face :: struct {
	font:     ^sdlhost.Font,
	path:     [DESKTOP_PATH_MAX]u8,
	path_len: int,
	lines:    [CHROME_LINE_CACHE]Chrome_Line,
	// For tests: a face's ascender and descender in em, used instead of a
	// font when ascent is above zero.
	override: [2]f32,
}

// chrome_face_sync follows the host's face, measuring a new one from its
// file when the host has loaded a different one. Outside a builder or a
// host callback there is no host face, and the last one stays.
chrome_face_sync :: proc(w: ^Window) {
	f := &w.chrome.face
	path := sdlhost.default_font_path()
	if path == "" || path == string(f.path[:f.path_len]) || len(path) > len(f.path) { return }
	chrome_face_destroy(w)
	f.path_len = copy(f.path[:], path)
	font := new(sdlhost.Font)
	if sdlhost.font_init_with_paths(font, path) {
		f.font = font
	} else {
		sdlhost.font_destroy(font)
		free(font)
	}
}

chrome_face_destroy :: proc(w: ^Window) {
	f := &w.chrome.face
	if f.font != nil {
		sdlhost.font_destroy(f.font)
		free(f.font)
		f.font = nil
	}
	f.path_len = 0
	f.lines = {}
}

// chrome_line is the line of the chrome's face at px logical pixels.
chrome_line :: proc(w: ^Window, px: f32) -> Chrome_Line {
	f := &w.chrome.face
	size := max(1, int(math.round(px)))
	if size < CHROME_LINE_CACHE && f.lines[size].height > 0 {
		return f.lines[size]
	}
	line: Chrome_Line
	if f.override[0] > 0 {
		line.ascent = math.ceil(f32(size) * f.override[0])
		line.descent = math.ceil(f32(size) * f.override[1])
	} else if f.font != nil && f.font.loaded {
		sdlhost.font_set_size(f.font, u32(size))
		m := f.font.face.size.metrics
		line.ascent = f32(m.ascender) / 64
		line.descent = -f32(m.descender) / 64
	}
	if !(line.ascent > 0) {
		line.ascent = math.ceil(f32(size) * CHROME_FALLBACK_ASCENT)
		line.descent = math.ceil(f32(size) * CHROME_FALLBACK_DESCENT)
	}
	line.descent = max(line.descent, 0)
	line.height = line.ascent + line.descent
	if size < CHROME_LINE_CACHE { f.lines[size] = line }
	return line
}

// chrome_line_h is the height of the chrome face's line at px, in whole
// logical pixels.
chrome_line_h :: proc(w: ^Window, px: f32) -> f32 {
	return math.ceil(chrome_line(w, px).height)
}

// CHROME_GRID is the step the chrome's heights round up to.
CHROME_GRID :: f32(2)

chrome_grid :: proc(v: f32) -> f32 {
	return math.ceil(v / CHROME_GRID) * CHROME_GRID
}

// Dagda paints single-line editable fields at 24 logical pixels (the host's
// text_edit_layout constant) with the em box centred in the field, so a tall
// face's descenders reach (h - 24)/2 + line.height below the top. This is
// the smallest whole-grid height that keeps the whole line inside the box's
// 1 px interior clip.
CHROME_EDIT_FIELD_PX :: f32(24)

chrome_field_h :: proc(w: ^Window) -> f32 {
	line := chrome_line(w, CHROME_EDIT_FIELD_PX)
	need := chrome_grid(2 * (line.height - CHROME_EDIT_FIELD_PX * 0.5 + 1))
	return max(w.chrome.button_h, need)
}

// chrome_text_rect is where a single-line label goes so that Dagda, which
// centres the em box of px in the bounds it is given, centres the line box
// in r instead. The bounds are centred on the em box, as tall as fits in r,
// and never shorter than the line plus Dagda's 1 px interior clip needs, so
// no glyph or descender is cut.
chrome_text_rect :: proc(line: Chrome_Line, r: dagda.Rect, px: f32) -> dagda.Rect {
	top := math.round(r.y + (r.height - line.height) * 0.5) // the line box's top
	mid := top + px * 0.5 // where Dagda will put the em box's middle
	need := max(line.height - px * 0.5, px * 0.5) + 2
	half := max(min(mid - r.y, r.y + r.height - mid), need)
	return {r.x, mid - half, r.width, 2 * half}
}

// --- The pass ---

// CHROME_FACES_CAP is how many buttons a frame paints the face of; past it,
// Dagda paints them as before.
CHROME_FACES_CAP :: 96
// A painted face's parts, each under its button: the face and the text.
CHROME_FACE_PARTS :: 2
// The last chrome label slots, before the one kept for measuring, hold
// the painted faces' text.
CHROME_FACE_LABELS_START :: CHROME_LABELS_START + CHROME_LABELS_CAP - 1

// A part's ID is its button's with high bits set: chrome and deck IDs are
// small counters, so these name nothing else.
chrome_face_part_id :: proc(button: dagda.Object_Id, part: int) -> dagda.Object_Id {
	return button ~ (dagda.Object_Id(0xFACE) << 48 + dagda.Object_Id(part + 1) << 40)
}

// A trigger's chevron takes this much of its trailing end (Dagda's
// DROPDOWN_CHEVRON_W); its text stops there.
CHROME_CHEVRON_ZONE :: f32(22)
// A colour picker's value bar sits 9 points above its bottom (Dagda's
// color_picker_draw_value); its text goes above that.
CHROME_PICKER_BAR :: f32(9)

Chrome_Text_Attach :: struct {
	window: ^Window,
	canvas: sdlhost.Canvas_Proc,
}

chrome_text_attach_state: Chrome_Text_Attach

// chrome_text_attach runs the pass over every frame the app builds, the
// dialogs included, so it wraps the outermost canvas.
chrome_text_attach :: proc(app: ^sdlhost.App, window: ^Window) {
	chrome_text_attach_state = {window = window, canvas = app.canvas}
	app.canvas = chrome_text_canvas
}

chrome_text_canvas :: proc(user_data: rawptr) -> dagda.Canvas {
	base := chrome_text_attach_state.canvas(user_data)
	return chrome_text_apply(chrome_text_attach_state.window, base)
}

// chrome_text_apply centres the chrome's text on its line in one frame:
// single-line labels move, styled buttons get a painted face. Slide
// content (anything the slide zoom scales) and Present's show are left as
// they are.
chrome_text_apply :: proc(w: ^Window, base: dagda.Canvas) -> dagda.Canvas {
	c := &w.chrome
	c.faced_count = 0
	if (w.presenting && !w.present.show_windows) || len(c.faced_out) == 0 { return base }
	out := c.faced_out
	// Room for every element and every part, checked first: the pass
	// restyles the buttons it paints, so it cannot stop half way.
	if len(base.elements) + CHROME_FACE_PARTS * len(c.faced) > len(out) { return base }
	n := 0
	for el in base.elements {
		el := el
		owner := el.bounds
		if chrome_text_is_chrome(w, el.info.id) && !chrome_text_scrolls(w, el.info.id) {
			#partial switch el.kind {
			case .Label:
				chrome_text_center_label(w, &el)
			case .Button:
				chrome_text_face(w, out, &n, &el)
			}
		}
		chrome_text_put(out, &n, el, owner)
	}
	// The parts are chrome: the slide zoom must not scale them.
	if w.zoom.canvas_zoom.scale > 0 {
		z := &w.zoom
		for id in c.faced[:c.faced_count] {
			for part in 0 ..< CHROME_FACE_PARTS {
				if z.chrome_used < len(z.chrome_ids) {
					z.chrome_ids[z.chrome_used] = chrome_face_part_id(id, part)
					z.chrome_used += 1
				}
			}
		}
		z.canvas_zoom.chrome_ids = z.chrome_ids[:z.chrome_used]
	}
	return {size = base.size, elements = out[:n]}
}

// A scroll container's children are moved by its offset, found by id, so
// parts added beside them would stay put: they keep Dagda's own drawing.
chrome_text_scrolls :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	for sc in w.chrome.scroll_containers {
		for child in sc.child_ids {
			if child == id { return true }
		}
	}
	return false
}

// While the slide is zoomed, only what the zoom leaves alone is chrome.
chrome_text_is_chrome :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	z := &w.zoom
	if !(z.canvas_zoom.scale > 0) { return true }
	for cid in z.chrome_ids[:z.chrome_used] {
		if cid == id { return true }
	}
	return false
}

chrome_text_label_style :: proc(w: ^Window, id: dagda.Object_Id) -> (dagda.Label_Style, bool) {
	for entry in w.label_styles[CHROME_LABELS_START:][:min(w.chrome.labels_used, CHROME_LABELS_CAP)] {
		if entry.id == id { return entry.style, true }
	}
	return {}, false
}

// chrome_text_center_label moves a chrome label of one line, drawn without
// a box in the chrome's face, so its line box is centred where its em box
// was. A boxed label keeps its box where it is.
chrome_text_center_label :: proc(w: ^Window, el: ^dagda.Canvas_Element) {
	if el.text == "" || label_text_multiline(el.text) { return }
	style, ok := chrome_text_label_style(w, el.info.id)
	if !ok || (style.box.? or_else .Box) != .None || (style.valign.? or_else .Middle) != .Middle { return }
	px, sized := dagda.label_style_font_size(style)
	if !sized { return }
	for entry in w.chrome.families[:w.chrome.families_used] {
		if entry.id == el.info.id { return } // drawn in the slide's face
	}
	el.bounds = chrome_text_rect(chrome_line(w, px), el.bounds, px)
}

label_text_multiline :: proc(text: string) -> bool {
	for ch in transmute([]u8)text {
		if ch == '\n' || ch == '\r' { return true }
	}
	return false
}

chrome_text_button_style :: proc(w: ^Window, id: dagda.Object_Id) -> ^dagda.Button_Style {
	c := &w.chrome
	for &entry in c.button_styles[:c.button_styles_used] {
		if entry.id == id { return &entry.style }
	}
	return nil
}

// chrome_text_faced reports whether the last frame painted id's face, so a
// change of hover over it needs a new frame.
chrome_text_faced :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	if id == 0 { return false }
	for f in w.chrome.faced[:w.chrome.faced_count] {
		if f == id { return true }
	}
	return false
}

// chrome_text_put adds el to out. A label reaching outside owner, the
// control it belongs to, goes under every earlier button it reaches into,
// so a press there still finds the button; it never goes under a surface
// that holds it whole, which would hide it.
chrome_text_put :: proc(out: []dagda.Canvas_Element, n: ^int, el: dagda.Canvas_Element, owner: dagda.Rect) -> (at: int) {
	at = n^
	b := el.bounds
	if el.kind == .Label && (b.y < owner.y || b.y + b.height > owner.y + owner.height) {
		above := dagda.Rect{b.x, b.y, b.width, max(0, owner.y - b.y)}
		below := dagda.Rect{b.x, owner.y + owner.height, b.width, max(0, b.y + b.height - owner.y - owner.height)}
		for j := n^ - 1; j >= max(0, n^ - CHROME_TEXT_LOOKBACK); j -= 1 {
			e := out[j]
			if e.kind != .Button && e.kind != .Label && chrome_rect_holds(e.bounds, b) { break }
			if e.kind == .Button && (chrome_rects_meet(e.bounds, above) || chrome_rects_meet(e.bounds, below)) { at = j }
		}
	}
	chrome_text_insert(out, n, at, el)
	return
}

chrome_text_insert :: proc(out: []dagda.Canvas_Element, n: ^int, at: int, el: dagda.Canvas_Element) {
	copy(out[at + 1:n^ + 1], out[at:n^])
	out[at] = el
	n^ += 1
}

// How far back chrome_text_put looks: further than any one toolbar,
// dialog or pane emits.
CHROME_TEXT_LOOKBACK :: 160

chrome_rect_holds :: proc(outer, inner: dagda.Rect) -> bool {
	return inner.x >= outer.x && inner.y >= outer.y && inner.x + inner.width <= outer.x + outer.width && inner.y + inner.height <= outer.y + outer.height
}

chrome_rects_meet :: proc(a, b: dagda.Rect) -> bool {
	return a.width > 0 && a.height > 0 && b.width > 0 && b.height > 0 &&
	       a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height
}

// chrome_text_face paints a styled chrome button's face and text into
// out, under the button, and leaves the button itself transparent over
// them but for a trigger's chevron. It paints what Dagda would for the
// button's style and state, with the text's line centred.
chrome_text_face :: proc(w: ^Window, out: []dagda.Canvas_Element, n: ^int, el: ^dagda.Canvas_Element) {
	c := &w.chrome
	if el.text == "" || c.faced_count >= len(c.faced) || label_text_multiline(el.text) { return }
	st := chrome_text_button_style(w, el.info.id)
	if st == nil { return }
	px, sized := st.font_size.?
	if !sized || px <= 1 { return }
	is_dropdown, is_picker, inert := false, false, false
	for d in w.appearance.dropdowns {
		if d.kind != .None && d.id == el.info.id { is_dropdown, inert = true, d.disabled }
	}
	for p in w.appearance.pickers {
		if p.kind != .None && p.id == el.info.id { is_picker, inert = true, p.disabled }
	}
	trigger := is_dropdown || is_picker
	disabled := el.disabled || inert
	t := c.tokens

	fill := st.fill.? or_else dagda.Color{}
	if !disabled && c.hovered_id == el.info.id { fill = st.hover.? or_else fill }
	border := st.border.? or_else dagda.Color{}
	ink := st.text.? or_else t.text
	if disabled {
		fill = st.disabled_fill.? or_else (trigger ? t.surface_sunken : fill)
		border = st.disabled_border.? or_else border
		ink = st.disabled_text.? or_else c.text_disabled
	}
	radius := max(st.corner_radius.? or_else 0, 0)
	r := el.bounds
	ids := [CHROME_FACE_PARTS]dagda.Object_Id{}
	for &id, part in ids { id = chrome_face_part_id(el.info.id, part) }

	// Where the text goes, as Dagda lays it out (button_text_layout).
	text_r := r
	align := st.align.? or_else dagda.Label_H_Align.Center
	inset := max(st.inset.? or_else 12, 0)
	zone_w := min(CHROME_CHEVRON_ZONE, r.width * 0.5)
	if trigger {
		align = .Left
		inset = max(st.inset.? or_else 10, 0)
		text_r.width = max(0, r.width - zone_w)
	}
	if is_picker { text_r.height = max(1, r.height - CHROME_PICKER_BAR) }
	line := chrome_line(w, px)
	label_r := chrome_text_rect(line, text_r, px)
	at := n^
	slot := CHROME_FACE_LABELS_START + c.faced_count
	if slot < len(w.label_styles) - 1 {
		w.label_styles[slot] = {id = ids[1], style = {box = .None, color = ink, font_size = px, align = align, valign = .Middle, inset = inset}}
		at = chrome_text_put(out, n, {info = {id = ids[1]}, kind = .Label, text = el.text, bounds = label_r}, r)
	}
	// The face goes right under its text, wherever that went.
	if fill.a > 0 || border.a > 0 {
		chrome_add_graphic(w, {id = ids[0], fill = fill, stroke = border, stroke_width = border.a > 0 ? 1 : 0, corner_radius = radius})
		chrome_text_insert(out, n, at, {info = {id = ids[0]}, kind = .Rectangle, bounds = r})
	}

	// The button stays for the hit area, focus ring, role, text and
	// accessibility, and shows only a press (and an open trigger's ring).
	pressed := st.pressed.? or_else t.control_pressed
	pressed.a = 110
	st^ = {
		fill            = dagda.Color{},
		hover           = dagda.Color{},
		pressed         = pressed,
		border          = dagda.Color{},
		text            = dagda.Color{},
		corner_radius   = radius,
		font_size       = px,
		align           = st.align,
		inset           = st.inset,
		disabled_fill   = dagda.Color{},
		disabled_border = dagda.Color{},
		disabled_text   = dagda.Color{},
	}
	if trigger {
		// Dagda paints a trigger's chevron in its text colour, alpha or not,
		// so the chevron keeps the ink and Dagda's copy of the text goes to
		// a single pixel, which draws nothing.
		st.text, st.disabled_text, st.font_size = ink, ink, 1
	}
	c.faced[c.faced_count] = el.info.id
	c.faced_count += 1
	return
}
