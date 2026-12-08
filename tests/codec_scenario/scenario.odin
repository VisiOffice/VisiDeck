// Package codec_scenario is the save and load acceptance run, written
// without the test runner so the same code runs natively and as
// js_wasm32. run reports the first check that failed.
package codec_scenario

import "core:hash"
import "dagda:dagda"
import deck "../../deck"

FIRST :: "Quarterly results"
SECOND :: "Next steps"

// "Résumé — Q4 café" with precomposed accents and an em dash.
EDITED :: "Résumé — Q4 café"
RENAMED :: "Renamed after reopening"

PERSON :: deck.Actor{author = deck.Author_Id(1), origin = .Human}

// The version 2 document for the edited, reordered deck, built by hand
// from the layout in deck/codec.odin. Slide 3 comes first. Both bodies
// are empty; init numbered them from the top of the ID space.
GOLDEN := [?]u8 {
	// "VISIDECK"
	0x56, 0x49, 0x53, 0x49, 0x44, 0x45, 0x43, 0x4b,
	// format version 2, two slides
	0x02, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00,
	// slide 3, title 4, 21 bytes
	0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x15, 0x00, 0x00, 0x00,
	0x52, 0xc3, 0xa9, 0x73, 0x75, 0x6d, 0xc3, 0xa9, 0x20, 0xe2, 0x80, 0x94,
	0x20, 0x51, 0x34, 0x20, 0x63, 0x61, 0x66, 0xc3, 0xa9,
	// body 18446744073709551614, 0 bytes
	0xfe, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0x00, 0x00, 0x00, 0x00,
	// slide 1, title 2, 17 bytes
	0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x11, 0x00, 0x00, 0x00,
	0x51, 0x75, 0x61, 0x72, 0x74, 0x65, 0x72, 0x6c, 0x79, 0x20, 0x72, 0x65,
	0x73, 0x75, 0x6c, 0x74, 0x73,
	// body 18446744073709551615, 0 bytes
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0x00, 0x00, 0x00, 0x00,
	// CRC-32
	0x0e, 0xb3, 0xac, 0x44,
}

// The same deck as a version 1 document, as it was written before
// slides had bodies. It must still open, with the same IDs and titles.
GOLDEN_V1 := [?]u8 {
	0x56, 0x49, 0x53, 0x49, 0x44, 0x45, 0x43, 0x4b,
	0x01, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00,
	0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x15, 0x00, 0x00, 0x00,
	0x52, 0xc3, 0xa9, 0x73, 0x75, 0x6d, 0xc3, 0xa9, 0x20, 0xe2, 0x80, 0x94,
	0x20, 0x51, 0x34, 0x20, 0x63, 0x61, 0x66, 0xc3, 0xa9,
	0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x11, 0x00, 0x00, 0x00,
	0x51, 0x75, 0x61, 0x72, 0x74, 0x65, 0x72, 0x6c, 0x79, 0x20, 0x72, 0x65,
	0x73, 0x75, 0x6c, 0x74, 0x73,
	0xb6, 0x5c, 0xeb, 0x8e,
}

GOLDEN_VERSION_OFFSET :: 8
GOLDEN_SECOND_TITLE_ID_OFFSET :: 16 + 20 + 21 + 12 + 8

Outcome :: enum i32 {
	Passed,
	Setup_Failed,
	Save_Failed,
	Saved_Bytes_Differ,
	Load_Failed,
	Order_Not_Preserved,
	Slide_Ids_Not_Preserved,
	Title_Ids_Not_Preserved,
	Text_Not_Preserved,
	History_Not_Empty_After_Load,
	Rename_After_Load_Failed,
	Undo_After_Load_Failed,
	Truncated_Accepted,
	Duplicate_Id_Accepted,
	Unsupported_Version_Accepted,
	Rejected_Load_Changed_Deck,
	Size_Limit_Not_Enforced,
	Version_1_Not_Opened,
}

