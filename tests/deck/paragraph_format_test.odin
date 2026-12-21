package deck_test

import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"

// Issue #52: highlight, Clear Formatting, Change Case, numbered lists and
// vertical alignment of placeholders and text boxes.

@(private = "file")
body_of :: proc(d: ^deck.Deck) -> ^deck.Field {
	return deck.body_field(deck.slide_by_id(d, d.order[0]))
}

@(private = "file")
set_text :: proc(t: ^testing.T, d: ^deck.Deck, f: ^deck.Field, text: string) {
	testing.expect(t, deck.commit(d, {f.info.id, f.revision}, text, PERSON).changed)
}

YELLOW :: u32(0x01_FFFF00)

@(test)
test_highlight_is_one_step_and_reports_mixed :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Body"}), deck.Error.None)
	defer deck.destroy(&d)
	f := body_of(&d)
	set_text(t, &d, f, "mark this word")
	before := deck.history_len(&d)
	testing.expect(t, deck.edit_format(&d, {f.info.id, f.revision}, {start = 5, end = 9, property = .Highlight, value = {highlight = YELLOW}}, PERSON).changed)
	testing.expect_value(t, deck.history_len(&d), before + 1)
	state, colour := deck.highlight_state(f.format, 5, 9)
	testing.expect_value(t, state, dagda.Toggle_State.On)
	testing.expect_value(t, colour, YELLOW)
	state, _ = deck.highlight_state(f.format, 0, 9)
	testing.expect_value(t, state, dagda.Toggle_State.Mixed)
	state, _ = deck.highlight_state(f.format, 0, 4)
	testing.expect_value(t, state, dagda.Toggle_State.Off)
	// It survives a save and load (format v10's Character.highlight).
	data, err := deck.save(&d)
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(data)
	other: deck.Deck
	testing.expect_value(t, deck.init(&other, {"x", "y"}), deck.Error.None)
	defer deck.destroy(&other)
	testing.expect_value(t, deck.load(&other, data), deck.Codec_Error.None)
	testing.expect_value(t, deck.character_at(body_of(&other).format, 6).highlight, YELLOW)
	// Removing it is the same edit with no colour.
	testing.expect(t, deck.edit_format(&d, {f.info.id, f.revision}, {start = 0, end = 14, property = .Highlight}, PERSON).changed)
	testing.expect_value(t, len(f.format.runs), 0)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.character_at(f.format, 6).highlight, YELLOW)
}

@(test)
test_clear_formatting_resets_characters_and_alignment :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Body"}), deck.Error.None)
	defer deck.destroy(&d)
	f := body_of(&d)
	set_text(t, &d, f, "one\n- two")
	target :: proc(f: ^deck.Field) -> dagda.Action_Target { return {f.info.id, f.revision} }
	testing.expect(t, deck.edit_format(&d, target(f), {start = 0, end = 9, bit = deck.BOLD, enabled = true}, PERSON).changed)
	testing.expect(t, deck.edit_format(&d, target(f), {start = 0, end = 9, property = .Ink, value = {ink = 0x01_FF0000}}, PERSON).changed)
	testing.expect(t, deck.edit_format(&d, target(f), {start = 0, end = 9, align = .Center}, PERSON).changed)
	testing.expect(t, deck.commit_list(&d, target(f), "- one\n- two", PERSON, .Number).changed)
	before := deck.history_len(&d)
	testing.expect(t, deck.edit_format(&d, target(f), {start = 0, end = len(f.text), property = .Clear}, PERSON).changed)
	testing.expect_value(t, deck.history_len(&d), before + 1)
	testing.expect_value(t, len(f.format.runs), 0)
	testing.expect_value(t, deck.alignment_at(f.format, 0), dagda.Label_H_Align.Left)
	// The list stays a numbered list.
	testing.expect_value(t, string(f.text), "1. one\n2. two")
	testing.expect(t, deck.is_numbered(deck.paragraph_style_at(f.format, 1)))
	// At a caret it clears the caret's paragraph.
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect(t, deck.edit_format(&d, target(f), {start = 2, end = 2, property = .Clear}, PERSON).changed)
	testing.expect_value(t, deck.alignment_at(f.format, 0), dagda.Label_H_Align.Left)
	testing.expect_value(t, deck.alignment_at(f.format, 1), dagda.Label_H_Align.Center)
	testing.expect_value(t, deck.style_at(f.format, 1), deck.BOLD)
}

