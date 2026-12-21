#+test
package main

import "core:testing"
import "dagda:dagda"
import deck "../deck"

@(private = "file")
find_canvas_element :: proc(canvas: dagda.Canvas, id: dagda.Object_Id) -> (dagda.Canvas_Element, bool) {
	for el in canvas.elements { if el.info.id == id { return el, true } }
	return {}, false
}

@(private = "file")
label_style_for :: proc(w: ^Window, id: dagda.Object_Id) -> (dagda.Label_Style, bool) {
	for entry in w.label_styles { if entry.id == id { return entry.style, true } }
	return {}, false
}

@(private = "file")
is_editable :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	for e in w.editable { if e == id { return true } }
	return false
}

@(test)
test_shape_text_edit_escape_move_and_undo :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	_ = window_canvas(w)
	testing.expect(t, shape_command(w, .Ellipse, PERSON))
	id := w.box.selected
	_, sh, _ := deck.find_shape(w.doc, id)
	testing.expect(t, sh != nil && sh.kind == .Ellipse)
	_ = window_canvas(w)
	view := shape_text_view_id(w, id)
	testing.expect(t, view != id && view != 0)

	// A shape without text draws no label and is no text target.
	canvas := window_canvas(w)
	_, shown := find_canvas_element(canvas, view)
	testing.expect(t, !shown)
	testing.expect(t, !is_editable(w, view))

	// Enter on the selected shape opens its text for editing.
	testing.expect(t, navigation_key(w, .Enter, {}, false, .Local))
	testing.expect_value(t, w.shape_text.editing, id)
	testing.expect(t, is_editable(w, view))
	canvas = window_canvas(w)
	label, found := find_canvas_element(canvas, view)
	testing.expect(t, found)
	testing.expect_value(t, label.kind, dagda.Element_Kind.Label)
	testing.expect_value(t, label.info.role, deck.ROLE_SHAPE_TEXT)
	// The label sits inside the ellipse's inner rectangle.
	shape_el, _ := find_canvas_element(canvas, id)
	testing.expect(t, label.bounds.x > shape_el.bounds.x && label.bounds.x + label.bounds.width < shape_el.bounds.x + shape_el.bounds.width)
	testing.expect(t, label.bounds.y >= shape_el.bounds.y && label.bounds.y + label.bounds.height <= shape_el.bounds.y + shape_el.bounds.height)

	// Typing commits to the shape as the person.
	_ = editor_text_selection(w, {id = view, active = true})
	testing.expect(t, window_commit(w, view, "Hello"))
	_, sh, _ = deck.find_shape(w.doc, id)
	testing.expect_value(t, string(sh.text.text), "Hello")
	_ = editor_text_selection(w, {id = view, active = true, anchor = 5, caret = 5})

	// Format commands reach the shape's text.
	_ = editor_text_selection(w, {id = view, active = true, anchor = 0, caret = 5})
	testing.expect(t, format_command(w, .Bold, PERSON))
	_, sh, _ = deck.find_shape(w.doc, id)
	testing.expect_value(t, deck.range_state(sh.text.format, 0, 5, deck.BOLD), dagda.Toggle_State.On)

	// Esc ends editing and leaves the shape selected.
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect_value(t, w.box.selected, id)
	testing.expect_value(t, w.shape_text.editing, dagda.Object_Id(0))
	_ = window_canvas(w)
	testing.expect(t, !is_editable(w, view))

	// The text still shows and moves with the shape.
	canvas = window_canvas(w)
	before, _ := find_canvas_element(canvas, view)
	_, sh, _ = deck.find_shape(w.doc, id)
	moved := sh.rect
	moved.x += 1_000_000
	testing.expect(t, deck.set_box_rect(w.doc, {id, sh.revision}, moved, PERSON).changed)
	canvas = window_canvas(w)
	after, still := find_canvas_element(canvas, view)
	testing.expect(t, still)
	testing.expect(t, after.bounds.x > before.bounds.x)
	testing.expect_value(t, after.text, "Hello")

	// Undo: move, bold, then the text, one step each.
	for _ in 0 ..< 3 { testing.expect(t, window_undo(w)) }
	_, sh, _ = deck.find_shape(w.doc, id)
	testing.expect(t, !sh.has_text)
	canvas = window_canvas(w)
	_, shown = find_canvas_element(canvas, view)
	testing.expect(t, !shown)
}

