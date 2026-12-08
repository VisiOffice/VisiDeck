package deck_test

import "core:mem"
import "core:testing"
import "dagda:dagda"
import scenario "../codec_scenario"
import deck "../../deck"
import add_scenario "../add_slide_scenario"
import six_scenario "../six_slide_scenario"

// --- The acceptance run, also run as js_wasm32 by scripts/test.sh ---

@(test)
test_add_slide_acceptance :: proc(t: ^testing.T) {
	testing.expect_value(t, add_scenario.run(), add_scenario.Outcome.Passed)
}

// Two slides, four added, six titles and bodies, the last slide moved to
// second place, saved to the stated bytes and loaded again.
@(test)
test_six_slide_acceptance :: proc(t: ^testing.T) {
	testing.expect_value(t, six_scenario.run(), six_scenario.Outcome.Passed)
}

// Shape is everything about a deck's slides: how many, their order, and
// each one's IDs, revision and text, with where that text is stored.
Shape :: struct {
	count:     int,
	order:     [deck.MAX_SLIDES]deck.Slide_Id,
	titles:    [deck.MAX_SLIDES]dagda.Object_Id,
	revisions: [deck.MAX_SLIDES]dagda.Revision,
	texts:     [deck.MAX_SLIDES]string,
	storage:   [deck.MAX_SLIDES]rawptr,
	revision:  dagda.Revision,
	history:   int,
}

shape_of :: proc(d: ^deck.Deck) -> (s: Shape) {
	s.order, s.count = deck.slide_order(d)
	for slide, i in s.order[:s.count] {
		title, _ := deck.find_title(d, slide, deck.ROLE_TITLE)
		s.titles[i] = title.object.id
		s.revisions[i] = title.revision
		s.texts[i] = title.text
		s.storage[i] = raw_data(title.text)
	}
	s.revision = d.revision
	s.history = deck.history_len(d)
	return
}

@(test)
test_add_slide_appends_and_leaves_the_rest_alone :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	edit(t, &f.d, f.first, "Edited first", PERSON)
	// A proposal for the second title, and a look at the first, from
	// before the add.
	pending := target_at(t, &f.d, f.second)
	held, _ := deck.snapshot(&f.d, f.first)
	before := shape_of(&f.d)
	events := f.events.count

	added, err := deck.add_slide(&f.d, "Third — café", PEER)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, deck.slide_count(&f.d), 3)
	testing.expect_value(t, added.text, "Third — café")
	testing.expect_value(t, added.object.role, deck.ROLE_TITLE)
	// init gave out 1 to 4; the new slide and title get the next two.
	testing.expect_value(t, added.slide, deck.Slide_Id(5))
	testing.expect_value(t, added.object.id, dagda.Object_Id(6))

	// One structural event, one deck revision, one undo entry.
	after := shape_of(&f.d)
	testing.expect_value(t, f.events.count, events + 1)
	seen := &f.events.seen[events]
	testing.expect_value(t, seen.kind, deck.Change_Kind.Add_Slide)
	testing.expect_value(t, seen.actor, PEER)
	testing.expect_value(t, seen.slide, added.slide)
	testing.expect_value(t, seen.object, added.object.id)
	testing.expect_value(t, seen_text(seen), "Third — café")
	testing.expect_value(t, seen.deck_revision, before.revision + 1)
	testing.expect_value(t, after.revision, before.revision + 1)
	testing.expect_value(t, after.history, before.history+1)
	// The new title starts at the new deck revision.
	testing.expect_value(t, added.revision, after.revision)

	// It is last, and everything that was there is exactly as it was,
	// down to where its text is stored.
	testing.expect_value(t, after.order[2], added.slide)
	for i in 0 ..< 2 {
		testing.expect_value(t, after.order[i], before.order[i])
		testing.expect_value(t, after.titles[i], before.titles[i])
		testing.expect_value(t, after.revisions[i], before.revisions[i])
		testing.expect_value(t, after.texts[i], before.texts[i])
		testing.expect_value(t, after.storage[i], before.storage[i])
	}
	testing.expect_value(t, held.text, "Edited first")

	// The proposal from before the add lands, and the new title can be
	// found by slide, re-read by ID and renamed.
	res := deck.commit(&f.d, pending, "Second, renamed late", PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, res.changed)
	found, find_err := deck.find_title(&f.d, added.slide, deck.ROLE_TITLE)
	testing.expect_value(t, find_err, deck.Error.None)
	testing.expect_value(t, found.object.id, added.object.id)
	edit(t, &f.d, added.object.id, "Third, renamed", PERSON)
	testing.expect_value(t, text_of(t, &f.d, added.object.id), "Third, renamed")
	testing.expect_value(t, revision_of(t, &f.d, added.object.id), added.revision + 1)
}

