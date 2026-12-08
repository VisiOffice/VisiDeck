package deck_test

import "core:hash"
import "core:mem"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import scenario "../codec_scenario"

// build_doc writes a version 1 document by hand, without the saver, so
// a test can describe documents the saver would never write.
Doc_Slide :: struct {
	slide: u64,
	title: u64,
	text:  string,
}

build_doc :: proc(slides: []Doc_Slide, version: u32 = deck.FORMAT_VERSION_1) -> []u8 {
	size := deck.FORMAT_HEADER_SIZE + deck.FORMAT_CHECKSUM_SIZE
	for s in slides {
		size += deck.FORMAT_SLIDE_FIXED_SIZE_1 + len(s.text)
	}
	doc := make([]u8, size)
	at := copy(doc, deck.FORMAT_MAGIC)
	at = deck.put_u32(doc, at, version)
	at = deck.put_u32(doc, at, u32(len(slides)))
	for s in slides {
		at = deck.put_u64(doc, at, s.slide)
		at = deck.put_u64(doc, at, s.title)
		at = deck.put_u32(doc, at, u32(len(s.text)))
		at += copy(doc[at:], s.text)
	}
	deck.put_u32(doc, at, hash.crc32(doc[:at]))
	return doc
}

// build_doc_v2 writes a version 2 document by hand the same way. Each
// slide also names its body and that body's text.
// one_too_many is a version 1 document that is well formed in every way
// but one: it holds MAX_SLIDES + 1 slides.
one_too_many :: proc() -> []u8 {
	slides: [deck.MAX_SLIDES + 1]Doc_Slide
	for &s, i in slides {
		s = {u64(2 * i + 1), u64(2 * i + 2), "S"}
	}
	return build_doc(slides[:])
}

Doc_Slide_V2 :: struct {
	slide:     u64,
	title:     u64,
	text:      string,
	body:      u64,
	body_text: string,
}

build_doc_v2 :: proc(slides: []Doc_Slide_V2, version: u32 = deck.FORMAT_VERSION_2) -> []u8 {
	size := deck.FORMAT_HEADER_SIZE + deck.FORMAT_CHECKSUM_SIZE
	for s in slides {
		size += deck.FORMAT_SLIDE_FIXED_SIZE_2 + len(s.text) + len(s.body_text)
	}
	doc := make([]u8, size)
	at := copy(doc, deck.FORMAT_MAGIC)
	at = deck.put_u32(doc, at, version)
	at = deck.put_u32(doc, at, u32(len(slides)))
	for s in slides {
		at = deck.put_u64(doc, at, s.slide)
		at = deck.put_u64(doc, at, s.title)
		at = deck.put_u32(doc, at, u32(len(s.text)))
		at += copy(doc[at:], s.text)
		at = deck.put_u64(doc, at, s.body)
		at = deck.put_u32(doc, at, u32(len(s.body_text)))
		at += copy(doc[at:], s.body_text)
	}
	deck.put_u32(doc, at, hash.crc32(doc[:at]))
	return doc
}

// open_deck is a deck with an edit, a reorder and one undo step.
open_deck :: proc(t: ^testing.T, f: ^Fixture) {
	setup(t, f)
	edit(t, &f.d, f.second, "Plans", PERSON)
	testing.expect_value(t, deck.move_slide(&f.d, f.slides[1], 0, PERSON), deck.Error.None)
}

expect_rejected :: proc(t: ^testing.T, f: ^Fixture, doc: []u8, want: deck.Codec_Error, loc := #caller_location) {
	before := scenario.state_of(&f.d)
	events := f.events.count
	testing.expect_value(t, deck.load(&f.d, doc), want, loc = loc)
	testing.expect(t, scenario.state_of(&f.d) == before, "a rejected load changed the open deck", loc = loc)
	testing.expect_value(t, f.events.count, events, loc = loc)
}

// --- The acceptance run, also run as js_wasm32 by scripts/test.sh ---

@(test)
test_codec_acceptance :: proc(t: ^testing.T) {
	testing.expect_value(t, scenario.run(), scenario.Outcome.Passed)
}

// --- What is written ---

