package deck_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"

@(test)
copy_and_paste_slide_across_decks_preserves_content_and_undoes :: proc(t: ^testing.T) {
	src: deck.Deck
	testing.expect_value(t, deck.init(&src, {"Cover", "Details"}), deck.Error.None)
	defer deck.destroy(&src)

	png := #load("../fixtures/shape-tile.png", []u8)
	jpeg := #load("../fixtures/shape-tile.jpg", []u8)

	// Put a picture on slide 1 too so we verify copy_slide only includes slide 2's picture.
	_, pic1_err := deck.insert_shape(&src, src.order[0], {kind = .Picture, rect = {100_000, 100_000, 800_000, 400_000}}, PERSON, jpeg)
	testing.expect_value(t, pic1_err, deck.Error.None)

	s := deck.slide_by_id(&src, src.order[1])
	testing.expect(t, deck.apply_layout(&src, s.id, .Section_Header, PERSON).changed)
	testing.expect(t, deck.commit(&src, {deck.title_field(s).info.id, deck.title_field(s).revision}, "Styled Heading", PERSON).changed)
	testing.expect(t, deck.commit(&src, {deck.body_field(s).info.id, deck.body_field(s).revision}, "Line one\nLine two", PERSON).changed)
	testing.expect(t, deck.commit(&src, {s.notes.info.id, s.notes.revision}, "Speaker note", PERSON).changed)

	// Formatting + explicit font family on title, body, notes.
	testing.expect(t, deck.edit_format(&src, {deck.title_field(s).info.id, deck.title_field(s).revision}, {start = 0, end = 6, bit = deck.BOLD, enabled = true}, PERSON).changed)
	testing.expect(t, deck.edit_family(&src, {deck.title_field(s).info.id, deck.title_field(s).revision}, 0, 6, "Georgia", PERSON).changed)
	testing.expect(t, deck.edit_format(&src, {deck.body_field(s).info.id, deck.body_field(s).revision}, {start = 0, end = 8, bit = deck.ITALIC, enabled = true}, PERSON).changed)
	testing.expect(t, deck.edit_format(&src, {deck.body_field(s).info.id, deck.body_field(s).revision}, {start = 0, end = 8, align = .Center}, PERSON).changed)
	testing.expect(t, deck.edit_format(&src, {s.notes.info.id, s.notes.revision}, {start = 0, end = 7, bit = deck.UNDERLINE, enabled = true}, PERSON).changed)

	// Moved title rect, rectangle shape, picture, and independent formatted text box.
	moved_rect := deck.Box_Rect{700_000, 500_000, 6_000_000, 1_100_000}
	testing.expect(t, deck.set_box_rect(&src, {deck.title_field(s).info.id, deck.title_field(s).revision}, moved_rect, PERSON).changed)
	rect_id, rerr := deck.insert_shape(&src, s.id, {kind = .Rectangle, rect = {200_000, 2_000_000, 2_000_000, 1_200_000}, fill = deck.color_from_rgba({20, 90, 180, 255})}, PERSON)
	testing.expect_value(t, rerr, deck.Error.None)
	pic_id, perr := deck.insert_shape(&src, s.id, {kind = .Picture, rect = {3_000_000, 2_000_000, 1_600_000, 800_000}}, PERSON, png)
	testing.expect_value(t, perr, deck.Error.None)
	box_id, berr := deck.insert_text_box(&src, s.id, {5_000_000, 2_000_000, 2_400_000, 900_000}, PERSON)
	testing.expect_value(t, berr, deck.Error.None)
	box := deck.text_box(s, box_id)
	testing.expect(t, deck.commit(&src, {box_id, box.field.revision}, "Callout", PERSON).changed)
	testing.expect(t, deck.edit_family(&src, {box_id, box.field.revision}, 0, 7, "Courier New", PERSON).changed)
	// Reorder a layer so explicit layer order is non-trivial.
	_, rect_rev := deck.object_revision(&src, rect_id)
	testing.expect(t, deck.change_layer(&src, {rect_id, rect_rev}, 0, PERSON).changed)

	payload, cerr := deck.copy_slide(&src, s.id)
	testing.expect_value(t, cerr, deck.Codec_Error.None)
	defer delete(payload)

	// Paste into a second independent deck with a different font table.
	dst: deck.Deck
	testing.expect_value(t, deck.init(&dst, {"Alpha", "Omega"}), deck.Error.None)
	defer deck.destroy(&dst)
	dst0 := deck.slide_by_id(&dst, dst.order[0])
	testing.expect(t, deck.edit_family(&dst, {deck.title_field(dst0).info.id, deck.title_field(dst0).revision}, 0, 5, "Liberation Sans", PERSON).changed)
	alpha_id, omega_id := dst.order[0], dst.order[1]

	hist_before := deck.history_len(&dst)
	pasted, paste_err := deck.paste_slide(&dst, alpha_id, payload, PERSON)
	testing.expect_value(t, paste_err, deck.Error.None)
	testing.expect_value(t, deck.history_len(&dst), hist_before + 1)
	testing.expect_value(t, dst.count, 3)
	testing.expect_value(t, dst.order[0], alpha_id)
	testing.expect_value(t, dst.order[1], pasted.slide)
	testing.expect_value(t, dst.order[2], omega_id)

	// Verify content, formatting, remapped fonts, notes, layout, objects, layers, and picture.
	ps := deck.slide_by_id(&dst, pasted.slide)
	testing.expect(t, ps != nil)
	if ps == nil { return }
	testing.expect_value(t, ps.layout, deck.Slide_Layout.Section_Header)
	testing.expect_value(t, string(deck.title_field(ps).text), "Styled Heading")
	testing.expect_value(t, string(deck.body_field(ps).text), "Line one\nLine two")
	testing.expect_value(t, string(ps.notes.text), "Speaker note")
	testing.expect_value(t, deck.title_field(ps).rect, moved_rect)
	testing.expect_value(t, deck.style_at(deck.title_field(ps).format, 0), deck.BOLD)
	testing.expect_value(t, deck.font_name(&dst.fonts, deck.character_at(deck.title_field(ps).format, 0).family), "Georgia")
	testing.expect_value(t, deck.style_at(deck.body_field(ps).format, 0), deck.ITALIC)
	testing.expect_value(t, deck.alignment_at(deck.body_field(ps).format, 0), dagda.Label_H_Align.Center)
	testing.expect_value(t, deck.style_at(ps.notes.format, 0), deck.UNDERLINE)

	testing.expect_value(t, len(ps.shapes), 2)
	testing.expect_value(t, ps.shapes[0].kind, deck.Shape_Kind.Rectangle)
	testing.expect_value(t, ps.shapes[0].fill, deck.color_from_rgba({20, 90, 180, 255}))
	testing.expect(t, ps.shapes[0].id != rect_id)
	testing.expect_value(t, ps.shapes[1].kind, deck.Shape_Kind.Picture)
	testing.expect(t, ps.shapes[1].id != pic_id)
	testing.expect_value(t, ps.shapes[1].image, deck.picture_hash(png))
	testing.expect_value(t, len(dst.pictures), 1)
	testing.expect(t, deck.picture_by_hash(&dst, deck.picture_hash(png)) != nil)
	testing.expect(t, deck.picture_by_hash(&dst, deck.picture_hash(jpeg)) == nil)

	testing.expect_value(t, len(ps.boxes), 1)
	testing.expect(t, ps.boxes[0].live)
	testing.expect(t, ps.boxes[0].field.info.id != box_id)
	testing.expect_value(t, string(ps.boxes[0].field.text), "Callout")
	testing.expect_value(t, deck.font_name(&dst.fonts, deck.character_at(ps.boxes[0].field.format, 0).family), "Courier New")
	testing.expect_value(t, deck.layer_id(ps, 0), ps.shapes[0].id)

	// One undo removes the pasted slide; one redo restores it with identical IDs and content.
	undo_res := deck.undo(&dst, PERSON)
	testing.expect_value(t, undo_res.err, deck.Error.None)
	testing.expect_value(t, dst.count, 2)
	testing.expect_value(t, dst.order[0], alpha_id)
	testing.expect_value(t, dst.order[1], omega_id)

	redo_res := deck.redo(&dst, PERSON)
	testing.expect_value(t, redo_res.err, deck.Error.None)
	testing.expect_value(t, redo_res.restored_slide, pasted.slide)
	testing.expect_value(t, dst.count, 3)
	testing.expect_value(t, dst.order[1], pasted.slide)
	restored := deck.slide_by_id(&dst, pasted.slide)
	testing.expect_value(t, string(deck.title_field(restored).text), "Styled Heading")
	testing.expect_value(t, len(restored.shapes), 2)
	testing.expect_value(t, len(restored.boxes), 1)

	// Pasting with after == 0 appends at the end; agent actor shares undo stack.
	hist_before = deck.history_len(&dst)
	appended, app_err := deck.paste_slide(&dst, 0, payload, AGENT)
	testing.expect_value(t, app_err, deck.Error.None)
	testing.expect_value(t, deck.history_len(&dst), hist_before + 1)
	testing.expect_value(t, dst.count, 4)
	testing.expect_value(t, dst.order[3], appended.slide)
	testing.expect_value(t, deck.undo(&dst, PERSON).err, deck.Error.None)
	testing.expect_value(t, dst.count, 3)
}

