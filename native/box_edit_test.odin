#+test
package main

import "core:math"
import "core:testing"
import "core:thread"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

@(test)
test_box_resize_limits_and_slide_intersection :: proc(t: ^testing.T) {
	rect := deck.DEFAULT_BODY_RECT
	left := box_offset(rect, .W, i64(rect.width), 0, {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU})
	right := box_offset(rect, .E, -i64(rect.width), 0, {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU})
	top := box_offset(rect, .N, 0, i64(rect.height), {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU})
	bottom := box_offset(rect, .S, 0, -i64(rect.height), {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU})
	testing.expect_value(t, left.width, i32(BOX_MIN_EMU))
	testing.expect_value(t, left.x + left.width, rect.x + rect.width)
	testing.expect_value(t, right.width, left.width)
	testing.expect_value(t, right.x, rect.x)
	testing.expect_value(t, top.height, i32(BOX_MIN_EMU))
	testing.expect_value(t, top.y + top.height, rect.y + rect.height)
	testing.expect_value(t, bottom.height, top.height)
	testing.expect_value(t, bottom.y, rect.y)

	// A large swipe in either direction must leave part of the box on the slide.
	for delta in ([?]i64{-4_000_000_000, 4_000_000_000}) {
		moved := box_offset(rect, .Border, delta, delta, {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU})
		testing.expect(t, deck.valid_rect(moved))
		testing.expect_value(t, moved.width, rect.width)
		testing.expect_value(t, moved.height, rect.height)
		for corner in BOX_HANDLES {
			testing.expect(t, deck.valid_rect(box_offset(moved, corner, -delta, -delta, {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU})))
		}
	}
}

@(test)
test_box_drag_preserves_intervening_title_edit :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	_ = window_canvas(w)
	headline := headline_id(w, f.a.object.id)
	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = headline, region = .Border}))
	testing.expect_value(t, w.box.selected, f.a.object.id)
	testing.expect(t, box_pointer(w, {phase = .Move, point = {12, 7}}))
	testing.expect(t, w.box.drag.preview != f.a.rect)
	testing.expect(t, window_commit(w, headline, "Edited during the drag"))
	_ = window_canvas(w)
	testing.expect(t, !box_pointer(w, {phase = .Release, point = {12, 7}}))
	saved, _ := deck.snapshot(w.doc, f.a.object.id)
	testing.expect_value(t, saved.rect, f.a.rect)
	testing.expect_value(t, saved.text, "Edited during the drag")
	testing.expect_value(t, w.doc.revision, 1)
}

// With the notes pane showing, the slide sheet is smaller, so the same
// pointer motion moves the box further on the slide.
@(test)
test_box_drag_scales_to_the_sheet_with_notes :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.notes_shown = true
	// Snapping off: the box follows the pointer exactly (snap_test.odin).
	w.snap.targets = {}
	_ = window_canvas(w)
	headline := headline_id(w, f.a.object.id)
	sheet := editor_slide_bounds(w)
	testing.expect(t, sheet.width > 0 && sheet.height > 0)
	testing.expect(t, sheet.y + sheet.height <= w.chrome.notes_rect.y)

	// The drawn headline is the stored rect projected onto the small sheet.
	testing.expect_value(t, box_bounds(w, f.a), deck.slide_bounds(f.a.rect, sheet, {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU}))

	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = headline, region = .Border}))
	testing.expect(t, box_pointer(w, {phase = .Move, point = {74, 37}}))
	_ = box_pointer(w, {phase = .Release, point = {74, 37}})
	saved, _ := deck.snapshot(w.doc, f.a.object.id)
	want_dx := i32(math.round(74.0 * f64(deck.SLIDE_WIDTH_EMU) / f64(sheet.width)))
	want_dy := i32(math.round(37.0 * f64(deck.SLIDE_HEIGHT_EMU) / f64(sheet.height)))
	testing.expect_value(t, saved.rect.x - f.a.rect.x, want_dx)
	testing.expect_value(t, saved.rect.y - f.a.rect.y, want_dy)
	testing.expect_value(t, saved.rect.width, f.a.rect.width)
}

