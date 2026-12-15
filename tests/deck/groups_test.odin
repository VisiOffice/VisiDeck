package deck_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"

Cards :: struct {
	d:     deck.Deck,
	s:     ^deck.Slide,
	a, b, c, box: dagda.Object_Id,
}

group_rect_shape :: proc(t: ^testing.T, d: ^deck.Deck, slide: deck.Slide_Id, r: deck.Box_Rect, kind := deck.Shape_Kind.Rectangle) -> dagda.Object_Id {
	id, err := deck.insert_shape(d, slide, {kind = kind, rect = r, fill = deck.color_from_rgba({1, 2, 3, 255}), outline = deck.color_transparent()}, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	return id
}

// Three rectangles side by side and a text box in front of them.
make_cards :: proc(t: ^testing.T, f: ^Cards) {
	testing.expect_value(t, deck.init(&f.d, {"Title", "Next"}), deck.Error.None)
	f.s = deck.slide_by_id(&f.d, f.d.order[0])
	f.a = group_rect_shape(t, &f.d, f.s.id, {1_000_000, 2_000_000, 2_000_000, 1_000_000})
	f.b = group_rect_shape(t, &f.d, f.s.id, {4_000_000, 2_000_000, 2_000_000, 1_000_000})
	f.c = group_rect_shape(t, &f.d, f.s.id, {7_000_000, 2_000_000, 2_000_000, 1_000_000})
	box, err := deck.insert_text_box(&f.d, f.s.id, {1_000_000, 4_000_000, 3_000_000, 500_000}, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	f.box = box
}

rect_of :: proc(f: ^Cards, id: dagda.Object_Id) -> deck.Box_Rect {
	r, _ := deck.object_rect(&f.d, f.s, id)
	return r
}

@(test)
group_and_ungroup_are_single_undo_steps :: proc(t: ^testing.T) {
	f: Cards
	make_cards(t, &f)
	defer deck.destroy(&f.d)
	before := deck.history_len(&f.d)
	ids := [3]dagda.Object_Id{f.a, f.b, f.c}
	g, res := deck.group_objects(&f.d, f.s.id, ids[:], PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, res.changed)
	testing.expect(t, deck.is_group(f.s, g))
	testing.expect_value(t, deck.group_name(f.s, g), "Group 1")
	testing.expect_value(t, deck.history_len(&f.d), before + 1)
	for id in ids {
		testing.expect_value(t, deck.group_of(f.s, id), g)
		testing.expect_value(t, deck.outermost_group(f.s, id), g)
	}
	testing.expect_value(t, rect_of(&f, g), deck.Box_Rect{1_000_000, 2_000_000, 8_000_000, 1_000_000})
	_, rev := deck.object_revision(&f.d, g)
	testing.expect(t, rev != 0)

	// The tree lists the group with its three children, front first.
	rows: [32]deck.Tree_Row
	n := deck.slide_tree(f.s, rows[:])
	group_row := -1
	for r, i in rows[:n] { if r.id == g { group_row = i } }
	testing.expect(t, group_row >= 0 && rows[group_row].is_group && rows[group_row].depth == 0)
	testing.expect_value(t, rows[group_row + 1].id, f.c)
	testing.expect_value(t, rows[group_row + 1].depth, 1)
	testing.expect_value(t, rows[group_row + 3].id, f.a)

	// Undo and redo bring the same group back with the same ID.
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect(t, !deck.is_group(f.s, g))
	testing.expect_value(t, deck.group_of(f.s, f.a), dagda.Object_Id(0))
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.None)
	testing.expect(t, deck.is_group(f.s, g))
	testing.expect_value(t, deck.group_of(f.s, f.b), g)

	// A second group is "Group 2".
	g2, res2 := deck.group_objects(&f.d, f.s.id, []dagda.Object_Id{g, f.box}, PERSON)
	testing.expect_value(t, res2.err, deck.Error.None)
	testing.expect_value(t, deck.group_name(f.s, g2), "Group 2")

	// Ungroup the outer group: its children go back to the slide.
	testing.expect_value(t, deck.ungroup(&f.d, f.s.id, []dagda.Object_Id{g2}, PERSON).err, deck.Error.None)
	testing.expect(t, !deck.is_group(f.s, g2))
	testing.expect_value(t, deck.group_of(f.s, g), dagda.Object_Id(0))
	testing.expect_value(t, deck.group_of(f.s, f.box), dagda.Object_Id(0))
	testing.expect_value(t, deck.group_of(f.s, f.a), g)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.group_of(f.s, g), g2)

	// Members must be siblings, and two at least.
	_, mixed := deck.group_objects(&f.d, f.s.id, []dagda.Object_Id{f.a, f.box}, PERSON)
	testing.expect_value(t, mixed.err, deck.Error.Invalid_Position)
	_, one := deck.group_objects(&f.d, f.s.id, []dagda.Object_Id{f.box}, PERSON)
	testing.expect_value(t, one.err, deck.Error.Invalid_Position)
	_, gone := deck.group_objects(&f.d, f.s.id, []dagda.Object_Id{f.box, 12345}, PERSON)
	testing.expect_value(t, gone.err, deck.Error.Unknown_Object)
}

