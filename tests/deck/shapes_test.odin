package deck_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import scenario "../codec_scenario"

@(test)
shape_order_geometry_and_per_author_undo :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, slide := &f.d, f.slides[0]
	base := deck.Shape{kind = .Rectangle, rect = {10, 20, 500, 800}, fill = deck.color_from_rgba({20, 30, 50, 255}),
	                   outline = deck.color_from_rgba({0, 0, 0, 255}), outline_width = 12, corner_radius = 25}
	id, err := deck.insert_shape(d, slide, base, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	other := deck.Actor{author = 91}
	line, ok := deck.line_between({kind = .Line}, 600, 80, 40, 80)
	testing.expect(t, ok)
	testing.expect_value(t, line.rect, deck.Box_Rect{40, 80, 560, 1})
	testing.expect_value(t, line.line_ends, u8(1))
	line_id, e := deck.insert_shape(d, slide, line, other)
	testing.expect_value(t, e, deck.Error.None)
	s, sh, _ := deck.find_shape(d, id)
	target := dagda.Action_Target{id = id, base_revision = sh.revision}
	moved := deck.Box_Rect{20, 40, 1000, 1600}
	testing.expect(t, deck.set_box_rect(d, target, moved, PERSON).changed)
	testing.expect_value(t, deck.set_box_rect(d, target, base.rect, PERSON).err, deck.Error.Stale_Revision)
	testing.expect(t, deck.modify_shape(d, {id = id, base_revision = s.shapes[0].revision}, s.shapes[0], 1, PERSON).changed)
	testing.expect_value(t, s.shapes[0].id, line_id)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, s.shapes[0].id, id)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, s.shapes[0].rect, base.rect)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, len(s.shapes), 1)
	for _ in 0..<3 {
		testing.expect_value(t, deck.redo(d, PERSON).err, deck.Error.None)
	}
	testing.expect_value(t, s.shapes[1].id, id)
	testing.expect_value(t, s.shapes[1].rect, moved)
	testing.expect(t, deck.modify_shape(d, {id = id, base_revision = s.shapes[1].revision}, s.shapes[1], -1, PERSON).changed)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, s.shapes[1].id, id)
	testing.expect_value(t, deck.history_len(d), 4)
}

@(test)
pictures_deduplicate_and_roundtrip_and_invalid_reference_is_atomic :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d := &f.d
	png := #load("../fixtures/shape-tile.png", []u8)
	jpeg := #load("../fixtures/shape-tile.jpg", []u8)
	for bytes, i in ([3][]u8{png, jpeg, png}) {
		_, err := deck.insert_shape(d, f.slides[i%2], {kind = .Picture, rect = {0, 0, 900, 450}}, PERSON, bytes)
		testing.expect_value(t, err, deck.Error.None)
	}
	testing.expect_value(t, len(d.pictures), 2)
	copied, e := deck.duplicate_slide(d, f.slides[0], PERSON)
	testing.expect_value(t, e, deck.Error.None)
	copy_slide := deck.slide_by_id(d, copied.slide)
	source := deck.slide_by_id(d, f.slides[0])
	testing.expect_value(t, len(copy_slide.shapes), 2)
	testing.expect(t, copy_slide.shapes[0].id != source.shapes[0].id)
	testing.expect_value(t, copy_slide.shapes[0].image, source.shapes[0].image)
	testing.expect_value(t, deck.delete_slide(d, copied.slide, PERSON), deck.Error.None)
	testing.expect_value(t, deck.undo(d, PERSON).restored_slide, copied.slide)
	data, save_err := deck.save(d)
	defer delete(data)
	testing.expect_value(t, save_err, deck.Codec_Error.None)
	reopened: deck.Deck
	defer deck.destroy(&reopened)
	testing.expect_value(t, deck.load(&reopened, data), deck.Codec_Error.None)
	testing.expect_value(t, len(reopened.pictures), 2)
	testing.expect_value(t, deck.shape_count(&reopened), 5)
	testing.expect_value(t, string(reopened.pictures[0].bytes), string(png))
	testing.expect_value(t, string(reopened.pictures[1].bytes), string(jpeg))
	again, _ := deck.save(&reopened)
	defer delete(again)
	testing.expect_value(t, string(again), string(data))
	data[len(data)-8] ~= 1 // damage the asset, then sign the outer document again
	scenario.reseal(data)
	rev := reopened.revision
	testing.expect_value(t, deck.load(&reopened, data), deck.Codec_Error.Corrupt)
	testing.expect_value(t, reopened.revision, rev)
	testing.expect_value(t, deck.shape_count(&reopened), 5)
}

