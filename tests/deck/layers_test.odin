package deck_test

import "core:hash"
import "core:testing"
import deck "../../deck"

@(test)
legacy_objects_and_independent_boxes_round_trip :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Photo","End"}), deck.Error.None)
	defer deck.destroy(&d)
	s := deck.slide_by_id(&d, d.order[0])
	r := deck.Box_Rect{10, 20, 500000, 400000}
	shape, e := deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = r}, PERSON)
	testing.expect_value(t, e, deck.Error.None)
	// v7's graphic inventory was followed by the two placeholders implicitly.
	clear(&s.layers)
	v7, codec := deck.save(&d)
	testing.expect_value(t, codec, deck.Codec_Error.None)
	defer delete(v7)
	deck.put_u32(v7, 8, 7)
	deck.put_u32(v7, len(v7)-4, hash.crc32(v7[:len(v7)-4]))
	testing.expect_value(t, deck.load(&d, v7), deck.Codec_Error.None)
	s = deck.slide_by_id(&d, d.order[0])
	testing.expect_value(t, deck.layer_id(s, 0), shape)
	testing.expect_value(t, deck.layer_id(s, 1), s.title.info.id)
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
	testing.expect_value(t, smaller.default_points, u16(22))
	testing.expect_value(t, deck.redo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, smaller.default_points, u16(14))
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
	records, _, parsed := deck.parse(data)
	if !testing.expect_value(t, parsed, deck.Codec_Error.None) { return }
	table := records[0].extension
	deck.put_u64(table, len(table)-8, u64(box))
	deck.put_u32(data, len(data)-4, hash.crc32(data[:len(data)-4]))
	before := d.revision
	testing.expect_value(t, deck.load(&d, data), deck.Codec_Error.Corrupt)
	testing.expect_value(t, d.revision, before)
}
