package export_test

import "core:strings"
import "core:testing"
import "office:opc"
import "dagda:dagda"
import deck "../../deck"
import exporter "../../export"

// A justified paragraph is written as algn="just" and read back as
// Justify, in a placeholder, a text box and a shape (#52).

@(private = "file")
JUSTIFIED :: "Quarterly results came in ahead of plan across every region.\nSecond paragraph"

@(private = "file")
justify_part :: proc(t: ^testing.T, pkg: []u8, name: string) -> string {
	z, err := opc.open(pkg)
	if !testing.expect_value(t, err, opc.Error.None) { return "" }
	defer opc.close(&z)
	data, e := opc.read_part_bytes(&z, strings.concatenate({"/", name}, context.temp_allocator), context.temp_allocator)
	if !testing.expectf(t, e == .None, "%s is in the package and reads: %v", name, e) { return "" }
	return string(data)
}

// The first paragraph of the body, a text box and a rectangle's text is
// justified; the second keeps its default.
@(private = "file")
justify_deck :: proc(t: ^testing.T, d: ^deck.Deck) -> bool {
	if !testing.expect_value(t, deck.init(d, {"Results", "Next"}), deck.Error.None) { return false }
	s := deck.slide_by_id(d, d.order[0])
	body := deck.body_field(s)
	testing.expect(t, deck.commit(d, {body.info.id, body.revision}, JUSTIFIED, {}).changed)
	testing.expect(t, deck.edit_format(d, {body.info.id, body.revision}, {start = 0, end = 0, align = .Justify}, {}).changed)
	box, e := deck.insert_text_box(d, s.id, {914_400, 4_000_000, 3_000_000, 1_500_000}, {})
	if !testing.expect_value(t, e, deck.Error.None) { return false }
	f := &deck.text_box(s, box).field
	testing.expect(t, deck.commit(d, {box, f.revision}, JUSTIFIED, {}).changed)
	testing.expect(t, deck.edit_format(d, {box, f.revision}, {start = 0, end = 0, align = .Justify}, {}).changed)
	rect, _ := deck.insert_shape(d, s.id, {kind = .Rectangle, rect = {4_400_000, 4_000_000, 3_000_000, 1_600_000}, fill = deck.color_from_rgba({250, 250, 240, 255})}, {})
	_, sh, _ := deck.find_shape(d, rect)
	testing.expect(t, deck.commit(d, {rect, sh.revision}, JUSTIFIED, {}).changed)
	_, sh, _ = deck.find_shape(d, rect)
	testing.expect(t, deck.edit_format(d, {rect, sh.revision}, {start = 0, end = 0, align = .Justify}, {}).changed)
	return true
}

@(private = "file")
expect_justify_deck :: proc(t: ^testing.T, d: ^deck.Deck, how: string) {
	s := deck.slide_by_id(d, d.order[0])
	body := deck.body_field(s)
	testing.expectf(t, string(body.text) == JUSTIFIED, "%s: body text %q", how, string(body.text))
	testing.expectf(t, deck.alignment_at(body.format, 0) == .Justify, "%s: body paragraph 0 is %v", how, deck.alignment_at(body.format, 0))
	testing.expectf(t, deck.alignment_at(body.format, 1) == .Left, "%s: body paragraph 1 is %v", how, deck.alignment_at(body.format, 1))
	if testing.expectf(t, len(s.boxes) == 1, "%s: one text box", how) {
		f := s.boxes[0].field.format
		testing.expectf(t, deck.alignment_at(f, 0) == .Justify, "%s: box paragraph 0 is %v", how, deck.alignment_at(f, 0))
		testing.expectf(t, deck.alignment_at(f, 1) == .Left, "%s: box paragraph 1 is %v", how, deck.alignment_at(f, 1))
	}
	found := false
	for &sh in s.shapes {
		if sh.kind != .Rectangle || !sh.has_text { continue }
		found = true
		testing.expectf(t, deck.shape_paragraph_align(sh.text.format, 0) == .Justify, "%s: shape paragraph 0 is %v", how, deck.shape_paragraph_align(sh.text.format, 0))
		testing.expectf(t, deck.shape_paragraph_align(sh.text.format, 1) == .Center, "%s: shape paragraph 1 is %v", how, deck.shape_paragraph_align(sh.text.format, 1))
	}
	testing.expectf(t, found, "%s: the rectangle keeps its text", how)
}

@(test)
justify_is_written_and_read_as_just :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	if !justify_deck(t, &d) { return }
	// The deck model hands Justify to Dagda's labels.
	body := deck.body_field(deck.slide_by_id(&d, d.order[0]))
	testing.expect_value(t, len(body.format.aligns), 1)
	if len(body.format.aligns) == 1 {
		testing.expect_value(t, body.format.aligns[0], dagda.Text_Paragraph_Align{paragraph = 0, align = .Justify})
	}

	testing.expect(t, exporter.pptx_template_is_builtin(&d))
	data, err := exporter.export_pptx_bytes(&d)
	defer delete(data)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	slide := justify_part(t, data, "ppt/slides/slide1.xml")
	// Body, text box and shape each write one justified paragraph.
	testing.expect_value(t, strings.count(slide, `<a:pPr algn="just"`), 3)
	back: deck.Deck
	defer deck.destroy(&back)
	if !testing.expect(t, exporter.import_pptx(&back, data)) { return }
	expect_justify_deck(t, &back, "built-in master")
}

@(test)
justify_round_trips_through_a_pptx_template :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	if !justify_deck(t, &d) { return }
	// An edited master exports as a template of its own, which is read
	// back by the template importer.
	_, res := deck.add_layout(&d, u64(d.masters[0].id), "Results", {})
	if !testing.expect_value(t, res.err, deck.Error.None) { return }
	testing.expect(t, !exporter.pptx_template_is_builtin(&d))
	data, err := exporter.export_pptx_bytes(&d)
	defer delete(data)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	back: deck.Deck
	defer deck.destroy(&back)
	report: exporter.Import_Report
	if !testing.expect(t, exporter.import_pptx_report(&back, data, &report)) { return }
	testing.expect(t, report.template)
	expect_justify_deck(t, &back, "template")
}