@(test)
shape_free_v3_opens_with_layout_and_notes :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	s := deck.slide_by_id(&f.d, f.slides[0])
	// Build a valid v3 document by hand with speaker notes on slide 0.
	v2 := build_doc_v2({{1, 2, FIRST, max(u64), ""}, {3, 4, SECOND, max(u64) - 1, ""}})
	defer delete(v2)
	v9 := scenario.default_v9(v2, {0, 1}, true)
	defer delete(v9)
	notes_str := "speaker notes"
	v3 := make([]u8, len(v9) - 1 - 2 * 5 + len(notes_str))
	defer delete(v3)
	copy(v3[:16], v9[:16])
	deck.put_u32(v3, 8, 3)
	s0_notes_len_at := deck.FORMAT_HEADER_SIZE + deck.FORMAT_SLIDE_FIXED_SIZE_2 + len(FIRST) + 40
	copy(v3[16:s0_notes_len_at], v9[16:s0_notes_len_at])
	deck.put_u32(v3, s0_notes_len_at, u32(len(notes_str)))
	copy(v3[s0_notes_len_at + 4:], notes_str)
	s1_v9 := s0_notes_len_at + 4 + 5
	s1_len := len(v9) - 1 - 4 - 5 - s1_v9
	copy(v3[s0_notes_len_at + 4 + len(notes_str):], v9[s1_v9:][:s1_len])
	scenario.reseal(v3)
	testing.expect_value(t, deck.load(&f.d, v3), deck.Codec_Error.None)
	s = deck.slide_by_id(&f.d, f.slides[0])
	testing.expect_value(t, string(s.notes.text), "speaker notes")
	testing.expect_value(t, deck.title_field(s).rect, deck.layout_placement(.Title_Slide).title)
	testing.expect_value(t, len(s.shapes), 0)
}

