package deck_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"

@(test)
test_paint_format_character_alignment_and_single_undo :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Hello world", "Next"}), deck.Error.None)
	defer deck.destroy(&d)

	s := deck.slide_by_id(&d, d.order[0])
	f := deck.title_field(s)
	// Pre-style "world" with italic and an explicit colour so painting must replace it.
	testing.expect(t, deck.edit_format(&d, {f.info.id, f.revision}, {start = 6, end = 11, bit = deck.ITALIC, enabled = true}, PERSON).changed)
	testing.expect(t, deck.edit_format(&d, {f.info.id, f.revision}, {start = 6, end = 11, property = .Ink, value = {ink = deck.ink_value({200, 10, 10, 255})}}, PERSON).changed)

	before_hist := deck.history_len(&d)
	target := dagda.Action_Target{f.info.id, f.revision}
	paint := deck.Format_Paint{
		start       = 6,
		end         = 11,
		apply_char  = true,
		char_style  = {bits = deck.BOLD | deck.UNDERLINE, size = 2800, ink = deck.ink_value({10, 80, 200, 255})},
		apply_align = true,
		align       = .Right,
	}
	res := deck.paint_format(&d, target, paint, PERSON, "Liberation Serif")
	testing.expect(t, res.changed)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect_value(t, deck.history_len(&d), before_hist + 1)

	// Stale target is refused.
	testing.expect_value(t, deck.paint_format(&d, target, paint, PERSON).err, deck.Error.Stale_Revision)

	// Verify painted range and untouched prefix.
	testing.expect_value(t, deck.character_at(f.format, 0), deck.Character{})
	got := deck.character_at(f.format, 7)
	testing.expect_value(t, got.bits, deck.BOLD | deck.UNDERLINE)
	testing.expect_value(t, got.size, u16(2800))
	testing.expect_value(t, got.ink, deck.ink_value({10, 80, 200, 255}))
	testing.expect_value(t, deck.font_name(&d.fonts, got.family), "Liberation Serif")
	testing.expect_value(t, deck.alignment_at(f.format, 0), dagda.Label_H_Align.Right)

	// No-op paint adds no history entry.
	noop := deck.paint_format(&d, {f.info.id, f.revision}, paint, PERSON, "Liberation Serif")
	testing.expect(t, !noop.changed)
	testing.expect_value(t, noop.err, deck.Error.None)
	testing.expect_value(t, deck.history_len(&d), before_hist + 1)

	// One undo reverses all character and alignment changes together.
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	restored := deck.character_at(f.format, 7)
	testing.expect_value(t, restored.bits, deck.ITALIC)
	testing.expect_value(t, restored.size, u16(0))
	testing.expect_value(t, restored.family, u8(0))
	testing.expect_value(t, restored.ink, deck.ink_value({200, 10, 10, 255}))
	testing.expect_value(t, deck.alignment_at(f.format, 0), dagda.Label_H_Align.Left)

	// Redo reapplies them in one step.
	testing.expect_value(t, deck.redo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.character_at(f.format, 7).bits, deck.BOLD | deck.UNDERLINE)
	testing.expect_value(t, deck.alignment_at(f.format, 0), dagda.Label_H_Align.Right)

	// Ink-only paint preserves bold/underline/size/family and changes only colour.
	ink_only := deck.Format_Paint{
		start      = 6,
		end        = 11,
		apply_char = true,
		char_style = {ink = deck.ink_value({20, 150, 40, 255})},
		ink_only   = true,
	}
	testing.expect(t, deck.paint_format(&d, {f.info.id, f.revision}, ink_only, PERSON).changed)
	after_ink := deck.character_at(f.format, 7)
	testing.expect_value(t, after_ink.bits, deck.BOLD | deck.UNDERLINE)
	testing.expect_value(t, after_ink.size, u16(2800))
	testing.expect_value(t, deck.font_name(&d.fonts, after_ink.family), "Liberation Serif")
	testing.expect_value(t, after_ink.ink, deck.ink_value({20, 150, 40, 255}))

	// Format version is v10 on save/load round-trip.
	saved, cerr := deck.save(&d)
	defer delete(saved)
	testing.expect_value(t, cerr, deck.Codec_Error.None)
	testing.expect_value(t, deck.get_u32(saved, 8), u32(deck.FORMAT_VERSION))
}

