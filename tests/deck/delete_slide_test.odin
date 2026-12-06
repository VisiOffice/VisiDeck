package deck_test

import "core:mem"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"

@(test)
test_delete_and_undo_preserve_slide_identity_order_and_author_history :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d := &f.d
	a, b := f.slides[0], f.slides[1]
	c, _ := deck.add_slide(d, "C", PERSON)
	testing.expect_value(t, deck.move_slide(d, c.slide, 1, PERSON), deck.Error.None)
	body := body_of(t, d, c.slide)
	edit(t, d, c.object.id, "Changed title", PEER)
	edit(t, d, body.object.id, "α\n\nβ", PEER)
	title_target := target_at(t, d, c.object.id)
	body_target := target_at(t, d, body.object.id)
	survivor, _ := deck.snapshot(d, f.second)
	revision, events := d.revision, f.events.count

	testing.expect_value(t, deck.delete_slide(d, c.slide, AGENT), deck.Error.None)
	testing.expect_value(t, d.revision, revision + 1)
	testing.expect_value(t, f.events.count, events + 1)
	seen := f.events.seen[events]
	testing.expect_value(t, seen.kind, deck.Change_Kind.Delete_Slide)
	testing.expect_value(t, seen.actor, AGENT)
	testing.expect_value(t, seen.slide, c.slide)
	info, ok := deck.history_at(d, 4)
	testing.expect(t, ok)
	testing.expect_value(t, info.kind, deck.Change_Kind.Delete_Slide)
	testing.expect_value(t, info.actor, AGENT)
	testing.expect_value(t, info.object, dagda.Object_Id(c.slide))
	testing.expect_value(t, first_two(d), [2]deck.Slide_Id{a, b})
	_, err := deck.find_title(d, c.slide, deck.ROLE_TITLE)
	testing.expect_value(t, err, deck.Error.Unknown_Slide)
	for target in ([2]dagda.Action_Target{title_target, body_target}) {
		testing.expect_value(t, deck.commit(d, target, "late", PEER).err, deck.Error.Unknown_Object)
	}
	testing.expect_value(t, deck.undo(d, PEER).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, deck.history_len(d), 5)
	testing.expect_value(t, d.revision, revision + 1)

	// A new slide can use the freed slot without taking any deleted ID.
	titles, _ := deck.upcoming_title_ids(d)
	bodies, _ := deck.upcoming_body_ids(d)
	added, _ := deck.duplicate_slide(d, b, PEER)
	new_body := body_of(t, d, added.slide)
	testing.expect_value(t, added.object.id, titles[0])
	testing.expect_value(t, new_body.object.id, bodies[0])
	for id in ([3]u64{u64(added.slide), u64(added.object.id), u64(new_body.object.id)}) {
		testing.expect(t, id != u64(c.slide) && id != u64(c.object.id) && id != u64(body.object.id))
	}
	// The human can undo their agent's delete, retaining the peer's copy.
	restored := deck.undo(d, PERSON)
	testing.expect_value(t, restored.err, deck.Error.None)
	testing.expect_value(t, restored.object, dagda.Object_Id(c.slide))
	testing.expect_value(t, restored.revision, revision + 3)
	order, count := deck.slide_order(d)
	testing.expect_value(t, count, 4)
	for id, i in ([4]deck.Slide_Id{a, c.slide, b, added.slide}) {
		testing.expect_value(t, order[i], id)
	}
	event := f.events.seen[f.events.count - 1]
	testing.expect_value(t, event.kind, deck.Change_Kind.Undo)
	testing.expect_value(t, event.slide, c.slide)
	testing.expect_value(t, event.actor, PERSON)
	testing.expect_value(t, event.object, c.object.id)
	testing.expect_value(t, text_of(t, d, c.object.id), "Changed title")
	testing.expect_value(t, text_of(t, d, body.object.id), "α\n\nβ")
	again, _ := deck.snapshot(d, f.second)
	testing.expect_value(t, again, survivor)
	for target in ([2]dagda.Action_Target{title_target, body_target}) {
		testing.expect_value(t, deck.commit(d, target, "late", PEER).err, deck.Error.Stale_Revision)
	}
	testing.expect_value(t, deck.undo(d, PEER).object, dagda.Object_Id(added.slide))
	testing.expect_value(t, deck.undo(d, PEER).object, body.object.id)
	testing.expect_value(t, text_of(t, d, body.object.id), "")
	testing.expect_value(t, deck.undo(d, PEER).object, c.object.id)
	testing.expect_value(t, text_of(t, d, c.object.id), "C")
}

