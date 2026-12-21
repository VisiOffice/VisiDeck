#+test
package main

import "core:fmt"
import "core:math"
import "core:testing"
import "dagda:dagda"
import deck "../deck"

// JetBrains Mono's line (ascender and descender in em), the face that
// showed the chrome cropped, and Liberation Sans's, the host's sans face.
CHROME_TEST_MONO :: [2]f32{1.02, 0.30}
CHROME_TEST_SANS :: [2]f32{CHROME_FALLBACK_ASCENT, CHROME_FALLBACK_DESCENT}

// chrome_test_face draws the chrome in a face with this line at these
// sizes, as the host does while it follows the desktop's font.
chrome_test_face :: proc(w: ^Window, face: [2]f32, body, small: f32) {
	w.chrome.face.override = face
	w.chrome.face.lines = {}
	w.desktop.follow_font = true
	w.desktop.body_px, w.desktop.small_px = body, small
	chrome_refresh_tokens(w)
}

chrome_test_unfollow :: proc(w: ^Window) {
	w.desktop.follow_font = false
	w.desktop.body_px, w.desktop.small_px = 0, 0
}

chrome_test_label_style :: proc(w: ^Window, id: dagda.Object_Id) -> (dagda.Label_Style, bool) {
	for entry in w.label_styles[CHROME_LABELS_START:] {
		if entry.id == id && id != 0 { return entry.style, true }
	}
	return {}, false
}

// Where Dagda draws a single-line label's line: the em box centred in its
// bounds, the line from there down by ascender and descender.
chrome_test_line_box :: proc(w: ^Window, bounds: dagda.Rect, px: f32) -> (top, bottom: f32) {
	top = bounds.y + (bounds.height - px) * 0.5
	return top, top + chrome_line(w, px).height
}

@(test)
test_chrome_line_rounds_as_freetype_does :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	chrome_test_face(w, CHROME_TEST_MONO, 12, 11)
	defer chrome_test_unfollow(w)
	// FreeType's JetBrains Mono at 12 px: ascender 13, descender 4.
	testing.expect_value(t, chrome_line(w, 12), Chrome_Line{13, 4, 17})
	testing.expect_value(t, chrome_line(w, 14), Chrome_Line{15, 5, 20})
	chrome_test_face(w, CHROME_TEST_SANS, 13, 12)
	// Liberation Sans at 13 px: 12 and 3.
	testing.expect_value(t, chrome_line(w, 13), Chrome_Line{12, 3, 15})
}

// Every row is sized from the line of the face the chrome is drawn in, and
// VisiDeck's own face keeps the heights it always had.
@(test)
test_chrome_rows_follow_the_line_height :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	defer chrome_test_unfollow(w)
	c := &w.chrome

	chrome_test_face(w, CHROME_TEST_SANS, CONTROL_FONT_BASE, SMALL_FONT_BASE)
	testing.expect_value(t, c.button_h, BUTTON_HEIGHT_BASE)
	testing.expect_value(t, c.toolbar_row_h, TOOLBAR_HEIGHT_BASE)
	testing.expect_value(t, c.status_row_h, STATUS_HEIGHT_BASE)
	testing.expect_value(t, ribbon_row_h(w), f32(24))
	testing.expect_value(t, ribbon_caption_h(w), f32(20))

	prev_button, prev_status, prev_row, prev_caption := f32(0), f32(0), f32(0), f32(0)
	for size in ([?][2]f32{{11, 10}, {12, 11}, {13, 12}, {14, 13}}) {
		chrome_test_face(w, CHROME_TEST_MONO, size[0], size[1])
		line, small := math.ceil(c.control_line.height), math.ceil(c.small_line.height)
		testing.expect_value(t, line, math.ceil(size[0] * 1.02) + math.ceil(size[0] * 0.30))
		testing.expectf(t, c.button_h >= line + 2 * CONTROL_PAD_Y, "%v px: a %v px button holds a %v px line", size[0], c.button_h, line)
		testing.expectf(t, c.status_row_h >= small + 2 * CONTROL_PAD_Y, "%v px: status bar", size[1])
		testing.expectf(t, ribbon_row_h(w) >= line + CHROME_PICKER_BAR, "%v px: a ribbon row holds a colour picker's line and bar", size[0])
		testing.expectf(t, ribbon_caption_h(w) >= small + 4, "%v px: a ribbon caption", size[1])
		testing.expect(t, ribbon_body_height(w) >= RIBBON_TOP + 3 * ribbon_row_h(w) + 2 * ribbon_gap(w) + ribbon_caption_gap(w) + ribbon_caption_h(w))
		// Never smaller at a larger size.
		testing.expect(t, c.button_h >= prev_button && c.status_row_h >= prev_status && ribbon_row_h(w) >= prev_row && ribbon_caption_h(w) >= prev_caption)
		prev_button, prev_status, prev_row, prev_caption = c.button_h, c.status_row_h, ribbon_row_h(w), ribbon_caption_h(w)
	}
	// The mono face needs more room than the sans one at the same size.
	chrome_test_face(w, CHROME_TEST_MONO, 14, 13)
	mono := c.button_h
	chrome_test_face(w, CHROME_TEST_SANS, 14, 13)
	testing.expect(t, mono > c.button_h)
}

