#+test
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

find_context_menu :: proc(w: ^Window, target_id: dagda.Object_Id) -> (sdlhost.Context_Menu, bool) {
	if target_id == 0 { return {}, false }
	for row in w.menus.rows[2*OUTLINE_PAGE_SIZE:] {
		if row.target_id == target_id && len(row.items) > 0 {
			return row, true
		}
	}
	return {}, false
}

find_object_menu :: proc(w: ^Window, id: dagda.Object_Id) -> (sdlhost.Context_Menu, bool) {
	if id == 0 { return {}, false }
	// Map headline view ID back to the slide's title document ID when looking up
	// an object menu.
	owner_id := id
	if s := deck.slide_by_id(w.doc, w.selected); s != nil && id == headline_id(w, deck.title_field(s).info.id) {
		owner_id = deck.title_field(s).info.id
	}
	if target := object_menu_target_id(w, owner_id); target != 0 {
		return find_context_menu(w, target)
	}
	return find_context_menu(w, id)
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

	headline := headline_id(w, deck.title_field(s).info.id)

	// 1. Text box (top layer): exact 10 top-level items in order.
	box_menu, has_box := find_object_menu(w, box_id)
	testing.expect(t, has_box)
	want_text_roles := [?]string{
		"object.cut", "object.copy", "object.paste", "object.edit_text",
		"object.bring_to_front_menu", "object.send_to_back_menu",
		"object.align_menu", "object.group", "object.ungroup", "object.fill_menu", "object.outline_menu", "object.size_position", "object.lock", "object.delete",
	}
	want_text_labels := [?]string{
		"Cut", "Copy", "Paste", "Edit Text",
		"Bring to Front", "Send to Back",
		"Align", "Group", "Ungroup", "Fill", "Outline", "Size and Position…", "Lock", "Delete",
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
	testing.expect(t, !box_menu.items[7].enabled) // Group (one object selected)
	testing.expect(t, !box_menu.items[8].enabled) // Ungroup (not a group)
	testing.expect(t, !box_menu.items[9].enabled) // Fill ▸ (text box has no fill)
	testing.expect(t, !box_menu.items[10].enabled) // Outline ▸ (text box has no outline)
	testing.expect(t, box_menu.items[11].enabled)  // Size and Position…
	testing.expect(t, box_menu.items[12].enabled)  // Lock
	testing.expect(t, box_menu.items[13].enabled) // Delete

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

	fill_sub, has_fill := find_submenu_items(w, box_menu.items[9].info.id)
	testing.expect(t, has_fill && len(fill_sub) == OBJECT_COLOR_CHOICES)
	testing.expect_value(t, fill_sub[OBJECT_COLOR_CHOICES - 1].text, "No Fill")
	testing.expect(t, !fill_sub[0].enabled)

	outline_sub, has_outline := find_submenu_items(w, box_menu.items[10].info.id)
	testing.expect(t, has_outline && len(outline_sub) == OBJECT_COLOR_CHOICES)
	testing.expect_value(t, outline_sub[OBJECT_COLOR_CHOICES - 1].text, "No Outline")
	testing.expect(t, !outline_sub[0].enabled)

	// 2. Title & Body placeholders: same 11 items, Cut and Delete disabled, Copy, Edit Text and Lock enabled.
	for ph_id in ([2]dagda.Object_Id{headline, deck.body_field(s).info.id}) {
		ph_menu, has_ph := find_object_menu(w, ph_id)
		testing.expect(t, has_ph)
		testing.expect_value(t, len(ph_menu.items), len(want_text_roles))
		testing.expect(t, !ph_menu.items[0].enabled) // Cut disabled on placeholder
		testing.expect(t, ph_menu.items[1].enabled)  // Copy enabled
		testing.expect(t, !ph_menu.items[2].enabled) // Paste disabled (empty)
		testing.expect(t, ph_menu.items[3].enabled)  // Edit Text enabled
		testing.expect(t, !ph_menu.items[9].enabled) // Fill disabled
		testing.expect(t, !ph_menu.items[10].enabled) // Outline disabled
		testing.expect(t, ph_menu.items[12].enabled)   // Lock enabled
		testing.expect(t, !ph_menu.items[13].enabled) // Delete disabled on placeholder
	}

	// 3. Rectangles take text (Edit Text, 13 items with Lock, Group and Ungroup); lines do not (12 items).
	// Fill & Outline follow shape rules.
	rect_menu, has_rect := find_object_menu(w, rect_id)
	testing.expect(t, has_rect && len(rect_menu.items) == 14)
	rect_edit, has_rect_edit := find_menu_item(rect_menu.items, "object.edit_text")
	testing.expect(t, has_rect_edit && rect_edit.enabled)
	rect_fill, _ := find_menu_item(rect_menu.items, "object.fill_menu")
	rect_outline, _ := find_menu_item(rect_menu.items, "object.outline_menu")
	testing.expect(t, rect_fill.enabled && rect_outline.enabled)

	line_menu, has_line := find_object_menu(w, line_id)
	testing.expect(t, has_line && len(line_menu.items) == 13)
	line_fill, _ := find_menu_item(line_menu.items, "object.fill_menu")
	line_outline, _ := find_menu_item(line_menu.items, "object.outline_menu")
	testing.expect(t, !line_fill.enabled && line_outline.enabled)

	// 4. Every distinct menu item and submenu item ID is non-zero and globally unique
	// (targets that intentionally share one Context_Menu items slice, such as text
	// fields or a text box's four border strips, reuse the same item IDs).
	seen := make(map[dagda.Object_Id]bool)
	defer delete(seen)
	seen_slices := make(map[rawptr]bool)
	defer delete(seen_slices)
	app := window_app(w)
	for m in app.menus {
		for it in m.items {
			testing.expect(t, it.info.id != 0 && !seen[it.info.id])
			seen[it.info.id] = true
		}
	}
	for row, idx in app.context_menus {
		if len(row.items) == 0 { continue }
		// Text menu rows share text_item_ids across body/plain variants; check
		// text_top_body once and skip duplicate border-strip slices.
		if idx >= TEXT_MENU_ROW_START && idx < OBJECT_MENU_ROW_START { continue }
		ptr := raw_data(row.items)
		if seen_slices[ptr] { continue }
		seen_slices[ptr] = true
		for it in row.items {
			testing.expect(t, it.info.id != 0 && !seen[it.info.id])
			seen[it.info.id] = true
		}
	}
	for it in w.menus.objects.text_top_body[:w.menus.objects.text_body_count] {
		testing.expect(t, it.info.id != 0 && !seen[it.info.id])
		seen[it.info.id] = true
	}
	for sub in app.submenus {
		// Entry 1 reuses w.slide_layout.submenus[0].items for the slide context menu's Layout submenu.
		if sub.item_id == w.menus.objects.slide_items[int(Slide_Menu_Action.Layout_Menu)].info.id { continue }
		// The slide menu's Grid and Guides reuses View > Grid and Guides.
		if sub.item_id == w.menus.objects.slide_items[int(Slide_Menu_Action.Grid_Guides_Menu)].info.id { continue }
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
	testing.expect_value(t, sh.fill, deck.color_transparent())
	testing.expect(t, undo_for_author(w, PERSON))
	_, sh, _ = deck.find_shape(&f.doc, rect_id)
	testing.expect(t, sh.fill.kind == .Direct && sh.fill.rgba.a != 0)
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

	// Pictures get the #44 10-item menu with Bring to Front, Send to Back, and Align submenus.
	window_set_chooser(w, proc(_: ^Window, _: string) -> bool { return true })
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
	select_frame(w, pic_id)
	window_canvas(w)
	pm, has_pm := find_object_menu(w, pic_id)
	testing.expect(t, has_pm)
	want_pic_roles := [?]string{
		"object.cut", "object.copy", "object.paste",
		"object.change_picture", "object.save_as_picture",
		"object.bring_to_front_menu", "object.send_to_back_menu",
		"object.align_menu", "object.group", "object.ungroup", "object.crop", "object.fill_slide", "object.size_position", "object.alt_text", "object.lock", "object.delete",
	}
	want_pic_labels := [?]string{
		"Cut", "Copy", "Paste",
		"Change Picture…", "Save as Picture…",
		"Bring to Front", "Send to Back",
		"Align", "Group", "Ungroup", "Crop", "Fill Slide", "Size and Position…", "Alt Text…", "Lock", "Delete",
	}
	testing.expect_value(t, len(pm.items), len(want_pic_roles))
	for want_role, i in want_pic_roles {
		testing.expect_value(t, pm.items[i].info.role, want_role)
		testing.expect_value(t, pm.items[i].text, want_pic_labels[i])
	}
	// Picture shortcut controls map to named actions when the picture is selected.
	testing.expect_value(t, control_action(w, pm.items[0].info.id), "edit.cut")
	testing.expect_value(t, control_action(w, pm.items[1].info.id), "edit.copy")
	testing.expect_value(t, control_action(w, pm.items[2].info.id), "edit.paste")
	testing.expect_value(t, control_action(w, pm.items[3].info.id), "picture.change")
	testing.expect_value(t, control_action(w, pm.items[4].info.id), "picture.save_as")
	testing.expect_value(t, control_action(w, pm.items[11].info.id), "picture.fill_slide")
	testing.expect_value(t, control_action(w, pm.items[14].info.id), "arrange.lock")
	testing.expect_value(t, control_action(w, pm.items[15].info.id), "selection.delete")
	// Submenus bound for Bring to Front, Send to Back, and Align (and no Fill/Outline).
	p_front, has_pf := find_submenu_items(w, pm.items[5].info.id)
	testing.expect(t, has_pf && len(p_front) == 2)
	testing.expect_value(t, p_front[0].text, "Bring to Front")
	testing.expect_value(t, p_front[1].text, "Bring Forward")
	p_back, has_pb := find_submenu_items(w, pm.items[6].info.id)
	testing.expect(t, has_pb && len(p_back) == 2)
	testing.expect_value(t, p_back[0].text, "Send to Back")
	testing.expect_value(t, p_back[1].text, "Send Backward")
	p_align, has_pa := find_submenu_items(w, pm.items[7].info.id)
	testing.expect(t, has_pa && len(p_align) == 2)
	testing.expect_value(t, p_align[0].text, "Center on Slide")
	testing.expect_value(t, p_align[1].text, "Middle on Slide")
	_, has_p_fill := find_menu_item(pm.items, "object.fill_menu")
	_, has_p_outline := find_menu_item(pm.items, "object.outline_menu")
	testing.expect(t, !has_p_fill && !has_p_outline)
}

@(test)
test_picture_context_menu_change_save_clipboard_submenus_and_undo :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.test_object_clipboard = []u8{}
	defer cleanup_test_object_clipboard(w)

	dir, ok_dir := scratch(t)
	if !ok_dir { return }
	defer scratch_done(dir)

	png_bytes, ok_png := picture_drop_fixture(t, "shape-tile.png")
	if !ok_png { return }
	defer delete(png_bytes)
	jpg_bytes, ok_jpg := picture_drop_fixture(t, "shape-tile.jpg")
	if !ok_jpg { return }
	defer delete(jpg_bytes)

	s := deck.slide_by_id(&f.doc, w.selected)
	rect_id, rerr := deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
	testing.expect_value(t, rerr, deck.Error.None)
	orig_rect := deck.Box_Rect{1_200_000, 1_400_000, 4_000_000, 2_000_000}
	pic_shape := default_shape(.Picture)
	pic_shape.rect = orig_rect
	pic_id, perr := deck.insert_shape(&f.doc, s.id, pic_shape, PERSON, png_bytes)
	testing.expect_value(t, perr, deck.Error.None)

	// Without a chooser attached, Change Picture and Save as Picture are disabled.
	window_canvas(w)
	pm, has_pm := find_object_menu(w, pic_id)
	testing.expect(t, has_pm)
	testing.expect(t, !pm.items[3].enabled) // Change Picture…
	testing.expect(t, !pm.items[4].enabled) // Save as Picture…
	testing.expect(t, !pm.items[2].enabled) // Paste (empty clipboard)
	testing.expect(t, !pm.items[5].enabled) // Bring to Front ▸ (top layer)
	testing.expect(t, pm.items[6].enabled)  // Send to Back ▸
	testing.expect(t, pm.items[7].enabled)  // Align ▸
	testing.expect(t, pm.items[10].enabled)  // Fill Slide
	testing.expect(t, pm.items[11].enabled)  // Lock

	// Attach a chooser stub so Change Picture and Save as Picture become enabled.
	window_set_chooser(w, proc(_: ^Window, _: string) -> bool { return true })
	window_canvas(w)
	pm, _ = find_object_menu(w, pic_id)
	testing.expect(t, pm.items[3].enabled)
	testing.expect(t, pm.items[4].enabled)

	// Record item & submenu IDs to verify stability across rebuilds, reorders, and Change Picture.
	orig_cut_id := pm.items[0].info.id
	orig_change_id := pm.items[3].info.id
	orig_save_id := pm.items[4].info.id
	orig_back_parent := pm.items[6].info.id
	orig_back_sub, _ := find_submenu_items(w, orig_back_parent)
	orig_send_back_id := orig_back_sub[0].info.id
	orig_align_sub, _ := find_submenu_items(w, pm.items[7].info.id)
	orig_center_id := orig_align_sub[0].info.id

	// 1. Command palette actions picture.change and picture.save_as follow selection.
	find_action :: proc(w: ^Window, name: string) -> (dagda.Named_Action, bool) {
		for a in w.keyboard.actions {
			if a.name == name { return a, true }
		}
		return {}, false
	}
	select_frame(w, rect_id)
	window_canvas(w)
	cp_act, has_cp := find_action(w, "picture.change")
	sp_act, has_sp := find_action(w, "picture.save_as")
	testing.expect(t, has_cp && cp_act.disabled)
	testing.expect(t, has_sp && sp_act.disabled)
	select_frame(w, pic_id)
	window_canvas(w)
	cp_act, _ = find_action(w, "picture.change")
	sp_act, _ = find_action(w, "picture.save_as")
	testing.expect(t, !cp_act.disabled && !sp_act.disabled)

	// 2. Send to Back via submenu targets the picture even while rect_id is selected (1 undo step).
	select_frame(w, rect_id)
	window_canvas(w)
	hist_before := deck.history_len(&f.doc)
	changed, handled := menu_context_action(w, orig_send_back_id, .Driver)
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.box.selected, pic_id)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	s = deck.slide_by_id(&f.doc, w.selected)
	testing.expect_value(t, deck.layer_index(s, pic_id), 0)
	window_canvas(w)
	// Bottom layer: Send to Back disabled, Bring to Front enabled; item IDs stay stable.
	pm, _ = find_object_menu(w, pic_id)
	testing.expect_value(t, pm.items[0].info.id, orig_cut_id)
	testing.expect_value(t, pm.items[3].info.id, orig_change_id)
	testing.expect_value(t, pm.items[4].info.id, orig_save_id)
	testing.expect_value(t, pm.items[6].info.id, orig_back_parent)
	testing.expect(t, pm.items[5].enabled)
	testing.expect(t, !pm.items[6].enabled)
	testing.expect(t, undo_for_author(w, PERSON))
	window_canvas(w)

	// 3. Center on Slide via Align submenu targets picture while rect_id is selected (1 undo step).
	select_frame(w, rect_id)
	window_canvas(w)
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, orig_center_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.box.selected, pic_id)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	_, sh, _ := deck.find_shape(&f.doc, pic_id)
	testing.expect_value(t, sh.rect.x, (deck.SLIDE_WIDTH_EMU - sh.rect.width) / 2)
	testing.expect(t, undo_for_author(w, PERSON))
	window_canvas(w)

	// 4. Save as Picture… targets picture while rect_id is selected; writes exact PNG bytes and adds .png extension.
	select_frame(w, rect_id)
	window_canvas(w)
	rev_before := f.doc.revision
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, orig_save_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.box.selected, pic_id)
	testing.expect_value(t, w.choosing, Chooser_Mode.Save_Picture)
	out_stem := fmt.aprintf("%s/exported-photo", dir)
	defer delete(out_stem)
	out_png := fmt.aprintf("%s.png", out_stem)
	defer delete(out_png)
	window_file_chosen(w, out_stem, true, false)
	testing.expect_value(t, w.choosing, Chooser_Mode.None)
	testing.expect_value(t, f.doc.revision, rev_before)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before)
	testing.expect_value(t, file_message(w), "")
	saved_png, rpng_err := os.read_entire_file(out_png, context.allocator)
	defer delete(saved_png)
	testing.expect(t, rpng_err == nil)
	testing.expect_value(t, string(saved_png), string(png_bytes))

	// Destination extension rules.
	testing.expect_value(t, save_picture_suggestion("/tmp/talk.vdeck", ".png"), "/tmp/Picture.png")
	testing.expect_value(t, save_picture_suggestion("", ".jpg"), "Picture.jpg")
	testing.expect_value(t, save_picture_destination("/tmp/pic", ".jpg"), "/tmp/pic.jpg")
	testing.expect_value(t, save_picture_destination("/tmp/pic.jpeg", ".jpg"), "/tmp/pic.jpeg")
	testing.expect_value(t, save_picture_destination("/tmp/pic.png", ".jpg"), "/tmp/pic.png.jpg")

	// 5. Change Picture… rejects non-PNG/JPEG with message and leaves deck unchanged.
	txt_path := fmt.aprintf("%s/not-an-image.txt", dir)
	defer delete(txt_path)
	testing.expect(t, os.write_entire_file(txt_path, transmute([]u8)string("plain text")) == nil)
	select_frame(w, rect_id)
	window_canvas(w)
	changed, handled = menu_context_action(w, orig_change_id, .Driver)
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.box.selected, pic_id)
	testing.expect_value(t, w.choosing, Chooser_Mode.Change_Picture)
	window_file_chosen(w, txt_path, true, false)
	testing.expect_value(t, w.choosing, Chooser_Mode.None)
	testing.expect_value(t, f.doc.revision, rev_before)
	testing.expect_value(t, file_message(w), "Choose a PNG or JPEG picture.")

	// 6. Change Picture… with JPEG replaces image in place (same ID, same layer order, aspect-fitted, 1 undo step).
	s = deck.slide_by_id(&f.doc, w.selected)
	layer_before := deck.layer_index(s, pic_id)
	changed, handled = menu_context_action(w, orig_change_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.choosing, Chooser_Mode.Change_Picture)
	window_file_chosen(w, "tests/fixtures/shape-tile.jpg", true, false)
	testing.expect_value(t, w.choosing, Chooser_Mode.None)
	testing.expect_value(t, file_message(w), "")
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	testing.expect_value(t, deck.layer_index(s, pic_id), layer_before)
	_, sh, _ = deck.find_shape(&f.doc, pic_id)
	testing.expect_value(t, sh.image, deck.picture_hash(jpg_bytes))
	jw, jh, _ := deck.picture_dimensions(jpg_bytes)
	testing.expect_value(t, sh.rect, deck.fit_picture_in_frame(orig_rect, jw, jh))
	window_canvas(w)

	// Save as Picture… on the JPEG now writes exact JPEG bytes with .jpg extension.
	changed, handled = menu_context_action(w, orig_save_id, .Local)
	testing.expect(t, changed && handled)
	out_jpg_stem := fmt.aprintf("%s/exported-jpeg", dir)
	defer delete(out_jpg_stem)
	out_jpg := fmt.aprintf("%s.jpg", out_jpg_stem)
	defer delete(out_jpg)
	window_file_chosen(w, out_jpg_stem, true, false)
	saved_jpg, rjpg_err := os.read_entire_file(out_jpg, context.allocator)
	defer delete(saved_jpg)
	testing.expect(t, rjpg_err == nil)
	testing.expect_value(t, string(saved_jpg), string(jpg_bytes))

	// Undo Change Picture restores original PNG and rect in one step.
	testing.expect(t, undo_for_author(w, PERSON))
	_, sh, _ = deck.find_shape(&f.doc, pic_id)
	testing.expect_value(t, sh.image, deck.picture_hash(png_bytes))
	testing.expect_value(t, sh.rect, orig_rect)
	window_canvas(w)

	// 7. Copy -> Paste -> Delete via picture context menu, each 1 undo step.
	select_frame(w, rect_id)
	window_canvas(w)
	pm, _ = find_object_menu(w, pic_id)
	changed, handled = menu_context_action(w, pm.items[1].info.id, .Local) // Copy
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.box.selected, pic_id)
	window_canvas(w)
	pm, _ = find_object_menu(w, pic_id)
	testing.expect(t, pm.items[2].enabled) // Paste now enabled
	shapes_before := len(s.shapes)
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, pm.items[2].info.id, .Driver) // Paste
	testing.expect(t, changed && handled)
	testing.expect_value(t, len(s.shapes), shapes_before + 1)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, len(s.shapes), shapes_before)
	window_canvas(w)

	// Delete picture via context menu while rect_id is selected (1 undo step).
	select_frame(w, rect_id)
	window_canvas(w)
	pm, _ = find_object_menu(w, pic_id)
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, pm.items[15].info.id, .Driver) // Delete
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	testing.expect(t, deck.layer_index(s, pic_id) < 0)
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect(t, deck.layer_index(s, pic_id) >= 0)
}

