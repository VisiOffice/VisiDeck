package deck_test

import "core:hash"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"

@(test)
transform_ops_turn_and_mirror :: proc(t: ^testing.T) {
	q :: deck.QUARTER_TURN
	r := deck.apply_transform_op({}, .Rotate_Right)
	testing.expect_value(t, r, deck.Object_Transform{rotation = q})
	testing.expect_value(t, deck.apply_transform_op({}, .Rotate_Left), deck.Object_Transform{rotation = 3 * q})
	testing.expect_value(t, deck.apply_transform_op(deck.apply_transform_op({}, .Rotate_Left), .Rotate_Right), deck.Object_Transform{})
	// A flip across the slide's axis turns a rotation the other way.
	tilted := deck.Object_Transform{rotation = 30 * 60_000}
	testing.expect_value(t, deck.apply_transform_op(tilted, .Flip_Horizontal), deck.Object_Transform{rotation = 330 * 60_000, flip_h = true})
	testing.expect_value(t, deck.apply_transform_op(tilted, .Flip_Vertical), deck.Object_Transform{rotation = 330 * 60_000, flip_v = true})
	testing.expect_value(t, deck.apply_transform_op(deck.apply_transform_op(tilted, .Flip_Vertical), .Flip_Vertical), tilted)
	testing.expect_value(t, deck.normalize_rotation(-1), i32(deck.FULL_TURN - 1))
	testing.expect_value(t, deck.normalize_rotation(i64(deck.FULL_TURN) * 3 + 5), i32(5))
	// Text turns with the shape and a further half turn when flipped vertically.
	testing.expect_value(t, deck.text_rotation({rotation = q}), 90.0)
	testing.expect_value(t, deck.text_rotation({rotation = q, flip_v = true}), 270.0)
	testing.expect_value(t, deck.text_rotation({flip_h = true}), 0.0)
	// A quarter turn of a 4 by 2 box about its centre is a 2 by 4 box.
	box := deck.Box_Rect{0, 0, 4000, 2000}
	testing.expect_value(t, deck.transformed_bounds({rotation = q}, box), deck.Box_Rect{1000, -1000, 2000, 4000})
	p := deck.transform_point({rotation = q}, box, {0, 0})
	testing.expect(t, abs(p.x - 3000) < 1e-6 && abs(p.y + 1000) < 1e-6)
	p = deck.transform_point({flip_h = true}, box, {0, 0})
	testing.expect(t, abs(p.x - 4000) < 1e-6 && abs(p.y) < 1e-6)
	// A line's flip swaps its corners; its transform keeps the rotation only.
	line := deck.Shape{kind = .Line, rect = {0, 0, 4000, 2000}, line_ends = 12}
	flipped := deck.shape_after_op(line, .Flip_Horizontal)
	testing.expect_value(t, flipped.line_ends, u8(12 ~ 5))
	testing.expect_value(t, flipped.transform, deck.Object_Transform{})
	testing.expect(t, deck.valid_shape(flipped))
	testing.expect(t, !deck.valid_shape({kind = .Line, rect = line.rect, transform = {flip_v = true}}))
	testing.expect(t, !deck.valid_shape({kind = .Rectangle, rect = line.rect, transform = {rotation = deck.FULL_TURN}}))
	testing.expect(t, deck.valid_shape({kind = .Rectangle, rect = line.rect, transform = {rotation = deck.FULL_TURN - 1, flip_h = true}}))
}