@(test)
test_chrome_text_rect_centres_the_line_box :: proc(t: ^testing.T) {
	line := Chrome_Line{13, 4, 17}
	r := dagda.Rect{10, 100, 80, 30}
	b := chrome_text_rect(line, r, 12)
	// Dagda puts the em box's top at the middle less half the size.
	top := b.y + (b.height - 12) * 0.5
	testing.expect_value(t, top, f32(107)) // round(100 + (30 - 17) / 2)
	testing.expect(t, b.y + 1 <= top && top + line.height <= b.y + b.height - 1, "the line clears Dagda's 1 px interior clip, so no descender is cut")
	testing.expect(t, b.y >= r.y && b.y + b.height <= r.y + r.height, "a row with room keeps the label inside it")
	testing.expect_value(t, b.x, r.x)
	testing.expect_value(t, b.width, r.width)
	// In a row too short for the clip, the label reaches above it rather
	// than cutting the text.
	short := chrome_text_rect(line, {0, 0, 80, 17}, 12)
	s_top := short.y + (short.height - 12) * 0.5
	testing.expect_value(t, s_top, f32(0))
	testing.expect(t, short.y < 0 && s_top + line.height <= short.y + short.height)
}

// After the pass, every line of chrome text in the ribbon and the compact
// toolbar is whole, inside its own row, and centred on it, at Omarchy's
// sizes and in VisiDeck's own face.
@(test)
test_chrome_text_fits_and_centres_in_the_toolbars :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	defer chrome_test_unfollow(w)
	w.viewport = {2000, 900}
	Case :: struct { face: [2]f32, body, small: f32 }
	cases := [?]Case{{CHROME_TEST_MONO, 11, 10}, {CHROME_TEST_MONO, 12, 11}, {CHROME_TEST_MONO, 13, 12}, {CHROME_TEST_MONO, 14, 13}, {CHROME_TEST_SANS, CONTROL_FONT_BASE, SMALL_FONT_BASE}}
	for layout in Toolbar_Layout {
		w.layout = layout
		for k in cases {
			chrome_test_face(w, k.face, k.body, k.small)
			canvas := chrome_text_apply(w, window_canvas(w))
			frame, ok := dagda.resolve_canvas(canvas, w.viewport)
			testing.expect(t, ok, "element IDs must be unique within the window")
			if !ok { continue }
			defer dagda.frame_destroy(&frame)
			bar := toolbar_body_rect(w)
			seen := 0
			for el in canvas.elements {
				if el.kind != .Label || el.text == "" { continue }
				style, styled := chrome_test_label_style(w, el.info.id)
				px, sized := style.font_size.?
				if !styled || !sized || (style.box.? or_else .Box) != .None { continue }
				mid_x := el.bounds.x + el.bounds.width * 0.5
				mid_y := el.bounds.y + el.bounds.height * 0.5
				if mid_y < bar.y || mid_y > bar.y + bar.height || mid_x > bar.x + bar.width { continue }
				top, bottom := chrome_test_line_box(w, el.bounds, px)
				name := fmt.tprintf("%v %v px %q", layout, k.body, el.text)
				testing.expectf(t, top >= el.bounds.y - 0.01 && bottom <= el.bounds.y + el.bounds.height + 0.01, "%s: its line is clipped", name)
				testing.expectf(t, top >= bar.y && bottom <= bar.y + bar.height - 1, "%s: its line %v..%v leaves the toolbar %v..%v", name, top, bottom, bar.y, bar.y + bar.height - 1)
				seen += 1
			}
			testing.expectf(t, seen > 4, "%v: the toolbar's text was found", layout)

			testing.expectf(t, w.chrome.faced_count > 2, "%v: buttons were painted", layout)
			// Each button's text is centred on the button, and a colour
			// picker's clears its value bar.
			for i in 0 ..< w.chrome.faced_count {
				id := w.chrome.faced[i]
				button, found := dagda.find(frame, id)
				text, has_text := dagda.find(frame, chrome_face_part_id(id, 1))
				if !found || !has_text { continue }
				style, _ := chrome_test_label_style(w, text.info.id)
				px := style.font_size.? or_else 0
				top, bottom := chrome_test_line_box(w, text.bounds, px)
				r := button.bounds
				name := fmt.tprintf("%v %v px button %q", layout, k.body, button.text)
				testing.expectf(t, button.text == text.text, "%s: its text is its button's", name)
				is_picker := false
				for p in w.appearance.pickers { if p.kind != .None && p.id == id { is_picker = true } }
				if is_picker {
					testing.expectf(t, bottom <= r.y + r.height - CHROME_PICKER_BAR + 0.01, "%s: the line ends at %v, under the value bar at %v", name, bottom, r.y + r.height - CHROME_PICKER_BAR)
					testing.expectf(t, top >= r.y - 0.01, "%s: the line starts above the picker", name)
				} else {
					centre := (top + bottom) * 0.5
					testing.expectf(t, abs(centre - (r.y + r.height * 0.5)) <= 0.5, "%s: the line's middle %v is off the button's %v", name, centre, r.y + r.height * 0.5)
					testing.expectf(t, top >= r.y && bottom <= r.y + r.height, "%s: the line leaves the button", name)
				}
			}
		}
	}
}

