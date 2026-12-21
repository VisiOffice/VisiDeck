#+test
package main

import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Minimal valid 1x1 PNG for picture naming tests.
SELECTION_TEST_PNG :: [?]u8{
	0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a,
	0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52,
	0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
	0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
	0xde, 0x00, 0x00, 0x00, 0x0c, 0x49, 0x44, 0x41,
	0x54, 0x08, 0xd7, 0x63, 0xf8, 0xcf, 0xc0, 0x00,
	0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xdd, 0x8d,
	0xb0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e,
	0x44, 0xae, 0x42, 0x60, 0x82,
}

selection_pane_rows_from_canvas :: proc(canvas: dagda.Canvas, out: []dagda.Canvas_Element) -> (n: int) {
	for el in canvas.elements {
		if el.info.role == ROLE_SELECTION_PANE_ROW && n < len(out) {
			out[n] = el
			n += 1
		}
	}
	return n
}

@(test)
test_selection_pane_object_display_names_and_stability :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window

	testing.expect_value(t, deck.FORMAT_VERSION, u32(10))

	s := deck.slide_by_id(&f.doc, w.selected)
	rect1, r1err := deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
	testing.expect_value(t, r1err, deck.Error.None)
	rect2, r2err := deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
	testing.expect_value(t, r2err, deck.Error.None)
	ell1, e1err := deck.insert_shape(&f.doc, s.id, default_shape(.Ellipse), PERSON)
	testing.expect_value(t, e1err, deck.Error.None)
	line1, l1err := deck.insert_shape(&f.doc, s.id, default_shape(.Line), PERSON)
	testing.expect_value(t, l1err, deck.Error.None)
	png := SELECTION_TEST_PNG
	pic_shape := default_shape(.Picture)
	pic_shape.image = deck.picture_hash(png[:])
	pic1, p1err := deck.insert_shape(&f.doc, s.id, pic_shape, PERSON, png[:], true)
	testing.expect_value(t, p1err, deck.Error.None)
	box1, b1err := deck.insert_text_box(&f.doc, s.id, {1_000_000, 1_000_000, 2_000_000, 800_000}, PERSON)
	testing.expect_value(t, b1err, deck.Error.None)
	box2, b2err := deck.insert_text_box(&f.doc, s.id, {4_000_000, 1_000_000, 2_000_000, 800_000}, PERSON)
	testing.expect_value(t, b2err, deck.Error.None)
	snap2, _ := deck.snapshot(&f.doc, box2)
	testing.expect(t, deck.commit(&f.doc, deck.target_of(snap2), "Quarterly summary notes for everyone", PERSON).changed)

	s = deck.slide_by_id(&f.doc, w.selected)
	buf: [64]u8
	testing.expect_value(t, object_display_name(s, deck.title_field(s).info.id, buf[:]), "Title")
	testing.expect_value(t, object_display_name(s, deck.body_field(s).info.id, buf[:]), "Body")
	testing.expect_value(t, object_display_name(s, rect1, buf[:]), "Rectangle 1")
	testing.expect_value(t, object_display_name(s, rect2, buf[:]), "Rectangle 2")
	testing.expect_value(t, object_display_name(s, ell1, buf[:]), "Ellipse 1")
	testing.expect_value(t, object_display_name(s, line1, buf[:]), "Line 1")
	testing.expect_value(t, object_display_name(s, pic1, buf[:]), "Picture 1")
	testing.expect_value(t, object_display_name(s, box1, buf[:]), "Text Box 1")
	testing.expect_value(t, object_display_name(s, box2, buf[:]), "Text Box 2: Quarterly summary…")

	// Open the Selection Pane and verify rows appear in front-to-back order.
	testing.expect(t, command_run(w, .Toggle_Selection_Pane, .Local))
	canvas := window_canvas(w)
	rows: [16]dagda.Canvas_Element
	n := selection_pane_rows_from_canvas(canvas, rows[:])
	testing.expect_value(t, n, 9)
	testing.expect_value(t, rows[0].info.id, box2 ~ w.selection_pane.mask)
	testing.expect_value(t, rows[1].info.id, box1 ~ w.selection_pane.mask)
	testing.expect_value(t, rows[2].info.id, pic1 ~ w.selection_pane.mask)
	testing.expect_value(t, rows[n - 1].info.id, deck.title_field(s).info.id ~ w.selection_pane.mask)

	// Reordering Rectangle 1 to front keeps its name "Rectangle 1" and ID stable.
	_, rev := deck.object_revision(&f.doc, rect1)
	testing.expect(t, deck.change_layer(&f.doc, {id = rect1, base_revision = rev}, deck.layer_count(s) - 1, PERSON).changed)
	canvas = window_canvas(w)
	n = selection_pane_rows_from_canvas(canvas, rows[:])
	testing.expect_value(t, n, 9)
	testing.expect_value(t, rows[0].info.id, rect1 ~ w.selection_pane.mask)
	testing.expect_value(t, rows[0].text, "Rectangle 1")

	// Blank layout with empty placeholders hides empty title/body from the pane.
	added, aerr := deck.add_slide(&f.doc, "", PERSON, .Blank)
	testing.expect_value(t, aerr, deck.Error.None)
	w.selected = added.slide
	canvas = window_canvas(w)
	testing.expect_value(t, selection_pane_rows_from_canvas(canvas, rows[:]), 0)
	found_empty := false
	for el in canvas.elements {
		if el.info.role == ROLE_SELECTION_PANE_EMPTY {
			found_empty = true
			testing.expect_value(t, el.text, "No objects")
		}
	}
	testing.expect(t, found_empty)
}