@(test)
transform_commands_are_undoable_and_checked :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]
	shape, err := deck.insert_shape(d, slide, {kind = .Rectangle, rect = {1_000_000, 1_000_000, 2_000_000, 1_000_000}, fill = deck.color_from_rgba({200, 0, 0, 255})}, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	box, berr := deck.insert_text_box(d, slide, {4_000_000, 1_000_000, 2_000_000, 1_000_000}, PERSON)
	testing.expect_value(t, berr, deck.Error.None)
	s := deck.slide_by_id(d, slide)
	_, sh, _ := deck.find_shape(d, shape)
	tb := deck.text_box(s, box)
	targets := []dagda.Action_Target{{shape, sh.revision}, {box, tb.field.revision}}
	start := deck.history_len(d)
	res := deck.transform_objects(d, slide, targets, .Rotate_Right, PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, res.changed)
	testing.expect_value(t, deck.history_len(d), start + 1)
	testing.expect_value(t, sh.transform, deck.Object_Transform{rotation = deck.QUARTER_TURN})
	testing.expect_value(t, tb.transform, deck.Object_Transform{rotation = deck.QUARTER_TURN})
	// Its own rectangle is the box before it turns, so it does not move.
	testing.expect_value(t, sh.rect, deck.Box_Rect{1_000_000, 1_000_000, 2_000_000, 1_000_000})

	// The old revision is stale now.
	testing.expect_value(t, deck.transform_objects(d, slide, targets, .Flip_Vertical, PERSON).err, deck.Error.Stale_Revision)
	testing.expect_value(t, deck.transform_objects(d, slide, {{box, tb.field.revision}}, .Flip_Horizontal, PERSON).err, deck.Error.None)
	testing.expect_value(t, tb.transform, deck.Object_Transform{rotation = 3 * deck.QUARTER_TURN, flip_h = true})

	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, tb.transform, deck.Object_Transform{rotation = deck.QUARTER_TURN})
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, tb.transform, deck.Object_Transform{})
	_, sh, _ = deck.find_shape(d, shape)
	testing.expect_value(t, sh.transform, deck.Object_Transform{})
	testing.expect_value(t, deck.redo(d, PERSON).err, deck.Error.None)
	_, sh, _ = deck.find_shape(d, shape)
	testing.expect_value(t, sh.transform, deck.Object_Transform{rotation = deck.QUARTER_TURN})
	testing.expect_value(t, tb.transform, deck.Object_Transform{rotation = deck.QUARTER_TURN})

	// A locked object refuses, as it refuses moving.
	testing.expect(t, deck.set_locked(d, slide, {shape}, true, PERSON).changed)
	_, sh, _ = deck.find_shape(d, shape)
	testing.expect_value(t, deck.transform_objects(d, slide, {{shape, sh.revision}}, .Rotate_Left, PERSON).err, deck.Error.Object_Locked)
	testing.expect_value(t, deck.set_object_transform(d, {shape, sh.revision}, {rotation = 1}, PERSON).err, deck.Error.Object_Locked)
	testing.expect(t, deck.set_locked(d, slide, {shape}, false, PERSON).changed)

	// A free rotation, and a line's flips refused as a transform.
	_, sh, _ = deck.find_shape(d, shape)
	testing.expect(t, deck.set_object_transform(d, {shape, sh.revision}, {rotation = 45 * 60_000, flip_v = true}, PERSON).changed)
	_, sh, _ = deck.find_shape(d, shape)
	testing.expect_value(t, sh.transform, deck.Object_Transform{rotation = 45 * 60_000, flip_v = true})
	testing.expect_value(t, deck.set_object_transform(d, {shape, sh.revision}, {rotation = deck.FULL_TURN}, PERSON).err, deck.Error.Invalid_Position)
	line, _ := deck.insert_shape(d, slide, {kind = .Line, rect = {0, 0, 1_000_000, 500_000}, line_ends = 12}, PERSON)
	_, ln, _ := deck.find_shape(d, line)
	testing.expect_value(t, deck.set_object_transform(d, {line, ln.revision}, {flip_h = true}, PERSON).err, deck.Error.Invalid_Position)
	testing.expect(t, deck.transform_objects(d, slide, {{line, ln.revision}}, .Flip_Vertical, PERSON).changed)
	_, ln, _ = deck.find_shape(d, line)
	testing.expect_value(t, ln.line_ends, u8(12 ~ 10))
	testing.expect_value(t, ln.transform, deck.Object_Transform{})

	// The title is a placeholder: passed over, so nothing changes.
	title := deck.title_field(s)
	res = deck.transform_objects(d, slide, {{title.info.id, title.revision}}, .Rotate_Right, PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, !res.changed)
	testing.expect(t, !deck.can_transform(d, title.info.id))
	testing.expect(t, deck.can_transform(d, box))
}

