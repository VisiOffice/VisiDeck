package export_test

import "core:hash"
import "core:strings"
import "core:testing"
import deck "../../deck"
import exporter "../../export"

@(private = "file")
DASH :: "https://example.com/dash?a=1&b=2"
@(private = "file")
MAIL :: "mailto:team@example.com"

// A deck with links in its title, body, a text box and a shape's text,
// and one link whose scheme never opens.
@(private = "file")
link_deck :: proc(t: ^testing.T, d: ^deck.Deck) {
	testing.expect_value(t, deck.init(d, {"See the dashboard", "End"}), deck.Error.None)
	s := deck.slide_by_id(d, d.order[0])
	title := deck.title_field(s)
	testing.expect(t, deck.set_link(d, {title.info.id, title.revision}, 8, 17, DASH, {}).changed)
	body := deck.body_field(s)
	testing.expect(t, deck.commit(d, {body.info.id, body.revision}, "Write to us\nRun it", {}).changed)
	testing.expect(t, deck.set_link(d, {body.info.id, body.revision}, 0, 5, MAIL, {}).changed)
	testing.expect(t, deck.set_link(d, {body.info.id, body.revision}, 12, 15, "javascript:alert(1)", {}).changed)
	box_id, _ := deck.insert_text_box(d, s.id, {1_000_000, 4_000_000, 4_000_000, 600_000}, {})
	box := deck.text_box(s, box_id)
	testing.expect(t, deck.commit(d, {box_id, box.field.revision}, "Weekly numbers", {}).changed)
	testing.expect(t, deck.set_link(d, {box_id, box.field.revision}, 0, 6, DASH, {}).changed)
	rect, _ := deck.insert_shape(d, s.id, {kind = .Rectangle, rect = {6_000_000, 4_000_000, 2_000_000, 1_000_000}}, {})
	_, sh, _ := deck.find_shape(d, rect)
	field := deck.shape_text_field(sh)
	testing.expect(t, deck.commit(d, {field.info.id, field.revision}, "Docs", {}).changed)
	field = deck.shape_text_field(sh)
	testing.expect(t, deck.set_link(d, {field.info.id, field.revision}, 0, 4, "https://example.org/docs", {}).changed)
}

@(private = "file")
only_link :: proc(f: deck.Formatting, text: []u8) -> (string, string) {
	spans: [dynamic]deck.Link_Span
	defer delete(spans)
	deck.text_links(f, &spans)
	if len(spans) != 1 { return "", "" }
	return string(text[spans[0].start:spans[0].end]), spans[0].url
}

@(private = "file")
expect_links_back :: proc(t: ^testing.T, back: ^deck.Deck) {
	s := deck.slide_by_id(back, back.order[0])
	text, url := only_link(deck.title_field(s).format, deck.title_field(s).text)
	testing.expect_value(t, text, "dashboard")
	testing.expect_value(t, url, DASH)
	spans: [dynamic]deck.Link_Span
	defer delete(spans)
	body := deck.body_field(s)
	deck.text_links(body.format, &spans)
	if testing.expect_value(t, len(spans), 2) {
		testing.expect_value(t, string(body.text[spans[0].start:spans[0].end]), "Write")
		testing.expect_value(t, spans[0].url, MAIL)
		testing.expect_value(t, spans[1].url, "javascript:alert(1)")
	}
	// The text box's link, and the shape's (the template path may bring
	// a shape's text in as a text box over it).
	weekly, docs := false, false
	for &b in s.boxes {
		text, url = only_link(b.field.format, b.field.text)
		weekly ||= text == "Weekly" && url == DASH
		docs ||= text == "Docs" && url == "https://example.org/docs"
	}
	for &sh in s.shapes {
		if !sh.has_text { continue }
		text, url = only_link(sh.text.format, sh.text.text)
		docs ||= text == "Docs" && url == "https://example.org/docs"
	}
	testing.expect(t, weekly, "text box link")
	testing.expect(t, docs, "shape text link")
}

// A run's link is an a:hlinkClick naming an external hyperlink
// relationship of its slide, and import reads it back onto the same text.
@(test)
links_round_trip_through_pptx :: proc(t: ^testing.T) {
	d, imported: deck.Deck
	defer deck.destroy(&d)
	defer deck.destroy(&imported)
	link_deck(t, &d)
	pptx, e := exporter.export_pptx_bytes(&d)
	defer delete(pptx)
	if !testing.expect_value(t, e, exporter.Error.None) { return }
	text := string(pptx)
	testing.expect(t, strings.contains(text, `<a:hlinkClick r:id="rIdH1"/>`), "hlinkClick")
	testing.expect(t, strings.contains(text, `Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="https://example.com/dash?a=1&amp;b=2" TargetMode="External"/>`), "relationship")
	// One relationship per URL on the slide.
	testing.expect_value(t, strings.count(text, `Target="https://example.com/dash?a=1&amp;b=2"`), 1)
	if !testing.expect(t, exporter.import_pptx(&imported, pptx)) { return }
	expect_links_back(t, &imported)
}

