package export_test

import "core:compress/deflate"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "dagda:dagda"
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

@(test)
test_export_pptx_deterministic_bullets_and_xml_escaping :: proc(t: ^testing.T) {
	empty: deck.Deck
	empty_bytes, empty_err := exporter.export_pptx_bytes(&empty)
	testing.expect_value(t, empty_err, exporter.Error.Empty_Deck)
	testing.expect_value(t, len(empty_bytes), 0)

	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"Zoë & Café <Q4>", "Next \"Steps\" & 'Notes'"}), deck.Error.None) {
		return
	}
	defer deck.destroy(&d)

	testing.expect(t, deck.set_default_font(&d, "Liberation Serif", {}).changed)
	testing.expect(t, deck.set_theme(&d, .Office_Dark, {}).changed)
	order, count := deck.slide_order(&d)
	testing.expect_value(t, count, 2)
	body0, _ := deck.find_body(&d, order[0])
	res0 := deck.commit(&d, deck.target_of(body0), "Plain <intro> & €48k ✓\r\n- First\n  • Nested Zoë\n    - Deep\n   • Odd spaces", {author = 1, origin = .Human})
	testing.expect_value(t, res0.err, deck.Error.None)
	body1, _ := deck.find_body(&d, order[1])
	res1 := deck.commit(&d, deck.target_of(body1), "日本語 localisation", {author = 1, origin = .Human})
	testing.expect_value(t, res1.err, deck.Error.None)

	a, err_a := exporter.export_pptx_bytes(&d)
	if !testing.expect_value(t, err_a, exporter.Error.None) {
		return
	}
	defer delete(a)

	b, err_b := exporter.export_pptx_bytes(&d)
	if !testing.expect_value(t, err_b, exporter.Error.None) {
		return
	}
	defer delete(b)

	// Output is strictly deterministic (no timestamps).
	testing.expect(t, slice.equal(a, b), "export_pptx_bytes must produce byte-identical output")

	raw := string(a)
	testing.expect(t, strings.has_prefix(raw, "PK\x03\x04"), "PPTX must start with ZIP local header")
	testing.expect(t, strings.contains(raw, "PK\x05\x06"), "PPTX must include ZIP end-of-central-directory")
	for entry in ([]string{
		"[Content_Types].xml",
		"_rels/.rels",
		"ppt/presentation.xml",
		"ppt/_rels/presentation.xml.rels",
		"ppt/theme/theme1.xml",
		"ppt/slideMasters/slideMaster1.xml",
		"ppt/slideLayouts/slideLayout1.xml",
		"ppt/slides/slide1.xml",
		"ppt/slides/slide2.xml",
	}) {
		testing.expectf(t, strings.contains(raw, entry), "missing PPTX entry %q", entry)
	}
	testing.expect(t, strings.contains(raw, `<a:lvl2pPr><a:defRPr sz="2200"><a:solidFill><a:srgbClr val="D9DFEA"/></a:solidFill><a:latin typeface="Liberation Serif"/></a:defRPr></a:lvl2pPr>`))
	// Stored ZIP contains XML verbatim: check escaping, UTF-8, bullets, and levels.
	testing.expect(t, strings.contains(raw, "Zoë &amp; Café &lt;Q4&gt;"))
	testing.expect(t, strings.contains(raw, "Next &quot;Steps&quot; &amp; &apos;Notes&apos;"))
	testing.expect(t, strings.contains(raw, "Plain &lt;intro&gt; &amp; €48k ✓"))
	testing.expect(t, strings.contains(raw, "日本語 localisation"))
	testing.expect(t, strings.contains(raw, "<a:buNone/>"))
	testing.expect(t, strings.contains(raw, `lvl="0"`))
	testing.expect(t, strings.contains(raw, `lvl="1"`))
	testing.expect(t, strings.contains(raw, `lvl="2"`))
	testing.expect(t, strings.contains(raw, `<a:buChar char="•"/>`))

	// Atomic file write + refuses empty path and directory.
	testing.expect_value(t, exporter.export_pptx_file(&d, ""), exporter.Error.Write_Failed)
	testing.expect_value(t, exporter.export_pptx_file(&d, "/tmp"), exporter.Error.Write_Failed)

	path := "/tmp/visideck_export_pptx_unit_test.pptx"
	_ = os.remove(path)
	defer _ = os.remove(path)
	if !testing.expect_value(t, exporter.export_pptx_file(&d, path), exporter.Error.None) {
		return
	}
	disk, rerr := os.read_entire_file(path, context.allocator)
	if !testing.expect(t, rerr == nil) {
		return
	}
	defer delete(disk)
	testing.expect(t, slice.equal(disk, a))
}

