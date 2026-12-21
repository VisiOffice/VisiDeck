#+test
package main

import "core:strings"
import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Issue #52 in the editor: Format > Highlight, Clear Formatting, Change
// Case, Numbering and Vertical Alignment.

@(private = "file")
body_with :: proc(t: ^testing.T, w: ^Window, text: string) -> ^deck.Field {
	body := deck.body_field(deck.slide_by_id(w.doc, w.selected))
	testing.expect(t, deck.commit(w.doc, {body.info.id, body.revision}, text, PERSON).changed)
	return body
}

@(private = "file")
select_text :: proc(w: ^Window, f: ^deck.Field, lo, hi: int) {
	w.format.selection = {active = true, id = f.info.id, anchor = lo, caret = hi}
	w.format.typing = nil
}

@(private = "file")
has_background :: proc(w: ^Window, id: dagda.Object_Id, start: int) -> bool {
	for entry in w.format.styled {
		if entry.id != id { continue }
		for span in entry.spans {
			if bg, ok := span.style.background.?; ok && span.start <= start && start < span.end && bg == HIGHLIGHT_COLOR { return true }
		}
	}
	return false
}

@(test)
test_highlight_command_toggles_and_shows_mixed :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	body := body_with(t, w, "mark this word")
	select_text(w, body, 5, 9)
	testing.expect(t, command_available(w, .Highlight))
	before := deck.history_len(w.doc)
	testing.expect(t, command_run(w, .Highlight, .Local))
	testing.expect_value(t, deck.history_len(w.doc), before + 1)
	testing.expect_value(t, highlight_button_state(w), dagda.Toggle_State.On)
	window_canvas(w)
	testing.expect(t, has_background(w, body.info.id, 6))
	testing.expect_value(t, w.notes_toggle[TOOLBAR_TOGGLE_HIGHLIGHT].state, dagda.Toggle_State.On)
	// The Format menu checks it.
	checked, has := find_menu_check(w, command_id(w, .Highlight)^)
	testing.expect(t, has && checked)
	// A wider selection is mixed, and the command then highlights all of it.
	select_text(w, body, 0, 14)
	window_canvas(w)
	testing.expect_value(t, highlight_button_state(w), dagda.Toggle_State.Mixed)
	testing.expect_value(t, w.notes_toggle[TOOLBAR_TOGGLE_HIGHLIGHT].state, dagda.Toggle_State.Mixed)
	testing.expect(t, command_run(w, .Highlight, .Local))
	testing.expect_value(t, highlight_button_state(w), dagda.Toggle_State.On)
	// Again takes it off.
	testing.expect(t, command_run(w, .Highlight, .Local))
	testing.expect_value(t, highlight_button_state(w), dagda.Toggle_State.Off)
	testing.expect_value(t, len(body.format.runs), 0)
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, highlight_button_state(w), dagda.Toggle_State.On)
}

@(test)
test_clear_formatting_and_change_case_commands :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	body := body_with(t, w, "some Plain words")
	testing.expect(t, deck.edit_format(w.doc, {body.info.id, body.revision}, {start = 0, end = 16, bit = deck.BOLD, enabled = true}, PERSON).changed)
	testing.expect(t, deck.edit_format(w.doc, {body.info.id, body.revision}, {start = 0, end = 16, align = .Right}, PERSON).changed)
	select_text(w, body, 0, 16)
	testing.expect(t, command_available(w, .Clear_Formatting))
	before := deck.history_len(w.doc)
	testing.expect(t, command_run(w, .Clear_Formatting, .Local))
	testing.expect_value(t, deck.history_len(w.doc), before + 1)
	testing.expect_value(t, format_button_state(w, deck.BOLD), dagda.Toggle_State.Off)
	testing.expect_value(t, alignment_state(w, .Align_Left), dagda.Toggle_State.On)

	// Change Case needs selected text, and each choice is one step.
	select_text(w, body, 3, 3)
	testing.expect(t, !command_available(w, .Uppercase))
	select_text(w, body, 0, 16)
	for c in ([4]struct{command: Command, want: string}{
		{.Uppercase, "SOME PLAIN WORDS"},
		{.Lowercase, "some plain words"},
		{.Capitalize_Words, "Some Plain Words"},
		{.Sentence_Case, "Some plain words"},
	}) {
		testing.expect(t, command_available(w, c.command))
		before = deck.history_len(w.doc)
		testing.expect(t, command_run(w, c.command, .Local))
		testing.expect_value(t, deck.history_len(w.doc), before + 1)
		testing.expect_value(t, string(body.text), c.want)
	}
	// The case commands are in a Change Case submenu of Format.
	window_canvas(w)
	app := window_app(w)
	found := false
	for sub in app.submenus {
		if sub.item_id != command_id(w, .Change_Case)^ { continue }
		found = len(sub.items) == 4 && sub.items[0].info.id == command_id(w, .Sentence_Case)^
	}
	testing.expect(t, found)
}

