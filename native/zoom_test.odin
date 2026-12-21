#+test
package main

import "core:bytes"
import "core:math"
import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"
import exporter "../export"

@(test)
test_zoom_fit_refits_on_resize_rail_toolbar_and_notes :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window

	_ = window_canvas(w)
	testing.expect(t, !w.zoom.manual)
	testing.expect_value(t, w.zoom.canvas_zoom.scale, f32(0))
	base_slide := editor_slide_bounds(w)
	base_pct := zoom_percent(w)
	testing.expect(t, base_pct > 50 && base_pct < 120)
	readout := shown(t, w, w.zoom.status_id)
	testing.expect(t, readout.found)
	testing.expect_value(t, readout.role, ROLE_STATUS_ZOOM)
	testing.expect_value(t, readout.text, zoom_label(w))

	// Window resize grows the fitted slide and updates the percentage readout.
	w.viewport = {1600, 900}
	_ = window_canvas(w)
	large_slide := editor_slide_bounds(w)
	testing.expect(t, large_slide.width > base_slide.width)
	testing.expect(t, zoom_percent(w) > base_pct)
	testing.expect_value(t, w.zoom.canvas_zoom.scale, f32(0))

	// Hiding the toolbar gives the stage more room and increases fitted slide size.
	w.viewport = DEFAULT_WINDOW_SIZE
	_ = window_canvas(w)
	with_tb := editor_slide_bounds(w)
	testing.expect(t, command_run(w, .Toggle_Toolbar, .Local))
	_ = window_canvas(w)
	no_tb := editor_slide_bounds(w)
	testing.expect(t, no_tb.width > with_tb.width)
	testing.expect(t, command_run(w, .Toggle_Toolbar, .Local))

	// Opening the notes pane shrinks the stage and refits the slide smaller.
	_ = window_canvas(w)
	before_notes := editor_slide_bounds(w)
	testing.expect(t, command_run(w, .Toggle_Notes, .Local))
	_ = window_canvas(w)
	with_notes := editor_slide_bounds(w)
	testing.expect(t, with_notes.width < before_notes.width)
	testing.expect(t, zoom_percent(w) < base_pct)

	// Widening the rail when width-constrained refits the slide.
	w.notes_shown = false
	w.viewport = {820, 612}
	w.chrome.rail_width = RAIL_MIN_WIDTH
	_ = window_canvas(w)
	narrow_rail := editor_slide_bounds(w)
	w.chrome.rail_width = RAIL_MAX_WIDTH
	_ = window_canvas(w)
	wide_rail := editor_slide_bounds(w)
	testing.expect(t, wide_rail.width < narrow_rail.width)
}

