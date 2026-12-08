package deck_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"

@(test)
lock_is_one_undo_step_and_refuses_moves :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Next"}), deck.Error.None)
	defer deck.destroy(&d)
	s := deck.slide_by_id(&d, d.order[0])
	box, e := deck.insert_text_box(&d, s.id, deck.DEFAULT_BODY_RECT, PERSON)
	testing.expect_value(t, e, deck.Error.None)
	shape, se := deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = {100_000, 100_000, 1_000_000, 500_000}, fill = deck.color_from_rgba({1, 2, 3, 255}), outline = deck.color_transparent()}, PERSON)
	testing.expect_value(t, se, deck.Error.None)
	ids := [3]dagda.Object_Id{deck.title_field(s).info.id, box, shape}
	before := deck.history_len(&d)
	testing.expect(t, deck.set_locked(&d, s.id, ids[:], true, PERSON).changed)
	testing.expect_value(t, deck.history_len(&d), before + 1)
	for id in ids { testing.expect(t, deck.object_locked(&d, id)) }
	// Asking again changes nothing and records nothing.
	again := deck.set_locked(&d, s.id, ids[:], true, PERSON)
	testing.expect(t, !again.changed)
	testing.expect_value(t, deck.history_len(&d), before + 1)

	// Move, resize, nudge, restack and delete are refused.
	_, rev := deck.object_revision(&d, box)
	moved := deck.DEFAULT_BODY_RECT
	moved.x += 9_525
	testing.expect_value(t, deck.set_box_rect(&d, {box, rev}, moved, PERSON).err, deck.Error.Object_Locked)
	_, rev = deck.object_revision(&d, shape)
	testing.expect_value(t, deck.set_box_rect(&d, {shape, rev}, {0, 0, 10, 10}, PERSON).err, deck.Error.Object_Locked)
	testing.expect_value(t, deck.delete_shape(&d, {shape, rev}, PERSON).err, deck.Error.Object_Locked)
	testing.expect_value(t, deck.change_layer(&d, {shape, rev}, 0, PERSON).err, deck.Error.Object_Locked)
	_, rev = deck.object_revision(&d, box)
	testing.expect_value(t, deck.change_layer(&d, {box, rev}, -1, PERSON).err, deck.Error.Object_Locked)
	testing.expect_value(t, deck.group_delete(&d, s.id, ids[1:], PERSON).err, deck.Error.Object_Locked)
	rects := [1]deck.Box_Rect{moved}
	targets := [1]dagda.Action_Target{{box, rev}}
	testing.expect_value(t, deck.group_geometry(&d, s.id, targets[:], rects[:], PERSON).err, deck.Error.Object_Locked)
	testing.expect_value(t, deck.history_len(&d), before + 1)
	testing.expect_value(t, deck.layer_count(s), 4)

	// Text and formatting can still change.
	testing.expect(t, deck.commit(&d, {box, rev}, "Still editable", PERSON).changed)
	testing.expect(t, deck.group_format(&d, s.id, ids[:2], {bit = deck.BOLD, enabled = true}, PERSON).changed)
	_, sh, at := deck.find_shape(&d, shape)
	next := sh^
	next.fill = deck.color_from_rgba({200, 10, 10, 255})
	testing.expect(t, deck.modify_shape(&d, {shape, sh.revision}, next, at, PERSON).changed)
	_, sh, _ = deck.find_shape(&d, shape)
	testing.expect(t, sh.locked)
	// Undoing the text edits leaves the lock in place.
	for _ in 0..<3 { testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None) }
	for id in ids { testing.expect(t, deck.object_locked(&d, id)) }

	// Undo unlocks all three in one step; redo locks them again.
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	for id in ids { testing.expect(t, !deck.object_locked(&d, id)) }
	testing.expect_value(t, deck.redo(&d, PERSON).err, deck.Error.None)
	for id in ids { testing.expect(t, deck.object_locked(&d, id)) }
	testing.expect(t, deck.set_locked(&d, s.id, ids[:], false, PERSON).changed)
	_, rev = deck.object_revision(&d, box)
	testing.expect(t, deck.set_box_rect(&d, {box, rev}, moved, PERSON).changed)
}

