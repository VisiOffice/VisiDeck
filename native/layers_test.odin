package main

import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

find_object_menu :: proc(w: ^Window, target_id: dagda.Object_Id) -> (sdlhost.Context_Menu, bool) {
	for row in w.menus.rows[2*OUTLINE_PAGE_SIZE:] {
		if row.target_id == target_id && len(row.items) > 0 {
			return row, true
		}
	}
	return {}, false
}

find_submenu_items :: proc(w: ^Window, parent_id: dagda.Object_Id) -> ([]sdlhost.Menu_Item, bool) {
	for sub in w.menus.objects.submenus {
		if sub.item_id == parent_id && len(sub.items) > 0 {
			return sub.items, true
		}
	}
	return nil, false
}

find_menu_item :: proc(items: []sdlhost.Menu_Item, role: string) -> (sdlhost.Menu_Item, bool) {
	for it in items {
		if it.info.role == role { return it, true }
	}
	return {}, false
}

cleanup_test_object_clipboard :: proc(w: ^Window) {
	if buf, ok := w.test_object_clipboard.?; ok {
		delete(buf)
		w.test_object_clipboard = nil
	}
}

@(test)
test_object_context_menu_layout_submenus_and_disabled_states :: proc(t: ^testing.T) {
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
	line_id, lerr := deck.insert_shape(&f.doc, s.id, default_shape(.Line), PERSON)
	testing.expect_value(t, lerr, deck.Error.None)
	// Put box on top so title is at bottom (layer 0), body at 1, rect at 2, line at 3, box at top (4).
	s = deck.slide_by_id(&f.doc, w.selected)
	_, rev := deck.object_revision(&f.doc, box_id)
	testing.expect_value(t, deck.change_layer(&f.doc, {box_id, rev}, deck.layer_count(s) - 1, PERSON).err, deck.Error.None)
	window_canvas(w)

	headline := headline_id(w, s.title.info.id)

	// 1. Text box (top layer): exact 10 top-level items in order.
	box_menu, has_box := find_object_menu(w, box_id)
	testing.expect(t, has_box)
	want_text_roles := [?]string{
		"object.cut", "object.copy", "object.paste", "object.edit_text",
		"object.bring_to_front_menu", "object.send_to_back_menu",
		"object.align_menu", "object.fill_menu", "object.outline_menu", "object.delete",
	}
	want_text_labels := [?]string{
		"Cut", "Copy", "Paste", "Edit Text",
		"Bring to Front", "Send to Back",
		"Align", "Fill", "Outline", "Delete",
	}
	testing.expect_value(t, len(box_menu.items), len(want_text_roles))
	for want_role, i in want_text_roles {
		testing.expect_value(t, box_menu.items[i].info.role, want_role)
		testing.expect_value(t, box_menu.items[i].text, want_text_labels[i])
	}
	// Disabled states on top text box with empty clipboard.
	testing.expect(t, box_menu.items[0].enabled)  // Cut
	testing.expect(t, box_menu.items[1].enabled)  // Copy
	testing.expect(t, !box_menu.items[2].enabled) // Paste (empty clipboard)
	testing.expect(t, box_menu.items[3].enabled)  // Edit Text
	testing.expect(t, !box_menu.items[4].enabled) // Bring to Front ▸ (already top)
	testing.expect(t, box_menu.items[5].enabled)  // Send to Back ▸
	testing.expect(t, box_menu.items[6].enabled)  // Align ▸
	testing.expect(t, !box_menu.items[7].enabled) // Fill ▸ (text box has no fill)
	testing.expect(t, !box_menu.items[8].enabled) // Outline ▸ (text box has no outline)
	testing.expect(t, box_menu.items[9].enabled)  // Delete

	// Submenus bound for Bring to Front, Send to Back, Align, Fill, Outline.
	front_sub, has_front := find_submenu_items(w, box_menu.items[4].info.id)
	testing.expect(t, has_front && len(front_sub) == 2)
	testing.expect_value(t, front_sub[0].text, "Bring to Front")
	testing.expect_value(t, front_sub[1].text, "Bring Forward")
	testing.expect(t, !front_sub[0].enabled && !front_sub[1].enabled)

	back_sub, has_back := find_submenu_items(w, box_menu.items[5].info.id)
	testing.expect(t, has_back && len(back_sub) == 2)
	testing.expect_value(t, back_sub[0].text, "Send to Back")
	testing.expect_value(t, back_sub[1].text, "Send Backward")
	testing.expect(t, back_sub[0].enabled && back_sub[1].enabled)

	align_sub, has_align := find_submenu_items(w, box_menu.items[6].info.id)
	testing.expect(t, has_align && len(align_sub) == 2)
	testing.expect_value(t, align_sub[0].text, "Center on Slide")
	testing.expect_value(t, align_sub[1].text, "Middle on Slide")
	testing.expect(t, align_sub[0].enabled && align_sub[1].enabled)

	fill_sub, has_fill := find_submenu_items(w, box_menu.items[7].info.id)
	testing.expect(t, has_fill && len(fill_sub) == OBJECT_COLOR_CHOICES)
	testing.expect_value(t, fill_sub[OBJECT_COLOR_CHOICES - 1].text, "No Fill")
	testing.expect(t, !fill_sub[0].enabled)

	outline_sub, has_outline := find_submenu_items(w, box_menu.items[8].info.id)
	testing.expect(t, has_outline && len(outline_sub) == OBJECT_COLOR_CHOICES)
	testing.expect_value(t, outline_sub[OBJECT_COLOR_CHOICES - 1].text, "No Outline")
	testing.expect(t, !outline_sub[0].enabled)

	// 2. Title & Body placeholders: same 10 items, Cut and Delete disabled, Copy and Edit Text enabled.
	for ph_id in ([2]dagda.Object_Id{headline, s.body.info.id}) {
		ph_menu, has_ph := find_object_menu(w, ph_id)
		testing.expect(t, has_ph)
		testing.expect_value(t, len(ph_menu.items), len(want_text_roles))
		testing.expect(t, !ph_menu.items[0].enabled) // Cut disabled on placeholder
		testing.expect(t, ph_menu.items[1].enabled)  // Copy enabled
		testing.expect(t, !ph_menu.items[2].enabled) // Paste disabled (empty)
		testing.expect(t, ph_menu.items[3].enabled)  // Edit Text enabled
		testing.expect(t, !ph_menu.items[7].enabled) // Fill disabled
		testing.expect(t, !ph_menu.items[8].enabled) // Outline disabled
		testing.expect(t, !ph_menu.items[9].enabled) // Delete disabled on placeholder
	}

	// 3. Rectangle & Line shapes: 9 items (no Edit Text); Fill & Outline follow shape rules.
	rect_menu, has_rect := find_object_menu(w, rect_id)
	testing.expect(t, has_rect && len(rect_menu.items) == 9)
	_, has_rect_edit := find_menu_item(rect_menu.items, "object.edit_text")
	testing.expect(t, !has_rect_edit)
	rect_fill, _ := find_menu_item(rect_menu.items, "object.fill_menu")
	rect_outline, _ := find_menu_item(rect_menu.items, "object.outline_menu")
	testing.expect(t, rect_fill.enabled && rect_outline.enabled)

	line_menu, has_line := find_object_menu(w, line_id)
	testing.expect(t, has_line && len(line_menu.items) == 9)
	line_fill, _ := find_menu_item(line_menu.items, "object.fill_menu")
	line_outline, _ := find_menu_item(line_menu.items, "object.outline_menu")
	testing.expect(t, !line_fill.enabled && line_outline.enabled)

	// 4. Every menu item and submenu item ID is non-zero and globally unique.
	seen := make(map[dagda.Object_Id]bool)
	defer delete(seen)
	app := window_app(w)
	for m in app.menus {
		for it in m.items {
			testing.expect(t, it.info.id != 0 && !seen[it.info.id])
			seen[it.info.id] = true
		}
	}
	for row in app.context_menus {
		for it in row.items {
			testing.expect(t, it.info.id != 0 && !seen[it.info.id])
			seen[it.info.id] = true
		}
	}
	for sub in app.submenus {
		for it in sub.items {
			testing.expect(t, it.info.id != 0 && !seen[it.info.id])
			seen[it.info.id] = true
		}
	}
}