@(test)
picture_handles_keep_aspect_and_opposite_anchor :: proc(t: ^testing.T) {
	for original in ([2]deck.Box_Rect{{2000000,2000000,2000000,1000000}, {2000000,2000000,1000000,2000000}}) {
		for edge in BOX_HANDLES {
			requested := box_offset(original, edge, 95000, -210000, {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU})
			r := picture_drag_rect(original, requested, edge, {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU})
			testing.expect(t, deck.valid_rect(r))
			testing.expect(t, abs(i64(r.width)*i64(original.height)-i64(r.height)*i64(original.width)) <= i64(original.width))
			if (edge in Box_Edges{.W, .NW, .SW}) { testing.expect_value(t, r.x+r.width, original.x+original.width) }
			if (edge in Box_Edges{.N, .NW, .NE}) { testing.expect_value(t, r.y+r.height, original.y+original.height) }
			if (edge in Box_Edges{.E, .SE, .NE}) { testing.expect_value(t, r.x, original.x) }
			if (edge in Box_Edges{.S, .SE, .SW}) { testing.expect_value(t, r.y, original.y) }
		}
	}
}


@(test)
clipped_picture_views_share_original_bytes_and_expire_after_use :: proc(t: ^testing.T) {
	cache: Picture_Views
	defer release_picture_views(&cache)
	for bytes in ([2][]u8{#load("../tests/fixtures/shape-tile.jpg", []u8), #load("../tests/fixtures/shape-tile.png", []u8)}) {
		pic := deck.Picture{hash=deck.picture_hash(bytes), bytes=bytes}
		full := deck.Box_Rect{-1524000, 0, 15240000, deck.SLIDE_HEIGHT_EMU}
		cache.frame += 1
		bounds := deck.slide_bounds(deck.SLIDE_RECT, {0, 0, 592, 333}, {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU})
		source := picture_view(&cache, &pic, full, deck.SLIDE_RECT, bounds)
		if !testing.expect_value(t, len(source.bytes), 4*source.width*source.height) || len(source.bytes) == 0 { return }
		rgb := source.bytes[4*((source.height/2)*source.width+source.width/2):]
		testing.expect(t, abs(int(rgb[0])-226) <= 2 && abs(int(rgb[1])-52) <= 2 && abs(int(rgb[2])-131) <= 2)
		next := picture_view(&cache, &pic, full, deck.SLIDE_RECT, bounds)
		testing.expect(t, raw_data(source.bytes) == raw_data(next.bytes))
		prune_picture_views(&cache)
		testing.expect_value(t, len(cache.views), 1)
		testing.expect_value(t, len(cache.decoded), 1)
	}
	cache.frame += 1
	prune_picture_views(&cache)
	testing.expect_value(t, len(cache.views), 0)
	testing.expect_value(t, len(cache.decoded), 0)
}

@(test)
closing_with_a_thumbnail_in_flight_releases_its_owned_input :: proc(t: ^testing.T) {
	cache := Picture_Views{async=true, handle={id=max(u64)}}
	original := #load("../tests/fixtures/shape-tile.png", []u8)
	input := make([]u8, len(original))
	copy(input, original)
	pic := deck.Picture{hash=deck.picture_hash(input), bytes=input, validation=.Pending}
	source := thumbnail_view(&cache, &pic, deck.SLIDE_RECT, deck.SLIDE_RECT, {0, 0, 16, 9})
	testing.expect_value(t, len(source.bytes), 0)
	testing.expect(t, cache.worker != nil && raw_data(cache.job.bytes) != raw_data(input))
	delete(input)
	release_picture_views(&cache)
	testing.expect(t, cache.worker == nil && cache.job.bytes == nil && len(cache.views) == 0)
}

@(test)
thumbnail_worker_publishes_only_the_requested_pixels :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	_, err := deck.insert_shape(&f.doc, f.window.selected, default_shape(.Picture), PERSON, #load("../tests/fixtures/shape-tile.png", []u8))
	if !testing.expect_value(t, err, deck.Error.None) { return }
	cache := f.window.shapes.picture_views
	cache.async = true
	cache.handle.id = max(u64)
	pic := &f.doc.pictures[0]
	pic.validation = .Pending
	bounds := deck.slide_bounds(deck.SLIDE_RECT, {0, 0, 16, 9}, {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU})
	thumbnail_view(cache, pic, deck.SLIDE_RECT, deck.SLIDE_RECT, bounds)
	if !testing.expect(t, cache.worker != nil) { return }
	thread.join(cache.worker)
	begin_picture_frame(&f.window)
	source := thumbnail_view(cache, pic, deck.SLIDE_RECT, deck.SLIDE_RECT, bounds)
	testing.expect_value(t, pic.validation, deck.Picture_Validation.Verified)
	if !testing.expect_value(t, len(source.bytes), 4*16*9) { return }
	testing.expect_value(t, source.bytes[0], u8(226))
	testing.expect(t, cache.worker == nil && len(cache.decoded) == 0)
}

@(test)
test_modifier_click_claims_and_toggles_multi_selection :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	_ = window_canvas(w)

	s := deck.slide_by_id(&f.doc, w.selected)
	headline := headline_id(w, deck.title_field(s).info.id)
	body_id := deck.body_field(s).info.id
	notes_id := s.notes.info.id
	rect_id, rerr := deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
	testing.expect_value(t, rerr, deck.Error.None)
	box_id, berr := deck.insert_text_box(&f.doc, s.id, {4_000_000, 1_000_000, 2_000_000, 1_000_000}, PERSON)
	testing.expect_value(t, berr, deck.Error.None)
	w.notes_shown = true
	_ = window_canvas(w)

	// App wires claim_modified_press.
	app := window_app(w)
	testing.expect(t, app.claim_modified_press != nil)

	// Claim Shift, Ctrl, GUI on slide text objects; decline Alt and speaker notes.
	testing.expect(t, box_claim_modified_press(w, {has_target = true, target_id = headline, region = .Interior}, {.Ctrl}))
	testing.expect(t, box_claim_modified_press(w, {has_target = true, target_id = headline, region = .Interior}, {.Shift}))
	testing.expect(t, box_claim_modified_press(w, {has_target = true, target_id = body_id, region = .Interior}, {.GUI}))
	testing.expect(t, box_claim_modified_press(w, {has_target = true, target_id = box_id, region = .Interior}, {.Shift}))
	testing.expect(t, !box_claim_modified_press(w, {has_target = true, target_id = headline, region = .Interior}, {.Alt}))
	testing.expect(t, !box_claim_modified_press(w, {has_target = true, target_id = notes_id, region = .Interior}, {.Ctrl}))
	testing.expect(t, !box_claim_modified_press(w, {has_target = true, target_id = notes_id, region = .Interior}, {.Shift}))

	// Inside the currently focused field, Shift-only keeps extending text selection,
	// while Ctrl+click on that field or Shift+click on another box still claims.
	w.format.selection = {active = true, id = headline}
	testing.expect(t, !box_claim_modified_press(w, {has_target = true, target_id = headline, region = .Interior}, {.Shift}))
	testing.expect(t, box_claim_modified_press(w, {has_target = true, target_id = headline, region = .Interior}, {.Ctrl}))
	testing.expect(t, box_claim_modified_press(w, {has_target = true, target_id = body_id, region = .Interior}, {.Shift}))
	w.format.selection = {}

	// Toggle selection across title, rectangle, body and independent text box.
	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = headline, region = .Interior, modifiers = {.Ctrl}}))
	testing.expect_value(t, len(selected_objects(w)), 1)
	testing.expect_value(t, w.box.selected, deck.title_field(s).info.id)
	testing.expect(t, w.keyboard.canvas_active)

	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = rect_id, region = .Interior, modifiers = {.Shift}}))
	testing.expect_value(t, len(selected_objects(w)), 2)
	testing.expect(t, object_selected(w, deck.title_field(s).info.id) && object_selected(w, rect_id))

	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = body_id, region = .Interior, modifiers = {.Ctrl}}))
	testing.expect_value(t, len(selected_objects(w)), 3)
	testing.expect(t, object_selected(w, body_id))

	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = box_id, region = .Interior, modifiers = {.Shift}}))
	testing.expect_value(t, len(selected_objects(w)), 4)
	testing.expect(t, object_selected(w, box_id))

	// Ctrl+click on an already-selected object removes only that object.
	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = rect_id, region = .Interior, modifiers = {.Ctrl}}))
	testing.expect_value(t, len(selected_objects(w)), 3)
	testing.expect(t, !object_selected(w, rect_id))
	testing.expect(t, object_selected(w, deck.title_field(s).info.id) && object_selected(w, body_id) && object_selected(w, box_id))

	// Shift+click on a box border also toggles it out.
	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = body_id, region = .Border, modifiers = {.Shift}}))
	testing.expect_value(t, len(selected_objects(w)), 2)
	testing.expect(t, !object_selected(w, body_id))

	// Shift+click removes the remaining two objects down to an empty selection.
	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = headline, region = .Interior, modifiers = {.Shift}}))
	testing.expect_value(t, len(selected_objects(w)), 1)
	testing.expect_value(t, w.box.selected, box_id)
	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = box_id, region = .Interior, modifiers = {.Ctrl}}))
	testing.expect_value(t, len(selected_objects(w)), 0)
	testing.expect_value(t, w.box.selected, dagda.Object_Id(0))

	// Shift+drag on a resize handle still resizes rather than toggling selection.
	select_frame(w, rect_id)
	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = rect_id, region = .SE, modifiers = {.Shift}}))
	testing.expect_value(t, w.box.drag.target.id, rect_id)
	testing.expect_value(t, w.box.drag.edge, sdlhost.Edge_Region.SE)
	_ = box_pointer(w, {phase = .Cancel})
}