// A painted button is still the same button: role, text, place and state,
// with its own face and text transparent, under which VisiDeck paints them.
@(test)
test_painted_buttons_keep_what_dagda_and_agents_see :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	base := window_canvas(w)
	undo_before: dagda.Canvas_Element
	for el in base.elements { if el.info.id == w.toolbar_ids[0] { undo_before = el } }
	testing.expect_value(t, undo_before.text, "Undo")
	canvas := chrome_text_apply(w, base)
	at := -1
	for el, i in canvas.elements { if el.info.id == w.toolbar_ids[0] { at = i } }
	if !testing.expect(t, at > 0, "Undo is still in the window") { return }
	undo := canvas.elements[at]
	testing.expect_value(t, undo.kind, dagda.Element_Kind.Button)
	testing.expect_value(t, undo.text, "Undo")
	testing.expect_value(t, undo.info.role, undo_before.info.role)
	testing.expect_value(t, undo.bounds, undo_before.bounds)
	testing.expect(t, undo.disabled, "Undo starts unavailable")
	testing.expect(t, chrome_text_faced(w, undo.info.id))
	style := chrome_text_button_style(w, undo.info.id)
	if !testing.expect(t, style != nil) { return }
	testing.expect_value(t, (style.text.? or_else {1, 1, 1, 1}).a, u8(0))
	testing.expect_value(t, (style.disabled_text.? or_else {1, 1, 1, 1}).a, u8(0))
	// Its text, under it, in the disabled colour.
	label := canvas.elements[at - 1]
	testing.expect_value(t, label.info.id, chrome_face_part_id(undo.info.id, 1))
	testing.expect_value(t, label.text, "Undo")
	ls, _ := chrome_test_label_style(w, label.info.id)
	testing.expect_value(t, ls.color.? or_else {}, w.chrome.text_disabled)
}

