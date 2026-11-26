package deck_test

import "core:mem"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import duplicate_scenario "../duplicate_slide_scenario"

// --- The acceptance run, also run as js_wasm32 by scripts/test.sh ---

@(test)
test_duplicate_slide_acceptance :: proc(t: ^testing.T) {
	testing.expect_value(t, duplicate_scenario.run(), duplicate_scenario.Outcome.Passed)
}

TWO_LINES :: "Point one — café\nPoint two\n\n日本語 after a blank line"

// Whole is everything about a deck's slides, bodies included, with
// where each text is stored.
Whole :: struct {
	titles:   Shape,
	bodies:   [deck.MAX_SLIDES]dagda.Object_Id,
	body_rev: [deck.MAX_SLIDES]dagda.Revision,
	body_txt: [deck.MAX_SLIDES]string,
	body_at:  [deck.MAX_SLIDES]rawptr,
}

whole_of :: proc(d: ^deck.Deck) -> (w: Whole) {
	w.titles = shape_of(d)
	for slide, i in w.titles.order[:w.titles.count] {
		body, _ := deck.find_body(d, slide)
		w.bodies[i] = body.object.id
		w.body_rev[i] = body.revision
		w.body_txt[i] = body.text
		w.body_at[i] = raw_data(body.text)
	}
	return
}

// expect_slide_unchanged checks that the slide at one position before is
// the slide at another now, down to where its text is stored.
expect_slide_unchanged :: proc(t: ^testing.T, now, was: Whole, at, from: int, loc := #caller_location) {
	testing.expect_value(t, now.titles.order[at], was.titles.order[from], loc)
	testing.expect_value(t, now.titles.titles[at], was.titles.titles[from], loc)
	testing.expect_value(t, now.titles.revisions[at], was.titles.revisions[from], loc)
	testing.expect_value(t, now.titles.texts[at], was.titles.texts[from], loc)
	testing.expect_value(t, now.titles.storage[at], was.titles.storage[from], loc)
	testing.expect_value(t, now.bodies[at], was.bodies[from], loc)
	testing.expect_value(t, now.body_rev[at], was.body_rev[from], loc)
	testing.expect_value(t, now.body_txt[at], was.body_txt[from], loc)
	testing.expect_value(t, now.body_at[at], was.body_at[from], loc)
}

@(test)
test_duplicate_inserts_an_exact_copy_after_its_source :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	third, _ := deck.add_slide(&f.d, "Third", PERSON)
	// The source has been edited: the copy takes what is committed, and
	// starts at revisions of its own.
	edit(t, &f.d, f.first, "Edited first — naïve", PERSON)
	body := body_of(t, &f.d, f.slides[0])
	edit(t, &f.d, body.object.id, TWO_LINES, AGENT)
	edit(t, &f.d, body.object.id, TWO_LINES + "\n", AGENT)
	pending := target_at(t, &f.d, f.second)
	before := whole_of(&f.d)
	events := f.events.count
	want_title, _ := deck.upcoming_title_ids(&f.d)
	want_body, _ := deck.upcoming_body_ids(&f.d)

	copy, err := deck.duplicate_slide(&f.d, f.slides[0], PEER)
	testing.expect_value(t, err, deck.Error.None)
	after := whole_of(&f.d)

	// One structural event, one deck revision, no undo entry.
	testing.expect_value(t, f.events.count, events + 1)
	seen := &f.events.seen[events]
	testing.expect_value(t, seen.kind, deck.Change_Kind.Duplicate_Slide)
	testing.expect_value(t, seen.actor, PEER)
	testing.expect_value(t, seen.slide, copy.slide)
	testing.expect_value(t, seen.object, copy.object.id)
	testing.expect_value(t, seen_text(seen), "Edited first — naïve")
	testing.expect_value(t, seen.deck_revision, before.titles.revision + 1)
	testing.expect_value(t, after.titles.revision, before.titles.revision + 1)
	testing.expect_value(t, after.titles.history, before.titles.history)

	// It is second, right after its source; the others are as they were
	// and in the same order around it.
	testing.expect_value(t, after.titles.count, 4)
	testing.expect_value(t, after.titles.order[1], copy.slide)
	expect_slide_unchanged(t, after, before, 0, 0)
	expect_slide_unchanged(t, after, before, 2, 1)
	expect_slide_unchanged(t, after, before, 3, 2)
	testing.expect_value(t, after.titles.order[3], third.slide)

	// New IDs, the ones an add would have got; the same text in storage
	// of its own; both fields at the new deck revision.
	testing.expect_value(t, copy.slide, deck.Slide_Id(7))
	testing.expect_value(t, copy.object.id, want_title[0])
	testing.expect_value(t, copy.object.role, deck.ROLE_TITLE)
	testing.expect_value(t, after.bodies[1], want_body[0])
	testing.expect_value(t, copy.text, "Edited first — naïve")
	testing.expect_value(t, after.body_txt[1], TWO_LINES + "\n")
	testing.expect(t, after.titles.storage[1] != after.titles.storage[0])
	testing.expect(t, after.body_at[1] != after.body_at[0])
	testing.expect_value(t, copy.revision, after.titles.revision)
	testing.expect_value(t, after.body_rev[1], after.titles.revision)
	testing.expect_value(t, body_of(t, &f.d, copy.slide).object.role, deck.ROLE_BODY)

	// A proposal from before the duplicate still lands.
	res := deck.commit(&f.d, pending, "Second, renamed late", PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, res.changed)
}

