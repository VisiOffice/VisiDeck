package main

import "core:testing"
import "dagda:dagda"
import deck "../deck"

// Arrange > Group and Ungroup (#85) on the canvas: a click on a grouped
// object selects the group, a drag moves the whole group, a double-click
// enters it, Escape steps out, and the Selection Pane lists the tree.
@(test)
test_group_commands_selection_and_pane :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	s := deck.slide_by_id(&f.doc, w.selected)
	a, _ := deck.insert_shape(&f.doc, s.id, {kind = .Rectangle, rect = {1_000_000, 1_000_000, 1_000_000, 1_000_000}, fill = deck.color_from_rgba({200, 40, 40, 255})}, PERSON)
	b, _ := deck.insert_shape(&f.doc, s.id, {kind = .Ellipse, rect = {3_000_000, 1_000_000, 1_000_000, 1_000_000}, fill = deck.color_from_rgba({40, 40, 200, 255})}, PERSON)
	window_canvas(w)

	// Group needs two objects.
	select_frame(w, a)
	window_canvas(w)
	testing.expect(t, !command_available(w, .Group))
	testing.expect(t, !command_available(w, .Ungroup))
	toggle_object_selection(w, b)
	window_canvas(w)
	testing.expect(t, command_available(w, .Group))
	before := deck.history_len(&f.doc)
	testing.expect(t, command_run(w, .Group, .Local))
	testing.expect_value(t, deck.history_len(&f.doc), before + 1)
	g := w.box.selected
	testing.expect(t, deck.is_group(s, g))
	testing.expect_value(t, deck.group_name(s, g), "Group 1")
	testing.expect(t, command_available(w, .Ungroup))

	// The selected group has one frame and an element that takes presses.
	canvas := window_canvas(w)
	overlay := false
	for el in canvas.elements { if el.info.id == g && el.info.role == deck.ROLE_GROUP { overlay = true } }
	testing.expect(t, overlay)

	// A press on one of its objects selects the group; a drag moves both.
	select_frame(w, 0)
	window_canvas(w)
	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = b, region = .Interior, point = {100, 100}}))
	testing.expect_value(t, w.box.selected, g)
	_ = box_pointer(w, {phase = .Move, point = {110, 100}})
	_ = box_pointer(w, {phase = .Release, point = {110, 100}})
	_, sa, _ := deck.find_shape(&f.doc, a)
	_, sb, _ := deck.find_shape(&f.doc, b)
	testing.expect(t, sa.rect.x > 1_000_000 && sb.rect.x > 3_000_000, "both moved")
	testing.expect_value(t, sb.rect.x - sa.rect.x, i32(2_000_000))
	testing.expect_value(t, deck.history_len(&f.doc), before + 2)

	// Double-click enters the group and selects the object under the pointer.
	window_canvas(w)
	sheet := editor_slide_bounds(w)
	r := deck.slide_bounds(sb.rect, sheet)
	inside := dagda.Point{r.x + r.width / 2, r.y + r.height / 2}
	testing.expect(t, group_enter(w, g, inside))
	testing.expect_value(t, w.box.selected, b)
	testing.expect_value(t, w.box.entered, g)
	// While entered, a press on the other object selects it alone.
	window_canvas(w)
	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = a, region = .Interior, point = {50, 50}}))
	_ = box_pointer(w, {phase = .Release, point = {50, 50}})
	testing.expect_value(t, w.box.selected, a)
	// Escape steps out to the group, then clears.
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect_value(t, w.box.selected, g)
	testing.expect_value(t, w.box.entered, dagda.Object_Id(0))

	// The Selection Pane lists the group above its objects.
	rows: [SELECTION_PANE_ROWS]dagda.Object_Id
	n := selection_pane_visible_objects(s, rows[:])
	if testing.expect(t, n >= 3) {
		at := -1
		for id, i in rows[:n] { if id == g { at = i } }
		testing.expect(t, at >= 0 && at + 2 < n + 1)
		testing.expect_value(t, rows[at + 1], b)
		testing.expect_value(t, rows[at + 2], a)
	}

	// Lock and Delete act on the whole group.
	window_canvas(w)
	testing.expect(t, command_run(w, .Lock, .Local))
	testing.expect(t, deck.object_locked(&f.doc, a) && deck.object_locked(&f.doc, b))
	window_canvas(w)
	testing.expect(t, !command_available(w, .Shape_Delete))
	testing.expect(t, command_run(w, .Lock, .Local))
	window_canvas(w)
	testing.expect(t, command_available(w, .Shape_Delete))

	// Ungroup selects what was in the group; undo puts the group back.
	testing.expect(t, command_run(w, .Ungroup, .Local))
	testing.expect(t, !deck.is_group(s, g))
	testing.expect_value(t, len(selected_objects(w)), 2)
	testing.expect_value(t, deck.undo(&f.doc, PERSON).err, deck.Error.None)
	testing.expect(t, deck.is_group(s, g))
}