@(test)
test_zoom_commands_steps_shortcuts_and_driver_rejection :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	_ = window_canvas(w)

	// Driver activations cannot change per-window zoom view state.
	for cmd in ([3]Command{.Zoom_In, .Zoom_Out, .Zoom_Fit}) {
		testing.expect(t, !command_run(w, cmd, .Driver))
	}
	testing.expect(t, !w.zoom.manual)

	// Step up to 400% via Zoom In; Zoom In disables at max.
	prev := zoom_percent(w)
	for _ in 0 ..< 20 {
		if !command_available(w, .Zoom_In) { break }
		testing.expect(t, command_run(w, .Zoom_In, .Local))
		_ = window_canvas(w)
		cur := zoom_percent(w)
		testing.expect(t, cur > prev)
		prev = cur
	}
	testing.expect_value(t, zoom_percent(w), 400)
	testing.expect(t, !command_available(w, .Zoom_In))
	testing.expect(t, command_available(w, .Zoom_Out))

	// Step down to 25% via Zoom Out, passing through 200%, 100%, 50%.
	seen_200, seen_100, seen_50: bool
	for _ in 0 ..< 20 {
		if !command_available(w, .Zoom_Out) { break }
		testing.expect(t, command_run(w, .Zoom_Out, .Local))
		_ = window_canvas(w)
		pct := zoom_percent(w)
		if pct == 200 { seen_200 = true }
		if pct == 100 { seen_100 = true }
		if pct == 50  { seen_50 = true }
	}
	testing.expect(t, seen_200 && seen_100 && seen_50)
	testing.expect_value(t, zoom_percent(w), 25)
	testing.expect(t, !command_available(w, .Zoom_Out))
	testing.expect(t, command_available(w, .Zoom_In))

	// Clicking the status bar readout runs Fit Slide.
	changed, handled := menu_action(w, w.zoom.status_id, .Local)
	testing.expect(t, handled && changed)
	testing.expect(t, !w.zoom.manual)
	_ = window_canvas(w)
	testing.expect_value(t, w.zoom.canvas_zoom.scale, f32(0))

	// Named actions exist in App.actions and work via keyboard_action.
	app := window_app(w)
	for name in ([3]string{ROLE_ZOOM_IN, ROLE_ZOOM_OUT, ROLE_ZOOM_FIT}) {
		found := false
		for a in app.actions {
			if a.name == name {
				found = true
				break
			}
		}
		testing.expect(t, found)
	}
	testing.expect(t, keyboard_action(w, {name = ROLE_ZOOM_IN, origin = .Local, source = .Key}))
	testing.expect(t, w.zoom.manual)
	testing.expect(t, keyboard_action(w, {name = ROLE_ZOOM_FIT, origin = .Local, source = .Key}))
	testing.expect(t, !w.zoom.manual)

	// Keymap parses cleanly with Ctrl+=, Ctrl+Shift+=, Ctrl+-, and Ctrl+0 bound.
	km: dagda.Keymap
	kerr, kok := dagda.keymap_parse(&km, DEFAULT_KEYMAP, .App)
	testing.expect(t, kok)
	testing.expect_value(t, kerr.message, "")
	defer dagda.keymap_destroy(&km)
	has_eq, has_shift_eq, has_minus, has_zero: bool
	for b in km.bindings {
		if b.action == ROLE_ZOOM_IN && b.keys.count == 1 && b.keys.strokes[0].key == "equal" {
			if .Shift in b.keys.strokes[0].mods { has_shift_eq = true } else { has_eq = true }
		}
		if b.action == ROLE_ZOOM_OUT && b.keys.count == 1 && b.keys.strokes[0].key == "minus" {
			has_minus = true
		}
		if b.action == ROLE_ZOOM_FIT && b.keys.count == 1 && b.keys.strokes[0].key == "0" {
			has_zero = true
		}
	}
	testing.expect(t, has_eq && has_shift_eq && has_minus && has_zero)
}