@(test)
test_duplicate_goes_after_its_source_wherever_that_is :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	third, _ := deck.add_slide(&f.d, "Third", PERSON)
	// The last slide: the copy is appended.
	last, last_err := deck.duplicate_slide(&f.d, third.slide, PERSON)
	testing.expect_value(t, last_err, deck.Error.None)
	// A middle slide, and a slide that is itself a copy.
	middle, _ := deck.duplicate_slide(&f.d, f.slides[1], PERSON)
	again, _ := deck.duplicate_slide(&f.d, middle.slide, PERSON)
	order, count := deck.slide_order(&f.d)
	testing.expect_value(t, count, 6)
	want := [6]deck.Slide_Id{f.slides[0], f.slides[1], middle.slide, again.slide, third.slide, last.slide}
	for slide, i in want {
		testing.expect_value(t, order[i], slide)
	}
	// A moved slide's copy follows it to where it is now.
	testing.expect_value(t, deck.move_slide(&f.d, f.slides[0], 5, PERSON), deck.Error.None)
	moved, _ := deck.duplicate_slide(&f.d, f.slides[0], PERSON)
	order, count = deck.slide_order(&f.d)
	testing.expect_value(t, count, 7)
	testing.expect_value(t, order[5], f.slides[0])
	testing.expect_value(t, order[6], moved.slide)
	testing.expect_value(t, moved.text, FIRST)
}

@(test)
test_editing_a_copy_or_its_source_leaves_the_other_alone :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	source_body := body_of(t, &f.d, f.slides[0]).object.id
	edit(t, &f.d, source_body, TWO_LINES, PERSON)
	copy, _ := deck.duplicate_slide(&f.d, f.slides[0], PERSON)
	copy_body := body_of(t, &f.d, copy.slide).object.id
	source_title_rev := revision_of(t, &f.d, f.first)
	source_body_rev := revision_of(t, &f.d, source_body)

	edit(t, &f.d, copy.object.id, "The copy", PERSON)
	edit(t, &f.d, copy_body, "", PERSON)
	testing.expect_value(t, text_of(t, &f.d, f.first), FIRST)
	testing.expect_value(t, text_of(t, &f.d, source_body), TWO_LINES)
	testing.expect_value(t, revision_of(t, &f.d, f.first), source_title_rev)
	testing.expect_value(t, revision_of(t, &f.d, source_body), source_body_rev)

	edit(t, &f.d, f.first, "The original", PEER)
	edit(t, &f.d, source_body, "One line", PEER)
	testing.expect_value(t, text_of(t, &f.d, copy.object.id), "The copy")
	testing.expect_value(t, text_of(t, &f.d, copy_body), "")
	testing.expect_value(t, revision_of(t, &f.d, copy.object.id), copy.revision + 1)
}

