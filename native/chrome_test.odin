#+test
package main

import "core:math"
import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

@(test)
test_responsive_layout_and_slide_margins :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window

	sizes := [3]dagda.Size{{1180, 612}, {1920, 1080}, {2560, 1440}}
	for vp in sizes {
		w.viewport = vp
		canvas := window_canvas(w)
		testing.expect_value(t, canvas.size, vp)
		resolved, ok := dagda.resolve_canvas(canvas, vp)
		if !testing.expect(t, ok) { return }
		defer dagda.frame_destroy(&resolved)
		// Zero letterboxing: 1:1 canvas-to-window scale and zero offset.
		testing.expect(t, math.abs(resolved.transform.scale - 1.0) < 1e-4)
		testing.expect_value(t, resolved.transform.offset, dagda.Point{0, 0})

		slide, has_slide := dagda.find(resolved, w.slide_id)
		testing.expect(t, has_slide)
		stage := w.chrome.stage_rect
		// 16:9 aspect and at least 24 px margin on every side of the stage.
		testing.expect(t, math.abs(slide.bounds.width * 9 - slide.bounds.height * 16) < 0.05)
		testing.expect(t, slide.bounds.x - stage.x >= STAGE_MARGIN - 0.5)
		testing.expect(t, (stage.x + stage.width) - (slide.bounds.x + slide.bounds.width) >= STAGE_MARGIN - 0.5)
		testing.expect(t, slide.bounds.y - stage.y >= STAGE_MARGIN - 0.5)
		testing.expect(t, (stage.y + stage.height) - (slide.bounds.y + slide.bounds.height) >= STAGE_MARGIN - 0.5)
		// Toolbar sits under the menu bar; status bar sits at the bottom.
		testing.expect_value(t, w.chrome.toolbar_rect.y, MENU_BAR_HEIGHT)
		testing.expect_value(t, w.chrome.toolbar_rect.height, TOOLBAR_HEIGHT_BASE)
		testing.expect_value(t, w.chrome.status_rect.height, STATUS_HEIGHT_BASE)
		testing.expect_value(t, w.chrome.status_rect.y + w.chrome.status_rect.height, vp.height)
	}
}

@(test)
test_resizable_rail_and_notes_split_panes :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	_ = window_canvas(w)

	// Default rail width 220 px, clamped to 160..320 px on drag.
	testing.expect_value(t, w.chrome.rail_rect.width, RAIL_DEFAULT_WIDTH)
	testing.expect(t, chrome_split_pointer(w, {phase = .Press, has_target = true, target_id = w.chrome.rail_divider_id, point = {223, 200}}))
	testing.expect(t, chrome_split_pointer(w, {phase = .Move, point = {400, 200}}))
	testing.expect(t, chrome_split_pointer(w, {phase = .Release, point = {400, 200}}))
	_ = window_canvas(w)
	testing.expect_value(t, w.chrome.rail_rect.width, RAIL_MAX_WIDTH)

	testing.expect(t, chrome_split_pointer(w, {phase = .Press, has_target = true, target_id = w.chrome.rail_divider_id, point = {323, 200}}))
	testing.expect(t, chrome_split_pointer(w, {phase = .Release, point = {50, 200}}))
	_ = window_canvas(w)
	testing.expect_value(t, w.chrome.rail_rect.width, RAIL_MIN_WIDTH)

	// Notes pane opens at 96 px default and resizes via its divider.
	w.notes_shown = true
	_ = window_canvas(w)
	testing.expect_value(t, w.chrome.notes_rect.height, NOTES_DEFAULT_HEIGHT)
	testing.expect(t, chrome_split_pointer(w, {phase = .Press, has_target = true, target_id = w.chrome.notes_divider_id, point = {500, w.chrome.notes_div_rect.y + 3}}))
	testing.expect(t, chrome_split_pointer(w, {phase = .Release, point = {500, w.chrome.notes_div_rect.y - 40}}))
	_ = window_canvas(w)
	testing.expect(t, w.chrome.notes_rect.height >= NOTES_DEFAULT_HEIGHT + 35)
}

