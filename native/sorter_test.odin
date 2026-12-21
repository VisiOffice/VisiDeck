#+test
package main

import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"
import sdl "vendor:sdl3"

@(private = "file")
sorter_test_button :: proc(down: bool, x, y: f32, clicks: u8) -> sdl.Event {
	ev: sdl.Event
	ev.type = down ? .MOUSE_BUTTON_DOWN : .MOUSE_BUTTON_UP
	ev.button.button = sdl.BUTTON_LEFT
	ev.button.down = down
	ev.button.x = x
	ev.button.y = y
	ev.button.clicks = clicks
	return ev
}

@(private = "file")
sorter_test_motion :: proc(x, y: f32) -> sdl.Event {
	ev: sdl.Event
	ev.type = .MOUSE_MOTION
	ev.motion.x = x
	ev.motion.y = y
	return ev
}

@(private = "file")
sorter_tile_center :: proc(t: ^testing.T, resolved: dagda.Frame, id: dagda.Object_Id, loc := #caller_location) -> (f32, f32) {
	el, ok := dagda.find(resolved, id)
	testing.expect(t, ok, "sorter tile not found in frame", loc = loc)
	return el.bounds.x + el.bounds.width / 2, el.bounds.y + el.bounds.height / 2
}

@(test)
test_sorter_single_click_selects_and_double_click_opens :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	c, err := window_add_slide(&f.window, "Third slide")
	testing.expect_value(t, err, deck.Error.None)

	testing.expect(t, sorter_toggle(&f.window))
	testing.expect(t, f.window.sorter.active)
	testing.expect_value(t, f.window.selected, f.a.slide)

	resolved := frame(t, &f)
	defer dagda.frame_destroy(&resolved)

	bx, by := sorter_tile_center(t, resolved, f.b.object.id)
	cx, cy := sorter_tile_center(t, resolved, c.object.id)

	// Single click on slide 2 selects it and stays in Slide Sorter.
	p: sdlhost.Pointer_State
	d1 := sorter_test_button(true, bx, by, 1)
	u1 := sorter_test_button(false, bx, by, 1)
	_ = sdlhost.pointer_handle_event(&p, resolved, &d1, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved, &u1, window_pointer, &f.window)
	testing.expect(t, f.window.sorter.active)
	testing.expect_value(t, f.window.selected, f.b.slide)

	// Double-click on slide 3 (clicks=1 down/up then clicks=2 down/up) opens slide 3.
	c_d1 := sorter_test_button(true, cx, cy, 1)
	c_u1 := sorter_test_button(false, cx, cy, 1)
	c_d2 := sorter_test_button(true, cx, cy, 2)
	c_u2 := sorter_test_button(false, cx, cy, 2)
	_ = sdlhost.pointer_handle_event(&p, resolved, &c_d1, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved, &c_u1, window_pointer, &f.window)
	testing.expect(t, f.window.sorter.active)
	testing.expect_value(t, f.window.selected, c.slide)
	_ = sdlhost.pointer_handle_event(&p, resolved, &c_d2, window_pointer, &f.window)
	testing.expect(t, f.window.sorter.active, "double-click waits for release so a drag never opens")
	_ = sdlhost.pointer_handle_event(&p, resolved, &c_u2, window_pointer, &f.window)
	testing.expect(t, !f.window.sorter.active)
	testing.expect_value(t, f.window.selected, c.slide)
}