// Every object on a crowded slide keeps its arrange submenus.
@(test)
test_object_context_menu_submenus_on_crowded_slide :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window

	s := deck.slide_by_id(&f.doc, w.selected)
	ids: [40]dagda.Object_Id
	for &id in ids {
		err: deck.Error
		id, err = deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
		testing.expect_value(t, err, deck.Error.None)
	}
	window_canvas(w)
	for id in ids {
		m, ok := find_object_menu(w, id)
		testing.expect(t, ok)
		parent, has_parent := find_menu_item(m.items, "object.bring_to_front_menu")
		testing.expect(t, has_parent)
		_, bound := find_submenu_items(w, parent.info.id)
		testing.expect(t, bound)
	}
}

@(test)
test_slide_context_menu_items_enabled_states_and_shortcuts :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.test_object_clipboard = []u8{}
	defer cleanup_test_object_clipboard(w)

	window_canvas(w)

	sm, has_sm := find_object_menu(w, w.slide_id)
	testing.expect(t, has_sm)
	want_roles := [?]string{
		"canvas.paste", "canvas.select_all",
		"canvas.new_slide", "canvas.duplicate_slide", "canvas.delete_slide",
		"canvas.layout_menu", "canvas.reset_slide", "canvas.hide_slide", "canvas.format_background", "canvas.grid_guides_menu", "canvas.present",
	}
	want_labels := [?]string{
		"Paste", "Select All",
		"New Slide", "Duplicate Slide", "Delete Slide",
		"Layout", "Reset Slide", "Hide Slide", "Format Background…", "Grid and Guides", "Present from This Slide",
	}
	testing.expect_value(t, len(sm.items), len(want_roles))
	for role, i in want_roles {
		testing.expect_value(t, sm.items[i].info.role, role)
		testing.expect_value(t, sm.items[i].text, want_labels[i])
	}

	// Enabled states on a 2-slide Title Slide with empty clipboard.
	testing.expect(t, !sm.items[int(Slide_Menu_Action.Paste)].enabled)
	testing.expect(t, sm.items[int(Slide_Menu_Action.Select_All)].enabled)
	testing.expect(t, sm.items[int(Slide_Menu_Action.New_Slide)].enabled)
	testing.expect(t, sm.items[int(Slide_Menu_Action.Duplicate_Slide)].enabled)
	testing.expect(t, sm.items[int(Slide_Menu_Action.Delete_Slide)].enabled)
	testing.expect(t, sm.items[int(Slide_Menu_Action.Layout_Menu)].enabled)
	testing.expect(t, sm.items[int(Slide_Menu_Action.Reset_Slide)].enabled)
	testing.expect(t, sm.items[int(Slide_Menu_Action.Hide_Slide)].enabled)
	testing.expect(t, sm.items[int(Slide_Menu_Action.Grid_Guides_Menu)].enabled)
	testing.expect(t, sm.items[int(Slide_Menu_Action.Present)].enabled)

	// Layout reuses Slide > Layout's submenu items slice without building a second copy.
	testing.expect_value(t, w.menus.objects.submenus[0].item_id, w.slide_layout.open_id)
	layout_sub, has_layout_sub := find_submenu_items(w, sm.items[int(Slide_Menu_Action.Layout_Menu)].info.id)
	// It lists the deck's seven layouts.
	testing.expect(t, has_layout_sub && len(layout_sub) == len(w.doc.masters[0].layouts))
	testing.expect_value(t, len(layout_sub), 7)
	testing.expect_value(t, raw_data(layout_sub), raw_data(w.slide_layout.submenus[0].items))

	// Action-control mappings bind items to the existing named actions for shortcut display.
	control_action :: proc(w: ^Window, id: dagda.Object_Id) -> string {
		for c in w.keyboard.controls[:w.keyboard.used] {
			if c.id == id { return c.action }
		}
		return ""
	}
	testing.expect_value(t, control_action(w, sm.items[int(Slide_Menu_Action.Paste)].info.id), "edit.paste")
	testing.expect_value(t, control_action(w, sm.items[int(Slide_Menu_Action.Select_All)].info.id), "object.select_all")
	testing.expect_value(t, control_action(w, sm.items[int(Slide_Menu_Action.New_Slide)].info.id), "deck.add_slide")
	testing.expect_value(t, control_action(w, sm.items[int(Slide_Menu_Action.Duplicate_Slide)].info.id), "deck.duplicate_slide")
	testing.expect_value(t, control_action(w, sm.items[int(Slide_Menu_Action.Delete_Slide)].info.id), "deck.delete_slide")
	testing.expect_value(t, control_action(w, sm.items[int(Slide_Menu_Action.Reset_Slide)].info.id), "slide.reset")
	testing.expect_value(t, control_action(w, sm.items[int(Slide_Menu_Action.Present)].info.id), "view.present")

	// Empty Blank slide (no text in placeholders, no shapes) disables Select All; adding a shape re-enables it.
	s0 := deck.slide_by_id(&f.doc, w.selected)
	testing.expect(t, window_commit(w, headline_id(w, deck.title_field(s0).info.id), ""))
	testing.expect(t, deck.apply_layout(&f.doc, w.selected, .Blank, PERSON).changed)
	window_canvas(w)
	sm, _ = find_object_menu(w, w.slide_id)
	testing.expect(t, !sm.items[int(Slide_Menu_Action.Select_All)].enabled)
	rect_id, rerr := deck.insert_shape(&f.doc, w.selected, default_shape(.Rectangle), PERSON)
	testing.expect_value(t, rerr, deck.Error.None)
	window_canvas(w)
	sm, _ = find_object_menu(w, w.slide_id)
	testing.expect(t, sm.items[int(Slide_Menu_Action.Select_All)].enabled)

	// Copying an object enables Paste.
	testing.expect(t, copy_object_ids(w, []dagda.Object_Id{rect_id}))
	window_canvas(w)
	sm, _ = find_object_menu(w, w.slide_id)
	testing.expect(t, sm.items[int(Slide_Menu_Action.Paste)].enabled)
	testing.expect_value(t, control_action(w, sm.items[int(Slide_Menu_Action.Paste)].info.id), "edit.paste")

	// Delete Slide is shown disabled on a one-slide deck.
	order, _ := deck.slide_order(&f.doc)
	testing.expect(t, window_delete(w, order[1], PERSON))
	testing.expect_value(t, deck.slide_count(&f.doc), 1)
	window_canvas(w)
	sm, _ = find_object_menu(w, w.slide_id)
	testing.expect(t, !sm.items[int(Slide_Menu_Action.Delete_Slide)].enabled)
	// Invoking disabled Delete Slide does nothing.
	changed, handled := menu_context_action(w, sm.items[int(Slide_Menu_Action.Delete_Slide)].info.id, .Local)
	testing.expect(t, !changed && handled)
	testing.expect_value(t, deck.slide_count(&f.doc), 1)

	// Slide menu is absent in Slide Sorter and in Present mode.
	testing.expect(t, sorter_toggle(w))
	window_canvas(w)
	_, in_sorter := find_object_menu(w, w.slide_id)
	testing.expect(t, !in_sorter)
	testing.expect(t, sorter_toggle(w))
	testing.expect(t, command_run(w, .Present, .Local))
	window_canvas(w)
	_, in_present := find_object_menu(w, w.slide_id)
	testing.expect(t, !in_present)
}

