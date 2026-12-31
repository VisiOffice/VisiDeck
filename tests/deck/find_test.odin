package deck_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"

@(test)
test_find_order_slides_layers_and_notes :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Alpha title", "Alpha two"}), deck.Error.None)
	defer deck.destroy(&d)

	order, _ := deck.slide_order(&d)
	s1 := deck.slide_by_id(&d, order[0])
	s2 := deck.slide_by_id(&d, order[1])

	testing.expect(t, deck.commit(&d, deck.target_of(deck.field_snapshot(s1, deck.body_field(s1))), "alpha body", PERSON).changed)
	testing.expect(t, deck.commit(&d, deck.target_of(deck.field_snapshot(s1, &s1.notes)), "alpha notes", PERSON).changed)
	box_id, berr := deck.insert_text_box(&d, s1.id, {1_000_000, 1_000_000, 2_000_000, 1_000_000}, PERSON)
	testing.expect_value(t, berr, deck.Error.None)
	box_snap, _ := deck.snapshot(&d, box_id)
	testing.expect(t, deck.commit(&d, deck.target_of(box_snap), "alpha box", PERSON).changed)

	testing.expect(t, deck.commit(&d, deck.target_of(deck.field_snapshot(s2, &s2.notes)), "alpha s2 notes", PERSON).changed)

	matches: [dynamic]deck.Find_Match
	defer delete(matches)
	count := deck.find_matches(&d, "alpha", {}, &matches)
	testing.expect_value(t, count, 6)
	testing.expect_value(t, len(matches), 6)

	// Slide 1: title -> body -> text box -> notes, then Slide 2: title -> notes.
	testing.expect_value(t, matches[0].field, deck.title_field(s1).info.id)
	testing.expect_value(t, matches[0].is_notes, false)
	testing.expect_value(t, matches[1].field, deck.body_field(s1).info.id)
	testing.expect_value(t, matches[2].field, box_id)
	testing.expect_value(t, matches[3].field, s1.notes.info.id)
	testing.expect_value(t, matches[3].is_notes, true)
	testing.expect_value(t, matches[4].field, deck.title_field(s2).info.id)
	testing.expect_value(t, matches[5].field, s2.notes.info.id)
	testing.expect_value(t, matches[5].is_notes, true)

	// Restacking the text box to layer 0 (behind title) changes search order to match layer order.
	_, box_rev := deck.object_revision(&d, box_id)
	testing.expect(t, deck.change_layer(&d, {id = box_id, base_revision = box_rev}, 0, PERSON).changed)
	count = deck.find_matches(&d, "alpha", {}, &matches)
	testing.expect_value(t, count, 6)
	testing.expect_value(t, matches[0].field, box_id)
	testing.expect_value(t, matches[1].field, deck.title_field(s1).info.id)
	testing.expect_value(t, matches[2].field, deck.body_field(s1).info.id)
	testing.expect_value(t, matches[3].field, s1.notes.info.id)
}

@(test)
test_find_case_whole_word_and_graphemes :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Plan planning replan plan_1 (plan).", "Caf\u00e9 CAF\u00c9 Cafe\u0301 CAFE\u0301 \U0001F468\u200d\U0001F469\u200d\U0001F467"}), deck.Error.None)
	defer deck.destroy(&d)

	matches: [dynamic]deck.Find_Match
	defer delete(matches)

	// Case-insensitive substring: all 5 "plan" occurrences.
	testing.expect_value(t, deck.find_matches(&d, "plan", {}, &matches), 5)

	// Match case: excludes leading "Plan".
	testing.expect_value(t, deck.find_matches(&d, "plan", {match_case = true}, &matches), 4)

	// Whole word (case-insensitive): only "Plan" and "(plan)".
	testing.expect_value(t, deck.find_matches(&d, "plan", {whole_word = true}, &matches), 2)
	testing.expect_value(t, matches[0].start, 0)
	testing.expect_value(t, matches[0].end, 4)

	// Whole word + match case: only "(plan)".
	testing.expect_value(t, deck.find_matches(&d, "plan", {match_case = true, whole_word = true}, &matches), 1)
	testing.expect_value(t, matches[0].start, 29)
	testing.expect_value(t, matches[0].end, 33)

	// Unicode case folding on precomposed é/É and decomposed e+U+0301 / E+U+0301.
	testing.expect_value(t, deck.find_matches(&d, "caf\u00e9", {}, &matches), 2)
	testing.expect_value(t, deck.find_matches(&d, "caf\u00e9", {match_case = true}, &matches), 0)
	testing.expect_value(t, deck.find_matches(&d, "Caf\u00e9", {match_case = true}, &matches), 1)
	testing.expect_value(t, deck.find_matches(&d, "cafe\u0301", {}, &matches), 2)

	// Grapheme boundaries: "Cafe" MUST NOT match inside "Cafe\u0301",
	// standalone combining accent MUST NOT match inside "Cafe\u0301",
	// and individual emoji codepoints MUST NOT match inside the ZWJ family sequence.
	testing.expect_value(t, deck.find_matches(&d, "Cafe", {}, &matches), 0)
	testing.expect_value(t, deck.find_matches(&d, "\u0301", {}, &matches), 0)
	testing.expect_value(t, deck.find_matches(&d, "\U0001F468", {}, &matches), 0)
	testing.expect_value(t, deck.find_matches(&d, "\U0001F469", {}, &matches), 0)
	testing.expect_value(t, deck.find_matches(&d, "\U0001F468\u200d\U0001F469\u200d\U0001F467", {}, &matches), 1)
}

