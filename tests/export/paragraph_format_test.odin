package export_test

import "core:compress/deflate"
import "core:strconv"
import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import exporter "../../export"

// Issue #52: highlighted and struck-through text, numbered lists and
// vertical text anchors in PDF and PowerPoint.

@(private = "file")
YELLOW :: u32(0x01_FFFF00)

@(private = "file")
NUMBERED :: "1. one\n  a. sub\n    i. deep\n  b. sub two\n2. two"

// The first "sub", struck through.
@(private = "file")
STRUCK_START :: 12
@(private = "file")
STRUCK_END :: 15

@(private = "file")
NUMBERING :: [5]deck.Bullet_Kind{.Arabic, .Alpha_Lower, .Roman_Lower, .Alpha_Lower, .Arabic}

// A slide whose body is a three-level numbered list with a highlighted
// word and a struck-through one, sitting at the bottom of its placeholder, and a highlighted text box
// whose text sits in the middle.
@(private = "file")
paragraph_deck :: proc(t: ^testing.T, d: ^deck.Deck) -> (box: dagda.Object_Id, ok: bool) {
	if !testing.expect_value(t, deck.init(d, {"Agenda", "Body"}), deck.Error.None) { return }
	s := deck.slide_by_id(d, d.order[0])
	body := deck.body_field(s)
	testing.expect(t, deck.commit(d, {body.info.id, body.revision}, "- one\n  - sub\n    - deep\n  - sub two\n- two", {}).changed)
	testing.expect(t, deck.commit_list(d, {body.info.id, body.revision}, string(body.text), {}, .Number).changed)
	if !testing.expect_value(t, string(body.text), NUMBERED) { return }
	testing.expect(t, deck.edit_format(d, {body.info.id, body.revision}, {start = 3, end = 6, property = .Highlight, value = {highlight = YELLOW}}, {}).changed)
	testing.expect(t, deck.edit_format(d, {body.info.id, body.revision}, {start = STRUCK_START, end = STRUCK_END, bit = deck.STRIKETHROUGH, enabled = true}, {}).changed)
	e: deck.Error
	box, e = deck.insert_text_box(d, s.id, {914_400, 4_000_000, 3_000_000, 1_500_000}, {})
	if !testing.expect_value(t, e, deck.Error.None) { return }
	f := &deck.text_box(s, box).field
	testing.expect(t, deck.commit(d, {box, f.revision}, "Note", {}).changed)
	testing.expect(t, deck.edit_format(d, {box, f.revision}, {start = 0, end = 4, property = .Highlight, value = {highlight = 0x01_00FF00}}, {}).changed)
	testing.expect(t, deck.set_text_valign(d, s.id, {body.info.id}, .Bottom, {}).changed)
	testing.expect(t, deck.set_text_valign(d, s.id, {box}, .Middle, {}).changed)
	return box, true
}

@(private = "file")
expect_paragraph_deck :: proc(t: ^testing.T, d: ^deck.Deck, how: string) {
	s := deck.slide_by_id(d, d.order[0])
	body := deck.body_field(s)
	testing.expectf(t, string(body.text) == NUMBERED, "%s: body text %q", how, string(body.text))
	for kind, p in NUMBERING {
		ps := deck.paragraph_style_at(body.format, p)
		testing.expectf(t, deck.is_numbered(ps) && ps.bullet_kind == kind, "%s: paragraph %d numbered %v, got %v", how, p, kind, ps.bullet_kind)
	}
	testing.expectf(t, deck.character_at(body.format, 4).highlight == YELLOW, "%s: highlighted word", how)
	testing.expectf(t, deck.character_at(body.format, 1).highlight == 0, "%s: number not highlighted", how)
	testing.expectf(t, deck.range_state(body.format, STRUCK_START, STRUCK_END, deck.STRIKETHROUGH) == .On, "%s: struck-through word", how)
	testing.expectf(t, deck.range_state(body.format, 0, STRUCK_START, deck.STRIKETHROUGH) == .Off, "%s: rest not struck through", how)
	v, _ := deck.text_valign(d, s, body.info.id)
	testing.expectf(t, v == .Bottom, "%s: body at the bottom, got %v", how, v)
	if !testing.expectf(t, len(s.boxes) == 1, "%s: one text box", how) { return }
	b := &s.boxes[0]
	testing.expectf(t, string(b.field.text) == "Note", "%s: box text", how)
	testing.expectf(t, deck.character_at(b.field.format, 0).highlight == 0x01_00FF00, "%s: box highlight", how)
	v, _ = deck.text_valign(d, s, b.field.info.id)
	testing.expectf(t, v == .Middle, "%s: box in the middle, got %v", how, v)
}