@(test)
test_add_slide_stops_at_the_limit :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	third, third_err := deck.add_slide(&f.d, "Three", PERSON)
	fourth, fourth_err := deck.add_slide(&f.d, "Four", PERSON)
	testing.expect_value(t, third_err, deck.Error.None)
	testing.expect_value(t, fourth_err, deck.Error.None)
	testing.expect_value(t, fourth.slide, deck.Slide_Id(7))
	testing.expect_value(t, fourth.object.id, dagda.Object_Id(8))
	// Every slide up to the limit is added the same way, with the next
	// two IDs from the bottom.
	last := fourth
	for deck.slide_count(&f.d) < deck.MAX_SLIDES {
		n := deck.slide_count(&f.d)
		added, err := deck.add_slide(&f.d, "More", PERSON)
		testing.expect_value(t, err, deck.Error.None)
		testing.expect_value(t, added.slide, deck.Slide_Id(2 * n + 1))
		testing.expect_value(t, added.object.id, dagda.Object_Id(2 * n + 2))
		last = added
	}
	testing.expect_value(t, deck.slide_count(&f.d), deck.MAX_SLIDES)

	before := shape_of(&f.d)
	events := f.events.count
	_, err := deck.add_slide(&f.d, "One too many", PERSON)
	testing.expect_value(t, err, deck.Error.Deck_Full)
	testing.expect(t, shape_of(&f.d) == before)
	testing.expect_value(t, f.events.count, events)

	// The new slides take part in reordering like any other.
	testing.expect_value(t, deck.move_slide(&f.d, last.slide, 0, PERSON), deck.Error.None)
	testing.expect_value(t, deck.move_slide(&f.d, third.slide, deck.MAX_SLIDES, PERSON), deck.Error.Invalid_Position)
	order, count := deck.slide_order(&f.d)
	testing.expect_value(t, count, deck.MAX_SLIDES)
	testing.expect_value(t, order[0], last.slide)
	testing.expect_value(t, order[1], f.slides[0])
	testing.expect_value(t, order[2], f.slides[1])
	testing.expect_value(t, order[3], third.slide)
	testing.expect_value(t, order[4], fourth.slide)

	// A deck that was never opened has room for nothing.
	closed: deck.Deck
	_, closed_err := deck.add_slide(&closed, "Nowhere", PERSON)
	testing.expect_value(t, closed_err, deck.Error.Deck_Full)
	testing.expect_value(t, deck.slide_count(&closed), 0)
}

@(test)
test_add_slide_and_undo :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	edit(t, &f.d, f.first, "Edited before the add", PERSON)
	added, _ := deck.add_slide(&f.d, "Added", PERSON)
	testing.expect_value(t, deck.history_len(&f.d), 2)
	id := added.slide
	before := deck.slide_by_id(&f.d,id)^
	edit(t, &f.d, f.second, "Independent edit", PEER)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.slide_count(&f.d), 2)
	testing.expect(t, deck.slide_by_id(&f.d,id) == nil)
	testing.expect_value(t, text_of(t,&f.d,f.first), "Edited before the add")
	testing.expect_value(t, deck.redo(&f.d, PERSON).restored_slide, id)
	after := deck.slide_by_id(&f.d,id)
	testing.expect_value(t, deck.title_field(after).info.id, deck.title_field(before).info.id)
	testing.expect_value(t, deck.body_field(after).info.id, deck.body_field(before).info.id)
	testing.expect_value(t, after.notes.info.id, before.notes.info.id)
	edit(t,&f.d,deck.body_field(after).info.id,"Peer contribution",PEER)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, deck.undo(&f.d, PEER).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	edit(t,&f.d,f.first,"New author edit",PERSON)
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.Nothing_To_Redo)
	testing.expect_value(t, text_of(t,&f.d,f.second), "Independent edit")
	next, err := deck.add_slide(&f.d, "Added", PERSON)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect(t, next.slide != id)
	testing.expect(t, next.object.id != deck.title_field(before).info.id)
	testing.expect_value(t, deck.redo(&f.d, PEER).err, deck.Error.Redo_Conflict)
	testing.expect_value(t, text_of(t,&f.d,next.object.id), "Added")
}

