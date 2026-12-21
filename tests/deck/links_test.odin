package deck_test

import "core:hash"
import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"

@(private = "file")
SITE :: "https://example.com/q3"

@(private = "file")
title_of :: proc(d: ^deck.Deck, index: int) -> ^deck.Field {
	return deck.title_field(deck.slide_by_id(d, d.order[index]))
}

@(private = "file")
link_text :: proc(f: ^deck.Field) -> (string, string) {
	spans: [dynamic]deck.Link_Span
	defer delete(spans)
	deck.text_links(f.format, &spans)
	if len(spans) != 1 { return "", "" }
	return string(f.text[spans[0].start:spans[0].end]), spans[0].url
}

@(test)
link_is_one_undo_step_and_round_trips :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Read the report today", "Second"}), deck.Error.None)
	defer deck.destroy(&d)
	f := title_of(&d, 0)
	plain, _ := deck.save(&d)
	defer delete(plain)

	start := deck.history_len(&d)
	res := deck.set_link(&d, {f.info.id, f.revision}, 9, 15, SITE, PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, res.changed)
	testing.expect_value(t, deck.history_len(&d), start + 1)
	text, url := link_text(f)
	testing.expect_value(t, text, "report")
	testing.expect_value(t, url, SITE)
	// The same link again changes nothing.
	testing.expect(t, !deck.set_link(&d, {f.info.id, f.revision}, 9, 15, SITE, PERSON).changed)

	// At a caret inside the link, a new URL retargets the whole link.
	other := "https://example.org/"
	testing.expect(t, deck.set_link(&d, {f.info.id, f.revision}, 11, 11, other, PERSON).changed)
	text, url = link_text(f)
	testing.expect_value(t, text, "report")
	testing.expect_value(t, url, other)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	_, url = link_text(f)
	testing.expect_value(t, url, SITE)

	// Bold over part of the link keeps the link on every character.
	testing.expect(t, deck.edit_format(&d, {f.info.id, f.revision}, {start = 5, end = 11, bit = deck.BOLD, enabled = true}, PERSON).changed)
	text, url = link_text(f)
	testing.expect_value(t, text, "report")
	// Clear Formatting takes the bold off and leaves the link.
	testing.expect(t, deck.edit_format(&d, {f.info.id, f.revision}, {start = 0, end = len(f.text), property = .Clear}, PERSON).changed)
	text, url = link_text(f)
	testing.expect_value(t, text, "report")
	testing.expect_value(t, deck.style_at(f.format, 10), 0)

	// Save and open: the link comes back on the same characters and the
	// bytes are stable.
	linked, e := deck.save(&d)
	defer delete(linked)
	testing.expect_value(t, e, deck.Codec_Error.None)
	// One sub-tag (3 + crc 4 + start, end, length 10 + URL) in a new
	// Ext_Block (4); the formatting record carries no link-only run.
	testing.expect_value(t, len(linked), len(plain) + 4 + 3 + 4 + 10 + len(SITE))
	re: deck.Deck
	testing.expect_value(t, deck.load(&re, linked), deck.Codec_Error.None)
	defer deck.destroy(&re)
	text, url = link_text(title_of(&re, 0))
	testing.expect_value(t, text, "report")
	testing.expect_value(t, url, SITE)
	again, _ := deck.save(&re)
	defer delete(again)
	testing.expect_value(t, string(again), string(linked))

	// Removing the link at a caret saves the deck as it was.
	g := title_of(&re, 0)
	testing.expect(t, deck.set_link(&re, {g.info.id, g.revision}, 12, 12, "", PERSON).changed)
	testing.expect_value(t, len(g.format.runs), 0)
	unlinked, _ := deck.save(&re)
	defer delete(unlinked)
	testing.expect_value(t, len(unlinked), len(plain))
}