@(test)
test_toolbar_scopes_layout_dropdown_and_shared_left_edges :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	_ = window_canvas(w)

	// Built-in layouts share placeholder left edges.
	for preset in ([?]deck.Slide_Layout{.Title_Slide, .Title_and_Content, .Section_Header, .Blank}) {
		place := deck.layout_placement(preset)
		testing.expect_value(t, place.title.x, place.body.x)
	}

	// Toolbar has Slide and Present scopes live initially (Undo/Redo disabled).
	testing.expect_value(t, len(w.chrome.scopes[0].members), 0)
	testing.expect_value(t, w.chrome.scopes[1].kind, dagda.Focus_Scope_Kind.Toolbar)
	testing.expect_value(t, len(w.chrome.scopes[1].members), 2)
	testing.expect_value(t, w.chrome.scopes[1].members[0], w.toolbar_ids[toolbar_cmd_index(.Add_Slide)])
	testing.expect_value(t, w.chrome.scopes[1].members[1], w.chrome.layout_btn_id)
	testing.expect_value(t, w.chrome.scopes[3].kind, dagda.Focus_Scope_Kind.Toolbar)
	testing.expect_value(t, len(w.chrome.scopes[3].members), 1)
	testing.expect_value(t, w.chrome.scopes[3].members[0], w.toolbar_ids[TOOLBAR_PRESENT])

	// Choosing Section Header from the toolbar Layout popover adds a slide with
	// that layout in one undo step, and makes the History scope live.
	rev := f.doc.revision
	testing.expect(t, window_action(w, w.chrome.layout_btn_id, .Activate))
	testing.expect(t, w.chrome.layout_menu_open)
	testing.expect(t, window_action(w, w.chrome.layout_option_ids[2], .Activate))
	testing.expect(t, !w.chrome.layout_menu_open)
	testing.expect_value(t, deck.slide_count(&f.doc), 3)
	testing.expect_value(t, f.doc.revision, rev + 1)
	order, count := deck.slide_order(&f.doc)
	added := deck.slide_by_id(&f.doc, order[count - 1])
	testing.expect_value(t, added.layout, deck.Slide_Layout.Section_Header)
	testing.expect_value(t, deck.title_field(added).rect.x, deck.body_field(added).rect.x)
	_ = window_canvas(w)
	testing.expect_value(t, len(w.chrome.scopes[0].members), 1)
	testing.expect_value(t, w.chrome.scopes[0].members[0], w.toolbar_ids[0])

	// The popover lists the deck's layouts, as Slide > Layout does, and a
	// slide added with Two Content has its empty right column.
	testing.expect(t, window_action(w, w.chrome.layout_btn_id, .Activate))
	canvas := window_canvas(w)
	options := 0
	for el in canvas.elements {
		if el.info.role != ROLE_TOOLBAR_LAYOUT_OPTION { continue }
		testing.expect_value(t, el.text, w.slide_layout.items[options].text)
		options += 1
	}
	testing.expect_value(t, options, len(f.doc.masters[0].layouts))
	testing.expect_value(t, w.slide_layout.items[5].info.role, "layout.two_content")
	testing.expect(t, window_action(w, w.chrome.layout_option_ids[5], .Activate))
	order, count = deck.slide_order(&f.doc)
	two := deck.slide_by_id(&f.doc, order[count - 1])
	testing.expect_value(t, two.layout_id, w.slide_layout.layouts[5])
	testing.expect_value(t, len(deck.extra_placeholders(two)), 1)
	testing.expect_value(t, deck.extra_placeholders(two)[0].index, u32(2))
	testing.expect_value(t, f.doc.revision, rev + 2)
}

