package deck_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"

PT :: i32(deck.EMU_PER_POINT)

Stack_Fixture :: struct {
	d:     deck.Deck,
	s:     ^deck.Slide,
	cards: [3]dagda.Object_Id,
	group: dagda.Object_Id,
}

stack_box :: proc(t: ^testing.T, f: ^Stack_Fixture, r: deck.Box_Rect, text: string) -> dagda.Object_Id {
	id, err := deck.insert_text_box(&f.d, f.s.id, r, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	set_text(t, &f.d, id, text, PERSON)
	return id
}

set_text :: proc(t: ^testing.T, d: ^deck.Deck, id: dagda.Object_Id, text: string, actor: deck.Actor) -> deck.Commit_Result {
	snap, err := deck.text_snapshot(d, id)
	testing.expect_value(t, err, deck.Error.None)
	res := deck.commit(d, deck.target_of(snap), text, actor)
	testing.expect_value(t, res.err, deck.Error.None)
	return res
}

group_target :: proc(f: ^Stack_Fixture, id: dagda.Object_Id) -> dagda.Action_Target {
	_, rev := deck.object_revision(&f.d, id)
	return {id = id, base_revision = rev}
}

stack_rect :: proc(f: ^Stack_Fixture, id: dagda.Object_Id) -> deck.Box_Rect {
	r, _ := deck.object_rect(&f.d, f.s, id)
	return r
}

// Three text cards side by side, grouped.
make_stack :: proc(t: ^testing.T, f: ^Stack_Fixture, st: deck.Stack_Layout) {
	deck.stack_text_measure = nil
	testing.expect_value(t, deck.init(&f.d, {"Title", "Next"}), deck.Error.None)
	f.s = deck.slide_by_id(&f.d, f.d.order[0])
	f.cards[0] = stack_box(t, f, {1_000_000, 3_000_000, 2_000_000, 700_000}, "One")
	f.cards[1] = stack_box(t, f, {3_500_000, 3_000_000, 2_000_000, 700_000}, "Two")
	f.cards[2] = stack_box(t, f, {6_000_000, 3_000_000, 2_000_000, 700_000}, "Three")
	g, res := deck.group_objects(&f.d, f.s.id, f.cards[:], PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	f.group = g
	set := deck.set_stack(&f.d, group_target(f, g), st, PERSON)
	testing.expect_value(t, set.err, deck.Error.None)
}

expect_row :: proc(t: ^testing.T, f: ^Stack_Fixture, gap: i32, loc := #caller_location) {
	for i in 0 ..< 2 {
		a, b := stack_rect(f, f.cards[i]), stack_rect(f, f.cards[i + 1])
		testing.expect_value(t, b.x, a.x + a.width + gap, loc)
	}
}

@(test)
row_reflows_when_text_grows_in_one_undo_step :: proc(t: ^testing.T) {
	f: Stack_Fixture
	gap := 12 * PT
	make_stack(t, &f, {direction = .Row, align = .Start, gap = gap, hug_width = true, hug_height = true})
	defer deck.destroy(&f.d)
	for c in f.cards {
		testing.expect_value(t, deck.set_stack_child(&f.d, f.s.id, c, {width = .Hug}, PERSON).err, deck.Error.None)
	}
	expect_row(t, &f, gap)
	// The first card did not move when the group became a stack.
	testing.expect_value(t, stack_rect(&f, f.cards[0]).x, i32(1_000_000))
	frame := stack_rect(&f, f.group)
	last := stack_rect(&f, f.cards[2])
	testing.expect_value(t, frame.x + frame.width, last.x + last.width)

	before: [3]deck.Box_Rect
	for c, i in f.cards { before[i] = stack_rect(&f, c) }
	steps := deck.history_len(&f.d)
	set_text(t, &f.d, f.cards[1], "A much longer middle card", PERSON)
	testing.expect_value(t, deck.history_len(&f.d), steps + 1)
	testing.expect(t, stack_rect(&f, f.cards[1]).width > before[1].width)
	testing.expect(t, stack_rect(&f, f.cards[2]).x > before[2].x)
	testing.expect_value(t, stack_rect(&f, f.cards[0]), before[0])
	expect_row(t, &f, gap)

	// One undo puts the text and every card back.
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	for c, i in f.cards { testing.expect_value(t, stack_rect(&f, c), before[i]) }
	snap, _ := deck.text_snapshot(&f.d, f.cards[1])
	testing.expect_value(t, snap.text, "Two")
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.None)
	testing.expect(t, stack_rect(&f, f.cards[1]).width > before[1].width)
	expect_row(t, &f, gap)
	// The text is still the author's to undo after its stack moved it.
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None) // the last sizing
}