@(test)
test_change_case_keeps_character_styles :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Body"}), deck.Error.None)
	defer deck.destroy(&d)
	f := body_of(&d)
	set_text(t, &d, f, "hello WORLD. new ıdea\nsecond line")
	target :: proc(f: ^deck.Field) -> dagda.Action_Target { return {f.info.id, f.revision} }
	// "WORLD" is bold.
	testing.expect(t, deck.edit_format(&d, target(f), {start = 6, end = 11, bit = deck.BOLD, enabled = true}, PERSON).changed)
	n := len(f.text)
	cases := [4]struct{mode: deck.Text_Case, want: string}{
		{.Upper, "HELLO WORLD. NEW IDEA\nSECOND LINE"},
		{.Lower, "hello world. new idea\nsecond line"},
		{.Sentence, "Hello world. New idea\nSecond line"},
		{.Capitalize, "Hello World. New Idea\nSecond Line"},
	}
	for c in cases {
		before := deck.history_len(&d)
		testing.expect(t, deck.change_case(&d, target(f), 0, len(f.text), c.mode, PERSON).changed)
		testing.expect_value(t, deck.history_len(&d), before + 1)
		testing.expect_value(t, string(f.text), c.want)
		// "ı" is two bytes and "I" one; the bold word does not move.
		testing.expect_value(t, deck.style_at(f.format, 6), deck.BOLD)
		testing.expect_value(t, deck.style_at(f.format, 10), deck.BOLD)
		testing.expect_value(t, deck.style_at(f.format, 11), u8(0))
	}
	testing.expect(t, !deck.change_case(&d, target(f), 0, len(f.text), .Capitalize, PERSON).changed)
	// Part of a word: only the selected letters change.
	testing.expect(t, deck.change_case(&d, target(f), 1, 3, .Upper, PERSON).changed)
	testing.expect(t, strings.has_prefix(string(f.text), "HELlo"))
	testing.expect_value(t, deck.change_case(&d, target(f), 0, n + 50, .Upper, PERSON).err, deck.Error.Invalid_Position)

	// List markers stay as they are, and an item's text starts a sentence.
	set_text(t, &d, f, "- first item\n  - second ITEM")
	testing.expect(t, deck.commit_list(&d, target(f), "- first item\n  - second ITEM", PERSON, .Number).changed)
	testing.expect_value(t, string(f.text), "1. first item\n  a. second ITEM")
	testing.expect(t, deck.change_case(&d, target(f), 0, len(f.text), .Upper, PERSON).changed)
	testing.expect_value(t, string(f.text), "1. FIRST ITEM\n  a. SECOND ITEM")
	testing.expect(t, deck.change_case(&d, target(f), 0, len(f.text), .Sentence, PERSON).changed)
	testing.expect_value(t, string(f.text), "1. First item\n  a. Second item")
	set_text(t, &d, f, "- bullet ONE")
	testing.expect(t, deck.change_case(&d, target(f), 0, len(f.text), .Sentence, PERSON).changed)
	testing.expect_value(t, string(f.text), "- Bullet one")
}