@(test)
test_zoom_canvas_transform_chrome_isolation_and_scrollbars :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.notes_shown = true
	_ = window_canvas(w)

	// Zoom to 200%: slide is 1920x1080 logical px, clipped to stage_rect, with scrollbars.
	testing.expect(t, zoom_set_manual(w, 2.0))
	c200 := window_canvas(w)
	testing.expect(t, w.zoom.canvas_zoom.scale > 1.0)
	testing.expect(t, w.zoom.has_vbar && w.zoom.has_hbar)
	r200, ok200 := dagda.resolve_canvas_zoom(c200, w.viewport, w.zoom.canvas_zoom)
	testing.expect(t, ok200)
	defer dagda.frame_destroy(&r200)

	slide200, has_slide := dagda.find(r200, w.slide_id)
	testing.expect(t, has_slide && slide200.zoomed)
	testing.expect(t, math.abs(slide200.bounds.width - 1920.0) < 0.5)
	testing.expect(t, math.abs(slide200.bounds.height - 1080.0) < 0.5)

	// Dashed placeholder frame for empty body is zoomed with crisp screen-space stroke.
	ph200, has_ph := dagda.find(r200, w.chrome.placeholder_frame_ids[1])
	testing.expect(t, has_ph && ph200.zoomed)

	// Chrome elements (rail, notes, status bar, zoom readout, scrollbars, toolbar) stay unzoomed.
	notes, _ := deck.find_notes(w.doc, w.selected)
	for cid in ([?]dagda.Object_Id{w.status_id, w.zoom.status_id, w.status_notes_id, w.toolbar_ids[2], notes.object.id, w.zoom.vtrack_id, w.zoom.vthumb_id, w.zoom.htrack_id, w.zoom.hthumb_id}) {
		el, found := dagda.find(r200, cid)
		testing.expect(t, found && !el.zoomed)
	}

	// Dragging the vertical scrollbar thumb downward pans the slide upward.
	before_y := slide200.bounds.y
	thumb_mid := dagda.Point{w.zoom.vthumb.x + w.zoom.vthumb.width * 0.5, w.zoom.vthumb.y + w.zoom.vthumb.height * 0.5}
	testing.expect(t, zoom_pointer(w, {phase = .Press, has_target = true, target_id = w.zoom.vthumb_id, point = thumb_mid}))
	testing.expect(t, zoom_pointer(w, {phase = .Move, has_target = true, target_id = w.zoom.vthumb_id, point = {thumb_mid.x, thumb_mid.y + 40}}))
	testing.expect(t, zoom_pointer(w, {phase = .Release, has_target = true, target_id = w.zoom.vthumb_id, point = {thumb_mid.x, thumb_mid.y + 40}}))
	c200_panned := window_canvas(w)
	r200_p, ok_p := dagda.resolve_canvas_zoom(c200_panned, w.viewport, w.zoom.canvas_zoom)
	testing.expect(t, ok_p)
	defer dagda.frame_destroy(&r200_p)
	slide200_p, _ := dagda.find(r200_p, w.slide_id)
	testing.expect(t, slide200_p.bounds.y < before_y - 10)

	// Escape cancels an active scrollbar drag and restores pan.
	pan_before_cancel := w.zoom.pan
	testing.expect(t, zoom_pointer(w, {phase = .Press, has_target = true, target_id = w.zoom.hthumb_id, point = {w.zoom.hthumb.x + 2, w.zoom.hthumb.y + 2}}))
	testing.expect(t, zoom_pointer(w, {phase = .Move, has_target = true, target_id = w.zoom.hthumb_id, point = {w.zoom.hthumb.x + 60, w.zoom.hthumb.y + 2}}))
	testing.expect(t, zoom_pointer(w, {phase = .Cancel, has_target = true, target_id = w.zoom.hthumb_id, point = {w.zoom.hthumb.x + 60, w.zoom.hthumb.y + 2}}))
	testing.expect_value(t, w.zoom.pan, pan_before_cancel)

	// Zoom to 50%: slide is 480x270 logical px, no scrollbars, centered pan.
	testing.expect(t, zoom_set_manual(w, 0.5))
	c50 := window_canvas(w)
	testing.expect(t, !w.zoom.has_vbar && !w.zoom.has_hbar)
	testing.expect_value(t, w.zoom.pan, dagda.Point{0, 0})
	r50, ok50 := dagda.resolve_canvas_zoom(c50, w.viewport, w.zoom.canvas_zoom)
	testing.expect(t, ok50)
	defer dagda.frame_destroy(&r50)
	slide50, _ := dagda.find(r50, w.slide_id)
	testing.expect(t, math.abs(slide50.bounds.width - 480.0) < 0.5)
	testing.expect(t, math.abs(slide50.bounds.height - 270.0) < 0.5)

	// Clicking status.zoom or scrollbars keeps text focus.
	testing.expect(t, status_keep_focus(w, {has_target = true, target_id = w.zoom.status_id}))
	testing.expect(t, status_keep_focus(w, {has_target = true, target_id = w.zoom.vthumb_id}))
	testing.expect(t, status_keep_focus(w, {has_target = true, target_id = w.zoom.htrack_id}))
}

