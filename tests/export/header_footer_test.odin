package export_test

import "core:compress/deflate"
import "core:fmt"
import "core:strings"
import "core:testing"
import deck "../../deck"
import exporter "../../export"

@(private = "file")
TODAY :: deck.Calendar_Date{2026, 12, 8}

@(private = "file")
settings :: proc(flags: u8, footer := "", date := "", format := deck.Date_Format.ISO) -> deck.Header_Footer {
	return {flags = flags, date_format = format, date_text = transmute([]u8)date, footer_text = transmute([]u8)footer}
}

// A four-slide deck: a title slide, then slides that show the deck's date,
// footer and number, the third with its own footer and a fixed date.
@(private = "file")
footer_deck :: proc(t: ^testing.T, d: ^deck.Deck) -> bool {
	if !testing.expect_value(t, deck.init(d, {"Title", "Second"}), deck.Error.None) { return false }
	for title in ([2]string{"Third", "Fourth"}) {
		if _, err := deck.add_slide(d, title, {}); !testing.expect_value(t, err, deck.Error.None) { return false }
	}
	order, _ := deck.slide_order(d)
	all := settings(deck.FOOTER_SHOW_DATE | deck.FOOTER_DATE_AUTO | deck.FOOTER_SHOW_FOOTER | deck.FOOTER_SHOW_SLIDE_NUMBER | deck.FOOTER_DONT_SHOW_ON_TITLE, "Quarterly review & plan", format = .Long)
	if !testing.expect(t, deck.apply_header_footer_to_all(d, order[0], all, {}).changed) { return false }
	own := settings(deck.FOOTER_SHOW_DATE | deck.FOOTER_SHOW_FOOTER, "Appendix", "Draft")
	return testing.expect(t, deck.set_slide_header_footer(d, order[2], own, {}).changed)
}

// Every content stream of a PDF, inflated, joined.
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

// PowerPoint gets dt, ftr and sldNum placeholders on each slide that shows
// them, a slide number and an updating date as fields, and the deck's own
// settings on the master; reading the file back gives the same settings,
// and the same file again.
@(test)
test_pptx_header_footer_round_trip :: proc(t: ^testing.T) {
	d: deck.Deck
	if !footer_deck(t, &d) { return }
	defer deck.destroy(&d)
	pptx, err := exporter.export_pptx_bytes(&d, today = TODAY)
	defer delete(pptx)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	raw := string(pptx)
	// The master, then slides 2, 3 and 4; the title slide shows none.
	testing.expect_value(t, strings.count(raw, `<p:ph type="ftr" sz="quarter" idx="11"/>`), 4)
	testing.expect_value(t, strings.count(raw, `<p:ph type="sldNum" sz="quarter" idx="12"/>`), 3)
	testing.expect_value(t, strings.count(raw, `<p:ph type="dt" sz="quarter" idx="10"/>`), 4)
	testing.expect(t, strings.contains(raw, `<a:t>Quarterly review &amp; plan</a:t>`))
	testing.expect(t, strings.contains(raw, `type="slidenum"><a:rPr lang="en-US" sz="1200">`))
	testing.expect(t, strings.contains(raw, `<a:t>2</a:t></a:fld>`))
	testing.expect(t, strings.contains(raw, `<a:t>4</a:t></a:fld>`))
	testing.expect(t, strings.contains(raw, `<a:t>‹#›</a:t></a:fld>`), "the master's number")
	testing.expect(t, strings.contains(raw, `type="datetime4"><a:rPr lang="en-US" sz="1200">`))
	testing.expect(t, strings.contains(raw, `<a:t>December 8, 2026</a:t></a:fld>`))
	testing.expect(t, strings.contains(raw, `<a:t>Draft</a:t></a:r>`))
	testing.expect(t, strings.contains(raw, `<p:hf hdr="0"><p:extLst>`))
	testing.expect(t, strings.contains(raw, `notOnTitle="1" dateFormat="long"/>`))
	testing.expect(t, strings.index(raw, `</p:sldLayoutIdLst>`) < strings.index(raw, `<p:hf `) && strings.index(raw, `<p:hf `) < strings.index(raw, `<p:txStyles>`))

	imported: deck.Deck
	defer deck.destroy(&imported)
	if !testing.expect(t, exporter.import_pptx(&imported, pptx)) { return }
	testing.expect(t, deck.header_footer_equal(imported.footer, d.footer))
	want, _ := deck.slide_order(&d)
	got, count := deck.slide_order(&imported)
	testing.expect_value(t, count, 4)
	for i in 0 ..< count {
		a, b := deck.slide_by_id(&d, want[i]), deck.slide_by_id(&imported, got[i])
		testing.expect_value(t, b.has_footer_override, a.has_footer_override)
		if a.has_footer_override { testing.expect(t, deck.header_footer_equal(a.footer, b.footer)) }
	}
	again, again_err := exporter.export_pptx_bytes(&imported, today = TODAY)
	defer delete(again)
	testing.expect_value(t, again_err, exporter.Error.None)
	testing.expect(t, string(again) == raw, "a PPTX round trip keeps headers and footers")
}

