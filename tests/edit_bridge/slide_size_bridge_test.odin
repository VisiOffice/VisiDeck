package edit_bridge_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"

// An agent changes the deck's slide size through set_slide_size (#23),
// offered on every slide: a preset or a size in EMU, one undo step, and
// bad or stale arguments change nothing.
@(test)
test_bridge_slide_size :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Intro", "Backup"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)

	order, _ := deck.slide_order(&d)
	offered := 0
	for e in bridge.advertised_edits(&b) {
		if e.edit == bridge.EDIT_SET_SLIDE_SIZE && e.argument == .Text { offered += 1 }
	}
	testing.expect_value(t, offered, 2)

	s := deck.slide_by_id(&d, order[1])
	target :: proc(s: ^deck.Slide) -> dagda.Action_Target {
		return {id = dagda.Object_Id(s.id), base_revision = s.layer_revision}
	}
	for bad in ([?]string{"", "4:4", "16x9", "9144000", "9144000 x", "1000 6858000", "9144000 -6858000", "99999999999 6858000"}) {
		out := bridge.commit(&b, target(s), bridge.EDIT_SET_SLIDE_SIZE, dagda.argument_text(bad), AGENT)
		testing.expect(t, out.result != .Applied, bad)
	}
	testing.expect_value(t, deck.history_len(&d), 0)

	proposal, prev := bridge.preview(&b, target(s), bridge.EDIT_SET_SLIDE_SIZE, dagda.argument_text("4:3"))
	testing.expect_value(t, prev.result, dagda.Edit_Result.Applied)
	dagda.preview_destroy(&proposal)
	testing.expect_value(t, deck.slide_size_preset(&d), deck.Slide_Size_Preset.Wide)

	out := bridge.commit(&b, target(s), bridge.EDIT_SET_SLIDE_SIZE, dagda.argument_text("4:3"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect(t, out.changed)
	testing.expect_value(t, deck.slide_size_preset(&d), deck.Slide_Size_Preset.Standard)
	stale := bridge.commit(&b, {id = dagda.Object_Id(s.id), base_revision = out.current_revision - 1}, bridge.EDIT_SET_SLIDE_SIZE, dagda.argument_text("16:9"), AGENT)
	testing.expect(t, stale.result != .Applied)

	// One undo step puts it back.
	deck.undo(&d, AGENT)
	testing.expect_value(t, deck.slide_size_preset(&d), deck.Slide_Size_Preset.Wide)

	s = deck.slide_by_id(&d, order[0])
	out = bridge.commit(&b, target(s), bridge.EDIT_SET_SLIDE_SIZE, dagda.argument_text(" 9144000 5715000 "), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	w, h := deck.slide_dimensions(&d)
	testing.expect_value(t, w, 9_144_000)
	testing.expect_value(t, h, 5_715_000)
	testing.expect_value(t, deck.slide_size_preset(&d), deck.Slide_Size_Preset.Custom)
}