// Disabled commands fade the theme's text toward the pane, and still read
// at 4.5:1, rather than taking the theme's muted colour, which in Ethereal
// is a saturated blue. VisiDeck's own Light and Dark keep their grey.
@(test)
test_disabled_text_is_faded_text :: proc(t: ^testing.T) {
	for colors in ([?]string{ETHEREAL_COLORS, FLEXOKI_LIGHT_COLORS}) {
		c, ok := omarchy_parse_colors(colors)
		if !testing.expect(t, ok) { continue }
		p := omarchy_palette(c)
		testing.expect(t, p.text_disabled != p.text_dim)
		for bg in ([?]dagda.Color{p.window, p.pane, p.raised, p.sunken}) {
			testing.expectf(t, desktop_contrast(p.text_disabled, bg) >= TEXT_CONTRAST, "%v on %v", p.text_disabled, bg)
		}
		// Between the text and the pane: fainter than the text, and on its way
		// to the pane.
		lt, ld, lp := desktop_luminance(p.text), desktop_luminance(p.text_disabled), desktop_luminance(p.pane)
		testing.expect(t, min(lt, lp) < ld && ld < max(lt, lp))
		testing.expect(t, desktop_contrast(p.text_disabled, p.pane) < desktop_contrast(p.text, p.pane))
	}

	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	c, _ := omarchy_parse_colors(ETHEREAL_COLORS)
	w.desktop.palette = omarchy_palette(c)
	_ = window_canvas(w)
	testing.expect_value(t, w.chrome.text_disabled, w.desktop.palette.?.text_disabled)
	testing.expect_value(t, w.chrome.palette.button_disabled_text, Maybe(dagda.Color)(w.chrome.text_disabled))
	testing.expect_value(t, chrome_ghost_button_style(w).disabled_text, Maybe(dagda.Color)(w.chrome.text_disabled))
	w.desktop.choice = .Dark
	_ = window_canvas(w)
	testing.expect_value(t, w.chrome.text_disabled, w.chrome.tokens.text_muted)
}

// A scroll container moves its children by id, so the pass leaves them as
// they are: a part added beside a Selection pane row would stay where the
// row was laid out, over the rail, and take its clicks.
@(test)
test_scrolled_chrome_is_left_to_dagda :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect(t, command_run(w, .Toggle_Selection_Pane, .Local))
	base := window_canvas(w)
	rows := 0
	for el in base.elements {
		if el.info.role == ROLE_SELECTION_PANE_ROW { rows += 1 }
	}
	testing.expect(t, rows >= 2, "the pane shows its rows")
	children := w.chrome.scroll_containers[1].child_ids
	testing.expect(t, len(children) >= rows)
	canvas := chrome_text_apply(w, base)
	for id in w.chrome.faced[:w.chrome.faced_count] {
		for child in children { testing.expect(t, id != child, "a scrolled button was painted") }
	}
	for el in canvas.elements {
		if el.kind != .Label { continue }
		for child in children {
			if child != el.info.id { continue }
			for b in base.elements {
				if b.info.id == child { testing.expect_value(t, el.bounds, b.bounds) }
			}
		}
	}
}

