#+test
package main

import "core:testing"
import "dagda:dagda"
import deck "../deck"

// Element of the canvas with this ID, if any.
canvas_element :: proc(canvas: dagda.Canvas, id: dagda.Object_Id) -> (dagda.Canvas_Element, bool) {
	for el in canvas.elements {
		if el.info.id == id { return el, true }
	}
	return {}, false
}

pane_row_text :: proc(w: ^Window, id: dagda.Object_Id) -> string {
	el, _ := canvas_element(window_canvas(w), id ~ w.selection_pane.mask)
	return el.text
}

a11y_name_of :: proc(w: ^Window, id: dagda.Object_Id) -> string {
	for node in w.chrome.a11y_nodes[:w.chrome.a11y_used] {
		if node.id == id { return node.name }
	}
	return ""
}

@(test)
test_selection_pane_rename_in_place :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	s := deck.slide_by_id(&f.doc, w.selected)
	rect, err := deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect(t, command_run(w, .Toggle_Selection_Pane, .Local))
	testing.expect_value(t, pane_row_text(w, rect), "Rectangle 1")

	// The row becomes a text field holding the current name.
	before := deck.history_len(&f.doc)
	testing.expect(t, selection_pane_start_rename(w, rect))
	canvas := window_canvas(w)
	field, has_field := canvas_element(canvas, w.selection_pane.rename_id)
	testing.expect(t, has_field)
	testing.expect_value(t, field.text, "Rectangle 1")
	_, row_shown := canvas_element(canvas, rect ~ w.selection_pane.mask)
	testing.expect(t, !row_shown)
	editable := false
	for id in w.editable { editable ||= id == w.selection_pane.rename_id }
	testing.expect(t, editable)

	// Typing changes only the draft; Enter stores it as one undo step.
	testing.expect(t, window_commit(w, w.selection_pane.rename_id, "Logo backdrop"))
	testing.expect(t, !window_commit(w, w.selection_pane.rename_id, "two\nlines"))
	testing.expect_value(t, deck.object_name(s, rect), "")
	testing.expect(t, selection_pane_finish_rename(w, true))
	testing.expect_value(t, deck.object_name(s, rect), "Logo backdrop")
	testing.expect_value(t, deck.history_len(&f.doc), before + 1)
	testing.expect_value(t, pane_row_text(w, rect), "Logo backdrop")
	// The stored name is the shape's accessible name on the canvas.
	testing.expect_value(t, a11y_name_of(w, rect), "Logo backdrop")

	// Escape keeps the old name.
	testing.expect(t, selection_pane_start_rename(w, rect))
	testing.expect(t, window_commit(w, w.selection_pane.rename_id, "Something else"))
	testing.expect(t, keyboard_action(w, {name = EXTRA_NAMES[.Selection_Pane_Rename_Cancel], origin = .Local}))
	testing.expect_value(t, w.selection_pane.renaming, dagda.Object_Id(0))
	testing.expect_value(t, deck.object_name(s, rect), "Logo backdrop")
	testing.expect_value(t, deck.history_len(&f.doc), before + 1)

	// Enter with the default name of an unnamed object stores nothing.
	title := deck.title_field(s).info.id
	testing.expect(t, selection_pane_start_rename(w, title))
	testing.expect(t, keyboard_action(w, {name = EXTRA_NAMES[.Selection_Pane_Rename_Keep], origin = .Local}))
	testing.expect_value(t, deck.object_name(s, title), "")
	testing.expect_value(t, deck.history_len(&f.doc), before + 1)

	// Renaming the title names its canvas field for assistive technology.
	testing.expect(t, selection_pane_start_rename(w, title))
	testing.expect(t, window_commit(w, w.selection_pane.rename_id, "  Headline  "))
	testing.expect(t, selection_pane_finish_rename(w, true))
	testing.expect_value(t, deck.object_name(s, title), "Headline")
	window_canvas(w)
	testing.expect_value(t, a11y_name_of(w, headline_id(w, title)), "Headline")

	// Undo takes back one rename at a time.
	testing.expect_value(t, deck.undo(&f.doc, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.object_name(s, title), "")
	testing.expect_value(t, deck.undo(&f.doc, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.object_name(s, rect), "")
	testing.expect_value(t, pane_row_text(w, rect), "Rectangle 1")

	// A rename whose row goes away ends without a change.
	testing.expect(t, selection_pane_start_rename(w, rect))
	_, rev := deck.object_revision(&f.doc, rect)
	testing.expect(t, deck.delete_shape(&f.doc, {rect, rev}, deck.Actor{author = deck.Author_Id(2), origin = .Human}).changed)
	window_canvas(w)
	testing.expect_value(t, w.selection_pane.renaming, dagda.Object_Id(0))
}

@(test)
test_selection_pane_hide_show_skips_canvas_present_and_export :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	s := deck.slide_by_id(&f.doc, w.selected)
	blank_png, blank_err := export_slide_png_bytes(&f.doc, s.id, {320, 180})
	testing.expect(t, blank_err == .None)
	defer delete(blank_png)
	rect, err := deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect(t, command_run(w, .Toggle_Selection_Pane, .Local))
	canvas := window_canvas(w)
	_, drawn := canvas_element(canvas, rect)
	testing.expect(t, drawn)
	eye, has_eye := canvas_element(canvas, rect ~ w.selection_pane.eye_mask)
	testing.expect(t, has_eye)
	testing.expect_value(t, eye.text, SELECTION_PANE_HIDE_LABEL)

	// The row's Hide button hides it in one undo step; the row stays.
	before := deck.history_len(&f.doc)
	testing.expect(t, window_action(w, rect ~ w.selection_pane.eye_mask, .Activate))
	testing.expect(t, deck.object_hidden(s, rect))
	testing.expect_value(t, deck.history_len(&f.doc), before + 1)
	canvas = window_canvas(w)
	_, drawn = canvas_element(canvas, rect)
	testing.expect(t, !drawn)
	_, thumb := canvas_element(canvas, rect ~ w.thumbs.mask)
	testing.expect(t, !thumb)
	row, listed := canvas_element(canvas, rect ~ w.selection_pane.mask)
	testing.expect(t, listed)
	testing.expect_value(t, row.text, "Rectangle 1")
	testing.expect_value(t, a11y_name_of(w, rect ~ w.selection_pane.mask), "Rectangle 1, level 1, unlocked, hidden")
	eye, _ = canvas_element(canvas, rect ~ w.selection_pane.eye_mask)
	testing.expect_value(t, eye.text, SELECTION_PANE_SHOW_LABEL)

	// Select All and Tab skip it; the pane can still select it.
	select_objects(w, nil)
	for id in selected_objects(w) { testing.expect(t, id != rect) }
	select_frame(w, 0, true)
	for _ in 0 ..< 4 {
		testing.expect(t, cycle_object(w, 1))
		testing.expect(t, active_box(w) != rect)
	}
	testing.expect(t, selection_pane_select_object(w, rect, {}))
	testing.expect(t, object_selected(w, rect))

	// The PNG export matches the slide without it.
	hidden_png, hidden_err := export_slide_png_bytes(&f.doc, s.id, {320, 180})
	testing.expect(t, hidden_err == .None)
	defer delete(hidden_png)
	testing.expect(t, string(hidden_png) == string(blank_png))

	// Present leaves it out.
	changed, _ := menu_action(w, w.present_id, .Local)
	testing.expect(t, changed && w.presenting)
	_, presented := canvas_element(window_canvas(w), rect)
	testing.expect(t, !presented)
	changed, _ = menu_action(w, w.present.control_ids[.Exit], .Local)
	testing.expect(t, changed && !w.presenting)
	testing.expect(t, selection_pane_select_object(w, rect, {}))

	// Ctrl+Shift+H on the selection shows it again; Hide All and Show All are
	// one step each.
	testing.expect(t, keyboard_action(w, {name = EXTRA_NAMES[.Selection_Pane_Hide], origin = .Local}))
	testing.expect(t, !deck.object_hidden(s, rect))
	testing.expect(t, window_action(w, w.selection_pane.hide_all_id, .Activate))
	testing.expect(t, deck.object_hidden(s, rect))
	testing.expect(t, deck.object_hidden(s, deck.title_field(s).info.id))
	testing.expect(t, !selection_pane_can_set_all(w, true))
	steps := deck.history_len(&f.doc)
	testing.expect(t, window_action(w, w.selection_pane.show_all_id, .Activate))
	testing.expect_value(t, deck.history_len(&f.doc), steps + 1)
	testing.expect(t, !deck.object_hidden(s, rect))
	testing.expect(t, !deck.object_hidden(s, deck.title_field(s).info.id))
	testing.expect_value(t, deck.undo(&f.doc, PERSON).err, deck.Error.None)
	testing.expect(t, deck.object_hidden(s, rect))
	testing.expect(t, deck.object_hidden(s, deck.title_field(s).info.id))
}
