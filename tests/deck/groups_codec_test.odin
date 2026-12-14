package deck_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"

@(test)
groups_round_trip_through_the_file :: proc(t: ^testing.T) {
	f: Cards
	make_cards(t, &f)
	defer deck.destroy(&f.d)
	inner, _ := deck.group_objects(&f.d, f.s.id, []dagda.Object_Id{f.a, f.b}, PERSON, "Pair")
	outer, _ := deck.group_objects(&f.d, f.s.id, []dagda.Object_Id{inner, f.c}, PERSON, "Three cards")
	data, err := deck.save(&f.d)
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(data)

	back: deck.Deck
	testing.expect_value(t, deck.load(&back, data), deck.Codec_Error.None)
	defer deck.destroy(&back)
	s := deck.slide_by_id(&back, back.order[0])
	testing.expect(t, deck.is_group(s, outer) && deck.is_group(s, inner))
	testing.expect_value(t, deck.group_name(s, outer), "Three cards")
	testing.expect_value(t, deck.group_name(s, inner), "Pair")
	testing.expect_value(t, deck.group_of(s, inner), outer)
	testing.expect_value(t, deck.group_of(s, f.a), inner)
	testing.expect_value(t, deck.group_of(s, f.c), outer)
	testing.expect_value(t, deck.group_of(s, f.box), dagda.Object_Id(0))
	for i in 0 ..< deck.layer_count(f.s) { testing.expect_value(t, deck.layer_id(s, i), deck.layer_id(f.s, i)) }
	// Saving again is byte for byte the same.
	again, err2 := deck.save(&back)
	testing.expect_value(t, err2, deck.Codec_Error.None)
	defer delete(again)
	testing.expect_value(t, string(again), string(data))
	// New objects never take a group's ID.
	id, _ := deck.insert_text_box(&back, s.id, {0, 0, 1_000_000, 1_000_000}, PERSON)
	testing.expect(t, id != outer && id != inner)

	// A deck without groups writes exactly what it wrote before groups.
	plain: Cards
	make_cards(t, &plain)
	defer deck.destroy(&plain.d)
	g, _ := deck.group_objects(&plain.d, plain.s.id, []dagda.Object_Id{plain.a, plain.b}, PERSON)
	with, _ := deck.save(&plain.d)
	defer delete(with)
	testing.expect_value(t, deck.ungroup(&plain.d, plain.s.id, []dagda.Object_Id{g}, PERSON).err, deck.Error.None)
	without, _ := deck.save(&plain.d)
	defer delete(without)
	testing.expect(t, len(with) > len(without))
	testing.expect_value(t, deck.undo(&plain.d, PERSON).err, deck.Error.None) // regroup
	testing.expect_value(t, deck.undo(&plain.d, PERSON).err, deck.Error.None) // ungroup the first
	never, _ := deck.save(&plain.d)
	defer delete(never)
	testing.expect_value(t, string(never), string(without))
}

@(private = "file")
put64 :: proc(out: ^[dynamic]u8, v: u64) { for k in 0 ..< 8 { append(out, u8(v >> (8 * uint(k)))) } }

@(test)
groups_left_stale_by_an_older_reader_load_leniently :: proc(t: ^testing.T) {
	f: Cards
	make_cards(t, &f)
	defer deck.destroy(&f.d)
	// An older reader keeps the SLIDE_GROUPS sub-tag verbatim while it
	// deletes objects: a and b are gone, but the payload still names them.
	_, ra := deck.object_revision(&f.d, f.a)
	testing.expect_value(t, deck.delete_shape(&f.d, {f.a, ra}, PERSON).err, deck.Error.None)
	_, rb := deck.object_revision(&f.d, f.b)
	testing.expect_value(t, deck.delete_shape(&f.d, {f.b, rb}, PERSON).err, deck.Error.None)
	OUTER :: u64(1) << 50
	INNER :: OUTER + 1
	payload: [dynamic]u8
	defer delete(payload)
	append(&payload, 3, 0) // three groups
	// Outer, on the slide, holding c.
	put64(&payload, OUTER); put64(&payload, 0)
	append(&payload, 5, 'O', 'u', 't', 'e', 'r', 1, 0)
	put64(&payload, u64(f.c))
	// Inner, in Outer, holding the deleted a and b: dropped.
	put64(&payload, INNER); put64(&payload, OUTER)
	append(&payload, 0, 2, 0)
	put64(&payload, u64(f.a)); put64(&payload, u64(f.b))
	// A group whose ID the slide now uses: dropped, the box goes to the slide.
	put64(&payload, u64(f.s.id)); put64(&payload, 0)
	append(&payload, 0, 1, 0)
	put64(&payload, u64(f.box))
	ext: [dynamic]u8
	defer delete(ext)
	append(&ext, deck.EXT_SUBTAG_SLIDE_GROUPS, u8(len(payload)), u8(len(payload) >> 8))
	append(&ext, ..payload[:])
	f.s.unknown_ext = ext[:]
	data, err := deck.save(&f.d)
	f.s.unknown_ext = nil
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(data)

	back: deck.Deck
	testing.expect_value(t, deck.load(&back, data), deck.Codec_Error.None)
	defer deck.destroy(&back)
	s := deck.slide_by_id(&back, back.order[0])
	testing.expect_value(t, len(s.unknown_ext), 0)
	testing.expect(t, deck.is_group(s, dagda.Object_Id(OUTER)))
	testing.expect_value(t, deck.group_name(s, dagda.Object_Id(OUTER)), "Outer")
	testing.expect(t, deck.group_by_id(s, dagda.Object_Id(INNER)) == nil)
	testing.expect_value(t, deck.group_of(s, f.c), dagda.Object_Id(OUTER))
	testing.expect_value(t, deck.group_of(s, f.box), dagda.Object_Id(0))
	testing.expect_value(t, len(s.groups), 1)

	// A payload whose parent comes after its child is refused as corrupt,
	// and so are a zero ID and trailing bytes.
	bad: [dynamic]u8
	defer delete(bad)
	append(&bad, 1, 0)
	put64(&bad, INNER); put64(&bad, OUTER)
	append(&bad, 0, 0, 0)
	testing.expect_value(t, deck.validate_slide_groups(bad[:]), deck.Codec_Error.Corrupt)
	clear(&bad)
	append(&bad, 1, 0)
	put64(&bad, 0); put64(&bad, 0)
	append(&bad, 0, 0, 0)
	testing.expect_value(t, deck.validate_slide_groups(bad[:]), deck.Codec_Error.Invalid_Id)
	append(&bad, 7)
	bad[2] = 1
	testing.expect_value(t, deck.validate_slide_groups(bad[:]), deck.Codec_Error.Corrupt)

	// A file from before groups loads with none.
	plain: deck.Deck
	testing.expect_value(t, deck.init(&plain, {"A", "B"}), deck.Error.None)
	defer deck.destroy(&plain)
	old, _ := deck.save(&plain)
	defer delete(old)
	loaded: deck.Deck
	testing.expect_value(t, deck.load(&loaded, old), deck.Codec_Error.None)
	defer deck.destroy(&loaded)
	for id in loaded.order[:loaded.count] {
		testing.expect_value(t, len(deck.slide_by_id(&loaded, id).groups), 0)
	}
}