@(test)
test_placeholder_frames_host_theming_and_disabled_buttons :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window

	find_graphic :: proc(w: ^Window, id: dagda.Object_Id) -> (sdlhost.Graphic, bool) {
		for g in w.shapes.graphics[CHROME_GRAPHICS_START:] {
			if g.id == id { return g, true }
		}
		return {}, false
	}

	// Default slide 0 has a filled title ("First") and an empty body ("").
	canvas := window_canvas(w)
	// #239: title & body drop Dagda's hardcoded unfocused border via transparent border.
	testing.expect(t, w.field_colors[0].border != nil && w.field_colors[0].border.?.a == 0)
	testing.expect(t, w.field_colors[1].border != nil && w.field_colors[1].border.?.a == 0)
	// #238: App.palette chrome fields follow controls.palette_of(tokens).
	testing.expect_value(t, w.chrome.palette.chrome_bar, Maybe(dagda.Color)(w.chrome.tokens.surface))
	testing.expect_value(t, w.chrome.palette.chrome_surface, Maybe(dagda.Color)(w.chrome.tokens.surface_raised))
	testing.expect_value(t, w.chrome.palette.chrome_border, Maybe(dagda.Color)(w.chrome.tokens.border))
	testing.expect_value(t, w.chrome.palette.chrome_text, Maybe(dagda.Color)(w.chrome.tokens.text))
	testing.expect_value(t, w.chrome.palette.accent, Maybe(dagda.Color)(w.chrome.tokens.accent))

	// #240: filled title has NO placeholder frame; empty body has a single dashed .Frame.
	resolved, ok := dagda.resolve_canvas(canvas, DEFAULT_WINDOW_SIZE)
	testing.expect(t, ok)
	defer dagda.frame_destroy(&resolved)
	_, has_title_frame := dagda.find(resolved, w.chrome.placeholder_frame_ids[0])
	body_frame, has_body_frame := dagda.find(resolved, w.chrome.placeholder_frame_ids[1])
	testing.expect(t, !has_title_frame)
	testing.expect(t, has_body_frame)
	testing.expect_value(t, body_frame.kind, dagda.Element_Kind.Frame)
	g_body, g_ok := find_graphic(w, w.chrome.placeholder_frame_ids[1])
	testing.expect(t, g_ok && g_body.dash_length > 0 && g_body.dash_gap > 0 && g_body.stroke.a == 255)

	// PowerPoint behavior: hovering an empty or filled placeholder does NOT emit a hover frame.
	s0 := deck.slide_by_id(w.doc, w.selected)
	hl := headline_id(w, deck.title_field(s0).info.id)
	window_hover(w, {has_target = true, target_id = deck.body_field(s0).info.id})
	_ = window_canvas(w)
	g_empty_hov, geh_ok := find_graphic(w, w.chrome.placeholder_frame_ids[1])
	testing.expect(t, geh_ok && g_empty_hov.dash_length > 0 && g_empty_hov.dash_gap > 0)
	window_hover(w, {has_target = true, target_id = hl})
	hov_canvas := window_canvas(w)
	hov_frame, hov_ok := dagda.resolve_canvas(hov_canvas, DEFAULT_WINDOW_SIZE)
	testing.expect(t, hov_ok)
	defer dagda.frame_destroy(&hov_frame)
	_, has_title_on_hover := dagda.find(hov_frame, w.chrome.placeholder_frame_ids[0])
	testing.expect(t, !has_title_on_hover)

	// Selecting the empty body suppresses its placeholder frame and paints accent box.frame
	// with a whole-pixel device stroke width across 1x, 1.25x, 1.5x and 2x display scales.
	span_px :: proc(start, delta: f32) -> int {
		return int(math.ceil(start + delta - 0.5) - math.ceil(start - 0.5))
	}
	scales := [4]f32{1.0, 1.25, 1.5, 2.0}
	want_sel_px := [4]int{2, 3, 3, 4}
	want_dash_px := [4]int{1, 1, 2, 2}
	for scale, si in scales {
		w.chrome.device_scale_override = scale
		w.box.selected = 0
		ec := window_canvas(w)
		ef, eok := dagda.resolve_canvas(ec, DEFAULT_WINDOW_SIZE)
		testing.expect(t, eok)
		eb, eb_found := dagda.find(ef, w.chrome.placeholder_frame_ids[1])
		testing.expect(t, eb_found)
		gd, gd_ok := find_graphic(w, w.chrome.placeholder_frame_ids[1])
		testing.expect(t, gd_ok)
		d_px := gd.stroke_width * scale
		testing.expect_value(t, d_px, f32(want_dash_px[si]))
		bx, by, bw, bh := eb.bounds.x * scale, eb.bounds.y * scale, eb.bounds.width * scale, eb.bounds.height * scale
		t_px := span_px(by, d_px)
		b_px := span_px(by + bh - d_px, d_px)
		l_px := span_px(bx, d_px)
		r_px := span_px(bx + bw - d_px, d_px)
		testing.expect(t, t_px == want_dash_px[si] && t_px == b_px && t_px == l_px && t_px == r_px)
		dagda.frame_destroy(&ef)

		w.box.selected = deck.body_field(s0).info.id
		sc := window_canvas(w)
		sf, sok := dagda.resolve_canvas(sc, DEFAULT_WINDOW_SIZE)
		testing.expect(t, sok)
		_, has_body_ph_when_sel := dagda.find(sf, w.chrome.placeholder_frame_ids[1])
		testing.expect(t, !has_body_ph_when_sel)
		sb, sb_found := dagda.find(sf, w.box.decorations[0].id)
		testing.expect(t, sb_found)
		gs, gs_ok := find_graphic(w, w.box.decorations[0].id)
		testing.expect(t, gs_ok && gs.stroke == w.chrome.tokens.accent)
		sd_px := gs.stroke_width * scale
		testing.expect_value(t, sd_px, f32(want_sel_px[si]))
		sx0, sy0, sw0, sh0 := sb.bounds.x * scale, sb.bounds.y * scale, sb.bounds.width * scale, sb.bounds.height * scale
		st := span_px(sy0, sd_px)
		sb_px := span_px(sy0 + sh0 - sd_px, sd_px)
		sl := span_px(sx0, sd_px)
		sr := span_px(sx0 + sw0 - sd_px, sd_px)
		testing.expect(t, st == want_sel_px[si] && st == sb_px && st == sl && st == sr)
		dagda.frame_destroy(&sf)
	}
	w.chrome.device_scale_override = 0

	// #243: disabled Undo/Redo stay .Button with disabled=true and have disabled_text token.
	sel_canvas := window_canvas(w)
	sel_frame, sel_ok := dagda.resolve_canvas(sel_canvas, DEFAULT_WINDOW_SIZE)
	testing.expect(t, sel_ok)
	defer dagda.frame_destroy(&sel_frame)
	undo_el, undo_found := dagda.find(sel_frame, w.toolbar_ids[0])
	testing.expect(t, undo_found && undo_el.kind == .Button && undo_el.disabled && .Activate not_in undo_el.actions)
}