@(test)
nested_groups_and_names :: proc(t: ^testing.T) {
	f: Cards
	make_cards(t, &f)
	defer deck.destroy(&f.d)
	inner, r1 := deck.group_objects(&f.d, f.s.id, []dagda.Object_Id{f.a, f.b}, PERSON, "Two cards")
	testing.expect_value(t, r1.err, deck.Error.None)
	outer, r2 := deck.group_objects(&f.d, f.s.id, []dagda.Object_Id{inner, f.c}, PERSON, "Three cards")
	testing.expect_value(t, r2.err, deck.Error.None)
	testing.expect_value(t, deck.group_of(f.s, inner), outer)
	testing.expect_value(t, deck.group_of(f.s, f.a), inner)
	testing.expect_value(t, deck.outermost_group(f.s, f.a), outer)
	testing.expect_value(t, deck.child_toward(f.s, outer, f.a), inner)
	testing.expect_value(t, deck.child_toward(f.s, inner, f.a), f.a)
	testing.expect_value(t, deck.group_depth(f.s, f.a), 2)
	leaves: [8]dagda.Object_Id
	testing.expect_value(t, deck.group_leaves(f.s, outer, leaves[:]), 3)

	// Addressed by name, ignoring case, or by decimal ID.
	testing.expect_value(t, deck.find_named(f.s, "three CARDS"), outer)
	testing.expect_value(t, deck.find_named(f.s, "Two cards"), inner)
	testing.expect_value(t, deck.find_named(f.s, "nothing"), dagda.Object_Id(0))

	// Renaming a group is one undo step; an empty name keeps the old one.
	_, rev := deck.object_revision(&f.d, inner)
	before := deck.history_len(&f.d)
	testing.expect(t, deck.set_object_name(&f.d, {inner, rev}, "Pair", PERSON).changed)
	testing.expect_value(t, deck.group_name(f.s, inner), "Pair")
	testing.expect_value(t, deck.history_len(&f.d), before + 1)
	testing.expect_value(t, deck.set_object_name(&f.d, {inner, rev}, "Again", PERSON).err, deck.Error.Stale_Revision)
	_, rev = deck.object_revision(&f.d, inner)
	testing.expect(t, !deck.set_object_name(&f.d, {inner, rev}, "  ", PERSON).changed)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.group_name(f.s, inner), "Two cards")

	// Ungrouping the inner group keeps its children in the outer one.
	testing.expect_value(t, deck.ungroup(&f.d, f.s.id, []dagda.Object_Id{inner}, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.group_of(f.s, f.a), outer)
	testing.expect_value(t, deck.group_of(f.s, f.b), outer)
}

