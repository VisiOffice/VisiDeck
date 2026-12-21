#+test
package main

import "core:testing"
import "dagda:dagda"
import deck "../deck"

@(private = "file")
link_test_element :: proc(canvas: dagda.Canvas, id: dagda.Object_Id) -> (dagda.Canvas_Element, bool) {
	for el in canvas.elements { if el.info.id == id { return el, true } }
	return {}, false
}

@(private = "file")
opened_urls: [dynamic]string

@(private = "file")
record_url :: proc(url: string) -> bool {
	append(&opened_urls, url)
	return true
}

// Insert > Link… links the selected text in one undo step, draws it
// underlined in the link colour, edits and removes it from the caret, and
// is not offered in speaker notes.
@(test)
test_link_dialog_links_selected_text :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	s := deck.slide_by_id(w.doc, w.selected)
	body := deck.body_field(s)
	testing.expect(t, deck.commit(w.doc, {body.info.id, body.revision}, "Read the docs today", PERSON).changed)
	window_canvas(w)

	// Nothing to link at a caret outside a link.
	w.format.selection = {active = true, id = body.info.id, anchor = 3, caret = 3}
	testing.expect(t, !command_available(w, .Link))
	testing.expect(t, !command_available(w, .Remove_Link))

	w.format.selection = {active = true, id = body.info.id, anchor = 9, caret = 13}
	testing.expect(t, command_available(w, .Link))
	history := deck.history_len(w.doc)
	testing.expect(t, command_run(w, .Link, .Local))
	d := &w.links.dialog
	testing.expect(t, d.open && dialog_open(w))
	els := make([]dagda.Canvas_Element, 32, context.temp_allocator)
	els = els[:link_elements(w, els)]
	for role in ([?]string{ROLE_LINK_PANEL, ROLE_LINK_FIELD, ROLE_LINK_NOTE, ROLE_LINK_OK, ROLE_LINK_CANCEL}) {
		found := false
		for el in els { if el.info.role == role { found = true } }
		testing.expectf(t, found, "no %s in the Link dialog", role)
	}

	// Cancel changes nothing; a bad address keeps the dialog open.
	accepted, handled := link_commit(w, link_id(w, LINK_ID_FIELD), "example.com")
	testing.expect(t, accepted && handled)
	changed, taken := link_action(w, link_id(w, LINK_ID_CANCEL))
	testing.expect(t, changed && taken && !d.open)
	testing.expect_value(t, deck.history_len(w.doc), history)
	testing.expect(t, command_run(w, .Link, .Local))
	link_commit(w, link_id(w, LINK_ID_FIELD), "http://bad host/")
	testing.expect(t, link_apply(w, ""))
	testing.expect(t, d.open && d.invalid)
	testing.expect_value(t, deck.history_len(w.doc), history)

	// OK: a bare host becomes an https link, in one step.
	link_commit(w, link_id(w, LINK_ID_FIELD), "example.com/docs")
	testing.expect(t, link_apply(w, ""))
	testing.expect(t, !d.open)
	testing.expect_value(t, deck.history_len(w.doc), history + 1)
	span, ok := deck.link_at(body.format, 10)
	testing.expect(t, ok)
	testing.expect_value(t, span, deck.Link_Span{9, 13, "https://example.com/docs"})

	// Drawn underlined in the link colour.
	window_canvas(w)
	style: dagda.Text_Style
	found := false
	for entry in w.format.styled {
		if entry.id != body.info.id { continue }
		for sp in entry.spans { if sp.start == 9 && sp.end == 13 { style, found = sp.style, true } }
	}
	testing.expect(t, found)
	testing.expect(t, style.underline.? or_else false)
	testing.expect(t, style.color != nil)

	// At a caret in the link the dialog edits the whole link; Remove Link
	// clears it.
	w.format.selection = {active = true, id = body.info.id, anchor = 11, caret = 11}
	testing.expect(t, command_available(w, .Remove_Link))
	testing.expect(t, link_open_dialog(w))
	testing.expect_value(t, string(d.buf[:d.len]), "https://example.com/docs")
	testing.expect(t, d.had_link && d.lo == 9 && d.hi == 13)
	link_close(w)
	testing.expect(t, command_run(w, .Remove_Link, .Local))
	_, ok = deck.link_at(body.format, 10)
	testing.expect(t, !ok)
	testing.expect_value(t, deck.history_len(w.doc), history + 2)

	// Speaker notes take no links.
	testing.expect(t, deck.commit(w.doc, {s.notes.info.id, s.notes.revision}, "Notes", PERSON).changed)
	w.format.selection = {active = true, id = s.notes.info.id, anchor = 0, caret = 5}
	testing.expect(t, !command_available(w, .Link))
}

// In Present a link is a Dagda text link: activating it opens an http,
// https or mailto URL, never another scheme, and a driver opens nothing.
@(test)
test_present_links_open_only_safe_schemes :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	defer delete(opened_urls)
	clear(&opened_urls)
	w.help.open_url = record_url
	s := deck.slide_by_id(w.doc, w.selected)
	body := deck.body_field(s)
	testing.expect(t, deck.commit(w.doc, {body.info.id, body.revision}, "Safe and unsafe", PERSON).changed)
	testing.expect(t, deck.set_link(w.doc, {body.info.id, body.revision}, 0, 4, "https://example.com/", PERSON).changed)
	testing.expect(t, deck.set_link(w.doc, {body.info.id, body.revision}, 9, 15, "javascript:alert(1)", PERSON).changed)
	window_canvas(w)
	testing.expect_value(t, w.links.present.used, 0)

	w.presenting = true
	w.present.slide = w.selected
	defer w.presenting = false
	canvas := window_canvas(w)
	p := &w.links.present
	if !testing.expect_value(t, p.used, 2) { return }
	body_label, has := link_test_element(canvas, w.present.body_id)
	testing.expect(t, has)
	for row in p.table[:p.used] {
		testing.expect_value(t, row.id, w.present.body_id)
		testing.expect(t, dagda.text_link_valid(body_label.text, row))
		_, collides := link_test_element(canvas, row.action_id)
		testing.expect(t, !collides)
	}

	changed, handled := present_action(w, p.table[0].action_id, .Driver)
	testing.expect(t, handled && !changed)
	testing.expect_value(t, len(opened_urls), 0)
	_, handled = present_action(w, p.table[0].action_id, .Local)
	testing.expect(t, handled)
	_, handled = present_action(w, p.table[1].action_id, .Local)
	testing.expect(t, handled)
	if testing.expect_value(t, len(opened_urls), 1) {
		testing.expect_value(t, opened_urls[0], "https://example.com/")
	}
	testing.expect_value(t, file_message(w), LINK_BLOCKED_MESSAGE)

	// Leaving Present clears the table.
	w.presenting = false
	window_canvas(w)
	testing.expect_value(t, p.used, 0)
}