// A moved body is written where the deck stores it: both use EMU.
@(test)
test_export_pptx_follows_stored_box_geometry :: proc(t: ^testing.T) {
	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"Placed", "Default"}), deck.Error.None) {
		return
	}
	defer deck.destroy(&d)
	order, _ := deck.slide_order(&d)
	body, berr := deck.find_body(&d, order[0])
	testing.expect_value(t, berr, deck.Error.None)
	moved := deck.Box_Rect{1_000_000, 2_000_000, 5_000_000, 3_000_000}
	testing.expect(t, deck.set_box_rect(&d, deck.target_of(body), moved, {author = 1, origin = .Human}).changed)

	bytes, err := exporter.export_pptx_bytes(&d)
	if !testing.expect_value(t, err, exporter.Error.None) {
		return
	}
	defer delete(bytes)
	// Entries are stored uncompressed, so slide XML is searchable in place.
	text := string(bytes)
	testing.expect(t, strings.contains(text, `<a:off x="1000000" y="2000000"/><a:ext cx="5000000" cy="3000000"/>`), "moved body not written at its stored EMU")
	testing.expect(t, strings.contains(text, `<a:off x="727881" y="2365612"/>`), "default body missing on the unmoved slide")
}

@(test)
test_export_pptx_speaker_notes :: proc(t: ^testing.T) {
	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"Intro", "Silent"}), deck.Error.None) {
		return
	}
	defer deck.destroy(&d)
	_, add_err := deck.add_slide(&d, "Closing", {author = 1, origin = .Human})
	if !testing.expect_value(t, add_err, deck.Error.None) {
		return
	}
	order, count := deck.slide_order(&d)
	testing.expect_value(t, count, 3)

	n0, err0 := deck.find_notes(&d, order[0])
	testing.expect_value(t, err0, deck.Error.None)
	testing.expect_value(t, deck.commit(&d, deck.target_of(n0), "Mention Zoë & <Q4> café\r\n\nSecond note line", {author = 1, origin = .Human}).err, deck.Error.None)

	n2, err2 := deck.find_notes(&d, order[2])
	testing.expect_value(t, err2, deck.Error.None)
	testing.expect_value(t, deck.commit(&d, deck.target_of(n2), "Wrap up: \"Q&A\"", {author = 1, origin = .Human}).err, deck.Error.None)

	a, err_a := exporter.export_pptx_bytes(&d)
	if !testing.expect_value(t, err_a, exporter.Error.None) {
		return
	}
	defer delete(a)
	b, err_b := exporter.export_pptx_bytes(&d)
	if !testing.expect_value(t, err_b, exporter.Error.None) {
		return
	}
	defer delete(b)
	testing.expect(t, slice.equal(a, b), "PPTX with speaker notes must be byte-identical across runs")

	raw := string(a)
	for entry in ([]string{
		"ppt/notesMasters/notesMaster1.xml",
		"ppt/notesMasters/_rels/notesMaster1.xml.rels",
		"ppt/notesSlides/notesSlide1.xml",
		"ppt/notesSlides/_rels/notesSlide1.xml.rels",
		"ppt/notesSlides/notesSlide3.xml",
		"ppt/notesSlides/_rels/notesSlide3.xml.rels",
	}) {
		testing.expectf(t, strings.contains(raw, entry), "missing PPTX notes entry %q", entry)
	}
	testing.expect(t, strings.contains(raw, "notesSlide2.xml"), "an empty slide has its own notes page")
	testing.expect(t, strings.contains(raw, "<p:notesMasterIdLst>"))
	testing.expect(t, strings.contains(raw, "presentationml.notesMaster+xml"))
	testing.expect(t, strings.contains(raw, "presentationml.notesSlide+xml"))
	testing.expect(t, strings.contains(raw, "Mention Zoë &amp; &lt;Q4&gt; café"))
	testing.expect(t, strings.contains(raw, "Second note line"))
	testing.expect(t, strings.contains(raw, "Wrap up: &quot;Q&amp;A&quot;"))
}