@(test)
transform_turns_a_group_about_its_centre :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]
	// Two 1 by 1 squares at (0,0) and (3,0) (in millions of EMU): the
	// group is 4 by 1, centred on (2, 0.5).
	M :: 1_000_000
	a, _ := deck.insert_shape(d, slide, {kind = .Rectangle, rect = {1 * M, 1 * M, M, M}}, PERSON)
	b, _ := deck.insert_shape(d, slide, {kind = .Rectangle, rect = {4 * M, 1 * M, M, M}}, PERSON)
	g, gres := deck.group_objects(d, slide, {a, b}, PERSON)
	testing.expect_value(t, gres.err, deck.Error.None)
	s := deck.slide_by_id(d, slide)
	rev := deck.group_by_id(s, g).revision
	res := deck.transform_objects(d, slide, {{g, rev}}, .Rotate_Right, PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	_, sa, _ := deck.find_shape(d, a)
	_, sb, _ := deck.find_shape(d, b)
	// The group's centre is (3, 1.5) M; a's centre (1.5, 1.5) turns to (3, 0),
	// b's (4.5, 1.5) to (3, 3).
	testing.expect_value(t, sa.rect, deck.Box_Rect{5 * M / 2, -M / 2, M, M})
	testing.expect_value(t, sb.rect, deck.Box_Rect{5 * M / 2, 5 * M / 2, M, M})
	testing.expect_value(t, sa.transform.rotation, i32(deck.QUARTER_TURN))
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	_, sa, _ = deck.find_shape(d, a)
	testing.expect_value(t, sa.rect, deck.Box_Rect{1 * M, 1 * M, M, M})
	testing.expect_value(t, sa.transform, deck.Object_Transform{})
	// A horizontal flip mirrors places within the group and flips each member.
	rev = deck.group_by_id(s, g).revision
	testing.expect(t, deck.transform_objects(d, slide, {{g, rev}}, .Flip_Horizontal, PERSON).changed)
	_, sa, _ = deck.find_shape(d, a)
	_, sb, _ = deck.find_shape(d, b)
	testing.expect_value(t, sa.rect, deck.Box_Rect{4 * M, 1 * M, M, M})
	testing.expect_value(t, sb.rect, deck.Box_Rect{1 * M, 1 * M, M, M})
	testing.expect_value(t, sa.transform, deck.Object_Transform{flip_h = true})
}

