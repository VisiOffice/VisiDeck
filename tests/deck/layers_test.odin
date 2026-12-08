package deck_test

import "core:hash"
import "core:testing"
import deck "../../deck"
import scenario "../codec_scenario"

@(test)
legacy_objects_and_independent_boxes_round_trip :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Photo","End"}), deck.Error.None)
	defer deck.destroy(&d)
	s := deck.slide_by_id(&d, d.order[0])
	r := deck.Box_Rect{10, 20, 500000, 400000}
	shape, e := deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = r}, PERSON)
	testing.expect_value(t, e, deck.Error.None)
	// Build a genuine v7 file with one shape on slide 0; v7's graphic
	// inventory was followed by the two placeholders implicitly.
	base_v2 := build_doc_v2({
		{u64(s.id), u64(deck.title_field(s).info.id), "Photo", u64(deck.body_field(s).info.id), ""},
		{u64(d.order[1]), u64(deck.title_field(deck.slide_by_id(&d, d.order[1])).info.id), "End", u64(deck.body_field(deck.slide_by_id(&d, d.order[1])).info.id), ""},
	})
	defer delete(base_v2)
	base_v9 := scenario.default_v9(base_v2, {0, 1}, true)
	defer delete(base_v9)
	// Splice slide 0's shape record (count=1 + SHAPE_RECORD_SIZE) right after slide 0's layout byte.
	s0_end := 16 + 20 + len("Photo") + 12 + 0 + 44 + 0 + 1
	v7 := make([]u8, len(base_v9) + deck.SHAPE_RECORD_SIZE)
	defer delete(v7)
	at := copy(v7, base_v9[:s0_end])
	at = deck.put_u32(v7, at, 1)
	at = deck.write_shape(v7, at, s.shapes[0])
	copy(v7[at:], base_v9[s0_end + 4:])
	deck.put_u32(v7, 8, 7)
	deck.put_u32(v7, len(v7)-4, hash.crc32(v7[:len(v7)-4]))
	testing.expect_value(t, deck.load(&d, v7), deck.Codec_Error.None)
	s = deck.slide_by_id(&d, d.order[0])
	testing.expect_value(t, deck.layer_id(s, 0), shape)
	testing.expect_value(t, deck.layer_id(s, 1), deck.title_field(s).info.id)
	box, added := deck.insert_text_box(&d, s.id, r, PERSON)
	testing.expect_value(t, added, deck.Error.None)
	b := deck.text_box(s, box)
	testing.expect(t, deck.commit(&d, {box, b.field.revision},"Caption", PERSON).changed)
	testing.expect(t, deck.edit_format(&d, {box, b.field.revision}, {start = 0, end = 7, bit = deck.BOLD, enabled = true}, PERSON).changed)
	credit, added_credit := deck.insert_text_box(&d, s.id, r, PERSON, b)
	testing.expect_value(t, added_credit, deck.Error.None)
	smaller := deck.text_box(s, credit)
	testing.expect(t, deck.set_box_size(&d, {credit, smaller.field.revision}, 14, PERSON).changed)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.box_points(smaller), u16(22))
	testing.expect_value(t, deck.redo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.box_points(smaller), u16(14))
	b = deck.text_box(s, box)
	stale := b.field.revision
	testing.expect(t, deck.change_layer(&d, {box, stale}, 1, PERSON).changed)
	testing.expect_value(t, deck.change_layer(&d, {box, stale}, 0, PEER).err, deck.Error.Stale_Revision)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.layer_id(s, 3), box)
	testing.expect_value(t, deck.redo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.layer_id(s, 1), box)
	testing.expect(t, deck.change_layer(&d, {box, b.field.revision}, -1, PERSON).changed)
	_, gone := deck.snapshot(&d, box)
	testing.expect_value(t, gone, deck.Error.Unknown_Object)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.layer_id(s, 1), box)
	testing.expect_value(t, deck.style_at(b.field.format, 2), deck.BOLD)
	copy, e2 := deck.duplicate_slide(&d, s.id, PERSON)
	testing.expect_value(t, e2, deck.Error.None)
	other := deck.slide_by_id(&d, copy.slide)
	testing.expect_value(t, deck.layer_count(other), 5)
	testing.expect(t, deck.layer_id(other, 1) != box)
	testing.expect_value(t, string(deck.text_box(other, deck.layer_id(other, 1)).field.text),"Caption")
	data, se := deck.save(&d)
	if !testing.expect_value(t, se, deck.Codec_Error.None) { return }
	defer delete(data)
	if !testing.expect_value(t, deck.load(&d, data), deck.Codec_Error.None) { return }
	s = deck.slide_by_id(&d, d.order[0])
	testing.expect_value(t, deck.layer_id(s, 4), credit)
	again, _ := deck.save(&d)
	defer delete(again)
	testing.expect_value(t, string(again), string(data))
	doc, parsed := deck.prepare_load(data)
	if !testing.expect_value(t, parsed, deck.Codec_Error.None) { return }
	// Replace credit's object ID in SLDS with box's ID to produce a duplicate ID.
	replaced := false
	for i := 0; i + 8 <= len(doc.v10.slds); i += 1 {
		if deck.get_u64(doc.v10.slds, i) == u64(credit) {
			deck.put_u64(doc.v10.slds, i, u64(box))
			replaced = true
			break
		}
	}
	testing.expect(t, replaced)
	deck.put_u32(data, len(data)-4, hash.crc32(data[:len(data)-4]))
	before := d.revision
	testing.expect_value(t, deck.load(&d, data), deck.Codec_Error.Duplicate_Id)
	testing.expect_value(t, d.revision, before)
}