// reseal recomputes a document's checksum after a test has altered it,
// so the document is refused for what was altered and not for the sum.
reseal :: proc(doc: []u8) {
	body := len(doc) - deck.FORMAT_CHECKSUM_SIZE
	deck.put_u32(doc, body, hash.crc32(doc[:body]))
}

// State is everything a rejected load must leave alone.
State :: struct {
	order:     [deck.SLIDE_COUNT]deck.Slide_Id,
	titles:    [deck.SLIDE_COUNT]dagda.Object_Id,
	revisions: [deck.SLIDE_COUNT]dagda.Revision,
	texts:     [deck.SLIDE_COUNT][64]u8,
	lengths:   [deck.SLIDE_COUNT]int,
	deck_rev:  dagda.Revision,
	history:   int,
}

state_of :: proc(d: ^deck.Deck) -> (s: State) {
	s.order = first_two(d)
	for slide, i in s.order {
		snap, _ := deck.find_title(d, slide, deck.ROLE_TITLE)
		s.titles[i] = snap.object.id
		s.revisions[i] = snap.revision
		s.lengths[i] = copy(s.texts[i][:], snap.text)
	}
	s.deck_rev = d.revision
	s.history = deck.history_len(d)
	return
}

// sizes_are_limited checks the size limits of the target it runs on,
// from lengths alone. Where int is 32 bits the total runs out before a
// single title does; where it is 64 bits only the title limit can be
// reached.
sizes_are_limited :: proc() -> bool {
	overhead := deck.FORMAT_HEADER_SIZE + deck.v10_default_mstr_section_size() + 8 + deck.FORMAT_CHECKSUM_SIZE + deck.SLIDE_COUNT * deck.FORMAT_V10_SLIDE_FIXED_SIZE
	when size_of(int) == 4 {
		largest := max(int) - overhead
		if size, err := deck.document_size({largest, 0}); err != .None || size != max(int) {
			return false
		}
		if _, err := deck.document_size({largest + 1, 0}); err != .Document_Too_Large {
			return false
		}
		if _, err := deck.document_size({largest, 1}); err != .Document_Too_Large {
			return false
		}
		// Two titles the format allows, and no buffer here can hold.
		if _, err := deck.document_size({1 << 30, 1 << 30}); err != .Document_Too_Large {
			return false
		}
		if _, err := deck.document_size({max(int), max(int)}); err != .Document_Too_Large {
			return false
		}
	} else {
		longest := int(max(u32))
		if size, err := deck.document_size({longest, longest}); err != .None || size != overhead + 2 * longest {
			return false
		}
		if _, err := deck.document_size({longest + 1, 0}); err != .Text_Too_Long {
			return false
		}
		if _, err := deck.document_size({0, max(int)}); err != .Text_Too_Long {
			return false
		}
	}
	return true
}