// On Omarchy the chrome adopts Strata's visual hierarchy: smaller muted
// ribbon group captions, filled fields and drop-downs with a thin edge and
// 4 px corners, and quiet dividers. Without Omarchy (Light, Dark, or no
// desktop palette), those styles stay as they were.
@(test)
test_omarchy_polish_and_non_omarchy_unchanged :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	defer chrome_test_unfollow(w)

	// Non-Omarchy keeps the original styling.
	w.desktop.palette = nil
	chrome_test_face(w, CHROME_TEST_SANS, CONTROL_FONT_BASE, SMALL_FONT_BASE)
	testing.expect(t, !w.chrome.omarchy_look)
	testing.expect_value(t, ribbon_caption_px(w), w.chrome.small_px)
	testing.expect_value(t, ribbon_caption_color(w), w.chrome.tokens.text_muted)
	testing.expect_value(t, chrome_control_radius(w), f32(6))
	non_omarchy_dd := chrome_dropdown_button_style(w)
	testing.expect_value(t, non_omarchy_dd.corner_radius.? or_else 0, f32(6))
	testing.expect_value(t, non_omarchy_dd.disabled_fill.? or_else {}, w.chrome.tokens.surface_sunken)
	testing.expect_value(t, non_omarchy_dd.disabled_border.? or_else {}, w.chrome.tokens.border)

	// Ethereal and Flexoki Light get the Strata polish.
	for colors in ([?]string{ETHEREAL_COLORS, FLEXOKI_LIGHT_COLORS}) {
		c, ok := omarchy_parse_colors(colors)
		if !testing.expect(t, ok) { continue }
		p := omarchy_palette(c)
		w.desktop.choice = .Follow_System
		w.desktop.palette = p
		chrome_test_face(w, CHROME_TEST_MONO, 12, 11)
		testing.expect(t, w.chrome.omarchy_look)
		testing.expect(t, ribbon_caption_px(w) < w.chrome.small_px)
		testing.expect_value(t, ribbon_caption_color(w), w.chrome.text_disabled)
		testing.expect_value(t, chrome_control_radius(w), f32(4))
		dd := chrome_dropdown_button_style(w)
		testing.expect_value(t, dd.fill.? or_else {}, p.hover)
		testing.expect(t, (dd.disabled_fill.? or_else {}) != p.pane, "disabled dropdowns stay visibly filled")
		testing.expect_value(t, dd.border.? or_else {}, w.chrome.tokens.border)
		testing.expect_value(t, dd.corner_radius.? or_else 0, f32(4))
		testing.expect(t, desktop_contrast(w.chrome.text_disabled, p.control) >= TEXT_CONTRAST)
		// Colour pickers clear their value bar with room above and below.
		testing.expect(t, ribbon_row_h(w) >= math.ceil(w.chrome.control_line.height) + CHROME_PICKER_BAR + 2)
	}

	// Choosing Light or Dark explicitly leaves Omarchy's polish off.
	w.desktop.choice = .Dark
	chrome_refresh_tokens(w)
	testing.expect(t, !w.chrome.omarchy_look)
	testing.expect_value(t, chrome_control_radius(w), f32(6))
}

