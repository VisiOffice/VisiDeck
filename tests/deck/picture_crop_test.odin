package deck_test

import "core:hash"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"

@(test)
picture_crop_geometry_round_trips :: proc(t: ^testing.T) {
	frame := deck.Box_Rect{1000, 2000, 4000, 3000}
	none, ok := deck.picture_image_rect(frame, {})
	testing.expect(t, ok)
	testing.expect_value(t, none, frame)
	// A quarter off the left and right, a tenth off the top.
	crop := deck.Picture_Crop{25_000, 10_000, 25_000, 0}
	image, has := deck.picture_image_rect(frame, crop)
	testing.expect(t, has)
	testing.expect_value(t, image, deck.Box_Rect{-1000, 1667, 8000, 3333})
	testing.expect_value(t, deck.picture_crop_between(frame, image), deck.Picture_Crop{25_000, 9_991, 25_000, 0})
	// Negative insets pad the image inside its frame.
	pad := deck.Picture_Crop{-50_000, 0, -50_000, 0}
	small, _ := deck.picture_image_rect(frame, pad)
	testing.expect_value(t, small, deck.Box_Rect{2000, 2000, 2000, 3000})
	full, visible := deck.picture_draw_rects({kind = .Picture, rect = frame, crop = pad})
	testing.expect_value(t, full, small)
	testing.expect_value(t, visible, small)
	// Off the slide, the slide clips as it always did.
	edge := deck.Box_Rect{-500, 0, 2000, 1000}
	full, visible = deck.picture_draw_rects({kind = .Picture, rect = edge})
	testing.expect_value(t, full, edge)
	testing.expect_value(t, visible, deck.Box_Rect{0, 0, 1500, 1000})
	testing.expect(t, !deck.valid_picture_crop(frame, {60_000, 0, 40_000, 0}))
	testing.expect(t, !deck.valid_picture_crop(frame, {deck.CROP_MIN - 1, 0, 0, 0}))
	testing.expect(t, !deck.valid_shape({kind = .Rectangle, rect = frame, crop = crop}))
}

@(test)
picture_crop_commands_are_one_undo_step_and_save :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]
	src := #load("../fixtures/shape-tile.png", []u8) // 8 by 4
	frame := deck.Box_Rect{1_000_000, 1_000_000, 4_000_000, 2_000_000}
	id, err := deck.insert_shape(d, slide, {kind = .Picture, rect = frame}, PERSON, src)
	testing.expect_value(t, err, deck.Error.None)
	_, sh, _ := deck.find_shape(d, id)
	ids := []dagda.Object_Id{id}

	// A square frame: Fill cuts a quarter off each side, Fit pads above and below.
	square := deck.Box_Rect{1_000_000, 1_000_000, 2_000_000, 2_000_000}
	testing.expect(t, deck.set_picture_crop(d, {id, sh.revision}, square, {}, PERSON).changed)
	start := deck.history_len(d)
	testing.expect(t, deck.crop_pictures(d, slide, ids, .Fill, PERSON).changed)
	testing.expect_value(t, sh.rect, square)
	testing.expect_value(t, sh.crop, deck.Picture_Crop{25_000, 0, 25_000, 0})
	testing.expect(t, deck.crop_pictures(d, slide, ids, .Fit, PERSON).changed)
	testing.expect_value(t, sh.crop, deck.Picture_Crop{0, -50_000, 0, -50_000})
	testing.expect_value(t, deck.history_len(d), start + 2)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, sh.crop, deck.Picture_Crop{25_000, 0, 25_000, 0})

	// Save and open again; the crop and the original image are kept.
	bytes, e := deck.save(d)
	defer delete(bytes)
	testing.expect_value(t, e, deck.Codec_Error.None)
	testing.expect_value(t, deck.load(d, bytes), deck.Codec_Error.None)
	_, sh, _ = deck.find_shape(d, id)
	testing.expect_value(t, sh.rect, square)
	testing.expect_value(t, sh.crop, deck.Picture_Crop{25_000, 0, 25_000, 0})
	testing.expect_value(t, string(deck.picture_by_hash(d, sh.image).bytes), string(src))
	again, _ := deck.save(d)
	defer delete(again)
	testing.expect_value(t, string(again), string(bytes))

	// Reset shows the whole image where it lay, uncropped.
	testing.expect(t, deck.crop_pictures(d, slide, ids, .Reset, PERSON).changed)
	testing.expect_value(t, sh.crop, deck.Picture_Crop{})
	testing.expect_value(t, sh.rect, deck.Box_Rect{0, 1_000_000, 4_000_000, 2_000_000})
	// 1:1 from an 8:4 image: a centred square as tall as the image.
	testing.expect(t, deck.crop_pictures(d, slide, ids, .Aspect, PERSON, {1, 1}).changed)
	testing.expect_value(t, sh.rect, deck.Box_Rect{1_000_000, 1_000_000, 2_000_000, 2_000_000})
	testing.expect_value(t, sh.crop, deck.Picture_Crop{25_000, 0, 25_000, 0})
	// Nothing to do changes nothing.
	testing.expect(t, !deck.crop_pictures(d, slide, ids, .Aspect, PERSON, {1, 1}).changed)
	// Replacing the image or Fill Slide starts over uncropped.
	testing.expect(t, deck.fill_slide(d, {id, sh.revision}, PERSON).changed)
	testing.expect_value(t, sh.crop, deck.Picture_Crop{})
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, sh.crop, deck.Picture_Crop{25_000, 0, 25_000, 0})

	// A locked picture refuses, a bad crop is refused, a shape is not a picture.
	_ = deck.set_object_locked(d, {id, sh.revision}, true, PERSON)
	testing.expect_value(t, deck.crop_pictures(d, slide, ids, .Reset, PERSON).err, deck.Error.Object_Locked)
	testing.expect_value(t, deck.set_picture_crop(d, {id, sh.revision}, sh.rect, {}, PERSON).err, deck.Error.Object_Locked)
	_ = deck.set_object_locked(d, {id, sh.revision}, false, PERSON)
	testing.expect_value(t, deck.set_picture_crop(d, {id, sh.revision}, sh.rect, {70_000, 0, 40_000, 0}, PERSON).err, deck.Error.Invalid_Position)
	rect_id, _ := deck.insert_shape(d, slide, {kind = .Rectangle, rect = frame}, PERSON)
	testing.expect_value(t, deck.crop_pictures(d, slide, {rect_id}, .Fill, PERSON).err, deck.Error.Unknown_Object)
}

