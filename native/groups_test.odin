#+test
package main

import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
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
	r := deck.slide_bounds(sb.rect, sheet, {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU})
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

// Dragging Selection Pane rows on a slide with groups (#85): onto a group
// row moves the object into the group, between a group's children joins
// it, below its last child leaves it; each drop is one undo step, a locked
// object does not move, and Alt+Up/Down still restack within the group.
@(test)
test_selection_pane_drag_into_and_out_of_groups :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	s := deck.slide_by_id(&f.doc, w.selected)
	r1, _ := deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
	e1, _ := deck.insert_shape(&f.doc, s.id, default_shape(.Ellipse), PERSON)
	r2, _ := deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
	g, res := deck.group_objects(&f.doc, s.id, []dagda.Object_Id{r1, e1}, PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, command_run(w, .Toggle_Selection_Pane, .Local))
	window_canvas(w)

	rows :: proc(w: ^Window, s: ^deck.Slide) -> (out: [8]dagda.Object_Id) {
		_ = selection_pane_visible_objects(s, out[:])
		return
	}
	// Front to back: r2, the group, e1, r1, body, title.
	testing.expect_value(t, rows(w, s), [8]dagda.Object_Id{r2, g, e1, r1, deck.body_field(s).info.id, deck.title_field(s).info.id, 0, 0})

	drag :: proc(t: ^testing.T, w: ^Window, obj: dagda.Object_Id, from_row: int, to: f32) {
		window_canvas(w)
		vp := w.selection_pane.list_rect
		step := w.selection_pane.row_step
		row := obj ~ w.selection_pane.mask
		press := dagda.Point{vp.x + 40, vp.y + f32(from_row) * step + 10}
		drop := dagda.Point{vp.x + 40, vp.y + to * step}
		testing.expect(t, selection_pane_pointer(w, {phase = .Press, has_target = true, target_id = row, point = press}))
		testing.expect(t, selection_pane_pointer(w, {phase = .Move, has_target = true, target_id = row, point = drop}))
		testing.expect(t, w.selection_pane.drag.moving)
		testing.expect(t, selection_pane_pointer(w, {phase = .Release, has_target = true, target_id = row, point = drop}))
		window_canvas(w)
	}

	// Onto the group's row: into the group, in front of its objects.
	before := deck.history_len(&f.doc)
	window_canvas(w)
	vp := w.selection_pane.list_rect
	step := w.selection_pane.row_step
	row := r2 ~ w.selection_pane.mask
	testing.expect(t, selection_pane_pointer(w, {phase = .Press, has_target = true, target_id = row, point = {vp.x + 40, vp.y + 10}}))
	testing.expect(t, selection_pane_pointer(w, {phase = .Move, has_target = true, target_id = row, point = {vp.x + 40, vp.y + 1.5 * step}}))
	testing.expect_value(t, w.selection_pane.drag.into, g)
	testing.expect(t, selection_pane_pointer(w, {phase = .Release, has_target = true, target_id = row, point = {vp.x + 40, vp.y + 1.5 * step}}))
	window_canvas(w)
	testing.expect_value(t, deck.history_len(&f.doc), before + 1)
	testing.expect_value(t, deck.group_of(s, r2), g)
	testing.expect_value(t, rows(w, s), [8]dagda.Object_Id{g, r2, e1, r1, deck.body_field(s).info.id, deck.title_field(s).info.id, 0, 0})
	testing.expect_value(t, w.box.selected, r2)

	// Between the group's children: still in the group, between e1 and r1.
	drag(t, w, r2, 1, 3)
	testing.expect_value(t, deck.group_of(s, r2), g)
	testing.expect_value(t, rows(w, s), [8]dagda.Object_Id{g, e1, r2, r1, deck.body_field(s).info.id, deck.title_field(s).info.id, 0, 0})

	// Below the group's last child: out of the group, behind it.
	drag(t, w, r2, 2, 4)
	testing.expect_value(t, deck.group_of(s, r2), dagda.Object_Id(0))
	testing.expect_value(t, rows(w, s), [8]dagda.Object_Id{g, e1, r1, r2, deck.body_field(s).info.id, deck.title_field(s).info.id, 0, 0})
	testing.expect_value(t, deck.history_len(&f.doc), before + 3)

	// Each drop is one undo step.
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, deck.group_of(s, r2), g)
	testing.expect_value(t, rows(w, s), [8]dagda.Object_Id{g, e1, r2, r1, deck.body_field(s).info.id, deck.title_field(s).info.id, 0, 0})
	testing.expect(t, redo_for_author(w, PERSON))
	testing.expect_value(t, deck.group_of(s, r2), dagda.Object_Id(0))

	// A locked object does not move.
	testing.expect(t, deck.set_locked(&f.doc, s.id, []dagda.Object_Id{e1}, true, PERSON).changed)
	revision := f.doc.revision
	drag(t, w, e1, 1, 4)
	testing.expect_value(t, f.doc.revision, revision)
	testing.expect_value(t, deck.group_of(s, e1), g)
	testing.expect(t, deck.set_locked(&f.doc, s.id, []dagda.Object_Id{e1}, false, PERSON).changed)

	// Alt+Down still moves a row within its group.
	select_frame(w, e1)
	select_in_tree(w, e1)
	window_canvas(w)
	testing.expect(t, keyboard_action(w, {name = "selection_pane.move_down", source = .Key, origin = .Local}))
	testing.expect_value(t, rows(w, s), [8]dagda.Object_Id{g, r1, e1, r2, deck.body_field(s).info.id, deck.title_field(s).info.id, 0, 0})
}