// The undo policy is add_slide's: the duplicate is not undoable, the
// source's history stays with the source, and the copy's own edits undo
// back to the copied text.
@(test)
test_duplicate_slide_and_undo :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	edit(t, &f.d, f.first, "Renamed before the copy", PERSON)
	testing.expect_value(t, deck.history_len(&f.d), 1)
	copy, _ := deck.duplicate_slide(&f.d, f.slides[0], PERSON)
	testing.expect_value(t, deck.history_len(&f.d), 1)

	// Undo reverts the rename of the source. The copy keeps what it
	// copied, and is still there.
	undone := deck.undo(&f.d, PERSON)
	testing.expect_value(t, undone.err, deck.Error.None)
	testing.expect_value(t, undone.object, f.first)
	testing.expect_value(t, text_of(t, &f.d, f.first), FIRST)
	testing.expect_value(t, text_of(t, &f.d, copy.object.id), "Renamed before the copy")
	testing.expect_value(t, revision_of(t, &f.d, copy.object.id), copy.revision)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.Nothing_To_Undo)
	testing.expect_value(t, deck.slide_count(&f.d), 3)

	// The copy's own edits undo to the copied text and no further.
	copy_body := body_of(t, &f.d, copy.slide).object.id
	edit(t, &f.d, copy.object.id, "Copy, renamed", PERSON)
	edit(t, &f.d, copy_body, "a\nb", AGENT)
	testing.expect_value(t, deck.undo(&f.d, PERSON).object, copy_body)
	testing.expect_value(t, deck.undo(&f.d, PERSON).object, copy.object.id)
	testing.expect_value(t, text_of(t, &f.d, copy.object.id), "Renamed before the copy")
	testing.expect_value(t, text_of(t, &f.d, copy_body), "")
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.Nothing_To_Undo)
	testing.expect_value(t, deck.slide_count(&f.d), 3)
	order, _ := deck.slide_order(&f.d)
	testing.expect_value(t, order[1], copy.slide)
}

@(test)
test_duplicate_slide_stops_at_the_limit :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	for n in 2 ..< deck.MAX_SLIDES {
		copy, err := deck.duplicate_slide(&f.d, f.slides[n % 2], PERSON)
		testing.expect_value(t, err, deck.Error.None)
		// The IDs an add would have given out: the next two, in turn.
		testing.expect_value(t, copy.slide, deck.Slide_Id(2 * n + 1))
		testing.expect_value(t, copy.object.id, dagda.Object_Id(2 * n + 2))
		testing.expect_value(t, body_of(t, &f.d, copy.slide).object.id, dagda.Object_Id(max(u64) - u64(n)))
	}
	testing.expect_value(t, deck.slide_count(&f.d), deck.MAX_SLIDES)
	_, upcoming := deck.upcoming_title_ids(&f.d)
	testing.expect_value(t, upcoming, 0)
	before := whole_of(&f.d)
	events := f.events.count

	// Full: refused, for a slide that exists and for one that does not.
	for source in ([2]deck.Slide_Id{f.slides[0], 9999}) {
		copy, err := deck.duplicate_slide(&f.d, source, PERSON)
		testing.expect_value(t, err, deck.Error.Deck_Full)
		testing.expect_value(t, copy, deck.Title_Snapshot{})
	}
	testing.expect(t, whole_of(&f.d) == before)
	testing.expect_value(t, f.events.count, events)
	_, add_err := deck.add_slide(&f.d, "One too many", PERSON)
	testing.expect_value(t, add_err, deck.Error.Deck_Full)
}

