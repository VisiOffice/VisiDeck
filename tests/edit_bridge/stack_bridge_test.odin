package edit_bridge_test

import "core:fmt"
import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"

@(private = "file")
agent_box :: proc(t: ^testing.T, b: ^bridge.Bridge, s: ^deck.Slide, r: dagda.Rect, text: string) -> dagda.Object_Id {
	target := dagda.Action_Target{id = dagda.Object_Id(s.id), base_revision = s.layer_revision}
	out := bridge.commit(b, target, "insert_text_box", dagda.argument_rect(r), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	id := s.boxes[len(s.boxes) - 1].field.info.id
	snap, _ := deck.text_snapshot(b.d, id)
	set := bridge.commit(b, deck.target_of(snap), bridge.EDIT_REPLACE_TEXT, dagda.argument_text(text), AGENT)
	testing.expect_value(t, set.result, dagda.Edit_Result.Applied)
	return id
}

@(private = "file")
group_edit :: proc(t: ^testing.T, b: ^bridge.Bridge, s: ^deck.Slide, group: dagda.Object_Id, edit, arg: string) -> bridge.Commit_Outcome {
	g := deck.group_by_id(s, group)
	return bridge.commit(b, {id = group, base_revision = g.revision}, edit, dagda.argument_text(arg), AGENT)
}

// An agent makes three cards in a row, then adds a fourth: the row spaces
// it like the others, with no coordinates from the agent. Each edit is one
// undo step.
@(test)
test_bridge_stack_row_of_cards :: proc(t: ^testing.T) {
	deck.stack_text_measure = nil
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Cards", "End"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)
	s := deck.slide_by_id(&d, d.order[0])

	cards: [4]dagda.Object_Id
	for i in 0 ..< 3 {
		cards[i] = agent_box(t, &b, s, {f32(1_000_000 + 600_000 * i), 4_000_000, 2_000_000, 600_000}, fmt.tprintf("Card %d", i + 1))
	}
	slide_target := dagda.Action_Target{id = dagda.Object_Id(s.id), base_revision = s.layer_revision}
	spec := fmt.tprintf(`{{"name":"Cards","objects":["%d","%d","%d"]}}`, u64(cards[0]), u64(cards[1]), u64(cards[2]))
	made := bridge.commit(&b, slide_target, bridge.EDIT_GROUP_OBJECTS, dagda.argument_text(spec), AGENT)
	testing.expectf(t, made.result == .Applied, "group_objects: %v %v %s", made.result, made.deck_err, spec)
	row := bridge.find_object(&d, s.id, "Cards")
	if !testing.expect(t, deck.is_group(s, row)) { return }
	for op in ([?]string{bridge.EDIT_SET_STACK, bridge.EDIT_SET_STACK_CHILD, bridge.EDIT_STACK_MOVE, bridge.EDIT_ADD_TO_GROUP}) {
		testing.expect(t, advertised_as(&b, row, op, .Text))
	}

	// Bad settings are refused and change nothing.
	for bad in ([?]string{"[]", `{"direction":"diagonal"}`, `{"gap":-3}`, `{"gap":"wide"}`, `{"colour":"red"}`}) {
		g := deck.group_by_id(s, row)
		_, out := bridge.preview(&b, {id = row, base_revision = g.revision}, bridge.EDIT_SET_STACK, dagda.argument_text(bad))
		testing.expectf(t, out.result != .Applied, "%q refused", bad)
	}
	testing.expect(t, deck.stack_of(s, row) == nil)

	steps := deck.history_len(&d)
	out := group_edit(t, &b, s, row, bridge.EDIT_SET_STACK, `{"direction":"row","gap":24,"padding":12,"align":"center"}`)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, deck.history_len(&d), steps + 1)
	gap := i32(24 * deck.EMU_PER_POINT)
	spaced :: proc(t: ^testing.T, d: ^deck.Deck, s: ^deck.Slide, ids: []dagda.Object_Id, gap: i32, loc := #caller_location) {
		for i in 0 ..< len(ids) - 1 {
			a, _ := deck.object_rect(d, s, ids[i])
			b, _ := deck.object_rect(d, s, ids[i + 1])
			testing.expect_value(t, b.x, a.x + a.width + gap, loc)
		}
	}
	spaced(t, &d, s, cards[:3], gap)

	// A fourth card joins the end of the row.
	cards[3] = agent_box(t, &b, s, {1_000_000, 6_000_000, 2_000_000, 600_000}, "Card 4")
	steps = deck.history_len(&d)
	add := fmt.tprintf(`{{"objects":["%d"]}}`, u64(cards[3]))
	testing.expect_value(t, group_edit(t, &b, s, row, bridge.EDIT_ADD_TO_GROUP, add).result, dagda.Edit_Result.Applied)
	testing.expect_value(t, deck.history_len(&d), steps + 1)
	testing.expect_value(t, deck.group_of(s, cards[3]), row)
	spaced(t, &d, s, cards[:], gap)
	first, _ := deck.object_rect(&d, s, cards[0])
	fourth, _ := deck.object_rect(&d, s, cards[3])
	testing.expect_value(t, fourth.y + fourth.height / 2, first.y + first.height / 2)

	// It can move to the front of the row, and fill the row's height.
	moved := group_edit(t, &b, s, row, bridge.EDIT_STACK_MOVE, fmt.tprintf(`{{"object":"%d","to":0}}`, u64(cards[3])))
	testing.expectf(t, moved.result == .Applied, "stack_move: %v", moved.deck_err)
	order := [4]dagda.Object_Id{cards[3], cards[0], cards[1], cards[2]}
	spaced(t, &d, s, order[:], gap)
	testing.expect_value(t, group_edit(t, &b, s, row, bridge.EDIT_SET_STACK_CHILD, fmt.tprintf(`{{"object":"%d","height":"fill"}}`, u64(cards[3]))).result, dagda.Edit_Result.Applied)
	testing.expect_value(t, deck.stack_child_size(s, cards[3]), deck.Stack_Child{.Auto, .Fill})

	info, ok := bridge.stack_settings(&d, row)
	defer delete(info)
	testing.expect(t, ok)
	testing.expect(t, strings.has_prefix(info, `{"direction":"row","align":"center","gap":24,"padding":12,"hug_width":true,"hug_height":true,"frame":[`), info)
	testing.expect(t, strings.contains(info, `"height":"fill"`), info)

	// Undo takes the last three edits back one at a time.
	testing.expect_value(t, deck.undo(&d, AGENT).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, AGENT).err, deck.Error.None)
	spaced(t, &d, s, cards[:], gap)
	testing.expect_value(t, deck.undo(&d, AGENT).err, deck.Error.None)
	testing.expect_value(t, deck.group_of(s, cards[3]), dagda.Object_Id(0))
	spaced(t, &d, s, cards[:3], gap)

	// "none" ends the stack and leaves the cards where they are.
	before, _ := deck.object_rect(&d, s, cards[2])
	testing.expect_value(t, group_edit(t, &b, s, row, bridge.EDIT_SET_STACK, `{"direction":"none"}`).result, dagda.Edit_Result.Applied)
	testing.expect(t, deck.stack_of(s, row) == nil)
	after, _ := deck.object_rect(&d, s, cards[2])
	testing.expect_value(t, after, before)
}