@(test)
setting_a_stack_is_one_undo_step :: proc(t: ^testing.T) {
	f: Stack_Fixture
	deck.stack_text_measure = nil
	testing.expect_value(t, deck.init(&f.d, {"Title", "Next"}), deck.Error.None)
	defer deck.destroy(&f.d)
	f.s = deck.slide_by_id(&f.d, f.d.order[0])
	f.cards[0] = stack_box(t, &f, {1_000_000, 1_000_000, 2_000_000, 700_000}, "One")
	f.cards[1] = stack_box(t, &f, {1_500_000, 2_500_000, 3_000_000, 700_000}, "Two")
	f.cards[2] = stack_box(t, &f, {1_200_000, 4_500_000, 2_500_000, 700_000}, "Three")
	g, _ := deck.group_objects(&f.d, f.s.id, f.cards[:], PERSON)
	f.group = g
	before: [3]deck.Box_Rect
	for c, i in f.cards { before[i] = stack_rect(&f, c) }
	steps := deck.history_len(&f.d)
	gap := 6 * PT
	res := deck.set_stack(&f.d, group_target(&f, g), {direction = .Column, align = .Center, gap = gap, padding = 10 * PT, hug_height = true}, PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect_value(t, deck.history_len(&f.d), steps + 1)
	frame := stack_rect(&f, g)
	for i in 0 ..< 3 {
		r := stack_rect(&f, f.cards[i])
		// Centred across the column; text sets each card's height.
		testing.expect_value(t, r.x + r.width / 2, frame.x + frame.width / 2)
		if i > 0 {
			p := stack_rect(&f, f.cards[i - 1])
			testing.expect_value(t, r.y, p.y + p.height + gap)
		}
	}
	testing.expect_value(t, stack_rect(&f, f.cards[0]).y, frame.y + 10 * PT)
	last := stack_rect(&f, f.cards[2])
	testing.expect_value(t, frame.y + frame.height, last.y + last.height + 10 * PT)

	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect(t, deck.stack_of(f.s, g) == nil)
	for c, i in f.cards { testing.expect_value(t, stack_rect(&f, c), before[i]) }
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.None)
	testing.expect(t, deck.stack_of(f.s, g) != nil)
	testing.expect_value(t, stack_rect(&f, f.cards[0]).y, stack_rect(&f, g).y + 10 * PT)
}

@(test)
column_hugs_its_contents :: proc(t: ^testing.T) {
	f: Stack_Fixture
	make_stack(t, &f, {direction = .Column, hug_height = true, hug_width = false, gap = 0})
	defer deck.destroy(&f.d)
	for c in f.cards { testing.expect_value(t, deck.set_stack_child(&f.d, f.s.id, c, {width = .Fill}, PERSON).err, deck.Error.None) }
	frame := stack_rect(&f, f.group)
	for c in f.cards { testing.expect_value(t, stack_rect(&f, c).width, frame.width) }
	h0 := frame.height
	set_text(t, &f.d, f.cards[0], "One\nmore\nlines", PERSON)
	h1 := stack_rect(&f, f.group).height
	testing.expect(t, h1 > h0)
	set_text(t, &f.d, f.cards[0], "One", PERSON)
	testing.expect_value(t, stack_rect(&f, f.group).height, h0)
	// A fixed column shares its room among children that fill it.
	tall := stack_rect(&f, f.group)
	tall.height = 4_000_000
	testing.expect_value(t, deck.set_box_rect(&f.d, group_target(&f, f.group), tall, PERSON).err, deck.Error.None)
	testing.expect_value(t, stack_rect(&f, f.group), tall)
	testing.expect(t, !deck.stack_of(f.s, f.group).hug_height)
	testing.expect_value(t, deck.set_stack_child(&f.d, f.s.id, f.cards[1], {width = .Fill, height = .Fill}, PERSON).err, deck.Error.None)
	a, b, c := stack_rect(&f, f.cards[0]), stack_rect(&f, f.cards[1]), stack_rect(&f, f.cards[2])
	testing.expect_value(t, c.y + c.height, tall.y + tall.height)
	testing.expect_value(t, b.height, tall.height - a.height - c.height)
}