@(test)
grouping_closes_up_at_the_frontmost_member :: proc(t: ^testing.T) {
	f: Cards
	make_cards(t, &f)
	defer deck.destroy(&f.d)
	// Layers: title, body?, a, b, c, box (back to front). Group a and c:
	// a moves up next to c, b falls behind them.
	at_b := deck.layer_index(f.s, f.b)
	g, res := deck.group_objects(&f.d, f.s.id, []dagda.Object_Id{f.a, f.c}, PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect_value(t, deck.layer_index(f.s, f.b), at_b - 1)
	testing.expect_value(t, deck.layer_index(f.s, f.a) + 1, deck.layer_index(f.s, f.c))
	testing.expect(t, deck.layer_index(f.s, f.c) < deck.layer_index(f.s, f.box))
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.layer_index(f.s, f.b), at_b)
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.None)
	testing.expect(t, deck.is_group(f.s, g))

	// Bring Forward on the group jumps it over the box in one step, with
	// both its objects.
	testing.expect_value(t, deck.group_restack(&f.d, f.s.id, g, .Forward, PERSON).err, deck.Error.None)
	testing.expect(t, deck.layer_index(f.s, f.a) > deck.layer_index(f.s, f.box))
	testing.expect_value(t, deck.layer_index(f.s, f.a) + 1, deck.layer_index(f.s, f.c))
	// Inside the group, Send to Back stays inside it.
	testing.expect_value(t, deck.group_restack(&f.d, f.s.id, f.c, .Back, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.layer_index(f.s, f.c) + 1, deck.layer_index(f.s, f.a))
	testing.expect(t, deck.layer_index(f.s, f.c) > deck.layer_index(f.s, f.box))
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect(t, deck.layer_index(f.s, f.c) < deck.layer_index(f.s, f.box))
}

@(test)
moving_and_resizing_a_group_scales_its_objects :: proc(t: ^testing.T) {
	f: Cards
	make_cards(t, &f)
	defer deck.destroy(&f.d)
	g, _ := deck.group_objects(&f.d, f.s.id, []dagda.Object_Id{f.a, f.b, f.c}, PERSON)
	_, rev := deck.object_revision(&f.d, g)
	before := deck.history_len(&f.d)
	// Move by (500_000, -1_000_000).
	moved := deck.set_box_rect(&f.d, {g, rev}, {1_500_000, 1_000_000, 8_000_000, 1_000_000}, PERSON)
	testing.expect_value(t, moved.err, deck.Error.None)
	testing.expect_value(t, deck.history_len(&f.d), before + 1)
	testing.expect_value(t, rect_of(&f, f.a), deck.Box_Rect{1_500_000, 1_000_000, 2_000_000, 1_000_000})
	testing.expect_value(t, rect_of(&f, f.c), deck.Box_Rect{7_500_000, 1_000_000, 2_000_000, 1_000_000})
	// Halve it: every card halves, gaps included.
	_, rev = deck.object_revision(&f.d, g)
	testing.expect_value(t, deck.set_box_rect(&f.d, {g, rev}, {1_500_000, 1_000_000, 4_000_000, 500_000}, PERSON).err, deck.Error.None)
	testing.expect_value(t, rect_of(&f, f.a), deck.Box_Rect{1_500_000, 1_000_000, 1_000_000, 500_000})
	testing.expect_value(t, rect_of(&f, f.b), deck.Box_Rect{3_000_000, 1_000_000, 1_000_000, 500_000})
	testing.expect_value(t, rect_of(&f, g), deck.Box_Rect{1_500_000, 1_000_000, 4_000_000, 500_000})
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, rect_of(&f, f.b), deck.Box_Rect{4_000_000, 2_000_000, 2_000_000, 1_000_000})

	// A group target in group_geometry moves the group as one member.
	_, rev = deck.object_revision(&f.d, g)
	_, brev := deck.object_revision(&f.d, f.box)
	targets := [2]dagda.Action_Target{{g, rev}, {f.box, brev}}
	rects := [2]deck.Box_Rect{{1_000_000, 3_000_000, 8_000_000, 1_000_000}, {1_000_000, 5_000_000, 3_000_000, 500_000}}
	testing.expect(t, deck.group_geometry(&f.d, f.s.id, targets[:], rects[:], PERSON).changed)
	testing.expect_value(t, rect_of(&f, f.c).y, i32(3_000_000))
	testing.expect_value(t, rect_of(&f, f.box).y, i32(5_000_000))

	// A stale group target is refused.
	testing.expect_value(t, deck.check_box_rect(&f.d, {g, rev + 100}, rects[0]).err, deck.Error.Stale_Revision)
}