@(test)
abandon_picture_redo_releases_bytes_but_preserves_undoable_deletion :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"A", "B"}), deck.Error.None)
	defer deck.destroy(&d)
	picture := deck.Shape{kind = .Picture, rect = {10, 20, 100, 80}}
	id, e := deck.insert_shape(&d, d.order[0], picture, PERSON, #load("../fixtures/shape-tile.png", []u8))
	testing.expect_value(t, e, deck.Error.None)
	bytes, _ := deck.save(&d)
	defer delete(bytes)
	testing.expect_value(t, deck.load(&d, bytes), deck.Codec_Error.None)
	_, e = deck.insert_shape(&d, d.order[0], picture, PERSON, #load("../fixtures/shape-tile.jpg", []u8))
	testing.expect_value(t, e, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	_, png, _ := deck.find_shape(&d, id)
	testing.expect(t, deck.delete_shape(&d, {id = id, base_revision = png.revision}, PERSON).changed)
	testing.expect_value(t, len(d.pictures), 1)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	_, restored, _ := deck.find_shape(&d, id)
	testing.expect_value(t, restored.image, d.pictures[0].hash)
}

@(test)
picture_size_limit_precedes_decode :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	bytes := make([]u8, deck.MAX_PICTURE_BYTES + 1)
	defer delete(bytes)
	shape := deck.Shape{kind = .Picture, rect = {0,0,1000,1000}}
	_, err := deck.insert_shape(&f.d, f.slides[0], shape, PERSON, bytes)
	testing.expect_value(t, err, deck.Error.Picture_Too_Large)
	testing.expect_value(t, deck.shape_count(&f.d), 0)
	testing.expect_value(t, deck.history_len(&f.d), 0)
}

@(test)
picture_fill_is_one_geometry_edit_in_v8 :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d := &f.d
	src := #load("../fixtures/shape-tile.png", []u8) // 8 by 4
	original := deck.Box_Rect{250,650,4000,3000}
	id, err := deck.insert_shape(d, d.order[0], {kind=.Picture, rect=original}, PERSON, src)
	testing.expect_value(t, err, deck.Error.None)
	_, sh, _ := deck.find_shape(d, id)
	expected := deck.Box_Rect{-762000,0,13716000,6858000}
	initial := deck.history_len(d)
	testing.expect(t, deck.fill_slide(d, {id, sh.revision}, PERSON).changed)
	testing.expect_value(t, deck.history_len(d), initial+1)
	testing.expect_value(t, sh.rect, expected)
	testing.expect(t, !deck.fill_slide(d, {id, sh.revision}, PERSON).changed)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, sh.rect, original)
	testing.expect_value(t, deck.redo(d, PERSON).err, deck.Error.None)
	bytes, e := deck.save(d)
	defer delete(bytes)
	testing.expect_value(t, e, deck.Codec_Error.None)
	testing.expect_value(t, deck.get_u32(bytes, 8), u32(deck.FORMAT_VERSION))
	testing.expect_value(t, deck.load(d, bytes), deck.Codec_Error.None)
	_, sh, _ = deck.find_shape(d, id)
	testing.expect_value(t, sh.rect, expected)
	testing.expect_value(t, deck.visible_picture_rect(sh.rect), deck.SLIDE_RECT)
	testing.expect_value(t, string(d.pictures[0].bytes), string(src))
	again, _ := deck.save(d)
	defer delete(again)
	testing.expect_value(t, string(again), string(bytes))
	_, fits := deck.cover_rect(int(max(i32)), 1)
	testing.expect(t, !fits)
}

@(test)
deferred_picture_decode_guards_saves_and_keeps_load_atomic :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	png := #load("../fixtures/shape-tile.png", []u8)
	_, err := deck.insert_shape(&f.d, f.slides[0], {kind=.Picture, rect={0, 0, 900, 450}}, PERSON, png)
	if !testing.expect_value(t, err, deck.Error.None) { return }
	data, save_err := deck.save(&f.d)
	defer delete(data)
	if !testing.expect_value(t, save_err, deck.Codec_Error.None) { return }

	// The document still hashes correctly, but the image no longer decodes.
	payload := data[len(data)-4-len(png):][:len(png)]
	payload[12] = 'X' // replace IHDR
	scenario.reseal(data)
	rev := f.d.revision
	testing.expect_value(t, deck.load(&f.d, data, picture_check=.On_Use), deck.Codec_Error.Corrupt)
	testing.expect_value(t, f.d.revision, rev)
	old_hash := deck.picture_hash(png)
	new_hash := deck.picture_hash(payload)
	for i := 0; i+32 <= len(data); i += 1 {
		if string(data[i:][:32]) == string(old_hash[:]) { copy(data[i:], new_hash[:]) }
	}
	scenario.reseal(data)
	testing.expect_value(t, deck.load(&f.d, data), deck.Codec_Error.Corrupt)
	testing.expect_value(t, f.d.revision, rev)
	if !testing.expect_value(t, deck.load(&f.d, data, picture_check=.On_Use), deck.Codec_Error.None) { return }
	testing.expect_value(t, f.d.pictures[0].validation, deck.Picture_Validation.Pending)

	stage, stage_err := deck.stage_save(&f.d)
	defer deck.release_staged_save(&stage)
	if !testing.expect_value(t, stage_err, deck.Codec_Error.None) { return }
	testing.expect_value(t, deck.finish_staged_save(&stage), deck.Codec_Error.Corrupt)
	testing.expect_value(t, f.d.pictures[0].validation, deck.Picture_Validation.Pending)
	dst := [1]u8{42}
	_, encode_err := deck.save_into(&f.d, dst[:])
	testing.expect_value(t, encode_err, deck.Codec_Error.Corrupt)
	testing.expect_value(t, dst[0], u8(42))
	testing.expect_value(t, f.d.pictures[0].validation, deck.Picture_Validation.Invalid)
}