@(test)
moving_a_stack_moves_its_frame :: proc(t: ^testing.T) {
	f: Stack_Fixture
	make_stack(t, &f, {direction = .Row, gap = 5 * PT, padding = 4 * PT, hug_width = true, hug_height = true})
	defer deck.destroy(&f.d)
	frame := stack_rect(&f, f.group)
	first := stack_rect(&f, f.cards[0])
	moved := frame
	moved.x += 500_000
	moved.y -= 200_000
	testing.expect_value(t, deck.set_box_rect(&f.d, group_target(&f, f.group), moved, PERSON).err, deck.Error.None)
	testing.expect_value(t, stack_rect(&f, f.group), moved)
	testing.expect_value(t, stack_rect(&f, f.cards[0]), deck.Box_Rect{first.x + 500_000, first.y - 200_000, first.width, first.height})
	testing.expect(t, deck.stack_of(f.s, f.group).hug_width)
	// Text edits after the move keep the stack where it went.
	set_text(t, &f.d, f.cards[0], "Uno", PERSON)
	testing.expect_value(t, stack_rect(&f, f.group).x, moved.x)
}

@(test)
reordering_is_one_undo_step :: proc(t: ^testing.T) {
	f: Stack_Fixture
	make_stack(t, &f, {direction = .Row, gap = 10 * PT, hug_width = true, hug_height = true})
	defer deck.destroy(&f.d)
	x0 := stack_rect(&f, f.cards[0]).x
	steps := deck.history_len(&f.d)
	testing.expect_value(t, deck.stack_move(&f.d, f.s.id, f.cards[2], 0, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.history_len(&f.d), steps + 1)
	testing.expect_value(t, stack_rect(&f, f.cards[2]).x, x0)
	kids: [8]dagda.Object_Id
	n := deck.stack_children(f.s, f.group, kids[:])
	testing.expect_value(t, n, 3)
	testing.expect_value(t, kids[0], f.cards[2])
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, stack_rect(&f, f.cards[0]).x, x0)
	n = deck.stack_children(f.s, f.group, kids[:])
	testing.expect_value(t, kids[0], f.cards[0])
	// A drop point picks the slot.
	r := stack_rect(&f, f.cards[2])
	testing.expect_value(t, deck.stack_slot(&f.d, f.s, f.group, f.cards[0], {r.x + r.width, r.y}), 2)
}

@(test)
hidden_children_take_no_space_and_locks_freeze :: proc(t: ^testing.T) {
	f: Stack_Fixture
	gap := 10 * PT
	make_stack(t, &f, {direction = .Row, gap = gap, hug_width = true, hug_height = true})
	defer deck.destroy(&f.d)
	a := stack_rect(&f, f.cards[0])
	hidden := []dagda.Object_Id{f.cards[1]}
	testing.expect_value(t, deck.set_hidden(&f.d, f.s.id, hidden, true, PERSON).err, deck.Error.None)
	testing.expect_value(t, stack_rect(&f, f.cards[2]).x, a.x + a.width + gap)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	expect_row(t, &f, gap)

	before := stack_rect(&f, f.cards[2])
	testing.expect_value(t, deck.set_locked(&f.d, f.s.id, []dagda.Object_Id{f.cards[0]}, true, PERSON).err, deck.Error.None)
	set_text(t, &f.d, f.cards[1], "Grown much wider than before", PERSON)
	testing.expect_value(t, stack_rect(&f, f.cards[2]), before)
	testing.expect_value(t, deck.set_stack(&f.d, group_target(&f, f.group), {direction = .Column}, PERSON).err, deck.Error.Object_Locked)
}

@(test)
nested_stacks_lay_out_inside_out :: proc(t: ^testing.T) {
	f: Stack_Fixture
	make_stack(t, &f, {direction = .Row, gap = 10 * PT, hug_width = true, hug_height = true})
	defer deck.destroy(&f.d)
	below := stack_box(t, &f, {1_000_000, 5_000_000, 3_000_000, 600_000}, "Caption")
	outer, res := deck.group_objects(&f.d, f.s.id, []dagda.Object_Id{f.group, below}, PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	gap := 20 * PT
	testing.expect_value(t, deck.set_stack(&f.d, group_target(&f, outer), {direction = .Column, gap = gap, hug_width = true, hug_height = true}, PERSON).err, deck.Error.None)
	row := stack_rect(&f, f.group)
	cap := stack_rect(&f, below)
	testing.expect_value(t, cap.y, row.y + row.height + gap)
	// A taller card in the row pushes the caption down.
	set_text(t, &f.d, f.cards[0], "Line\nLine\nLine", PERSON)
	row2 := stack_rect(&f, f.group)
	testing.expect(t, row2.height > row.height)
	testing.expect_value(t, stack_rect(&f, below).y, row2.y + row2.height + gap)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, stack_rect(&f, below), cap)
}