@(test)
test_escape_ends_text_editing_and_selects_box :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	_ = window_canvas(w)

	s := deck.slide_by_id(&f.doc, w.selected)
	headline := headline_id(w, deck.title_field(s).info.id)
	body_id := deck.body_field(s).info.id
	notes_id := s.notes.info.id
	box_id, berr := deck.insert_text_box(&f.doc, s.id, {4_000_000, 1_000_000, 2_000_000, 1_000_000}, PERSON)
	testing.expect_value(t, berr, deck.Error.None)
	w.notes_shown = true
	_ = window_canvas(w)

	rev_before := w.doc.revision
	history_before := deck.history_len(&f.doc)
	redo_before := deck.redo_len(&f.doc)

	// 1. Title placeholder: first Escape ends text editing and frame-selects title;
	//    undo history and revision stay unchanged; second Escape clears selection.
	w.format.selection = {active = true, id = headline, anchor = 3, caret = 3}
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect(t, !w.format.selection.active)
	testing.expect_value(t, w.box.selected, deck.title_field(s).info.id)
	testing.expect(t, w.keyboard.canvas_active)
	testing.expect_value(t, w.doc.revision, rev_before)
	testing.expect_value(t, deck.history_len(&f.doc), history_before)
	testing.expect_value(t, deck.redo_len(&f.doc), redo_before)
	canvas := window_canvas(w)
	frame_count, handle_count := 0, 0
	for el in canvas.elements {
		if el.info.role == "box.frame" { frame_count += 1 }
		if el.info.role == "box.handle" { handle_count += 1 }
	}
	testing.expect_value(t, frame_count, 1)
	testing.expect_value(t, handle_count, len(BOX_HANDLES))

	// Repeated Escape does not clear selection.
	testing.expect(t, !navigation_key(w, .Escape, {}, true, .Local))
	testing.expect_value(t, w.box.selected, deck.title_field(s).info.id)

	// Second Escape clears selection without touching undo history.
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect_value(t, w.box.selected, dagda.Object_Id(0))
	testing.expect(t, !w.keyboard.canvas_active)
	testing.expect_value(t, w.doc.revision, rev_before)
	testing.expect_value(t, deck.history_len(&f.doc), history_before)
	testing.expect_value(t, deck.redo_len(&f.doc), redo_before)

	// 2. Empty body placeholder (even when w.box.selected already matches from F2/Ctrl+Enter):
	//    first Escape ends text editing and keeps body frame-selected; arrow nudges it;
	//    second Escape clears selection.
	w.box.selected = body_id
	w.format.selection = {active = true, id = body_id, anchor = 0, caret = 0}
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect(t, !w.format.selection.active)
	testing.expect_value(t, w.box.selected, body_id)
	testing.expect(t, w.keyboard.canvas_active)
	body_before := deck.body_field(s).rect
	testing.expect(t, navigation_key(w, .Right, {}, false, .Local))
	testing.expect_value(t, deck.body_field(s).rect.x, body_before.x + BOX_NUDGE_EMU)
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect_value(t, w.box.selected, dagda.Object_Id(0))

	// 3. Independent text box: Escape frame-selects it, Ctrl+click adds another object,
	//    and Delete removes a frame-selected text box.
	w.format.selection = {active = true, id = box_id, anchor = 0, caret = 0}
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect(t, !w.format.selection.active)
	testing.expect_value(t, w.box.selected, box_id)
	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = headline, region = .Interior, modifiers = {.Ctrl}}))
	testing.expect_value(t, len(selected_objects(w)), 2)
	testing.expect(t, object_selected(w, box_id) && object_selected(w, deck.title_field(s).info.id))
	// Re-enter box edit, Escape to frame-select only box_id, then Delete removes it.
	w.format.selection = {active = true, id = box_id, anchor = 0, caret = 0}
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect_value(t, len(selected_objects(w)), 1)
	testing.expect_value(t, w.box.selected, box_id)
	testing.expect(t, navigation_key(w, .Delete, {}, false, .Local))
	testing.expect(t, !deck.text_box(s, box_id).live && deck.layer_index(s, box_id) < 0)

	// 4. Speaker notes: Escape leaves notes and returns keyboard focus to the canvas with nothing selected.
	rev_notes := w.doc.revision
	w.format.selection = {active = true, id = notes_id, anchor = 0, caret = 0}
	w.keyboard.canvas_active = false
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect(t, !w.format.selection.active)
	testing.expect_value(t, w.box.selected, dagda.Object_Id(0))
	testing.expect(t, w.keyboard.canvas_active)
	testing.expect_value(t, current_editor_region(w), Editor_Region.Canvas)
	testing.expect_value(t, w.doc.revision, rev_notes)

	// 5. Higher-priority Escape consumers still win while text is active.
	w.format.selection = {active = true, id = headline, anchor = 0, caret = 0}
	w.help.dialog = .About
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect_value(t, w.help.dialog, Help_Dialog.None)
	testing.expect(t, w.format.selection.active)

	testing.expect(t, symbol_open(w))
	testing.expect(t, w.symbol.open)
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect(t, !w.symbol.open)
	testing.expect(t, w.format.selection.active)

	w.painter.mode = .Sticky
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect_value(t, w.painter.mode, Painter_Mode.Off)
	testing.expect(t, w.format.selection.active)

	w.placement.active = true
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect(t, !w.placement.active)
	testing.expect(t, w.format.selection.active)

	w.chrome.layout_menu_open = true
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect(t, !w.chrome.layout_menu_open)
	testing.expect(t, w.format.selection.active)
}
