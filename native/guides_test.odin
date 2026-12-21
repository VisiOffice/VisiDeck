#+test
package main

import "core:math"
import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

@(private="file")
element_index :: proc(w: ^Window, role: string) -> int {
	canvas := window_canvas(w)
	for el, i in canvas.elements {
		if el.info.role == role { return i }
	}
	return -1
}

@(private="file")
role_count :: proc(w: ^Window, role: string) -> (n: int) {
	canvas := window_canvas(w)
	for el in canvas.elements { if el.info.role == role { n += 1 } }
	return
}

@(test)
test_grid_and_guides_are_view_state_and_unused_draw_nothing :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.saved_revision = f.doc.revision
	testing.expect_value(t, role_count(w, ROLE_GRID_LINE), 0)
	testing.expect_value(t, role_count(w, ROLE_GUIDE), 0)
	testing.expect_value(t, role_count(w, ROLE_GUIDE_HANDLE), 0)

	// Showing the grid changes the view, not the document.
	testing.expect(t, command_run(w, .Show_Grid, .Local))
	testing.expect(t, role_count(w, ROLE_GRID_LINE) > 0)
	testing.expect(t, !window_is_dirty(w))
	testing.expect_value(t, deck.history_len(&f.doc), 0)
	// A driver may not change the person's view.
	testing.expect(t, !command_run(w, .Show_Grid, .Driver))
	testing.expect(t, w.guides.show_grid)
	testing.expect(t, !command_run(w, .Show_Guides, .Driver))

	// Half-inch default: 26 columns and 14 rows inside a 13.33 x 7.5 in slide.
	testing.expect_value(t, role_count(w, ROLE_GRID_LINE), 26 + 14)
	// A spacing choice is a document change of one step; it keeps the grid shown.
	inch := w.guides.ids[GUIDE_ID_SPACING + 2]
	changed, handled := menu_action(w, inch, .Local)
	testing.expect(t, changed && handled)
	testing.expect_value(t, f.doc.grid_spacing, 914_400)
	testing.expect_value(t, role_count(w, ROLE_GRID_LINE), 13 + 7)
	testing.expect(t, window_is_dirty(w))
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, f.doc.grid_spacing, 0)

	testing.expect(t, command_run(w, .Show_Grid, .Local))
	testing.expect_value(t, role_count(w, ROLE_GRID_LINE), 0)
}

@(test)
test_guides_add_drag_remove_and_undo :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect(t, command_run(w, .Add_Vertical_Guide, .Local))
	testing.expect(t, command_run(w, .Add_Horizontal_Guide, .Driver))
	testing.expect_value(t, len(f.doc.guides), 2)
	testing.expect_value(t, f.doc.guides[0], deck.Guide{.Vertical, deck.SLIDE_WIDTH_EMU / 2})
	testing.expect_value(t, f.doc.guides[1], deck.Guide{.Horizontal, deck.SLIDE_HEIGHT_EMU / 2})
	testing.expect_value(t, deck.history_len(&f.doc), 2)
	testing.expect_value(t, role_count(w, ROLE_GUIDE), 2)
	testing.expect_value(t, role_count(w, ROLE_GUIDE_HANDLE), 2)

	// Hiding guides is view state; the deck keeps them.
	testing.expect(t, command_run(w, .Show_Guides, .Local))
	testing.expect_value(t, role_count(w, ROLE_GUIDE), 0)
	testing.expect_value(t, len(f.doc.guides), 2)
	testing.expect(t, command_run(w, .Show_Guides, .Local))

	// Drag the vertical guide a quarter of the slide to the left.
	_ = window_canvas(w)
	sheet := editor_slide_bounds(w)
	handle := w.guides.ids[GUIDE_ID_HANDLE + 0]
	shape, ok := guide_pointer_shape(w, handle)
	testing.expect(t, ok)
	testing.expect_value(t, shape, sdlhost.Pointer_Shape.Resize_EW)
	mid := dagda.Point{sheet.x + sheet.width / 2, sheet.y + sheet.height / 3}
	to := dagda.Point{sheet.x + sheet.width / 4, mid.y}
	testing.expect(t, window_pointer(w, {phase = .Press, has_target = true, target_id = handle, point = mid}))
	testing.expect(t, window_pointer(w, {phase = .Move, has_target = true, target_id = handle, point = to}))
	// While dragging, the position is shown beside the guide.
	canvas := window_canvas(w)
	readout := ""
	for el in canvas.elements { if el.info.role == ROLE_GUIDE_POSITION { readout = el.text } }
	testing.expect_value(t, readout, "3.33 in")
	testing.expect_value(t, f.doc.guides[0].position, deck.SLIDE_WIDTH_EMU / 2)
	testing.expect(t, window_pointer(w, {phase = .Release, has_target = true, target_id = handle, point = to}))
	testing.expect_value(t, f.doc.guides[0].orientation, deck.Guide_Orientation.Vertical)
	testing.expect(t, abs(f.doc.guides[0].position - deck.SLIDE_WIDTH_EMU / 4) < 20_000)
	testing.expect_value(t, deck.history_len(&f.doc), 3)
	testing.expect_value(t, role_count(w, ROLE_GUIDE_POSITION), 0)

	// Dragging the horizontal guide off the slide removes it in one step.
	_ = window_canvas(w)
	handle = w.guides.ids[GUIDE_ID_HANDLE + 1]
	press := dagda.Point{sheet.x + 20, sheet.y + sheet.height / 2}
	gone := dagda.Point{press.x, sheet.y + sheet.height + 30}
	testing.expect(t, window_pointer(w, {phase = .Press, has_target = true, target_id = handle, point = press}))
	testing.expect(t, window_pointer(w, {phase = .Move, has_target = true, target_id = handle, point = gone}))
	canvas = window_canvas(w)
	for el in canvas.elements { if el.info.role == ROLE_GUIDE_POSITION { readout = el.text } }
	testing.expect_value(t, readout, "Remove guide")
	testing.expect(t, window_pointer(w, {phase = .Release, has_target = false, point = gone}))
	testing.expect_value(t, len(f.doc.guides), 1)
	testing.expect_value(t, deck.history_len(&f.doc), 4)

	// Undo puts it back, then the move goes back.
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, len(f.doc.guides), 2)
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, f.doc.guides[0].position, deck.SLIDE_WIDTH_EMU / 2)

	// A cancelled drag changes nothing.
	_ = window_canvas(w)
	handle = w.guides.ids[GUIDE_ID_HANDLE + 0]
	testing.expect(t, window_pointer(w, {phase = .Press, has_target = true, target_id = handle, point = mid}))
	testing.expect(t, window_pointer(w, {phase = .Move, has_target = true, target_id = handle, point = to}))
	testing.expect(t, window_pointer(w, {phase = .Cancel}))
	testing.expect_value(t, f.doc.guides[0].position, deck.SLIDE_WIDTH_EMU / 2)
	testing.expect_value(t, deck.history_len(&f.doc), 2)
}