@(test)
test_zoom_wheel_anchors_pointer_and_ignores_chrome :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	_ = window_canvas(w)

	// Ctrl+wheel outside stage (over rail) is ignored.
	rail_pt := dagda.Point{w.chrome.rail_rect.x + 20, w.chrome.rail_rect.y + 20}
	testing.expect(t, !window_zoom(w, {source = .Wheel, scale = 1.25, delta = 2, point = rail_pt}))
	testing.expect(t, !w.zoom.manual)

	// Start at 150%, then zoom in to 225% around a point off-center inside stage_rect.
	testing.expect(t, zoom_set_manual(w, 1.5))
	c0 := window_canvas(w)
	r0, _ := dagda.resolve_canvas_zoom(c0, w.viewport, w.zoom.canvas_zoom)
	defer dagda.frame_destroy(&r0)

	stage := w.chrome.stage_rect
	anchor := dagda.Point{stage.x + stage.width * 0.65, stage.y + stage.height * 0.40}
	doc_before, in0 := dagda.window_point_to_canvas(r0.zoom_transform, anchor)
	testing.expect(t, in0)

	testing.expect(t, window_zoom(w, {source = .Wheel, scale = 1.5, delta = 4, point = anchor}))
	c1 := window_canvas(w)
	r1, _ := dagda.resolve_canvas_zoom(c1, w.viewport, w.zoom.canvas_zoom)
	defer dagda.frame_destroy(&r1)

	win_after := dagda.canvas_point_to_window(r1.zoom_transform, doc_before)
	testing.expect(t, math.abs(win_after.x - anchor.x) < 1.0)
	testing.expect(t, math.abs(win_after.y - anchor.y) < 1.0)
}

@(test)
test_zoom_leaves_document_clean_present_untouched_and_export_unchanged :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect(t, window_set_document(w, "/tmp/test.vdeck", nil))
	_ = window_canvas(w)

	rev0 := w.doc.revision
	hist0 := deck.history_len(w.doc)
	testing.expect(t, !window_is_dirty(w))

	pdf_before, pdf_err0 := exporter.export_pdf_bytes(w.doc)
	testing.expect_value(t, pdf_err0, exporter.Error.None)
	defer delete(pdf_before)
	pptx_before, pptx_err0 := exporter.export_pptx_bytes(w.doc)
	testing.expect_value(t, pptx_err0, exporter.Error.None)
	defer delete(pptx_before)

	// Zoom to 200%, pan, zoom to 50%, return to Fit.
	testing.expect(t, zoom_set_manual(w, 2.0))
	_ = window_canvas(w)
	w.zoom.pan = {50, -30}
	_ = window_canvas(w)
	testing.expect(t, zoom_set_manual(w, 0.5))
	_ = window_canvas(w)

	testing.expect_value(t, w.doc.revision, rev0)
	testing.expect_value(t, deck.history_len(w.doc), hist0)
	testing.expect(t, !window_is_dirty(w))

	pdf_after, pdf_err1 := exporter.export_pdf_bytes(w.doc)
	testing.expect_value(t, pdf_err1, exporter.Error.None)
	defer delete(pdf_after)
	pptx_after, pptx_err1 := exporter.export_pptx_bytes(w.doc)
	testing.expect_value(t, pptx_err1, exporter.Error.None)
	defer delete(pptx_after)
	testing.expect(t, bytes.equal(pdf_before, pdf_after))
	testing.expect(t, bytes.equal(pptx_before, pptx_after))

	// Present mode and Slide Sorter disable Canvas_Zoom and keep editor zoom when returning.
	testing.expect(t, zoom_set_manual(w, 2.0))
	_ = window_canvas(w)
	testing.expect(t, command_run(w, .Slide_Sorter, .Local))
	_ = window_canvas(w)
	testing.expect_value(t, w.zoom.canvas_zoom.scale, f32(0))
	testing.expect(t, !command_available(w, .Zoom_In))
	testing.expect(t, !command_available(w, .Zoom_Out))
	testing.expect(t, !command_available(w, .Zoom_Fit))
	testing.expect(t, command_run(w, .Slide_Sorter, .Local))
	_ = window_canvas(w)
	testing.expect_value(t, zoom_percent(w), 200)
	testing.expect(t, w.zoom.canvas_zoom.scale > 1.0)

	testing.expect(t, command_run(w, .Present, .Local))
	_ = window_canvas(w)
	testing.expect_value(t, w.zoom.canvas_zoom.scale, f32(0))
	present_exit(w)
	_ = window_canvas(w)
	testing.expect_value(t, zoom_percent(w), 200)
	testing.expect_value(t, w.doc.revision, rev0)
	testing.expect(t, !window_is_dirty(w))
}