@(test)
test_slide_context_menu_actions_paste_layout_insert_after_and_undo :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.test_object_clipboard = []u8{}
	defer cleanup_test_object_clipboard(w)

	order0, _ := deck.slide_order(&f.doc)
	slide1, slide2 := order0[0], order0[1]
	rect_id, rerr := deck.insert_shape(&f.doc, slide1, default_shape(.Rectangle), PERSON)
	testing.expect_value(t, rerr, deck.Error.None)
	window_canvas(w)

	// 1. Paste via slide menu (both .Local and .Driver): 1 undo step each.
	testing.expect(t, copy_object_ids(w, []dagda.Object_Id{rect_id}))
	window_canvas(w)
	sm, ok := find_object_menu(w, w.slide_id)
	testing.expect(t, ok)
	paste_id := sm.items[int(Slide_Menu_Action.Paste)].info.id

	select_frame(w, rect_id)
	hist_before := deck.history_len(&f.doc)
	changed, handled := menu_context_action(w, paste_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	testing.expect_value(t, len(deck.slide_by_id(&f.doc, slide1).shapes), 2)
	testing.expect(t, w.box.selected != rect_id && w.box.selected != 0)
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, len(deck.slide_by_id(&f.doc, slide1).shapes), 1)
	window_canvas(w)

	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, paste_id, .Driver)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	testing.expect_value(t, len(deck.slide_by_id(&f.doc, slide1).shapes), 2)
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, len(deck.slide_by_id(&f.doc, slide1).shapes), 1)
	window_canvas(w)

	// 2. Select All selects every visible object on the slide (title, body, rect).
	sm, _ = find_object_menu(w, w.slide_id)
	changed, handled = menu_context_action(w, sm.items[int(Slide_Menu_Action.Select_All)].info.id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, len(selected_objects(w)), 3)

	// 3. Layout choice via reused Slide > Layout submenu applies in 1 undo step and clears selection locally.
	layout_sub, has_layout := find_submenu_items(w, sm.items[int(Slide_Menu_Action.Layout_Menu)].info.id)
	testing.expect(t, has_layout)
	section_id := layout_sub[2].info.id // Section Header
	hist_before = deck.history_len(&f.doc)
	testing.expect(t, layout_action(w, section_id, PERSON))
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	testing.expect_value(t, deck.slide_by_id(&f.doc, slide1).layout, deck.Slide_Layout.Section_Header)
	testing.expect_value(t, w.box.selected, dagda.Object_Id(0))
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, deck.slide_by_id(&f.doc, slide1).layout, deck.Slide_Layout.Title_Slide)
	window_canvas(w)

	// 4. New Slide inserts after slide1 (index 1, before slide2) in 1 undo step, from both .Local and .Driver.
	select_frame(w, rect_id)
	sm, _ = find_object_menu(w, w.slide_id)
	new_slide_id := sm.items[int(Slide_Menu_Action.New_Slide)].info.id
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, new_slide_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	testing.expect_value(t, w.box.selected, dagda.Object_Id(0))
	order1, count1 := deck.slide_order(&f.doc)
	testing.expect_value(t, count1, 3)
	testing.expect_value(t, order1[0], slide1)
	testing.expect_value(t, order1[1], w.selected) // .Local selected the inserted slide
	testing.expect_value(t, order1[2], slide2)
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, deck.slide_count(&f.doc), 2)
	testing.expect_value(t, w.selected, slide1)
	window_canvas(w)

	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, new_slide_id, .Driver)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	order2, count2 := deck.slide_order(&f.doc)
	testing.expect_value(t, count2, 3)
	testing.expect_value(t, order2[0], slide1)
	testing.expect_value(t, order2[2], slide2)
	testing.expect_value(t, w.selected, slide1) // .Driver kept slide1 selected
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, deck.slide_count(&f.doc), 2)
	window_canvas(w)

	// 5. Duplicate Slide and Delete Slide via slide menu (1 undo step each).
	sm, _ = find_object_menu(w, w.slide_id)
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, sm.items[int(Slide_Menu_Action.Duplicate_Slide)].info.id, .Driver)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	testing.expect_value(t, deck.slide_count(&f.doc), 3)
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, deck.slide_count(&f.doc), 2)
	window_canvas(w)

	sm, _ = find_object_menu(w, w.slide_id)
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, sm.items[int(Slide_Menu_Action.Delete_Slide)].info.id, .Driver)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	testing.expect_value(t, deck.slide_count(&f.doc), 1)
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, deck.slide_count(&f.doc), 2)
	window_canvas(w)

	// 6. Reset Slide via slide menu restores moved title in 1 undo step.
	s := deck.slide_by_id(&f.doc, w.selected)
	orig_title_rect := deck.title_field(s).rect
	moved_rect := orig_title_rect
	moved_rect.x += 500_000
	testing.expect_value(t, deck.set_box_rect(&f.doc, {deck.title_field(s).info.id, deck.title_field(s).revision}, moved_rect, PERSON).err, deck.Error.None)
	window_canvas(w)
	sm, _ = find_object_menu(w, w.slide_id)
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, sm.items[int(Slide_Menu_Action.Reset_Slide)].info.id, .Driver)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	testing.expect_value(t, deck.title_field(deck.slide_by_id(&f.doc, w.selected)).rect, orig_title_rect)
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, deck.title_field(deck.slide_by_id(&f.doc, w.selected)).rect, moved_rect)
	window_canvas(w)

	// 7. Present from This Slide enters Present on current slide for .Local, ignored for .Driver.
	w.selected = slide2
	window_canvas(w)
	sm, _ = find_object_menu(w, w.slide_id)
	present_id := sm.items[int(Slide_Menu_Action.Present)].info.id
	changed, handled = menu_context_action(w, present_id, .Driver)
	testing.expect(t, !changed && handled)
	testing.expect(t, !w.presenting)
	changed, handled = menu_context_action(w, present_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect(t, w.presenting)
	testing.expect_value(t, w.present.slide, slide2)
}