@(test)
paragraph_formats_round_trip_through_pptx :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	if _, ok := paragraph_deck(t, &d); !ok { return }
	testing.expect(t, exporter.pptx_template_is_builtin(&d))
	data, err := exporter.export_pptx_bytes(&d)
	defer delete(data)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	back: deck.Deck
	defer deck.destroy(&back)
	if !testing.expect(t, exporter.import_pptx(&back, data)) { return }
	expect_paragraph_deck(t, &back, "built-in master")
}

@(test)
paragraph_formats_round_trip_through_a_pptx_template :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	if _, ok := paragraph_deck(t, &d); !ok { return }
	// An edited master exports as a template of its own.
	_, res := deck.add_layout(&d, u64(d.masters[0].id), "Agenda", {})
	if !testing.expect_value(t, res.err, deck.Error.None) { return }
	// The master's title style strikes its text through.
	title_ph: dagda.Object_Id
	for ph in d.masters[0].placeholders { if ph.kind == .Title { title_ph = ph.id } }
	testing.expect(t, deck.set_text_style(&d, title_ph, -1, {strikethrough = true}, {}).changed)
	testing.expect(t, !exporter.pptx_template_is_builtin(&d))
	data, err := exporter.export_pptx_bytes(&d)
	defer delete(data)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	back: deck.Deck
	defer deck.destroy(&back)
	report: exporter.Import_Report
	if !testing.expect(t, exporter.import_pptx_report(&back, data, &report)) { return }
	testing.expect(t, report.template)
	testing.expect_value(t, exporter.import_report_count(&report), 0)
	expect_paragraph_deck(t, &back, "template")
	testing.expect(t, deck.slide_title_look(&back, deck.slide_by_id(&back, back.order[0])).strikethrough, "master title struck through")
}

// A numbered item's number is its marker in the PDF, with the hanging
// indent a bullet has.
@(test)
pdf_draws_numbers_as_list_markers :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	if _, ok := paragraph_deck(t, &d); !ok { return }
	body := deck.body_field(deck.slide_by_id(&d, d.order[0]))
	lines, _, err := exporter.layout_body(string(body.text), field = body)
	defer delete(lines)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	want := [5]struct{marker, text: string, level: int}{{"1. ", "one", 0}, {"a. ", "sub", 1}, {"i. ", "deep", 2}, {"b. ", "sub two", 1}, {"2. ", "two", 0}}
	if !testing.expect_value(t, len(lines), len(want)) { return }
	for w, i in want {
		testing.expect(t, lines[i].is_bullet)
		testing.expect_value(t, lines[i].marker, w.marker)
		testing.expect_value(t, lines[i].text, w.text)
		testing.expect_value(t, lines[i].level, w.level)
	}
	// Without the field's styles, "1. " is ordinary text.
	plain, _, _ := exporter.layout_body(string(body.text))
	defer delete(plain)
	testing.expect(t, !plain[0].is_bullet)
}