@(test)
test_save_writes_the_documented_bytes :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {FIRST, SECOND}), deck.Error.None)
	defer deck.destroy(&d)
	order := first_two(&d)
	second, _ := deck.find_title(&d, order[1], deck.ROLE_TITLE)
	edit(t, &d, second.object.id, scenario.EDITED, PERSON)
	testing.expect_value(t, deck.move_slide(&d, order[1], 0, PERSON), deck.Error.None)

	data, err := deck.save(&d)
	defer delete(data)
	testing.expect_value(t, err, deck.Codec_Error.None)
	size, size_err := deck.saved_size(&d)
	testing.expect_value(t, size_err, deck.Codec_Error.None)
	testing.expect_value(t, len(data), size)
	testing.expect_value(t, deck.get_u32(data, 8), u32(deck.FORMAT_VERSION))
	// Migrating the legacy v9 equivalent produces the exact same v10 bytes.
	legacy_v9 := scenario.default_v9(scenario.GOLDEN[:], {1, 0}, true)
	defer delete(legacy_v9)
	migrated: deck.Deck
	testing.expect_value(t, deck.load(&migrated, legacy_v9), deck.Codec_Error.None)
	defer deck.destroy(&migrated)
	migrated_v10, m_err := deck.save(&migrated)
	defer delete(migrated_v10)
	testing.expect_value(t, m_err, deck.Codec_Error.None)
	testing.expect_value(t, len(data), len(migrated_v10))
	for b, i in data {
		if b != migrated_v10[i] {
			testing.expectf(t, false, "byte %d is %x, want %x", i, b, migrated_v10[i])
			break
		}
	}
	// The hand-built version 1 document says the same thing about the
	// slides and titles: it opens to a deck that saves to the same v10 size.
	by_hand := build_doc({{3, 4, scenario.EDITED}, {1, 2, FIRST}})
	defer delete(by_hand)
	older: deck.Deck
	testing.expect_value(t, deck.load(&older, by_hand), deck.Codec_Error.None)
	defer deck.destroy(&older)
	// Its bodies are numbered in presentation order, the saved deck's by creation.
	again, _ := deck.save(&older)
	defer delete(again)
	testing.expect_value(t, len(again), len(data))
}

@(test)
test_save_changes_nothing :: proc(t: ^testing.T) {
	f: Fixture
	open_deck(t, &f)
	defer deck.destroy(&f.d)
	before := scenario.state_of(&f.d)
	events := f.events.count

	data, err := deck.save(&f.d)
	testing.expect_value(t, err, deck.Codec_Error.None)
	delete(data)

	testing.expect(t, scenario.state_of(&f.d) == before)
	testing.expect_value(t, f.events.count, events)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
}

@(test)
test_save_into_needs_room :: proc(t: ^testing.T) {
	f: Fixture
	open_deck(t, &f)
	defer deck.destroy(&f.d)
	size, _ := deck.saved_size(&f.d)
	buf := make([]u8, size + 8)
	defer delete(buf)

	written, short_err := deck.save_into(&f.d, buf[:size - 1])
	testing.expect_value(t, short_err, deck.Codec_Error.Buffer_Too_Small)
	testing.expect_value(t, written, 0)

	written, _ = deck.save_into(&f.d, buf)
	testing.expect_value(t, written, size)
	fresh: deck.Deck
	testing.expect_value(t, deck.load(&fresh, buf[:written]), deck.Codec_Error.None)
	deck.destroy(&fresh)
}

@(test)
test_empty_and_multibyte_titles_round_trip :: proc(t: ^testing.T) {
	// A decomposed accent must stay decomposed: the bytes are kept, not
	// normalised.
	DECOMPOSED :: "Café \U0001F600 日本語"
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"", DECOMPOSED}), deck.Error.None)
	defer deck.destroy(&d)
	data, _ := deck.save(&d)
	defer delete(data)

	fresh: deck.Deck
	testing.expect_value(t, deck.load(&fresh, data), deck.Codec_Error.None)
	defer deck.destroy(&fresh)
	order := first_two(&fresh)
	a, _ := deck.find_title(&fresh, order[0], deck.ROLE_TITLE)
	b, _ := deck.find_title(&fresh, order[1], deck.ROLE_TITLE)
	testing.expect_value(t, a.text, "")
	testing.expect_value(t, b.text, DECOMPOSED)

	again, _ := deck.save(&fresh)
	defer delete(again)
	testing.expect_value(t, string(again), string(data))
}