@(test)
links_round_trip_through_template_pptx :: proc(t: ^testing.T) {
	d, imported: deck.Deck
	defer deck.destroy(&d)
	defer deck.destroy(&imported)
	link_deck(t, &d)
	_, res := deck.add_layout(&d, u64(d.masters[0].id), "Agenda", {})
	if !testing.expect_value(t, res.err, deck.Error.None) { return }
	pptx, e := exporter.export_pptx_bytes(&d)
	defer delete(pptx)
	if !testing.expect_value(t, e, exporter.Error.None) { return }
	report: exporter.Import_Report
	if !testing.expect(t, exporter.import_pptx_report(&imported, pptx, &report)) { return }
	testing.expect(t, report.template)
	expect_links_back(t, &imported)
}

// patch replaces old with new (the same length) in a stored member of a
// ZIP package and fixes that member's CRC-32 in its local header and the
// central directory.
@(private = "file")
patch :: proc(t: ^testing.T, pkg: []u8, old, new: string) -> bool {
	if !testing.expect_value(t, len(new), len(old)) { return false }
	at := strings.index(string(pkg), old)
	if !testing.expect(t, at > 0, old) { return false }
	copy(pkg[at:], new)
	get16 :: proc(b: []u8, at: int) -> int { return int(b[at]) | int(b[at + 1]) << 8 }
	local := strings.last_index(string(pkg[:at]), "PK\x03\x04")
	name_len, extra_len := get16(pkg, local + 26), get16(pkg, local + 28)
	size := get16(pkg, local + 18) | get16(pkg, local + 20) << 16
	name := string(pkg[local + 30:][:name_len])
	data := pkg[local + 30 + name_len + extra_len:][:size]
	crc := hash.crc32(data)
	put :: proc(b: []u8, at: int, v: u32) { b[at], b[at + 1], b[at + 2], b[at + 3] = u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24) }
	put(pkg, local + 14, crc)
	for c := strings.index(string(pkg), "PK\x01\x02"); c >= 0; {
		n := get16(pkg, c + 28)
		if string(pkg[c + 46:][:n]) == name { put(pkg, c + 16, crc); return true }
		next := strings.index(string(pkg[c + 4:]), "PK\x01\x02")
		c = next < 0 ? -1 : c + 4 + next
	}
	return testing.expect(t, false, "central directory entry")
}

// A relationship that is not external, or a run naming no relationship,
// gives no link; the text stays.
@(test)
pptx_links_that_are_not_external_urls_are_left_out :: proc(t: ^testing.T) {
	d, imported: deck.Deck
	defer deck.destroy(&d)
	defer deck.destroy(&imported)
	testing.expect_value(t, deck.init(&d, {"Jump here", "End"}), deck.Error.None)
	s := deck.slide_by_id(&d, d.order[0])
	title := deck.title_field(s)
	testing.expect(t, deck.set_link(&d, {title.info.id, title.revision}, 0, 4, "https://example.com/a", {}).changed)
	body := deck.body_field(s)
	testing.expect(t, deck.commit(&d, {body.info.id, body.revision}, "Over there", {}).changed)
	testing.expect(t, deck.set_link(&d, {body.info.id, body.revision}, 0, 4, "https://example.com/b", {}).changed)
	pptx, e := exporter.export_pptx_bytes(&d)
	defer delete(pptx)
	if !testing.expect_value(t, e, exporter.Error.None) { return }
	if !patch(t, pptx, `Target="https://example.com/a" TargetMode="External"`, `Target="https://example.com/a" TargetMode="Internal"`) { return }
	if !patch(t, pptx, `<a:hlinkClick r:id="rIdH2"/>`, `<a:hlinkClick r:id="rIdH9"/>`) { return }
	if !testing.expect(t, exporter.import_pptx(&imported, pptx)) { return }
	back := deck.slide_by_id(&imported, imported.order[0])
	testing.expect_value(t, string(deck.title_field(back).text), "Jump here")
	testing.expect_value(t, len(deck.title_field(back).format.runs), 0)
	testing.expect_value(t, string(deck.body_field(back).text), "Over there")
	testing.expect_value(t, len(deck.body_field(back).format.runs), 0)
}

// Links that may open become /Link annotations with a /URI action over
// their text; a javascript: link is drawn but never annotated.
@(test)
links_annotate_the_pdf :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	link_deck(t, &d)
	pdf, err := exporter.export_pdf_bytes(&d)
	defer delete(pdf)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	text := string(pdf)
	testing.expect_value(t, strings.count(text, "/Subtype /Link"), 4)
	testing.expect_value(t, strings.count(text, "/URI (https://example.com/dash?a=1&b=2)"), 2)
	testing.expect_value(t, strings.count(text, "/URI (mailto:team@example.com)"), 1)
	testing.expect_value(t, strings.count(text, "/URI (https://example.org/docs)"), 1)
	testing.expect(t, !strings.contains(text, "javascript"))
	testing.expect(t, strings.contains(text, "/Annots ["))
	// Notes pages draw links but put no annotations on the scaled slide.
	notes, nerr := exporter.export_pdf_notes_bytes(&d)
	defer delete(notes)
	if !testing.expect_value(t, nerr, exporter.Error.None) { return }
	testing.expect(t, !strings.contains(string(notes), "/Subtype /Link"))
}