@(test)
test_zoom_object_drag_handles_marquee_and_nudge_at_200_and_50 :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect(t, command_run(w, .Rectangle, .Local))
	_ = window_canvas(w)
	shape_id := w.box.selected
	testing.expect(t, shape_id != 0)

	for scale in ([2]f32{2.0, 0.5}) {
		testing.expect(t, zoom_set_manual(w, scale))
		c := window_canvas(w)
		resolved, ok := dagda.resolve_canvas_zoom(c, w.viewport, w.zoom.canvas_zoom)
		testing.expect(t, ok)
		defer dagda.frame_destroy(&resolved)

		// Handles stay ~6px on screen at both 200% and 50%.
		handle_el, has_handle := dagda.find(resolved, w.box.decorations[1].id)
		testing.expect(t, has_handle && handle_el.zoomed)
		testing.expect(t, handle_el.bounds.width >= 5.0 && handle_el.bounds.width <= 7.0)

		// Dragging the shape in unzoomed canvas coords (as Dagda delivers from zoomed pointer) moves it accurately in EMU.
		before, _ := box_snapshot(w, shape_id)
		sheet := editor_slide_bounds(w)
		sh_el, _ := dagda.find(resolved, shape_id)
		start_pt := dagda.Point{sh_el.canvas_bounds.x + sh_el.canvas_bounds.width * 0.5, sh_el.canvas_bounds.y + sh_el.canvas_bounds.height * 0.5}
		delta_x := f32(40)
		testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = shape_id, region = .Border, point = start_pt}))
		testing.expect(t, box_pointer(w, {phase = .Move, has_target = true, target_id = shape_id, region = .Border, point = {start_pt.x + delta_x, start_pt.y}}))
		testing.expect(t, box_pointer(w, {phase = .Release, has_target = true, target_id = shape_id, region = .Border, point = {start_pt.x + delta_x, start_pt.y}}))
		after, _ := box_snapshot(w, shape_id)
		want_dx := i32(math.round(f64(delta_x) * f64(deck.SLIDE_WIDTH_EMU) / f64(sheet.width)))
		testing.expect(t, math.abs(after.rect.x - (before.rect.x + want_dx)) <= 2)

		// Nudging moves by exact BOX_NUDGE_EMU regardless of zoom.
		testing.expect(t, box_key(w, .Right, {}, false))
		nudged, _ := box_snapshot(w, shape_id)
		testing.expect_value(t, nudged.rect.x, after.rect.x + BOX_NUDGE_EMU)

		// Marquee selection over the entire slide selects the shape and visible placeholders.
		testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = w.slide_id, point = {sheet.x + 1, sheet.y + 1}}))
		testing.expect(t, box_pointer(w, {phase = .Move, has_target = true, target_id = w.slide_id, point = {sheet.x + sheet.width - 1, sheet.y + sheet.height - 1}}))
		testing.expect(t, box_pointer(w, {phase = .Release, has_target = true, target_id = w.slide_id, point = {sheet.x + sheet.width - 1, sheet.y + sheet.height - 1}}))
		testing.expect(t, object_selected(w, shape_id))
	}
}

