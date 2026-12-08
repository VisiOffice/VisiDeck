package edit_bridge_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"

// An agent hides and shows a slide through the advertised set_hidden
// edit; each change is one undo step and stale or bad arguments are
// refused without touching the deck.
@(test)
test_bridge_set_hidden_preview_commit_and_undo :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Intro", "Backup"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)

	order, _ := deck.slide_order(&d)
	s := deck.slide_by_id(&d, order[1])
	found := false
	for e in bridge.advertised_edits(&b) {
		if e.object_id == dagda.Object_Id(s.id) && e.edit == bridge.EDIT_SET_HIDDEN && e.argument == .Text {
			found = true
		}
	}
	testing.expect(t, found)

	target := dagda.Action_Target{id = dagda.Object_Id(s.id), base_revision = s.layer_revision}
	_, bad := bridge.preview(&b, target, bridge.EDIT_SET_HIDDEN, dagda.argument_text("maybe"))
	testing.expect(t, bad.result != .Applied)
	prev, ok := bridge.preview(&b, target, bridge.EDIT_SET_HIDDEN, dagda.argument_text("true"))
	testing.expect_value(t, ok.result, dagda.Edit_Result.Applied)
	dagda.preview_destroy(&prev)
	testing.expect(t, !s.hidden)

	out := bridge.commit(&b, target, bridge.EDIT_SET_HIDDEN, dagda.argument_text("true"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect(t, out.changed)
	testing.expect(t, s.hidden)

	// The old revision is stale now.
	stale := bridge.commit(&b, target, bridge.EDIT_SET_HIDDEN, dagda.argument_text("false"), AGENT)
	testing.expect(t, stale.result != .Applied)
	testing.expect(t, s.hidden)

	testing.expect_value(t, deck.undo(&d, AGENT).err, deck.Error.None)
	testing.expect(t, !s.hidden)
}