@(test)
test_numbering_counts_across_levels :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Body"}), deck.Error.None)
	defer deck.destroy(&d)
	f := body_of(&d)
	set_text(t, &d, f, "- one\n  - sub\n  - sub\n- two\n    - deep\n- three")
	target :: proc(f: ^deck.Field) -> dagda.Action_Target { return {f.info.id, f.revision} }
	before := deck.history_len(&d)
	testing.expect(t, deck.commit_list(&d, target(f), string(f.text), PERSON, .Number).changed)
	testing.expect_value(t, deck.history_len(&d), before + 1)
	testing.expect_value(t, string(f.text), "1. one\n  a. sub\n  b. sub\n2. two\n    i. deep\n3. three")
	testing.expect_value(t, deck.paragraph_style_at(f.format, 1).bullet_kind, deck.Bullet_Kind.Alpha_Lower)
	level, at, marker, ok := deck.paragraph_list_item(f.format, 4, "    i. deep")
	testing.expect(t, ok)
	testing.expect_value(t, level, 2)
	testing.expect_value(t, at, 7)
	testing.expect_value(t, marker, "i. ")
	// Indenting a numbered item renumbers it at its new level.
	testing.expect(t, deck.commit_list(&d, target(f), "1. one\n  a. sub\n  b. sub\n  2. two\n    i. deep\n3. three", PERSON).changed)
	testing.expect_value(t, string(f.text), "1. one\n  a. sub\n  b. sub\n  c. two\n    i. deep\n2. three")
	// Plain text starts the count again.
	testing.expect(t, deck.commit_list(&d, target(f), "1. one\n  sub\n  b. sub\n  c. two\n    i. deep\n2. three", PERSON, .Unnumber, 1, 1).changed)
	testing.expect_value(t, string(f.text), "1. one\n  sub\n  a. sub\n  b. two\n    i. deep\n1. three")
	// Bold text inside an item keeps its place when a number grows.
	set_text(t, &d, f, "- a\n- b\n- c\n- d\n- e\n- f\n- g\n- h\n- i\n- j")
	testing.expect(t, deck.edit_format(&d, target(f), {start = len(f.text) - 1, end = len(f.text), bit = deck.BOLD, enabled = true}, PERSON).changed)
	testing.expect(t, deck.commit_list(&d, target(f), string(f.text), PERSON, .Number).changed)
	testing.expect(t, strings.has_suffix(string(f.text), "9. i\n10. j"))
	testing.expect_value(t, deck.style_at(f.format, len(f.text) - 1), deck.BOLD)
	testing.expect_value(t, deck.style_at(f.format, len(f.text) - 2), u8(0))
	// Numbering and its numbers survive a save and load.
	data, err := deck.save(&d)
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(data)
	other: deck.Deck
	testing.expect_value(t, deck.init(&other, {"x", "y"}), deck.Error.None)
	defer deck.destroy(&other)
	testing.expect_value(t, deck.load(&other, data), deck.Codec_Error.None)
	testing.expect_value(t, string(body_of(&other).text), string(f.text))
	testing.expect(t, deck.is_numbered(deck.paragraph_style_at(body_of(&other).format, 9)))
	// Undo restores the bullets.
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect(t, strings.has_prefix(string(f.text), "- a\n"))
	testing.expect(t, strings.has_suffix(string(f.text), "\n- j"))
}

@(test)
test_renumber_moves_offsets :: proc(t: ^testing.T) {
	f: deck.Formatting
	defer deck.free_format(f)
	for p in 0 ..< 3 { deck.add_paragraph_style(&f, p, {mask = deck.PARA_BULLET, bullet_kind = .Roman_Upper}) }
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	out: deck.Formatting
	defer deck.free_format(out)
	text := "I. a\nI. b\nI. c"
	caret := len(text)
	changed, ok := deck.renumber_list(&b, text, f, &out, {&caret})
	testing.expect(t, changed && ok)
	testing.expect_value(t, strings.to_string(b), "I. a\nII. b\nIII. c")
	testing.expect_value(t, caret, len("I. a\nII. b\nIII. c"))
}

@(test)
test_text_valign_for_placeholders_boxes_and_shapes :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Body"}), deck.Error.None)
	defer deck.destroy(&d)
	s := deck.slide_by_id(&d, d.order[0])
	body := body_of(&d)
	box, err := deck.insert_text_box(&d, s.id, {914_400, 914_400, 2_000_000, 1_000_000}, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	shape, serr := deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = {3_000_000, 3_000_000, 2_000_000, 1_000_000}}, PERSON)
	testing.expect_value(t, serr, deck.Error.None)
	s = deck.slide_by_id(&d, d.order[0])
	for id, i in ([3]dagda.Object_Id{body.info.id, box, shape}) {
		v, ok := deck.text_valign(&d, s, id)
		testing.expect(t, ok)
		testing.expect_value(t, v, i == 2 ? deck.Text_V_Align.Middle : deck.Text_V_Align.Top)
	}
	ids := []dagda.Object_Id{body.info.id, box, shape}
	before := deck.history_len(&d)
	testing.expect(t, deck.set_text_valign(&d, s.id, ids, .Bottom, PERSON).changed)
	testing.expect_value(t, deck.history_len(&d), before + 1)
	for id in ids {
		v, _ := deck.text_valign(&d, s, id)
		testing.expect_value(t, v, deck.Text_V_Align.Bottom)
	}
	// Already there: nothing to record.
	testing.expect(t, !deck.set_text_valign(&d, s.id, ids, .Bottom, PERSON).changed)
	// Top on a text box is its default, stored as inherited.
	testing.expect(t, deck.set_text_valign(&d, s.id, {box}, .Top, PERSON).changed)
	testing.expect_value(t, deck.text_box(s, box).body_props.valign, deck.Text_V_Align.Inherit)
	// A save keeps the choices.
	data, cerr := deck.save(&d)
	testing.expect_value(t, cerr, deck.Codec_Error.None)
	defer delete(data)
	other: deck.Deck
	testing.expect_value(t, deck.init(&other, {"x", "y"}), deck.Error.None)
	defer deck.destroy(&other)
	testing.expect_value(t, deck.load(&other, data), deck.Codec_Error.None)
	os := deck.slide_by_id(&other, other.order[0])
	v, _ := deck.text_valign(&other, os, body.info.id)
	testing.expect_value(t, v, deck.Text_V_Align.Bottom)
	v, _ = deck.text_valign(&other, os, shape)
	testing.expect_value(t, v, deck.Text_V_Align.Bottom)
	// Undo puts everything back in one step.
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	for id, i in ids {
		v, _ = deck.text_valign(&d, s, id)
		testing.expect_value(t, v, i == 2 ? deck.Text_V_Align.Middle : deck.Text_V_Align.Top)
	}
	testing.expect_value(t, deck.set_text_valign(&d, s.id, ids, .Inherit, PERSON).err, deck.Error.Invalid_Position)
}