@(test)
test_context_menu_target_shift_f10_resolution :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window

	s := deck.slide_by_id(&f.doc, w.selected)
	rect_id, rerr := deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
	testing.expect_value(t, rerr, deck.Error.None)
	box_id, berr := deck.insert_text_box(&f.doc, s.id, {1_000_000, 1_000_000, 2_500_000, 800_000}, PERSON)
	testing.expect_value(t, berr, deck.Error.None)
	window_canvas(w)

	app := window_app(w)
	testing.expect(t, app.context_menu_target != nil)

	// 1. Canvas with nothing selected -> slide menu target.
	target, ok := app.context_menu_target(w, 0, false)
	testing.expect(t, ok)
	testing.expect_value(t, target, w.slide_id)

	// 2. Single border-selected object (shape, text box, body, title) -> that object's menu target.
	select_frame(w, rect_id)
	target, ok = app.context_menu_target(w, 0, false)
	testing.expect(t, ok)
	testing.expect_value(t, target, rect_id)

	select_frame(w, box_id)
	target, ok = app.context_menu_target(w, 0, false)
	testing.expect(t, ok)
	testing.expect_value(t, target, object_menu_target_id(w, box_id))
	box_m, has_box_m := find_context_menu(w, target)
	testing.expect(t, has_box_m && box_m.items[0].info.role == "object.cut")

	select_frame(w, deck.body_field(s).info.id)
	target, ok = app.context_menu_target(w, 0, false)
	testing.expect(t, ok)
	testing.expect_value(t, target, object_menu_target_id(w, deck.body_field(s).info.id))
	body_m, has_body_m := find_context_menu(w, target)
	testing.expect(t, has_body_m && body_m.items[0].info.role == "object.cut")

	select_frame(w, deck.title_field(s).info.id)
	target, ok = app.context_menu_target(w, 0, false)
	testing.expect(t, ok)
	testing.expect_value(t, target, object_menu_target_id(w, deck.title_field(s).info.id))
	title_m, has_title_m := find_context_menu(w, target)
	testing.expect(t, has_title_m && title_m.items[0].info.role == "object.cut")

	// 3. Multi-selection on canvas -> clears selection and opens slide menu.
	select_objects(w, nil)
	testing.expect(t, len(selected_objects(w)) > 1)
	target, ok = app.context_menu_target(w, 0, false)
	testing.expect(t, ok)
	testing.expect_value(t, target, w.slide_id)
	testing.expect_value(t, w.box.selected, dagda.Object_Id(0))
	testing.expect_value(t, w.box.multi.count, 0)

	// 4. Rail thumbnail navigation targets the selected thumbnail's menu (when rail is shown);
	// toolbar, notes, and dialogs opt out.
	_, ok = app.context_menu_target(w, w.toolbar_ids[0], true)
	testing.expect(t, !ok)
	_, ok = app.context_menu_target(w, s.notes.info.id, true)
	testing.expect(t, !ok)

	w.thumbs.navigating = true
	target, ok = app.context_menu_target(w, 0, false)
	testing.expect(t, ok)
	testing.expect_value(t, target, deck.title_field(s).info.id)
	w.thumbs.navigating = false

	w.format.selection = {active = true, id = s.notes.info.id}
	_, ok = app.context_menu_target(w, 0, false)
	testing.expect(t, !ok)
	w.format.selection = {}

	w.help.dialog = .About
	_, ok = app.context_menu_target(w, 0, false)
	testing.expect(t, !ok)
	w.help.dialog = .None

	// 5. Slide Sorter targets the selected tile's menu; Present opts out.
	testing.expect(t, sorter_toggle(w))
	window_canvas(w)
	target, ok = app.context_menu_target(w, 0, false)
	testing.expect(t, ok)
	testing.expect_value(t, target, deck.title_field(s).info.id)
	testing.expect(t, sorter_toggle(w))

	testing.expect(t, command_run(w, .Present, .Local))
	window_canvas(w)
	_, ok = app.context_menu_target(w, 0, false)
	testing.expect(t, !ok)
}