@(test)
test_export_pdf_notes_pages_opt_in :: proc(t: ^testing.T) {
	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"Opening", "Closing"}), deck.Error.None) {
		return
	}
	defer deck.destroy(&d)
	order, _ := deck.slide_order(&d)
	n0, _ := deck.find_notes(&d, order[0])
	testing.expect_value(t, deck.commit(&d, deck.target_of(n0), "Private speaker note — Zoë ✓", {author = 1, origin = .Human}).err, deck.Error.None)

	slides_only, err1 := exporter.export_pdf_bytes(&d)
	if !testing.expect_value(t, err1, exporter.Error.None) {
		return
	}
	defer delete(slides_only)
	testing.expect(t, strings.contains(string(slides_only), "/MediaBox [0 0 960.00 540.00]"))
	testing.expect(t, strings.contains(string(slides_only), "/Count 2"))

	notes_pdf, err2 := exporter.export_pdf_notes_bytes(&d)
	if !testing.expect_value(t, err2, exporter.Error.None) {
		return
	}
	defer delete(notes_pdf)
	testing.expect(t, strings.contains(string(notes_pdf), "/MediaBox [0 0 612.00 792.00]"))
	testing.expect(t, strings.contains(string(notes_pdf), "/Count 2"))
	testing.expect(t, len(notes_pdf) < 80_000)

	path := "/tmp/visideck_export_pdf_notes_unit_test.pdf"
	_ = os.remove(path)
	defer _ = os.remove(path)
	if !testing.expect_value(t, exporter.export_pdf_notes_file(&d, path), exporter.Error.None) {
		return
	}
	disk, rerr := os.read_entire_file(path, context.allocator)
	if !testing.expect(t, rerr == nil) {
		return
	}
	defer delete(disk)
	testing.expect(t, strings.has_prefix(string(disk), "%PDF-1.4\n"))
}

@(test)
test_export_pdf_and_pptx_shapes_and_pictures :: proc(t: ^testing.T) {
	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"Visuals", "Second"}), deck.Error.None) {
		return
	}
	defer deck.destroy(&d)
	order, _ := deck.slide_order(&d)
	actor := deck.Actor{author = 1, origin = .Human}

	// 1. Sharp rectangle (corner_radius = 0) with semi-transparent fill.
	_, err := deck.insert_shape(&d, order[0], {
		kind          = .Rectangle,
		rect          = {600_000, 1_800_000, 2_400_000, 1_200_000},
		fill          = deck.color_from_rgba({57, 137, 81, 200}),
		outline       = deck.color_from_rgba({20, 60, 35, 255}),
		outline_width = 25_400,
		corner_radius = 0,
	}, actor)
	testing.expect_value(t, err, deck.Error.None)

	// 2. Rounded rectangle (corner_radius > 0).
	_, err = deck.insert_shape(&d, order[0], {
		kind          = .Rectangle,
		rect          = {3_400_000, 1_800_000, 2_400_000, 1_200_000},
		fill          = deck.color_from_rgba({220, 120, 40, 255}),
		outline       = deck.color_from_rgba({120, 60, 15, 255}),
		outline_width = 25_400,
		corner_radius = 180_000,
	}, actor)
	testing.expect_value(t, err, deck.Error.None)

	// 3. Ellipse.
	_, err = deck.insert_shape(&d, order[0], {
		kind          = .Ellipse,
		rect          = {6_200_000, 1_800_000, 2_200_000, 1_200_000},
		fill          = deck.color_from_rgba({45, 115, 210, 255}),
		outline       = deck.color_from_rgba({20, 50, 110, 255}),
		outline_width = 25_400,
	}, actor)
	testing.expect_value(t, err, deck.Error.None)

	// 4. Reversed diagonal line (top-right -> bottom-left: bits 0 and 3 set = 9).
	_, err = deck.insert_shape(&d, order[0], {
		kind          = .Line,
		rect          = {600_000, 3_400_000, 3_000_000, 1_000_000},
		outline       = deck.color_from_rgba({200, 30, 50, 255}),
		outline_width = 38_100,
		line_ends     = 0b1001,
	}, actor)
	testing.expect_value(t, err, deck.Error.None)

	// 5. Embedded PNG and JPEG pictures.
	png_bytes, perr := os.read_entire_file("tests/fixtures/shape-tile.png", context.allocator)
	if !testing.expect(t, perr == nil) {
		return
	}
	defer delete(png_bytes)
	jpg_bytes, jerr := os.read_entire_file("tests/fixtures/shape-tile.jpg", context.allocator)
	if !testing.expect(t, jerr == nil) {
		return
	}
	defer delete(jpg_bytes)

	_, err = deck.insert_shape(&d, order[0], {
		kind = .Picture,
		rect = {4_000_000, 3_400_000, 2_000_000, 1_500_000},
	}, actor, png_bytes, true)
	testing.expect_value(t, err, deck.Error.None)

	_, err = deck.insert_shape(&d, order[0], {
		kind = .Picture,
		rect = {6_400_000, 3_400_000, 2_000_000, 1_500_000},
	}, actor, jpg_bytes, true)
	testing.expect_value(t, err, deck.Error.None)

	// PDF export (slides-only + notes-pages) embeds images and alpha ExtGState.
	pdf, pdf_err := exporter.export_pdf_bytes(&d)
	if !testing.expect_value(t, pdf_err, exporter.Error.None) {
		return
	}
	defer delete(pdf)
	pdf_raw := string(pdf)
	testing.expect(t, strings.has_prefix(pdf_raw, "%PDF-1.4\n"))
	testing.expect(t, strings.contains(pdf_raw, "/XObject << /Im1 "))
	testing.expect(t, strings.contains(pdf_raw, "/Im2 "))
	testing.expect(t, strings.contains(pdf_raw, "/Subtype /Image"))
	testing.expect(t, strings.contains(pdf_raw, "/Filter /DCTDecode"))
	testing.expect(t, strings.contains(pdf_raw, "/ExtGState << /GS1 "))

	notes_pdf, np_err := exporter.export_pdf_notes_bytes(&d)
	if !testing.expect_value(t, np_err, exporter.Error.None) {
		return
	}
	defer delete(notes_pdf)
	testing.expect(t, strings.contains(string(notes_pdf), "/XObject << /Im1 "))

	// PPTX export writes deterministic p:sp shapes (rect, roundRect, ellipse, line)
	// and p:pic pictures with deduplicated media parts behind title & body.
	pptx_a, ea := exporter.export_pptx_bytes(&d)
	if !testing.expect_value(t, ea, exporter.Error.None) {
		return
	}
	defer delete(pptx_a)
	pptx_b, eb := exporter.export_pptx_bytes(&d)
	if !testing.expect_value(t, eb, exporter.Error.None) {
		return
	}
	defer delete(pptx_b)
	testing.expect(t, slice.equal(pptx_a, pptx_b), "PPTX with shapes and pictures must be deterministic")

	raw := string(pptx_a)
	for want in ([]string{
		`Extension="png" ContentType="image/png"`,
		`Extension="jpg" ContentType="image/jpeg"`,
		"ppt/media/image1.png",
		"ppt/media/image2.jpg",
		`<a:prstGeom prst="rect">`,
		`<a:prstGeom prst="roundRect">`,
		`<a:prstGeom prst="ellipse">`,
		`<a:prstGeom prst="line">`,
		`flipH="1"`,
		`<p:pic>`,
		`Target="../media/image1.png"`,
		`Target="../media/image2.jpg"`,
	}) {
		testing.expectf(t, strings.contains(raw, want), "PPTX missing %q", want)
	}
	// These pictures were inserted above the title.
	slide_start := strings.index(raw, `<p:sld `)
	pic_pos := strings.index(raw[slide_start:], `<p:pic>`)
	title_pos := strings.index(raw[slide_start:], `<p:ph type="title"/>`)
	testing.expect(t, slide_start >= 0 && title_pos >= 0 && pic_pos > title_pos)
}