@(test)
test_sorter_drag_and_cancel_never_open_on_double_click :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	c, err := window_add_slide(&f.window, "Third slide")
	testing.expect_value(t, err, deck.Error.None)

	testing.expect(t, sorter_toggle(&f.window))
	resolved := frame(t, &f)
	defer dagda.frame_destroy(&resolved)

	ax, ay := sorter_tile_center(t, resolved, f.a.object.id)
	c_el, ok := dagda.find(resolved, c.object.id)
	testing.expect(t, ok)
	dest_x := c_el.bounds.x + c_el.bounds.width * 0.8
	dest_y := c_el.bounds.y + c_el.bounds.height / 2

	p: sdlhost.Pointer_State

	// Press-drag-release with clicks=2 reorders instead of opening.
	d2 := sorter_test_button(true, ax, ay, 2)
	m := sorter_test_motion(dest_x, dest_y)
	u := sorter_test_button(false, dest_x, dest_y, 2)
	_ = sdlhost.pointer_handle_event(&p, resolved, &d2, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved, &m, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved, &u, window_pointer, &f.window)
	testing.expect(t, f.window.sorter.active, "press-drag-release must never count as a double-click")
	order, count := deck.slide_order(&f.doc)
	testing.expect_value(t, count, 3)
	testing.expect_value(t, order[2], f.a.slide)

	// Press(clicks=2), drag away, move back onto press point, release: still a drag, never opens.
	resolved2 := frame(t, &f)
	defer dagda.frame_destroy(&resolved2)
	bx, by := sorter_tile_center(t, resolved2, f.b.object.id)
	b_d2 := sorter_test_button(true, bx, by, 2)
	b_away := sorter_test_motion(bx + 20, by)
	b_back := sorter_test_motion(bx, by)
	b_u := sorter_test_button(false, bx, by, 2)
	_ = sdlhost.pointer_handle_event(&p, resolved2, &b_d2, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved2, &b_away, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved2, &b_back, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved2, &b_u, window_pointer, &f.window)
	testing.expect(t, f.window.sorter.active)

	// Double-click press cancelled by Escape never opens.
	esc: sdl.Event
	esc.type = .KEY_DOWN
	esc.key.key = sdl.K_ESCAPE
	_ = sdlhost.pointer_handle_event(&p, resolved2, &b_d2, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved2, &esc, window_pointer, &f.window)
	testing.expect(t, f.window.sorter.active)

	// Double-click on empty background never opens.
	bg_d1 := sorter_test_button(true, 4, 4, 1)
	bg_u1 := sorter_test_button(false, 4, 4, 1)
	bg_d2 := sorter_test_button(true, 4, 4, 2)
	bg_u2 := sorter_test_button(false, 4, 4, 2)
	_ = sdlhost.pointer_handle_event(&p, resolved2, &bg_d1, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved2, &bg_u1, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved2, &bg_d2, window_pointer, &f.window)
	_ = sdlhost.pointer_handle_event(&p, resolved2, &bg_u2, window_pointer, &f.window)
	testing.expect(t, f.window.sorter.active)
}

@(private = "file")
row_test_control_action :: proc(w: ^Window, id: dagda.Object_Id) -> string {
	for c in w.keyboard.controls[:w.keyboard.used] {
		if c.id == id { return c.action }
	}
	return ""
}

@(private = "file")
row_test_check_state :: proc(w: ^Window, id: dagda.Object_Id) -> (checked: bool, found: bool) {
	for c in w.menus.checks {
		if c.id == id { return c.checked.? or_else false, true }
	}
	return false, false
}