@(test)
link_follows_its_characters_through_editing :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"See docs now", "Second"}), deck.Error.None)
	defer deck.destroy(&d)
	f := title_of(&d, 0)
	testing.expect(t, deck.set_link(&d, {f.info.id, f.revision}, 4, 8, SITE, PERSON).changed)

	type :: proc(t: ^testing.T, d: ^deck.Deck, f: ^deck.Field, at: int, s: string) {
		next := strings.concatenate({string(f.text[:at]), s, string(f.text[at:])}, context.temp_allocator)
		testing.expect(t, deck.commit(d, {f.info.id, f.revision}, next, PERSON, deck.Text_Splice{start = at, end = at}).changed)
	}
	// Text typed before the link moves it along.
	type(t, &d, f, 0, "Please ")
	text, _ := link_text(f)
	testing.expect_value(t, text, "docs")
	// Typed inside, it is part of the link.
	type(t, &d, f, 13, "-x")
	text, _ = link_text(f)
	testing.expect_value(t, text, "do-xcs")
	// Typed straight after the link, it is not.
	type(t, &d, f, 17, "!")
	text, _ = link_text(f)
	testing.expect_value(t, text, "do-xcs")
	testing.expect_value(t, string(f.text), "Please See do-xcs! now")
	// Deleting text before it keeps it on the same characters.
	testing.expect(t, deck.commit(&d, {f.info.id, f.revision}, "See do-xcs! now", PERSON, deck.Text_Splice{start = 0, end = 7}).changed)
	text, _ = link_text(f)
	testing.expect_value(t, text, "do-xcs")
	// Undo brings back the text and the link where they were.
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	text, _ = link_text(f)
	testing.expect_value(t, text, "do-xcs")
	testing.expect_value(t, string(f.text), "Please See do-xcs! now")
}

@(test)
link_edit_is_checked :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"café links", "Second"}), deck.Error.None)
	defer deck.destroy(&d)
	f := title_of(&d, 0)
	s := deck.slide_by_id(&d, d.order[0])
	// Mid-character, a bad URL, a caret with no link, speaker notes and a
	// stale revision are all refused.
	testing.expect_value(t, deck.set_link(&d, {f.info.id, f.revision}, 0, 4, SITE, PERSON).err, deck.Error.Invalid_Position)
	testing.expect_value(t, deck.set_link(&d, {f.info.id, f.revision}, 0, 5, "not a url", PERSON).err, deck.Error.Invalid_Text)
	testing.expect_value(t, deck.set_link(&d, {f.info.id, f.revision}, 0, 5, "nothing:", PERSON).err, deck.Error.Invalid_Text)
	testing.expect_value(t, deck.set_link(&d, {f.info.id, f.revision}, 2, 2, SITE, PERSON).err, deck.Error.Invalid_Position)
	testing.expect(t, !deck.set_link(&d, {f.info.id, f.revision}, 2, 2, "", PERSON).changed)
	testing.expect(t, deck.commit(&d, {s.notes.info.id, s.notes.revision}, "notes", PERSON).changed)
	testing.expect_value(t, deck.set_link(&d, {s.notes.info.id, s.notes.revision}, 0, 5, SITE, PERSON).err, deck.Error.Invalid_Position)
	testing.expect_value(t, deck.set_link(&d, {f.info.id, f.revision + 1}, 0, 5, SITE, PERSON).err, deck.Error.Stale_Revision)
	// Any scheme is kept, so a .pptx link survives; only some open.
	testing.expect(t, deck.set_link(&d, {f.info.id, f.revision}, 0, 5, "javascript:alert(1)", PERSON).changed)
	testing.expect(t, !deck.link_opens("javascript:alert(1)"))
}

@(test)
link_urls_are_checked_and_normalized :: proc(t: ^testing.T) {
	testing.expect(t, deck.link_opens("https://example.com"))
	testing.expect(t, deck.link_opens("HTTP://example.com/a?b#c"))
	testing.expect(t, deck.link_opens("mailto:team@example.com"))
	for bad in ([]string{"file:///etc/passwd", "javascript:alert(1)", "ms-settings:", "data:text/html,x", "ftp://x", "", "https://a b", "https:"}) {
		testing.expectf(t, !deck.link_opens(bad), "%q must not open", bad)
	}
	testing.expect(t, !deck.valid_link_url("https://example.com/\x01"))
	testing.expect(t, !deck.valid_link_url(strings.repeat("a", deck.MAX_LINK_URL_BYTES, context.temp_allocator)))
	cases := [][2]string{
		{"  example.com/page ", "https://example.com/page"},
		{"team@example.com", "mailto:team@example.com"},
		{"https://example.com", "https://example.com"},
		{"mailto:a@b.c", "mailto:a@b.c"},
		{"localhost:8080/x", "https://localhost:8080/x"},
		{"example.com:8443", "https://example.com:8443"},
		{"javascript:alert(1)", "javascript:alert(1)"},
		{"   ", ""},
	}
	for c in cases {
		testing.expect_value(t, deck.normalize_link_input(c[0]), c[1])
	}
}

