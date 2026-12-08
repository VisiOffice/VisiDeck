package deck_test

import "core:hash"
import "core:testing"
import "core:time"
import deck "../../deck"
import scenario "../codec_scenario"

@(private = "file")
v10_reseal :: proc(doc: []u8) {
	end := len(doc) - deck.FORMAT_CHECKSUM_SIZE
	deck.put_u32(doc, end, hash.crc32(doc[:end]))
}

@(private = "file")
find_section :: proc(doc: []u8, tag: [4]u8) -> (hdr_at: int, payload: []u8, ok: bool) {
	at := deck.FORMAT_HEADER_SIZE
	end := len(doc) - deck.FORMAT_CHECKSUM_SIZE
	for at + 8 <= end {
		t := [4]u8{doc[at], doc[at + 1], doc[at + 2], doc[at + 3]}
		n := int(deck.get_u32(doc, at + 4))
		if at + 8 + n > end { return 0, nil, false }
		if t == tag { return at, doc[at + 8 : at + 8 + n], true }
		at += 8 + n
	}
	return 0, nil, false
}

@(private = "file")
insert_section :: proc(base: []u8, tag: [4]u8, payload: []u8) -> []u8 {
	out := make([]u8, len(base) + 8 + len(payload))
	body_end := len(base) - deck.FORMAT_CHECKSUM_SIZE
	p := copy(out, base[:body_end])
	t := tag
	p += copy(out[p:], t[:])
	p = deck.put_u32(out, p, u32(len(payload)))
	p += copy(out[p:], payload)
	deck.put_u32(out, p, hash.crc32(out[:p]))
	return out
}

@(private = "file")
replace_section :: proc(base: []u8, tag: [4]u8, new_payload: []u8) -> []u8 {
	hdr_at, old_payload, ok := find_section(base, tag)
	assert(ok)
	body_end := len(base) - deck.FORMAT_CHECKSUM_SIZE
	old_end := hdr_at + 8 + len(old_payload)
	out := make([]u8, len(base) - len(old_payload) + len(new_payload))
	p := copy(out, base[:hdr_at + 4])
	p = deck.put_u32(out, p, u32(len(new_payload)))
	p += copy(out[p:], new_payload)
	p += copy(out[p:], base[old_end:body_end])
	deck.put_u32(out, p, hash.crc32(out[:p]))
	return out
}

@(private = "file")
remove_section :: proc(base: []u8, tag: [4]u8) -> []u8 {
	hdr_at, old_payload, ok := find_section(base, tag)
	assert(ok)
	body_end := len(base) - deck.FORMAT_CHECKSUM_SIZE
	old_end := hdr_at + 8 + len(old_payload)
	out := make([]u8, len(base) - (8 + len(old_payload)))
	p := copy(out, base[:hdr_at])
	p += copy(out[p:], base[old_end:body_end])
	deck.put_u32(out, p, hash.crc32(out[:p]))
	return out
}

@(private = "file")
make_small_v10 :: proc(t: ^testing.T) -> []u8 {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Hi", "Bye"}), deck.Error.None)
	defer deck.destroy(&d)
	data, err := deck.save(&d)
	testing.expect_value(t, err, deck.Codec_Error.None)
	return data
}

@(test)
test_v10_truncation_at_every_byte :: proc(t: ^testing.T) {
	small := make_small_v10(t)
	defer delete(small)

	f: Fixture
	open_deck(t, &f)
	defer deck.destroy(&f.d)

	// Every prefix of a valid v10 document must be refused without crashing, leaking,
	// or mutating the open deck.
	for cut in 0 ..< len(small) {
		before := scenario.state_of(&f.d)
		err := deck.load(&f.d, small[:cut])
		if err == .None || scenario.state_of(&f.d) != before {
			testing.expectf(t, false, "v10 cut at %d/%d gave %v", cut, len(small), err)
			break
		}
		// Fresh zeroed deck must also refuse cleanly without leaking.
		fresh: deck.Deck
		ferr := deck.load(&fresh, small[:cut])
		if ferr == .None {
			deck.destroy(&fresh)
			testing.expectf(t, false, "fresh v10 cut at %d/%d accepted", cut, len(small))
			break
		}
	}

	// Trailing bytes appended to a valid v10 document must return .Corrupt.
	for extra in ([?]int{1, 2, 4, 8, 17}) {
		trailing := make([]u8, len(small) + extra)
		copy(trailing, small)
		expect_rejected(t, &f, trailing, .Corrupt)
		delete(trailing)
	}
}