@(test)
lock_hide_and_delete_act_on_the_whole_group :: proc(t: ^testing.T) {
	f: Cards
	make_cards(t, &f)
	defer deck.destroy(&f.d)
	g, _ := deck.group_objects(&f.d, f.s.id, []dagda.Object_Id{f.a, f.b}, PERSON)
	before := deck.history_len(&f.d)

	// Locking the group locks its objects in one step; a locked group does
	// not move, restack or delete.
	testing.expect(t, deck.set_locked(&f.d, f.s.id, []dagda.Object_Id{g}, true, PERSON).changed)
	testing.expect_value(t, deck.history_len(&f.d), before + 1)
	testing.expect(t, deck.object_locked(&f.d, f.a) && deck.object_locked(&f.d, f.b))
	testing.expect(t, deck.group_locked(f.s, g) && deck.object_locked(&f.d, g))
	_, rev := deck.object_revision(&f.d, g)
	testing.expect_value(t, deck.set_box_rect(&f.d, {g, rev}, {0, 0, 1_000_000, 1_000_000}, PERSON).err, deck.Error.Object_Locked)
	testing.expect_value(t, deck.group_restack(&f.d, f.s.id, g, .Front, PERSON).err, deck.Error.Object_Locked)
	testing.expect_value(t, deck.group_delete(&f.d, f.s.id, []dagda.Object_Id{g}, PERSON).err, deck.Error.Object_Locked)
	// One locked object locks the whole group's geometry.
	testing.expect(t, deck.set_locked(&f.d, f.s.id, []dagda.Object_Id{f.b}, false, PERSON).changed)
	testing.expect(t, !deck.group_locked(f.s, g) && deck.object_locked(&f.d, g))
	testing.expect_value(t, deck.set_box_rect(&f.d, {g, rev}, {0, 0, 1_000_000, 1_000_000}, PERSON).err, deck.Error.Object_Locked)
	testing.expect(t, deck.set_locked(&f.d, f.s.id, []dagda.Object_Id{g}, false, PERSON).changed)

	// Hiding the group hides its objects; the agent's single-object form
	// works on a group too.
	_, rev = deck.object_revision(&f.d, g)
	testing.expect(t, deck.set_object_hidden(&f.d, {g, rev}, true, AGENT).changed)
	testing.expect(t, deck.object_hidden(f.s, f.a) && deck.object_hidden(f.s, f.b))
	testing.expect(t, deck.object_hidden(f.s, g))
	testing.expect(t, !deck.layer_shown(f.s, f.a))
	testing.expect_value(t, deck.undo(&f.d, AGENT).err, deck.Error.None)
	testing.expect(t, !deck.object_hidden(f.s, g))

	// Deleting the group deletes its objects and the group together.
	count := deck.layer_count(f.s)
	before = deck.history_len(&f.d)
	testing.expect(t, deck.group_delete(&f.d, f.s.id, []dagda.Object_Id{g}, PERSON).changed)
	testing.expect_value(t, deck.history_len(&f.d), before + 1)
	testing.expect_value(t, deck.layer_count(f.s), count - 2)
	testing.expect(t, deck.group_by_id(f.s, g) == nil)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect(t, deck.is_group(f.s, g))
	testing.expect_value(t, deck.group_of(f.s, f.a), g)

	// Deleting one object leaves the group with the rest.
	testing.expect(t, deck.group_delete(&f.d, f.s.id, []dagda.Object_Id{f.a}, PERSON).changed)
	testing.expect(t, deck.is_group(f.s, g))
	leaves: [4]dagda.Object_Id
	testing.expect_value(t, deck.group_leaves(f.s, g, leaves[:]), 1)
}