@(test)
transform_saves_and_older_files_open :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]
	shape, _ := deck.insert_shape(d, slide, {kind = .Rectangle, rect = {1_000_000, 1_000_000, 2_000_000, 1_000_000}, fill = deck.color_from_rgba({0, 0, 200, 255})}, PERSON)
	box, _ := deck.insert_text_box(d, slide, {4_000_000, 1_000_000, 2_000_000, 1_000_000}, PERSON)
	line, _ := deck.insert_shape(d, slide, {kind = .Line, rect = {0, 0, 1_000_000, 500_000}, line_ends = 12}, PERSON)
	upright, uerr := deck.save(d)
	testing.expect_value(t, uerr, deck.Codec_Error.None)
	defer delete(upright)

	s := deck.slide_by_id(d, slide)
	_, sh, _ := deck.find_shape(d, shape)
	testing.expect(t, deck.set_object_transform(d, {shape, sh.revision}, {rotation = 1_234_567, flip_h = true}, PERSON).changed)
	tb := deck.text_box(s, box)
	testing.expect(t, deck.set_object_transform(d, {box, tb.field.revision}, {rotation = deck.QUARTER_TURN * 2, flip_v = true}, PERSON).changed)
	_, ln, _ := deck.find_shape(d, line)
	testing.expect(t, deck.set_object_transform(d, {line, ln.revision}, {rotation = 7}, PERSON).changed)
	// Art on the master keeps a transform too.
	m := &d.masters[0]
	append(&m.art, deck.Art_Object{kind = .Shape, shape = {id = dagda.Object_Id(deck.MASTER_ID_START + 900), kind = .Ellipse, rect = {0, 0, 1_000_000, 1_000_000}, fill = deck.color_from_rgba({0, 200, 0, 255}), transform = {rotation = 60_000, flip_v = true}}})

	bytes, err := deck.save(d)
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(bytes)
	again: deck.Deck
	testing.expect_value(t, deck.load(&again, bytes), deck.Codec_Error.None)
	defer deck.destroy(&again)
	_, sh2, _ := deck.find_shape(&again, shape)
	testing.expect_value(t, sh2.transform, deck.Object_Transform{rotation = 1_234_567, flip_h = true})
	testing.expect_value(t, deck.text_box(deck.slide_by_id(&again, slide), box).transform, deck.Object_Transform{rotation = deck.QUARTER_TURN * 2, flip_v = true})
	_, ln2, _ := deck.find_shape(&again, line)
	testing.expect_value(t, ln2.transform, deck.Object_Transform{rotation = 7})
	testing.expect_value(t, again.masters[0].art[len(again.masters[0].art) - 1].shape.transform, deck.Object_Transform{rotation = 60_000, flip_v = true})
	resaved, _ := deck.save(&again)
	defer delete(resaved)
	testing.expect_value(t, string(resaved), string(bytes))

	// Upright again, the deck saves byte for byte as before transforms.
	pop(&m.art)
	for id in ([]dagda.Object_Id{shape, line}) {
		_, x, _ := deck.find_shape(d, id)
		testing.expect(t, deck.set_object_transform(d, {id, x.revision}, {}, PERSON).changed)
	}
	testing.expect(t, deck.set_object_transform(d, {box, tb.field.revision}, {}, PERSON).changed)
	plain, _ := deck.save(d)
	defer delete(plain)
	testing.expect_value(t, string(plain), string(upright))

	// A file from before transforms opens upright.
	old: deck.Deck
	testing.expect_value(t, deck.load(&old, #load("../fixtures/master-art-v10.vdeck", []u8)), deck.Codec_Error.None)
	defer deck.destroy(&old)
	for &sl in old.slides {
		for x in sl.shapes { testing.expect_value(t, x.transform, deck.Object_Transform{}) }
		for x in sl.boxes { testing.expect_value(t, x.transform, deck.Object_Transform{}) }
	}
}

// Patch the OBJECT_TRANSFORM payload of the only shape in a saved deck and
// fix the file's CRC, to check what the reader refuses.
@(private = "file")
patched :: proc(bytes: []u8, payload: []u8) -> []u8 {
	out := make([]u8, len(bytes))
	copy(out, bytes)
	for i in 0 ..< len(out) - 8 {
		if out[i] == deck.EXT_SUBTAG_OBJECT_TRANSFORM && out[i + 1] == deck.OBJECT_TRANSFORM_BYTES && out[i + 2] == 0 && out[i + 3] == 0x39 && out[i + 4] == 0x30 {
			copy(out[i + 3:], payload)
			break
		}
	}
	deck.put_u32(out, len(out) - 4, hash.crc32(out[:len(out) - 4]))
	return out
}

@(test)
transform_reader_refuses_bad_payloads :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]
	shape, _ := deck.insert_shape(d, slide, {kind = .Rectangle, rect = {1_000_000, 1_000_000, 2_000_000, 1_000_000}}, PERSON)
	_, sh, _ := deck.find_shape(d, shape)
	// 0x3039 = 12345: a marker patched() looks for.
	testing.expect(t, deck.set_object_transform(d, {shape, sh.revision}, {rotation = 12345}, PERSON).changed)
	bytes, _ := deck.save(d)
	defer delete(bytes)
	cases := []struct {payload: []u8, want: deck.Codec_Error}{
		{{0x39, 0x30, 0, 0, 0}, .None},
		{{0x39, 0x30, 0, 0, 3}, .None},
		{{0x39, 0x30, 0, 0, 4}, .Corrupt}, // a reserved flag
		{{0, 0, 0, 0, 0}, .Corrupt}, // upright is never written
		{{0x00, 0x97, 0x49, 0x01, 0}, .Corrupt}, // FULL_TURN
	}
	for c in cases {
		p := patched(bytes, c.payload)
		defer delete(p)
		x: deck.Deck
		testing.expect_value(t, deck.load(&x, p), c.want)
		deck.destroy(&x)
	}
}
