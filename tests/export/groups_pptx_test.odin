package export_test

import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import exporter "../../export"

// Groups (#85) are written as group shapes with their names and an
// identity child transform, and read back as groups.
@(test)
groups_round_trip_through_pptx :: proc(t: ^testing.T) {
	d, imported: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Grouped", "End"}), deck.Error.None)
	defer deck.destroy(&d)
	defer deck.destroy(&imported)
	s := deck.slide_by_id(&d, d.order[0])
	ink := deck.color_from_rgba({10, 20, 30, 255})
	a, _ := deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = {1_000_000, 2_000_000, 2_000_000, 1_000_000}, fill = ink}, {})
	b, _ := deck.insert_shape(&d, s.id, {kind = .Ellipse, rect = {4_000_000, 2_000_000, 2_000_000, 1_000_000}, fill = ink}, {})
	c, _ := deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = {7_000_000, 2_000_000, 2_000_000, 1_000_000}, fill = ink}, {})
	lone, _ := deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = {1_000_000, 5_000_000, 1_000_000, 500_000}, fill = ink}, {})
	inner_ids := [2]dagda.Object_Id{a, b}
	inner, e1 := deck.group_objects(&d, s.id, inner_ids[:], {}, "Pair & <more>")
	testing.expect_value(t, e1.err, deck.Error.None)
	outer_ids := [2]dagda.Object_Id{inner, c}
	outer, e2 := deck.group_objects(&d, s.id, outer_ids[:], {}, "Row")
	testing.expect_value(t, e2.err, deck.Error.None)
	_ = lone

	pptx, e := exporter.export_pptx_bytes(&d)
	defer delete(pptx)
	if !testing.expect_value(t, e, exporter.Error.None) { return }
	text := string(pptx)
	testing.expect_value(t, strings.count(text, `<p:grpSp>`), 2)
	testing.expect(t, strings.contains(text, `name="Row"/><p:cNvGrpSpPr/>`), "outer group name")
	testing.expect(t, strings.contains(text, `name="Pair &amp; &lt;more&gt;"/><p:cNvGrpSpPr/>`), "inner group name, escaped")
	testing.expect(t, strings.contains(text, `<a:off x="1000000" y="2000000"/><a:ext cx="8000000" cy="1000000"/><a:chOff x="1000000" y="2000000"/><a:chExt cx="8000000" cy="1000000"/>`), "identity transform at the group's bounds")

	if !testing.expect(t, exporter.import_pptx(&imported, pptx)) { return }
	r := deck.slide_by_id(&imported, imported.order[0])
	if !testing.expect_value(t, len(r.shapes), 4) { return }
	row := deck.find_named(r, "Row")
	pair := deck.find_named(r, "Pair & <more>")
	testing.expect(t, deck.is_group(r, row), "Row is a group")
	testing.expect(t, deck.is_group(r, pair), "Pair is a group")
	testing.expect_value(t, deck.group_of(r, pair), row)
	testing.expect_value(t, deck.group_of(r, r.shapes[0].id), pair)
	testing.expect_value(t, deck.group_of(r, r.shapes[1].id), pair)
	testing.expect_value(t, deck.group_of(r, r.shapes[2].id), row)
	testing.expect_value(t, deck.group_of(r, r.shapes[3].id), dagda.Object_Id(0))
	testing.expect_value(t, r.shapes[2].rect, deck.Box_Rect{7_000_000, 2_000_000, 2_000_000, 1_000_000})
	bounds, _ := deck.group_bounds(&imported, r, row)
	testing.expect_value(t, bounds, deck.Box_Rect{1_000_000, 2_000_000, 8_000_000, 1_000_000})

	// A deck without groups writes no group shapes.
	plain: deck.Deck
	testing.expect_value(t, deck.init(&plain, {"Plain", ""}), deck.Error.None)
	defer deck.destroy(&plain)
	ps := deck.slide_by_id(&plain, plain.order[0])
	_, _ = deck.insert_shape(&plain, ps.id, {kind = .Rectangle, rect = {1_000_000, 2_000_000, 2_000_000, 1_000_000}, fill = ink}, {})
	out, pe := exporter.export_pptx_bytes(&plain)
	defer delete(out)
	testing.expect_value(t, pe, exporter.Error.None)
	testing.expect_value(t, strings.count(string(out), `<p:grpSp>`), 0)
	_ = outer
}