@(test)
test_shape_text_press_selects_shape_and_double_click_edits :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	_ = window_canvas(w)
	shape := default_shape(.Rectangle, w.doc.theme)
	shape.fill = deck.color_from_rgba({10, 20, 60, 255})
	testing.expect(t, shape_insert(w, w.selected, shape, PERSON))
	id := w.box.selected
	_, sh, _ := deck.find_shape(w.doc, id)
	testing.expect(t, deck.commit(w.doc, {id, sh.revision}, "Label", PERSON).changed)
	select_frame(w, 0)
	canvas := window_canvas(w)
	view := shape_text_view_id(w, id)
	_, found := find_canvas_element(canvas, view)
	testing.expect(t, found)

	// Light text on a dark fill.
	style, has_style := label_style_for(w, view)
	testing.expect(t, has_style)
	color := style.color.? or_else {}
	testing.expect(t, int(color.r) + int(color.g) + int(color.b) > 3 * 128)

	// A press on the text selects and drags the shape.
	testing.expect(t, window_pointer(w, {phase = .Press, has_target = true, target_id = view, point = {100, 100}}))
	testing.expect_value(t, w.box.selected, id)
	testing.expect_value(t, w.box.drag.target.id, id)
	_ = window_pointer(w, {phase = .Release, point = {100, 100}})
	testing.expect_value(t, w.shape_text.editing, dagda.Object_Id(0))

	// Its right-click menu is the shape's.
	_ = window_canvas(w)
	rows_with_view := 0
	for row in w.menus.rows { if row.target_id == view { rows_with_view += 1 } }
	testing.expect_value(t, rows_with_view, 1)

	// F2 (Edit Text) opens the text; a line has none.
	testing.expect(t, object_can_edit_text(w, id))
	testing.expect(t, edit_text_object(w, id))
	testing.expect_value(t, w.shape_text.editing, id)
	line_shape := default_shape(.Line, w.doc.theme)
	testing.expect(t, shape_insert(w, w.selected, line_shape, PERSON))
	testing.expect(t, !object_can_edit_text(w, w.box.selected))
	testing.expect(t, !navigation_key(w, .Enter, {}, false, .Local) || w.shape_text.editing != w.box.selected)
}

@(test)
test_shape_text_draws_in_thumbnails_and_present :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	_ = window_canvas(w)
	testing.expect(t, shape_command(w, .Rectangle, PERSON))
	id := w.box.selected
	_, sh, _ := deck.find_shape(w.doc, id)
	testing.expect(t, deck.commit(w.doc, {id, sh.revision}, "Quarter", PERSON).changed)
	// Format > Text at Bottom applies to the selected shape, as one step.
	testing.expect(t, command_available(w, .Text_Bottom))
	before := deck.history_len(w.doc)
	testing.expect(t, shape_text_valign_command(w, .Text_Bottom, PERSON))
	testing.expect_value(t, deck.history_len(w.doc), before + 1)
	testing.expect_value(t, shape_text_valign_state(w, .Text_Bottom), dagda.Toggle_State.On)
	testing.expect(t, !shape_text_valign_command(w, .Text_Bottom, PERSON))
	// The Format menu checks the shape's vertical position.
	window_sync(w)
	app := window_app(w)
	checked: [3]bool
	for chk in app.menu_checks {
		for command, i in ([3]Command{.Text_Top, .Text_Middle, .Text_Bottom}) {
			if chk.id != 0 && chk.id == command_id(w, command)^ { checked[i] = chk.checked.? or_else false }
		}
	}
	testing.expect_value(t, checked, [3]bool{false, false, true})
	canvas := window_canvas(w)
	thumb := 0
	for el in canvas.elements {
		if el.info.role == "thumbnail.shape_text" && el.text == "Quarter" { thumb += 1 }
	}
	testing.expect_value(t, thumb, 1)
	// Bottom-aligned text sits in the lower part of the shape.
	label, _ := find_canvas_element(canvas, shape_text_view_id(w, id))
	shape_el, _ := find_canvas_element(canvas, id)
	testing.expect(t, label.bounds.y + label.bounds.height <= shape_el.bounds.y + shape_el.bounds.height)

	w.presenting = true
	w.present.slide = w.selected
	defer w.presenting = false
	pc := window_canvas(w)
	in_present := false
	for el in pc.elements {
		if el.info.role == "present.shape_text" && el.text == "Quarter" { in_present = true }
	}
	testing.expect(t, in_present)
}