@(test)
other_authors_edits_inside_a_group_survive :: proc(t: ^testing.T) {
	f: Cards
	make_cards(t, &f)
	defer deck.destroy(&f.d)
	g, _ := deck.group_objects(&f.d, f.s.id, []dagda.Object_Id{f.a, f.box}, PERSON)
	// The person moves the group while a peer edits the box's text.
	_, rev := deck.object_revision(&f.d, g)
	bounds := rect_of(&f, g)
	bounds.y += 100_000
	testing.expect_value(t, deck.set_box_rect(&f.d, {g, rev}, bounds, PERSON).err, deck.Error.None)
	_, brev := deck.object_revision(&f.d, f.box)
	testing.expect_value(t, deck.commit(&f.d, {f.box, brev}, "Caption", PEER).err, deck.Error.None)
	_, field := deck.field_by_id(&f.d, f.box)
	testing.expect_value(t, string(field.text), "Caption")
	testing.expect_value(t, field.rect.y, i32(4_100_000))
	// Each undoes their own: the person's move, then the peer's text.
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	_, field = deck.field_by_id(&f.d, f.box)
	testing.expect_value(t, string(field.text), "Caption")
	testing.expect_value(t, field.rect.y, i32(4_000_000))
	// The peer's ungroup does not join the person's undo, and the person's
	// grouping cannot be undone over it.
	testing.expect_value(t, deck.ungroup(&f.d, f.s.id, []dagda.Object_Id{g}, PEER).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, deck.undo(&f.d, PEER).err, deck.Error.None)
	testing.expect(t, deck.is_group(f.s, g))

	// A comment on an object inside the group stays on it through
	// grouping and ungrouping.
	who := deck.Comment_Person{id = "ann", name = "Ann"}
	c, cerr := deck.add_comment(&f.d, {kind = .Object, object = f.a}, "Check this card", who, 1, PERSON)
	testing.expect_value(t, cerr, deck.Error.None)
	testing.expect_value(t, deck.ungroup(&f.d, f.s.id, []dagda.Object_Id{g}, PERSON).err, deck.Error.None)
	found: [4]deck.Comment_Id
	testing.expect_value(t, deck.comments_on_object(&f.d, f.a, found[:]), 1)
	testing.expect_value(t, found[0], c)
	// Comments anchor to objects, not groups.
	_, gerr := deck.add_comment(&f.d, {kind = .Object, object = g}, "On the group", who, 2, PERSON)
	testing.expect(t, gerr != .None)
}


// order_of returns the ids' layer indexes, to check their order.
@(private = "file")
order_of :: proc(f: ^Cards, ids: ..dagda.Object_Id) -> (out: [8]int) {
	for id, i in ids { out[i] = deck.layer_index(f.s, id) }
	return
}

