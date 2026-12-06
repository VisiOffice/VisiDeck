package main

import "core:testing"
import deck "../deck"

@(test)
test_box_resize_limits_and_slide_intersection :: proc(t: ^testing.T) {
	rect := deck.DEFAULT_BODY_RECT
	left := box_offset(rect, .W, i64(rect.width), 0)
	right := box_offset(rect, .E, -i64(rect.width), 0)
	top := box_offset(rect, .N, 0, i64(rect.height))
	bottom := box_offset(rect, .S, 0, -i64(rect.height))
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
		moved := box_offset(rect, .Border, delta, delta)
		testing.expect(t, deck.valid_rect(moved))
		testing.expect_value(t, moved.width, rect.width)
		testing.expect_value(t, moved.height, rect.height)
		for corner in BOX_HANDLES {
			testing.expect(t, deck.valid_rect(box_offset(moved, corner, -delta, -delta)))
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
	_ = window_canvas(w)
	headline := headline_id(w, f.a.object.id)
	sheet := editor_slide_bounds(w)
	testing.expect_value(t, sheet, SLIDE_BOUNDS_WITH_NOTES)

	// The drawn headline is the stored rect projected onto the small sheet.
	testing.expect_value(t, box_bounds(w, f.a), deck.slide_bounds(f.a.rect, sheet))

	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = headline, region = .Border}))
	testing.expect(t, box_pointer(w, {phase = .Move, point = {74, 37}}))
	_ = box_pointer(w, {phase = .Release, point = {74, 37}})
	saved, _ := deck.snapshot(w.doc, f.a.object.id)
	want_dx := i32(74 * deck.SLIDE_WIDTH_EMU / i64(sheet.width))
	want_dy := i32(37 * deck.SLIDE_HEIGHT_EMU / i64(sheet.height))
	testing.expect_value(t, saved.rect.x - f.a.rect.x, want_dx)
	testing.expect_value(t, saved.rect.y - f.a.rect.y, want_dy)
	testing.expect_value(t, saved.rect.width, f.a.rect.width)
}