// The size of a document is worked out from lengths alone, so these
// limits are tested without allocating anything large. The 32-bit
// limit is passed in here; the js_wasm32 run meets it as its default.
@(test)
test_document_size_limits :: proc(t: ^testing.T) {
	Size :: struct {
		size: int,
		err:  deck.Codec_Error,
	}
	size_of_doc :: proc(lengths: [deck.SLIDE_COUNT]int, limit := max(int)) -> Size {
		lengths := lengths
		size, err := deck.document_size(lengths[:], limit)
		return {size, err}
	}
	overhead := deck.FORMAT_HEADER_SIZE + deck.v10_default_mstr_section_size() + 8 + deck.FORMAT_CHECKSUM_SIZE + 2 * deck.FORMAT_V10_SLIDE_FIXED_SIZE
	WASM_LIMIT :: int(max(i32))

	testing.expect_value(t, size_of_doc({0, 0}), Size{overhead, .None})
	testing.expect_value(t, size_of_doc({21, 17}), Size{overhead + 21 + 17, .None})

	// One title: the format's length field is 32 bits.
	longest := int(max(u32))
	testing.expect_value(t, size_of_doc({longest, 0}), Size{overhead + longest, .None})
	testing.expect_value(t, size_of_doc({longest + 1, 0}), Size{0, .Text_Too_Long})
	testing.expect_value(t, size_of_doc({0, longest + 1}), Size{0, .Text_Too_Long})
	testing.expect_value(t, size_of_doc({max(int), max(int)}), Size{0, .Text_Too_Long})
	testing.expect_value(t, size_of_doc({-1, 0}), Size{0, .Text_Too_Long})

	// The total, at the limit of a 32-bit target. Every title here fits
	// the format on its own.
	fits := WASM_LIMIT - overhead
	testing.expect_value(t, size_of_doc({fits, 0}, WASM_LIMIT), Size{WASM_LIMIT, .None})
	testing.expect_value(t, size_of_doc({fits - 5, 5}, WASM_LIMIT), Size{WASM_LIMIT, .None})
	testing.expect_value(t, size_of_doc({fits + 1, 0}, WASM_LIMIT), Size{0, .Document_Too_Large})
	testing.expect_value(t, size_of_doc({fits, 1}, WASM_LIMIT), Size{0, .Document_Too_Large})
	testing.expect_value(t, size_of_doc({1 << 30, 1 << 30}, WASM_LIMIT), Size{0, .Document_Too_Large})
	testing.expect_value(t, size_of_doc({WASM_LIMIT, WASM_LIMIT}, WASM_LIMIT), Size{0, .Document_Too_Large})
	testing.expect_value(t, size_of_doc({longest, longest}, WASM_LIMIT), Size{0, .Document_Too_Large})
	testing.expect_value(t, size_of_doc({0, 0}, overhead - 1), Size{0, .Document_Too_Large})
}

// save and save_into must refuse before they allocate or write. The
// titles here only claim their lengths: nothing reads them.
@(test)
test_oversized_deck_is_refused_before_allocating_or_writing :: proc(t: ^testing.T) {
	state := Fail_State{backing = context.allocator, allowed = -1}
	allocator := mem.Allocator{procedure = fail_allocator_proc, data = &state}
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {FIRST, SECOND}, allocator), deck.Error.None)
	real := deck.title_field(d.slides[1]).text
	deck.title_field(d.slides[1]).text = mem.byte_slice(raw_data(real), int(max(u32)) + 1)

	_, size_err := deck.saved_size(&d)
	testing.expect_value(t, size_err, deck.Codec_Error.Text_Too_Long)

	// Any allocation attempt would be reported as Alloc_Failed instead.
	state.allowed = 0
	data, save_err := deck.save(&d, allocator)
	state.allowed = -1
	testing.expect_value(t, save_err, deck.Codec_Error.Text_Too_Long)
	testing.expect(t, data == nil)

	buf: [128]u8
	written, into_err := deck.save_into(&d, buf[:])
	testing.expect_value(t, into_err, deck.Codec_Error.Text_Too_Long)
	testing.expect_value(t, written, 0)
	for b in buf {
		if b != 0 {
			testing.expect(t, false, "save_into wrote before checking the sizes")
			break
		}
	}

	deck.title_field(d.slides[1]).text = real
	deck.destroy(&d)
}

// --- Revisions and history on reopen ---