@(test)
test_styled_pptx_reimport :: proc(t: ^testing.T) {
	d, imported: deck.Deck
	testing.expect_value(t, deck.init(&d, {"First", "Second"}), deck.Error.None)
	defer deck.destroy(&d)
	defer deck.destroy(&imported)
	s := deck.slide_by_id(&d, d.order[0])
	for f in ([3]^deck.Field{deck.title_field(s), deck.body_field(s), &s.notes}) {
		testing.expect(t, deck.commit(&d, {f.info.id, f.revision}, "Zoë & co\nNext", {}).changed)
		for bit in ([3]u8{deck.BOLD, deck.ITALIC, deck.UNDERLINE}) {
			testing.expect(t, deck.edit_format(&d, {f.info.id, f.revision}, {start=0, end=4, bit=bit, enabled=true}, {}).changed)
		}
		testing.expect(t, deck.edit_format(&d, {f.info.id, f.revision}, {start=10, end=10, align=.Right}, {}).changed)
	}
	pptx, err := exporter.export_pptx_bytes(&d)
	defer delete(pptx)
	testing.expect_value(t, err, exporter.Error.None)
	if !testing.expect(t, exporter.import_pptx(&imported, pptx)) { return }
	copy := deck.slide_by_id(&imported, imported.order[0])
	for f in ([3]^deck.Field{deck.title_field(copy), deck.body_field(copy), &copy.notes}) {
		testing.expect_value(t, string(f.text), "Zoë & co\nNext")
		testing.expect(t, deck.format_equal(f.format, deck.title_field(s).format))
	}
	testing.expect(t, !exporter.import_pptx(&imported, pptx[:16]))
	testing.expect_value(t, string(deck.title_field(copy).text), "Zoë & co\nNext")
}