@(test)
test_duplicate_slide_failures_change_nothing :: proc(t: ^testing.T) {
	state := Fail_State{backing = context.allocator, allowed = -1}
	allocator := mem.Allocator{procedure = fail_allocator_proc, data = &state}
	d: deck.Deck
	events: Recorder
	testing.expect_value(t, deck.init(&d, {FIRST, SECOND}, allocator), deck.Error.None)
	defer deck.destroy(&d)
	slides := first_two(&d)
	body := body_of(t, &d, slides[0])
	edit(t, &d, body.object.id, TWO_LINES, PERSON)
	deck.add_observer(&d, record, &events)
	before := whole_of(&d)

	_, unknown := deck.duplicate_slide(&d, 9999, PERSON)
	testing.expect_value(t, unknown, deck.Error.Unknown_Slide)
	_, zero := deck.duplicate_slide(&d, 0, PERSON)
	testing.expect_value(t, zero, deck.Error.Unknown_Slide)
	// No memory for the title, then memory for the title and none for
	// the body. Neither leaves anything allocated: the test runner fails
	// a test that leaks.
	for allowed in 0 ..< 2 {
		state.allowed = allowed
		_, alloc_err := deck.duplicate_slide(&d, slides[0], PERSON)
		testing.expect_value(t, alloc_err, deck.Error.Alloc_Failed)
	}
	state.allowed = -1
	testing.expect(t, whole_of(&d) == before)
	testing.expect_value(t, events.count, 0)

	// It works once memory is back, with the IDs the failures did not use up.
	copy, err := deck.duplicate_slide(&d, slides[0], PERSON)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, copy.slide, deck.Slide_Id(5))
	testing.expect_value(t, body_of(t, &d, copy.slide).text, TWO_LINES)

	// A deck that was never opened has room for nothing.
	closed: deck.Deck
	_, closed_err := deck.duplicate_slide(&closed, 1, PERSON)
	testing.expect_value(t, closed_err, deck.Error.Deck_Full)
}

// Save and reopen keep both slides, next to each other, each with its
// own IDs and text. The format is unchanged: a duplicate is one more
// slide.
@(test)
test_a_duplicate_and_its_source_round_trip :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	source_body := body_of(t, &f.d, f.slides[1]).object.id
	edit(t, &f.d, source_body, TWO_LINES, PERSON)
	copy, _ := deck.duplicate_slide(&f.d, f.slides[1], PERSON)
	copy_body := body_of(t, &f.d, copy.slide).object.id
	edit(t, &f.d, copy_body, TWO_LINES + "\nand a line only the copy has", PERSON)
	saved := whole_of(&f.d)

	data, save_err := deck.save(&f.d)
	testing.expect_value(t, save_err, deck.Codec_Error.None)
	defer delete(data)
	fresh: deck.Deck
	testing.expect_value(t, deck.load(&fresh, data), deck.Codec_Error.None)
	defer deck.destroy(&fresh)
	loaded := whole_of(&fresh)
	testing.expect_value(t, loaded.titles.count, 3)
	for i in 0 ..< 3 {
		testing.expect_value(t, loaded.titles.order[i], saved.titles.order[i])
		testing.expect_value(t, loaded.titles.titles[i], saved.titles.titles[i])
		testing.expect_value(t, loaded.titles.texts[i], saved.titles.texts[i])
		testing.expect_value(t, loaded.bodies[i], saved.bodies[i])
		testing.expect_value(t, loaded.body_txt[i], saved.body_txt[i])
	}
	testing.expect_value(t, loaded.titles.order[1], f.slides[1])
	testing.expect_value(t, loaded.titles.order[2], copy.slide)
	testing.expect_value(t, loaded.titles.texts[2], SECOND)
	testing.expect_value(t, loaded.body_txt[1], TWO_LINES)
	// The reopened copy is as much its own slide as before.
	edit(t, &fresh, loaded.titles.titles[2], "Copy, after reopening", PERSON)
	testing.expect_value(t, text_of(t, &fresh, loaded.titles.titles[1]), SECOND)
}