@(test)
test_rail_and_sorter_menu_items_disabled_states_and_submenus :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	clip: [dynamic]u8
	defer delete(clip)
	w.test_slide_clipboard = &clip

	c, cerr := window_add_slide(w, "Third slide")
	testing.expect_value(t, cerr, deck.Error.None)
	testing.expect(t, deck.apply_layout(&f.doc, f.b.slide, .Section_Header, PERSON).changed)
	testing.expect(t, deck.apply_layout(&f.doc, c.slide, .Blank, PERSON).changed)

	want_labels := SLIDE_COMMAND_LABELS
	want_roles := SLIDE_COMMAND_ROLES
	want_thumb_roles := THUMBNAIL_COMMAND_ROLES

	// Check identically in normal view (rail) and Slide Sorter.
	for in_sorter in ([2]bool{false, true}) {
		if in_sorter != w.sorter.active {
			testing.expect(t, sorter_toggle(w))
		}
		if !in_sorter { w.thumbs.navigating = true }
		window_canvas(w)

		for slot in 0 ..< 3 {
			row := w.menus.rows[slot]
			alias := w.menus.rows[slot + OUTLINE_PAGE_SIZE]
			testing.expect_value(t, len(row.items), len(Slide_Command))
			testing.expect_value(t, len(alias.items), len(Slide_Command))
			for cmd in Slide_Command {
				testing.expect_value(t, row.items[int(cmd)].text, want_labels[cmd])
				testing.expect_value(t, row.items[int(cmd)].info.role, want_roles[cmd])
				testing.expect_value(t, alias.items[int(cmd)].text, want_labels[cmd])
				testing.expect_value(t, alias.items[int(cmd)].info.role, want_thumb_roles[cmd])
				testing.expect_value(t, alias.items[int(cmd)].enabled, row.items[int(cmd)].enabled)
			}
			// Disabled states: Paste empty; Move Up on first; Move Down on last.
			testing.expect(t, row.items[int(Slide_Command.Cut)].enabled)
			testing.expect(t, row.items[int(Slide_Command.Copy)].enabled)
			testing.expect(t, !row.items[int(Slide_Command.Paste)].enabled)
			testing.expect(t, row.items[int(Slide_Command.New_Slide)].enabled)
			testing.expect(t, row.items[int(Slide_Command.Duplicate)].enabled)
			testing.expect(t, row.items[int(Slide_Command.Delete)].enabled)
			testing.expect(t, row.items[int(Slide_Command.Layout)].enabled)
			testing.expect(t, row.items[int(Slide_Command.Reset)].enabled)
			testing.expect_value(t, row.items[int(Slide_Command.Move_Up)].enabled, slot > 0)
			testing.expect_value(t, row.items[int(Slide_Command.Move_Down)].enabled, slot < 2)
			testing.expect(t, row.items[int(Slide_Command.Present)].enabled)

			// Submenus bound for both thumbnail/tile and slide number alias, with per-slide layout checks.
			// The deck's layouts in master order: Title and Content, Title Slide,
			// Section Header, Blank, Title Only, Two Content, Comparison.
			want_checked_all := [3]int{1, 2, 3} // Title Slide, Section Header, Blank
			want_checked := want_checked_all[slot]
			for idx in ([2]int{slot, slot + OUTLINE_PAGE_SIZE}) {
				layout_id := w.menus.rows[idx].items[int(Slide_Command.Layout)].info.id
				sub_items, has_sub := find_submenu_items(w, layout_id)
				testing.expect(t, has_sub)
				testing.expect_value(t, len(sub_items), len(f.doc.masters[0].layouts))
				for it, k in sub_items {
					testing.expect(t, it.enabled)
					testing.expect_value(t, it.text, w.slide_layout.items[k].text)
					testing.expect_value(t, it.info.role, row_layout_role(w.slide_layout.items[k].info.role, idx >= OUTLINE_PAGE_SIZE))
					checked, found := row_test_check_state(w, it.info.id)
					testing.expect(t, found)
					testing.expect_value(t, checked, k == want_checked)
				}
			}
		}

		// Shortcut action mappings when slide context is active.
		row0 := w.menus.rows[0]
		testing.expect_value(t, row_test_control_action(w, row0.items[int(Slide_Command.Cut)].info.id), "edit.cut")
		testing.expect_value(t, row_test_control_action(w, row0.items[int(Slide_Command.Copy)].info.id), "edit.copy")
		testing.expect_value(t, row_test_control_action(w, row0.items[int(Slide_Command.Paste)].info.id), "edit.paste")
		testing.expect_value(t, row_test_control_action(w, row0.items[int(Slide_Command.New_Slide)].info.id), "deck.add_slide")
		testing.expect_value(t, row_test_control_action(w, row0.items[int(Slide_Command.Duplicate)].info.id), "deck.duplicate_slide")
		testing.expect_value(t, row_test_control_action(w, row0.items[int(Slide_Command.Delete)].info.id), "deck.delete_slide")
		testing.expect_value(t, row_test_control_action(w, row0.items[int(Slide_Command.Reset)].info.id), "slide.reset")
		testing.expect_value(t, row_test_control_action(w, row0.items[int(Slide_Command.Present)].info.id), "view.present")
	}

	// One-slide deck disables Cut, Delete Slide, Move Up, Move Down.
	testing.expect(t, window_delete(w, c.slide, PERSON))
	testing.expect(t, window_delete(w, f.b.slide, PERSON))
	testing.expect_value(t, deck.slide_count(&f.doc), 1)
	window_canvas(w)
	only := w.menus.rows[0]
	testing.expect(t, !only.items[int(Slide_Command.Cut)].enabled)
	testing.expect(t, only.items[int(Slide_Command.Copy)].enabled)
	testing.expect(t, !only.items[int(Slide_Command.Delete)].enabled)
	testing.expect(t, !only.items[int(Slide_Command.Move_Up)].enabled)
	testing.expect(t, !only.items[int(Slide_Command.Move_Down)].enabled)
}