@(test)
test_replace_match_preserves_formatting_and_inherits_first_char :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Hello world today", "Second"}), deck.Error.None)
	defer deck.destroy(&d)

	order, _ := deck.slide_order(&d)
	s1 := deck.slide_by_id(&d, order[0])
	// Make "Hello" italic (0..5), "wo" bold (6..8), "rld" plain (8..11), "today" underline (12..17).
	testing.expect(t, deck.edit_format(&d, deck.target_of(deck.snapshot_of(s1)), {start = 0, end = 5, bit = deck.ITALIC, enabled = true}, PERSON).changed)
	testing.expect(t, deck.edit_format(&d, deck.target_of(deck.snapshot_of(s1)), {start = 6, end = 8, bit = deck.BOLD, enabled = true}, PERSON).changed)
	testing.expect(t, deck.edit_format(&d, deck.target_of(deck.snapshot_of(s1)), {start = 12, end = 17, bit = deck.UNDERLINE, enabled = true}, PERSON).changed)

	matches: [dynamic]deck.Find_Match
	defer delete(matches)
	testing.expect_value(t, deck.find_matches(&d, "world", {}, &matches), 1)

	res := deck.replace_match(&d, matches[0], "presentation", PERSON)
	testing.expect(t, res.changed)
	testing.expect_value(t, string(deck.title_field(s1).text), "Hello presentation today")
	// "Hello" stays italic, "presentation" takes 'w's bold style, "today" stays underlined.
	testing.expect_value(t, deck.style_at(deck.title_field(s1).format, 0), deck.ITALIC)
	testing.expect_value(t, deck.style_at(deck.title_field(s1).format, 6), deck.BOLD)
	testing.expect_value(t, deck.style_at(deck.title_field(s1).format, 17), deck.BOLD)
	testing.expect_value(t, deck.style_at(deck.title_field(s1).format, 19), deck.UNDERLINE)
}