@(test)
test_fresh_load_starts_every_revision_at_one :: proc(t: ^testing.T) {
	f: Fixture
	open_deck(t, &f)
	defer deck.destroy(&f.d)
	edit(t, &f.d, f.first, "Edited twice", PERSON)
	edit(t, &f.d, f.first, "Edited three times", PEER)
	data, _ := deck.save(&f.d)
	defer delete(data)

	fresh: deck.Deck
	testing.expect_value(t, deck.load(&fresh, data), deck.Codec_Error.None)
	defer deck.destroy(&fresh)
	testing.expect_value(t, fresh.revision, dagda.Revision(1))
	testing.expect_value(t, revision_of(t, &fresh, f.first), dagda.Revision(1))
	testing.expect_value(t, revision_of(t, &fresh, f.second), dagda.Revision(1))
	testing.expect_value(t, deck.history_len(&fresh), 0)
	testing.expect_value(t, deck.undo(&fresh, PERSON).err, deck.Error.Nothing_To_Undo)
	testing.expect_value(t, deck.undo(&fresh, PEER).err, deck.Error.Nothing_To_Undo)
}

@(test)
test_load_over_open_deck_replaces_it_and_stales_old_targets :: proc(t: ^testing.T) {
	// The document to load: the plain starting deck.
	source: deck.Deck
	testing.expect_value(t, deck.init(&source, {FIRST, SECOND}), deck.Error.None)
	data, _ := deck.save(&source)
	deck.destroy(&source)
	defer delete(data)

	f: Fixture
	open_deck(t, &f)
	defer deck.destroy(&f.d)
	edit(t, &f.d, f.first, "Unsaved work", PERSON)
	// Targets an agent might still hold: one current, one at revision 0.
	current := target_at(t, &f.d, f.first)
	untouched := dagda.Action_Target{id = f.second, base_revision = 0}
	deck_revision := f.d.revision
	events := f.events.count

	testing.expect_value(t, deck.load(&f.d, data), deck.Codec_Error.None)

	testing.expect_value(t, first_two(&f.d), f.slides)
	testing.expect_value(t, text_of(t, &f.d, f.first), FIRST)
	testing.expect_value(t, text_of(t, &f.d, f.second), SECOND)
	testing.expect_value(t, f.d.revision, deck_revision + 1)
	testing.expect_value(t, revision_of(t, &f.d, f.first), deck_revision + 1)
	testing.expect_value(t, revision_of(t, &f.d, f.second), deck_revision + 1)

	// No target from before the load can land on the loaded text.
	for target in ([]dagda.Action_Target{current, untouched}) {
		res := deck.commit(&f.d, target, "From before the load", AGENT)
		testing.expect_value(t, res.err, deck.Error.Stale_Revision)
		testing.expect_value(t, res.revision, deck_revision + 1)
	}
	testing.expect_value(t, text_of(t, &f.d, f.first), FIRST)

	// The old history is gone, the observer is still attached, and the
	// load itself emitted nothing.
	testing.expect_value(t, deck.history_len(&f.d), 0)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.Nothing_To_Undo)
	testing.expect_value(t, f.events.count, events)
	edit(t, &f.d, f.first, "After the load", PERSON)
	testing.expect_value(t, f.events.count, events + 1)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.first), FIRST)
}

@(test)
test_load_keeps_ids_the_model_would_not_assign :: proc(t: ^testing.T) {
	doc := build_doc({{900, 7, "Ninth hundred"}, {12, 1 << 40, "Twelfth"}})
	defer delete(doc)
	d: deck.Deck
	testing.expect_value(t, deck.load(&d, doc), deck.Codec_Error.None)
	defer deck.destroy(&d)

	testing.expect_value(t, first_two(&d), [deck.SLIDE_COUNT]deck.Slide_Id{900, 12})
	first, _ := deck.find_title(&d, 900, deck.ROLE_TITLE)
	second, _ := deck.find_title(&d, 12, deck.ROLE_TITLE)
	testing.expect_value(t, first.object.id, dagda.Object_Id(7))
	testing.expect_value(t, second.object.id, dagda.Object_Id(1 << 40))
	testing.expect_value(t, text_of(t, &d, 1 << 40), "Twelfth")

	// Upgrade the v2 expectation with both notes and default geometry.
	again, _ := deck.save(&d)
	defer delete(again)
	MAX :: max(u64)
	want := build_doc_v2({{900, 7, "Ninth hundred", MAX, ""}, {12, 1 << 40, "Twelfth", MAX - 1, ""}})
	defer delete(want)
	expected := scenario.default_v10(want, {0, 1})
	defer delete(expected)
	testing.expect_value(t, string(again), string(expected))
}

// --- Documents that must be refused ---