@(test)
moving_into_and_out_of_groups :: proc(t: ^testing.T) {
	f: Cards
	make_cards(t, &f)
	defer deck.destroy(&f.d)
	g, _ := deck.group_objects(&f.d, f.s.id, []dagda.Object_Id{f.a, f.b}, PERSON)

	// Into a group, in front of its objects: no restack, one undo step.
	before := deck.history_len(&f.d)
	res := deck.group_move(&f.d, f.s.id, f.c, g, 2, PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, res.changed)
	testing.expect_value(t, deck.history_len(&f.d), before + 1)
	testing.expect_value(t, deck.group_of(f.s, f.c), g)
	o := order_of(&f, f.a, f.b, f.c, f.box)
	testing.expect(t, o[0] < o[1] && o[1] < o[2] && o[2] < o[3], "order kept")

	// Into a group, behind its objects: the box goes back to the group's place.
	testing.expect(t, deck.group_move(&f.d, f.s.id, f.box, g, 0, PERSON).changed)
	testing.expect_value(t, deck.group_of(f.s, f.box), g)
	o = order_of(&f, f.box, f.a, f.b, f.c)
	testing.expect(t, o[0] < o[1] && o[1] < o[2] && o[2] < o[3], "box behind the group's other objects")
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.group_of(f.s, f.box), dagda.Object_Id(0))
	o = order_of(&f, f.a, f.b, f.c, f.box)
	testing.expect(t, o[2] < o[3], "undo put the box back in front")
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.group_of(f.s, f.box), g)

	// Between a group's children: between a and b.
	testing.expect(t, deck.group_move(&f.d, f.s.id, f.box, g, 1, PERSON).changed)
	o = order_of(&f, f.a, f.box, f.b)
	testing.expect(t, o[0] < o[1] && o[1] < o[2], "box between a and b")

	// Out to the slide, in front of everything.
	kids: [16]dagda.Object_Id
	n := deck.group_children(f.s, 0, kids[:])
	testing.expect(t, deck.group_move(&f.d, f.s.id, f.box, 0, n, PERSON).changed)
	testing.expect_value(t, deck.group_of(f.s, f.box), dagda.Object_Id(0))
	testing.expect_value(t, deck.layer_index(f.s, f.box), deck.layer_count(f.s) - 1)

	// A group moves with its objects, into another group, but never into itself.
	inner, _ := deck.group_objects(&f.d, f.s.id, []dagda.Object_Id{f.a, f.b}, PERSON)
	testing.expect_value(t, deck.group_of(f.s, inner), g)
	testing.expect_value(t, deck.group_move(&f.d, f.s.id, g, inner, 0, PERSON).err, deck.Error.Invalid_Position)
	testing.expect_value(t, deck.group_move(&f.d, f.s.id, g, g, 0, PERSON).err, deck.Error.Invalid_Position)
	testing.expect(t, deck.group_move(&f.d, f.s.id, inner, 0, 0, PERSON).changed)
	testing.expect_value(t, deck.group_of(f.s, inner), dagda.Object_Id(0))
	testing.expect_value(t, deck.group_of(f.s, f.a), inner)
	o = order_of(&f, f.a, f.b)
	testing.expect(t, o[0] == 0 || o[1] == o[0] + 1, "a group's objects move together")
	testing.expect_value(t, deck.layer_index(f.s, f.a), 0)

	// A group the move leaves empty goes; undo brings it back.
	testing.expect(t, deck.group_move(&f.d, f.s.id, f.c, 0, 0, PERSON).changed)
	testing.expect(t, deck.group_by_id(f.s, g) == nil, "the emptied group is gone")
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect(t, deck.is_group(f.s, g))
	testing.expect_value(t, deck.group_of(f.s, f.c), g)
}

@(test)
moving_respects_locks :: proc(t: ^testing.T) {
	f: Cards
	make_cards(t, &f)
	defer deck.destroy(&f.d)
	g, _ := deck.group_objects(&f.d, f.s.id, []dagda.Object_Id{f.a, f.b}, PERSON)
	testing.expect(t, deck.set_locked(&f.d, f.s.id, []dagda.Object_Id{f.c}, true, PERSON).changed)
	before := deck.history_len(&f.d)
	// A locked object does not move.
	testing.expect_value(t, deck.group_move(&f.d, f.s.id, f.c, g, 2, PERSON).err, deck.Error.Object_Locked)
	// Nor does one whose move would shift a locked object in the stacking order.
	testing.expect_value(t, deck.group_move(&f.d, f.s.id, f.box, g, 0, PERSON).err, deck.Error.Object_Locked)
	// A group with a locked object does not move.
	testing.expect(t, deck.set_locked(&f.d, f.s.id, []dagda.Object_Id{f.c}, false, PERSON).changed)
	testing.expect(t, deck.set_locked(&f.d, f.s.id, []dagda.Object_Id{f.a}, true, PERSON).changed)
	before = deck.history_len(&f.d)
	kids: [16]dagda.Object_Id
	n := deck.group_children(f.s, 0, kids[:])
	testing.expect_value(t, deck.group_move(&f.d, f.s.id, g, 0, n, PERSON).err, deck.Error.Object_Locked)
	// An unlocked object may join a group whose objects are locked, where
	// nothing locked shifts.
	testing.expect(t, deck.group_move(&f.d, f.s.id, f.c, g, 2, PERSON).changed)
	testing.expect_value(t, deck.history_len(&f.d), before + 1)
	// apply false only checks.
	testing.expect_value(t, deck.group_move(&f.d, f.s.id, f.box, g, 3, PERSON, apply = false).err, deck.Error.None)
	testing.expect_value(t, deck.group_of(f.s, f.box), dagda.Object_Id(0))
}