@(test)
two_authors_converge :: proc(t: ^testing.T) {
	alice := deck.Actor{author = 1, origin = .Human}
	bob := deck.Actor{author = 2, origin = .Agent}
	f: Stack_Fixture
	gap := 8 * PT
	make_stack(t, &f, {direction = .Column, gap = gap, hug_width = true, hug_height = true})
	defer deck.destroy(&f.d)
	set_text(t, &f.d, f.cards[0], "Alice\nwrites\nhere", alice)
	set_text(t, &f.d, f.cards[1], "Bob\nwrites\nhere\ntoo", bob)
	check :: proc(t: ^testing.T, f: ^Stack_Fixture, gap: i32, loc := #caller_location) {
		for i in 0 ..< 2 {
			a, b := stack_rect(f, f.cards[i]), stack_rect(f, f.cards[i + 1])
			testing.expect_value(t, b.y, a.y + a.height + gap, loc)
		}
	}
	check(t, &f, gap)
	testing.expect_value(t, deck.undo(&f.d, alice).err, deck.Error.None)
	check(t, &f, gap)
	snap, _ := deck.text_snapshot(&f.d, f.cards[1])
	testing.expect_value(t, snap.text, "Bob\nwrites\nhere\ntoo")
	testing.expect_value(t, deck.undo(&f.d, bob).err, deck.Error.None)
	check(t, &f, gap)
	testing.expect_value(t, deck.redo(&f.d, alice).err, deck.Error.None)
	check(t, &f, gap)
}

@(test)
stacks_save_and_load :: proc(t: ^testing.T) {
	f: Stack_Fixture
	make_stack(t, &f, {direction = .Row, align = .End, gap = 7 * PT, padding = 3 * PT, hug_width = true, hug_height = false})
	defer deck.destroy(&f.d)
	testing.expect_value(t, deck.set_stack_child(&f.d, f.s.id, f.cards[1], {width = .Hug, height = .Fill}, PERSON).err, deck.Error.None)
	data, err := deck.save(&f.d, context.allocator)
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(data)
	other: deck.Deck
	testing.expect_value(t, deck.init(&other, {"A", "B"}), deck.Error.None)
	defer deck.destroy(&other)
	testing.expect_value(t, deck.load(&other, data), deck.Codec_Error.None)
	s := deck.slide_by_id(&other, other.order[0])
	st := deck.stack_of(s, f.group)
	testing.expect(t, st != nil)
	if st == nil { return }
	testing.expect_value(t, st^, deck.stack_of(f.s, f.group)^)
	fa, _ := deck.stack_frame(f.s, f.group)
	fb, _ := deck.stack_frame(s, f.group)
	testing.expect_value(t, fb, fa)
	testing.expect_value(t, deck.stack_child_size(s, f.cards[1]), deck.Stack_Child{.Hug, .Fill})
	for c in f.cards {
		a, _ := deck.object_rect(&f.d, f.s, c)
		b, _ := deck.object_rect(&other, s, c)
		testing.expect_value(t, b, a)
	}
	again, err2 := deck.save(&other, context.allocator)
	testing.expect_value(t, err2, deck.Codec_Error.None)
	defer delete(again)
	testing.expect_value(t, string(again), string(data))
}

@(test)
a_pasted_stack_keeps_its_offset :: proc(t: ^testing.T) {
	f: Stack_Fixture
	make_stack(t, &f, {direction = .Row, gap = 10 * PT, hug_width = true, hug_height = true})
	defer deck.destroy(&f.d)
	clip, err := deck.copy_objects(&f.d, f.s.id, []dagda.Object_Id{f.group})
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(clip)
	ids: [8]dagda.Object_Id
	n, perr := deck.paste_objects(&f.d, f.s.id, clip, PERSON, ids[:])
	testing.expect_value(t, perr, deck.Error.None)
	testing.expect(t, n > 0)
	copy_group := deck.outermost_group(f.s, ids[0])
	testing.expect(t, copy_group != f.group && deck.stack_of(f.s, copy_group) != nil)
	a, b := stack_rect(&f, f.group), stack_rect(&f, copy_group)
	testing.expect(t, b.x != a.x || b.y != a.y)
	// Laying the copy out keeps it where it was pasted.
	set_text(t, &f.d, ids[0], "Changed", PERSON)
	c := stack_rect(&f, copy_group)
	testing.expect_value(t, c.x, b.x)
	testing.expect_value(t, c.y, b.y)
}