@(test)
test_v10_section_tags_critical_ancillary_duplicates_missing :: proc(t: ^testing.T) {
	small := make_small_v10(t)
	defer delete(small)

	f: Fixture
	open_deck(t, &f)
	defer deck.destroy(&f.d)

	// 1. Unknown ancillary section (lowercase first byte) is accepted and preserved verbatim on re-save!
	anc_payload := [?]u8{0xde, 0xad, 0xbe, 0xef, 1, 2, 3}
	with_anc := insert_section(small, {'x', 'e', 'x', 't'}, anc_payload[:])
	defer delete(with_anc)
	loaded: deck.Deck
	testing.expect_value(t, deck.load(&loaded, with_anc), deck.Codec_Error.None)
	resaved, rerr := deck.save(&loaded)
	testing.expect_value(t, rerr, deck.Codec_Error.None)
	testing.expect_value(t, string(resaved), string(with_anc))
	delete(resaved)
	deck.destroy(&loaded)

	// 2. Flipping the ancillary tag's first byte to uppercase makes it critical -> .Unsupported_Version.
	flipped_crit := make([]u8, len(with_anc))
	defer delete(flipped_crit)
	copy(flipped_crit, with_anc)
	hdr_at, _, ok := find_section(flipped_crit, {'x', 'e', 'x', 't'})
	testing.expect(t, ok)
	flipped_crit[hdr_at] = 'X'
	v10_reseal(flipped_crit)
	expect_rejected(t, &f, flipped_crit, .Unsupported_Version)

	// 3. Flipping the tag to a non-letter first byte or non-ASCII-alnum -> .Corrupt.
	bad_tag := make([]u8, len(with_anc))
	defer delete(bad_tag)
	copy(bad_tag, with_anc)
	bad_tag[hdr_at] = '9'
	v10_reseal(bad_tag)
	expect_rejected(t, &f, bad_tag, .Corrupt)

	bad_tag2 := make([]u8, len(with_anc))
	defer delete(bad_tag2)
	copy(bad_tag2, with_anc)
	bad_tag2[hdr_at + 1] = '-'
	v10_reseal(bad_tag2)
	expect_rejected(t, &f, bad_tag2, .Corrupt)

	// 4. Flipping a critical required tag ("MSTR" -> "mstr" ancillary) means MSTR is missing -> .Corrupt.
	mstr_at, mstr_payload, m_ok := find_section(small, deck.TAG_MSTR)
	testing.expect(t, m_ok)
	demoted := make([]u8, len(small))
	defer delete(demoted)
	copy(demoted, small)
	demoted[mstr_at] = 'm'
	v10_reseal(demoted)
	expect_rejected(t, &f, demoted, .Corrupt)

	// 5. Missing MSTR or missing SLDS -> .Corrupt.
	no_mstr := remove_section(small, deck.TAG_MSTR)
	defer delete(no_mstr)
	expect_rejected(t, &f, no_mstr, .Corrupt)

	no_slds := remove_section(small, deck.TAG_SLDS)
	defer delete(no_slds)
	expect_rejected(t, &f, no_slds, .Corrupt)

	// 6. Duplicate known section -> .Corrupt.
	dup_mstr := insert_section(small, deck.TAG_MSTR, mstr_payload)
	defer delete(dup_mstr)
	expect_rejected(t, &f, dup_mstr, .Corrupt)
}

