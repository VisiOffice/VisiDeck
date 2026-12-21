#+test
package main

import "core:math"
import "core:os"
import "core:path/filepath"
import "core:testing"
import "core:time"
import "dagda:dagda"
import deck "../deck"

@(test)
test_notes_pane_toggle_geometry_placeholder_and_undo_redo :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	order, _ := deck.slide_order(&f.doc)
	notes0, nerr0 := deck.find_notes(&f.doc, order[0])
	notes1, nerr1 := deck.find_notes(&f.doc, order[1])
	testing.expect_value(t, nerr0, deck.Error.None)
	testing.expect_value(t, nerr1, deck.Error.None)

	// Starts hidden: full-size 16:9 slide sheet, no notes pane or placeholder,
	// status bar and View menu both expose the Notes toggle.
	testing.expect(t, !w.notes_shown)
	full_slide := shown(t, w, w.slide_id).bounds
	testing.expect(t, full_slide.width > 0 && math.abs(full_slide.width * 9 - full_slide.height * 16) < 0.05)
	testing.expect(t, !shown(t, w, notes0.object.id).found)
	testing.expect(t, !shown(t, w, w.notes_placeholder_id).found)

	menu_toggle := shown(t, w, w.toggle_notes_id)
	testing.expect(t, menu_toggle.found && menu_toggle.overlay)
	testing.expect_value(t, menu_toggle.role, ROLE_TOGGLE_NOTES)
	testing.expect_value(t, menu_toggle.text, NOTES_LABEL)

	bar_toggle := shown(t, w, w.status_notes_id)
	testing.expect(t, bar_toggle.found && !bar_toggle.overlay)
	testing.expect_value(t, bar_toggle.role, ROLE_STATUS_NOTES)
	testing.expect_value(t, bar_toggle.text, NOTES_LABEL)
	testing.expect_value(t, bar_toggle.kind, dagda.Element_Kind.Button)

	// Driver activation does not toggle the person's pane.
	rev := f.doc.revision
	changed, handled := menu_action(w, w.toggle_notes_id, .Driver)
	testing.expect(t, handled && !changed && !w.notes_shown)
	changed, handled = menu_action(w, w.status_notes_id, .Driver)
	testing.expect(t, handled && !changed && !w.notes_shown)

	// Show notes via View > Notes: slide sheet shrinks keeping 16:9,
	// notes field appears below it, empty notes shows "Click to add notes".
	changed, handled = menu_action(w, w.toggle_notes_id, .Local)
	testing.expect(t, handled && changed && w.notes_shown)
	testing.expect_value(t, f.doc.revision, rev)
	testing.expect_value(t, deck.history_len(&f.doc), 0)

	sheet := shown(t, w, w.slide_id)
	testing.expect_value(t, sheet.bounds, editor_slide_bounds(w))
	testing.expect(t, sheet.bounds.width < full_slide.width && sheet.bounds.height < full_slide.height)
	testing.expect(t, math.abs(sheet.bounds.width * 9 - sheet.bounds.height * 16) < 0.05)

	ph := shown(t, w, w.notes_placeholder_id)
	testing.expect(t, ph.found)
	testing.expect_value(t, ph.role, ROLE_NOTES_PLACEHOLDER)
	testing.expect_value(t, ph.text, NOTES_PLACEHOLDER_TEXT)
	testing.expect(t, ph.bounds.y >= sheet.bounds.y + sheet.bounds.height)

	nf := shown(t, w, notes0.object.id)
	testing.expect(t, nf.found)
	testing.expect_value(t, nf.role, deck.ROLE_NOTES)
	testing.expect_value(t, nf.text, "")
	testing.expect(t, nf.bounds.y >= ph.bounds.y + ph.bounds.height)

	app := window_app(w)
	testing.expect_value(t, app.label_styles[2].id, w.notes_placeholder_id)
	testing.expect_value(t, app.label_styles[2].style.box, Maybe(dagda.Label_Box)(.None))
	// Notes is multiline editable, while Tab bullet indent stays on the body
	// (and any further body placeholder, none on this slide).
	testing.expect_value(t, w.multiline[1], notes0.object.id)
	for id in app.tab_text_targets {
		testing.expect_value(t, id, w.multiline[0])
	}

	// Committing notes hides placeholder, marks dirty, and supports undo/redo.
	testing.expect(t, !window_is_dirty(w))
	testing.expect(t, window_commit(w, notes0.object.id, "First line\nSecond line"))
	testing.expect(t, window_is_dirty(w))
	testing.expect_value(t, shown(t, w, notes0.object.id).text, "First line\nSecond line")
	testing.expect(t, !shown(t, w, w.notes_placeholder_id).found)
	testing.expect_value(t, app.label_styles[2].id, dagda.Object_Id(0))

	// Undo returns to empty and restores the placeholder; redo puts notes back.
	testing.expect(t, window_undo(w))
	testing.expect_value(t, shown(t, w, notes0.object.id).text, "")
	testing.expect(t, shown(t, w, w.notes_placeholder_id).found)

	testing.expect(t, window_redo(w))
	testing.expect_value(t, shown(t, w, notes0.object.id).text, "First line\nSecond line")
	testing.expect(t, !shown(t, w, w.notes_placeholder_id).found)

	// Switching slides remembers the toggle for the session and shows slide 2's
	// empty notes with placeholder.
	w.selected = order[1]
	testing.expect(t, shown(t, w, notes1.object.id).found)
	testing.expect_value(t, shown(t, w, notes1.object.id).text, "")
	testing.expect(t, shown(t, w, w.notes_placeholder_id).found)
	w.selected = order[0]
	testing.expect_value(t, shown(t, w, notes0.object.id).text, "First line\nSecond line")

	// Present hides the notes pane, placeholder, and status toggle; exiting
	// Present remembers notes_shown for the session.
	testing.expect(t, present_enter(w, order[0]))
	testing.expect(t, !shown(t, w, notes0.object.id).found)
	testing.expect(t, !shown(t, w, w.notes_placeholder_id).found)
	testing.expect(t, !shown(t, w, w.status_notes_id).found)
	testing.expect(t, present_exit(w))
	testing.expect(t, w.notes_shown)
	testing.expect(t, shown(t, w, notes0.object.id).found)

	// Hide via status bar Notes button: full slide sheet returns.
	changed, handled = menu_action(w, w.status_notes_id, .Local)
	testing.expect(t, handled && changed && !w.notes_shown)
	testing.expect_value(t, shown(t, w, w.slide_id).bounds, full_slide)
	testing.expect(t, !shown(t, w, notes0.object.id).found)
}

