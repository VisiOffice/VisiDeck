#+test
package main

import "core:testing"
import "dagda:dagda"
import deck "../deck"

@(test)
test_lock_command_toggles_as_one_step_and_blocks_moves :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.test_object_clipboard = []u8{}
	defer cleanup_test_object_clipboard(w)
	s := deck.slide_by_id(&f.doc, w.selected)
	box_id, berr := deck.insert_text_box(&f.doc, s.id, {1_000_000, 1_000_000, 3_000_000, 1_000_000}, PERSON)
	testing.expect_value(t, berr, deck.Error.None)
	rect_id, rerr := deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
	testing.expect_value(t, rerr, deck.Error.None)
	window_canvas(w)

	// Arrange > Lock on the selected box is one undo step.
	select_frame(w, box_id)
	window_canvas(w)
	testing.expect(t, command_available(w, .Lock))
	testing.expect_value(t, command_label(w, .Lock), "Lock")
	testing.expect(t, command_available(w, .Shape_Delete))
	before := deck.history_len(&f.doc)
	testing.expect(t, command_run(w, .Lock, .Local))
	testing.expect_value(t, deck.history_len(&f.doc), before + 1)
	testing.expect(t, deck.object_locked(&f.doc, box_id))
	canvas := window_canvas(w)
	testing.expect_value(t, command_label(w, .Lock), "Unlock")
	for c in ([?]Command{.Shape_Delete, .Cut, .Front, .Back, .Forward, .Backward, .Center_On_Slide, .Middle_On_Slide}) {
		testing.expect(t, !command_available(w, c))
	}
	testing.expect(t, command_available(w, .Copy))

	// The object menu offers Unlock and no Delete.
	menu, ok := find_object_menu(w, box_id)
	testing.expect(t, ok)
	lock_item, has_lock := find_menu_item(menu.items, "object.lock")
	testing.expect(t, has_lock && lock_item.enabled)
	testing.expect_value(t, lock_item.text, "Unlock")
	delete_item, _ := find_menu_item(menu.items, "object.delete")
	testing.expect(t, !delete_item.enabled)

	// The selection shows the lock instead of resize handles.
	frame_els := canvas.elements
	saw_lock, saw_handle := false, false
	for el in frame_els {
		if el.info.role == "box.lock" { saw_lock = true }
		if el.info.role == "box.handle" { saw_handle = true }
	}
	testing.expect(t, saw_lock)
	testing.expect(t, !saw_handle)

	// A drag, a nudge and the Delete key leave it where it is.
	b := deck.text_box(s, box_id)
	start_rect := b.field.rect
	testing.expect(t, box_pointer(w, {phase = .Press, has_target = true, target_id = box_id, region = .Border}))
	testing.expect_value(t, w.box.selected, box_id)
	_ = box_pointer(w, {phase = .Move, point = {40, 30}})
	_ = box_pointer(w, {phase = .Release, point = {40, 30}})
	testing.expect_value(t, deck.text_box(s, box_id).field.rect, start_rect)
	_ = navigation_key(w, .Right, {}, false, .Local)
	_ = navigation_key(w, .Delete, {}, false, .Local)
	testing.expect_value(t, deck.text_box(s, box_id).field.rect, start_rect)
	testing.expect(t, deck.layer_index(s, box_id) >= 0)
	testing.expect_value(t, deck.history_len(&f.doc), before + 1)

	// Text in a locked box is still editable.
	testing.expect(t, window_commit(w, box_id, "Locked but editable"))
	testing.expect_value(t, string(deck.text_box(s, box_id).field.text), "Locked but editable")
	testing.expect(t, deck.object_locked(&f.doc, box_id))

	// In a multi-selection only the unlocked rectangle moves and is deleted.
	window_canvas(w)
	select_frame(w, box_id)
	toggle_object_selection(w, rect_id)
	window_canvas(w)
	testing.expect_value(t, command_label(w, .Lock), "Lock")
	_, sh, _ := deck.find_shape(&f.doc, rect_id)
	rect_before := sh.rect
	testing.expect(t, navigation_key(w, .Down, {}, false, .Local))
	_, sh, _ = deck.find_shape(&f.doc, rect_id)
	testing.expect(t, sh.rect != rect_before)
	testing.expect_value(t, deck.text_box(s, box_id).field.rect, start_rect)
	window_canvas(w)
	testing.expect(t, command_run(w, .Shape_Delete, .Local))
	testing.expect(t, deck.layer_index(s, rect_id) < 0)
	testing.expect(t, deck.layer_index(s, box_id) >= 0)
	testing.expect_value(t, w.box.selected, box_id)

	// Undo the delete and the nudge, then unlock through the object menu.
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect(t, undo_for_author(w, PERSON))
	window_canvas(w)
	menu, _ = find_object_menu(w, box_id)
	lock_item, _ = find_menu_item(menu.items, "object.lock")
	changed, handled := menu_context_action(w, lock_item.info.id, .Driver)
	testing.expect(t, changed && handled)
	testing.expect(t, !deck.object_locked(&f.doc, box_id))
	window_canvas(w)
	testing.expect(t, command_available(w, .Shape_Delete))
}

@(test)
test_lock_align_keeps_locked_member_as_anchor :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	s := deck.slide_by_id(&f.doc, w.selected)
	a, _ := deck.insert_shape(&f.doc, s.id, {kind = .Rectangle, rect = {500_000, 500_000, 1_000_000, 1_000_000}, fill = deck.color_transparent(), outline = deck.color_transparent()}, PERSON)
	b, _ := deck.insert_shape(&f.doc, s.id, {kind = .Rectangle, rect = {3_000_000, 2_000_000, 1_000_000, 1_000_000}, fill = deck.color_transparent(), outline = deck.color_transparent()}, PERSON)
	ids := [1]dagda.Object_Id{b}
	testing.expect(t, deck.set_locked(&f.doc, s.id, ids[:], true, PERSON).changed)
	window_canvas(w)
	select_frame(w, a)
	toggle_object_selection(w, b)
	window_canvas(w)
	// The locked rectangle anchors Align Right; only the unlocked one moves.
	testing.expect(t, command_run(w, .Align_Right_Edge, .Local))
	_, sa, _ := deck.find_shape(&f.doc, a)
	_, sb, _ := deck.find_shape(&f.doc, b)
	testing.expect_value(t, sb.rect.x, i32(3_000_000))
	testing.expect_value(t, sa.rect.x, i32(3_000_000))
	// With every member locked, nothing is available to move.
	testing.expect(t, undo_for_author(w, PERSON))
	all := [2]dagda.Object_Id{a, b}
	testing.expect(t, deck.set_locked(&f.doc, s.id, all[:], true, PERSON).changed)
	window_canvas(w)
	testing.expect(t, !command_available(w, .Align_Left_Edge))
	testing.expect(t, !command_available(w, .Shape_Delete))
	testing.expect_value(t, command_label(w, .Lock), "Unlock")
	testing.expect(t, command_run(w, .Lock, .Local))
	testing.expect(t, !deck.object_locked(&f.doc, a) && !deck.object_locked(&f.doc, b))
}