@(test)
test_rail_and_sorter_menu_actions_select_slide_first_and_undo :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	clip: [dynamic]u8
	defer delete(clip)
	w.test_slide_clipboard = &clip

	slide1, slide2 := f.a.slide, f.b.slide
	window_canvas(w)
	testing.expect_value(t, w.selected, slide1)

	// 1. Layout on non-selected slide2 selects slide2 locally and changes slide2 in 1 undo step.
	row2_layout_id := w.menus.rows[1].items[int(Slide_Command.Layout)].info.id
	sub2, has_sub2 := find_submenu_items(w, row2_layout_id)
	testing.expect(t, has_sub2)
	hist := deck.history_len(&f.doc)
	changed, handled := menu_context_action(w, sub2[3].info.id, .Local) // Blank
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.selected, slide2)
	testing.expect_value(t, deck.slide_by_id(&f.doc, slide2).layout, deck.Slide_Layout.Blank)
	testing.expect_value(t, deck.slide_by_id(&f.doc, slide1).layout, deck.Slide_Layout.Title_Slide)
	testing.expect_value(t, deck.history_len(&f.doc), hist + 1)
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, deck.slide_by_id(&f.doc, slide2).layout, deck.Slide_Layout.Title_and_Content)

	// 2. Driver layout change on non-selected slide1 keeps slide2 selected and takes 1 undo step.
	w.selected = slide2
	window_canvas(w)
	row1_layout_id := w.menus.rows[0].items[int(Slide_Command.Layout)].info.id
	sub1, _ := find_submenu_items(w, row1_layout_id)
	hist = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, sub1[2].info.id, .Driver) // Section Header
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.selected, slide2)
	testing.expect_value(t, deck.slide_by_id(&f.doc, slide1).layout, deck.Slide_Layout.Section_Header)
	testing.expect_value(t, deck.history_len(&f.doc), hist + 1)
	testing.expect(t, undo_for_author(w, PERSON))

	// 3. Reset Slide on non-selected slide1 selects slide1 locally and resets its moved box in 1 undo step.
	s1 := deck.slide_by_id(&f.doc, slide1)
	orig_rect := deck.title_field(s1).rect
	moved_rect := orig_rect
	moved_rect.x += 400_000
	testing.expect_value(t, deck.set_box_rect(&f.doc, {deck.title_field(s1).info.id, deck.title_field(s1).revision}, moved_rect, PERSON).err, deck.Error.None)
	w.selected = slide2
	window_canvas(w)
	hist = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, w.menus.rows[0].items[int(Slide_Command.Reset)].info.id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.selected, slide1)
	testing.expect_value(t, deck.title_field(deck.slide_by_id(&f.doc, slide1)).rect, orig_rect)
	testing.expect_value(t, deck.history_len(&f.doc), hist + 1)
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, deck.title_field(deck.slide_by_id(&f.doc, slide1)).rect, moved_rect)

	// 4. New Slide on slide1 inserts at index 1 (before slide2) in 1 undo step; .Local selects it, .Driver keeps selection.
	w.selected = slide2
	window_canvas(w)
	new_id := w.menus.rows[0].items[int(Slide_Command.New_Slide)].info.id
	hist = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, new_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist + 1)
	order, count := deck.slide_order(&f.doc)
	testing.expect_value(t, count, 3)
	testing.expect_value(t, order[0], slide1)
	testing.expect_value(t, order[1], w.selected)
	testing.expect_value(t, order[2], slide2)
	testing.expect(t, undo_for_author(w, PERSON))

	w.selected = slide2
	window_canvas(w)
	hist = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, new_id, .Driver)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f.doc), hist + 1)
	testing.expect_value(t, w.selected, slide2)
	testing.expect(t, undo_for_author(w, PERSON))

	// 5. Move Up on non-selected slide2 locally selects slide2 and moves it to index 0; IDs stay stable.
	w.selected = slide1
	window_canvas(w)
	row2_up_id := w.menus.rows[1].items[int(Slide_Command.Move_Up)].info.id
	row2_layout_sub_id := w.menus.objects.row_layout_items[1][0].info.id
	hist = deck.history_len(&f.doc)
	changed, handled = menu_context_action(w, row2_up_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, w.selected, slide2)
	testing.expect_value(t, deck.history_len(&f.doc), hist + 1)
	window_canvas(w)
	// Slide2 is now at slot 0 and kept its command and layout submenu IDs.
	testing.expect_value(t, w.menus.rows[0].items[int(Slide_Command.Move_Up)].info.id, row2_up_id)
	testing.expect_value(t, w.menus.objects.row_layout_items[0][0].info.id, row2_layout_sub_id)
	testing.expect(t, undo_for_author(w, PERSON))

	// 6. Present from This Slide from Slide Sorter on non-selected slide2 enters Present on slide2 (.Local), ignored for .Driver.
	w.selected = slide1
	testing.expect(t, sorter_toggle(w))
	window_canvas(w)
	pres2_id := w.menus.rows[1].items[int(Slide_Command.Present)].info.id
	changed, handled = menu_context_action(w, pres2_id, .Driver)
	testing.expect(t, !changed && handled)
	testing.expect(t, !w.presenting)
	changed, handled = menu_context_action(w, pres2_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect(t, w.presenting)
	testing.expect_value(t, w.present.slide, slide2)
	testing.expect(t, present_exit(w))
	testing.expect_value(t, w.selected, slide2)
	testing.expect(t, w.sorter.active)
}

