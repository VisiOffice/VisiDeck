package export_test

import "core:fmt"
import "core:strings"
import "core:testing"
import ozip "office:zip"
import deck "../../deck"
import exporter "../../export"

// Slide sections: presentation.xml can group its slides into named
// sections, in a p14:sectionLst under p:extLst whose p14:sldId entries name
// slides by id and carry no relationship. The slides are the entries of
// p:sldIdLst alone, in its order; a section entry is never a slide, even
// one naming no slide at all. The deck has no sections, so their names are
// left behind, and an export writes none.

@(private = "file")
SECTION_TITLES :: [4]string{"Opening", "Plan", "Numbers", "Close"}

// with_sections is pkg with a section list added to its presentation.xml.
// The sections list the slides out of order and name one that is not in
// the deck. The list's namespace stands in for the 2010 extension one;
// the importer treats any namespace but PresentationML's the same way.
@(private = "file")
with_sections :: proc(t: ^testing.T, pkg: []u8) -> []u8 {
	r, err := ozip.open(pkg)
	defer ozip.close(&r)
	if !testing.expect_value(t, err, ozip.Error.None) { return nil }
	entries := make([dynamic]ozip.Write_Entry, context.temp_allocator)
	bodies := make([dynamic][]u8, context.temp_allocator)
	defer for b in bodies { delete(b) }
	sections :: `<p:extLst><p:ext uri="{521415D9-36F7-43E2-AB2F-B90AF26B5E84}">` +
		`<p14:sectionLst xmlns:p14="urn:visideck:test:sections">` +
		`<p14:section name="Start" id="{00000000-0000-0000-0000-000000000001}"><p14:sldIdLst><p14:sldId id="256"/></p14:sldIdLst></p14:section>` +
		`<p14:section name="Body" id="{00000000-0000-0000-0000-000000000002}"><p14:sldIdLst><p14:sldId id="258"/><p14:sldId id="257"/><p14:sldId id="9999"/></p14:sldIdLst></p14:section>` +
		`<p14:section name="Empty" id="{00000000-0000-0000-0000-000000000003}"><p14:sldIdLst/></p14:section>` +
		`<p14:section name="End" id="{00000000-0000-0000-0000-000000000004}"><p14:sldIdLst><p14:sldId id="259"/></p14:sldIdLst></p14:section>` +
		`</p14:sectionLst></p:ext></p:extLst></p:presentation>`
	for e, i in ozip.entries(&r) {
		body, re := ozip.read_entry(&r, i)
		if !testing.expect_value(t, re, ozip.Error.None) { return nil }
		if e.name == "ppt/presentation.xml" {
			text := string(body)
			at := strings.last_index(text, "</p:presentation>")
			if !testing.expect(t, at > 0, "presentation.xml ends its root") { delete(body); return nil }
			changed := strings.concatenate({text[:at], sections, text[at + len("</p:presentation>"):]})
			delete(body)
			body = transmute([]u8)changed
		}
		append(&bodies, body)
		append(&entries, ozip.Write_Entry{name = e.name, data = body})
	}
	out, werr := ozip.write(entries[:])
	testing.expect_value(t, werr, ozip.Error.None)
	return out
}

@(private = "file")
section_deck :: proc(t: ^testing.T, d: ^deck.Deck) -> bool {
	titles := SECTION_TITLES
	if !testing.expect_value(t, deck.init(d, {titles[0], titles[1]}), deck.Error.None) { return false }
	for title in titles[2:] {
		if _, e := deck.add_slide(d, title, {}); !testing.expect_value(t, e, deck.Error.None) { return false }
	}
	return true
}

@(private = "file")
expect_slides :: proc(t: ^testing.T, d: ^deck.Deck, how: string) {
	titles := SECTION_TITLES
	if !testing.expectf(t, d.count == len(titles), "%s: %d slides, want %d", how, d.count, len(titles)) { return }
	for id, i in d.order[:d.count] {
		s := deck.slide_by_id(d, id)
		got := string(s.placeholders[deck.TITLE_SLOT].field.text)
		testing.expectf(t, got == titles[i], "%s: slide %d is %q, want %q", how, i + 1, got, titles[i])
	}
}