@(test)
test_selection_pane_toggle_layout_and_resize :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window

	testing.expect(t, !w.selection_pane.open)
	window_canvas(w)
	closed_slide := w.chrome.slide_rect
	testing.expect_value(t, w.chrome.selection_pane_rect.width, f32(0))
	testing.expect_value(t, w.menus.checks[len(deck.Theme) + 2].checked, Maybe(bool)(false))

	// Driver cannot toggle the user's window pane.
	testing.expect(t, !command_run(w, .Toggle_Selection_Pane, .Driver))
	testing.expect(t, !w.selection_pane.open)

	// Local toggle opens the pane, checks the View menu item, and refits the slide.
	testing.expect(t, command_run(w, .Toggle_Selection_Pane, .Local))
	testing.expect(t, w.selection_pane.open)
	window_canvas(w)
	open_slide := w.chrome.slide_rect
	pane_rect := w.chrome.selection_pane_rect
	testing.expect_value(t, w.menus.checks[len(deck.Theme) + 2].checked, Maybe(bool)(true))
	testing.expect(t, pane_rect.width >= SELECTION_PANE_MIN_WIDTH)
	testing.expect(t, open_slide.width < closed_slide.width)
	testing.expect(t, open_slide.x + open_slide.width <= w.chrome.selection_pane_div_rect.x)
	testing.expect(t, w.chrome.stage_rect.x + w.chrome.stage_rect.width <= pane_rect.x)

	// Resizing the split divider widens the pane and shrinks the slide further.
	orig_w := w.chrome.selection_pane_width
	div_mid := dagda.Point{
		w.chrome.selection_pane_div_rect.x + w.chrome.selection_pane_div_rect.width * 0.5,
		w.chrome.selection_pane_div_rect.y + 40,
	}
	testing.expect(t, chrome_split_pointer(w, {phase = .Press, has_target = true, target_id = w.selection_pane.divider_id, point = div_mid}))
	testing.expect(t, chrome_split_pointer(w, {phase = .Move, has_target = true, target_id = w.selection_pane.divider_id, point = {div_mid.x - 40, div_mid.y}}))
	testing.expect(t, chrome_split_pointer(w, {phase = .Release, has_target = true, target_id = w.selection_pane.divider_id, point = {div_mid.x - 40, div_mid.y}}))
	testing.expect_value(t, w.chrome.selection_pane_width, orig_w + 40)
	window_canvas(w)
	testing.expect(t, w.chrome.slide_rect.width < open_slide.width)

	// Slide Sorter hides the pane temporarily and restores it when returning.
	testing.expect(t, sorter_toggle(w))
	window_canvas(w)
	testing.expect(t, !w.chrome.selection_pane_shown)
	testing.expect(t, w.selection_pane.open)
	testing.expect(t, sorter_toggle(w))
	window_canvas(w)
	testing.expect(t, w.chrome.selection_pane_shown)

	// Close button closes the pane and restores original slide bounds.
	changed, handled := selection_pane_action(w, w.selection_pane.close_btn_id, .Local)
	testing.expect(t, handled && changed)
	testing.expect(t, !w.selection_pane.open)
	window_canvas(w)
	testing.expect_value(t, w.chrome.slide_rect, closed_slide)
}