@(test)
test_numbering_command_counts_levels_and_continues_on_return :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	defer { list_pending_clear(w); strings.builder_destroy(&w.list_text); strings.builder_destroy(&w.bullet_edit_text) }
	body := body_with(t, w, "one\n  sub\ntwo")
	select_text(w, body, 0, len(body.text))
	testing.expect(t, command_available(w, .Numbering))
	before := deck.history_len(w.doc)
	testing.expect(t, command_run(w, .Numbering, .Local))
	testing.expect_value(t, deck.history_len(w.doc), before + 1)
	testing.expect_value(t, string(body.text), "1. one\n  a. sub\n2. two")
	select_text(w, body, 0, len(body.text))
	window_canvas(w)
	testing.expect_value(t, w.notes_toggle[TOOLBAR_TOGGLE_NUMBERING].state, dagda.Toggle_State.On)
	state, _ := field_list_state(body, 0, len(body.text))
	testing.expect_value(t, state, dagda.Toggle_State.Off) // not bullets

	// Return at the end of an item adds the next number and renumbers the
	// rest, in one step.
	text := string(body.text)
	at := len("1. one")
	dec := format_before_commit(w, {field_id = body.info.id, source = .Return, current_text = text, range_start = at, range_end = at, anchor = at, caret = at, proposed_text = "1. one\n\n  a. sub\n2. two", proposed_caret = at + 1})
	testing.expect_value(t, dec.kind, sdlhost.Text_Edit_Decision_Kind.Replace)
	testing.expect_value(t, dec.text, "1. one\n2. \n  a. sub\n3. two")
	testing.expect_value(t, dec.caret, len("1. one\n2. "))
	before = deck.history_len(w.doc)
	testing.expect(t, window_commit(w, body.info.id, dec.text))
	testing.expect_value(t, deck.history_len(w.doc), before + 1)
	testing.expect_value(t, string(body.text), "1. one\n2. \n  a. sub\n3. two")
	testing.expect(t, deck.is_numbered(deck.paragraph_style_at(body.format, 1)))

	// Tab moves an item down a level and counts it there.
	text = string(body.text)
	line := len("1. one\n2. \n  a. sub\n")
	dec = format_before_commit(w, {field_id = body.info.id, source = .Tab, current_text = text, anchor = line + 4, caret = line + 4})
	testing.expect_value(t, dec.kind, sdlhost.Text_Edit_Decision_Kind.Replace)
	testing.expect_value(t, dec.text, "1. one\n2. \n  a. sub\n  b. two")
	testing.expect(t, window_commit(w, body.info.id, dec.text))
	testing.expect_value(t, string(body.text), "1. one\n2. \n  a. sub\n  b. two")

	// Bullets turns numbered items into bullets, and Numbering back.
	select_text(w, body, 0, len(body.text))
	testing.expect(t, command_run(w, .Bullets, .Local))
	testing.expect_value(t, string(body.text), "- one\n- \n  - sub\n  - two")
	testing.expect(t, !deck.field_has_numbering(body.format))
	// Numbering one item leaves the selection mixed.
	select_text(w, body, 0, 3)
	testing.expect(t, command_run(w, .Numbering, .Local))
	testing.expect(t, strings.has_prefix(string(body.text), "1. one\n- "))
	select_text(w, body, 0, len(body.text))
	state, _ = field_list_state(body, 0, len(body.text), true)
	testing.expect_value(t, state, dagda.Toggle_State.Mixed)
	// Numbering again numbers them all; once more takes the numbers off.
	testing.expect(t, command_run(w, .Numbering, .Local))
	testing.expect_value(t, string(body.text), "1. one\n2. \n  a. sub\n  b. two")
	select_text(w, body, 0, len(body.text))
	testing.expect(t, command_run(w, .Numbering, .Local))
	testing.expect_value(t, string(body.text), "one\n\n  sub\n  two")
}