@(test)
test_every_truncation_is_refused :: proc(t: ^testing.T) {
	f: Fixture
	open_deck(t, &f)
	defer deck.destroy(&f.d)
	golden := scenario.GOLDEN

	for cut in 0 ..< len(golden) {
		before := scenario.state_of(&f.d)
		err := deck.load(&f.d, golden[:cut])
		if err != .Truncated || scenario.state_of(&f.d) != before {
			testing.expectf(t, false, "a document cut to %d bytes gave %v", cut, err)
		}
	}
	// A cut that takes the last slide's text and its checksum, with the
	// header still promising two slides.
	expect_rejected(t, &f, golden[:16 + 20 + 21], .Truncated)
}

@(test)
test_every_damaged_byte_is_refused :: proc(t: ^testing.T) {
	f: Fixture
	open_deck(t, &f)
	defer deck.destroy(&f.d)
	before := scenario.state_of(&f.d)

	for i in 0 ..< len(scenario.GOLDEN) {
		for bit in 0 ..< 8 {
			damaged := scenario.GOLDEN
			damaged[i] ~= 1 << uint(bit)
			if err := deck.load(&f.d, damaged[:]); err == .None {
				testing.expectf(t, false, "byte %d bit %d flipped was accepted", i, bit)
			}
		}
	}
	testing.expect(t, scenario.state_of(&f.d) == before)
}

@(test)
test_duplicate_and_zero_ids_are_refused :: proc(t: ^testing.T) {
	f: Fixture
	open_deck(t, &f)
	defer deck.destroy(&f.d)

	cases := [?]struct {
		slides: [2]Doc_Slide,
		want:   deck.Codec_Error,
	} {
		{{{1, 2, "A"}, {1, 4, "B"}}, .Duplicate_Id}, // two slides, one slide ID
		{{{1, 2, "A"}, {3, 2, "B"}}, .Duplicate_Id}, // two titles, one title ID
		{{{1, 2, "A"}, {2, 4, "B"}}, .Duplicate_Id}, // a slide with another slide's title ID
		{{{1, 1, "A"}, {3, 4, "B"}}, .Duplicate_Id}, // a slide and its own title
		{{{0, 2, "A"}, {3, 4, "B"}}, .Invalid_Id},
		{{{1, 2, "A"}, {3, 0, "B"}}, .Invalid_Id},
	}
	for c in cases {
		slides := c.slides
		doc := build_doc(slides[:])
		expect_rejected(t, &f, doc, c.want)
		delete(doc)
	}
}

@(test)
test_other_versions_are_refused :: proc(t: ^testing.T) {
	f: Fixture
	open_deck(t, &f)
	defer deck.destroy(&f.d)

	for version in ([]u32{0, 11, 0x0100_0000, max(u32)}) {
		doc := build_doc({{1, 2, "A"}, {3, 4, "B"}}, version)
		expect_rejected(t, &f, doc, .Unsupported_Version)
		delete(doc)
	}
	// A later version is refused as such even when the rest of it is
	// laid out in a way this reader cannot follow.
	future := [?]u8{'V', 'I', 'S', 'I', 'D', 'E', 'C', 'K', 11, 0, 0, 0, 0xff, 0xff}
	expect_rejected(t, &f, future[:], .Unsupported_Version)
}

@(test)
test_other_bad_documents_are_refused :: proc(t: ^testing.T) {
	f: Fixture
	open_deck(t, &f)
	defer deck.destroy(&f.d)

	expect_rejected(t, &f, nil, .Truncated)
	not_a_deck := [?]u8{'P', 'K', 3, 4, 0, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0}
	expect_rejected(t, &f, not_a_deck[:], .Not_A_Deck)

	empty := build_doc(nil)
	defer delete(empty)
	expect_rejected(t, &f, empty, .Unsupported_Slide_Count)
	too_many := one_too_many()
	defer delete(too_many)
	expect_rejected(t, &f, too_many, .Unsupported_Slide_Count)

	bad_text := build_doc({{1, 2, "A"}, {3, 4, "\xff\xfe"}})
	defer delete(bad_text)
	expect_rejected(t, &f, bad_text, .Invalid_Text)

	// A whole, valid document followed by anything is not that document.
	trailing := make([]u8, len(scenario.GOLDEN) + 1)
	defer delete(trailing)
	golden := scenario.GOLDEN
	copy(trailing, golden[:])
	expect_rejected(t, &f, trailing, .Corrupt)

	// A length that runs past the end, and a slide count no file holds.
	long := build_doc({{1, 2, "A"}, {3, 4, "B"}})
	defer delete(long)
	deck.put_u32(long, deck.FORMAT_HEADER_SIZE + 16, max(u32))
	expect_rejected(t, &f, long, .Truncated)
	many := build_doc({{1, 2, "A"}, {3, 4, "B"}})
	defer delete(many)
	deck.put_u32(many, len(deck.FORMAT_MAGIC) + 4, max(u32))
	expect_rejected(t, &f, many, .Truncated)
}

