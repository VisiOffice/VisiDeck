package export_test

import "core:os"
import "core:strings"
import "core:testing"
import deck "../../deck"
import exporter "../../export"

@(test)
test_export_pdf_bytes_layout_and_subsetting :: proc(t: ^testing.T) {
	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"Quarterly results", "Next steps"}), deck.Error.None) {
		return
	}
	defer deck.destroy(&d)

	order, count := deck.slide_order(&d)
	testing.expect_value(t, count, 2)
	body0, berr := deck.find_body(&d, order[0])
	testing.expect_value(t, berr, deck.Error.None)
	res := deck.commit(&d, deck.target_of(body0), "Revenue up 18%\nCafé launch — €48k ✓", {author = 1, origin = .Human})
	testing.expect_value(t, res.err, deck.Error.None)

	pdf, err := exporter.export_pdf_bytes(&d)
	if !testing.expect_value(t, err, exporter.Error.None) {
		return
	}
	defer delete(pdf)

	raw := string(pdf)
	testing.expect(t, strings.has_prefix(raw, "%PDF-1.4\n"), "PDF must start with %PDF-1.4 header")
	testing.expect(t, strings.contains(raw, "/MediaBox [0 0 960.00 540.00]"), "each slide must be 16:9 (960 x 540 pt)")
	testing.expect(t, strings.contains(raw, "/Subtype /Type0"), "font must use Type0 composite font for real selectable Unicode text")
	testing.expect(t, strings.contains(raw, "/Subtype /CIDFontType2"), "descendant font must be CIDFontType2")
	testing.expect(t, strings.contains(raw, "/ToUnicode "), "font must include a ToUnicode CMap")
	testing.expect(t, strings.contains(raw, "/Count 2"), "PDF must contain 2 pages")
	testing.expect(t, strings.contains(raw, "%%EOF\n"), "PDF must end with %%EOF")

	// The subsetted PDF must be dramatically smaller than a full 400KB TrueType font.
	testing.expect(t, len(pdf) < 80_000, "embedded font must be subsetted, not the whole font file")
}

@(test)
test_export_pdf_empty_and_bad_font :: proc(t: ^testing.T) {
	empty: deck.Deck
	data, err := exporter.export_pdf_bytes(&empty)
	testing.expect_value(t, err, exporter.Error.Empty_Deck)
	testing.expect_value(t, len(data), 0)

	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"A", "B"}), deck.Error.None) {
		return
	}
	defer deck.destroy(&d)

	data2, err2 := exporter.export_pdf_bytes(&d, {font_path = "/nonexistent/font.ttf"})
	testing.expect_value(t, err2, exporter.Error.Invalid_Font)
	testing.expect_value(t, len(data2), 0)
}

@(test)
test_export_pdf_file_writes_atomically :: proc(t: ^testing.T) {
	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"Slide One", "Slide Two"}), deck.Error.None) {
		return
	}
	defer deck.destroy(&d)

	path := "/tmp/visideck_export_unit_test.pdf"
	_ = os.remove(path)
	defer _ = os.remove(path)

	err := exporter.export_pdf_file(&d, path)
	if !testing.expect_value(t, err, exporter.Error.None) {
		return
	}
	bytes, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expect(t, read_err == nil) {
		return
	}
	defer delete(bytes)
	testing.expect(t, strings.has_prefix(string(bytes), "%PDF-1.4\n"))
}