@(test)
test_selection_pane_two_way_selection_and_multi_select :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window

	s := deck.slide_by_id(&f.doc, w.selected)
	rect1, _ := deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
	ell1, _ := deck.insert_shape(&f.doc, s.id, default_shape(.Ellipse), PERSON)
	testing.expect(t, command_run(w, .Toggle_Selection_Pane, .Local))
	window_canvas(w)

	// Display order: [ell1, rect1, body, title].
	row_ell := ell1 ~ w.selection_pane.mask
	row_rect := rect1 ~ w.selection_pane.mask
	row_body := deck.body_field(s).info.id ~ w.selection_pane.mask
	row_title := deck.title_field(s).info.id ~ w.selection_pane.mask

	// Plain click selects one object on canvas.
	w.selection_pane.test_mods = sdlhost.Key_Mods{}
	testing.expect(t, selection_pane_pointer(w, {phase = .Press, has_target = true, target_id = row_rect, point = {1000, 140}}))
	testing.expect(t, selection_pane_pointer(w, {phase = .Release, has_target = true, target_id = row_rect, point = {1000, 140}}))
	testing.expect_value(t, w.box.selected, rect1)
	testing.expect_value(t, len(selected_objects(w)), 1)

	// Immediately following Activate from the same click does not double-toggle.
	act_changed, act_handled := selection_pane_action(w, row_rect, .Local)
	testing.expect(t, act_handled && !act_changed)
	testing.expect_value(t, w.box.selected, rect1)

	// Ctrl-click adds Title to selection, then Ctrl-click again removes Rectangle 1.
	w.selection_pane.test_mods = sdlhost.Key_Mods{.Ctrl}
	testing.expect(t, selection_pane_pointer(w, {phase = .Press, has_target = true, target_id = row_title, point = {1000, 200}}))
	testing.expect(t, selection_pane_pointer(w, {phase = .Release, has_target = true, target_id = row_title, point = {1000, 200}}))
	testing.expect_value(t, len(selected_objects(w)), 2)
	testing.expect(t, object_selected(w, rect1) && object_selected(w, deck.title_field(s).info.id))

	testing.expect(t, selection_pane_pointer(w, {phase = .Press, has_target = true, target_id = row_rect, point = {1000, 140}}))
	testing.expect(t, selection_pane_pointer(w, {phase = .Release, has_target = true, target_id = row_rect, point = {1000, 140}}))
	testing.expect_value(t, len(selected_objects(w)), 1)
	testing.expect(t, !object_selected(w, rect1) && object_selected(w, deck.title_field(s).info.id))

	// Shift-click from Ellipse 1 to Body selects contiguous rows [ell1, rect1, body].
	w.selection_pane.test_mods = sdlhost.Key_Mods{}
	testing.expect(t, selection_pane_select_object(w, ell1, {}))
	w.selection_pane.test_mods = sdlhost.Key_Mods{.Shift}
	testing.expect(t, selection_pane_pointer(w, {phase = .Press, has_target = true, target_id = row_body, point = {1000, 170}}))
	testing.expect(t, selection_pane_pointer(w, {phase = .Release, has_target = true, target_id = row_body, point = {1000, 170}}))
	testing.expect_value(t, len(selected_objects(w)), 3)
	testing.expect(t, object_selected(w, ell1) && object_selected(w, rect1) && object_selected(w, deck.body_field(s).info.id))
	testing.expect(t, !object_selected(w, deck.title_field(s).info.id))
	w.selection_pane.test_mods = nil

	// Canvas selection and text editing reflect in row button highlight styles.
	select_frame(w, 0, true)
	w.format.selection = {active = true, id = deck.body_field(s).info.id}
	window_canvas(w)
	body_highlighted := false
	ell_highlighted := false
	for bs in w.chrome.button_styles[:w.chrome.button_styles_used] {
		if bs.id == row_body { body_highlighted = bs.style.fill == w.chrome.tokens.selection }
		if bs.id == row_ell { ell_highlighted = bs.style.fill == w.chrome.tokens.selection }
	}
	testing.expect(t, body_highlighted)
	testing.expect(t, !ell_highlighted)
}