@(test)
lock_refuses_undo_that_would_move_a_locked_object :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Next"}), deck.Error.None)
	defer deck.destroy(&d)
	s := deck.slide_by_id(&d, d.order[0])
	moved := deck.title_field(s).rect
	moved.y += 95_250
	testing.expect(t, deck.set_box_rect(&d, {deck.title_field(s).info.id, deck.title_field(s).revision}, moved, PERSON).changed)
	// Another author locks the title; the person's move can no longer be undone.
	testing.expect(t, deck.set_object_locked(&d, {deck.title_field(s).info.id, deck.title_field(s).revision}, true, PEER).changed)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, deck.title_field(s).rect, moved)
	// Reset Slide keeps the locked title where it is.
	testing.expect(t, deck.set_box_rect(&d, {deck.body_field(s).info.id, deck.body_field(s).revision}, {0, 0, 1_000_000, 1_000_000}, PEER).changed)
	testing.expect(t, deck.reset_slide(&d, s.id, PEER).changed)
	testing.expect_value(t, deck.title_field(s).rect, moved)
	testing.expect(t, deck.title_ph(s).locked)
	testing.expect_value(t, deck.undo(&d, PEER).err, deck.Error.None)
	testing.expect(t, deck.title_ph(s).locked)
	// A stale target is refused.
	testing.expect_value(t, deck.set_object_locked(&d, {deck.title_field(s).info.id, deck.title_field(s).revision - 1}, false, PEER).err, deck.Error.Stale_Revision)
}

@(test)
lock_survives_save_duplicate_and_not_paste :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Next"}), deck.Error.None)
	defer deck.destroy(&d)
	s := deck.slide_by_id(&d, d.order[0])
	box, _ := deck.insert_text_box(&d, s.id, deck.DEFAULT_BODY_RECT, PERSON)
	shape, _ := deck.insert_shape(&d, s.id, {kind = .Ellipse, rect = deck.DEFAULT_TITLE_RECT, fill = deck.color_transparent(), outline = deck.color_transparent()}, PERSON)
	ids := [4]dagda.Object_Id{deck.title_field(s).info.id, deck.body_field(s).info.id, box, shape}
	testing.expect(t, deck.set_locked(&d, s.id, ids[:], true, PERSON).changed)
	data, se := deck.save(&d)
	testing.expect_value(t, se, deck.Codec_Error.None)
	defer delete(data)
	testing.expect_value(t, deck.load(&d, data), deck.Codec_Error.None)
	s = deck.slide_by_id(&d, d.order[0])
	for id in ids { testing.expect(t, deck.object_locked(&d, id)) }

	dup, de := deck.duplicate_slide(&d, s.id, PERSON)
	testing.expect_value(t, de, deck.Error.None)
	copy_slide := deck.slide_by_id(&d, dup.slide)
	testing.expect(t, deck.title_ph(copy_slide).locked && deck.body_ph(copy_slide).locked)
	testing.expect(t, copy_slide.shapes[0].locked)
	for b in copy_slide.boxes { if b.live { testing.expect(t, b.locked) } }

	// A duplicated text box and pasted objects start unlocked.
	s = deck.slide_by_id(&d, d.order[0])
	dup_box, be := deck.insert_text_box(&d, s.id, deck.DEFAULT_BODY_RECT, PERSON, deck.text_box(s, box))
	testing.expect_value(t, be, deck.Error.None)
	testing.expect(t, !deck.object_locked(&d, dup_box))
	bytes, ce := deck.copy_objects(&d, s.id, ids[2:])
	testing.expect_value(t, ce, deck.Codec_Error.None)
	defer delete(bytes)
	out: [deck.MAX_LAYERS]dagda.Object_Id
	n, pe := deck.paste_objects(&d, d.order[1], bytes, PERSON, out[:])
	testing.expect_value(t, pe, deck.Error.None)
	for id in out[:n] { testing.expect(t, !deck.object_locked(&d, id)) }
}
