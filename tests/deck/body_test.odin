package deck_test

import "core:testing"
import "dagda:dagda"
import scenario "../codec_scenario"
import deck "../../deck"
import body_scenario "../body_scenario"

// --- The acceptance run, also run as js_wasm32 by scripts/test.sh ---

@(test)
test_body_acceptance :: proc(t: ^testing.T) {
	testing.expect_value(t, body_scenario.run(), body_scenario.Outcome.Passed)
}

body_of :: proc(t: ^testing.T, d: ^deck.Deck, slide: deck.Slide_Id) -> deck.Title_Snapshot {
	snap, err := deck.find_body(d, slide)
	testing.expect_value(t, err, deck.Error.None)
	return snap
}

@(test)
test_every_slide_has_an_empty_body_of_its_own :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	a := body_of(t, &f.d, f.slides[0])
	b := body_of(t, &f.d, f.slides[1])
	testing.expect_value(t, a.text, "")
	testing.expect_value(t, b.text, "")
	testing.expect_value(t, a.object.role, deck.ROLE_BODY)
	testing.expect_value(t, a.slide, f.slides[0])
	// Bodies are numbered from the top; slides and titles keep 1 to 4.
	testing.expect_value(t, u64(a.object.id), max(u64))
	testing.expect_value(t, u64(b.object.id), max(u64) - 1)
	testing.expect_value(t, f.first, dagda.Object_Id(2))
	testing.expect_value(t, f.second, dagda.Object_Id(4))
	// By role, by either name, and by ID.
	by_role, _ := deck.find_field(&f.d, f.slides[0], deck.ROLE_BODY)
	testing.expect_value(t, by_role.object.id, a.object.id)
	by_id, err := deck.snapshot(&f.d, a.object.id)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, by_id.slide, f.slides[0])
	_, unknown := deck.find_title(&f.d, f.slides[0], "slide.footer")
	testing.expect_value(t, unknown, deck.Error.Unknown_Role)

	// An added slide's body is the next one down, and its title the
	// same ID it always was.
	added, _ := deck.add_slide(&f.d, "Third", PERSON)
	testing.expect_value(t, added.slide, deck.Slide_Id(5))
	testing.expect_value(t, added.object.id, dagda.Object_Id(6))
	third := body_of(t, &f.d, added.slide)
	testing.expect_value(t, u64(third.object.id), max(u64) - 2)
	testing.expect_value(t, third.text, "")
	testing.expect_value(t, third.revision, added.revision)
}

@(test)
test_body_and_title_have_their_own_revisions :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	body := body_of(t, &f.d, f.slides[0])
	title_target := target_at(t, &f.d, f.first)
	title_revision := revision_of(t, &f.d, f.first)
	body_target := deck.target_of(body)
	events := f.events.count

	// Lines are kept exactly, an empty line and a trailing break included.
	TEXT :: "one\n\ntrois — ✓\n"
	res := deck.commit(&f.d, body_target, TEXT, AGENT)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, res.changed)
	now := body_of(t, &f.d, f.slides[0])
	testing.expect_value(t, now.text, TEXT)
	testing.expect_value(t, now.revision, res.revision)
	testing.expect_value(t, revision_of(t, &f.d, f.first), title_revision)
	testing.expect_value(t, text_of(t, &f.d, f.first), FIRST)

	// The observer hears of the body, by its ID and role's object.
	testing.expect_value(t, f.events.count, events + 1)
	seen := &f.events.seen[events]
	testing.expect_value(t, seen.kind, deck.Change_Kind.Commit)
	testing.expect_value(t, seen.object, body.object.id)
	testing.expect_value(t, seen.slide, f.slides[0])
	testing.expect_value(t, seen.actor, AGENT)
	testing.expect_value(t, seen_text(seen), TEXT)

	// The title target from before still lands; the body's does not.
	testing.expect_value(t, deck.commit(&f.d, body_target, "late", PERSON).err, deck.Error.Stale_Revision)
	testing.expect_value(t, deck.commit(&f.d, title_target, "Renamed", PERSON).err, deck.Error.None)
	testing.expect_value(t, body_of(t, &f.d, f.slides[0]).revision, now.revision)

	// A body can be emptied again, and must be UTF-8.
	current := body_of(t, &f.d, f.slides[0])
	testing.expect_value(t, deck.commit(&f.d, deck.target_of(current), "\xff", PERSON).err, deck.Error.Invalid_Text)
	testing.expect_value(t, deck.commit(&f.d, deck.target_of(current), "", PERSON).err, deck.Error.None)
	testing.expect_value(t, body_of(t, &f.d, f.slides[0]).text, "")

	// A preview of a body leaves it alone.
	again := body_of(t, &f.d, f.slides[0])
	prev, _, prev_err := deck.preview(&f.d, deck.target_of(again), "shown\nonly")
	testing.expect_value(t, prev_err, deck.Error.None)
	testing.expect_value(t, prev.text, "shown\nonly")
	deck.preview_destroy(&prev)
	testing.expect_value(t, body_of(t, &f.d, f.slides[0]).revision, again.revision)
}

