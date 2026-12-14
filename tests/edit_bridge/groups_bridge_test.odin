package edit_bridge_test

import "core:fmt"
import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"

advertised_as :: proc(b: ^bridge.Bridge, id: dagda.Object_Id, edit: string, kind: dagda.Edit_Argument_Kind) -> bool {
	for e in bridge.advertised_edits(b) {
		if e.object_id == id && e.edit == edit && e.argument == kind { return true }
	}
	return false
}

// An agent groups objects by name, lists the slide's tree, finds the group
// by name, moves, renames, hides, restacks and ungroups it, and deletes
// one; each is one undo step for the agent.
@(test)
test_bridge_groups :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Intro", "Backup"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)

	s := deck.slide_by_id(&d, d.order[0])
	ink := deck.color_from_rgba({1, 2, 3, 255})
	left, _ := deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = {1_000_000, 1_000_000, 1_000_000, 1_000_000}, fill = ink}, AGENT)
	right, _ := deck.insert_shape(&d, s.id, {kind = .Ellipse, rect = {3_000_000, 1_000_000, 1_000_000, 1_000_000}, fill = ink}, AGENT)
	other, _ := deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = {6_000_000, 4_000_000, 1_000_000, 1_000_000}, fill = ink}, AGENT)
	_, left_rev := deck.object_revision(&d, left)
	testing.expect(t, deck.set_object_name(&d, {left, left_rev}, "Left", AGENT).changed)
	testing.expect(t, advertised_as(&b, dagda.Object_Id(s.id), bridge.EDIT_GROUP_OBJECTS, .Text))

	slide_target := dagda.Action_Target{id = dagda.Object_Id(s.id), base_revision = s.layer_revision}
	// Bad arguments are refused and change nothing.
	for bad in ([?]string{"not json", `{"objects":["Left"]}`, `{"objects":["Left","Nowhere"]}`, `{"name":"x\ty","objects":["Left","` + "1" + `"]}`}) {
		_, out := bridge.preview(&b, slide_target, bridge.EDIT_GROUP_OBJECTS, dagda.argument_text(bad))
		testing.expectf(t, out.result != .Applied, "%q refused", bad)
	}
	testing.expect_value(t, len(s.groups), 0)

	slide_target.base_revision = s.layer_revision
	spec := strings.concatenate({`{"name":"Pair","objects":["left","`, fmt.tprint(u64(right)), `"]}`}, context.temp_allocator)
	prev, ok := bridge.preview(&b, slide_target, bridge.EDIT_GROUP_OBJECTS, dagda.argument_text(spec))
	testing.expect_value(t, ok.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, ok.deck_err, deck.Error.None)
	dagda.preview_destroy(&prev)
	testing.expect_value(t, len(s.groups), 0)
	made := bridge.commit(&b, slide_target, bridge.EDIT_GROUP_OBJECTS, dagda.argument_text(spec), AGENT)
	testing.expect_value(t, made.result, dagda.Edit_Result.Applied)
	pair := bridge.find_object(&d, s.id, "pair")
	if !testing.expect(t, deck.is_group(s, pair)) { return }
	testing.expect_value(t, deck.group_of(s, left), pair)
	testing.expect_value(t, deck.group_of(s, right), pair)

	for op in bridge.GROUP_EDITS { testing.expect(t, advertised_as(&b, pair, op.name, op.argument)) }

	tree, has_tree := bridge.object_tree(&d, s.id)
	defer delete(tree)
	testing.expect(t, has_tree)
	testing.expect(t, strings.contains(tree, `"group":true,"kind":"group","name":"Pair","hidden":false,"locked":false}`), tree)
	testing.expect(t, strings.contains(tree, `"depth":1,"group":false,"kind":"rectangle","name":"Left"`), tree)
	testing.expect(t, strings.contains(tree, `"kind":"title"`), tree)

	// Move the group: its objects move with it.
	_, rev := deck.object_revision(&d, pair)
	moved := bridge.commit(&b, {pair, rev}, bridge.EDIT_SET_RECT, {kind = .Rect, rect = {1_500_000, 2_000_000, 3_000_000, 1_000_000}}, AGENT)
	testing.expect_value(t, moved.result, dagda.Edit_Result.Applied)
	_, l, _ := deck.find_shape(&d, left)
	_, r, _ := deck.find_shape(&d, right)
	testing.expect_value(t, l.rect, deck.Box_Rect{1_500_000, 2_000_000, 1_000_000, 1_000_000})
	testing.expect_value(t, r.rect, deck.Box_Rect{3_500_000, 2_000_000, 1_000_000, 1_000_000})

	_, rev = deck.object_revision(&d, pair)
	renamed := bridge.commit(&b, {pair, rev}, bridge.EDIT_SET_OBJECT_NAME, dagda.argument_text("Badge"), AGENT)
	testing.expect_value(t, renamed.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, bridge.find_object(&d, s.id, "Badge"), pair)

	_, rev = deck.object_revision(&d, pair)
	hid := bridge.commit(&b, {pair, rev}, bridge.EDIT_SET_OBJECT_HIDDEN, dagda.argument_text("true"), AGENT)
	testing.expect_value(t, hid.result, dagda.Edit_Result.Applied)
	testing.expect(t, deck.object_hidden(s, left) && deck.object_hidden(s, right))
	testing.expect_value(t, deck.undo(&d, AGENT).err, deck.Error.None)

	// Bring the plain shape back behind the group, and the group in front.
	testing.expect(t, deck.layer_index(s, other) > deck.layer_index(s, right))
	_, rev = deck.object_revision(&d, pair)
	front := bridge.commit(&b, {pair, rev}, "bring_forward", {kind = .None}, AGENT)
	testing.expect_value(t, front.result, dagda.Edit_Result.Applied)
	testing.expect(t, deck.layer_index(s, left) > deck.layer_index(s, other), "group stepped over the shape")

	_, rev = deck.object_revision(&d, pair)
	gone := bridge.commit(&b, {pair, rev}, bridge.EDIT_UNGROUP, {kind = .None}, AGENT)
	testing.expect_value(t, gone.result, dagda.Edit_Result.Applied)
	testing.expect(t, !deck.is_group(s, pair))
	testing.expect(t, !advertised_as(&b, pair, bridge.EDIT_UNGROUP, .None))
	testing.expect_value(t, deck.undo(&d, AGENT).err, deck.Error.None)
	testing.expect(t, deck.is_group(s, pair))

	_, rev = deck.object_revision(&d, pair)
	deleted := bridge.commit(&b, {pair, rev}, bridge.EDIT_DELETE_GROUP, {kind = .None}, AGENT)
	testing.expect_value(t, deleted.result, dagda.Edit_Result.Applied)
	testing.expect(t, deck.layer_index(s, left) < 0 && deck.layer_index(s, right) < 0)
	testing.expect_value(t, deck.undo(&d, AGENT).err, deck.Error.None)
	testing.expect(t, deck.layer_index(s, left) >= 0 && deck.group_of(s, left) == pair)
}
