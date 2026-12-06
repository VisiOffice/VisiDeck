package deck_test

import "core:hash"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"

@(test)
test_v6_migration_and_styled_v7_round_trip :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	plain, err := deck.save(&f.d)
	defer delete(plain)
	testing.expect_value(t, err, deck.Codec_Error.None)
	deck.put_u32(plain, 8, 6)
	deck.put_u32(plain, len(plain) - 4, hash.crc32(plain[:len(plain) - 4]))
	testing.expect_value(t, deck.load(&f.d, plain), deck.Codec_Error.None)
	s := deck.slide_by_id(&f.d, f.slides[0])
	for field in ([3]^deck.Field{&s.title, &s.body, &s.notes}) {
		testing.expect_value(t, len(field.format.runs), 0)
		testing.expect_value(t, len(field.format.aligns), 0)
		id := field.info.id
		testing.expect(t, deck.commit(&f.d, {id, field.revision}, "café\nnext", PERSON).changed)
		before := dagda.Action_Target{id, field.revision}
		op := deck.Format_Edit{start = 0, end = 5, bit = deck.BOLD, enabled = true}
		testing.expect(t, deck.edit_format(&f.d, before, op, PERSON).changed)
		testing.expect_value(t, deck.edit_format(&f.d, before, op, PEER).err, deck.Error.Stale_Revision)
		testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
		testing.expect_value(t, len(field.format.runs), 0)
		testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.None)
		testing.expect_value(t, deck.style_at(field.format, 2), deck.BOLD)
		testing.expect(t, deck.edit_format(&f.d, {id, field.revision}, {start = 5, end = 10, align = .Right}, PERSON).changed)
		testing.expect(t, deck.edit_format(&f.d, {id, field.revision}, {start = 1, end = 5, bit = deck.ITALIC, enabled = true}, PERSON).changed)
		testing.expect_value(t, deck.edit_format(&f.d, {id, field.revision}, {start = 4, end = 5, bit = deck.UNDERLINE, enabled = true}, PERSON).err, deck.Error.Invalid_Position)
		testing.expect_value(t, field.info.id, id)
	}
	data, saved := deck.save(&f.d)
	defer delete(data)
	testing.expect_value(t, saved, deck.Codec_Error.None)
	testing.expect_value(t, deck.get_u32(data, 8), u32(7))
	testing.expect_value(t, deck.load(&f.d, data), deck.Codec_Error.None)
	again, _ := deck.save(&f.d)
	defer delete(again)
	testing.expect_value(t, string(again), string(data))
	for field in ([3]^deck.Field{&s.title, &s.body, &s.notes}) {
		testing.expect_value(t, deck.style_at(field.format, 2), deck.BOLD | deck.ITALIC)
		testing.expect_value(t, deck.alignment_at(field.format, 1), dagda.Label_H_Align.Right)
	}
}

@(test)
test_typing_across_runs_and_paragraphs :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"aaa", "Second"}), deck.Error.None)
	defer deck.destroy(&d)
	f := &deck.slide_by_id(&d, d.order[0]).title
	id := f.info.id
	testing.expect(t, deck.edit_format(&d, {id, f.revision}, {start = 1, end = 2, bit = deck.BOLD, enabled = true}, PERSON).changed)
	testing.expect(t, deck.edit_format(&d, {id, f.revision}, {align = .Center}, PERSON).changed)
	// Identical adjacent letters make text-only differencing ambiguous.
	testing.expect(t, deck.commit(&d, {id, f.revision}, "aaaa", PERSON, deck.Text_Splice{2, 2, nil}).changed)
	testing.expect_value(t, deck.range_state(f.format, 1, 3, deck.BOLD), dagda.Toggle_State.On)
	testing.expect_value(t, deck.style_at(f.format, 3), u8(0))
	testing.expect(t, deck.commit(&d, {id, f.revision}, "aa\naa", PERSON, deck.Text_Splice{2, 2, nil}).changed)
	testing.expect_value(t, deck.alignment_at(f.format, 1), dagda.Label_H_Align.Center)
	testing.expect(t, deck.commit(&d, {id, f.revision}, "aa\naa", PERSON, deck.Text_Splice{3, 4, deck.ITALIC}).changed)
	testing.expect_value(t, deck.style_at(f.format, 3), deck.ITALIC)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.style_at(f.format, 3), deck.BOLD)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, string(f.text), "aaaa")
	testing.expect_value(t, len(f.format.aligns), 1)
}

@(test)
test_corrupt_style_table_is_rejected_before_recovery_or_open :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Café", "End"}), deck.Error.None)
	defer deck.destroy(&d)
	f := &deck.slide_by_id(&d, d.order[0]).title
	testing.expect(t, deck.edit_format(&d, {f.info.id, f.revision}, {start=0, end=5, bit=deck.BOLD, enabled=true}, PERSON).changed)
	data, err := deck.save(&d)
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(data)
	slides, _, parsed := deck.parse(data)
	testing.expect_value(t, parsed, deck.Codec_Error.None)
	table := slides[0].formats[0]
	deck.put_u32(table, 12, 4) // End in the middle of é, with a valid document checksum.
	deck.put_u32(data, len(data)-4, hash.crc32(data[:len(data)-4]))
	_, _, invalid := deck.parse(data)
	testing.expect_value(t, invalid, deck.Codec_Error.Corrupt)
	revision := d.revision
	testing.expect_value(t, deck.load(&d, data), deck.Codec_Error.Corrupt)
	testing.expect_value(t, d.revision, revision)
	testing.expect_value(t, deck.style_at(f.format, 4), deck.BOLD)
}