@(test)
test_body_undo_follows_the_author_rules :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	body := body_of(t, &f.d, f.slides[0])
	id := body.object.id

	// The person writes the body, then renames the title of the same slide.
	edit(t, &f.d, id, "mine", PERSON)
	edit(t, &f.d, f.first, "Mine too", PERSON)
	// Undo takes the newest of that author's changes, whichever field.
	first := deck.undo(&f.d, PERSON)
	testing.expect_value(t, first.err, deck.Error.None)
	testing.expect_value(t, first.object, f.first)
	testing.expect_value(t, text_of(t, &f.d, f.first), FIRST)
	testing.expect_value(t, text_of(t, &f.d, id), "mine")

	// A peer changes the body. The person's body step is now underneath
	// it, and a peer's change to the title would not have mattered.
	edit(t, &f.d, id, "mine\nand theirs", PEER)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, text_of(t, &f.d, id), "mine\nand theirs")
	testing.expect_value(t, deck.undo(&f.d, PEER).err, deck.Error.None)
	second := deck.undo(&f.d, PERSON)
	testing.expect_value(t, second.err, deck.Error.None)
	testing.expect_value(t, second.object, id)
	testing.expect_value(t, text_of(t, &f.d, id), "")
	testing.expect_value(t, deck.history_len(&f.d), 0)

	// A peer's title change does not block undoing the body.
	edit(t, &f.d, id, "again", PERSON)
	edit(t, &f.d, f.first, "Peer title", PEER)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, id), "")
	testing.expect_value(t, text_of(t, &f.d, f.first), "Peer title")
}

@(test)
test_body_survives_reorder_and_reopen :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	added, _ := deck.add_slide(&f.d, "Third", PERSON)
	body := body_of(t, &f.d, f.slides[1])
	third := body_of(t, &f.d, added.slide)
	edit(t, &f.d, body.object.id, "α\nβ", PERSON)
	edit(t, &f.d, third.object.id, "third body", AGENT)
	held := target_at(t, &f.d, body.object.id)
	testing.expect_value(t, deck.move_slide(&f.d, f.slides[1], 0, PERSON), deck.Error.None)
	testing.expect_value(t, deck.move_slide(&f.d, added.slide, 1, AGENT), deck.Error.None)
	// The target taken before both moves is as good as it was.
	testing.expect_value(t, deck.commit(&f.d, held, "α\nβ\nγ", PERSON).err, deck.Error.None)

	data, err := deck.save(&f.d)
	defer delete(data)
	testing.expect_value(t, err, deck.Codec_Error.None)
	want := build_doc_v2({
		{3, 4, SECOND, max(u64) - 1, "α\nβ\nγ"},
		{5, 6, "Third", max(u64) - 2, "third body"},
		{1, 2, FIRST, max(u64), ""},
	})
	defer delete(want)
	expected := scenario.default_v10(want, {1, 2, 0}, true)
	defer delete(expected)
	testing.expect_value(t, string(data), string(expected))

	fresh: deck.Deck
	testing.expect_value(t, deck.load(&fresh, data), deck.Codec_Error.None)
	defer deck.destroy(&fresh)
	reopened := body_of(t, &fresh, f.slides[1])
	testing.expect_value(t, reopened.object.id, body.object.id)
	testing.expect_value(t, reopened.text, "α\nβ\nγ")
	testing.expect_value(t, body_of(t, &fresh, added.slide).object.id, third.object.id)
	// A fourth slide's IDs keep clear of everything the document holds.
	fourth, _ := deck.add_slide(&fresh, "Fourth", PERSON)
	testing.expect_value(t, fourth.slide, deck.Slide_Id(7))
	testing.expect_value(t, fourth.object.id, dagda.Object_Id(8))
	testing.expect_value(t, u64(body_of(t, &fresh, fourth.slide).object.id), max(u64) - 3)
}