// A deck without headers or footers writes none, and a slide that turns
// everything off has settings of its own after a round trip.
@(test)
test_pptx_without_header_footer :: proc(t: ^testing.T) {
	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"Plain", "Deck"}), deck.Error.None) { return }
	defer deck.destroy(&d)
	pptx, err := exporter.export_pptx_bytes(&d, today = TODAY)
	defer delete(pptx)
	testing.expect_value(t, err, exporter.Error.None)
	raw := string(pptx)
	testing.expect(t, !strings.contains(raw, `<p:hf`))
	testing.expect(t, !strings.contains(raw, `type="ftr"`) && !strings.contains(raw, `type="sldNum"`) && !strings.contains(raw, `type="dt"`))
	imported: deck.Deck
	defer deck.destroy(&imported)
	if !testing.expect(t, exporter.import_pptx(&imported, pptx)) { return }
	testing.expect(t, !deck.deck_uses_header_footer(&imported))

	order, _ := deck.slide_order(&d)
	testing.expect(t, deck.apply_header_footer_to_all(&d, order[0], settings(deck.FOOTER_SHOW_SLIDE_NUMBER), {}).changed)
	testing.expect(t, deck.set_slide_header_footer(&d, order[1], settings(0), {}).changed)
	off, off_err := exporter.export_pptx_bytes(&d, today = TODAY)
	defer delete(off)
	testing.expect_value(t, off_err, exporter.Error.None)
	back: deck.Deck
	defer deck.destroy(&back)
	if !testing.expect(t, exporter.import_pptx(&back, off)) { return }
	got, _ := deck.slide_order(&back)
	testing.expect(t, !deck.slide_by_id(&back, got[0]).has_footer_override)
	second := deck.slide_by_id(&back, got[1])
	testing.expect(t, second.has_footer_override && second.footer.flags == 0)
}

// PDF pages draw each shown item clipped to its placeholder, and no more.
@(test)
test_pdf_draws_header_footer :: proc(t: ^testing.T) {
	d: deck.Deck
	if !testing.expect_value(t, deck.init(&d, {"Plain", "Deck"}), deck.Error.None) { return }
	defer deck.destroy(&d)
	clip :: proc(r: deck.Box_Rect) -> string {
		page := deck.slide_bounds(r, {width = 960, height = 540}, {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU})
		return fmt.tprintf("q %.2f %.2f %.2f %.2f re W n", page.x, 540 - page.y - page.height, page.width, page.height)
	}
	before, err := exporter.export_pdf_bytes(&d, {today = TODAY})
	defer delete(before)
	testing.expect_value(t, err, exporter.Error.None)
	testing.expect(t, !strings.contains(pdf_streams(before), clip(deck.DEFAULT_FOOTER_RECT)))

	order, _ := deck.slide_order(&d)
	testing.expect(t, deck.apply_header_footer_to_all(&d, order[0], settings(deck.FOOTER_SHOW_FOOTER | deck.FOOTER_SHOW_SLIDE_NUMBER, "Quarterly review"), {}).changed)
	after, after_err := exporter.export_pdf_bytes(&d, {today = TODAY})
	defer delete(after)
	testing.expect_value(t, after_err, exporter.Error.None)
	content := pdf_streams(after)
	testing.expect_value(t, strings.count(content, clip(deck.DEFAULT_FOOTER_RECT)), 2)
	testing.expect_value(t, strings.count(content, clip(deck.DEFAULT_SLIDE_NUMBER_RECT)), 2)
	testing.expect_value(t, strings.count(content, clip(deck.DEFAULT_DATE_RECT)), 0)

	// Back to none: the same file as before.
	testing.expect_value(t, deck.undo(&d, {}).err, deck.Error.None)
	again, again_err := exporter.export_pdf_bytes(&d, {today = TODAY})
	defer delete(again)
	testing.expect_value(t, again_err, exporter.Error.None)
	testing.expect(t, string(again) == string(before))
}