@(test)
copy_and_paste_slide_rejects_invalid_inputs_and_full_deck :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"One", "Two"}), deck.Error.None)
	defer deck.destroy(&d)

	_, bad_src := deck.copy_slide(&d, deck.Slide_Id(9999))
	testing.expect_value(t, bad_src, deck.Codec_Error.Corrupt)

	valid, ok_err := deck.copy_slide(&d, d.order[0])
	testing.expect_value(t, ok_err, deck.Codec_Error.None)
	defer delete(valid)

	// Multi-slide document is rejected by paste_slide.
	full_doc, serr := deck.save(&d)
	testing.expect_value(t, serr, deck.Codec_Error.None)
	defer delete(full_doc)
	_, multi_err := deck.paste_slide(&d, d.order[0], full_doc, PERSON)
	testing.expect_value(t, multi_err, deck.Error.Invalid_Position)

	// Corrupt payload and unknown target slide are rejected without changing the deck.
	rev := d.revision
	_, corrupt_err := deck.paste_slide(&d, d.order[0], []u8{'b', 'a', 'd'}, PERSON)
	testing.expect_value(t, corrupt_err, deck.Error.Invalid_Position)
	_, unknown_err := deck.paste_slide(&d, deck.Slide_Id(9999), valid, PERSON)
	testing.expect_value(t, unknown_err, deck.Error.Unknown_Slide)
	testing.expect_value(t, d.revision, rev)

	// Full deck returns Deck_Full.
	for d.count < deck.MAX_SLIDES {
		_, aerr := deck.add_slide(&d, "Fill", PERSON)
		testing.expect_value(t, aerr, deck.Error.None)
	}
	_, full_err := deck.paste_slide(&d, d.order[0], valid, PERSON)
	testing.expect_value(t, full_err, deck.Error.Deck_Full)
}
