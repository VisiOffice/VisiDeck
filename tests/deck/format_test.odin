package deck_test

import "core:hash"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import scenario "../codec_scenario"

@(test)
test_v6_migration_and_styled_v7_round_trip :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	plain := scenario.default_v9(scenario.GOLDEN[:], {1, 0}, true)
	defer delete(plain)
	deck.put_u32(plain, 8, 6)
	deck.put_u32(plain, len(plain) - 4, hash.crc32(plain[:len(plain) - 4]))
	testing.expect_value(t, deck.load(&f.d, plain), deck.Codec_Error.None)
	s := deck.slide_by_id(&f.d, f.d.order[0])
	for field in ([3]^deck.Field{deck.title_field(s), deck.body_field(s), &s.notes}) {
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
	testing.expect_value(t, deck.get_u32(data, 8), u32(deck.FORMAT_VERSION))
	testing.expect_value(t, deck.load(&f.d, data), deck.Codec_Error.None)
	again, _ := deck.save(&f.d)
	defer delete(again)
	testing.expect_value(t, string(again), string(data))
	for field in ([3]^deck.Field{deck.title_field(s), deck.body_field(s), &s.notes}) {
		testing.expect_value(t, deck.style_at(field.format, 2), deck.BOLD | deck.ITALIC)
		testing.expect_value(t, deck.alignment_at(field.format, 1), dagda.Label_H_Align.Right)
	}
}

@(test)
test_typing_across_runs_and_paragraphs :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"aaa", "Second"}), deck.Error.None)
	defer deck.destroy(&d)
	f := deck.title_field(deck.slide_by_id(&d, d.order[0]))
	id := f.info.id
	testing.expect(t, deck.edit_format(&d, {id, f.revision}, {start = 1, end = 2, bit = deck.BOLD, enabled = true}, PERSON).changed)
	testing.expect(t, deck.edit_format(&d, {id, f.revision}, {align = .Center}, PERSON).changed)
	// Identical adjacent letters make text-only differencing ambiguous.
	testing.expect(t, deck.commit(&d, {id, f.revision}, "aaaa", PERSON, deck.Text_Splice{start = 2, end = 2}).changed)
	testing.expect_value(t, deck.range_state(f.format, 1, 3, deck.BOLD), dagda.Toggle_State.On)
	testing.expect_value(t, deck.style_at(f.format, 3), u8(0))
	testing.expect(t, deck.commit(&d, {id, f.revision}, "aa\naa", PERSON, deck.Text_Splice{start = 2, end = 2}).changed)
	testing.expect_value(t, deck.alignment_at(f.format, 1), dagda.Label_H_Align.Center)
	testing.expect(t, deck.commit(&d, {id, f.revision}, "aa\naa", PERSON, deck.Text_Splice{start = 3, end = 4, style = deck.Character{bits = deck.ITALIC}}).changed)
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
	f := deck.title_field(deck.slide_by_id(&d, d.order[0]))
	testing.expect(t, deck.edit_format(&d, {f.info.id, f.revision}, {start=0, end=5, bit=deck.BOLD, enabled=true}, PERSON).changed)
	data, err := deck.save(&d)
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(data)
	doc, parsed := deck.prepare_load(data)
	testing.expect_value(t, parsed, deck.Codec_Error.None)
	// Locate the run (start=0, end=5) inside SLDS and corrupt end to 4 (mid-grapheme of é).
	patched := false
	for i := 0; i + 16 <= len(doc.v10.slds); i += 1 {
		if deck.get_u32(doc.v10.slds, i) == 1 && deck.get_u32(doc.v10.slds, i + 4) == 0 &&
		   deck.get_u32(doc.v10.slds, i + 8) == 0 && deck.get_u32(doc.v10.slds, i + 12) == 5 {
			deck.put_u32(doc.v10.slds, i + 12, 4)
			patched = true
			break
		}
	}
	testing.expect(t, patched)
	deck.put_u32(data, len(data)-4, hash.crc32(data[:len(data)-4]))
	_, _, invalid := deck.parse(data)
	testing.expect_value(t, invalid, deck.Codec_Error.Corrupt)
	revision := d.revision
	testing.expect_value(t, deck.load(&d, data), deck.Codec_Error.Corrupt)
	testing.expect_value(t, d.revision, revision)
	testing.expect_value(t, deck.style_at(f.format, 4), deck.BOLD)
}

