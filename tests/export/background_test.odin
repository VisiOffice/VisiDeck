package export_test

import "core:compress/deflate"
import "core:fmt"
import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import exporter "../../export"

@(private = "file")
TILE :: #load("../fixtures/shape-tile.png", []u8)

// Every content stream of a PDF, inflated, joined.
@(private = "file")
pdf_content :: proc(pdf: []u8) -> string {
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

@(private = "file")
pdf_rgb :: proc(c: dagda.Color) -> string {
	return fmt.tprintf("%.5f %.5f %.5f rg", f32(c.r) / 255, f32(c.g) / 255, f32(c.b) / 255)
}

@(private = "file")
add_master_art :: proc(d: ^deck.Deck) {
	m := &d.masters[0]
	m.art.allocator = d.allocator
	append(&m.art, deck.Art_Object{kind = .Shape, shape = {
		id = dagda.Object_Id(deck.MASTER_ID_START + 900), kind = .Rectangle, rect = {0, 0, 1_219_200, 685_800},
		fill = deck.color_from_rgba({20, 160, 40, 255}), outline = deck.color_transparent(),
	}})
}

// PDF pages draw each slide's background colour, its picture background
// (clipped to the page when it fills) and the master's art, which Hide
// Background Graphics leaves out.
@(test)
test_pdf_draws_backgrounds_and_master_art :: proc(t: ^testing.T) {
	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"Colour", "Picture"}), deck.Error.None) { return }
	defer deck.destroy(&d)
	order, _ := deck.slide_order(&d)
	teal := dagda.Color{0, 128, 128, 255}
	testing.expect(t, deck.set_slide_background(&d, order[0], deck.solid_background(deck.color_from_rgba(teal)), {}).changed)
	testing.expect(t, deck.set_slide_background(&d, order[1], deck.picture_background({}, .Fill), {}, TILE).changed)

	pdf, err := exporter.export_pdf_bytes(&d)
	defer delete(pdf)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	content := pdf_content(pdf)
	testing.expect(t, strings.contains(content, pdf_rgb(teal)), "slide colour")
	testing.expect(t, strings.contains(string(pdf), "/XObject << /Im1 "), "background picture embedded")
	// Filled: clipped to the page and placed over it, wider than the page.
	testing.expect(t, strings.contains(content, "q 0 0 960.00 540.00 re W n 1080.00 0 0 540.00 -60.00 0.00 cm /Im1 Do Q"), content)

	add_master_art(&d)
	pdf2, err2 := exporter.export_pdf_bytes(&d)
	defer delete(pdf2)
	if !testing.expect_value(t, err2, exporter.Error.None) { return }
	green := fmt.tprintf("%.4f %.4f %.4f rg", f32(20) / 255, f32(160) / 255, f32(40) / 255)
	testing.expect_value(t, strings.count(pdf_content(pdf2), green), 2)
	testing.expect(t, deck.set_hide_background_graphics(&d, order[0], true, {}).changed)
	pdf3, err3 := exporter.export_pdf_bytes(&d)
	defer delete(pdf3)
	if !testing.expect_value(t, err3, exporter.Error.None) { return }
	testing.expect_value(t, strings.count(pdf_content(pdf3), green), 1)
}

// PPTX writes each slide's resolved background as p:bg, a picture with its
// fill or fit, and Hide Background Graphics as showMasterSp="0"; import
// reads them back.
@(test)
test_pptx_background_round_trip :: proc(t: ^testing.T) {
	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"Colour", "Filled"}), deck.Error.None) { return }
	defer deck.destroy(&d)
	_, add_err := deck.add_slide(&d, "Fitted", {})
	testing.expect_value(t, add_err, deck.Error.None)
	_, add_err = deck.add_slide(&d, "Theme", {})
	testing.expect_value(t, add_err, deck.Error.None)
	order, _ := deck.slide_order(&d)
	teal := deck.color_from_rgba({0, 128, 128, 255})
	testing.expect(t, deck.set_slide_background(&d, order[0], deck.solid_background(teal), {}).changed)
	testing.expect(t, deck.set_hide_background_graphics(&d, order[0], true, {}).changed)
	testing.expect(t, deck.set_slide_background(&d, order[1], deck.picture_background({}, .Fill), {}, TILE).changed)
	testing.expect(t, deck.set_slide_background(&d, order[2], deck.picture_background(deck.picture_hash(TILE), .Fit), {}).changed)

	pptx, err := exporter.export_pptx_bytes(&d)
	defer delete(pptx)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	raw := string(pptx)
	testing.expect(t, strings.contains(raw, `showMasterSp="0"`))
	testing.expect_value(t, strings.count(raw, `showMasterSp="0"`), 1)
	testing.expect(t, strings.contains(raw, `<p:bg><p:bgPr><a:solidFill><a:srgbClr val="008080"/></a:solidFill>`))
	// The 2:1 picture fills 16:9 by cropping its sides and fits with bands
	// above and below.
	testing.expect(t, strings.contains(raw, `<a:blipFill dpi="0" rotWithShape="1"><a:blip r:embed="rId3"/><a:srcRect l="5556" t="0" r="5556" b="0"/><a:stretch><a:fillRect/></a:stretch></a:blipFill>`), "filled picture")
	testing.expect(t, strings.contains(raw, `<a:srcRect/><a:stretch><a:fillRect l="0" t="5556" r="0" b="5556"/></a:stretch>`), "fitted picture")
	testing.expect_value(t, strings.count(raw, `Target="../media/image1.png"`), 2)

	imported: deck.Deck
	defer deck.destroy(&imported)
	if !testing.expect(t, exporter.import_pptx(&imported, pptx)) { return }
	got, _ := deck.slide_order(&imported)
	s0 := deck.slide_by_id(&imported, got[0])
	testing.expect_value(t, s0.background, deck.solid_background(teal))
	testing.expect(t, !s0.show_master_shapes)
	s1 := deck.slide_by_id(&imported, got[1])
	testing.expect_value(t, s1.background.kind, deck.Background_Kind.Picture)
	testing.expect_value(t, s1.background.fit, deck.Background_Fit.Fill)
	testing.expect_value(t, s1.background.image, deck.picture_hash(TILE))
	testing.expect(t, s1.show_master_shapes)
	s2 := deck.slide_by_id(&imported, got[2])
	testing.expect_value(t, s2.background.fit, deck.Background_Fit.Fit)
	// The theme's own colour comes back as no override at all.
	s3 := deck.slide_by_id(&imported, got[3])
	testing.expect_value(t, s3.background.kind, deck.Background_Kind.Inherit)
	testing.expect(t, deck.picture_by_hash(&imported, deck.picture_hash(TILE)) != nil)

	// Exported again, the deck is the same file.
	again, again_err := exporter.export_pptx_bytes(&imported)
	defer delete(again)
	testing.expect_value(t, again_err, exporter.Error.None)
	testing.expect(t, string(again) == raw, "a PPTX round trip keeps the backgrounds")
}