@(test)
test_add_slide_failures_change_nothing :: proc(t: ^testing.T) {
	state := Fail_State{backing = context.allocator, allowed = -1}
	allocator := mem.Allocator{procedure = fail_allocator_proc, data = &state}
	d: deck.Deck
	events: Recorder
	testing.expect_value(t, deck.init(&d, {FIRST, SECOND}, allocator), deck.Error.None)
	defer deck.destroy(&d)
	deck.add_observer(&d, record, &events)
	before := shape_of(&d)

	_, text_err := deck.add_slide(&d, "\xff\xfe", PERSON)
	testing.expect_value(t, text_err, deck.Error.Invalid_Text)
	state.failing = true
	_, alloc_err := deck.add_slide(&d, "No room for this", PERSON)
	state.failing = false
	testing.expect_value(t, alloc_err, deck.Error.Alloc_Failed)
	testing.expect(t, shape_of(&d) == before)
	testing.expect_value(t, deck.slide_count(&d), 2)
	testing.expect_value(t, events.count, 0)

	// It works once memory is back, with the IDs the failures did not use up.
	added, err := deck.add_slide(&d, "Now there is room", PERSON)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, added.slide, deck.Slide_Id(5))
}

// ids_after_adding loads a two-slide document with the given IDs, adds
// two slides, and returns the four IDs they were given.
ids_after_adding :: proc(t: ^testing.T, slides: [2]Doc_Slide) -> [4]u64 {
	slides := slides
	doc := build_doc(slides[:])
	defer delete(doc)
	d: deck.Deck
	testing.expect_value(t, deck.load(&d, doc), deck.Codec_Error.None)
	defer deck.destroy(&d)
	a, a_err := deck.add_slide(&d, "A", PERSON)
	b, b_err := deck.add_slide(&d, "B", PERSON)
	testing.expect_value(t, a_err, deck.Error.None)
	testing.expect_value(t, b_err, deck.Error.None)
	given := [4]u64{u64(a.slide), u64(a.object.id), u64(b.slide), u64(b.object.id)}
	// All eight IDs are different and none is zero.
	all := [8]u64{slides[0].slide, slides[0].title, slides[1].slide, slides[1].title, given[0], given[1], given[2], given[3]}
	for id, i in all {
		testing.expect(t, id != 0)
		for j in 0 ..< i {
			testing.expectf(t, all[j] != id, "ID %d was given out twice", id)
		}
	}
	// The loaded slides kept theirs.
	order, _ := deck.slide_order(&d)
	testing.expect_value(t, u64(order[0]), slides[0].slide)
	testing.expect_value(t, u64(order[1]), slides[1].slide)
	return given
}

@(test)
test_add_slide_ids_in_imported_decks :: proc(t: ^testing.T) {
	MAX :: max(u64)
	// Gaps below the highest ID are left alone: new IDs go above it.
	testing.expect_value(t, ids_after_adding(t, {{10, 20, "x"}, {30, 40, "y"}}), [4]u64{41, 42, 43, 44})
	// The highest ID is the largest there is: fill the lowest gaps.
	testing.expect_value(t, ids_after_adding(t, {{MAX, 1, "x"}, {2, 5, "y"}}), [4]u64{3, 4, 6, 7})
	testing.expect_value(t, ids_after_adding(t, {{7, MAX, "x"}, {MAX - 1, 9, "y"}}), [4]u64{1, 2, 3, 4})
	// One ID is left above the highest, which is not enough for a slide
	// and its title.
	testing.expect_value(t, ids_after_adding(t, {{MAX - 1, 1, "x"}, {3, 4, "y"}}), [4]u64{2, 5, 6, 7})
	// Two are left above, but that is where the bodies of the two loaded
	// slides are: fill the gaps.
	testing.expect_value(t, ids_after_adding(t, {{MAX - 2, 1, "x"}, {2, 3, "y"}}), [4]u64{4, 5, 6, 7})
}

