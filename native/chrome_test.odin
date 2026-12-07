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
	for preset in LAYOUT_PRESETS {
		place := deck.layout_placement(preset)
		testing.expect_value(t, place.title.x, place.body.x)
	}

	// Toolbar has Slide and Present scopes live initially (Undo/Redo disabled).
	testing.expect_value(t, len(w.chrome.scopes[0].members), 0)
	testing.expect_value(t, w.chrome.scopes[1].kind, dagda.Focus_Scope_Kind.Toolbar)
	testing.expect_value(t, len(w.chrome.scopes[1].members), 2)
	testing.expect_value(t, w.chrome.scopes[1].members[0], w.toolbar_ids[2])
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
	testing.expect_value(t, added.title.rect.x, added.body.rect.x)
	_ = window_canvas(w)
	testing.expect_value(t, len(w.chrome.scopes[0].members), 1)
	testing.expect_value(t, w.chrome.scopes[0].members[0], w.toolbar_ids[0])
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

	// Hovering an empty placeholder replaces the dashed frame with a solid hover frame.
	s0 := deck.slide_by_id(w.doc, w.selected)
	w.chrome.hovered_placeholder = s0.body.info.id
	_ = window_canvas(w)
	g_hover, gh_ok := find_graphic(w, w.chrome.placeholder_frame_ids[1])
	testing.expect(t, gh_ok && g_hover.dash_length == 0 && g_hover.dash_gap == 0 && g_hover.stroke_width >= 1.5)

	// Hovering a filled placeholder shows its solid hover frame.
	hl := headline_id(w, s0.title.info.id)
	w.chrome.hovered_placeholder = hl
	_ = window_canvas(w)
	g_thover, gth_ok := find_graphic(w, w.chrome.placeholder_frame_ids[0])
	testing.expect(t, gth_ok && g_thover.dash_length == 0 && g_thover.stroke_width >= 1.5)

	// Selecting the empty body suppresses its placeholder frame and paints accent box.frame.
	w.chrome.hovered_placeholder = 0
	w.box.selected = s0.body.info.id
	sel_canvas := window_canvas(w)
	sel_frame, sel_ok := dagda.resolve_canvas(sel_canvas, DEFAULT_WINDOW_SIZE)
	testing.expect(t, sel_ok)
	defer dagda.frame_destroy(&sel_frame)
	_, has_body_ph_when_sel := dagda.find(sel_frame, w.chrome.placeholder_frame_ids[1])
	testing.expect(t, !has_body_ph_when_sel)
	g_sel, gsel_ok := find_graphic(w, w.box.decorations[0].id)
	testing.expect(t, gsel_ok && g_sel.stroke == w.chrome.tokens.accent && g_sel.stroke_width == 2)

	// #243: disabled Undo/Redo stay .Button with disabled=true and have disabled_text token.
	undo_el, undo_found := dagda.find(sel_frame, w.toolbar_ids[0])
	testing.expect(t, undo_found && undo_el.kind == .Button && undo_el.disabled && .Activate not_in undo_el.actions)
}
