package export_test

import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import exporter "../../export"

@(private = "file")
alt_deck :: proc(t: ^testing.T, d: ^deck.Deck) -> (described, decorative, plain: dagda.Object_Id) {
	testing.expect_value(t, deck.init(d, {"Alt", "End"}), deck.Error.None)
	s := deck.slide_by_id(d, d.order[0])
	png := #load("../fixtures/shape-tile.png", []u8)
	described, _ = deck.insert_shape(d, s.id, {kind = .Picture, rect = {100_000, 100_000, 1_000_000, 1_000_000}}, {}, png)
	decorative, _ = deck.insert_shape(d, s.id, {kind = .Picture, rect = {2_000_000, 100_000, 1_000_000, 1_000_000}}, {}, png)
	plain, _ = deck.insert_shape(d, s.id, {kind = .Picture, rect = {4_000_000, 100_000, 1_000_000, 1_000_000}}, {}, png)
	_, a, _ := deck.find_shape(d, described)
	testing.expect(t, deck.set_picture_alt(d, {described, a.revision}, "Sales <up> & \"rising\"\nQ3 €", false, {}).changed)
	_, b, _ := deck.find_shape(d, decorative)
	testing.expect(t, deck.set_picture_alt(d, {decorative, b.revision}, "", true, {}).changed)
	return
}

@(private = "file")
expect_alt_back :: proc(t: ^testing.T, back: ^deck.Deck) {
	r := deck.slide_by_id(back, back.order[0])
	if !testing.expect_value(t, len(r.shapes), 3) { return }
	testing.expect_value(t, string(r.shapes[0].alt_text), "Sales <up> & \"rising\"\nQ3 €")
	testing.expect(t, !r.shapes[0].decorative)
	testing.expect(t, r.shapes[1].decorative)
	testing.expect_value(t, len(r.shapes[1].alt_text), 0)
	testing.expect_value(t, len(r.shapes[2].alt_text), 0)
	testing.expect(t, !r.shapes[2].decorative)
}

// A picture's alt text (#28) is its cNvPr descr, a decorative picture
// carries the decorative extension, and both are read back.
@(test)
picture_alt_round_trips_through_pptx :: proc(t: ^testing.T) {
	d, imported: deck.Deck
	defer deck.destroy(&d)
	defer deck.destroy(&imported)
	_, _, _ = alt_deck(t, &d)

	pptx, e := exporter.export_pptx_bytes(&d)
	defer delete(pptx)
	if !testing.expect_value(t, e, exporter.Error.None) { return }
	text := string(pptx)
	testing.expect(t, strings.contains(text, ` descr="Sales &lt;up&gt; &amp; &quot;rising&quot;&#10;Q3 €"/>`), "escaped descr")
	testing.expect(t, strings.contains(text, `"><a:extLst><a:ext uri="{C183D7F6-B498-43B3-948B-1728B52AA6E4}"><adec:decorative `), "decorative marker")
	testing.expect_value(t, strings.count(text, `adec:decorative`), 1)
	testing.expect_value(t, strings.count(text, `descr=`), 1)

	if !testing.expect(t, exporter.import_pptx(&imported, pptx)) { return }
	expect_alt_back(t, &imported)
}

// The same through the template path, which a deck with its own master takes.
@(test)
picture_alt_round_trips_through_template_pptx :: proc(t: ^testing.T) {
	d, imported: deck.Deck
	defer deck.destroy(&d)
	defer deck.destroy(&imported)
	_, _, _ = alt_deck(t, &d)
	_, res := deck.add_layout(&d, u64(d.masters[0].id), "Agenda", {})
	if !testing.expect_value(t, res.err, deck.Error.None) { return }
	testing.expect(t, !exporter.pptx_template_is_builtin(&d))
	pptx, e := exporter.export_pptx_bytes(&d)
	defer delete(pptx)
	if !testing.expect_value(t, e, exporter.Error.None) { return }
	report: exporter.Import_Report
	if !testing.expect(t, exporter.import_pptx_report(&imported, pptx, &report)) { return }
	testing.expect(t, report.template)
	expect_alt_back(t, &imported)
}

// The PDF tags a described picture with its alt text on the marked
// content that draws it and marks a decorative one as an artifact.
@(test)
picture_alt_tags_the_pdf :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	_, _, _ = alt_deck(t, &d)
	pdf, err := exporter.export_pdf_bytes(&d)
	defer delete(pdf)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	streams := pdf_streams(pdf)
	// "Sales" in UTF-16BE after the byte order mark; € is U+20AC.
	testing.expect(t, strings.contains(streams, "/Span << /Alt <FEFF00530061006C0065007300"), "alt text on the marked content")
	testing.expect(t, strings.contains(streams, "00510033002020AC> >> BDC q "), "the alt text ends the property list")
	testing.expect_value(t, strings.count(streams, "/Artifact BMC q "), 1)
	testing.expect_value(t, strings.count(streams, "EMC\n"), 2)
}

// An imported description longer than VisiDeck keeps is cut on a
// character boundary; carriage returns become line breaks.
@(test)
imported_alt_text_is_cleaned :: proc(t: ^testing.T) {
	buf: [8]u8
	testing.expect_value(t, exporter.clean_alt_text("  a\r\nb\rc\x01  ", buf[:]), "a\nb\nc")
	testing.expect_value(t, exporter.clean_alt_text("1234567€", buf[:]), "1234567")
}