@(test)
independent_text_box_pptx_round_trip :: proc(t: ^testing.T) {
	d, reopened: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Photograph","End"}), deck.Error.None)
	defer deck.destroy(&d)
	defer deck.destroy(&reopened)
	s := deck.slide_by_id(&d, d.order[0])
	png := #load("../fixtures/shape-tile.png", []u8)
	photo, photo_err := deck.insert_shape(&d, s.id, {kind = .Picture, rect = {0, 0, deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU}}, {}, png)
	testing.expect_value(t, photo_err, deck.Error.None)
	testing.expect(t, deck.change_layer(&d, {photo, d.revision}, 0, {}).changed)
	for text, i in ([2]string{"Caption","Credit"}) {
		id, e := deck.insert_text_box(&d, s.id, {100, 200+i32(i)*1000000, 3000000, 700000}, {}, points = u16(24-10*i))
		testing.expect_value(t, e, deck.Error.None)
		f := &deck.text_box(s, id).field
		testing.expect(t, deck.commit(&d, {id, f.revision}, text, {}).changed)
		testing.expect(t,deck.edit_family(&d,{id,f.revision},0,len(text),"Liberation Serif",{}).changed)
		testing.expect(t,deck.edit_format(&d,{id,f.revision},{start=0,end=len(text),property=.Size,value={size=u16(4000-2600*i)}},{}).changed)
		testing.expect(t,deck.edit_format(&d,{id,f.revision},{start=0,end=len(text),property=.Ink,value={ink=0x01ffffff}},{}).changed)
		testing.expect(t, deck.edit_format(&d, {id, f.revision}, {start = 0, end = len(text), bit = deck.ITALIC, enabled = true}, {}).changed)
	}
	b := &s.boxes[1]
	testing.expect(t, deck.change_layer(&d, {b.field.info.id, b.field.revision}, 2, {}).changed)
	bytes, e := exporter.export_pptx_bytes(&d)
	defer delete(bytes)
	if !testing.expect_value(t, e, exporter.Error.None) || !testing.expect(t, exporter.import_pptx(&reopened, bytes)) { return }
	s = deck.slide_by_id(&reopened, reopened.order[0])
	testing.expect_value(t, deck.layer_count(s), 5)
	testing.expect_value(t, len(s.shapes), 1)
	testing.expect_value(t, deck.layer_id(s, 0), s.shapes[0].id)
	testing.expect_value(t, s.shapes[0].kind, deck.Shape_Kind.Picture)
	for ordinal, i in ([2]int{4, 2}) {
		b := deck.text_box(s, deck.layer_id(s, ordinal))
		if !testing.expect(t, b != nil) { return }
		testing.expect_value(t, string(b.field.text), i == 0 ? "Caption" : "Credit")
		style:=deck.character_at(b.field.format,0)
		testing.expect_value(t,deck.font_name(&reopened.fonts,style.family),"Liberation Serif")
		testing.expect_value(t,style.size,u16(4000-2600*i))
		testing.expect_value(t,style.ink,u32(0x01ffffff))
		testing.expect_value(t, deck.box_points(b), u16(24-10*i))
		testing.expect_value(t, b.field.rect.y, 200+i32(i)*1000000)
		testing.expect_value(t, deck.style_at(b.field.format, 0), deck.ITALIC)
	}
}

@(test)
picture_overflow_round_trips_through_pptx :: proc(t: ^testing.T) {
	d, imported: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Photo", "End"}), deck.Error.None)
	defer deck.destroy(&d)
	defer deck.destroy(&imported)
	source := #load("../fixtures/shape-tile.jpg", []u8)
	// Asymmetric overflow on different edges of two uses of the same image.
	rects := [2]deck.Box_Rect{{-1000000,200000,4000000,2000000},{100000,5858000,6000000,4000000}}
	for r in rects {
		_, e := deck.insert_shape(&d, d.order[0], {kind=.Picture, rect=r}, {}, source)
		testing.expect_value(t, e, deck.Error.None)
	}
	pptx, e := exporter.export_pptx_bytes(&d)
	defer delete(pptx)
	if !testing.expect_value(t,e,exporter.Error.None) || !testing.expect(t,exporter.import_pptx(&imported,pptx)) { return }
	s := deck.slide_by_id(&imported, imported.order[0])
	if !testing.expect_value(t,len(s.shapes),2) { return }
	for sh,i in s.shapes { testing.expect_value(t, sh.rect, rects[i]) }
	testing.expect_value(t, len(imported.pictures), 1)
	testing.expect_value(t, string(imported.pictures[0].bytes), string(source))
}