// --- Allocation failure ---

@(test)
test_load_alloc_failure_leaves_open_deck_intact :: proc(t: ^testing.T) {
	golden := scenario.GOLDEN
	// Fail the first allocation, then the second.
	for allowed in 0 ..< 2 {
		state := Fail_State{backing = context.allocator, allowed = -1}
		allocator := mem.Allocator{procedure = fail_allocator_proc, data = &state}
		d: deck.Deck
		testing.expect_value(t, deck.init(&d, {FIRST, SECOND}, allocator), deck.Error.None)
		order := first_two(&d)
		found, _ := deck.find_title(&d, order[0], deck.ROLE_TITLE)
		edit(t, &d, found.object.id, "Committed", PERSON)
		before := scenario.state_of(&d)

		state.allowed = allowed
		testing.expect_value(t, deck.load(&d, golden[:]), deck.Codec_Error.Alloc_Failed)
		state.allowed = -1

		testing.expect(t, scenario.state_of(&d) == before)
		testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
		testing.expect_value(t, text_of(t, &d, found.object.id), FIRST)
		deck.destroy(&d)
	}
}

@(test)
test_fresh_load_and_save_alloc_failure :: proc(t: ^testing.T) {
	golden := scenario.GOLDEN
	state := Fail_State{backing = context.allocator, allowed = 1}
	allocator := mem.Allocator{procedure = fail_allocator_proc, data = &state}

	d: deck.Deck
	testing.expect_value(t, deck.load(&d, golden[:], allocator), deck.Codec_Error.Alloc_Failed)
	zeroed: deck.Deck
	testing.expect(t, mem.compare_ptrs(&d, &zeroed, size_of(deck.Deck)) == 0, "a failed load left something in a zeroed deck")

	state.allowed = -1
	testing.expect_value(t, deck.load(&d, golden[:], allocator), deck.Codec_Error.None)
	defer deck.destroy(&d)
	state.failing = true
	data, err := deck.save(&d, allocator)
	state.failing = false
	testing.expect_value(t, err, deck.Codec_Error.Alloc_Failed)
	testing.expect(t, data == nil)
}

@(test)
test_load_does_not_keep_the_callers_bytes :: proc(t: ^testing.T) {
	doc := build_doc({{1, 2, "Kept"}, {3, 4, "Also kept"}})
	d: deck.Deck
	testing.expect_value(t, deck.load(&d, doc), deck.Codec_Error.None)
	defer deck.destroy(&d)
	mem.set(raw_data(doc), 'x', len(doc))
	delete(doc)
	testing.expect_value(t, text_of(t, &d, 2), "Kept")
	testing.expect_value(t, text_of(t, &d, 4), "Also kept")
}

// The capacity is a reader limit. A 200-record v2 document uses the same
// layout as the older fixtures, even when its order differs from ID order.
@(test)
test_200_slide_v2_round_trip_and_201_refusal :: proc(t: ^testing.T) {
	slides: [201]Doc_Slide_V2
	for &slide, i in slides {
		id := u64(3 * (len(slides) - i))
		slide = {id, id - 1, "Title", id - 2, "Body\n第二行"}
	}
	full := build_doc_v2(slides[:200], 2)
	defer delete(full)
	over := build_doc_v2(slides[:], 2)
	defer delete(over)
	d: deck.Deck
	defer deck.destroy(&d)
	if !testing.expect_value(t, deck.load(&d, full), deck.Codec_Error.None) {
		return
	}
	testing.expect_value(t, deck.slide_count(&d), 200)
	_, err := deck.add_slide(&d, "201", PERSON)
	testing.expect_value(t, err, deck.Error.Deck_Full)
	revision := d.revision
	testing.expect_value(t, deck.load(&d, over), deck.Codec_Error.Unsupported_Slide_Count)
	testing.expect_value(t, d.revision, revision)
	saved, save_err := deck.save(&d)
	defer delete(saved)
	testing.expect_value(t, save_err, deck.Codec_Error.None)
	note_order: [200]int
	for &index, i in note_order {
		index = i
	}
	expected := scenario.default_v10(full, note_order[:])
	defer delete(expected)
	testing.expect_value(t, string(saved), string(expected))
}