// A title ID from a document that was open earlier can come round
// again for a new slide. A target left over from that document must not
// land on it.
@(test)
test_add_slide_title_is_stale_for_an_older_document :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	first_added, _ := deck.add_slide(&f.d, "Old third", PERSON)
	edit(t, &f.d, first_added.object.id, "Old third, renamed", PERSON)
	leftover := target_at(t, &f.d, first_added.object.id)

	two := build_doc({{1, 2, "New first"}, {3, 4, "New second"}})
	defer delete(two)
	testing.expect_value(t, deck.load(&f.d, two), deck.Codec_Error.None)
	again, _ := deck.add_slide(&f.d, "New third", PERSON)
	testing.expect_value(t, again.object.id, first_added.object.id)
	res := deck.commit(&f.d, leftover, "Lands on the wrong document", PERSON)
	testing.expect_value(t, res.err, deck.Error.Stale_Revision)
	testing.expect_value(t, text_of(t, &f.d, again.object.id), "New third")
}

// --- Three and four slides in a version 1 document ---
//
// Slide MAX holds the highest ID there is, so the bodies the load adds
// start one below it.

@(test)
test_three_and_four_slides_round_trip :: proc(t: ^testing.T) {
	MAX :: max(u64)
	three := build_doc({{9, 8, "Neuf"}, {MAX, 1, "Résumé — café"}, {2, 7, ""}})
	four := build_doc({{9, 8, "Neuf"}, {MAX, 1, "Résumé — café"}, {2, 7, ""}, {100, 3, "Last"}})
	three_v2 := build_doc_v2({{9, 8, "Neuf", MAX - 1, ""}, {MAX, 1, "Résumé — café", MAX - 2, ""}, {2, 7, "", MAX - 3, ""}})
	four_v2 := build_doc_v2({{9, 8, "Neuf", MAX - 1, ""}, {MAX, 1, "Résumé — café", MAX - 2, ""}, {2, 7, "", MAX - 3, ""}, {100, 3, "Last", MAX - 4, ""}})
	defer delete(three)
	defer delete(four)
	defer delete(three_v2)
	defer delete(four_v2)
	for doc, n in ([2][]u8{three, four}) {
		order_of_notes := [4]int{0,1,2,3}
		want := scenario.default_v10(n == 0 ? three_v2 : four_v2, order_of_notes[:3+n])
		defer delete(want)
		d: deck.Deck
		testing.expect_value(t, deck.load(&d, doc), deck.Codec_Error.None)
		testing.expect_value(t, deck.slide_count(&d), 3 + n)
		order, _ := deck.slide_order(&d)
		testing.expect_value(t, order[1], deck.Slide_Id(MAX))
		testing.expect_value(t, text_of(t, &d, 1), "Résumé — café")
		size, size_err := deck.saved_size(&d)
		testing.expect_value(t, size_err, deck.Codec_Error.None)
		testing.expect_value(t, size, len(want))
		saved, save_err := deck.save(&d)
		testing.expect_value(t, save_err, deck.Codec_Error.None)
		testing.expect_value(t, string(saved), string(want))
		// The v3 upgrade reopens and saves byte for byte.
		again: deck.Deck
		testing.expect_value(t, deck.load(&again, saved), deck.Codec_Error.None)
		resaved, _ := deck.save(&again)
		testing.expect_value(t, string(resaved), string(want))
		delete(resaved)
		deck.destroy(&again)
		delete(saved)
		deck.destroy(&d)
	}

	// The same sizes from lengths alone, and the range of counts.
	Size :: struct {
		size: int,
		err:  deck.Codec_Error,
	}
	size_of_slides :: proc(lengths: []int) -> Size {
		size, err := deck.document_size(lengths)
		return {size, err}
	}
	base_overhead := deck.FORMAT_HEADER_SIZE + deck.v10_default_mstr_section_size() + 8 + deck.FORMAT_CHECKSUM_SIZE
	testing.expect_value(t, size_of_slides({4, 18, 0}), Size{base_overhead + 3 * deck.FORMAT_V10_SLIDE_FIXED_SIZE + 4 + 18, .None})
	testing.expect_value(t, size_of_slides({4, 18, 0, 4}), Size{base_overhead + 4 * deck.FORMAT_V10_SLIDE_FIXED_SIZE + 4 + 18 + 4, .None})
	testing.expect_value(t, size_of_slides(nil), Size{0, .Unsupported_Slide_Count})
	too_many: [deck.MAX_SLIDES + 1]int
	testing.expect_value(t, size_of_slides(too_many[:]), Size{0, .Unsupported_Slide_Count})
	full: [deck.MAX_SLIDES]int
	testing.expect_value(t, size_of_slides(full[:]), Size{base_overhead + deck.MAX_SLIDES * deck.FORMAT_V10_SLIDE_FIXED_SIZE, .None})
}