@(test)
test_paint_format_body_list_and_indent_single_undo :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Next"}), deck.Error.None)
	defer deck.destroy(&d)

	s := deck.slide_by_id(&d, d.order[0])
	body := deck.body_field(s)
	testing.expect(t, deck.commit(&d, {body.info.id, body.revision}, "First line\nSecond line\nThird line", PERSON).changed)
	// Style Third line so we verify untouched lines keep shifted runs cleanly.
	testing.expect(t, deck.edit_format(&d, {body.info.id, body.revision}, {start = 23, end = 28, bit = deck.ITALIC, enabled = true}, PERSON).changed)

	// Reject list paint on a title field.
	testing.expect_value(t, deck.paint_format(&d, {deck.title_field(s).info.id, deck.title_field(s).revision}, {
		start = 0, end = 5, apply_list = true, bulleted = true, indent_level = 1,
	}, PERSON).err, deck.Error.Invalid_Position)

	before_hist := deck.history_len(&d)
	// Paint Second line ("Second" at bytes 11..17) with bold + center + bullet level 1.
	res := deck.paint_format(&d, {body.info.id, body.revision}, {
		start        = 11,
		end          = 17,
		apply_char   = true,
		char_style   = {bits = deck.BOLD, size = 1800},
		apply_align  = true,
		align        = .Center,
		apply_list   = true,
		bulleted     = true,
		indent_level = 1,
	}, PERSON)
	testing.expect(t, res.changed)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect_value(t, deck.history_len(&d), before_hist + 1)
	testing.expect_value(t, string(body.text), "First line\n  - Second line\nThird line")
	testing.expect_value(t, deck.alignment_at(body.format, 0), dagda.Label_H_Align.Left)
	testing.expect_value(t, deck.alignment_at(body.format, 1), dagda.Label_H_Align.Center)
	testing.expect_value(t, deck.alignment_at(body.format, 2), dagda.Label_H_Align.Left)
	// "Second" shifted right by 4 bytes ("  - ") -> bytes 15..21.
	testing.expect_value(t, deck.character_at(body.format, 15).bits, deck.BOLD)
	testing.expect_value(t, deck.character_at(body.format, 15).size, u16(1800))
	// "line" on line 2 stayed plain (bytes 22..26).
	testing.expect_value(t, deck.character_at(body.format, 22).bits, u8(0))
	// "Third" on line 3 shifted right by 4 bytes -> bytes 27..32 kept ITALIC.
	testing.expect_value(t, deck.character_at(body.format, 27).bits, deck.ITALIC)

	// One undo restores text, character runs, and alignment together.
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, string(body.text), "First line\nSecond line\nThird line")
	testing.expect_value(t, deck.alignment_at(body.format, 1), dagda.Label_H_Align.Left)
	testing.expect_value(t, deck.character_at(body.format, 11).bits, u8(0))
	testing.expect_value(t, deck.character_at(body.format, 23).bits, deck.ITALIC)

	// Redo restores the bulleted/styled line, then paint plain (unbulleted, indent 0) to strip prefix.
	testing.expect_value(t, deck.redo(&d, PERSON).err, deck.Error.None)
	testing.expect(t, deck.paint_format(&d, {body.info.id, body.revision}, {
		start        = 15,
		end          = 21,
		apply_char   = true,
		char_style   = {},
		apply_align  = true,
		align        = .Left,
		apply_list   = true,
		bulleted     = false,
		indent_level = 0,
	}, PERSON).changed)
	testing.expect_value(t, string(body.text), "First line\nSecond line\nThird line")
	testing.expect_value(t, deck.character_at(body.format, 11), deck.Character{})
	testing.expect_value(t, deck.character_at(body.format, 23).bits, deck.ITALIC)
}

@(test)
test_group_paint_mixed_objects_single_undo :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Next"}), deck.Error.None)
	defer deck.destroy(&d)

	s := deck.slide_by_id(&d, d.order[0])
	testing.expect(t, deck.commit(&d, {deck.body_field(s).info.id, deck.body_field(s).revision}, "Item", PERSON).changed)
	sh_id, sh_err := deck.insert_shape(&d, s.id, {
		kind = .Rectangle, rect = deck.DEFAULT_TITLE_RECT,
		fill = deck.color_from_rgba({10, 20, 30, 255}), outline = deck.color_from_rgba({40, 50, 60, 255}), outline_width = 12700, corner_radius = 50000,
	}, PERSON)
	testing.expect_value(t, sh_err, deck.Error.None)
	_, sh, _ := deck.find_shape(&d, sh_id)
	after_sh := sh^
	after_sh.fill = deck.color_from_rgba({200, 100, 50, 255})
	after_sh.outline = deck.color_from_rgba({10, 10, 10, 255})
	after_sh.outline_width = 38100

	items := [2]deck.Group_Paint_Item{
		{id = sh_id, is_shape = true, shape_after = after_sh},
		{
			id = deck.body_field(s).info.id,
			field_op = {
				start = 0, end = len(deck.body_field(s).text),
				apply_char = true, char_style = {bits = deck.BOLD},
				apply_align = true, align = .Right,
				apply_list = true, bulleted = true, indent_level = 1,
			},
			family_name = "Liberation Mono",
		},
	}

	before_hist := deck.history_len(&d)
	res := deck.group_paint(&d, s.id, items[:], PERSON)
	testing.expect(t, res.changed)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect_value(t, deck.history_len(&d), before_hist + 1)

	_, sh, _ = deck.find_shape(&d, sh_id)
	testing.expect_value(t, sh.fill, deck.color_from_rgba({200, 100, 50, 255}))
	testing.expect_value(t, sh.outline_width, i32(38100))
	testing.expect_value(t, string(deck.body_field(s).text), "  - Item")
	testing.expect_value(t, deck.character_at(deck.body_field(s).format, 4).bits, deck.BOLD)
	testing.expect_value(t, deck.font_name(&d.fonts, deck.character_at(deck.body_field(s).format, 4).family), "Liberation Mono")

	// One undo reverts both shape and body.
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	_, sh, _ = deck.find_shape(&d, sh_id)
	testing.expect_value(t, sh.fill, deck.color_from_rgba({10, 20, 30, 255}))
	testing.expect_value(t, sh.outline_width, i32(12700))
	testing.expect_value(t, string(deck.body_field(s).text), "Item")
	testing.expect_value(t, deck.character_at(deck.body_field(s).format, 0).bits, u8(0))

	// Redo reapplies both.
	testing.expect_value(t, deck.redo(&d, PERSON).err, deck.Error.None)
	_, sh, _ = deck.find_shape(&d, sh_id)
	testing.expect_value(t, sh.fill, deck.color_from_rgba({200, 100, 50, 255}))
	testing.expect_value(t, string(deck.body_field(s).text), "  - Item")
}
