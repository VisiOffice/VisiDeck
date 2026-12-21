#+test
package main

import "core:testing"
import "dagda:dagda"
import deck "../deck"

@(private = "file")
SHAPE_COMMANDS :: [?]Command{.Rounded_Rectangle, .Triangle, .Right_Arrow, .Left_Arrow, .Up_Arrow, .Down_Arrow, .Chevron, .Star, .Callout}

@(private = "file")
element_of :: proc(c: dagda.Canvas, id: dagda.Object_Id) -> (dagda.Canvas_Element, bool) {
	for el in c.elements {
		if el.info.id == id { return el, true }
	}
	return {}, false
}

@(private = "file")
element_with_role :: proc(c: dagda.Canvas, role: string) -> (dagda.Canvas_Element, bool) {
	for el in c.elements {
		if el.info.role == role { return el, true }
	}
	return {}, false
}

@(private = "file")
path_points :: proc(w: ^Window, id: dagda.Object_Id) -> int {
	for e in w.shape_paths.entries[:w.shape_paths.used] {
		if e.id == id { return len(e.points) }
	}
	return 0
}

// Insert > Shapes (#53): the submenu offers each preset; choosing one
// inserts it selected, as one undo step, drawn as its outline in the
// editor and in the slide's thumbnail.
@(test)
test_shapes_submenu_inserts_every_preset :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)
	menus := COMMAND_MENU
	testing.expect_value(t, menus[.Shapes_Menu], Menu.Insert)
	testing.expect_value(t, command_menu_text(w, .Shapes_Menu), "Shapes")
	sub := w.menus.objects.submenus[SHAPES_SUBMENU_INDEX]
	testing.expect_value(t, sub.item_id, command_id(w, .Shapes_Menu)^)
	testing.expect_value(t, len(sub.items), len(SHAPE_COMMANDS))
	if len(sub.items) > 8 { testing.expect_value(t, sub.items[8].text, "Speech Bubble") }

	for command in SHAPE_COMMANDS {
		testing.expect(t, command_available(w, command))
		depth := deck.history_len(w.doc)
		testing.expect(t, command_run(w, command, .Local))
		testing.expect_value(t, deck.history_len(w.doc), depth + 1)
		id := w.box.selected
		_, sh, _ := deck.find_shape(w.doc, id)
		if !testing.expect(t, sh != nil) { continue }
		testing.expect_value(t, sh.kind, deck.Shape_Kind.Rectangle)
		testing.expect_value(t, sh.geometry, shapes_command_geometry(command))
		c := window_canvas(w)
		// The shape's own element stays its rectangle; its outline is drawn
		// right under it.
		el, found := element_of(c, id)
		testing.expect(t, found && el.kind == .Rectangle)
		if command == .Rounded_Rectangle {
			// Its corners are the rectangle's own.
			testing.expect(t, sh.corner_radius > 0)
			continue
		}
		outline, drawn := element_of(c, shape_path_view_id(w, id))
		testing.expect(t, drawn && outline.kind == .Path && outline.info.role == ROLE_SHAPE_OUTLINE)
		testing.expect(t, path_points(w, outline.info.id) >= 3)
		thumb, shown := element_of(c, id ~ w.thumbs.mask)
		testing.expect(t, shown && thumb.kind == .Path)
		testing.expect(t, path_points(w, thumb.info.id) >= 3)
	}
}

// Dragging a preset's yellow handle previews the change, then commits it
// as one undo step; a cancelled drag and a locked shape change nothing.
@(test)
test_adjust_handle_drag_is_one_undo_step :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)
	testing.expect(t, command_run(w, .Triangle, .Local))
	id := w.box.selected
	c := window_canvas(w)
	handle, found := element_with_role(c, ROLE_ADJUST_HANDLE)
	if !testing.expect(t, found) { return }
	at := dagda.Point{handle.bounds.x + handle.bounds.width / 2, handle.bounds.y + handle.bounds.height / 2}
	sheet := editor_slide_bounds(w)
	to := dagda.Point{at.x - sheet.width * 0.05, at.y}
	depth := deck.history_len(w.doc)

	window_pointer(w, {phase = .Press, has_target = true, target_id = handle.info.id, point = at})
	window_pointer(w, {phase = .Move, point = to})
	_, sh, _ := deck.find_shape(w.doc, id)
	testing.expect_value(t, sh.adjust[0], i32(50000))
	testing.expect(t, w.adjust.dragging && w.adjust.preview.adjust[0] < 50000)
	window_canvas(w)
	window_pointer(w, {phase = .Release, point = to})
	_, sh, _ = deck.find_shape(w.doc, id)
	testing.expect(t, sh.adjust[0] < 40000 && sh.adjust[0] > 10000)
	testing.expect_value(t, deck.history_len(w.doc), depth + 1)
	testing.expect_value(t, deck.undo(w.doc, PERSON).err, deck.Error.None)
	_, sh, _ = deck.find_shape(w.doc, id)
	testing.expect_value(t, sh.adjust[0], i32(50000))

	// A cancelled drag leaves the shape as it was.
	window_canvas(w)
	window_pointer(w, {phase = .Press, has_target = true, target_id = handle.info.id, point = at})
	window_pointer(w, {phase = .Move, point = to})
	window_pointer(w, {phase = .Cancel, point = to})
	_, sh, _ = deck.find_shape(w.doc, id)
	testing.expect_value(t, sh.adjust[0], i32(50000))

	// A locked shape shows no handle.
	_, sh, _ = deck.find_shape(w.doc, id)
	testing.expect(t, deck.set_object_locked(w.doc, {sh.id, sh.revision}, true, PERSON).changed)
	c = window_canvas(w)
	_, found = element_with_role(c, ROLE_ADJUST_HANDLE)
	testing.expect(t, !found)
	testing.expect(t, !adjust_hit(w, at))
}

// Present draws a preset as its outline, as PNG export and Presenter View
// do through the same slide builder.
@(test)
test_present_draws_presets_as_paths :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)
	testing.expect(t, command_run(w, .Star, .Local))
	id := w.box.selected
	order, _ := deck.slide_order(w.doc)
	testing.expect(t, present_enter(w, order[0]))
	c := window_canvas(w)
	el, found := element_of(c, id)
	testing.expect(t, found && el.kind == .Path)
	testing.expect_value(t, path_points(w, id), 10)
	_ = present_exit(w)
}