@(test)
test_guides_sit_behind_selection_frames_and_out_of_present :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect(t, command_run(w, .Add_Vertical_Guide, .Local))
	testing.expect(t, command_run(w, .Show_Grid, .Local))
	s := deck.slide_by_id(&f.doc, w.selected)
	select_frame(w, deck.body_field(s).info.id)
	guide := element_index(w, ROLE_GUIDE)
	grid := element_index(w, ROLE_GRID_LINE)
	frame := element_index(w, "box.frame")
	testing.expect(t, guide >= 0 && grid >= 0 && frame >= 0)
	testing.expect(t, grid < frame && guide < frame)
	// Grid lines and guides never take a click from what lies under them.
	canvas := window_canvas(w)
	for el in canvas.elements {
		if el.info.role == ROLE_GRID_LINE || el.info.role == ROLE_GUIDE {
			testing.expect_value(t, el.kind, dagda.Element_Kind.Frame)
		}
	}

	testing.expect(t, command_run(w, .Present, .Local))
	testing.expect_value(t, role_count(w, ROLE_GUIDE), 0)
	testing.expect_value(t, role_count(w, ROLE_GRID_LINE), 0)
	testing.expect(t, present_exit(w))
	testing.expect(t, command_run(w, .Slide_Sorter, .Local))
	testing.expect_value(t, role_count(w, ROLE_GUIDE), 0)
	testing.expect_value(t, role_count(w, ROLE_GRID_LINE), 0)
}

@(test)
test_guides_draw_on_device_pixels :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect(t, command_run(w, .Add_Vertical_Guide, .Local))
	testing.expect(t, command_run(w, .Add_Horizontal_Guide, .Local))
	testing.expect(t, command_run(w, .Show_Grid, .Local))
	for scale in ([3]f32{1, 1.5, 2}) {
		w.chrome.device_scale_override = scale
		canvas := window_canvas(w)
		lines := 0
		for el in canvas.elements {
			if el.info.role != ROLE_GUIDE && el.info.role != ROLE_GRID_LINE { continue }
			b := el.bounds
			thin, at := b.width, b.x
			if b.height < b.width { thin, at = b.height, b.y }
			testing.expectf(t, abs(thin * scale - 1) < 1e-3, "%v line is one device pixel at %vx", el.info.role, scale)
			testing.expectf(t, abs(at * scale - math.round(at * scale)) < 1e-3, "%v line on a device pixel at %vx", el.info.role, scale)
			lines += 1
		}
		testing.expect(t, lines > 2)
	}
}

@(test)
test_guides_menus_and_canvas_menu_share_items :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	_ = window_canvas(w)
	app := window_app(w)
	view := app.submenus[GRID_SUBMENU_INDEX]
	testing.expect_value(t, view.item_id, command_id(w, .Grid_Guides)^)
	want := [?]Command{.Show_Grid, .Show_Guides, .Grid_Spacing, .Add_Vertical_Guide, .Add_Horizontal_Guide}
	testing.expect_value(t, len(view.items), len(want))
	for c, i in want { testing.expect_value(t, view.items[i].info.id, command_id(w, c)^) }
	canvas_sub := app.submenus[GRID_CANVAS_SUBMENU_INDEX]
	testing.expect_value(t, canvas_sub.item_id, w.menus.objects.slide_items[int(Slide_Menu_Action.Grid_Guides_Menu)].info.id)
	testing.expect_value(t, raw_data(canvas_sub.items), raw_data(view.items))
	spacing := app.submenus[GRID_SPACING_SUBMENU_INDEX]
	testing.expect_value(t, spacing.item_id, command_id(w, .Grid_Spacing)^)
	testing.expect_value(t, len(spacing.items), len(GRID_SPACINGS))
	checked := 0
	for c in app.menu_checks {
		for item in spacing.items {
			if c.id == item.info.id && (c.checked.? or_else false) { checked += 1 }
		}
	}
	testing.expect_value(t, checked, 1) // the default half inch
	// A full deck of guides takes no more.
	for _ in 0 ..< deck.MAX_GUIDES { deck.add_guide(&f.doc, .Vertical, 0, PERSON) }
	_ = window_canvas(w)
	testing.expect(t, !command_available(w, .Add_Vertical_Guide))
	testing.expect_value(t, role_count(w, ROLE_GUIDE), deck.MAX_GUIDES)
	// Every guide, handle and grid line has an ID of its own.
	testing.expect(t, command_run(w, .Show_Grid, .Local))
	resolved := frame(t, &f)
	dagda.frame_destroy(&resolved)
}