find_menu_check :: proc(w: ^Window, id: dagda.Object_Id) -> (checked: bool, ok: bool) {
	return dagda.menu_check_lookup(w.menus.checks[:], id)
}

@(test)
test_text_context_menu_items_field_kinds_submenus_shortcuts_and_ids :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window

	s := deck.slide_by_id(&f.doc, w.selected)
	hl := headline_id(w, deck.title_field(s).info.id)
	body_id := deck.body_field(s).info.id
	notes_id := s.notes.info.id
	box_id, berr := deck.insert_text_box(&f.doc, s.id, {1_000_000, 1_000_000, 3_000_000, 900_000}, PERSON)
	testing.expect_value(t, berr, deck.Error.None)
	window_canvas(w)

	// Record body and text box object-menu IDs before focusing them.
	body_obj_before, has_bo := find_object_menu(w, body_id)
	testing.expect(t, has_bo && body_obj_before.items[0].info.role == "object.cut")
	body_obj_cut_id := body_obj_before.items[0].info.id
	box_obj_before, has_bxo := find_object_menu(w, box_id)
	testing.expect(t, has_bxo && box_obj_before.items[0].info.role == "object.cut")
	box_obj_cut_id := box_obj_before.items[0].info.id

	control_action :: proc(w: ^Window, id: dagda.Object_Id) -> string {
		for c in w.keyboard.controls[:w.keyboard.used] {
			if c.id == id { return c.action }
		}
		return ""
	}

	// 1. Body focused: exact 14-item menu including Bullets/Increase/Decrease Indent, submenus, and shortcuts.
	// Unfocused visible text fields also already have their text menu bound (for v0.14 right-click focus).
	unfocused_hl, has_uhl := find_context_menu(w, hl)
	testing.expect(t, has_uhl && len(unfocused_hl.items) == 14 && unfocused_hl.items[0].info.role == "text.cut")
	unfocused_body, has_ub := find_context_menu(w, body_id)
	testing.expect(t, has_ub && len(unfocused_body.items) == 17 && unfocused_body.items[0].info.role == "text.cut")
	unfocused_box, has_ubx := find_context_menu(w, box_id)
	testing.expect(t, has_ubx && len(unfocused_box.items) == 14 && unfocused_box.items[0].info.role == "text.cut")

	testing.expect(t, window_commit(w, body_id, "Alpha"))
	w.format.selection = {active = true, id = body_id, anchor = 0, caret = 5}
	window_canvas(w)

	bm, has_bm := find_context_menu(w, body_id)
	testing.expect(t, has_bm)
	want_body_roles := [?]string{
		"text.cut", "text.copy", "text.paste", "text.paste_plain", "text.select_all",
		"text.bold", "text.italic", "text.underline",
		"text.bullets", "text.increase_indent", "text.decrease_indent",
		"text.font_menu", "text.size_menu", "text.color_menu",
		"text.link", "text.open_link", "text.remove_link",
	}
	want_body_labels := [?]string{
		"Cut", "Copy", "Paste", "Paste as Plain Text", "Select All",
		"Bold", "Italic", "Underline",
		"Bullets", "Increase Indent", "Decrease Indent",
		"Font", "Size", "Text Color",
		"Link…", "Open Link", "Remove Link",
	}
	testing.expect_value(t, len(bm.items), len(want_body_roles))
	for role, i in want_body_roles {
		testing.expect_value(t, bm.items[i].info.role, role)
		testing.expect_value(t, bm.items[i].text, want_body_labels[i])
	}
	// Disabled-not-hidden within body: Decrease Indent is disabled on unindented text.
	testing.expect(t, bm.items[5].enabled && bm.items[6].enabled && bm.items[7].enabled) // B, I, U
	testing.expect(t, bm.items[8].enabled && bm.items[9].enabled && !bm.items[10].enabled) // Bullets, +Indent, -Indent
	testing.expect(t, bm.items[11].enabled && bm.items[12].enabled && bm.items[13].enabled) // Font, Size, Text Color

	// Action-control bindings for shortcut display.
	testing.expect_value(t, control_action(w, bm.items[0].info.id), "edit.cut")
	testing.expect_value(t, control_action(w, bm.items[1].info.id), "edit.copy")
	testing.expect_value(t, control_action(w, bm.items[2].info.id), "edit.paste")
	testing.expect_value(t, control_action(w, bm.items[3].info.id), "edit.paste_plain")
	testing.expect_value(t, control_action(w, bm.items[4].info.id), "object.select_all")
	testing.expect_value(t, control_action(w, bm.items[5].info.id), "dagda.bold")
	testing.expect_value(t, control_action(w, bm.items[6].info.id), "dagda.italic")
	testing.expect_value(t, control_action(w, bm.items[7].info.id), "dagda.underline")
	testing.expect_value(t, control_action(w, bm.items[8].info.id), "format.bullets")
	testing.expect_value(t, control_action(w, bm.items[9].info.id), "format.increase_indent")
	testing.expect_value(t, control_action(w, bm.items[10].info.id), "format.decrease_indent")

	// Submenus match Format's Font, Size, and Text Color choices.
	font_sub, has_font := find_submenu_items(w, bm.items[11].info.id)
	testing.expect(t, has_font && len(font_sub) == 1 + len(FAMILIES))
	testing.expect_value(t, font_sub[0].text, "Default")
	testing.expect_value(t, font_sub[1].text, FAMILIES[0])
	size_sub, has_size := find_submenu_items(w, bm.items[12].info.id)
	testing.expect(t, has_size && len(size_sub) == 1 + len(SIZES))
	testing.expect_value(t, size_sub[0].text, "Default")
	testing.expect_value(t, size_sub[1].text, SIZES[0])
	color_sub, has_color := find_submenu_items(w, bm.items[13].info.id)
	_, swatch_names, swatch_count := appearance_swatch_palette(w.doc.theme, .Text)
	testing.expect(t, has_color && len(color_sub) == swatch_count)
	for i in 0 ..< swatch_count {
		testing.expect_value(t, color_sub[i].text, swatch_names[i])
	}

	// Global ID uniqueness across all menus, context menus, and submenus while text menu is active.
	seen := make(map[dagda.Object_Id]bool)
	defer delete(seen)
	seen_slices := make(map[rawptr]bool)
	defer delete(seen_slices)
	app := window_app(w)
	for m in app.menus {
		for it in m.items {
			testing.expect(t, it.info.id != 0 && !seen[it.info.id])
			seen[it.info.id] = true
		}
	}
	for row, idx in app.context_menus {
		if len(row.items) == 0 { continue }
		if idx >= TEXT_MENU_ROW_START && idx < OBJECT_MENU_ROW_START { continue }
		ptr := raw_data(row.items)
		if seen_slices[ptr] { continue }
		seen_slices[ptr] = true
		for it in row.items {
			testing.expect(t, it.info.id != 0 && !seen[it.info.id])
			seen[it.info.id] = true
		}
	}
	for it in w.menus.objects.text_top_body[:w.menus.objects.text_body_count] {
		testing.expect(t, it.info.id != 0 && !seen[it.info.id])
		seen[it.info.id] = true
	}
	for sub in app.submenus {
		if sub.item_id == w.menus.objects.slide_items[int(Slide_Menu_Action.Layout_Menu)].info.id { continue }
		if sub.item_id == w.menus.objects.slide_items[int(Slide_Menu_Action.Grid_Guides_Menu)].info.id { continue }
		for it in sub.items {
			testing.expect(t, it.info.id != 0 && !seen[it.info.id])
			seen[it.info.id] = true
		}
	}

	bold_id := bm.items[5].info.id
	font_menu_id := bm.items[11].info.id

	// 2. Single-line title focused: omits Bullets/Indent (11 items) and keeps stable item IDs.
	w.format.selection = {active = true, id = hl, anchor = 0, caret = 4}
	window_canvas(w)
	tm, has_tm := find_context_menu(w, hl)
	testing.expect(t, has_tm)
	want_plain_field_roles := [?]string{
		"text.cut", "text.copy", "text.paste", "text.paste_plain", "text.select_all",
		"text.bold", "text.italic", "text.underline",
		"text.font_menu", "text.size_menu", "text.color_menu",
		"text.link", "text.open_link", "text.remove_link",
	}
	testing.expect_value(t, len(tm.items), len(want_plain_field_roles))
	for role, i in want_plain_field_roles {
		testing.expect_value(t, tm.items[i].info.role, role)
	}
	testing.expect_value(t, tm.items[5].info.id, bold_id)
	testing.expect_value(t, tm.items[8].info.id, font_menu_id)
	_, has_tb := find_menu_item(tm.items, "text.bullets")
	testing.expect(t, !has_tb)
	// Body kept its object menu on its border with the exact same item IDs.
	body_obj_after, has_boa := find_object_menu(w, body_id)
	testing.expect(t, has_boa && body_obj_after.items[0].info.role == "object.cut")
	testing.expect_value(t, body_obj_after.items[0].info.id, body_obj_cut_id)

	// 3. Independent text box focused: omits Bullets/Indent (11 items), keeps object menu on border.
	w.format.selection = {active = true, id = box_id, anchor = 0, caret = 0}
	window_canvas(w)
	bxm, has_bxm := find_context_menu(w, box_id)
	testing.expect(t, has_bxm && len(bxm.items) == len(want_plain_field_roles))
	testing.expect_value(t, bxm.items[5].info.id, bold_id)

	// 4. Speaker notes: omits Bullets/Indent (11 items), hidden when notes pane is closed,
	// bound when notes pane is open even before notes is focused.
	w.notes_shown = false
	w.format.selection = {active = true, id = notes_id, anchor = 0, caret = 0}
	window_canvas(w)
	_, has_nm_hidden := find_context_menu(w, notes_id)
	testing.expect(t, !has_nm_hidden)

	w.notes_shown = true
	window_canvas(w)
	nm, has_nm := find_context_menu(w, notes_id)
	testing.expect(t, has_nm && len(nm.items) == len(want_plain_field_roles))
	for role, i in want_plain_field_roles {
		testing.expect_value(t, nm.items[i].info.role, role)
	}
	testing.expect_value(t, nm.items[5].info.id, bold_id)
	// Text box kept its object menu with stable item IDs.
	box_obj_after, has_bxoa := find_object_menu(w, box_id)
	testing.expect(t, has_bxoa && box_obj_after.items[0].info.role == "object.cut")
	testing.expect_value(t, box_obj_after.items[0].info.id, box_obj_cut_id)

	// 5. Absent in Slide Sorter and Present mode.
	testing.expect(t, sorter_toggle(w))
	window_canvas(w)
	_, in_sorter := find_context_menu(w, notes_id)
	testing.expect(t, !in_sorter)
	testing.expect(t, sorter_toggle(w))
	w.format.selection = {active = true, id = body_id, anchor = 0, caret = 0}
	testing.expect(t, command_run(w, .Present, .Local))
	window_canvas(w)
	_, in_present := find_context_menu(w, body_id)
	testing.expect(t, !in_present)
}