@(test)
test_object_context_menu_actions_undo_targeting_and_id_stability :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.test_object_clipboard = []u8{}
	defer cleanup_test_object_clipboard(w)

	s := deck.slide_by_id(&f.doc, w.selected)
	box1, err1 := deck.insert_text_box(&f.doc, s.id, {500_000, 600_000, 2_500_000, 800_000}, PERSON)
	testing.expect_value(t, err1, deck.Error.None)
	box2, err2 := deck.insert_text_box(&f.doc, s.id, {3_500_000, 2_000_000, 2_500_000, 800_000}, PERSON)
	testing.expect_value(t, err2, deck.Error.None)
	rect_id, err3 := deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
	testing.expect_value(t, err3, deck.Error.None)
	testing.expect(t, window_commit(w, box1, "First box"))
	window_canvas(w)

	// Record box1's item IDs before operations to verify ID stability across rebuilds & reorders.
	m1, ok1 := find_object_menu(w, box1)
	testing.expect(t, ok1)
	orig_cut_id := m1.items[0].info.id
	orig_front_parent := m1.items[4].info.id
	orig_front_sub, _ := find_submenu_items(w, orig_front_parent)
	orig_front_id := orig_front_sub[0].info.id
	orig_align_sub, _ := find_submenu_items(w, m1.items[6].info.id)
	orig_center_id := orig_align_sub[0].info.id

	// Select box2, then invoke box1's Bring to Front from a driver: must target box1 in 1 undo step.
	select_frame(w, box2)
	window_canvas(w)
	testing.expect_value(t, w.box.selected, box2)
	hist_before := deck.history_len(&f.doc)
	changed, handled := menu_context_action(w, orig_front_id, .Driver)
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.box.selected, box1)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	s = deck.slide_by_id(&f.doc, w.selected)
	testing.expect_value(t, deck.layer_index(s, box1), deck.layer_count(s) - 1)

	// Rebuild after reorder: box1's item and submenu IDs stayed identical.
	window_canvas(w)
	m1_after, _ := find_object_menu(w, box1)
	testing.expect_value(t, m1_after.items[0].info.id, orig_cut_id)
	testing.expect_value(t, m1_after.items[4].info.id, orig_front_parent)
	front_sub_after, _ := find_submenu_items(w, orig_front_parent)
	testing.expect_value(t, front_sub_after[0].info.id, orig_front_id)

	// Undo reverses Bring to Front in one step.
	testing.expect(t, undo_for_author(w, PERSON))
	s = deck.slide_by_id(&f.doc, w.selected)
	testing.expect(t, deck.layer_index(s, box1) < deck.layer_count(s) - 1)
	window_canvas(w)

	// Center on Slide via submenu targets box1 even while box2 is selected, 1 undo step.
	select_frame(w, box2)
	window_canvas(w)
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, orig_center_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.box.selected, box1)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	snap, _ := deck.snapshot(&f.doc, box1)
	testing.expect_value(t, snap.rect.x, (deck.SLIDE_WIDTH_EMU - snap.rect.width) / 2)
	testing.expect(t, undo_for_author(w, PERSON))
	window_canvas(w)

	// Edit Text on box1 (while box2 is selected) selects box1 and does not end editing.
	select_frame(w, box2)
	window_canvas(w)
	m1, _ = find_object_menu(w, box1)
	edit_item, _ := find_menu_item(m1.items, "object.edit_text")
	changed, handled = menu_context_action(w, edit_item.info.id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.box.selected, box1)
	testing.expect_value(t, w.box.ending_edit, dagda.Object_Id(0))

	// Copy then Paste via context menu: Paste becomes enabled, pastes in 1 undo step, undo removes copy.
	select_frame(w, box2)
	window_canvas(w)
	copy_item, _ := find_menu_item(m1.items, "object.copy")
	paste_item, _ := find_menu_item(m1.items, "object.paste")
	testing.expect(t, !paste_item.enabled)
	changed, handled = menu_context_action(w, copy_item.info.id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.box.selected, box1)
	window_canvas(w)
	m1, _ = find_object_menu(w, box1)
	paste_item, _ = find_menu_item(m1.items, "object.paste")
	testing.expect(t, paste_item.enabled)
	layers_before := deck.layer_count(deck.slide_by_id(&f.doc, w.selected))
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, paste_item.info.id, .Driver)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.layer_count(deck.slide_by_id(&f.doc, w.selected)), layers_before + 1)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	pasted_id := w.box.selected
	testing.expect(t, pasted_id != box1 && pasted_id != box2)
	pasted_snap, _ := deck.snapshot(&f.doc, pasted_id)
	testing.expect_value(t, pasted_snap.text, "First box")
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, deck.layer_count(deck.slide_by_id(&f.doc, w.selected)), layers_before)
	window_canvas(w)

	// Cut on box1 while box2 is selected: removes box1 in 1 undo step and puts it on clipboard.
	select_frame(w, box2)
	window_canvas(w)
	m1, _ = find_object_menu(w, box1)
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, m1.items[0].info.id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	testing.expect(t, deck.layer_index(deck.slide_by_id(&f.doc, w.selected), box1) < 0)
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect(t, deck.layer_index(deck.slide_by_id(&f.doc, w.selected), box1) >= 0)
	window_canvas(w)

	// Delete on box1 while box2 is selected: removes box1 in 1 undo step.
	select_frame(w, box2)
	window_canvas(w)
	m1, _ = find_object_menu(w, box1)
	del_item, _ := find_menu_item(m1.items, "object.delete")
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, del_item.info.id, .Driver)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	testing.expect(t, deck.layer_index(deck.slide_by_id(&f.doc, w.selected), box1) < 0)
	testing.expect(t, undo_for_author(w, PERSON))
	window_canvas(w)

	// Shape Fill ▸ submenu applies swatch to the right-clicked rectangle even while box2 is selected.
	select_frame(w, box2)
	window_canvas(w)
	rm, has_rm := find_object_menu(w, rect_id)
	testing.expect(t, has_rm)
	fill_parent, _ := find_menu_item(rm.items, "object.fill_menu")
	rfill_sub, _ := find_submenu_items(w, fill_parent.info.id)
	// Swatch 8 is "No Fill" (alpha 0).
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, rfill_sub[8].info.id, .Driver)
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.box.selected, rect_id)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	_, sh, _ := deck.find_shape(&f.doc, rect_id)
	testing.expect_value(t, sh.fill, dagda.Color{})
	testing.expect(t, undo_for_author(w, PERSON))
	_, sh, _ = deck.find_shape(&f.doc, rect_id)
	testing.expect(t, sh.fill.a != 0)
}

