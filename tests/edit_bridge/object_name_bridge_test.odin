package edit_bridge_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"

advertised_on :: proc(b: ^bridge.Bridge, id: dagda.Object_Id, edit: string) -> bool {
	for e in bridge.advertised_edits(b) {
		if e.object_id == id && e.edit == edit && e.argument == .Text { return true }
	}
	return false
}

// An agent renames, hides and shows slide objects through the advertised
// set_object_name and set_object_hidden edits; each is one undo step, and
// stale or bad arguments are refused without touching the deck.
@(test)
test_bridge_object_name_and_hidden :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Intro", "Backup"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)

	s := deck.slide_by_id(&d, d.order[0])
	box, _ := deck.insert_text_box(&d, s.id, deck.DEFAULT_BODY_RECT, AGENT)
	shape, _ := deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = {100_000, 100_000, 1_000_000, 500_000}, fill = deck.color_from_rgba({1, 2, 3, 255}), outline = deck.color_transparent()}, AGENT)
	for id in ([4]dagda.Object_Id{deck.title_field(s).info.id, deck.body_field(s).info.id, box, shape}) {
		testing.expect(t, advertised_on(&b, id, bridge.EDIT_SET_OBJECT_NAME))
		testing.expect(t, advertised_on(&b, id, bridge.EDIT_SET_OBJECT_HIDDEN))
	}
	testing.expect(t, !advertised_on(&b, s.notes.info.id, bridge.EDIT_SET_OBJECT_NAME))

	_, rev := deck.object_revision(&d, shape)
	target := dagda.Action_Target{id = shape, base_revision = rev}
	_, bad := bridge.preview(&b, target, bridge.EDIT_SET_OBJECT_HIDDEN, dagda.argument_text("maybe"))
	testing.expect(t, bad.result != .Applied)
	_, bad_name := bridge.preview(&b, target, bridge.EDIT_SET_OBJECT_NAME, dagda.argument_text("tab\there"))
	testing.expect(t, bad_name.result != .Applied)
	prev, ok := bridge.preview(&b, target, bridge.EDIT_SET_OBJECT_NAME, dagda.argument_text("Logo"))
	testing.expect_value(t, ok.result, dagda.Edit_Result.Applied)
	dagda.preview_destroy(&prev)
	testing.expect_value(t, deck.object_name(s, shape), "")

	out := bridge.commit(&b, target, bridge.EDIT_SET_OBJECT_NAME, dagda.argument_text("Logo"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect(t, out.changed)
	testing.expect_value(t, deck.object_name(s, shape), "Logo")

	// The old revision is stale now.
	stale := bridge.commit(&b, target, bridge.EDIT_SET_OBJECT_HIDDEN, dagda.argument_text("true"), AGENT)
	testing.expect(t, stale.result != .Applied)
	testing.expect(t, !deck.object_hidden(s, shape))

	target.base_revision = out.current_revision
	hid := bridge.commit(&b, target, bridge.EDIT_SET_OBJECT_HIDDEN, dagda.argument_text("true"), AGENT)
	testing.expect_value(t, hid.result, dagda.Edit_Result.Applied)
	testing.expect(t, deck.object_hidden(s, shape))

	testing.expect_value(t, deck.undo(&d, AGENT).err, deck.Error.None)
	testing.expect(t, !deck.object_hidden(s, shape))
	testing.expect_value(t, deck.undo(&d, AGENT).err, deck.Error.None)
	testing.expect_value(t, deck.object_name(s, shape), "")
}