@(private = "file")
extract_pdf_fontfile2_streams :: proc(pdf: []u8, allocator := context.allocator) -> [dynamic][]u8 {
	out := make([dynamic][]u8, 0, 4, allocator)
	raw := string(pdf)
	pos := 0
	for pos < len(raw) {
		marker := strings.index(raw[pos:], "/Length1 ")
		if marker < 0 { break }
		header_start := pos + marker
		stream_marker := strings.index(raw[header_start:], "stream\n")
		if stream_marker < 0 { break }
		header := raw[header_start : header_start + stream_marker]
		flate := strings.contains(header, "/Filter /FlateDecode")
		len_idx := strings.index(header, "/Length ")
		if len_idx < 0 {
			pos = header_start + stream_marker + 7
			continue
		}
		len_str := header[len_idx + 8:]
		stream_len := 0
		for b in len_str {
			if b >= '0' && b <= '9' {
				stream_len = stream_len * 10 + int(b - '0')
			} else {
				break
			}
		}
		data_start := header_start + stream_marker + 7
		if stream_len <= 0 || data_start + stream_len > len(pdf) {
			pos = data_start
			continue
		}
		payload := pdf[data_start : data_start + stream_len]
		if flate {
			buf := make([dynamic]u8, 0, 1024, allocator)
			if deflate.decompress_zlib(&buf, payload, allocator = allocator) == nil {
				append(&out, buf[:])
			} else {
				delete(buf)
			}
		} else {
			copied := make([]u8, len(payload), allocator)
			copy(copied, payload)
			append(&out, copied)
		}
		pos = data_start + stream_len
	}
	return out
}

@(test)
test_export_pdf_embeds_fallback_font_for_symbols :: proc(t: ^testing.T) {
	// Pick a primary deck font that genuinely lacks these symbols.
	primary_path := ""
	for candidate in exporter.DEFAULT_PRIMARY_FONTS {
		if bytes, err := os.read_entire_file(candidate, context.allocator); err == nil {
			defer delete(bytes)
			if tf, ok := exporter.ttf_parse(bytes); ok {
				if exporter.ttf_lookup_glyph(&tf, '∀') == 0 && exporter.ttf_lookup_glyph(&tf, '★') == 0 {
					primary_path = candidate
					break
				}
			}
		}
	}
	if primary_path == "" {
		return
	}

	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"Proof: ∀x ∈ S ⇒ x ★", "Notes"}), deck.Error.None) {
		return
	}
	defer deck.destroy(&d)
	s := deck.slide_by_id(&d, d.order[0])
	res := deck.commit(&d, {deck.body_field(s).info.id, deck.body_field(s).revision}, "Currency ₹ and fraction ⅕", {author = 1, origin = .Human})
	testing.expect_value(t, res.err, deck.Error.None)

	pdf, err := exporter.export_pdf_bytes(&d, {font_path = primary_path})
	if !testing.expect_value(t, err, exporter.Error.None) {
		return
	}
	defer delete(pdf)

	streams := extract_pdf_fontfile2_streams(pdf)
	defer {
		for sbytes in streams { delete(sbytes) }
		delete(streams)
	}
	// Primary font plus at least one embedded fallback subset font.
	testing.expect(t, len(streams) >= 2, "expected embedded fallback TrueType font alongside primary font")

	// Check that every symbol absent from the primary font is covered by a real
	// non-zero glyph in one of the embedded fallback subset fonts (streams[1:]).
	symbols := [?]rune{'∀', '∈', '⇒', '★', '₹', '⅕'}
	for sym in symbols {
		covered := false
		for sbytes in streams[1:] {
			if tf, ok := exporter.ttf_parse(sbytes); ok {
				if exporter.ttf_lookup_glyph(&tf, sym) != 0 {
					covered = true
					break
				}
			}
		}
		testing.expectf(t, covered, "embedded fallback font must cover symbol U+%04X", u32(sym))
	}
}

