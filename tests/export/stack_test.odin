package export_test

import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import exporter "../../export"

// A row of three cards (#86) whose middle text is long, laid out with the
// PDF layout's own fonts.
@(private = "file")
stack_cards :: proc(t: ^testing.T, d: ^deck.Deck) -> (s: ^deck.Slide, group: dagda.Object_Id, cards: [3]dagda.Object_Id) {
	testing.expect_value(t, deck.init(d, {"Stacked", "End"}), deck.Error.None)
	s = deck.slide_by_id(d, d.order[0])
	ink := deck.color_from_rgba({30, 60, 120, 255})
	texts := [3]string{"First", "A much longer middle card that wraps", "Third"}
	for i in 0 ..< 3 {
		id, err := deck.insert_shape(d, s.id, {kind = .Rectangle, rect = {i32(1_000_000 + 3_000_000 * i), 2_000_000, 2_500_000, 900_000}, fill = ink}, {})
		testing.expect_value(t, err, deck.Error.None)
		snap, _ := deck.text_snapshot(d, id)
		testing.expect_value(t, deck.commit(d, deck.target_of(snap), texts[i], {}).err, deck.Error.None)
		cards[i] = id
	}
	res: deck.Commit_Result
	group, res = deck.group_objects(d, s.id, cards[:], {}, "Cards")
	testing.expect_value(t, res.err, deck.Error.None)
	g := deck.group_by_id(s, group)
	st := deck.Stack_Layout{direction = .Row, align = .Start, gap = 20 * deck.EMU_PER_POINT, padding = 10 * deck.EMU_PER_POINT, hug_width = true, hug_height = true}
	testing.expect_value(t, deck.set_stack(d, {id = group, base_revision = g.revision}, st, {}).err, deck.Error.None)
	return
}

@(test)
stacks_export_where_the_editor_puts_them :: proc(t: ^testing.T) {
	// Without a TrueType font on this system the deck's estimate is used.
	_ = exporter.install_stack_measure()
	defer exporter.uninstall_stack_measure()
	d, flat, imported: deck.Deck
	s, group, cards := stack_cards(t, &d)
	defer deck.destroy(&d)
	defer deck.destroy(&flat)
	defer deck.destroy(&imported)
	// Text sets each card's height; the longer middle card is the tallest.
	a, b := deck.object_rect(&d, s, cards[0])
	mid, _ := deck.object_rect(&d, s, cards[1])
	testing.expect(t, b && mid.height > a.height)

	// The same deck with the stack settings taken away draws the same PDF:
	// exports read the stored rectangles.
	data, err := deck.save(&d, context.allocator)
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(data)
	testing.expect_value(t, deck.init(&flat, {"x", "y"}), deck.Error.None)
	testing.expect_value(t, deck.load(&flat, data), deck.Codec_Error.None)
	fs := deck.slide_by_id(&flat, flat.order[0])
	fg := deck.group_by_id(fs, group)
	testing.expect_value(t, deck.set_stack(&flat, {id = group, base_revision = fg.revision}, {}, {}).err, deck.Error.None)
	for c in cards {
		r1, _ := deck.object_rect(&d, s, c)
		r2, _ := deck.object_rect(&flat, fs, c)
		testing.expect_value(t, r2, r1)
	}
	pdf1, e1 := exporter.export_pdf_bytes(&d)
	defer delete(pdf1)
	pdf2, e2 := exporter.export_pdf_bytes(&flat)
	defer delete(pdf2)
	testing.expect_value(t, e1, exporter.Error.None)
	testing.expect_value(t, e2, exporter.Error.None)
	testing.expect(t, string(pdf1) == string(pdf2), "a stack draws as its stored rectangles")

	// PPTX writes an ordinary group at the laid-out places; re-importing it
	// gives an ordinary group, without the stack.
	pptx, pe := exporter.export_pptx_bytes(&d)
	defer delete(pptx)
	testing.expect_value(t, pe, exporter.Error.None)
	testing.expect_value(t, strings.count(string(pptx), `<p:grpSp>`), 1)
	if !testing.expect(t, exporter.import_pptx(&imported, pptx)) { return }
	r := deck.slide_by_id(&imported, imported.order[0])
	row := deck.find_named(r, "Cards")
	testing.expect(t, deck.is_group(r, row))
	testing.expect(t, deck.stack_of(r, row) == nil)
	for sh, i in r.shapes {
		want, _ := deck.object_rect(&d, s, cards[i])
		testing.expect_value(t, sh.rect, want)
	}
}