@(test)
test_zoom_wheel_pan_clamping_and_region_isolation :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.notes_shown = true
	w.selection_pane.open = true
	_ = window_canvas(w)

	app := window_app(w)
	testing.expect(t, app.on_wheel != nil)

	stage := w.chrome.stage_rect
	stage_mid := dagda.Point{stage.x + stage.width * 0.5, stage.y + stage.height * 0.5}

	// At Fit (manual == false), wheel does nothing.
	testing.expect(t, !window_wheel(w, {dy = -1, window_point = stage_mid}))
	testing.expect(t, !window_wheel(w, {dx = 1, modifiers = {.Shift}, window_point = stage_mid}))
	testing.expect_value(t, w.zoom.pan, dagda.Point{0, 0})

	// Below Fit (50%), slide fits inside stage so wheel does nothing.
	testing.expect(t, zoom_set_manual(w, 0.5))
	_ = window_canvas(w)
	testing.expect(t, !window_wheel(w, {dy = -1, window_point = stage_mid}))
	testing.expect(t, !window_wheel(w, {dx = 1, modifiers = {.Shift}, window_point = stage_mid}))
	testing.expect_value(t, w.zoom.pan, dagda.Point{0, 0})

	// Zoomed past Fit (200%): plain wheel pans vertically, horizontal/Shift+wheel pans horizontally.
	testing.expect(t, zoom_set_manual(w, 2.0))
	_ = window_canvas(w)
	mp := zoom_max_pan(w)
	testing.expect(t, mp.x > 10 && mp.y > 10)
	rev0 := w.doc.revision

	testing.expect(t, window_wheel(w, {dy = -1, window_point = stage_mid}))
	testing.expect(t, math.abs(w.zoom.pan.y - ZOOM_WHEEL_PAN_PX / 2.0) < 1e-3)
	testing.expect_value(t, w.zoom.pan.x, f32(0))

	// Fractional trackpad two-finger scroll pans both axes smoothly.
	testing.expect(t, window_wheel(w, {dx = 0.5, dy = 0.25, window_point = stage_mid}))
	testing.expect(t, math.abs(w.zoom.pan.x - 0.5 * ZOOM_WHEEL_PAN_PX / 2.0) < 1e-3)
	testing.expect(t, math.abs(w.zoom.pan.y - 0.75 * ZOOM_WHEEL_PAN_PX / 2.0) < 1e-3)

	// Shift+wheel (delivered by Dagda as dx = -dy, dy = 0 with .Shift) pans horizontally and clamps like scrollbars.
	testing.expect(t, window_wheel(w, {dx = 1000, modifiers = {.Shift}, window_point = stage_mid}))
	testing.expect_value(t, w.zoom.pan.x, mp.x)
	testing.expect(t, !window_wheel(w, {dx = 1, modifiers = {.Shift}, window_point = stage_mid}))
	testing.expect(t, window_wheel(w, {dx = -1000, modifiers = {.Shift}, window_point = stage_mid}))
	testing.expect_value(t, w.zoom.pan.x, -mp.x)

	// Vertical wheel clamps to [-mp.y, +mp.y] and returns false once already at the limit.
	testing.expect(t, window_wheel(w, {dy = -1000, window_point = stage_mid}))
	testing.expect_value(t, w.zoom.pan.y, mp.y)
	testing.expect(t, !window_wheel(w, {dy = -1, window_point = stage_mid}))
	testing.expect(t, window_wheel(w, {dy = 1000, window_point = stage_mid}))
	testing.expect_value(t, w.zoom.pan.y, -mp.y)
	testing.expect(t, !window_wheel(w, {dy = 1, window_point = stage_mid}))

	// Center pan and verify wheel outside the stage (rail, notes, Selection Pane, toolbar, status) is ignored.
	w.zoom.pan = {}
	outside := [?]dagda.Point{
		{w.chrome.rail_rect.x + 20, w.chrome.rail_rect.y + 40},
		{w.chrome.notes_rect.x + 20, w.chrome.notes_rect.y + 20},
		{w.chrome.selection_pane_rect.x + 20, w.chrome.selection_pane_rect.y + 40},
		{w.chrome.toolbar_rect.x + 20, w.chrome.toolbar_rect.y + 10},
		{w.chrome.status_rect.x + 20, w.chrome.status_rect.y + 10},
	}
	for pt in outside {
		testing.expect(t, !window_wheel(w, {dx = 1, dy = -1, window_point = pt}))
	}
	testing.expect_value(t, w.zoom.pan, dagda.Point{0, 0})

	// Ctrl/GUI wheel is ignored by window_wheel (handled by on_zoom).
	testing.expect(t, !window_wheel(w, {dy = -1, modifiers = {.Ctrl}, window_point = stage_mid}))
	testing.expect(t, !window_wheel(w, {dy = -1, modifiers = {.GUI}, window_point = stage_mid}))
	testing.expect_value(t, w.zoom.pan, dagda.Point{0, 0})

	// Slide Sorter and Present mode ignore canvas wheel panning.
	w.sorter.active = true
	testing.expect(t, !window_wheel(w, {dy = -1, window_point = stage_mid}))
	w.sorter.active = false
	w.presenting = true
	testing.expect(t, !window_wheel(w, {dy = -1, window_point = stage_mid}))
	w.presenting = false
	testing.expect_value(t, w.doc.revision, rev0)
}
