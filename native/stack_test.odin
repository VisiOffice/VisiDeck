#+test
package main

import "core:testing"
import "dagda:dagda"
import deck "../deck"

// Arrange > Stack Layout… (#86) sets a group's stack in one undo step, and
// dragging a child of a stack reorders it.
@(test)
test_stack_dialog_and_drag_reorder :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	s := deck.slide_by_id(&f.doc, w.selected)
	ink := deck.color_from_rgba({60, 90, 160, 255})
	ids: [3]dagda.Object_Id
	for i in 0 ..< 3 {
		ids[i], _ = deck.insert_shape(&f.doc, s.id, {kind = .Rectangle, rect = {i32(1_000_000 + 2_500_000 * i), 2_000_000, 2_000_000, 1_000_000}, fill = ink}, PERSON)
	}
	g, res := deck.group_objects(&f.doc, s.id, ids[:], PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	select_frame(w, g)
	window_canvas(w)
	testing.expect(t, command_available(w, .Stack_Layout))
	testing.expect(t, command_run(w, .Stack_Layout, .Local))
	testing.expect(t, w.stack.open && dialog_open(w))
	window_canvas(w)
	buf := make([]dagda.Canvas_Element, 64, context.temp_allocator)
	shown := buf[:stack_dialog_elements(w, buf)]
	testing.expect_value(t, len(shown), 2 + STACK_VIEW_ID_COUNT - 1)
	testing.expect_value(t, shown[1].info.role, ROLE_STACK_DIALOG)

	// Row, centred, 4 pt more gap, then Apply: one undo step.
	before := deck.history_len(&f.doc)
	_, _ = stack_dialog_action(w, stack_id(w, STACK_ID_DIRECTION + 1))
	_, _ = stack_dialog_action(w, stack_id(w, STACK_ID_ALIGN + 1))
	_, _ = stack_dialog_action(w, stack_id(w, STACK_ID_GAP + 2))
	testing.expect_value(t, w.stack.settings.gap, 16 * deck.EMU_PER_POINT)
	changed, handled := stack_dialog_action(w, stack_id(w, STACK_ID_APPLY))
	testing.expect(t, changed && handled)
	testing.expect(t, !w.stack.open)
	testing.expect_value(t, deck.history_len(&f.doc), before + 1)
	st := deck.stack_of(s, g)
	if !testing.expect(t, st != nil) { return }
	testing.expect_value(t, st.direction, deck.Stack_Direction.Row)
	r0, _ := deck.object_rect(&f.doc, s, ids[0])
	r1, _ := deck.object_rect(&f.doc, s, ids[1])
	testing.expect_value(t, r1.x, r0.x + r0.width + 16 * deck.EMU_PER_POINT)

	// Escape closes the dialog without a change.
	window_canvas(w)
	testing.expect(t, command_run(w, .Stack_Layout, .Local))
	_, _ = stack_dialog_action(w, stack_id(w, STACK_ID_DIRECTION + 2))
	testing.expect(t, stack_dialog_key(w, .Escape, {}))
	testing.expect_value(t, deck.stack_of(s, g).direction, deck.Stack_Direction.Row)

	// Entered, the first child dragged past the last goes to the end.
	window_canvas(w)
	sheet := editor_slide_bounds(w)
	first := deck.slide_bounds(r0, sheet, {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU})
	testing.expect(t, group_enter(w, g, {first.x + first.width / 2, first.y + first.height / 2}))
	testing.expect_value(t, w.box.selected, ids[0])
	window_canvas(w)
	r2, _ := deck.object_rect(&f.doc, s, ids[2])
	last := deck.slide_bounds(r2, sheet, {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU})
	press := dagda.Point{first.x + first.width / 2, first.y + first.height / 2}
	drop := dagda.Point{last.x + last.width, press.y}
	before = deck.history_len(&f.doc)
	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = ids[0], region = .Interior, point = press}))
	_ = box_pointer(w, {phase = .Move, point = drop})
	_ = box_pointer(w, {phase = .Release, point = drop})
	testing.expect_value(t, deck.history_len(&f.doc), before + 1)
	kids: [8]dagda.Object_Id
	n := deck.stack_children(s, g, kids[:])
	testing.expect_value(t, n, 3)
	testing.expect_value(t, kids[2], ids[0])
	// It sits in its slot, not where it was dropped.
	moved, _ := deck.object_rect(&f.doc, s, ids[0])
	prev, _ := deck.object_rect(&f.doc, s, ids[2])
	testing.expect_value(t, moved.x, prev.x + prev.width + 16 * deck.EMU_PER_POINT)
	testing.expect_value(t, moved.y, r0.y)
	testing.expect_value(t, deck.undo(&f.doc, PERSON).err, deck.Error.None)
	n = deck.stack_children(s, g, kids[:])
	testing.expect_value(t, kids[0], ids[0])
}