@(test)
test_selection_pane_drag_and_keyboard_reorder_with_undo :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window

	s := deck.slide_by_id(&f.doc, w.selected)
	rect1, _ := deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
	ell1, _ := deck.insert_shape(&f.doc, s.id, default_shape(.Ellipse), PERSON)
	testing.expect(t, command_run(w, .Toggle_Selection_Pane, .Local))
	window_canvas(w)

	// Initial display order (front -> back): [ell1, rect1, body, title].
	s = deck.slide_by_id(&f.doc, w.selected)
	vis: [8]dagda.Object_Id
	testing.expect_value(t, selection_pane_visible_objects(s, vis[:]), 4)
	testing.expect_value(t, vis[0], ell1)
	testing.expect_value(t, vis[3], deck.title_field(s).info.id)

	// Drag Title (bottom row) to top of list (gap 0) -> 1 undo step.
	depth_before := deck.history_len(&f.doc)
	vp := w.selection_pane.list_rect
	step := w.selection_pane.row_step
	row_title := deck.title_field(s).info.id ~ w.selection_pane.mask
	press_pt := dagda.Point{vp.x + 40, vp.y + 3 * step + 10}
	drop_pt := dagda.Point{vp.x + 40, vp.y + 2}
	testing.expect(t, selection_pane_pointer(w, {phase = .Press, has_target = true, target_id = row_title, point = press_pt}))
	testing.expect(t, selection_pane_pointer(w, {phase = .Move, has_target = true, target_id = row_title, point = drop_pt}))
	testing.expect(t, w.selection_pane.drag.moving)
	testing.expect_value(t, w.selection_pane.drag.gap, 0)
	testing.expect(t, selection_pane_pointer(w, {phase = .Release, has_target = true, target_id = row_title, point = drop_pt}))

	s = deck.slide_by_id(&f.doc, w.selected)
	testing.expect_value(t, deck.history_len(&f.doc), depth_before + 1)
	testing.expect_value(t, selection_pane_visible_objects(s, vis[:]), 4)
	testing.expect_value(t, vis[0], deck.title_field(s).info.id)
	testing.expect_value(t, vis[1], ell1)
	testing.expect_value(t, w.box.selected, deck.title_field(s).info.id)

	// Undo reverses the drag in one step; Redo reapplies it.
	testing.expect(t, undo_for_author(w, PERSON))
	s = deck.slide_by_id(&f.doc, w.selected)
	testing.expect_value(t, selection_pane_visible_objects(s, vis[:]), 4)
	testing.expect_value(t, vis[0], ell1)
	testing.expect_value(t, vis[3], deck.title_field(s).info.id)

	testing.expect(t, redo_for_author(w, PERSON))
	s = deck.slide_by_id(&f.doc, w.selected)
	testing.expect_value(t, selection_pane_visible_objects(s, vis[:]), 4)
	testing.expect_value(t, vis[0], deck.title_field(s).info.id)

	// Escape (.Cancel) during drag leaves order unchanged.
	rev_before := f.doc.revision
	testing.expect(t, selection_pane_pointer(w, {phase = .Press, has_target = true, target_id = row_title, point = drop_pt}))
	testing.expect(t, selection_pane_pointer(w, {phase = .Move, has_target = true, target_id = row_title, point = press_pt}))
	testing.expect(t, selection_pane_pointer(w, {phase = .Cancel, has_target = true, target_id = row_title, point = press_pt}))
	testing.expect_value(t, f.doc.revision, rev_before)
	testing.expect(t, !w.selection_pane.drag.moving)

	// Keyboard Alt+Down / Alt+Up and Move Up/Down buttons reorder 1 step each.
	// Title is at index 0: cannot move up, can move down.
	testing.expect(t, !selection_pane_can_reorder(w, -1))
	testing.expect(t, selection_pane_can_reorder(w, +1))
	depth_before = deck.history_len(&f.doc)
	testing.expect(t, keyboard_action(w, {name = "selection_pane.move_down", source = .Key, origin = .Local}))
	testing.expect_value(t, deck.history_len(&f.doc), depth_before + 1)
	s = deck.slide_by_id(&f.doc, w.selected)
	testing.expect_value(t, selection_pane_visible_objects(s, vis[:]), 4)
	testing.expect_value(t, vis[0], ell1)
	testing.expect_value(t, vis[1], deck.title_field(s).info.id)

	// Move Up button restores Title to index 0.
	changed, handled := selection_pane_action(w, w.selection_pane.up_btn_id, .Local)
	testing.expect(t, handled && changed)
	s = deck.slide_by_id(&f.doc, w.selected)
	testing.expect_value(t, selection_pane_visible_objects(s, vis[:]), 4)
	testing.expect_value(t, vis[0], deck.title_field(s).info.id)

	// Collaborator/agent edits are reflected in the pane on the next frame.
	collab := deck.Actor{author = 9, origin = .Agent}
	line1, _ := deck.insert_shape(&f.doc, s.id, default_shape(.Line), collab)
	canvas := window_canvas(w)
	rows: [16]dagda.Canvas_Element
	testing.expect_value(t, selection_pane_rows_from_canvas(canvas, rows[:]), 5)
	testing.expect_value(t, rows[0].info.id, line1 ~ w.selection_pane.mask)
	testing.expect_value(t, rows[0].text, "Line 1")
}