@(test)
test_loading_changes_the_slide_count_both_ways :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	four := build_doc({{1, 2, "A"}, {3, 4, "B"}, {5, 6, "C"}, {7, 8, "D"}})
	two := build_doc({{20, 21, "Only"}, {22, 23, "Two"}})
	defer delete(four)
	defer delete(two)

	testing.expect_value(t, deck.load(&f.d, four), deck.Codec_Error.None)
	testing.expect_value(t, deck.slide_count(&f.d), 4)
	testing.expect_value(t, text_of(t, &f.d, 8), "D")
	fifth, room := deck.add_slide(&f.d, "E", PERSON)
	testing.expect_value(t, room, deck.Error.None)
	testing.expect_value(t, fifth.slide, deck.Slide_Id(9))

	testing.expect_value(t, deck.load(&f.d, two), deck.Codec_Error.None)
	testing.expect_value(t, deck.slide_count(&f.d), 2)
	_, gone := deck.snapshot(&f.d, 8)
	testing.expect_value(t, gone, deck.Error.Unknown_Object)
	_, gone_slide := deck.find_title(&f.d, 7, deck.ROLE_TITLE)
	testing.expect_value(t, gone_slide, deck.Error.Unknown_Slide)
	// There is room again, and the IDs follow the loaded document's.
	added, err := deck.add_slide(&f.d, "Three", PERSON)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, added.slide, deck.Slide_Id(24))
}

@(test)
test_bad_documents_leave_a_grown_deck_alone :: proc(t: ^testing.T) {
	state := Fail_State{backing = context.allocator, allowed = -1}
	allocator := mem.Allocator{procedure = fail_allocator_proc, data = &state}
	d: deck.Deck
	events: Recorder
	testing.expect_value(t, deck.init(&d, {FIRST, SECOND}, allocator), deck.Error.None)
	defer deck.destroy(&d)
	deck.add_slide(&d, "Third", PERSON)
	added, _ := deck.add_slide(&d, "Fourth", PERSON)
	edit(t, &d, added.object.id, "Fourth, edited", PERSON)
	deck.add_observer(&d, record, &events)
	before := shape_of(&d)

	good := build_doc({{1, 2, "A"}, {3, 4, "B"}, {5, 6, "C"}, {7, 8, "D"}})
	defer delete(good)
	refused :: proc(t: ^testing.T, d: ^deck.Deck, before: Shape, doc: []u8, want: deck.Codec_Error, loc := #caller_location) {
		testing.expect_value(t, deck.load(d, doc), want, loc = loc)
		testing.expect(t, shape_of(d) == before, "a rejected load changed the open deck", loc = loc)
	}
	// Cut anywhere, it is refused.
	for cut in 0 ..< len(good) {
		err := deck.load(&d, good[:cut])
		testing.expect(t, err == .Truncated || err == .Not_A_Deck)
		testing.expect(t, shape_of(&d) == before)
	}
	duplicate := build_doc({{1, 2, "A"}, {3, 4, "B"}, {5, 6, "C"}, {7, 2, "D"}})
	defer delete(duplicate)
	refused(t, &d, before, duplicate, .Duplicate_Id)
	zero := build_doc({{1, 2, "A"}, {3, 4, "B"}, {0, 6, "C"}})
	defer delete(zero)
	refused(t, &d, before, zero, .Invalid_Id)
	bad_text := build_doc({{1, 2, "A"}, {3, 4, "B"}, {5, 6, "C"}, {7, 8, "\xff"}})
	defer delete(bad_text)
	refused(t, &d, before, bad_text, .Invalid_Text)
	too_many := one_too_many()
	defer delete(too_many)
	refused(t, &d, before, too_many, .Unsupported_Slide_Count)
	damaged := build_doc({{1, 2, "A"}, {3, 4, "B"}, {5, 6, "C"}, {7, 8, "D"}})
	defer delete(damaged)
	damaged[len(damaged) - 5] ~= 0x20
	refused(t, &d, before, damaged, .Corrupt)

	// Memory runs out at each of the four titles in turn.
	for allowed in 0 ..< 4 {
		state.allowed = allowed
		refused(t, &d, before, good, .Alloc_Failed)
	}
	state.allowed = -1
	testing.expect_value(t, events.count, 0)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
}