@(test)
test_last_slide_refusal_and_one_slide_round_trip :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d := &f.d
	body := body_of(t, d, f.slides[1])
	edit(t, d, body.object.id, "kept\nbody", PERSON)
	testing.expect_value(t, deck.delete_slide(d, f.slides[0], PERSON), deck.Error.None)
	revision, depth, events := d.revision, deck.history_len(d), f.events.count
	testing.expect_value(t, deck.delete_slide(d, f.slides[1], PERSON), deck.Error.Last_Slide)
	testing.expect_value(t, deck.delete_slide(d, f.slides[0], PERSON), deck.Error.Unknown_Slide)
	testing.expect_value(t, deck.delete_slide(d, 0, PERSON), deck.Error.Unknown_Slide)
	testing.expect_value(t, d.revision, revision)
	testing.expect_value(t, deck.history_len(d), depth)
	testing.expect_value(t, f.events.count, events)
	saved, err := deck.save(d)
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(saved)
	// Load over the live deck to also release the delete history.
	testing.expect_value(t, deck.load(d, saved), deck.Codec_Error.None)
	order, count := deck.slide_order(d)
	testing.expect_value(t, count, 1)
	testing.expect_value(t, order[0], f.slides[1])
	testing.expect_value(t, text_of(t, d, f.second), SECOND)
	testing.expect_value(t, text_of(t, d, body.object.id), "kept\nbody")
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.Nothing_To_Undo)
}

@(test)
test_full_deck_blocks_restore_until_a_slot_opens :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d := &f.d
	testing.expect_value(t, deck.delete_slide(d, f.slides[1], PERSON), deck.Error.None)
	for deck.slide_count(d) < deck.MAX_SLIDES {
		_, err := deck.add_slide(d, "Other", PEER)
		testing.expect_value(t, err, deck.Error.None)
	}
	revision := d.revision
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, d.revision, revision)
	testing.expect_value(t, deck.history_len(d), deck.MAX_SLIDES)
	order, count := deck.slide_order(d)
	testing.expect_value(t, deck.delete_slide(d, order[count - 1], PEER), deck.Error.None)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.slide_count(d), deck.MAX_SLIDES)
	testing.expect_value(t, first_two(d), f.slides)
	testing.expect_value(t, text_of(t, d, f.second), SECOND)
}

@(test)
test_delete_allocation_failure_is_atomic :: proc(t: ^testing.T) {
	for allowed in 0 ..< 3 {
		state := Fail_State{backing = context.allocator, allowed = -1}
		allocator := mem.Allocator{procedure = fail_allocator_proc, data = &state}
		d: deck.Deck
		testing.expect_value(t, deck.init(&d, {FIRST, SECOND}, allocator), deck.Error.None)
		defer deck.destroy(&d)
		events: Recorder
		deck.add_observer(&d, record, &events)
		before := shape_of(&d)
		state.allowed = allowed
		testing.expect_value(t, deck.delete_slide(&d, 1, PERSON), deck.Error.Alloc_Failed)
		state.allowed = -1
		testing.expect_value(t, shape_of(&d), before)
		testing.expect_value(t, events.count, 0)
		testing.expect_value(t, deck.delete_slide(&d, 1, PERSON), deck.Error.None)
	}
}

@(test)
test_delete_reserves_low_and_high_ids_in_loaded_deck :: proc(t: ^testing.T) {
	MAX :: max(u64)
	bytes := build_doc({{MAX, 42, "First"}, {1, 2, "Removed"}})
	defer delete(bytes)
	d: deck.Deck
	testing.expect_value(t, deck.load(&d, bytes), deck.Codec_Error.None)
	defer deck.destroy(&d)
	testing.expect_value(t, deck.delete_slide(&d, 1, PERSON), deck.Error.None)
	// The highest structural ID forces the allocator to fill gaps from
	// below. The removed slide also owns a body at the top of the range.
	added, err := deck.add_slide(&d, "Added", PEER)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, added.slide, deck.Slide_Id(3))
	testing.expect_value(t, added.object.id, dagda.Object_Id(4))
	testing.expect_value(t, u64(body_of(t, &d, added.slide).object.id), MAX - 3)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &d, 2), "Removed")
	testing.expect_value(t, u64(body_of(t, &d, 1).object.id), MAX - 2)
}