@(test)
test_edit_select_all_and_select_objects :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window

	s := deck.slide_by_id(&f.doc, w.selected)
	rect1, _ := deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
	window_canvas(w)

	// Edit > Select submenu exists with All and Objects items.
	app := window_app(w)
	found_sub := false
	for sub in app.submenus {
		if sub.item_id == w.selection_pane.select_menu_id {
			found_sub = true
			testing.expect_value(t, len(sub.items), 2)
			testing.expect_value(t, sub.items[0].info.role, ROLE_SELECT_ALL)
			testing.expect_value(t, sub.items[0].text, "All")
			testing.expect(t, sub.items[0].enabled)
			testing.expect_value(t, sub.items[1].info.role, ROLE_SELECT_OBJECTS)
			testing.expect_value(t, sub.items[1].text, "Objects")
			testing.expect(t, sub.items[1].enabled)
			break
		}
	}
	testing.expect(t, found_sub)

	// Both actions are registered in App.actions for the command palette.
	has_all, has_objs := false, false
	for a in app.actions {
		if a.name == "object.select_all" && !a.disabled { has_all = true }
		if a.name == "object.select_objects" && !a.disabled { has_objs = true }
	}
	testing.expect(t, has_all && has_objs)

	// Select All selects every visible object on the slide (Title, Body, Rectangle 1).
	testing.expect(t, keyboard_action(w, {name = "object.select_all", source = .Palette, origin = .Local}))
	testing.expect_value(t, len(selected_objects(w)), 3)
	testing.expect(t, object_selected(w, deck.title_field(s).info.id) && object_selected(w, deck.body_field(s).info.id) && object_selected(w, rect1))

	// Select Objects leaves any active text edit and selects every visible object.
	select_frame(w, 0, true)
	headline := headline_id(w, deck.title_field(s).info.id)
	w.format.selection = {active = true, id = headline}
	testing.expect(t, keyboard_action(w, {name = "object.select_objects", source = .Palette, origin = .Local}))
	testing.expect_value(t, w.box.ending_edit, headline)
	testing.expect_value(t, len(selected_objects(w)), 3)
	testing.expect(t, object_selected(w, deck.title_field(s).info.id) && object_selected(w, deck.body_field(s).info.id) && object_selected(w, rect1))

	// Empty Blank slide disables both Select All and Select Objects.
	blank, _ := deck.add_slide(&f.doc, "", PERSON, .Blank)
	w.selected = blank.slide
	w.format.selection = {}
	window_canvas(w)
	testing.expect(t, !w.selection_pane.select_items[0].enabled)
	testing.expect(t, !w.selection_pane.select_items[1].enabled)
	testing.expect(t, !keyboard_action(w, {name = "object.select_all", source = .Palette, origin = .Local}))
	testing.expect(t, !keyboard_action(w, {name = "object.select_objects", source = .Palette, origin = .Local}))
}