@(test)
test_replace_all_single_undo_preserves_formatting_and_origin :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Alpha one", "Alpha two"}), deck.Error.None)
	defer deck.destroy(&d)

	order, _ := deck.slide_order(&d)
	s1 := deck.slide_by_id(&d, order[0])
	s2 := deck.slide_by_id(&d, order[1])

	// Formatted body on slide 1 with two paragraphs, centered second paragraph, and bold "alpha".
	testing.expect(t, deck.commit(&d, deck.target_of(deck.field_snapshot(s1, deck.body_field(s1))), "first alpha\nsecond alpha end", PERSON).changed)
	testing.expect(t, deck.edit_format(&d, deck.target_of(deck.field_snapshot(s1, deck.body_field(s1))), {start = 6, end = 11, bit = deck.BOLD, enabled = true}, PERSON).changed)
	testing.expect(t, deck.edit_format(&d, deck.target_of(deck.field_snapshot(s1, deck.body_field(s1))), {start = 12, end = 28, align = .Center}, PERSON).changed)
	testing.expect(t, deck.edit_format(&d, deck.target_of(deck.field_snapshot(s1, deck.body_field(s1))), {start = 25, end = 28, bit = deck.ITALIC, enabled = true}, PERSON).changed)

	// Text box on slide 1 and speaker notes on slide 2.
	box_id, _ := deck.insert_text_box(&d, s1.id, {1_000_000, 1_000_000, 2_000_000, 1_000_000}, PERSON)
	bsnap, _ := deck.snapshot(&d, box_id)
	testing.expect(t, deck.commit(&d, deck.target_of(bsnap), "box alpha", PERSON).changed)
	testing.expect(t, deck.commit(&d, deck.target_of(deck.field_snapshot(s2, &s2.notes)), "notes alpha", PERSON).changed)

	history_before := deck.history_len(&d)

	// Dry-run preview does not mutate the deck.
	dry_count, dry_res := deck.replace_all(&d, "alpha", "beta", {}, AGENT, apply = false)
	testing.expect_value(t, dry_count, 6)
	testing.expect(t, !dry_res.changed)
	testing.expect_value(t, deck.history_len(&d), history_before)

	// Apply as AGENT: all 6 occurrences across 2 slides, 5 fields in ONE undo step.
	replaced, res := deck.replace_all(&d, "alpha", "beta", {}, AGENT)
	testing.expect_value(t, replaced, 6)
	testing.expect(t, res.changed)
	testing.expect_value(t, deck.history_len(&d), history_before + 1)

	info, has_info := deck.history_at(&d, deck.history_len(&d) - 1)
	testing.expect(t, has_info)
	testing.expect_value(t, info.actor, AGENT)

	testing.expect_value(t, string(deck.title_field(s1).text), "beta one")
	testing.expect_value(t, string(deck.body_field(s1).text), "first beta\nsecond beta end")
	testing.expect_value(t, deck.style_at(deck.body_field(s1).format, 6), deck.BOLD)
	testing.expect_value(t, deck.style_at(deck.body_field(s1).format, 9), deck.BOLD)
	testing.expect_value(t, deck.alignment_at(deck.body_field(s1).format, 0), dagda.Label_H_Align.Left)
	testing.expect_value(t, deck.alignment_at(deck.body_field(s1).format, 1), dagda.Label_H_Align.Center)
	testing.expect_value(t, deck.style_at(deck.body_field(s1).format, 23), deck.ITALIC)
	bsnap2, _ := deck.snapshot(&d, box_id)
	testing.expect_value(t, bsnap2.text, "box beta")
	testing.expect_value(t, string(deck.title_field(s2).text), "beta two")
	testing.expect_value(t, string(s2.notes.text), "notes beta")

	// ONE undo reverses all 6 replacements and restores original formatting.
	ures := deck.undo(&d, PERSON)
	testing.expect_value(t, ures.err, deck.Error.None)
	testing.expect_value(t, deck.history_len(&d), history_before)
	testing.expect_value(t, string(deck.title_field(s1).text), "Alpha one")
	testing.expect_value(t, string(deck.body_field(s1).text), "first alpha\nsecond alpha end")
	testing.expect_value(t, deck.style_at(deck.body_field(s1).format, 6), deck.BOLD)
	testing.expect_value(t, deck.style_at(deck.body_field(s1).format, 25), deck.ITALIC)
	bsnap3, _ := deck.snapshot(&d, box_id)
	testing.expect_value(t, bsnap3.text, "box alpha")
	testing.expect_value(t, string(deck.title_field(s2).text), "Alpha two")
	testing.expect_value(t, string(s2.notes.text), "notes alpha")

	// ONE redo reapplies all 6 replacements.
	rres := deck.redo(&d, PERSON)
	testing.expect_value(t, rres.err, deck.Error.None)
	testing.expect_value(t, string(deck.title_field(s1).text), "beta one")
	testing.expect_value(t, string(s2.notes.text), "notes beta")

	// If a peer edits one of the affected fields, undo is refused cleanly.
	testing.expect(t, deck.commit(&d, deck.target_of(deck.field_snapshot(s2, &s2.notes)), "peer edit", PEER).changed)
	conflict := deck.undo(&d, PERSON)
	testing.expect_value(t, conflict.err, deck.Error.Undo_Conflict)
	testing.expect_value(t, string(s2.notes.text), "peer edit")
	testing.expect_value(t, string(deck.title_field(s1).text), "beta one")
}

@(test)
test_replace_all_then_align_survives_save_reload :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"One", "Two"}), deck.Error.None)
	defer deck.destroy(&d)

	order, _ := deck.slide_order(&d)
	s := deck.slide_by_id(&d, order[1])
	testing.expect(t, deck.commit(&d, deck.target_of(deck.field_snapshot(s, deck.body_field(s))), "alpha\nsecond", PERSON).changed)

	// Center paragraph 0 -> Replace All -> right-align paragraph 1 -> save -> reload.
	testing.expect(t, deck.edit_format(&d, deck.target_of(deck.field_snapshot(s, deck.body_field(s))), {start = 0, end = 5, align = .Center}, PERSON).changed)
	n, rres := deck.replace_all(&d, "alpha", "beta", {}, PERSON)
	testing.expect_value(t, rres.err, deck.Error.None)
	testing.expect_value(t, n, 1)
	testing.expect(t, deck.edit_format(&d, deck.target_of(deck.field_snapshot(s, deck.body_field(s))), {start = 5, end = 11, align = .Right}, PERSON).changed)
	testing.expect_value(t, deck.alignment_at(deck.body_field(s).format, 0), dagda.Label_H_Align.Center)
	testing.expect_value(t, deck.alignment_at(deck.body_field(s).format, 1), dagda.Label_H_Align.Right)
	testing.expect_value(t, len(deck.body_field(s).format.paragraphs), 2)
	testing.expect_value(t, len(deck.body_field(s).format.aligns), 2)

	data, serr := deck.save(&d)
	testing.expect_value(t, serr, deck.Codec_Error.None)
	defer delete(data)

	reloaded: deck.Deck
	testing.expect_value(t, deck.load(&reloaded, data), deck.Codec_Error.None)
	defer deck.destroy(&reloaded)
	o2, _ := deck.slide_order(&reloaded)
	s2 := deck.slide_by_id(&reloaded, o2[1])
	testing.expect_value(t, deck.alignment_at(deck.body_field(s2).format, 0), dagda.Label_H_Align.Center)
	testing.expect_value(t, deck.alignment_at(deck.body_field(s2).format, 1), dagda.Label_H_Align.Right)
}