@(test)
duplicating_and_copying_keep_groups_with_new_ids :: proc(t: ^testing.T) {
	f: Cards
	make_cards(t, &f)
	defer deck.destroy(&f.d)
	inner, _ := deck.group_objects(&f.d, f.s.id, []dagda.Object_Id{f.a, f.b}, PERSON, "Pair")
	outer, _ := deck.group_objects(&f.d, f.s.id, []dagda.Object_Id{inner, f.c}, PERSON, "Cards")

	// Duplicate Slide.
	snap, err := deck.duplicate_slide(&f.d, f.s.id, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	f.s = deck.slide_by_id(&f.d, f.d.order[0])
	copy_slide := deck.slide_by_id(&f.d, snap.slide)
	copy_outer := deck.find_named(copy_slide, "Cards")
	copy_inner := deck.find_named(copy_slide, "Pair")
	testing.expect(t, copy_outer != 0 && copy_outer != outer && copy_inner != inner)
	testing.expect_value(t, deck.group_of(copy_slide, copy_inner), copy_outer)
	leaves: [8]dagda.Object_Id
	testing.expect_value(t, deck.group_leaves(copy_slide, copy_outer, leaves[:]), 3)
	for leaf in leaves[:3] { testing.expect(t, leaf != f.a && leaf != f.b && leaf != f.c) }

	// Copy the outer group and paste it on the second slide: one step.
	data, cerr := deck.copy_objects(&f.d, f.s.id, []dagda.Object_Id{outer})
	testing.expect_value(t, cerr, deck.Codec_Error.None)
	defer delete(data)
	dest := deck.slide_by_id(&f.d, f.d.order[2])
	before := deck.history_len(&f.d)
	inserted: [deck.MAX_LAYERS]dagda.Object_Id
	n, perr := deck.paste_objects(&f.d, dest.id, data, PERSON, inserted[:])
	testing.expect_value(t, perr, deck.Error.None)
	testing.expect_value(t, n, 3)
	testing.expect_value(t, deck.history_len(&f.d), before + 1)
	pasted := deck.outermost_group(dest, inserted[0])
	testing.expect(t, pasted != 0 && pasted != outer && deck.is_group(dest, pasted))
	testing.expect_value(t, deck.group_name(dest, pasted), "Cards")
	testing.expect_value(t, deck.outermost_group(dest, inserted[2]), pasted)
	testing.expect_value(t, deck.group_name(dest, deck.group_of(dest, inserted[0])), "Pair")
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect(t, !deck.is_group(dest, pasted))

	// Copying one object out of a group copies no group.
	one, _ := deck.copy_objects(&f.d, f.s.id, []dagda.Object_Id{f.a})
	defer delete(one)
	n, perr = deck.paste_objects(&f.d, dest.id, one, PERSON, inserted[:])
	testing.expect_value(t, perr, deck.Error.None)
	testing.expect_value(t, deck.group_of(dest, inserted[0]), dagda.Object_Id(0))

	// Copy and paste the whole slide.
	whole, werr := deck.copy_slide(&f.d, f.s.id)
	testing.expect_value(t, werr, deck.Codec_Error.None)
	defer delete(whole)
	pasted_slide, pserr := deck.paste_slide(&f.d, f.s.id, whole, PERSON)
	testing.expect_value(t, pserr, deck.Error.None)
	ps := deck.slide_by_id(&f.d, pasted_slide.slide)
	pg := deck.find_named(ps, "Cards")
	testing.expect(t, pg != 0 && pg != outer && pg != copy_outer)
	testing.expect_value(t, deck.group_leaves(ps, pg, leaves[:]), 3)
}