@(test)
staged_save_keeps_image_bytes_alive_after_document_replacement :: proc(t: ^testing.T) {
	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"old slide", "next slide"}), deck.Error.None) { return }
	defer deck.destroy(&d)
	empty, err := deck.save(&d)
	defer delete(empty)
	if !testing.expect_value(t, err, deck.Codec_Error.None) { return }
	png := #load("../fixtures/shape-tile.png", []u8)
	_, ins := deck.insert_shape(&d, d.order[0], {kind=.Picture, rect={0,0,900,450}}, PERSON, png)
	if !testing.expect_value(t, ins, deck.Error.None) { return }
	expected, enc := deck.save(&d)
	defer delete(expected)
	if !testing.expect_value(t, enc, deck.Codec_Error.None) { return }
	stage, captured := deck.stage_save(&d)
	if !testing.expect_value(t, captured, deck.Codec_Error.None) { return }
	defer deck.release_staged_save(&stage)
	testing.expect_value(t, deck.load(&d, empty), deck.Codec_Error.None)
	testing.expect_value(t, len(d.pictures), 0)
	testing.expect_value(t, deck.finish_staged_save(&stage), deck.Codec_Error.None)
	testing.expect_value(t, string(stage.data), string(expected))
}

@(test)
replace_picture_fits_frame_keeps_order_undoes_and_drops_unused_bytes :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d := &f.d
	png := #load("../fixtures/shape-tile.png", []u8)
	jpeg := #load("../fixtures/shape-tile.jpg", []u8)
	testing.expect_value(t, deck.picture_extension(png), ".png")
	testing.expect_value(t, deck.picture_extension(jpeg), ".jpg")
	testing.expect_value(t, deck.picture_extension([]u8{'n', 'o', 'p', 'e'}), "")

	// Place a picture between two shapes to check layer order stability.
	r1, e1 := deck.insert_shape(d, f.slides[0], {kind = .Rectangle, rect = {100_000, 100_000, 500_000, 500_000}}, PERSON)
	testing.expect_value(t, e1, deck.Error.None)
	orig_frame := deck.Box_Rect{1_000_000, 1_500_000, 4_000_000, 2_000_000}
	pic_id, e2 := deck.insert_shape(d, f.slides[0], {kind = .Picture, rect = orig_frame}, PERSON, png)
	testing.expect_value(t, e2, deck.Error.None)
	r2, e3 := deck.insert_shape(d, f.slides[0], {kind = .Ellipse, rect = {2_000_000, 2_000_000, 500_000, 500_000}}, PERSON)
	testing.expect_value(t, e3, deck.Error.None)
	s := deck.slide_by_id(d, f.slides[0])
	orig_layer := deck.layer_index(s, pic_id)
	_, sh, _ := deck.find_shape(d, pic_id)
	orig_rev := sh.revision
	orig_hash := sh.image
	testing.expect_value(t, orig_hash, deck.picture_hash(png))

	// Invalid bytes and stale revision are rejected without changing the deck.
	hist := deck.history_len(d)
	bad := deck.replace_picture(d, {id = pic_id, base_revision = orig_rev}, transmute([]u8)string("not an image"), PERSON)
	testing.expect_value(t, bad.err, deck.Error.Invalid_Position)
	stale := deck.replace_picture(d, {id = pic_id, base_revision = orig_rev - 1}, jpeg, PERSON)
	testing.expect_value(t, stale.err, deck.Error.Stale_Revision)
	testing.expect_value(t, deck.history_len(d), hist)

	// Non-picture shape is rejected.
	_, rsh, _ := deck.find_shape(d, r1)
	testing.expect_value(t, deck.replace_picture(d, {id = r1, base_revision = rsh.revision}, jpeg, PERSON).err, deck.Error.Unknown_Object)

	// Replace PNG with JPEG in one undo step: keeps ID and layer order, fits JPEG's aspect inside orig_frame.
	res := deck.replace_picture(d, {id = pic_id, base_revision = orig_rev}, jpeg, PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, res.changed)
	testing.expect_value(t, deck.history_len(d), hist + 1)
	testing.expect_value(t, deck.layer_index(s, pic_id), orig_layer)
	testing.expect_value(t, deck.layer_index(s, r1), orig_layer - 1)
	testing.expect_value(t, deck.layer_index(s, r2), orig_layer + 1)
	_, sh, _ = deck.find_shape(d, pic_id)
	testing.expect_value(t, sh.image, deck.picture_hash(jpeg))
	jw, jh, jok := deck.picture_dimensions(jpeg)
	testing.expect(t, jok)
	testing.expect_value(t, sh.rect, deck.fit_picture_in_frame(orig_frame, jw, jh))
	testing.expect(t, sh.rect.x >= orig_frame.x && sh.rect.y >= orig_frame.y)
	testing.expect(t, sh.rect.x + sh.rect.width <= orig_frame.x + orig_frame.width)
	testing.expect(t, sh.rect.y + sh.rect.height <= orig_frame.y + orig_frame.height)

	// Saving drops the replaced PNG's bytes because no live shape references it.
	saved, serr := deck.save(d)
	defer delete(saved)
	testing.expect_value(t, serr, deck.Codec_Error.None)
	reopened: deck.Deck
	defer deck.destroy(&reopened)
	testing.expect_value(t, deck.load(&reopened, saved), deck.Codec_Error.None)
	testing.expect_value(t, len(reopened.pictures), 1)
	testing.expect_value(t, reopened.pictures[0].hash, deck.picture_hash(jpeg))

	// Undo restores the original PNG and frame in one step; a new edit drops the unreferenced JPEG from d.pictures.
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	_, sh, _ = deck.find_shape(d, pic_id)
	testing.expect_value(t, sh.image, orig_hash)
	testing.expect_value(t, sh.rect, orig_frame)
	testing.expect_value(t, deck.layer_index(s, pic_id), orig_layer)
	// Trigger clear_redo -> collect_pictures drops JPEG since nothing in live/deleted/history/redo uses it.
	testing.expect_value(t, deck.commit(d, {id = deck.title_field(s).info.id, base_revision = deck.title_field(s).revision}, "Changed", PERSON).err, deck.Error.None)
	testing.expect(t, deck.picture_by_hash(d, deck.picture_hash(jpeg)) == nil)
	testing.expect(t, deck.picture_by_hash(d, orig_hash) != nil)

	// Fill Slide crop is reset when replacing: the new picture fits inside the visible slide rect.
	_, sh, _ = deck.find_shape(d, pic_id)
	fill_res := deck.fill_slide(d, {id = pic_id, base_revision = sh.revision}, PERSON)
	testing.expect_value(t, fill_res.err, deck.Error.None)
	_, sh, _ = deck.find_shape(d, pic_id)
	rep_res := deck.replace_picture(d, {id = pic_id, base_revision = sh.revision}, jpeg, PERSON)
	testing.expect_value(t, rep_res.err, deck.Error.None)
	_, sh, _ = deck.find_shape(d, pic_id)
	testing.expect(t, sh.rect.x >= 0 && sh.rect.y >= 0)
	testing.expect(t, sh.rect.x + sh.rect.width <= deck.SLIDE_WIDTH_EMU)
	testing.expect(t, sh.rect.y + sh.rect.height <= deck.SLIDE_HEIGHT_EMU)
}
