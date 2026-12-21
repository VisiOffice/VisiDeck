#+test
package main

import "core:testing"
import "core:slice"
import "dagda:dagda"
import deck "../deck"

@(test)
test_selection_pane_search_nested_groups_and_lock :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	s := selected_slide(w)
	title, body := deck.title_field(s).info.id, deck.body_field(s).info.id
	rect, _ := deck.insert_shape(w.doc, s.id, default_shape(.Rectangle), PERSON)
	ellipse, _ := deck.insert_shape(w.doc, s.id, default_shape(.Ellipse), PERSON)
	inner, r1 := deck.group_objects(w.doc, s.id, []dagda.Object_Id{title, body}, PERSON, "Résumé")
	outer, r2 := deck.group_objects(w.doc, s.id, []dagda.Object_Id{rect, inner}, PERSON, "Page")
	testing.expect(t, r1.changed && r2.changed)
	testing.expect(t, command_run(w, .Toggle_Selection_Pane, .Local))
	_ = window_canvas(w)
	sp := &w.selection_pane
	rows: [SELECTION_PANE_ROWS]dagda.Object_Id
	before := deck.history_len(w.doc)
	testing.expect(t, selection_pane_disclose(w, inner))
	testing.expect(t, selection_pane_disclose(w, outer))
	n := selection_pane_project(w, s, rows[:])
	testing.expect(t, slice.equal(rows[:n], []dagda.Object_Id{ellipse, outer}))
	for q in ([?]string{"SUMÉ", "oDy", "missing"}) {
		testing.expect(t, window_commit(w, sp.search_id, q))
		n = selection_pane_project(w, s, rows[:])
		switch q {
		case "SUMÉ":    testing.expect(t, slice.equal(rows[:n], []dagda.Object_Id{outer, inner}))
		case "oDy":     testing.expect(t, slice.equal(rows[:n], []dagda.Object_Id{outer, inner, body}))
		case "missing": testing.expect_value(t, n, 0)
		}
	}
	testing.expect(t, window_commit(w, sp.search_id, ""))
	other := w.doc.order[1]
	w.selected = other
	_ = window_canvas(w)
	w.selected = s.id
	_ = window_canvas(w)
	testing.expect_value(t, sp.row_count, 2)
	testing.expect_value(t, deck.history_len(w.doc), before)

	// A mixed group is locked by one edit. Undo restores its mixed state.
	testing.expect(t, deck.set_locked(w.doc, s.id, []dagda.Object_Id{body}, true, PERSON).changed)
	canvas := window_canvas(w)
	button, ok := canvas_element(canvas, outer ~ sp.lock_mask)
	testing.expect(t, ok && button.text == LOCK_LABEL)
	changed, handled := selection_pane_action(w, button.info.id, .Local)
	testing.expect(t, changed && handled && deck.group_locked(s, outer))
	testing.expect_value(t, deck.history_len(w.doc), before + 2)
	testing.expect_value(t, deck.undo(w.doc, PERSON).err, deck.Error.None)
	testing.expect(t, deck.slide_object_locked(s, body) && !deck.group_locked(s, outer))

	// Selecting a child on the canvas opens both ancestors. A later manual
	// fold survives a repaint while the selection remains the same.
	select_frame(w, body)
	_ = window_canvas(w)
	testing.expect_value(t, sp.row_count, 6)
	testing.expect(t, !sp.storage.collapsed[outer] && !sp.storage.collapsed[inner])
	testing.expect(t, selection_pane_disclose(w, inner))
	_ = window_canvas(w)
	testing.expect_value(t, sp.row_count, 4)

	// Range selection counts a parent once. Ctrl-selecting its child replaces
	// the overlapping parent, preserving the unrelated selection.
	testing.expect(t, selection_pane_select_object(w, ellipse, {}))
	testing.expect(t, selection_pane_select_object(w, inner, {.Shift}))
	testing.expect(t, slice.equal(selected_objects(w), []dagda.Object_Id{ellipse, outer}))
	testing.expect(t, selection_pane_select_object(w, rect, {.Ctrl}))
	testing.expect(t, slice.equal(selected_objects(w), []dagda.Object_Id{ellipse, rect}))
	testing.expect(t, selection_pane_matches("Public Key", "KEY"))
}

@(test)
test_selection_pane_busy_slide :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	s := selected_slide(w)
	for _ in 0 ..< 38 {
		_, err := deck.insert_shape(w.doc, s.id, default_shape(.Rectangle), PERSON)
		testing.expect_value(t, err, deck.Error.None)
	}
	testing.expect(t, command_run(w, .Toggle_Selection_Pane, .Local))
	_ = window_canvas(w)
	sp := &w.selection_pane
	testing.expect_value(t, sp.row_count, 40)
	// The last row still has a spoken name after exhausting the optional
	// accessibility budget on earlier controls.
	title := deck.title_field(s).info.id
	testing.expect_value(t, a11y_name_of(w, title ~ sp.mask), "Title, level 1, unlocked, visible")
	testing.expect(t, window_commit(w, sp.search_id, "ANGLE 3"))
	_ = window_canvas(w)
	testing.expect_value(t, sp.row_count, 10) // Rectangle 3, and 30–38.
}