@(test)
test_v10_ext_block_unknown_critical_and_ancillary_and_corrupt :: proc(t: ^testing.T) {
	small := make_small_v10(t)
	defer delete(small)

	f: Fixture
	open_deck(t, &f)
	defer deck.destroy(&f.d)

	// Append an Ext_Block onto Master 0 in MSTR (set MSTR_FLAG_EXT at payload offset 9: master_count[0], id[1..9], flags[9]).
	_, mstr_payload, ok := find_section(small, deck.TAG_MSTR)
	testing.expect(t, ok)

	make_master_ext :: proc(base, mstr_payload, ext_body: []u8) -> []u8 {
		new_mstr := make([]u8, len(mstr_payload) + 4 + len(ext_body))
		defer delete(new_mstr)
		copy(new_mstr, mstr_payload)
		new_mstr[9] |= deck.MSTR_FLAG_EXT
		p := deck.put_u32(new_mstr, len(mstr_payload), u32(len(ext_body)))
		copy(new_mstr[p:], ext_body)
		return replace_section(base, deck.TAG_MSTR, new_mstr)
	}

	// Non-critical unknown sub-tag (0x33, len 2, payload {0xAA, 0xBB}) -> accepted & preserved verbatim on re-save!
	ok_ext := [?]u8{0x33, 2, 0, 0xAA, 0xBB}
	doc_ok := make_master_ext(small, mstr_payload, ok_ext[:])
	defer delete(doc_ok)
	loaded: deck.Deck
	testing.expect_value(t, deck.load(&loaded, doc_ok), deck.Codec_Error.None)
	resaved_ext, rerr_ext := deck.save(&loaded)
	testing.expect_value(t, rerr_ext, deck.Codec_Error.None)
	testing.expect_value(t, string(resaved_ext), string(doc_ok))
	delete(resaved_ext)
	deck.destroy(&loaded)

	// Critical unknown sub-tag (0x81, len 1, payload {0x01}) -> .Unsupported_Version!
	crit_ext := [?]u8{0x81, 1, 0, 0x01}
	doc_crit := make_master_ext(small, mstr_payload, crit_ext[:])
	defer delete(doc_crit)
	expect_rejected(t, &f, doc_crit, .Unsupported_Version)

	// sub_tag == 0x00 -> .Corrupt!
	zero_tag := [?]u8{0x00, 1, 0, 0x01}
	doc_zero := make_master_ext(small, mstr_payload, zero_tag[:])
	defer delete(doc_zero)
	expect_rejected(t, &f, doc_zero, .Corrupt)

	// Empty Ext_Block (byte_len == 0) -> .Corrupt!
	doc_empty := make_master_ext(small, mstr_payload, nil)
	defer delete(doc_empty)
	expect_rejected(t, &f, doc_empty, .Corrupt)

	// Truncated sub-entry (claims sub_len = 10, only 2 bytes left) -> .Corrupt!
	trunc_ext := [?]u8{0x33, 10, 0, 0xAA, 0xBB}
	doc_trunc := make_master_ext(small, mstr_payload, trunc_ext[:])
	defer delete(doc_trunc)
	expect_rejected(t, &f, doc_trunc, .Corrupt)
}