// import_with_sections exports d, adds sections, imports that into back
// and checks back's slides; template says which import path it must take.
@(private = "file")
import_with_sections :: proc(t: ^testing.T, d, back: ^deck.Deck, template: bool, how: string) -> bool {
	pptx, e := exporter.export_pptx_bytes(d)
	defer delete(pptx)
	if !testing.expect_value(t, e, exporter.Error.None) { return false }
	sectioned := with_sections(t, pptx)
	defer delete(sectioned)
	if sectioned == nil { return false }
	report: exporter.Import_Report
	if !testing.expectf(t, exporter.import_pptx_report(back, sectioned, &report), "%s: a deck with sections imports", how) { return false }
	testing.expect_value(t, report.template, template)
	testing.expectf(t, exporter.import_report_count(&report) == 0, "%s: sections add no import note", how)
	expect_slides(t, back, how)
	return true
}

@(private = "file")
expect_round_trip :: proc(t: ^testing.T, d: ^deck.Deck, how: string) {
	pptx, e := exporter.export_pptx_bytes(d)
	defer delete(pptx)
	if !testing.expect_value(t, e, exporter.Error.None) { return }
	again: deck.Deck
	defer deck.destroy(&again)
	if !testing.expectf(t, exporter.import_pptx(&again, pptx), "%s: the export imports", how) { return }
	expect_slides(t, &again, fmt.tprintf("%s, exported again", how))
}

@(test)
sections_import_on_the_built_in_masters :: proc(t: ^testing.T) {
	d, back: deck.Deck
	defer deck.destroy(&d)
	defer deck.destroy(&back)
	if !section_deck(t, &d) { return }
	if !import_with_sections(t, &d, &back, false, "plain") { return }
	expect_round_trip(t, &back, "plain")
}

@(test)
sections_import_with_a_template :: proc(t: ^testing.T) {
	d, back: deck.Deck
	defer deck.destroy(&d)
	defer deck.destroy(&back)
	if !section_deck(t, &d) { return }
	// An edited master exports as a template of its own, read back by the
	// template importer.
	_, res := deck.add_layout(&d, u64(d.masters[0].id), "Agenda", {})
	if !testing.expect_value(t, res.err, deck.Error.None) { return }
	if !import_with_sections(t, &d, &back, true, "template") { return }
	expect_round_trip(t, &back, "template")
}

// A section list on its own names no slides: a file whose p:sldIdLst is
// empty is still refused, rather than taking section entries for slides.
@(test)
sections_are_not_slides :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	if !section_deck(t, &d) { return }
	pptx, e := exporter.export_pptx_bytes(&d)
	defer delete(pptx)
	if !testing.expect_value(t, e, exporter.Error.None) { return }
	sectioned := with_sections(t, pptx)
	defer delete(sectioned)
	if sectioned == nil { return }
	// Rename the slide list's tags (same length, so the stored sizes hold)
	// so only the section entries are left named sldId.
	r, err := ozip.open(sectioned)
	defer ozip.close(&r)
	if !testing.expect_value(t, err, ozip.Error.None) { return }
	entries := make([dynamic]ozip.Write_Entry, context.temp_allocator)
	bodies := make([dynamic][]u8, context.temp_allocator)
	defer for b in bodies { delete(b) }
	for en, i in ozip.entries(&r) {
		body, re := ozip.read_entry(&r, i)
		if !testing.expect_value(t, re, ozip.Error.None) { return }
		if en.name == "ppt/presentation.xml" {
			text, _ := strings.replace_all(string(body), "<p:sldId ", "<p:sldXx ", context.temp_allocator)
			copy(body, text)
		}
		append(&bodies, body)
		append(&entries, ozip.Write_Entry{name = en.name, data = body})
	}
	out, werr := ozip.write(entries[:])
	defer delete(out)
	if !testing.expect_value(t, werr, ozip.Error.None) { return }
	back: deck.Deck
	defer deck.destroy(&back)
	testing.expect(t, !exporter.import_pptx(&back, out), "section entries alone are not slides")
}