// Every content stream of a PDF, inflated, joined.
@(private = "file")
pdf_streams :: proc(pdf: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	raw := string(pdf)
	at := 0
	for {
		i := strings.index(raw[at:], "/Filter /FlateDecode")
		if i < 0 { break }
		at += i
		length := strings.index(raw[at:], "/Length ")
		start := strings.index(raw[at:], "stream\n")
		if length < 0 || start < 0 { break }
		n := 0
		for c in raw[at + length + 8:] {
			if c < '0' || c > '9' { break }
			n = n * 10 + int(c - '0')
		}
		data := at + start + 7
		out: [dynamic]u8
		out.allocator = context.temp_allocator
		if data + n <= len(pdf) && deflate.decompress_zlib(&out, pdf[data:][:n], allocator = context.temp_allocator) == nil {
			strings.write_bytes(&b, out[:])
		}
		at = data + n
	}
	return strings.to_string(b)
}

// The lowest baseline any text is set on.
@(private = "file")
lowest_text :: proc(content: string) -> f32 {
	lowest := f32(1e9)
	for line in strings.split_lines(content, context.temp_allocator) {
		if !strings.has_prefix(line, "BT ") || !strings.has_suffix(line, " Tm") { continue }
		parts := strings.fields(line, context.temp_allocator)
		if len(parts) < 8 { continue }
		y, ok := strconv.parse_f32(parts[6])
		if ok { lowest = min(lowest, y) }
	}
	return lowest
}

@(test)
pdf_highlights_and_anchors_text :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	box, ok := paragraph_deck(t, &d)
	if !ok { return }
	pdf, err := exporter.export_pdf_bytes(&d)
	defer delete(pdf)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	content := pdf_streams(pdf)
	// The yellow and green highlights are filled behind their runs.
	testing.expect(t, strings.contains(content, "q 1.00000 1.00000 0.00000 rg "), "yellow highlight")
	testing.expect(t, strings.contains(content, "q 0.00000 1.00000 0.00000 rg "), "green highlight")
	bottom := lowest_text(content)
	// The same slide with its text at the top sets it higher on the page.
	s := deck.slide_by_id(&d, d.order[0])
	testing.expect(t, deck.set_text_valign(&d, s.id, {deck.body_field(s).info.id, box}, .Top, {}).changed)
	top_pdf, top_err := exporter.export_pdf_bytes(&d)
	defer delete(top_pdf)
	if !testing.expect_value(t, top_err, exporter.Error.None) { return }
	top := lowest_text(pdf_streams(top_pdf))
	testing.expectf(t, bottom < top - 20, "bottom-anchored text sits lower: %v against %v", bottom, top)
}

// A struck-through run gets a bar through it, filled in the run's colour
// like an underline.
@(test)
pdf_strikes_through_text :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	if _, ok := paragraph_deck(t, &d); !ok { return }
	bars :: proc(t: ^testing.T, d: ^deck.Deck) -> int {
		pdf, err := exporter.export_pdf_bytes(d)
		defer delete(pdf)
		if !testing.expect_value(t, err, exporter.Error.None) { return -1 }
		n := 0
		for line in strings.split_lines(pdf_streams(pdf), context.temp_allocator) {
			if strings.has_suffix(line, " re f") && !strings.has_prefix(line, "q ") { n += 1 }
		}
		return n
	}
	struck := bars(t, &d)
	body := deck.body_field(deck.slide_by_id(&d, d.order[0]))
	testing.expect(t, deck.edit_format(&d, {body.info.id, body.revision}, {start = STRUCK_START, end = STRUCK_END, bit = deck.STRIKETHROUGH, enabled = false}, {}).changed)
	testing.expect_value(t, bars(t, &d), struck - 1)
	// The master title's strikethrough strikes both slides' titles
	// ("Agenda" and "Body", one line each) as the editor draws them.
	title_ph: dagda.Object_Id
	for ph in d.masters[0].placeholders { if ph.kind == .Title { title_ph = ph.id } }
	testing.expect(t, deck.set_text_style(&d, title_ph, -1, {strikethrough = true}, {}).changed)
	testing.expect_value(t, bars(t, &d), struck + 1)
}