@(test)
test_v10_migration_preserves_pdf_and_pptx_output :: proc(t: ^testing.T) {
	fixtures := [?]string{
		"tests/fixtures/four-slides-v1.vdeck",
		"tests/fixtures/four-slides-v2.vdeck",
		"tests/fixtures/six-slides-v2.vdeck",
		"tests/fixtures/two-slides-body-v2.vdeck",
		"tests/fixtures/text-box-v8.vdeck",
	}
	for path in fixtures {
		raw, rerr := os.read_entire_file(path, context.allocator)
		if !testing.expectf(t, rerr == nil, "read fixture %s", path) { continue }
		defer delete(raw)

		before: deck.Deck
		if !testing.expectf(t, deck.load(&before, raw) == .None, "load fixture %s", path) { continue }
		defer deck.destroy(&before)

		pdf_before, pe1 := exporter.export_pdf_bytes(&before)
		if !testing.expect_value(t, pe1, exporter.Error.None) { continue }
		defer delete(pdf_before)
		pptx_before, xe1 := exporter.export_pptx_bytes(&before)
		if !testing.expect_value(t, xe1, exporter.Error.None) { continue }
		defer delete(pptx_before)

		v10_bytes, serr := deck.save(&before)
		if !testing.expect_value(t, serr, deck.Codec_Error.None) { continue }
		defer delete(v10_bytes)

		after: deck.Deck
		if !testing.expect_value(t, deck.load(&after, v10_bytes), deck.Codec_Error.None) { continue }
		defer deck.destroy(&after)

		v10_again, aerr := deck.save(&after)
		if !testing.expect_value(t, aerr, deck.Codec_Error.None) { continue }
		defer delete(v10_again)
		testing.expect_value(t, string(v10_again), string(v10_bytes))

		pdf_after, pe2 := exporter.export_pdf_bytes(&after)
		if !testing.expect_value(t, pe2, exporter.Error.None) { continue }
		defer delete(pdf_after)
		pptx_after, xe2 := exporter.export_pptx_bytes(&after)
		if !testing.expect_value(t, xe2, exporter.Error.None) { continue }
		defer delete(pptx_after)

		testing.expectf(t, string(pdf_after) == string(pdf_before), "%s: PDF bytes differ after v10 round-trip", path)
		testing.expectf(t, string(pptx_after) == string(pptx_before), "%s: PPTX bytes differ after v10 round-trip", path)
	}
}

@(test)
locked_objects_round_trip_through_pptx :: proc(t: ^testing.T) {
	d, imported: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Locked", "End"}), deck.Error.None)
	defer deck.destroy(&d)
	defer deck.destroy(&imported)
	s := deck.slide_by_id(&d, d.order[0])
	png := #load("../fixtures/shape-tile.png", []u8)
	logo, pe := deck.insert_shape(&d, s.id, {kind = .Picture, rect = {100_000, 100_000, 1_000_000, 1_000_000}}, {}, png)
	testing.expect_value(t, pe, deck.Error.None)
	band, se := deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = {0, 6_000_000, 2_000_000, 500_000}, fill = deck.color_from_rgba({10, 20, 30, 255}), outline = deck.color_transparent()}, {})
	testing.expect_value(t, se, deck.Error.None)
	free_shape, fe := deck.insert_shape(&d, s.id, {kind = .Ellipse, rect = {3_000_000, 3_000_000, 500_000, 500_000}, fill = deck.color_from_rgba({1, 2, 3, 255}), outline = deck.color_transparent()}, {})
	testing.expect_value(t, fe, deck.Error.None)
	box, be := deck.insert_text_box(&d, s.id, {200_000, 5_000_000, 3_000_000, 600_000}, {})
	testing.expect_value(t, be, deck.Error.None)
	testing.expect(t, deck.commit(&d, {box, deck.text_box(s, box).field.revision}, "Footer note", {}).changed)
	ids := [4]dagda.Object_Id{logo, band, box, deck.title_field(s).info.id}
	testing.expect(t, deck.set_locked(&d, s.id, ids[:], true, {}).changed)

	pptx, e := exporter.export_pptx_bytes(&d)
	defer delete(pptx)
	if !testing.expect_value(t, e, exporter.Error.None) { return }
	text := string(pptx)
	testing.expect(t, strings.contains(text, `<a:picLocks noChangeAspect="1" noMove="1" noResize="1"/>`), "picture locks missing")
	testing.expect(t, strings.contains(text, `<a:spLocks noGrp="1" noMove="1" noResize="1"/>`), "title locks missing")
	testing.expect(t, strings.contains(text, `<p:cNvSpPr txBox="1"><a:spLocks noMove="1" noResize="1"/></p:cNvSpPr>`), "text box locks missing")
	testing.expect_value(t, strings.count(text, `noMove="1"`), 4)

	if !testing.expect(t, exporter.import_pptx(&imported, pptx)) { return }
	r := deck.slide_by_id(&imported, imported.order[0])
	if !testing.expect_value(t, len(r.shapes), 3) { return }
	testing.expect(t, r.shapes[0].locked && r.shapes[1].locked && !r.shapes[2].locked)
	testing.expect(t, deck.title_ph(r).locked)
	testing.expect(t, !deck.body_ph(r).locked)
	locked_boxes := 0
	for b in r.boxes { if b.live && b.locked { locked_boxes += 1 } }
	testing.expect_value(t, locked_boxes, 1)
	_ = free_shape
}