run :: proc() -> Outcome {
	if !sizes_are_limited() {
		return .Size_Limit_Not_Enforced
	}
	// Edit a title, reorder the slides and save.
	original: deck.Deck
	if deck.init(&original, {FIRST, SECOND}) != .None {
		return .Setup_Failed
	}
	defer deck.destroy(&original)
	slides := first_two(&original)
	a, _ := deck.find_title(&original, slides[0], deck.ROLE_TITLE)
	b, _ := deck.find_title(&original, slides[1], deck.ROLE_TITLE)
	a_id, b_id := a.object.id, b.object.id
	if res := deck.commit(&original, deck.target_of(b), EDITED, PERSON); res.err != .None || !res.changed {
		return .Setup_Failed
	}
	if deck.move_slide(&original, slides[1], 0, PERSON) != .None {
		return .Setup_Failed
	}
	data, save_err := deck.save(&original)
	if save_err != .None {
		return .Save_Failed
	}
	defer delete(data)
	expected_size, sz_err := deck.document_size({len(EDITED), len(FIRST)})
	if sz_err != .None || len(data) != expected_size || deck.get_u32(data, GOLDEN_VERSION_OFFSET) != deck.FORMAT_VERSION {
		return .Saved_Bytes_Differ
	}
	// Legacy v9 and v2 documents also load cleanly.
	{
		v9 := default_v9(GOLDEN[:], {1, 0}, true)
		defer delete(v9)
		from_v9: deck.Deck
		if deck.load(&from_v9, v9) != .None {
			return .Load_Failed
		}
		defer deck.destroy(&from_v9)
		v9_resaved, v9_err := deck.save(&from_v9)
		if v9_err != .None { return .Save_Failed }
		defer delete(v9_resaved)
		if string(v9_resaved) != string(data) {
			return .Saved_Bytes_Differ
		}
	}

	// The version 1 document of the same deck opens to the same slides,
	// titles and order, with an empty body on each slide whose ID is
	// none of the document's.
	{
		older: deck.Deck
		if deck.load(&older, GOLDEN_V1[:]) != .None {
			return .Version_1_Not_Opened
		}
		defer deck.destroy(&older)
		if first_two(&older) != ([deck.SLIDE_COUNT]deck.Slide_Id{slides[1], slides[0]}) {
			return .Version_1_Not_Opened
		}
		for slide, i in first_two(&older) {
			title, _ := deck.find_title(&older, slide, deck.ROLE_TITLE)
			body, body_err := deck.find_body(&older, slide)
			want_title := i == 0 ? b_id : a_id
			want_text := i == 0 ? EDITED : FIRST
			if title.object.id != want_title || title.text != want_text {
				return .Version_1_Not_Opened
			}
			if body_err != .None || body.text != "" || body.object.role != deck.ROLE_BODY || u64(body.object.id) != max(u64) - u64(i) {
				return .Version_1_Not_Opened
			}
		}
	}

	// Load into a fresh deck and discover both titles.
	reopened: deck.Deck
	if deck.load(&reopened, data) != .None {
		return .Load_Failed
	}
	defer deck.destroy(&reopened)
	// Saving an unmodified v10 deck is byte-identical.
	resaved, resave_err := deck.save(&reopened)
	if resave_err != .None { return .Save_Failed }
	defer delete(resaved)
	if string(resaved) != string(data) {
		return .Saved_Bytes_Differ
	}
	expected_order := [deck.SLIDE_COUNT]deck.Slide_Id{slides[1], slides[0]}
	if first_two(&reopened) != expected_order {
		return .Order_Not_Preserved
	}
	b2, b2_err := deck.find_title(&reopened, slides[1], deck.ROLE_TITLE)
	a2, a2_err := deck.find_title(&reopened, slides[0], deck.ROLE_TITLE)
	if b2_err != .None || a2_err != .None || b2.slide != slides[1] || a2.slide != slides[0] {
		return .Slide_Ids_Not_Preserved
	}
	if b2.object.id != b_id || a2.object.id != a_id || b2.object.role != deck.ROLE_TITLE {
		return .Title_Ids_Not_Preserved
	}
	if b2.text != EDITED || a2.text != FIRST {
		return .Text_Not_Preserved
	}
	if deck.history_len(&reopened) != 0 || deck.undo(&reopened, PERSON).err != .Nothing_To_Undo {
		return .History_Not_Empty_After_Load
	}

	// Rename the reloaded title by ID, then undo once.
	found, found_err := deck.snapshot(&reopened, b_id)
	if found_err != .None {
		return .Rename_After_Load_Failed
	}
	renamed := deck.commit(&reopened, deck.target_of(found), RENAMED, PERSON)
	after, _ := deck.snapshot(&reopened, b_id)
	if renamed.err != .None || !renamed.changed || after.text != RENAMED || after.revision != found.revision + 1 {
		return .Rename_After_Load_Failed
	}
	undone := deck.undo(&reopened, PERSON)
	restored, _ := deck.snapshot(&reopened, b_id)
	if undone.err != .None || undone.object != b_id || restored.text != EDITED || restored.revision != found.revision + 2 {
		return .Undo_After_Load_Failed
	}
	if deck.history_len(&reopened) != 0 {
		return .Undo_After_Load_Failed
	}

	// Documents that must be refused, tried against an open deck that
	// has an edit and an undo step of its own.
	if deck.commit(&reopened, deck.target_of(restored), RENAMED, PERSON).err != .None {
		return .Setup_Failed
	}
	before := state_of(&reopened)

	if deck.load(&reopened, data[:len(data) - 1]) != .Truncated {
		return .Truncated_Accepted
	}
	if deck.load(&reopened, data[:deck.FORMAT_HEADER_SIZE + 10]) != .Truncated {
		return .Truncated_Accepted
	}

	duplicate := GOLDEN
	deck.put_u64(duplicate[:], GOLDEN_SECOND_TITLE_ID_OFFSET, u64(b_id))
	reseal(duplicate[:])
	if deck.load(&reopened, duplicate[:]) != .Duplicate_Id {
		return .Duplicate_Id_Accepted
	}

	newer := GOLDEN
	deck.put_u32(newer[:], GOLDEN_VERSION_OFFSET, deck.FORMAT_VERSION + 1)
	reseal(newer[:])
	if deck.load(&reopened, newer[:]) != .Unsupported_Version {
		return .Unsupported_Version_Accepted
	}

	if state_of(&reopened) != before {
		return .Rejected_Load_Changed_Deck
	}
	// The open deck still works: its own undo step is still there.
	if deck.undo(&reopened, PERSON).err != .None {
		return .Rejected_Load_Changed_Deck
	}
	last, _ := deck.snapshot(&reopened, b_id)
	if last.text != EDITED {
		return .Rejected_Load_Changed_Deck
	}
	return .Passed
}