@(test)
test_v10_out_of_range_enums_and_reserved_bits :: proc(t: ^testing.T) {
	small := make_small_v10(t)
	defer delete(small)

	f: Fixture
	open_deck(t, &f)
	defer deck.destroy(&f.d)

	mstr_at, mstr_payload, ok_m := find_section(small, deck.TAG_MSTR)
	slds_at, _, ok_s := find_section(small, deck.TAG_SLDS)
	testing.expect(t, ok_m && ok_s)

	// 1. Out-of-range master_count (0 -> .Corrupt, 9 -> .Document_Too_Large).
	{
		d0 := make([]u8, len(small)); defer delete(d0); copy(d0, small)
		d0[mstr_at + 8] = 0
		v10_reseal(d0)
		expect_rejected(t, &f, d0, .Corrupt)

		d9 := make([]u8, len(small)); defer delete(d9); copy(d9, small)
		d9[mstr_at + 8] = 9
		v10_reseal(d9)
		expect_rejected(t, &f, d9, .Document_Too_Large)
	}

	// 2. Non-zero reserved flag bit on Master (payload[9]).
	{
		d1 := make([]u8, len(small)); defer delete(d1); copy(d1, small)
		d1[mstr_at + 8 + 9] = 0x80
		v10_reseal(d1)
		expect_rejected(t, &f, d1, .Corrupt)
	}

	// 3. Out-of-range theme_hint on Master (payload[10]: 5 is invalid, only 0..4 or 255 valid).
	{
		d1 := make([]u8, len(small)); defer delete(d1); copy(d1, small)
		d1[mstr_at + 8 + 10] = 5
		v10_reseal(d1)
		expect_rejected(t, &f, d1, .Corrupt)
	}

	// 4. Out-of-range color_map Scheme_Slot (12 is invalid).
	// Offset in MSTR payload: count(1) + id(8) + flags(1) + hint(1) + name(1+12) + colors(36) = 60.
	{
		d1 := make([]u8, len(small)); defer delete(d1); copy(d1, small)
		d1[mstr_at + 8 + 60] = 12
		v10_reseal(d1)
		expect_rejected(t, &f, d1, .Corrupt)
	}

	// 5. Invalid font index on Master (major_font = 1 when no FONT section exists).
	// Offset: 60 + 12 = 72.
	{
		d1 := make([]u8, len(small)); defer delete(d1); copy(d1, small)
		d1[mstr_at + 8 + 72] = 1
		v10_reseal(d1)
		expect_rejected(t, &f, d1, .Corrupt)
	}

	// 6. Background.Inherit (0) on Master (forbidden) and invalid Background_Kind (3).
	// Offset: 72 + 2 = 74.
	{
		for bad_bg in ([?]u8{0, 3, 255}) {
			d1 := make([]u8, len(small)); defer delete(d1); copy(d1, small)
			d1[mstr_at + 8 + 74] = bad_bg
			v10_reseal(d1)
			expect_rejected(t, &f, d1, .Corrupt)
		}
	}

	// 7. Unknown layout_id on Slide 0 (SLDS payload[8..16]).
	{
		d1 := make([]u8, len(small)); defer delete(d1); copy(d1, small)
		deck.put_u64(d1, slds_at + 8 + 8, 0xDEAD_BEEF)
		v10_reseal(d1)
		expect_rejected(t, &f, d1, .Corrupt)
	}

	// 8. Reserved flag bit on Slide 0 (SLDS payload[16]).
	{
		d1 := make([]u8, len(small)); defer delete(d1); copy(d1, small)
		d1[slds_at + 8 + 16] = 0x80
		v10_reseal(d1)
		expect_rejected(t, &f, d1, .Corrupt)
	}

	// 9. Out-of-range SLSZ dimensions (0 or > MAX_SLIDE_DIM_EMU).
	{
		bad_slsz: [8]u8
		deck.put_i32(bad_slsz[:], 0, 100) // < 1 inch
		deck.put_i32(bad_slsz[:], 4, deck.SLIDE_HEIGHT_EMU)
		doc := insert_section(small, deck.TAG_SLSZ, bad_slsz[:])
		expect_rejected(t, &f, doc, .Corrupt)
		delete(doc)
	}

	// 10. Out-of-range gude grid_spacing, guide orientation, guide position, and > MAX_GUIDES.
	{
		bad_sp: [5]u8
		deck.put_i32(bad_sp[:], 0, 100) // non-zero below MIN_GRID_SPACING_EMU
		doc := insert_section(small, deck.TAG_GUDE, bad_sp[:])
		expect_rejected(t, &f, doc, .Corrupt)
		delete(doc)

		bad_ori: [10]u8
		deck.put_i32(bad_ori[:], 0, 0)
		bad_ori[4] = 1
		bad_ori[5] = 2 // invalid orientation
		doc2 := insert_section(small, deck.TAG_GUDE, bad_ori[:])
		expect_rejected(t, &f, doc2, .Corrupt)
		delete(doc2)

		bad_pos: [10]u8
		deck.put_i32(bad_pos[:], 0, 0)
		bad_pos[4] = 1
		bad_pos[5] = 0 // vertical
		deck.put_i32(bad_pos[:], 6, deck.SLIDE_WIDTH_EMU + 1)
		doc3 := insert_section(small, deck.TAG_GUDE, bad_pos[:])
		expect_rejected(t, &f, doc3, .Corrupt)
		delete(doc3)

		too_many: [5]u8
		too_many[4] = deck.MAX_GUIDES + 1
		doc4 := insert_section(small, deck.TAG_GUDE, too_many[:])
		expect_rejected(t, &f, doc4, .Document_Too_Large)
		delete(doc4)
	}

	// 11. Out-of-range HDRF date_format (5) and reserved flags (0x80).
	{
		bad_df := [?]u8{0x01, 5, 0, 0, 0, 0}
		doc := insert_section(small, deck.TAG_HDRF, bad_df[:])
		expect_rejected(t, &f, doc, .Corrupt)
		delete(doc)

		bad_fl := [?]u8{0x80, 0, 0, 0, 0, 0}
		doc2 := insert_section(small, deck.TAG_HDRF, bad_fl[:])
		expect_rejected(t, &f, doc2, .Corrupt)
		delete(doc2)
	}

	// 12. Unreferenced / empty ASET section -> .Corrupt.
	{
		doc := insert_section(small, deck.TAG_ASET, nil)
		expect_rejected(t, &f, doc, .Corrupt)
		delete(doc)

		png := #load("../fixtures/shape-tile.png", []u8)
		h := deck.picture_hash(png)
		aset := make([]u8, 36 + len(png))
		defer delete(aset)
		copy(aset[:32], h[:])
		deck.put_u32(aset, 32, u32(len(png)))
		copy(aset[36:], png)
		doc2 := insert_section(small, deck.TAG_ASET, aset)
		expect_rejected(t, &f, doc2, .Corrupt)
		delete(doc2)
	}

	_ = mstr_payload
}

