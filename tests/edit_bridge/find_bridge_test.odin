package edit_bridge_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"

@(test)
test_bridge_replace_all_advertised_preview_and_agent_commit :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Alpha one", "Alpha two"}), deck.Error.None)
	defer deck.destroy(&d)

	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)

	order, _ := deck.slide_order(&d)
	s1 := deck.slide_by_id(&d, order[0])
	s2 := deck.slide_by_id(&d, order[1])
	testing.expect(t, deck.commit(&d, deck.target_of(deck.field_snapshot(s1, &s1.notes)), "alpha notes", PERSON).changed)

	// replace_all is advertised on slide IDs.
	edits := bridge.advertised_edits(&b)
	found := false
	for e in edits {
		if e.object_id == dagda.Object_Id(s1.id) && e.edit == bridge.EDIT_REPLACE_ALL && e.argument == .Text {
			found = true
			break
		}
	}
	testing.expect(t, found)

	target := dagda.Action_Target{id = dagda.Object_Id(s1.id), base_revision = s1.layer_revision}

	// Invalid arguments are refused cleanly.
	_, bad1 := bridge.preview(&b, target, bridge.EDIT_REPLACE_ALL, {kind = .Text, text = "not json"})
	testing.expect_value(t, bad1.result, dagda.Edit_Result.Not_Handled)
	_, bad2 := bridge.preview(&b, target, bridge.EDIT_REPLACE_ALL, {kind = .Text, text = `{"find":""}`})
	testing.expect_value(t, bad2.result, dagda.Edit_Result.Not_Handled)
	_, bad3 := bridge.preview(&b, target, bridge.EDIT_REPLACE_ALL, {kind = .Text, text = `{"find":"a","extra":true}`})
	testing.expect_value(t, bad3.result, dagda.Edit_Result.Not_Handled)

	// Valid preview does not mutate the deck.
	arg := dagda.Edit_Argument{kind = .Text, text = `{"find":"alpha","replace":"beta","whole_word":true}`}
	prev, prev_out := bridge.preview(&b, target, bridge.EDIT_REPLACE_ALL, arg)
	testing.expect_value(t, prev_out.result, dagda.Edit_Result.Applied)
	dagda.preview_destroy(&prev)
	testing.expect_value(t, string(deck.title_field(s1).text), "Alpha one")

	// Commit with AGENT origin replaces across the deck in one undo step.
	hist_before := deck.history_len(&d)
	out := bridge.commit(&b, target, bridge.EDIT_REPLACE_ALL, arg, AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect(t, out.changed)
	testing.expect_value(t, deck.history_len(&d), hist_before + 1)
	info, ok := deck.history_at(&d, deck.history_len(&d) - 1)
	testing.expect(t, ok)
	testing.expect_value(t, info.actor, AGENT)
	testing.expect_value(t, string(deck.title_field(s1).text), "beta one")
	testing.expect_value(t, string(s1.notes.text), "beta notes")
	testing.expect_value(t, string(deck.title_field(s2).text), "beta two")

	// One undo reverses all three replacements.
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, string(deck.title_field(s1).text), "Alpha one")
	testing.expect_value(t, string(s1.notes.text), "alpha notes")
	testing.expect_value(t, string(deck.title_field(s2).text), "Alpha two")
}