// A version 1 document whose IDs sit at the top of the range: the
// bodies the load adds go round them.
@(test)
test_version_1_bodies_keep_clear_of_high_ids :: proc(t: ^testing.T) {
	MAX :: max(u64)
	doc := build_doc({{MAX, MAX - 2, "x"}, {MAX - 3, 5, "y"}})
	defer delete(doc)
	d: deck.Deck
	testing.expect_value(t, deck.load(&d, doc), deck.Codec_Error.None)
	defer deck.destroy(&d)
	testing.expect_value(t, u64(body_of(t, &d, deck.Slide_Id(MAX)).object.id), MAX - 1)
	testing.expect_value(t, u64(body_of(t, &d, deck.Slide_Id(MAX - 3)).object.id), MAX - 4)
	first, _ := deck.find_title(&d, deck.Slide_Id(MAX), deck.ROLE_TITLE)
	testing.expect_value(t, u64(first.object.id), MAX - 2)
	testing.expect_value(t, first.text, "x")

	// What add_slide will give out is what the upcoming lists said.
	titles, title_count := deck.upcoming_title_ids(&d)
	bodies, body_count := deck.upcoming_body_ids(&d)
	testing.expect_value(t, title_count, deck.MAX_SLIDES - 2)
	testing.expect_value(t, body_count, deck.MAX_SLIDES - 2)
	for i in 0 ..< title_count {
		added, err := deck.add_slide(&d, "more", PERSON)
		testing.expect_value(t, err, deck.Error.None)
		testing.expect_value(t, added.object.id, titles[i])
		testing.expect_value(t, body_of(t, &d, added.slide).object.id, bodies[i])
	}
	// A slide, a title and a body ID for each slide of a full deck, all
	// different, none zero.
	ids := deck.ids_in_use(&d)
	all: [deck.MAX_IDS]u64
	n := copy(all[:], ids.structural[:ids.n])
	n += copy(all[n:], ids.bodies[:ids.body_count])
	n += copy(all[n:], ids.notes[:ids.note_count])
	testing.expect_value(t, n, deck.MAX_IDS)
	for id, i in all[:n] {
		testing.expect(t, id != 0)
		for j in 0 ..< i {
			testing.expectf(t, all[j] != id, "ID %d was given out twice", id)
		}
	}
}

@(test)
test_bad_version_2_documents_are_refused :: proc(t: ^testing.T) {
	f: Fixture
	open_deck(t, &f)
	defer deck.destroy(&f.d)
	check :: proc(t: ^testing.T, f: ^Fixture, slides: []Doc_Slide_V2, want: deck.Codec_Error, loc := #caller_location) {
		doc := build_doc_v2(slides)
		defer delete(doc)
		expect_rejected(t, f, doc, want, loc)
	}
	// A body's ID is in the same space as slide and title IDs.
	check(t, &f, {{1, 2, "A", 9, ""}, {3, 4, "B", 9, ""}}, .Duplicate_Id)
	check(t, &f, {{1, 2, "A", 1, ""}, {3, 4, "B", 9, ""}}, .Duplicate_Id)
	check(t, &f, {{1, 2, "A", 8, ""}, {3, 4, "B", 2, ""}}, .Duplicate_Id)
	check(t, &f, {{1, 2, "A", 0, ""}, {3, 4, "B", 9, ""}}, .Invalid_Id)
	check(t, &f, {{1, 2, "A", 8, "ok\n"}, {3, 4, "B", 9, "\xc3"}}, .Invalid_Text)

	good := build_doc_v2({{1, 2, "A", 8, "line one\nline two"}, {3, 4, "B", 9, ""}})
	defer delete(good)
	// Cut anywhere, it is truncated or not a deck, and never accepted.
	for cut in 0 ..< len(good) {
		before := f.events.count
		err := deck.load(&f.d, good[:cut])
		testing.expect(t, err == .Truncated || err == .Not_A_Deck, "a cut document was accepted or misreported")
		testing.expect_value(t, f.events.count, before)
	}
	// One byte of the body changed without resealing.
	damaged := make([]u8, len(good))
	defer delete(damaged)
	copy(damaged, good)
	damaged[deck.FORMAT_HEADER_SIZE + deck.FORMAT_SLIDE_FIXED_SIZE_2 + 2] ~= 0x20
	expect_rejected(t, &f, damaged, .Corrupt)
	// A version 1 header on a version 2 layout does not end where it says.
	mislabelled := build_doc_v2({{1, 2, "A", 8, ""}, {3, 4, "B", 9, ""}}, deck.FORMAT_VERSION_1)
	defer delete(mislabelled)
	testing.expect(t, deck.load(&f.d, mislabelled) != .None)
	// And the good one loads.
	testing.expect_value(t, deck.load(&f.d, good), deck.Codec_Error.None)
	testing.expect_value(t, body_of(t, &f.d, 1).text, "line one\nline two")
}

@(test)
test_document_size_counts_bodies :: proc(t: ^testing.T) {
	overhead := deck.FORMAT_HEADER_SIZE + deck.v10_default_mstr_section_size() + 8 + deck.FORMAT_CHECKSUM_SIZE + 2 * deck.FORMAT_V10_SLIDE_FIXED_SIZE
	size, err := deck.document_size({3, 4}, bodies = {10, 0})
	testing.expect_value(t, err, deck.Codec_Error.None)
	testing.expect_value(t, size, overhead + 17)
	_, err = deck.document_size({3, 4}, bodies = {10})
	testing.expect_value(t, err, deck.Codec_Error.Unsupported_Slide_Count)
	_, err = deck.document_size({3, 4}, bodies = {0, int(max(u32)) + 1})
	testing.expect_value(t, err, deck.Codec_Error.Text_Too_Long)
	_, err = deck.document_size({3, 4}, overhead + 16, {10, 0})
	testing.expect_value(t, err, deck.Codec_Error.Document_Too_Large)
}