@(test)
test_text_context_menu_formatting_bullets_submenus_checks_and_undo :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	defer strings.builder_destroy(&w.bullet_edit_text)

	s := deck.slide_by_id(&f.doc, w.selected)
	body_id := deck.body_field(s).info.id
	notes_id := s.notes.info.id
	testing.expect(t, window_commit(w, body_id, "Hello world"))
	w.format.selection = {active = true, id = body_id, anchor = 0, caret = 5}
	window_canvas(w)

	bm, ok := find_context_menu(w, body_id)
	testing.expect(t, ok)
	bold_id := bm.items[5].info.id
	italic_id := bm.items[6].info.id
	underline_id := bm.items[7].info.id
	bullets_id := bm.items[8].info.id
	inc_id := bm.items[9].info.id
	dec_id := bm.items[10].info.id
	font_menu_id := bm.items[11].info.id
	size_menu_id := bm.items[12].info.id
	color_menu_id := bm.items[13].info.id

	// Initial checked states: B/I/U/Bullets off; Default font/size and Theme body checked.
	c, has := find_menu_check(w, bold_id);      testing.expect(t, has && !c)
	c, has = find_menu_check(w, italic_id);     testing.expect(t, has && !c)
	c, has = find_menu_check(w, underline_id);  testing.expect(t, has && !c)
	c, has = find_menu_check(w, bullets_id);    testing.expect(t, has && !c)
	font_sub, _ := find_submenu_items(w, font_menu_id)
	size_sub, _ := find_submenu_items(w, size_menu_id)
	color_sub, _ := find_submenu_items(w, color_menu_id)
	c, has = find_menu_check(w, font_sub[0].info.id);  testing.expect(t, has && c) // Default
	c, has = find_menu_check(w, size_sub[0].info.id);  testing.expect(t, has && c) // Default
	c, has = find_menu_check(w, color_sub[1].info.id); testing.expect(t, has && c) // Theme body

	// 1. Bold, Italic, Underline: each applies to selection in 1 undo step and updates checked state.
	hist_before := deck.history_len(&f.doc)
	changed, handled := menu_context_action(w, bold_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	window_canvas(w)
	c, has = find_menu_check(w, bold_id);   testing.expect(t, has && c)
	c, has = find_menu_check(w, italic_id); testing.expect(t, has && !c)
	testing.expect_value(t, deck.range_state(deck.body_field(deck.slide_by_id(&f.doc, w.selected)).format, 0, 5, deck.BOLD), dagda.Toggle_State.On)
	testing.expect(t, undo_for_author(w, PERSON))
	window_canvas(w)
	c, has = find_menu_check(w, bold_id);   testing.expect(t, has && !c)

	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, italic_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	window_canvas(w)
	c, has = find_menu_check(w, italic_id); testing.expect(t, has && c)
	testing.expect(t, undo_for_author(w, PERSON))

	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, underline_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	window_canvas(w)
	c, has = find_menu_check(w, underline_id); testing.expect(t, has && c)
	testing.expect(t, undo_for_author(w, PERSON))
	window_canvas(w)

	// 2. Bullets, Increase Indent, Decrease Indent: 1 undo step each + checked & disabled states.
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, bullets_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	testing.expect_value(t, string(deck.body_field(deck.slide_by_id(&f.doc, w.selected)).text), "- Hello world")
	window_canvas(w)
	c, has = find_menu_check(w, bullets_id); testing.expect(t, has && c)
	testing.expect(t, undo_for_author(w, PERSON))
	window_canvas(w)
	c, has = find_menu_check(w, bullets_id); testing.expect(t, has && !c)

	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, inc_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	testing.expect_value(t, string(deck.body_field(deck.slide_by_id(&f.doc, w.selected)).text), "  Hello world")
	window_canvas(w)
	bm, _ = find_context_menu(w, body_id)
	testing.expect(t, bm.items[10].enabled) // Decrease Indent now enabled
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, dec_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	testing.expect_value(t, string(deck.body_field(deck.slide_by_id(&f.doc, w.selected)).text), "Hello world")
	window_canvas(w)
	bm, _ = find_context_menu(w, body_id)
	testing.expect(t, !bm.items[10].enabled)

	// 3. Font ▸, Size ▸, Text Color ▸ submenus apply in 1 undo step and update checked marks.
	font_sub, _ = find_submenu_items(w, font_menu_id)
	serif_item := font_sub[2] // Liberation Serif
	testing.expect_value(t, serif_item.text, "Liberation Serif")
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, serif_item.info.id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	window_canvas(w)
	c, has = find_menu_check(w, serif_item.info.id); testing.expect(t, has && c)
	testing.expect(t, undo_for_author(w, PERSON))

	size_sub, _ = find_submenu_items(w, size_menu_id)
	size_28 := size_sub[12] // "28"
	testing.expect_value(t, size_28.text, "28")
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, size_28.info.id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	window_canvas(w)
	c, has = find_menu_check(w, size_28.info.id); testing.expect(t, has && c)
	testing.expect(t, undo_for_author(w, PERSON))

	color_sub, _ = find_submenu_items(w, color_menu_id)
	accent_item := color_sub[2] // "Accent"
	testing.expect_value(t, accent_item.text, "Accent")
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, accent_item.info.id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	window_canvas(w)
	c, has = find_menu_check(w, accent_item.info.id); testing.expect(t, has && c)
	testing.expect(t, undo_for_author(w, PERSON))

	// 4. Formatting in speaker notes works in 1 undo step and updates checked state.
	w.notes_shown = true
	testing.expect(t, window_commit(w, notes_id, "Speaker note"))
	w.format.selection = {active = true, id = notes_id, anchor = 0, caret = 7}
	window_canvas(w)
	hist_before = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, bold_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist_before + 1)
	window_canvas(w)
	c, has = find_menu_check(w, bold_id); testing.expect(t, has && c)
	testing.expect_value(t, deck.range_state(deck.slide_by_id(&f.doc, w.selected).notes.format, 0, 7, deck.BOLD), dagda.Toggle_State.On)
	testing.expect(t, undo_for_author(w, PERSON))
}