// upcoming_title_ids says in advance which title IDs the adds will give
// out, from two slides to a full deck, in decks with ordinary IDs and in decks
// that hold the highest IDs there are.
@(test)
test_upcoming_title_ids_are_the_ones_given_out :: proc(t: ^testing.T) {
	MAX :: max(u64)
	documents := [][2]Doc_Slide {
		{{1, 2, "x"}, {3, 4, "y"}},
		{{10, 20, "x"}, {30, 40, "y"}},
		{{MAX, 1, "x"}, {2, 5, "y"}},
		{{MAX - 1, 1, "x"}, {3, 4, "y"}},
		{{MAX - 2, 1, "x"}, {2, 3, "y"}},
		{{7, MAX, "x"}, {MAX - 1, 9, "y"}},
	}
	for slides in documents {
		slides := slides
		doc := build_doc(slides[:])
		defer delete(doc)
		d: deck.Deck
		testing.expect_value(t, deck.load(&d, doc), deck.Codec_Error.None)
		defer deck.destroy(&d)

		before := shape_of(&d)
		foreseen, count := deck.upcoming_title_ids(&d)
		testing.expect_value(t, count, deck.MAX_SLIDES - 2)
		testing.expect(t, shape_of(&d) == before, "asking changed the deck")

		for i in 0 ..< count {
			added, _ := deck.add_slide(&d, "A", PERSON)
			testing.expect_value(t, added.object.id, foreseen[i])
			// One fewer, and the rest as they were.
			rest, left := deck.upcoming_title_ids(&d)
			testing.expect_value(t, left, count - i - 1)
			for id, j in rest[:left] {
				testing.expect_value(t, id, foreseen[i + 1 + j])
			}
		}
	}
	closed: deck.Deck
	_, never := deck.upcoming_title_ids(&closed)
	testing.expect_value(t, never, 0)
}

@(test)
test_add_slide_after_inserts_in_place_with_one_undo_step :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)

	order0, _ := deck.slide_order(&f.d)
	first, second := order0[0], order0[1]

	// Unknown after slide changes nothing.
	rev_before := f.d.revision
	_, missing := deck.add_slide(&f.d, "Nowhere", PERSON, .Title_and_Content, deck.Slide_Id(999))
	testing.expect_value(t, missing, deck.Error.Unknown_Slide)
	testing.expect_value(t, f.d.revision, rev_before)
	testing.expect_value(t, deck.slide_count(&f.d), 2)

	// Insert after the first slide: order becomes [first, added, second] in 1 undo step.
	hist_before := deck.history_len(&f.d)
	added, err := deck.add_slide(&f.d, "Between", PERSON, .Title_and_Content, first)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, deck.slide_count(&f.d), 3)
	testing.expect_value(t, deck.history_len(&f.d), hist_before + 1)
	order1, _ := deck.slide_order(&f.d)
	testing.expect_value(t, order1[0], first)
	testing.expect_value(t, order1[1], added.slide)
	testing.expect_value(t, order1[2], second)

	// Undo removes it; redo restores it back after first.
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.slide_count(&f.d), 2)
	order2, _ := deck.slide_order(&f.d)
	testing.expect_value(t, order2[0], first)
	testing.expect_value(t, order2[1], second)

	redo := deck.redo(&f.d, PERSON)
	testing.expect_value(t, redo.err, deck.Error.None)
	testing.expect_value(t, redo.restored_slide, added.slide)
	order3, _ := deck.slide_order(&f.d)
	testing.expect_value(t, order3[0], first)
	testing.expect_value(t, order3[1], added.slide)
	testing.expect_value(t, order3[2], second)
}
