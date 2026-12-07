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