@(test)
test_present_draws_numbers_and_placed_text :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	defer bullet_layout_destroy(&w.present.bullets)
	body := body_with(t, w, "- one\n- two")
	testing.expect(t, deck.commit_list(w.doc, {body.info.id, body.revision}, "- one\n- two", PERSON, .Number).changed)
	// A box with room below its text.
	testing.expect(t, deck.set_box_rect(w.doc, {body.info.id, body.revision}, deck.DEFAULT_BODY_RECT, PERSON).changed)
	s := deck.slide_by_id(w.doc, w.selected)
	before := present_body(t, w)
	testing.expect(t, strings.contains(before.text, "1. one") && strings.contains(before.text, "2. two"))
	thumb_before := thumbnail_body_y(w, body.info.id)

	// Format > Vertical Alignment > Text at Bottom applies to the edited
	// body as one step, and Present and the thumbnail draw it lower.
	select_text(w, body, 0, 0)
	testing.expect(t, command_available(w, .Text_Bottom))
	hist := deck.history_len(w.doc)
	testing.expect(t, command_run(w, .Text_Bottom, .Local))
	testing.expect_value(t, deck.history_len(w.doc), hist + 1)
	testing.expect_value(t, shape_text_valign_state(w, .Text_Bottom), dagda.Toggle_State.On)
	v, _ := deck.text_valign(w.doc, s, body.info.id)
	testing.expect_value(t, v, deck.Text_V_Align.Bottom)
	after := present_body(t, w)
	testing.expect(t, after.bounds.y > before.bounds.y)
	thumb_after := thumbnail_body_y(w, body.info.id)
	testing.expectf(t, thumb_before >= 0 && thumb_after > thumb_before, "thumb %v -> %v", thumb_before, thumb_after)
	testing.expect(t, undo_for_author(w, PERSON))
	moved_back := present_body(t, w)
	testing.expect_value(t, moved_back.bounds.y, before.bounds.y)
}

@(private = "file")
present_body :: proc(t: ^testing.T, w: ^Window) -> dagda.Canvas_Element {
	testing.expect(t, present_enter(w, w.selected))
	defer present_exit(w)
	for el in window_canvas(w).elements {
		if el.info.role == "present.body" { return el }
	}
	testing.expect(t, false, "Present draws the body")
	return {}
}

@(private = "file")
thumbnail_body_y :: proc(w: ^Window, id: dagda.Object_Id) -> f32 {
	for el in window_canvas(w).elements {
		if el.info.role == "thumbnail.body" { return el.bounds.y }
	}
	return -1
}

// struck reports whether a styled text span strikes through byte at of
// the element id; id 0 matches any element.
@(private = "file")
struck :: proc(w: ^Window, id: dagda.Object_Id, at: int) -> bool {
	for entry in w.format.styled {
		if id != 0 && entry.id != id { continue }
		for span in entry.spans {
			if span.style.strikethrough.? or_else false {
				if span.start <= at && at < span.end { return true }
			}
		}
	}
	return false
}