// first_two is the order of a two-slide deck as a value that can be
// kept and compared.
first_two :: proc(d: ^deck.Deck) -> [deck.SLIDE_COUNT]deck.Slide_Id {
	order, _ := deck.slide_order(d)
	return {order[0], order[1]}
}

// Extend a known v2 byte fixture independently of the production codec.
// note_order is each slide's original allocation index, before reordering.
default_v9 :: proc(v2: []u8, note_order: []int, first_is_title := false) -> []u8 {
	out := make([]u8, len(v2) + 1 + 49 * len(note_order))
	dst := copy(out[:16], v2[:16])
	deck.put_u32(out, 8, 9)
	src := 16
	for index in note_order {
		body := src + 20 + int(deck.get_u32(v2, src+16))
		end := body + 12 + int(deck.get_u32(v2, body+8))
		dst += copy(out[dst:], v2[src:end])
		src = end
		rects := [8]u32{727881, 909851, 10736239, 1213134, 727881, 2365612, 10736239, 3882030}
		if index == 0 && first_is_title {
			rects = {1524000, 2000250, 9144000, 1371600, 1524000, 3600450, 9144000, 914400}
		}
		for value in rects {
			dst = deck.put_u32(out, dst, value)
		}
		dst = deck.put_u64(out, dst, (u64(1)<<63) - u64(index))
		dst = deck.put_u32(out, dst, 0)
		out[dst] = u8(first_is_title && index == 0)
		dst += 1
		dst = deck.put_u32(out, dst, 0)
	}
	reseal(out)
	return out
}

// Migrate a known v2 byte fixture via its v9 upgrade to the canonical v10 bytes.
default_v10 :: proc(v2: []u8, note_order: []int, first_is_title := false) -> []u8 {
	v9 := default_v9(v2, note_order, first_is_title)
	defer delete(v9)
	d: deck.Deck
	if deck.load(&d, v9) != .None { return nil }
	defer deck.destroy(&d)
	out, err := deck.save(&d)
	if err != .None { return nil }
	return out
}