// Text inside rectangles and ellipses goes to PDF and PPTX, and comes back
// from PPTX with its alignment, anchor, size and formatting.
@(test)
shape_text_exports_and_round_trips_through_pptx :: proc(t: ^testing.T) {
	d, reopened: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Shapes", "End"}), deck.Error.None)
	defer deck.destroy(&d)
	defer deck.destroy(&reopened)
	s := deck.slide_by_id(&d, d.order[0])
	actor := deck.Actor{author = 1, origin = .Human}
	plain_pdf, _ := exporter.export_pdf_bytes(&d)
	defer delete(plain_pdf)

	ellipse, _ := deck.insert_shape(&d, s.id, {kind = .Ellipse, rect = {600_000, 1_800_000, 3_000_000, 1_600_000},
		fill = deck.color_from_rgba({20, 40, 90, 255}), outline = deck.color_from_rgba({0, 0, 0, 255}), outline_width = 12_700}, actor)
	rect, _ := deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = {4_400_000, 1_800_000, 3_000_000, 1_600_000},
		fill = deck.color_from_rgba({250, 250, 240, 255})}, actor)
	target :: proc(d: ^deck.Deck, id: dagda.Object_Id) -> dagda.Action_Target {
		_, sh, _ := deck.find_shape(d, id)
		return {id = id, base_revision = sh.revision}
	}
	testing.expect(t, deck.commit(&d, target(&d, ellipse), "Grow <fast>\nsecond", actor).changed)
	testing.expect(t, deck.edit_format(&d, target(&d, ellipse), {start = 0, end = 4, bit = deck.BOLD, enabled = true}, actor).changed)
	testing.expect(t, deck.edit_format(&d, target(&d, ellipse), {start = 12, end = 12, align = .Left}, actor).changed)
	testing.expect(t, deck.set_shape_text_valign(&d, target(&d, ellipse), .Bottom, actor).changed)
	testing.expect(t, deck.set_shape_text_size(&d, target(&d, ellipse), 24, actor).changed)
	testing.expect(t, deck.commit(&d, target(&d, rect), "Plain", actor).changed)

	pdf, pdf_err := exporter.export_pdf_bytes(&d)
	defer delete(pdf)
	testing.expect_value(t, pdf_err, exporter.Error.None)
	testing.expect(t, len(pdf) > len(plain_pdf))

	pptx, e := exporter.export_pptx_bytes(&d)
	defer delete(pptx)
	if !testing.expect_value(t, e, exporter.Error.None) { return }
	raw := string(pptx)
	for want in ([]string{`anchor="b"`, `anchor="ctr"`, `<a:t>Grow</a:t>`, `&lt;fast&gt;`, `<a:pPr algn="l"/>`, `sz="2400"`, `<a:prstGeom prst="ellipse"><a:avLst/></a:prstGeom>`}) {
		testing.expectf(t, strings.contains(raw, want), "PPTX missing %q", want)
	}
	if !testing.expect(t, exporter.import_pptx(&reopened, pptx)) { return }
	back := deck.slide_by_id(&reopened, reopened.order[0])
	found := 0
	for &sh in back.shapes {
		if sh.kind == .Ellipse {
			found += 1
			testing.expect(t, sh.has_text)
			testing.expect_value(t, string(sh.text.text), "Grow <fast>\nsecond")
			testing.expect_value(t, deck.shape_paragraph_align(sh.text.format, 0), dagda.Label_H_Align.Center)
			testing.expect_value(t, deck.shape_paragraph_align(sh.text.format, 1), dagda.Label_H_Align.Left)
			testing.expect_value(t, deck.style_at(sh.text.format, 0), deck.BOLD)
			testing.expect_value(t, sh.text.body_props.valign, deck.Text_V_Align.Bottom)
			testing.expect_value(t, deck.shape_text_points(&sh), u16(24))
		} else if sh.kind == .Rectangle {
			found += 1
			testing.expect_value(t, string(sh.text.text), "Plain")
			testing.expect_value(t, sh.text.body_props, deck.Text_Body_Props{})
			testing.expect(t, deck.format_is_empty(sh.text.format))
		}
	}
	testing.expect_value(t, found, 2)
	// What was imported saves and reloads.
	saved, serr := deck.save(&reopened)
	defer delete(saved)
	testing.expect_value(t, serr, deck.Codec_Error.None)
	again: deck.Deck
	defer deck.destroy(&again)
	testing.expect_value(t, deck.load(&again, saved), deck.Codec_Error.None)
}