// A reader from before links keeps the sub-tag as it found it. If it
// changes the text, the sub-tag's CRC no longer matches: the links are
// dropped rather than put on the wrong characters, and the text is kept.
@(test)
links_left_by_an_older_reader_are_dropped_when_the_text_changed :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Visit the site", "Second"}), deck.Error.None)
	defer deck.destroy(&d)
	f := title_of(&d, 0)
	testing.expect(t, deck.set_link(&d, {f.info.id, f.revision}, 10, 14, SITE, PERSON).changed)
	data, _ := deck.save(&d)
	defer delete(data)
	// The sub-tag is non-critical: bit 7 clear.
	testing.expect(t, deck.EXT_SUBTAG_TEXT_LINKS & 0x80 == 0)
	at := strings.index(string(data), "Visit the site")
	testing.expect(t, at > 0)
	data[at] = 'W' // "Wisit the site", as an older reader might save it
	deck.put_u32(data, len(data) - 4, hash.crc32(data[:len(data) - 4]))
	re: deck.Deck
	testing.expect_value(t, deck.load(&re, data), deck.Codec_Error.None)
	defer deck.destroy(&re)
	g := title_of(&re, 0)
	testing.expect_value(t, string(g.text), "Wisit the site")
	testing.expect_value(t, len(g.format.runs), 0)
}

@(test)
links_travel_with_a_pasted_slide :: proc(t: ^testing.T) {
	src: deck.Deck
	testing.expect_value(t, deck.init(&src, {"Dashboard", "Second"}), deck.Error.None)
	defer deck.destroy(&src)
	s := deck.slide_by_id(&src, src.order[0])
	box_id, berr := deck.insert_text_box(&src, s.id, {1_000_000, 1_000_000, 3_000_000, 800_000}, PERSON)
	testing.expect_value(t, berr, deck.Error.None)
	box := deck.text_box(s, box_id)
	testing.expect(t, deck.commit(&src, {box_id, box.field.revision}, "Weekly numbers", PERSON).changed)
	testing.expect(t, deck.set_link(&src, {box_id, box.field.revision}, 0, 6, SITE, PERSON).changed)
	payload, cerr := deck.copy_slide(&src, s.id)
	testing.expect_value(t, cerr, deck.Codec_Error.None)
	defer delete(payload)

	dst: deck.Deck
	testing.expect_value(t, deck.init(&dst, {"Alpha", "Omega"}), deck.Error.None)
	defer deck.destroy(&dst)
	pasted, perr := deck.paste_slide(&dst, dst.order[1], payload, PERSON)
	testing.expect_value(t, perr, deck.Error.None)
	ps := deck.slide_by_id(&dst, pasted.slide)
	testing.expect(t, ps != nil)
	testing.expect_value(t, len(ps.boxes), 1)
	text, url := link_text(&ps.boxes[0].field)
	testing.expect_value(t, text, "Weekly")
	testing.expect_value(t, url, SITE)
	// The URL lives in the destination's own pool.
	testing.expect_value(t, len(dst.links.urls), 1)
	testing.expect(t, raw_data(dst.links.urls[0]) == raw_data(ps.boxes[0].field.format.runs[0].style.link))
	_ = dagda.Object_Id(0)
}

// A link is stored beside the text's formatting, and reading it back must
// leave the paragraphs alone.
@(test)
link_keeps_paragraph_alignment_when_reopened :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Read the report today", "Second"}), deck.Error.None)
	defer deck.destroy(&d)
	f := title_of(&d, 0)
	testing.expect(t, deck.edit_format(&d, {f.info.id, f.revision}, {start = 0, end = len(f.text), align = .Right}, PERSON).changed)
	testing.expect(t, deck.set_link(&d, {f.info.id, f.revision}, 9, 15, SITE, PERSON).changed)
	testing.expect(t, len(f.format.paragraphs) > 0)

	data, e := deck.save(&d)
	defer delete(data)
	testing.expect_value(t, e, deck.Codec_Error.None)
	re: deck.Deck
	testing.expect_value(t, deck.load(&re, data), deck.Codec_Error.None)
	defer deck.destroy(&re)
	testing.expect(t, deck.format_equal(title_of(&re, 0).format, f.format))
}