@(test)
test_replace_all_preserves_full_paragraph_styles :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"One", "Two"}), deck.Error.None)
	defer deck.destroy(&d)

	order, _ := deck.slide_order(&d)
	s := deck.slide_by_id(&d, order[1])
	testing.expect(t, deck.commit(&d, deck.target_of(deck.field_snapshot(s, deck.body_field(s))), "alpha item\nsecond alpha", PERSON).changed)

	p0_style := deck.Paragraph_Style{
		mask         = deck.PARA_MASK_ALL,
		align        = .Justify,
		bullet_kind  = .Char,
		bullet_char  = '•',
		level        = 2,
		margin_left  = 457_200,
		indent       = -228_600,
		line_spacing = 1250,
		space_before = 300,
		space_after  = 600,
	}
	p1_style := deck.Paragraph_Style{
		mask         = deck.PARA_ALIGN | deck.PARA_BULLET | deck.PARA_LEVEL | deck.PARA_LINE_SPACING,
		align        = .Right,
		bullet_kind  = .Arabic,
		level        = 1,
		line_spacing = 1500,
	}
	deck.body_field(s).format.paragraphs.allocator = d.allocator
	deck.body_field(s).format.aligns.allocator = d.allocator
	testing.expect(t, deck.add_paragraph_style(&deck.body_field(s).format, 0, p0_style))
	testing.expect(t, deck.add_paragraph_style(&deck.body_field(s).format, 1, p1_style))

	// Replace All with a multiline replacement on paragraph 0 and single-line on paragraph 1.
	n, rres := deck.replace_all(&d, "alpha", "beta\ngamma", {}, PERSON)
	testing.expect_value(t, rres.err, deck.Error.None)
	testing.expect_value(t, n, 2)
	testing.expect_value(t, string(deck.body_field(s).text), "beta\ngamma item\nsecond beta\ngamma")
	testing.expect_value(t, deck.paragraph_style_at(deck.body_field(s).format, 0), p0_style)
	testing.expect_value(t, deck.paragraph_style_at(deck.body_field(s).format, 1), p0_style)
	testing.expect_value(t, deck.paragraph_style_at(deck.body_field(s).format, 2), p1_style)
	testing.expect_value(t, deck.paragraph_style_at(deck.body_field(s).format, 3), p1_style)
	// Paragraphs 0 and 1 are justified, 2 and 3 right aligned.
	testing.expect_value(t, len(deck.body_field(s).format.aligns), 4)
	testing.expect_value(t, deck.alignment_at(deck.body_field(s).format, 0), dagda.Label_H_Align.Justify)
	testing.expect_value(t, deck.alignment_at(deck.body_field(s).format, 1), dagda.Label_H_Align.Justify)
	testing.expect_value(t, deck.alignment_at(deck.body_field(s).format, 2), dagda.Label_H_Align.Right)
	testing.expect_value(t, deck.alignment_at(deck.body_field(s).format, 3), dagda.Label_H_Align.Right)

	data, serr := deck.save(&d)
	testing.expect_value(t, serr, deck.Codec_Error.None)
	defer delete(data)
	reloaded: deck.Deck
	testing.expect_value(t, deck.load(&reloaded, data), deck.Codec_Error.None)
	defer deck.destroy(&reloaded)
	o2, _ := deck.slide_order(&reloaded)
	s2 := deck.slide_by_id(&reloaded, o2[1])
	testing.expect_value(t, deck.paragraph_style_at(deck.body_field(s2).format, 0), p0_style)
	testing.expect_value(t, deck.paragraph_style_at(deck.body_field(s2).format, 1), p0_style)
	testing.expect_value(t, deck.paragraph_style_at(deck.body_field(s2).format, 2), p1_style)
	testing.expect_value(t, deck.paragraph_style_at(deck.body_field(s2).format, 3), p1_style)
}