// The object context menu (#85): Group when two or more objects are
// selected, Ungroup on a group, and a selected group's frame opens the
// object menu for the group, which Shift+F10 also opens.
@(test)
test_group_and_ungroup_in_the_object_context_menu :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	s := deck.slide_by_id(&f.doc, w.selected)
	a, _ := deck.insert_shape(&f.doc, s.id, {kind = .Rectangle, rect = {1_000_000, 1_000_000, 1_000_000, 1_000_000}, fill = deck.color_from_rgba({200, 40, 40, 255})}, PERSON)
	b, _ := deck.insert_shape(&f.doc, s.id, {kind = .Ellipse, rect = {3_000_000, 1_000_000, 1_000_000, 1_000_000}, fill = deck.color_from_rgba({40, 40, 200, 255})}, PERSON)

	item :: proc(w: ^Window, owner: dagda.Object_Id, op: Object_Menu_Action) -> (sdlhost.Menu_Item, bool) {
		slot := object_menu_slot_for(w, owner)
		if slot == nil { return {}, false }
		for it, i in slot.top[:slot.top_count] { if slot.top_ops[i] == op { return it, true } }
		return {}, false
	}
	roles :: proc(w: ^Window, owner: dagda.Object_Id) -> (out: [OBJECT_TOP_CAP]string, n: int) {
		slot := object_menu_slot_for(w, owner)
		if slot == nil { return }
		for it in slot.top[:slot.top_count] { out[n] = it.info.role; n += 1 }
		return
	}

	// One object selected: Group is there but off, Ungroup off.
	select_frame(w, a)
	window_canvas(w)
	group_item, has_group := item(w, a, .Group)
	ungroup_item, has_ungroup := item(w, a, .Ungroup)
	testing.expect(t, has_group && has_ungroup)
	testing.expect(t, !group_item.enabled && !ungroup_item.enabled)
	r, rn := roles(w, a)
	testing.expect_value(t, rn, 14)
	testing.expect_value(t, r[6], "object.align_menu")
	testing.expect_value(t, r[7], "object.group")
	testing.expect_value(t, r[8], "object.ungroup")

	// Two selected: Group on either one's menu groups them, one undo step.
	toggle_object_selection(w, b)
	window_canvas(w)
	group_item, _ = item(w, b, .Group)
	testing.expect(t, group_item.enabled)
	before := deck.history_len(&f.doc)
	changed, handled := object_menu_action(w, group_item.info.id, .Local)
	testing.expect(t, handled && changed)
	testing.expect_value(t, deck.history_len(&f.doc), before + 1)
	g := w.box.selected
	testing.expect(t, deck.is_group(s, g))

	// The selected group's frame has the object menu for the group.
	window_canvas(w)
	slot := object_menu_slot_for(w, g)
	if !testing.expect(t, slot != nil) { return }
	testing.expect_value(t, slot.kind, Object_Menu_Kind.Group)
	r, rn = roles(w, g)
	testing.expect_value(t, rn, 11)
	testing.expect_value(t, r[0], "object.cut")
	testing.expect_value(t, r[5], "object.align_menu")
	testing.expect_value(t, r[6], "object.group")
	testing.expect_value(t, r[7], "object.ungroup")
	testing.expect_value(t, r[8], "object.size_position")
	testing.expect_value(t, r[10], "object.delete")
	row := false
	for menu in w.menus.rows { if menu.target_id == g && len(menu.items) == rn { row = true } }
	testing.expect(t, row)
	group_item, _ = item(w, g, .Group)
	ungroup_item, _ = item(w, g, .Ungroup)
	testing.expect(t, !group_item.enabled && ungroup_item.enabled)
	// Shift+F10 on the selected group opens the same menu.
	target, ok := window_context_menu_target(w, 0, false)
	testing.expect(t, ok)
	testing.expect_value(t, target, g)

	// Bring to Front from the group's menu restacks the group.
	front: sdlhost.Menu_Item
	front = slot.front_sub[0]
	testing.expect(t, !front.enabled) // already in front

	// Ungroup from the group's menu, even with something else selected.
	select_frame(w, 0)
	window_canvas(w)
	ungroup_item, _ = item(w, g, .Ungroup)
	testing.expect(t, ungroup_item.enabled)
	before = deck.history_len(&f.doc)
	changed, handled = object_menu_action(w, ungroup_item.info.id, .Local)
	testing.expect(t, handled && changed)
	testing.expect_value(t, deck.history_len(&f.doc), before + 1)
	testing.expect(t, !deck.is_group(s, g))
	testing.expect_value(t, len(selected_objects(w)), 2)
	window_canvas(w)
	testing.expect(t, object_menu_slot_for(w, g) == nil)
}
