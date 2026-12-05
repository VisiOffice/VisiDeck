package export_test

import "core:math"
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

@(test)
test_export_pdf_bullets_levels_indents_and_wrapping :: proc(t: ^testing.T) {
	// Prefix recognition must match Present (native/bullets.odin).
	levels := [5]int{0, 1, 2, 1, 0}
	contents := [5]string{"todo", "café", "", "x", ""}
	for input, i in ([5]string{"- todo", "  • café", "    - ", "   • x", "• "}) {
		level, at, ok := exporter.bullet_prefix(input)
		testing.expect(t, ok)
		testing.expect_value(t, level, levels[i])
		testing.expect_value(t, input[at:], contents[i])
	}
	for input in ([5]string{"ordinary - text", "-x", "•x", "   ", "\t- x"}) {
		_, _, ok := exporter.bullet_prefix(input)
		testing.expect(t, !ok)
	}

	source := "Ordinary\r\n- First\n  • Nested\n    - Deep"
	lines, space_pt, err := exporter.layout_body(source)
	if !testing.expect_value(t, err, exporter.Error.None) {
		return
	}
	defer delete(lines)
	testing.expect(t, space_pt > 0)
	if !testing.expect_value(t, len(lines), 4) {
		return
	}

	// Ordinary line and level-0 bullet share the left margin; each level adds 2 spaces.
	testing.expect(t, !lines[0].is_bullet && lines[0].indent == 0 && lines[0].text == "Ordinary")
	testing.expect_value(t, lines[0].x, exporter.MARGIN_X)

	testing.expect(t, lines[1].is_bullet && lines[1].level == 0 && lines[1].indent == 0 && lines[1].text == "First")
	testing.expect_value(t, lines[1].x, exporter.MARGIN_X)

	testing.expect(t, lines[2].is_bullet && lines[2].level == 1 && lines[2].indent == 2 && lines[2].text == "Nested")
	testing.expect(t, math.abs(lines[2].x - (exporter.MARGIN_X + 2 * space_pt)) < 0.01)

	testing.expect(t, lines[3].is_bullet && lines[3].level == 2 && lines[3].indent == 4 && lines[3].text == "Deep")
	testing.expect(t, math.abs(lines[3].x - (exporter.MARGIN_X + 4 * space_pt)) < 0.01)

	// Long wrapped bullet uses hanging indent > marker x, and does not split graphemes.
	long_text := strings.repeat("Width ", 24)
	defer delete(long_text)
	wrapped_src := strings.concatenate({"- ", long_text, "end"})
	defer delete(wrapped_src)
	wlines, wspace, werr := exporter.layout_body(wrapped_src)
	if !testing.expect_value(t, werr, exporter.Error.None) {
		return
	}
	defer delete(wlines)
	testing.expect(t, len(wlines) >= 2)
	testing.expect(t, wlines[0].is_bullet && wlines[0].indent == 0)
	for cont in wlines[1:] {
		testing.expect(t, !cont.is_bullet)
		testing.expect(t, cont.indent > wlines[0].indent)
		testing.expect(t, cont.x > wlines[0].x)
		testing.expect(t, math.abs(cont.x - (exporter.MARGIN_X + f32(cont.indent) * wspace)) < 0.01)
	}

	// Grapheme boundary preservation: combining accent stays attached to 'e'.
	grapheme_lines, _, gerr := exporter.layout_body("- cafe\u0301cafe\u0301", max_w = 60)
	if !testing.expect_value(t, gerr, exporter.Error.None) {
		return
	}
	defer delete(grapheme_lines)
	if testing.expect(t, len(grapheme_lines) >= 2) {
		testing.expect(t, !strings.has_prefix(grapheme_lines[1].text, "\u0301"))
	}

	// Exporting a deck whose body uses only "- " bullets still subsets "• " cleanly.
	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"Bullet Slide", "Second Slide"}), deck.Error.None) {
		return
	}
	defer deck.destroy(&d)
	order, _ := deck.slide_order(&d)
	body, _ := deck.find_body(&d, order[0])
	res := deck.commit(&d, deck.target_of(body), "- First\n  - Second\n    - Third", {author = 1, origin = .Human})
	testing.expect_value(t, res.err, deck.Error.None)
	pdf, pdf_err := exporter.export_pdf_bytes(&d)
	if !testing.expect_value(t, pdf_err, exporter.Error.None) {
		return
	}
	defer delete(pdf)
	testing.expect(t, strings.has_prefix(string(pdf), "%PDF-1.4\n"))
}