@(test)
test_text_border_strips_object_menu_and_keep_focus :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window

	s := deck.slide_by_id(&f.doc, w.selected)
	hl := headline_id(w, deck.title_field(s).info.id)
	body_id := deck.body_field(s).info.id
	box_id, berr := deck.insert_text_box(&f.doc, s.id, {1_000_000, 1_200_000, 3_000_000, 900_000}, PERSON)
	testing.expect_value(t, berr, deck.Error.None)
	c := window_canvas(w)

	// Every visible text object emits four border hit-strips whose IDs map back
	// to their owning object and bind the object's Context_Menu, while the field
	// ID itself carries the text menu.
	for owner_id in ([3]dagda.Object_Id{deck.title_field(s).info.id, body_id, box_id}) {
		slot := object_menu_slot_for(w, owner_id)
		testing.expect(t, slot != nil && slot.kind == .Text)
		if slot == nil { continue }
		view_id := owner_id == deck.title_field(s).info.id ? hl : owner_id
		tm, has_tm := find_context_menu(w, view_id)
		testing.expect(t, has_tm && tm.items[0].info.role == "text.cut")
		for bid in slot.border_ids {
			testing.expect(t, bid != 0)
			doc_id, vid, ok := border_owner(w, bid)
			testing.expect(t, ok && doc_id == owner_id && vid == view_id)
			om, has_om := find_context_menu(w, bid)
			testing.expect(t, has_om && om.items[0].info.role == "object.cut")
			found_el := false
			for el in c.elements {
				if el.info.id == bid {
					testing.expect_value(t, el.kind, dagda.Element_Kind.Rectangle)
					found_el = true
					break
				}
			}
			testing.expect(t, found_el)
		}
	}

	// Pressing the border of the currently focused text box keeps text editing
	// active; pressing another box's border allows blur.
	box_slot := object_menu_slot_for(w, box_id)
	body_slot := object_menu_slot_for(w, body_id)
	w.format.selection = {active = true, id = box_id, anchor = 0, caret = 0}
	testing.expect(t, status_keep_focus(w, {has_target = true, target_id = box_slot.border_ids[0]}))
	testing.expect(t, !status_keep_focus(w, {has_target = true, target_id = body_slot.border_ids[0]}))

	// border_region distinguishes corners, side handles, and plain borders.
	snap, _ := box_snapshot(w, box_id)
	r := box_bounds(w, snap)
	testing.expect_value(t, border_region(w, box_id, {r.x + 1, r.y + 1}), sdlhost.Edge_Region.NW)
	testing.expect_value(t, border_region(w, box_id, {r.x + r.width * 0.5, r.y + 1}), sdlhost.Edge_Region.N)
	testing.expect_value(t, border_region(w, box_id, {r.x + 20, r.y + 1}), sdlhost.Edge_Region.Border)
}