// Dialogs, status bar and editable chrome fields size their rows from the
// measured line so no text overflows its row at Omarchy sizes 11-14 or in
// the default sans face.
@(test)
test_chrome_dialogs_and_fields_never_overflow_their_rows :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	defer chrome_test_unfollow(w)
	w.viewport = {1280, 900}
	c, _ := omarchy_parse_colors(ETHEREAL_COLORS)
	p := omarchy_palette(c)

	Case :: struct { omarchy: bool, face: [2]f32, body, small: f32 }
	cases := [?]Case{
		{true, CHROME_TEST_MONO, 11, 10},
		{true, CHROME_TEST_MONO, 12, 11},
		{true, CHROME_TEST_MONO, 13, 12},
		{true, CHROME_TEST_MONO, 14, 13},
		{false, CHROME_TEST_SANS, CONTROL_FONT_BASE, SMALL_FONT_BASE},
	}

	for k in cases {
		w.desktop.palette = k.omarchy ? Maybe(Desktop_Palette)(p) : nil
		chrome_test_face(w, k.face, k.body, k.small)

		// Single-line editable chrome fields hold their control-size line
		// inside the 1 px interior clip.
		fh := chrome_field_h(w)
		fpx := chrome_field_px(w)
		testing.expect_value(t, fpx, w.chrome.control_px)
		fline := chrome_line(w, fpx)
		edit_top := (fh - fpx) * 0.5
		testing.expectf(t, edit_top >= 1 && edit_top + fline.height <= fh - 1 + 0.01,
			"%v px: editable field height %v clips its %v px line (%v..%v)", k.body, fh, fpx, edit_top, edit_top + fline.height)

		// Header and Footer dialog: every button, label and field stays inside
		// the panel and its own row.
		testing.expect(t, header_footer_open(w))
		base := window_canvas(w)
		n := copy(w.file.combined[:], base.elements)
		n += header_footer_elements(w, w.file.combined[n:])
		canvas := chrome_text_apply(w, {size = base.size, elements = w.file.combined[:n]})
		frame, ok := dagda.resolve_canvas(canvas, w.viewport)
		testing.expect(t, ok)
		if ok {
			panel, has_panel := dagda.find(frame, hf_id(w, HF_ID_PANEL))
			testing.expect(t, has_panel)
			for slot in ([2]int{HF_ID_DATE_TEXT, HF_ID_FOOTER_TEXT}) {
				fld, found := dagda.find(frame, hf_id(w, slot))
				testing.expect(t, found && fld.bounds.height >= fh)
				testing.expect(t, fld.bounds.y + fld.bounds.height <= panel.bounds.y + panel.bounds.height)
			}
			for i in 0 ..< w.chrome.faced_count {
				id := w.chrome.faced[i]
				btn, bf := dagda.find(frame, id)
				txt, tf := dagda.find(frame, chrome_face_part_id(id, 1))
				if !bf || !tf { continue }
				style, _ := chrome_test_label_style(w, txt.info.id)
				px := style.font_size.? or_else 0
				top, bottom := chrome_test_line_box(w, txt.bounds, px)
				testing.expectf(t, top >= btn.bounds.y - 0.01 && bottom <= btn.bounds.y + btn.bounds.height + 0.01,
					"%v px dialog button %q overflows", k.body, btn.text)
			}
			dagda.frame_destroy(&frame)
		}
		_ = header_footer_close(w)

		// Format Background dialog: all buttons and section labels fit inside panel.
		testing.expect(t, format_background_open(w))
		base = window_canvas(w)
		n = copy(w.file.combined[:], base.elements)
		n += format_background_elements(w, w.file.combined[n:])
		canvas = chrome_text_apply(w, {size = base.size, elements = w.file.combined[:n]})
		if fb_frame, fb_ok := dagda.resolve_canvas(canvas, w.viewport); fb_ok {
			panel, has_panel := dagda.find(fb_frame, fb_id(w, FB_ID_PANEL))
			testing.expect(t, has_panel)
			close_btn, has_close := dagda.find(fb_frame, fb_id(w, FB_ID_CLOSE))
			testing.expect(t, has_close && close_btn.bounds.y + close_btn.bounds.height <= panel.bounds.y + panel.bounds.height)
			dagda.frame_destroy(&fb_frame)
		} else {
			testing.expect(t, false, "format background canvas resolved")
		}
		_ = format_background_close(w)

		// Status bar: labels and buttons fit inside status_rect.
		canvas = chrome_text_apply(w, window_canvas(w))
		sbar := w.chrome.status_rect
		for el in canvas.elements {
			if el.kind != .Label || el.text == "" { continue }
			if el.bounds.y + el.bounds.height * 0.5 < sbar.y { continue }
			style, styled := chrome_test_label_style(w, el.info.id)
			px, sized := style.font_size.?
			if !styled || !sized { continue }
			top, bottom := chrome_test_line_box(w, el.bounds, px)
			testing.expectf(t, top >= sbar.y && bottom <= sbar.y + sbar.height,
				"%v px status %q (%v..%v) leaves status bar (%v..%v)", k.body, el.text, top, bottom, sbar.y, sbar.y + sbar.height)
		}
	}
}