@(test)
picture_crop_payload_is_checked :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d := &f.d
	src := #load("../fixtures/shape-tile.png", []u8)
	id, _ := deck.insert_shape(d, f.slides[0], {kind = .Picture, rect = {0, 0, 800, 400}}, PERSON, src)
	_, sh, _ := deck.find_shape(d, id)
	plain, _ := deck.save(d)
	defer delete(plain)
	testing.expect(t, deck.set_picture_crop(d, {id, sh.revision}, sh.rect, {10_000, 20_000, 30_000, 40_000}, PERSON).changed)
	cropped, _ := deck.save(d)
	defer delete(cropped)
	// The crop adds one sub-tag (3 + 16 bytes) and, with no name, the
	// block's length (4).
	testing.expect_value(t, len(cropped), len(plain) + 23)
	// Find the sub-tag and damage its length: the file is corrupt.
	at := -1
	for i in 0 ..< len(cropped) - 3 {
		if cropped[i] == deck.EXT_SUBTAG_PICTURE_CROP && cropped[i + 1] == 16 && cropped[i + 2] == 0 && deck.get_u32(cropped, i + 3) == 10_000 { at = i; break }
	}
	testing.expect(t, at >= 0)
	// Insets that leave nothing are refused.
	bad := make([]u8, len(cropped))
	defer delete(bad)
	copy(bad, cropped)
	bad[at + 3] = 0xA0
	bad[at + 4] = 0x86
	bad[at + 5] = 0x01 // 100000
	deck.put_u32(bad, len(bad) - 4, hash.crc32(bad[:len(bad) - 4]))
	testing.expect_value(t, deck.load(d, bad), deck.Codec_Error.Corrupt)
}

@(test)
size_objects_sets_exact_sizes_in_one_step :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]
	a, _ := deck.insert_shape(d, slide, {kind = .Rectangle, rect = {100, 200, 1000, 500}}, PERSON)
	b, _ := deck.insert_shape(d, slide, {kind = .Ellipse, rect = {3000, 200, 400, 400}}, PERSON)
	_, sa, _ := deck.find_shape(d, a)
	_, sb, _ := deck.find_shape(d, b)
	start := deck.history_len(d)
	targets := []dagda.Action_Target{{a, sa.revision}, {b, sb.revision}}
	res := deck.size_objects(d, slide, targets, {width = 2000, set_width = true, lock_aspect = true}, PERSON)
	testing.expect(t, res.changed)
	testing.expect_value(t, deck.history_len(d), start + 1)
	testing.expect_value(t, sa.rect, deck.Box_Rect{100, 200, 2000, 1000})
	testing.expect_value(t, sb.rect, deck.Box_Rect{3000, 200, 2000, 2000})
	testing.expect(t, deck.size_objects(d, slide, {{a, sa.revision}}, {height = 300, set_height = true, x = 50, set_x = true}, PERSON).changed)
	testing.expect_value(t, sa.rect, deck.Box_Rect{50, 200, 2000, 300})
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, sa.rect, deck.Box_Rect{100, 200, 1000, 500})
	testing.expect_value(t, sb.rect, deck.Box_Rect{3000, 200, 400, 400})
	testing.expect_value(t, deck.size_objects(d, slide, {{a, sa.revision}}, {width = 0, set_width = true}, PERSON).err, deck.Error.Invalid_Position)

	// A group scales its objects to the size it is given.
	gid, gres := deck.group_objects(d, slide, {a, b}, PERSON)
	testing.expect_value(t, gres.err, deck.Error.None)
	s := deck.slide_by_id(d, slide)
	g := deck.group_by_id(s, gid)
	testing.expect(t, deck.size_objects(d, slide, {{gid, g.revision}}, {width = 6600, set_width = true}, PERSON).changed)
	bounds, _ := deck.group_bounds(d, s, gid)
	testing.expect_value(t, bounds.width, i32(6600))
	testing.expect_value(t, bounds.height, i32(500))

	// A cropped picture keeps its crop when its frame changes size.
	src := #load("../fixtures/shape-tile.png", []u8)
	p, _ := deck.insert_shape(d, slide, {kind = .Picture, rect = {0, 0, 800, 400}}, PERSON, src)
	_, sp, _ := deck.find_shape(d, p)
	_ = deck.crop_pictures(d, slide, {p}, .Aspect, PERSON, {1, 1})
	testing.expect(t, deck.size_objects(d, slide, {{p, sp.revision}}, {width = 1000, height = 500, set_width = true, set_height = true}, PERSON).changed)
	testing.expect_value(t, sp.rect, deck.Box_Rect{200, 0, 1000, 500})
	testing.expect_value(t, sp.crop, deck.Picture_Crop{25_000, 0, 25_000, 0})
}