@(test)
test_slide_copy_cut_paste_between_two_windows :: proc(t: ^testing.T) {
	f1 := new(Fixture)
	defer free(f1)
	f2 := new(Fixture)
	defer free(f2)
	if !start(t, f1) { return }
	defer deck.destroy(&f1.doc)
	if !start(t, f2) { return }
	defer deck.destroy(&f2.doc)

	clip: [dynamic]u8
	defer delete(clip)
	w1, w2 := &f1.window, &f2.window
	w1.test_slide_clipboard = &clip
	w2.test_slide_clipboard = &clip

	// Populate window 1's slide 2 with styled text, font family, notes, layout, shape, text box, and PNG picture.
	s2 := deck.slide_by_id(&f1.doc, f1.b.slide)
	png := #load("../tests/fixtures/shape-tile.png", []u8)
	testing.expect(t, deck.apply_layout(&f1.doc, s2.id, .Section_Header, PERSON).changed)
	testing.expect(t, deck.commit(&f1.doc, {deck.title_field(s2).info.id, deck.title_field(s2).revision}, "Window One Slide", PERSON).changed)
	testing.expect(t, deck.edit_format(&f1.doc, {deck.title_field(s2).info.id, deck.title_field(s2).revision}, {start = 0, end = 6, bit = deck.BOLD, enabled = true}, PERSON).changed)
	testing.expect(t, deck.edit_family(&f1.doc, {deck.title_field(s2).info.id, deck.title_field(s2).revision}, 0, 6, "Georgia", PERSON).changed)
	testing.expect(t, deck.commit(&f1.doc, {deck.body_field(s2).info.id, deck.body_field(s2).revision}, "Shared body", PERSON).changed)
	testing.expect(t, deck.commit(&f1.doc, {s2.notes.info.id, s2.notes.revision}, "Shared note", PERSON).changed)
	_, rerr := deck.insert_shape(&f1.doc, s2.id, {kind = .Rectangle, rect = {300_000, 2_000_000, 1_500_000, 900_000}, fill = deck.color_from_rgba({40, 110, 200, 255})}, PERSON)
	testing.expect_value(t, rerr, deck.Error.None)
	_, perr := deck.insert_shape(&f1.doc, s2.id, {kind = .Picture, rect = {2_500_000, 2_000_000, 1_600_000, 800_000}}, PERSON, png)
	testing.expect_value(t, perr, deck.Error.None)
	box_id, berr := deck.insert_text_box(&f1.doc, s2.id, {5_000_000, 2_000_000, 2_000_000, 800_000}, PERSON)
	testing.expect_value(t, berr, deck.Error.None)
	b := deck.text_box(s2, box_id)
	testing.expect(t, deck.commit(&f1.doc, {box_id, b.field.revision}, "Box text", PERSON).changed)

	// Window 1 copies slide 2 while slide 1 is selected: selects slide 2 locally, 0 undo steps.
	w1.selected = f1.a.slide
	window_canvas(w1)
	w1_hist := deck.history_len(&f1.doc)
	changed, handled := menu_context_action(w1, w1.menus.rows[1].items[int(Slide_Command.Copy)].info.id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, w1.selected, f1.b.slide)
	testing.expect_value(t, deck.history_len(&f1.doc), w1_hist)
	testing.expect(t, len(clip) > 0)

	// Window 2 sees Paste enabled in both rail and Slide Sorter, and pastes after slide 1 in 1 undo step.
	testing.expect(t, sorter_toggle(w2))
	window_canvas(w2)
	testing.expect(t, w2.menus.rows[0].items[int(Slide_Command.Paste)].enabled)
	w2_hist := deck.history_len(&f2.doc)
	changed, handled = menu_context_action(w2, w2.menus.rows[0].items[int(Slide_Command.Paste)].info.id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f2.doc), w2_hist + 1)
	order2, count2 := deck.slide_order(&f2.doc)
	testing.expect_value(t, count2, 3)
	testing.expect_value(t, order2[0], f2.a.slide)
	testing.expect_value(t, order2[1], w2.selected)
	testing.expect_value(t, order2[2], f2.b.slide)

	pasted := deck.slide_by_id(&f2.doc, order2[1])
	testing.expect(t, pasted != nil)
	if pasted == nil { return }
	testing.expect_value(t, pasted.layout, deck.Slide_Layout.Section_Header)
	testing.expect_value(t, string(deck.title_field(pasted).text), "Window One Slide")
	testing.expect_value(t, deck.style_at(deck.title_field(pasted).format, 0), deck.BOLD)
	testing.expect_value(t, deck.font_name(&f2.doc.fonts, deck.character_at(deck.title_field(pasted).format, 0).family), "Georgia")
	testing.expect_value(t, string(deck.body_field(pasted).text), "Shared body")
	testing.expect_value(t, string(pasted.notes.text), "Shared note")
	testing.expect_value(t, len(pasted.shapes), 2)
	testing.expect_value(t, len(pasted.boxes), 1)
	testing.expect_value(t, string(pasted.boxes[0].field.text), "Box text")
	testing.expect(t, deck.picture_by_hash(&f2.doc, deck.picture_hash(png)) != nil)

	// Undo in window 2 removes the pasted slide in 1 step.
	testing.expect(t, undo_for_author(w2, PERSON))
	testing.expect_value(t, deck.slide_count(&f2.doc), 2)

	// Cut in window 1 copies slide 2 and deletes it in 1 undo step; Driver paste in window 2 keeps selection and takes 1 undo step.
	w1.selected = f1.a.slide
	window_canvas(w1)
	w1_hist = deck.history_len(&f1.doc)
	changed, handled = menu_context_action(w1, w1.menus.rows[1].items[int(Slide_Command.Cut)].info.id, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f1.doc), w1_hist + 1)
	testing.expect_value(t, deck.slide_count(&f1.doc), 1)
	testing.expect_value(t, w1.selected, f1.a.slide)
	testing.expect(t, undo_for_author(w1, PERSON))
	testing.expect_value(t, deck.slide_count(&f1.doc), 2)

	w2.selected = f2.b.slide
	window_canvas(w2)
	w2_hist = deck.history_len(&f2.doc)
	changed, handled = menu_context_action(w2, w2.menus.rows[0].items[int(Slide_Command.Paste)].info.id, .Driver)
	testing.expect(t, changed && handled)
	testing.expect_value(t, deck.history_len(&f2.doc), w2_hist + 1)
	testing.expect_value(t, w2.selected, f2.b.slide)
	order2, count2 = deck.slide_order(&f2.doc)
	testing.expect_value(t, count2, 3)
	testing.expect_value(t, order2[0], f2.a.slide)
	testing.expect_value(t, order2[2], f2.b.slide)
}