@(test)
test_notes_commit_triggers_autosave_recovery_and_dirty_state :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window

	dir := "/tmp/visideck_notes_recovery_unit_test"
	_ = os.remove_all(dir)
	defer _ = os.remove_all(dir)

	r: Recovery
	recovery_init(&r, w, dir)
	defer recovery_destroy(w)

	order, _ := deck.slide_order(&f.doc)
	notes, _ := deck.find_notes(&f.doc, order[0])
	testing.expect(t, window_commit(w, notes.object.id, "Saved in recovery copy"))
	testing.expect(t, window_is_dirty(w))
	testing.expect(t, r.pending)

	// Flush past the recovery delay and verify the recovery file holds the notes.
	finish_due_write(w, time.tick_add(r.deadline, time.Millisecond))
	testing.expect(t, r.owned != "")

	bytes, read_err := os.read_entire_file(r.owned, context.allocator)
	if !testing.expect(t, read_err == nil) {
		return
	}
	defer delete(bytes)
	loaded: deck.Deck
	if !testing.expect_value(t, deck.load(&loaded, bytes), deck.Codec_Error.None) {
		return
	}
	defer deck.destroy(&loaded)
	lorder, _ := deck.slide_order(&loaded)
	lnotes, _ := deck.find_notes(&loaded, lorder[0])
	testing.expect_value(t, lnotes.text, "Saved in recovery copy")
	_ = filepath.base(r.owned)
}