@(test)
test_selection_pane_f6_and_keyboard_navigation :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window

	s := deck.slide_by_id(&f.doc, w.selected)
	rect1, _ := deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
	testing.expect(t, command_run(w, .Toggle_Selection_Pane, .Local))
	testing.expect(t, command_run(w, .Toggle_Notes, .Local))
	window_canvas(w)

	// Focus scope slot is registered as a vertical .Toolbar for Tab/arrow reachability.
	scope := w.chrome.scopes[SELECTION_PANE_SCOPE_INDEX]
	testing.expect_value(t, scope.id, w.selection_pane.list_scope_id)
	testing.expect_value(t, scope.role, ROLE_SELECTION_PANE_LIST)
	testing.expect_value(t, scope.kind, dagda.Focus_Scope_Kind.Toolbar)
	testing.expect(t, scope.axis == .Vertical)
	testing.expect_value(t, len(scope.members), 3)

	// F6 cycles Canvas -> Notes -> Selection Pane -> Rail -> Canvas.
	testing.expect_value(t, current_editor_region(w), Editor_Region.Canvas)
	testing.expect(t, keyboard_action(w, {name = "region.next", source = .Key, origin = .Local}))
	// Simulate host moving text focus to Notes.
	notes, _ := deck.find_notes(&f.doc, w.selected)
	w.format.selection = {active = true, id = notes.object.id}
	testing.expect_value(t, current_editor_region(w), Editor_Region.Notes)

	testing.expect(t, keyboard_action(w, {name = "region.next", source = .Key, origin = .Local}))
	w.format.selection = {}
	// Simulate host honoring sdlhost.request_focus(list_scope_id) -> initial row (rect1).
	row_rect := rect1 ~ w.selection_pane.mask
	row_body := deck.body_field(s).info.id ~ w.selection_pane.mask
	row_title := deck.title_field(s).info.id ~ w.selection_pane.mask
	testing.expect(t, window_focus_change(w, {id = row_rect, entered = true}))
	testing.expect_value(t, current_editor_region(w), Editor_Region.Selection_Pane)
	testing.expect_value(t, w.selection_pane.cursor, rect1) // top (front-most) row

	// Dagda's .Toolbar scope moves focus on Up/Down and activates on Enter/Space.
	testing.expect(t, window_focus_change(w, {id = row_body, entered = true}))
	testing.expect_value(t, w.selection_pane.cursor, deck.body_field(s).info.id)
	changed, handled := selection_pane_action(w, row_body, .Local)
	testing.expect(t, handled && changed)
	testing.expect_value(t, w.box.selected, deck.body_field(s).info.id)

	// Ctrl+Space toggles multi-select on the focused row; Shift+Space extends range
	// (both via keymap actions and via Space activation with modifier state).
	testing.expect(t, window_focus_change(w, {id = row_title, entered = true}))
	testing.expect_value(t, w.selection_pane.cursor, deck.title_field(s).info.id)
	testing.expect(t, keyboard_action(w, {name = "selection_pane.toggle_select", source = .Key, origin = .Local}))
	testing.expect_value(t, len(selected_objects(w)), 2)
	testing.expect(t, object_selected(w, deck.body_field(s).info.id) && object_selected(w, deck.title_field(s).info.id))
	w.selection_pane.test_mods = sdlhost.Key_Mods{.Ctrl}
	act_c, act_h := selection_pane_action(w, row_title, .Local)
	testing.expect(t, act_h && act_c)
	testing.expect_value(t, len(selected_objects(w)), 1)
	w.selection_pane.test_mods = sdlhost.Key_Mods{.Shift}
	act_c, act_h = selection_pane_action(w, row_body, .Local)
	testing.expect(t, act_h && act_c)
	testing.expect_value(t, len(selected_objects(w)), 2)
	w.selection_pane.test_mods = nil

	// Alt+Up reorders Title up past Body in one undo step.
	depth := deck.history_len(&f.doc)
	testing.expect(t, keyboard_action(w, {name = "selection_pane.move_up", source = .Key, origin = .Local}))
	testing.expect_value(t, deck.history_len(&f.doc), depth + 1)
	s = deck.slide_by_id(&f.doc, w.selected)
	vis: [8]dagda.Object_Id
	testing.expect_value(t, selection_pane_visible_objects(s, vis[:]), 3)
	testing.expect_value(t, vis[1], deck.title_field(s).info.id)
	testing.expect_value(t, vis[2], deck.body_field(s).info.id)

	// Shift+Down extends selection from the focused row.
	testing.expect(t, selection_pane_select_object(w, rect1, {}))
	testing.expect(t, window_focus_change(w, {id = row_rect, entered = true}))
	testing.expect(t, navigation_key(w, .Down, {.Shift}, false, .Local))
	testing.expect_value(t, len(selected_objects(w)), 2)
	testing.expect(t, object_selected(w, rect1) && object_selected(w, deck.title_field(s).info.id))

	// Next F6 goes to Rail (blurs Selection Pane); Shift+F6 returns; Escape goes to Canvas.
	testing.expect(t, keyboard_action(w, {name = "region.next", source = .Key, origin = .Local}))
	testing.expect_value(t, current_editor_region(w), Editor_Region.Rail)
	testing.expect(t, w.thumbs.navigating)

	testing.expect(t, keyboard_action(w, {name = "region.previous", source = .Key, origin = .Local}))
	testing.expect(t, window_focus_change(w, {id = row_rect, entered = true}))
	testing.expect_value(t, current_editor_region(w), Editor_Region.Selection_Pane)

	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect_value(t, current_editor_region(w), Editor_Region.Canvas)
	testing.expect(t, w.keyboard.canvas_active)
}
