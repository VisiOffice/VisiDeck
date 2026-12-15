package export_test

import "core:archive/zip"
import "core:strings"
import "core:testing"
import deck "../../deck"
import exporter "../../export"

// Slide size (#23): PDF pages, the .pptx sldSz and import follow the deck.

@(private = "file")
PERSON :: deck.Actor{author = 1, origin = .Human}

@(private = "file")
pptx_part :: proc(t: ^testing.T, pkg: []u8, name: string) -> string {
	z: zip.Reader
	if !testing.expect(t, zip.open(&z, pkg) == nil, "package opens") { return "" }
	defer zip.close(&z)
	entry, e := zip.find(&z, name)
	if !testing.expectf(t, e == nil, "%s is in the package", name) { return "" }
	data := make([dynamic]u8, context.temp_allocator)
	if !testing.expect(t, zip.extract(&z, entry.handle, &data) == nil, "part reads") { return "" }
	return string(data[:])
}

@(private = "file")
four_three :: proc(t: ^testing.T, d: ^deck.Deck) {
	testing.expect_value(t, deck.init(d, {"Wide no more", "Second"}), deck.Error.None)
	_, err := deck.insert_shape(d, d.order[1], {kind = .Rectangle, rect = {9_000_000, 1_000_000, 3_000_000, 1_000_000}, fill = deck.color_from_rgba({20, 120, 200, 255})}, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, deck.set_slide_size_preset(d, .Standard, PERSON).err, deck.Error.None)
}

@(test)
pdf_page_follows_slide_size :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Wide", "Deck"}), deck.Error.None)
	defer deck.destroy(&d)
	wide, err := exporter.export_pdf_bytes(&d)
	testing.expect_value(t, err, exporter.Error.None)
	defer delete(wide)
	testing.expect(t, strings.contains(string(wide), "/MediaBox [0 0 960.00 540.00]"))

	e: deck.Deck
	four_three(t, &e)
	defer deck.destroy(&e)
	narrow, nerr := exporter.export_pdf_bytes(&e)
	testing.expect_value(t, nerr, exporter.Error.None)
	defer delete(narrow)
	testing.expect(t, strings.contains(string(narrow), "/MediaBox [0 0 720.00 540.00]"))
	testing.expect(t, !strings.contains(string(narrow), "/MediaBox [0 0 960.00"))
	testing.expect_value(t, exporter.pdf_page_width(&e), f32(720))
}

@(test)
pptx_slide_size_out_and_in :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Wide", "Deck"}), deck.Error.None)
	defer deck.destroy(&d)
	wide, err := exporter.export_pptx_bytes(&d)
	testing.expect_value(t, err, exporter.Error.None)
	defer delete(wide)
	testing.expect(t, strings.contains(pptx_part(t, wide, "ppt/presentation.xml"), `<p:sldSz cx="12192000" cy="6858000" type="screen16x9"/>`))

	e: deck.Deck
	four_three(t, &e)
	defer deck.destroy(&e)
	testing.expect(t, !exporter.pptx_template_is_builtin(&e))
	narrow, nerr := exporter.export_pptx_bytes(&e)
	testing.expect_value(t, nerr, exporter.Error.None)
	defer delete(narrow)
	testing.expect(t, strings.contains(pptx_part(t, narrow, "ppt/presentation.xml"), `<p:sldSz cx="9144000" cy="6858000" type="screen4x3"/>`))

	// Importing it keeps 4:3, notes nothing, and puts everything back where
	// it was.
	back: deck.Deck
	defer deck.destroy(&back)
	report: exporter.Import_Report
	testing.expect(t, exporter.import_pptx_report(&back, narrow, &report))
	testing.expect_value(t, report.notes[.Slide_Size].count, 0)
	testing.expect_value(t, deck.slide_size_preset(&back), deck.Slide_Size_Preset.Standard)
	testing.expect_value(t, back.masters[0].placeholders[0].rect, e.masters[0].placeholders[0].rect)
	s, src := deck.slide_by_id(&back, back.order[1]), deck.slide_by_id(&e, e.order[1])
	testing.expect_value(t, len(s.shapes), 1)
	testing.expect_value(t, s.shapes[0].rect, src.shapes[0].rect)
	testing.expect(t, deck.deck_fits(&back, deck.SLIDE_4_3_WIDTH_EMU, deck.SLIDE_4_3_HEIGHT_EMU))
}

// A size of the person's own (Design > Slide Size > Custom Size…), here
// 16:10 at 10 × 6.25 in: the PDF page and the .pptx sldSz follow it, and
// importing the .pptx keeps it.
@(test)
custom_slide_size_pdf_and_pptx :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Sixteen", "Ten"}), deck.Error.None)
	defer deck.destroy(&d)
	testing.expect(t, deck.set_slide_size(&d, 9_144_000, 5_715_000, PERSON).changed)
	testing.expect_value(t, deck.slide_size_preset(&d), deck.Slide_Size_Preset.Custom)

	pdf, err := exporter.export_pdf_bytes(&d)
	testing.expect_value(t, err, exporter.Error.None)
	defer delete(pdf)
	testing.expect(t, strings.contains(string(pdf), "/MediaBox [0 0 720.00 450.00]"))

	pptx, perr := exporter.export_pptx_bytes(&d)
	testing.expect_value(t, perr, exporter.Error.None)
	defer delete(pptx)
	testing.expect(t, strings.contains(pptx_part(t, pptx, "ppt/presentation.xml"), `<p:sldSz cx="9144000" cy="5715000"/>`))

	back: deck.Deck
	defer deck.destroy(&back)
	report: exporter.Import_Report
	testing.expect(t, exporter.import_pptx_report(&back, pptx, &report))
	testing.expect_value(t, report.notes[.Slide_Size].count, 0)
	w, h := deck.slide_dimensions(&back)
	testing.expect(t, w == 9_144_000 && h == 5_715_000)
}