@(test)
test_v8_box_defaults_and_v9_appearance_round_trip :: proc(t:^testing.T) {
	// Generated with the v8 writer at dfe3849, including an italic 14 pt box.
	legacy:=#load("../fixtures/text-box-v8.vdeck",[]u8)
	d:deck.Deck
	defer deck.destroy(&d)
	if !testing.expect_value(t,deck.load(&d,legacy),deck.Codec_Error.None) { return }
	s:=deck.slide_by_id(&d,d.order[0])
	b:=&s.boxes[0]
	f:=&b.field
	testing.expect_value(t,b.default_size,u16(1400))
	testing.expect_value(t,deck.character_at(f.format,0),deck.Character{bits=deck.ITALIC,bits_mask=deck.ITALIC})
	target:=dagda.Action_Target{f.info.id,f.revision}
	testing.expect_value(t,deck.edit_family(&d,target,0,6,"Liberation Serif",PERSON,false).err,deck.Error.None)
	testing.expect_value(t,d.fonts.count,u8(0))
	testing.expect(t,deck.edit_family(&d,target,0,6,"Liberation Serif",PERSON).changed)
	testing.expect_value(t,deck.edit_family(&d,target,0,6,"Late",PERSON).err,deck.Error.Stale_Revision)
	testing.expect(t,deck.edit_format(&d,{f.info.id,f.revision},{start=0,end=6,property=.Size,value={size=4000}},PERSON).changed)
	testing.expect(t,deck.edit_format(&d,{f.info.id,f.revision},{start=0,end=6,property=.Ink,value={ink=0x01ffffff}},PERSON).changed)
	testing.expect_value(t,deck.undo(&d,PERSON).err,deck.Error.None)
	testing.expect_value(t,deck.character_at(f.format,0).ink,u32(0))
	testing.expect_value(t,deck.redo(&d,PERSON).err,deck.Error.None)
	testing.expect(t,deck.set_default_font(&d,"DejaVu Sans",PERSON).changed)
	testing.expect_value(t,deck.undo(&d,PERSON).err,deck.Error.None)
	testing.expect_value(t,d.fonts.default_family,u8(0))
	testing.expect_value(t,deck.redo(&d,PERSON).err,deck.Error.None)
	data,err:=deck.save(&d)
	defer delete(data)
	if !testing.expect_value(t,err,deck.Codec_Error.None) { return }
	testing.expect_value(t,deck.get_u32(data,8),u32(deck.FORMAT_VERSION))
	if !testing.expect_value(t,deck.load(&d,data),deck.Codec_Error.None) { return }
	field:=&deck.slide_by_id(&d,d.order[0]).boxes[0].field
	style:=deck.character_at(field.format,0)
	testing.expect_value(t,style,deck.Character{bits=deck.ITALIC,bits_mask=deck.ITALIC,family=1,size=4000,ink=0x01ffffff})
	testing.expect_value(t,deck.font_name(&d.fonts,style.family),"Liberation Serif")
	testing.expect_value(t,deck.font_name(&d.fonts,d.fonts.default_family),"DejaVu Sans")
	again,e:=deck.save(&d)
	defer delete(again)
	testing.expect_value(t,e,deck.Codec_Error.None)
	testing.expect_value(t,string(again),string(data))
	// A valid checksum must not mask an out-of-range default font in FONT.
	prep, perr := deck.prepare_load(data)
	testing.expect_value(t, perr, deck.Codec_Error.None)
	testing.expect(t, prep.v10.has_font && len(prep.v10.font) >= 2)
	prep.v10.font[1] = 255
	deck.put_u32(data,len(data)-4,hash.crc32(data[:len(data)-4]))
	revision:=d.revision
	testing.expect_value(t,deck.load(&d,data),deck.Codec_Error.Corrupt)
	testing.expect_value(t,d.revision,revision)
}

