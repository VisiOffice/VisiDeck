package edit_bridge_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"

// An agent inserts the new shapes (#53) with insert_shape, offered on
// every slide, and drags a preset's adjustment with set_shape_adjust.
// Each is one undo step; bad or stale arguments change nothing.
@(test)
test_bridge_inserts_preset_shapes :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Intro", "Backup"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)

	offered := 0
	for e in bridge.advertised_edits(&b) {
		if e.edit == bridge.EDIT_INSERT_SHAPE && e.argument == .Text { offered += 1 }
	}
	testing.expect_value(t, offered, 2)

	order, _ := deck.slide_order(&d)
	s := deck.slide_by_id(&d, order[0])
	target :: proc(s: ^deck.Slide) -> dagda.Action_Target {
		return {id = dagda.Object_Id(s.id), base_revision = s.layer_revision}
	}
	for bad in ([?]string{"", "hexagon", "star 1,2,3", "star 1,2,3,4,5", "star a,b,c,d", "triangle 0,0,0,100", "line 0,0,10,10", "picture"}) {
		out := bridge.commit(&b, target(s), bridge.EDIT_INSERT_SHAPE, dagda.argument_text(bad), AGENT)
		testing.expectf(t, out.result != .Applied, "%q is refused", bad)
	}
	testing.expect_value(t, len(s.shapes), 0)

	tokens := deck.SHAPE_GEOMETRY_TOKENS
	for token, g in tokens {
		out := bridge.commit(&b, target(s), bridge.EDIT_INSERT_SHAPE, dagda.argument_text(token), AGENT)
		testing.expectf(t, out.result == .Applied && out.changed, "%s is inserted", token)
		sh := s.shapes[len(s.shapes) - 1]
		testing.expect_value(t, sh.kind, deck.Shape_Kind.Rectangle)
		testing.expect_value(t, sh.geometry, g)
		testing.expect(t, deck.valid_shape(sh))
	}
	out := bridge.commit(&b, target(s), bridge.EDIT_INSERT_SHAPE, dagda.argument_text("ellipse 100,200,3000,4000"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	last := s.shapes[len(s.shapes) - 1]
	testing.expect_value(t, last.kind, deck.Shape_Kind.Ellipse)
	testing.expect_value(t, last.rect, deck.Box_Rect{100, 200, 3000, 4000})
	out = bridge.commit(&b, target(s), bridge.EDIT_INSERT_SHAPE, dagda.argument_text(" callout 914400, 914400, 2743200, 1371600 "), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	bubble := s.shapes[len(s.shapes) - 1]
	testing.expect_value(t, bubble.geometry, deck.Shape_Geometry.Callout)
	testing.expect_value(t, bubble.rect, deck.Box_Rect{914400, 914400, 2743200, 1371600})
	testing.expect_value(t, bubble.adjust, [3]i32{-20833, 62500, 16667})
	// One undo step removes it.
	deck.undo(&d, AGENT)
	testing.expect(t, s.shapes[len(s.shapes) - 1].geometry != .Callout)

	// The new shapes carry text and adjust like any shape.
	star := s.shapes[int(deck.Shape_Geometry.Star)]
	testing.expect_value(t, star.geometry, deck.Shape_Geometry.Star)
	_ = bridge.refresh(&b)
	adjusted := 0
	for e in bridge.advertised_edits(&b) {
		if e.edit == bridge.EDIT_SET_SHAPE_ADJUST && e.object_id == star.id { adjusted += 1 }
	}
	testing.expect_value(t, adjusted, 1)
	for bad in ([?]string{"", "1,2", "x", "-5", "99999999"}) {
		res := bridge.commit(&b, {star.id, star.revision}, bridge.EDIT_SET_SHAPE_ADJUST, dagda.argument_text(bad), AGENT)
		testing.expectf(t, res.result != .Applied, "adjust %q is refused", bad)
	}
	res := bridge.commit(&b, {star.id, star.revision}, bridge.EDIT_SET_SHAPE_ADJUST, dagda.argument_text("40000"), AGENT)
	testing.expect_value(t, res.result, dagda.Edit_Result.Applied)
	_, live, _ := deck.find_shape(&d, star.id)
	testing.expect_value(t, live.adjust[0], i32(40000))
	res = bridge.commit(&b, {star.id, live.revision}, bridge.EDIT_REPLACE_TEXT, dagda.argument_text("Five"), AGENT)
	testing.expect_value(t, res.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, string(live.text.text), "Five")
	arrow := s.shapes[int(deck.Shape_Geometry.Right_Arrow)]
	res = bridge.commit(&b, {arrow.id, arrow.revision}, bridge.EDIT_SET_SHAPE_ADJUST, dagda.argument_text("25000, 75000"), AGENT)
	testing.expect_value(t, res.result, dagda.Edit_Result.Applied)
	deck.undo(&d, AGENT)
	_, live, _ = deck.find_shape(&d, arrow.id)
	testing.expect_value(t, live.adjust, [3]i32{50000, 50000, 0})
}