@(test)
test_strikethrough_command_toggles_shows_mixed_and_draws :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	body := body_with(t, w, "strike this word")
	select_text(w, body, 7, 11)
	testing.expect(t, command_available(w, .Strikethrough))
	before := deck.history_len(w.doc)
	testing.expect(t, command_run(w, .Strikethrough, .Local))
	testing.expect_value(t, deck.history_len(w.doc), before + 1)
	testing.expect_value(t, format_button_state(w, deck.STRIKETHROUGH), dagda.Toggle_State.On)
	// The editor draws it, the Format menu checks it and the ribbon shows it on.
	window_canvas(w)
	testing.expect(t, struck(w, body.info.id, 8))
	testing.expect(t, !struck(w, body.info.id, 2))
	checked, has := find_menu_check(w, command_id(w, .Strikethrough)^)
	testing.expect(t, has && checked)
	state, toggle := ribbon_toggle_state(w, .Strikethrough)
	testing.expect(t, toggle)
	testing.expect_value(t, state, dagda.Toggle_State.On)
	// A wider selection is mixed and unchecked, and the command then strikes all of it.
	select_text(w, body, 0, 16)
	window_canvas(w)
	testing.expect_value(t, format_button_state(w, deck.STRIKETHROUGH), dagda.Toggle_State.Mixed)
	state, _ = ribbon_toggle_state(w, .Strikethrough)
	testing.expect_value(t, state, dagda.Toggle_State.Mixed)
	checked, _ = find_menu_check(w, command_id(w, .Strikethrough)^)
	testing.expect(t, !checked)
	testing.expect(t, command_run(w, .Strikethrough, .Local))
	testing.expect_value(t, format_button_state(w, deck.STRIKETHROUGH), dagda.Toggle_State.On)
	// Present draws it too.
	testing.expect(t, present_enter(w, w.selected))
	window_canvas(w)
	testing.expect(t, struck(w, 0, 2))
	present_exit(w)
	// Again takes it off, in one step that undo reverses.
	select_text(w, body, 0, 16)
	testing.expect(t, command_run(w, .Strikethrough, .Local))
	testing.expect_value(t, format_button_state(w, deck.STRIKETHROUGH), dagda.Toggle_State.Off)
	testing.expect_value(t, len(body.format.runs), 0)
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, format_button_state(w, deck.STRIKETHROUGH), dagda.Toggle_State.On)
	// At a caret it sets the style the next typed text takes, and the
	// typed text keeps it.
	testing.expect(t, deck.edit_format(w.doc, {body.info.id, body.revision}, {start = 0, end = 16, bit = deck.STRIKETHROUGH}, PERSON).changed)
	select_text(w, body, 16, 16)
	testing.expect(t, command_run(w, .Strikethrough, .Local))
	typing, typed := w.format.typing.?
	testing.expect(t, typed && typing.bits & deck.STRIKETHROUGH != 0)
	window_canvas(w)
	testing.expect(t, w.format.typing_entry[0].style.strikethrough.? or_else false)
}

@(test)
test_strikethrough_reaches_every_selected_box_and_html_paste :: proc(t: ^testing.T) {
	text: strings.Builder
	defer strings.builder_destroy(&text)
	runs: [dynamic]deck.Run
	defer delete(runs)
	testing.expect(t, parse_html_paste(`<p>a <s>b</s> <del>c</del> <span style="text-decoration: line-through underline">d</span></p>`, false, &text, &runs))
	testing.expect_value(t, strings.to_string(text), "a b c d")
	want := [3]u8{deck.STRIKETHROUGH, deck.STRIKETHROUGH, deck.STRIKETHROUGH | deck.UNDERLINE}
	if testing.expect_value(t, len(runs), 3) {
		for r, i in runs { testing.expect_value(t, r.style.bits, want[i]) }
	}
}