@(test)
test_v10_duplicate_and_zero_ids_across_entities :: proc(t: ^testing.T) {
	small := make_small_v10(t)
	defer delete(small)

	f: Fixture
	open_deck(t, &f)
	defer deck.destroy(&f.d)

	mstr_at, _, ok_m := find_section(small, deck.TAG_MSTR)
	slds_at, _, ok_s := find_section(small, deck.TAG_SLDS)
	testing.expect(t, ok_m && ok_s)

	// Master ID = 0 -> .Invalid_Id.
	{
		d1 := make([]u8, len(small)); defer delete(d1); copy(d1, small)
		deck.put_u64(d1, mstr_at + 8 + 1, 0)
		v10_reseal(d1)
		expect_rejected(t, &f, d1, .Invalid_Id)
	}

	// Slide 0 ID = 0 -> .Invalid_Id.
	{
		d1 := make([]u8, len(small)); defer delete(d1); copy(d1, small)
		deck.put_u64(d1, slds_at + 8, 0)
		v10_reseal(d1)
		expect_rejected(t, &f, d1, .Invalid_Id)
	}

	// Slide 0 ID == Master 0 ID -> .Duplicate_Id!
	{
		master_id := deck.get_u64(small, mstr_at + 8 + 1)
		d1 := make([]u8, len(small)); defer delete(d1); copy(d1, small)
		deck.put_u64(d1, slds_at + 8, master_id)
		v10_reseal(d1)
		expect_rejected(t, &f, d1, .Duplicate_Id)
	}

	// Slide 0 notes_id == Slide 0 ID -> .Duplicate_Id!
	// Slide 0: id(8) + layout_id(8) + flags(1) + bg(1) = 18 -> notes_id at slds_at + 8 + 18.
	{
		slide0_id := deck.get_u64(small, slds_at + 8)
		d1 := make([]u8, len(small)); defer delete(d1); copy(d1, small)
		deck.put_u64(d1, slds_at + 8 + 18, slide0_id)
		v10_reseal(d1)
		expect_rejected(t, &f, d1, .Duplicate_Id)
	}
}