@(test)
test_object_context_menu_shortcut_controls_and_picture_preserved :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.test_object_clipboard = []u8{}
	defer cleanup_test_object_clipboard(w)

	s := deck.slide_by_id(&f.doc, w.selected)
	box_id, err := deck.insert_text_box(&f.doc, s.id, {1_000_000, 1_000_000, 2_500_000, 800_000}, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	select_frame(w, box_id)
	window_canvas(w)

	// Selected text box's context menu items map to their named actions so Dagda displays shortcuts.
	bm, ok := find_object_menu(w, box_id)
	testing.expect(t, ok)
	control_action :: proc(w: ^Window, id: dagda.Object_Id) -> string {
		for c in w.keyboard.controls[:w.keyboard.used] {
			if c.id == id { return c.action }
		}
		return ""
	}
	cut_it, _ := find_menu_item(bm.items, "object.cut")
	copy_it, _ := find_menu_item(bm.items, "object.copy")
	paste_it, _ := find_menu_item(bm.items, "object.paste")
	edit_it, _ := find_menu_item(bm.items, "object.edit_text")
	del_it, _ := find_menu_item(bm.items, "object.delete")
	testing.expect_value(t, control_action(w, cut_it.info.id), "edit.cut")
	testing.expect_value(t, control_action(w, copy_it.info.id), "edit.copy")
	testing.expect_value(t, control_action(w, paste_it.info.id), "edit.paste")
	testing.expect_value(t, control_action(w, edit_it.info.id), "object.edit_text")
	testing.expect_value(t, control_action(w, del_it.info.id), "selection.delete")

	// When nothing is selected, Cut/Copy/Edit Text fall back to enabled Aux actions so clicking them still works.
	select_frame(w, 0)
	window_canvas(w)
	testing.expect_value(t, control_action(w, cut_it.info.id), "object.cut")
	testing.expect_value(t, control_action(w, copy_it.info.id), "object.copy")
	testing.expect_value(t, control_action(w, edit_it.info.id), "object.context_edit_text")
	testing.expect_value(t, control_action(w, del_it.info.id), "selection.delete")

	// Pictures keep their existing 5-item menu without submenus.
	pic_bytes := [?]u8{
		0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a,
		0x00, 0x00, 0x00, 0x0d, 'I', 'H', 'D', 'R',
		0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
		0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xde,
		0x00, 0x00, 0x00, 0x0c, 'I', 'D', 'A', 'T',
		0x08, 0xd7, 0x63, 0xf8, 0xcf, 0xc0, 0x00, 0x00,
		0x03, 0x01, 0x01, 0x00, 0x18, 0xdd, 0x8d, 0xb0,
		0x00, 0x00, 0x00, 0x00, 'I', 'E', 'N', 'D',
		0xae, 0x42, 0x60, 0x82,
	}
	pic_shape := default_shape(.Picture)
	pic_id, perr := deck.insert_shape(&f.doc, s.id, pic_shape, PERSON, pic_bytes[:], true)
	testing.expect_value(t, perr, deck.Error.None)
	window_canvas(w)
	pm, has_pm := find_object_menu(w, pic_id)
	testing.expect(t, has_pm && len(pm.items) == 5)
	testing.expect_value(t, pm.items[0].info.role, "object.bring_to_front")
	testing.expect_value(t, pm.items[4].info.role, "object.fill_slide")
	_, has_pic_sub := find_submenu_items(w, pm.items[0].info.id)
	testing.expect(t, !has_pic_sub)
}