@(test)
test_list_change_preserves_each_paragraph_format_and_history :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"List", "Second"}), deck.Error.None)
	defer deck.destroy(&d)
	f := deck.body_field(deck.slide_by_id(&d, d.order[0]))
	id := f.info.id
	testing.expect(t, deck.commit(&d, {id, f.revision}, "one\ntwo", PERSON).changed)
	testing.expect(t, deck.edit_format(&d, {id, f.revision}, {start=2, end=5, bit=deck.BOLD, enabled=true}, PERSON).changed)
	testing.expect(t, deck.edit_format(&d, {id, f.revision}, {start=4, end=7, align=.Right}, PERSON).changed)
	testing.expect(t, deck.commit_list(&d, {id, f.revision}, "- one\n- two", PERSON).changed)
	testing.expect_value(t, deck.style_at(f.format,4), deck.BOLD)
	testing.expect_value(t, deck.style_at(f.format,8), deck.BOLD)
	testing.expect_value(t, deck.style_at(f.format,9), u8(0))
	testing.expect_value(t, deck.alignment_at(f.format,1), dagda.Label_H_Align.Right)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, string(f.text), "one\ntwo")
	testing.expect_value(t, deck.style_at(f.format,4), deck.BOLD)
}

// A justified paragraph reaches Dagda's labels as Justify, as Center and
// Right do, in a placeholder and in shape text (#52).
@(test)
test_justify_reaches_label_alignments :: proc(t: ^testing.T) {
	la, ok := deck.para_to_label_align(.Justify)
	testing.expect(t, ok)
	testing.expect_value(t, la, dagda.Label_H_Align.Justify)
	testing.expect_value(t, deck.label_to_para_align(.Justify), deck.Paragraph_Align.Justify)

	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Second"}), deck.Error.None)
	defer deck.destroy(&d)
	s := deck.slide_by_id(&d, d.order[0])
	f := deck.body_field(s)
	testing.expect(t, deck.commit(&d, {f.info.id, f.revision}, "one\ntwo\nthree", PERSON).changed)
	testing.expect(t, deck.edit_format(&d, {f.info.id, f.revision}, {start = 4, end = 5, align = .Justify}, PERSON).changed)
	testing.expect_value(t, deck.alignment_at(f.format, 0), dagda.Label_H_Align.Left)
	testing.expect_value(t, deck.alignment_at(f.format, 1), dagda.Label_H_Align.Justify)
	testing.expect_value(t, deck.paragraph_style_at(f.format, 1).align, deck.Paragraph_Align.Justify)
	if testing.expect_value(t, len(f.format.aligns), 1) {
		testing.expect_value(t, f.format.aligns[0], dagda.Text_Paragraph_Align{paragraph = 1, align = .Justify})
	}
	// Rebuilt from the paragraph styles, as after loading a file.
	testing.expect(t, deck.sync_aligns_from_paragraphs(&f.format))
	testing.expect_value(t, len(f.format.aligns), 1)
	// Undo and redo carry it.
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.alignment_at(f.format, 1), dagda.Label_H_Align.Left)
	testing.expect_value(t, deck.redo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.alignment_at(f.format, 1), dagda.Label_H_Align.Justify)
	// Saved and loaded.
	data, saved := deck.save(&d)
	defer delete(data)
	testing.expect_value(t, saved, deck.Codec_Error.None)
	testing.expect_value(t, deck.load(&d, data), deck.Codec_Error.None)
	f = deck.body_field(deck.slide_by_id(&d, d.order[0]))
	testing.expect_value(t, deck.alignment_at(f.format, 1), dagda.Label_H_Align.Justify)
	if testing.expect_value(t, len(f.format.aligns), 1) {
		testing.expect_value(t, f.format.aligns[0].align, dagda.Label_H_Align.Justify)
	}

	// Shape text, centred by default, takes Justify too.
	shape := deck.Formatting{}
	defer deck.free_format(shape)
	testing.expect(t, deck.add_paragraph_style(&shape, 0, {mask = deck.PARA_ALIGN, align = .Justify}))
	testing.expect_value(t, deck.shape_paragraph_align(shape, 0), dagda.Label_H_Align.Justify)
	testing.expect_value(t, deck.shape_paragraph_align(shape, 1), dagda.Label_H_Align.Center)
	out: [dynamic]dagda.Text_Paragraph_Align
	defer delete(out)
	deck.shape_paragraph_aligns(shape, &out)
	if testing.expect_value(t, len(out), 1) {
		testing.expect_value(t, out[0].align, dagda.Label_H_Align.Justify)
	}
}