@(test)
test_v10_single_byte_bit_flips_never_crash_or_leak :: proc(t: ^testing.T) {
	small := make_small_v10(t)
	defer delete(small)

	f: Fixture
	open_deck(t, &f)
	defer deck.destroy(&f.d)
	before := scenario.state_of(&f.d)

	// 1. Flip a bit in every byte WITHOUT resealing CRC: every single flip must be rejected!
	buf := make([]u8, len(small))
	defer delete(buf)
	for i in 0 ..< len(small) {
		copy(buf, small)
		buf[i] ~= 0x01
		err := deck.load(&f.d, buf)
		if err == .None {
			testing.expectf(t, false, "unresealed bit flip at byte %d was accepted", i)
			break
		}
	}
	testing.expect(t, scenario.state_of(&f.d) == before)

	// 2. Flip a high bit in every payload byte WITH resealed CRC:
	//    Some flips (e.g. valid ASCII char in title text or color byte) may remain valid documents,
	//    so test against a fresh deck — nothing may crash or leak!
	for i in deck.FORMAT_HEADER_SIZE ..< len(small) - deck.FORMAT_CHECKSUM_SIZE {
		copy(buf, small)
		buf[i] ~= 0x80
		v10_reseal(buf)
		fresh: deck.Deck
		if deck.load(&fresh, buf) == .None {
			deck.destroy(&fresh)
		}
	}
}

@(test)
test_v10_many_ancillary_sections_linear_time :: proc(t: ^testing.T) {
	small := make_small_v10(t)
	defer delete(small)

	// 400,000 empty ancillary sections ("zzzz", 8 B each) -> ~3.2 MB.
	// A quadratic CRC scan would take minutes/hours; linear running CRC takes tens of ms.
	count :: 400_000
	body_end := len(small) - deck.FORMAT_CHECKSUM_SIZE
	doc := make([]u8, len(small) + 8 * count)
	defer delete(doc)
	p := copy(doc, small[:body_end])
	for _ in 0 ..< count {
		doc[p], doc[p + 1], doc[p + 2], doc[p + 3] = 'z', 'z', 'z', 'z'
		p = deck.put_u32(doc, p + 4, 0)
	}
	deck.put_u32(doc, p, hash.crc32(doc[:p]))

	start := time.now()
	_, err := deck.prepare_load(doc)
	elapsed := time.since(start)
	testing.expect_value(t, err, deck.Codec_Error.None)
	testing.expectf(t, elapsed < 1 * time.Second, "prepare_load of %d ancillary sections (%d bytes) took %v", count, len(doc), elapsed)

	// Appending trailing bytes after the valid CRC must still report .Corrupt quickly.
	trailing := make([]u8, len(doc) + 5)
	defer delete(trailing)
	copy(trailing, doc)
	trailing[len(doc)] = 0xFF
	t_start := time.now()
	_, terr := deck.prepare_load(trailing)
	t_elapsed := time.since(t_start)
	testing.expect_value(t, terr, deck.Codec_Error.Corrupt)
	testing.expectf(t, t_elapsed < 1 * time.Second, "trailing-byte check took %v", t_elapsed)
}
