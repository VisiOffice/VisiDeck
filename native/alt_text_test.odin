#+test
package main

import "core:testing"
import "dagda:dagda"
import deck "../deck"

@(private = "file")
alt_drop_picture :: proc(t: ^testing.T, w: ^Window) -> (id: dagda.Object_Id, ok: bool) {
	window_canvas(w)
	sheet := editor_slide_bounds(w)
	paths := [1]string{"tests/fixtures/shape-tile.png"}
	at := dagda.Point{sheet.x + sheet.width * 0.5, sheet.y + sheet.height * 0.5}
	if !testing.expect(t, window_file_drop(w, {paths = paths[:], point = at, in_canvas = true})) { return }
	s := deck.slide_by_id(w.doc, w.selected)
	id = s.shapes[len(s.shapes) - 1].id
	select_frame(w, id)
	window_canvas(w)
	return id, true
}

// Alt Text… describes the selected picture: typing and OK is one undo
// step, Cancel changes nothing, Mark as decorative clears the description,
// and the picture is named by its alt text on the slide and in the
// Selection Pane.
@(test)
test_alt_text_dialog_describes_a_picture :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	id, ok := alt_drop_picture(t, w)
	if !ok { return }
	history := deck.history_len(w.doc)

	testing.expect(t, command_available(w, .Alt_Text))
	testing.expect(t, command_run(w, .Alt_Text, .Local))
	d := &w.alt_text
	testing.expect(t, d.open && dialog_open(w))
	window_canvas(w)
	els := make([]dagda.Canvas_Element, 32, context.temp_allocator)
	els = els[:alt_text_elements(w, els)]
	for role in ([?]string{ROLE_ALT_PANEL, ROLE_ALT_FIELD, ROLE_ALT_DECORATIVE, ROLE_ALT_NOTE, ROLE_ALT_OK, ROLE_ALT_CANCEL}) {
		found := false
		for el in els { if el.info.role == role { found = true } }
		testing.expectf(t, found, "no %s in the Alt Text dialog", role)
	}
	// The field is editable while the dialog is open.
	found_field := false
	for e in w.editable { if e == alt_id(w, ALT_ID_FIELD) { found_field = true } }
	testing.expect(t, found_field)

	// Cancel keeps the picture as it was.
	accepted, handled := alt_text_commit(w, alt_id(w, ALT_ID_FIELD), "Ignored")
	testing.expect(t, accepted && handled)
	changed, taken := alt_text_action(w, alt_id(w, ALT_ID_CANCEL))
	testing.expect(t, changed && taken)
	testing.expect(t, !d.open)
	testing.expect_value(t, deck.history_len(w.doc), history)

	// OK saves the description as one step.
	testing.expect(t, command_run(w, .Alt_Text, .Local))
	window_canvas(w)
	accepted, handled = alt_text_commit(w, alt_id(w, ALT_ID_FIELD), "  A pink tile on the title slide  ")
	testing.expect(t, accepted && handled)
	testing.expect(t, alt_text_apply(w))
	testing.expect(t, !d.open)
	testing.expect_value(t, deck.history_len(w.doc), history + 1)
	_, sh, _ := deck.find_shape(w.doc, id)
	testing.expect_value(t, string(sh.alt_text), "A pink tile on the title slide")

	// The canvas names the picture by it; the Selection Pane shows its first words.
	s := deck.slide_by_id(w.doc, w.selected)
	buf: [SELECTION_PANE_LABEL_BYTES]u8
	testing.expect_value(t, object_display_name(s, id, buf[:]), "Picture 1: A pink tile…")
	testing.expect_value(t, object_display_name(s, id, buf[:], preview = false), "Picture 1")
	window_canvas(w)
	testing.expect_value(t, picture_a11y_name(w, s, sh^), "A pink tile on the title slide")
	pic_text := ""
	for el in window_canvas(w).elements { if el.info.id == id { pic_text = el.text } }
	testing.expect_value(t, pic_text, "A pink tile on the title slide")
	small: [12]u8
	testing.expect_value(t, clip_label("A pink tile\non a slide", small[:]), "A pink ti…")
	testing.expect_value(t, clip_label("Short\ntext", small[:]), "Short text")

	// The dialog shows it again; Mark as decorative clears it in one step.
	testing.expect(t, command_run(w, .Alt_Text, .Local))
	testing.expect_value(t, string(d.buf[:d.len]), "A pink tile on the title slide")
	changed, taken = alt_text_action(w, alt_id(w, ALT_ID_DECORATIVE))
	testing.expect(t, changed && taken)
	testing.expect(t, d.decorative)
	window_canvas(w)
	_ = alt_text_elements(w, make([]dagda.Canvas_Element, 32, context.temp_allocator))
	testing.expect_value(t, w.notes_toggle[ALT_TOGGLE_DECORATIVE].state, dagda.Toggle_State.On)
	testing.expect(t, alt_text_key(w, .Enter, {}))
	testing.expect(t, !d.open)
	_, sh, _ = deck.find_shape(w.doc, id)
	testing.expect(t, sh.decorative)
	testing.expect_value(t, len(sh.alt_text), 0)
	testing.expect_value(t, deck.history_len(w.doc), history + 2)
	testing.expect_value(t, object_display_name(s, id, buf[:]), "Picture 1 (decorative)")

	// Undo brings the description back.
	testing.expect(t, command_run(w, .Undo, .Local))
	_, sh, _ = deck.find_shape(w.doc, id)
	testing.expect(t, !sh.decorative)
	testing.expect_value(t, string(sh.alt_text), "A pink tile on the title slide")

	// Escape closes without a change; a control character is refused.
	testing.expect(t, command_run(w, .Alt_Text, .Local))
	testing.expect(t, alt_text_key(w, .Escape, {}))
	testing.expect(t, !d.open)
	testing.expect(t, command_run(w, .Alt_Text, .Local))
	window_canvas(w)
	alt_text_commit(w, alt_id(w, ALT_ID_FIELD), "bell\x07")
	testing.expect(t, alt_text_apply(w))
	testing.expect(t, d.open && d.invalid)
	alt_text_close(w)

	// Only a single picture can be described.
	rect, _ := deck.insert_shape(w.doc, s.id, {kind = .Rectangle, rect = {100_000, 100_000, 500_000, 500_000}, fill = deck.color_from_rgba({1, 2, 3, 255})}, PERSON)
	select_frame(w, rect)
	window_canvas(w)
	testing.expect(t, !command_available(w, .Alt_Text))
}

// A picture's context menu opens the dialog for it.
@(test)
test_alt_text_from_picture_context_menu :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	id, ok := alt_drop_picture(t, w)
	if !ok { return }
	select_frame(w, 0)
	window_canvas(w)
	pm, has := find_object_menu(w, id)
	if !testing.expect(t, has) { return }
	at := -1
	for item, i in pm.items { if item.info.role == "object.alt_text" { at = i } }
	if !testing.expect(t, at >= 0) { return }
	testing.expect_value(t, pm.items[at].text, ALT_TEXT_MENU_LABEL)
	testing.expect(t, pm.items[at].enabled)
	_, handled := menu_context_action(w, pm.items[at].info.id, .Local)
	testing.expect(t, handled)
	testing.expect(t, w.alt_text.open)
	testing.expect_value(t, w.alt_text.picture, id)
}