@(test)
test_strikethrough_is_one_step_reports_mixed_and_round_trips :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Body"}), deck.Error.None)
	defer deck.destroy(&d)
	f := body_of(&d)
	set_text(t, &d, f, "strike this word")
	before := deck.history_len(&d)
	testing.expect(t, deck.edit_format(&d, {f.info.id, f.revision}, {start = 7, end = 11, bit = deck.STRIKETHROUGH, enabled = true}, PERSON).changed)
	testing.expect_value(t, deck.history_len(&d), before + 1)
	testing.expect_value(t, deck.range_state(f.format, 7, 11, deck.STRIKETHROUGH), dagda.Toggle_State.On)
	testing.expect_value(t, deck.range_state(f.format, 0, 11, deck.STRIKETHROUGH), dagda.Toggle_State.Mixed)
	testing.expect_value(t, deck.range_state(f.format, 0, 6, deck.STRIKETHROUGH), dagda.Toggle_State.Off)
	// Dagda draws it like underline.
	style := deck.run_style(deck.character_at(f.format, 8).bits)
	testing.expect_value(t, style.strikethrough.? or_else false, true)
	testing.expect(t, style.underline == nil)
	// It survives a save and load (format v10's Character bit 3).
	data, err := deck.save(&d)
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(data)
	other: deck.Deck
	testing.expect_value(t, deck.init(&other, {"x", "y"}), deck.Error.None)
	defer deck.destroy(&other)
	testing.expect_value(t, deck.load(&other, data), deck.Codec_Error.None)
	testing.expect_value(t, deck.character_at(body_of(&other).format, 8).bits, deck.STRIKETHROUGH)
	testing.expect_value(t, deck.character_at(body_of(&other).format, 2).bits, u8(0))
	// Clear Formatting takes it off; undo puts it back.
	testing.expect(t, deck.edit_format(&d, {f.info.id, f.revision}, {start = 0, end = len(f.text), property = .Clear}, PERSON).changed)
	testing.expect_value(t, deck.range_state(f.format, 7, 11, deck.STRIKETHROUGH), dagda.Toggle_State.Off)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.range_state(f.format, 7, 11, deck.STRIKETHROUGH), dagda.Toggle_State.On)
	// Turning it off again is one more step and leaves no run behind.
	testing.expect(t, deck.edit_format(&d, {f.info.id, f.revision}, {start = 7, end = 11, bit = deck.STRIKETHROUGH, enabled = false}, PERSON).changed)
	testing.expect_value(t, len(f.format.runs), 0)
}

@(test)
test_strikethrough_applies_to_every_selected_box_at_once :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Body"}), deck.Error.None)
	defer deck.destroy(&d)
	s := deck.slide_by_id(&d, d.order[0])
	title, body := deck.title_field(s), body_of(&d)
	set_text(t, &d, body, "and the body")
	before := deck.history_len(&d)
	ids := [2]dagda.Object_Id{title.info.id, body.info.id}
	testing.expect(t, deck.group_format(&d, s.id, ids[:], {bit = deck.STRIKETHROUGH, enabled = true}, PERSON).changed)
	testing.expect_value(t, deck.history_len(&d), before + 1)
	testing.expect_value(t, deck.range_state(title.format, 0, len(title.text), deck.STRIKETHROUGH), dagda.Toggle_State.On)
	testing.expect_value(t, deck.range_state(body.format, 0, len(body.text), deck.STRIKETHROUGH), dagda.Toggle_State.On)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, len(title.format.runs), 0)
	testing.expect_value(t, len(body.format.runs), 0)
}
