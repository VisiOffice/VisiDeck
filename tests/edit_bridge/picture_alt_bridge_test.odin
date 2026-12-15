package edit_bridge_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"

// An agent reads and sets a picture's alt text and marks it decorative;
// each is one undo step, other objects are not offered the edits, and bad
// text changes nothing.
@(test)
test_bridge_picture_alt :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Intro", "Backup"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)

	s := deck.slide_by_id(&d, d.order[0])
	src := #load("../fixtures/shape-tile.png", []u8)
	pic, err := deck.insert_shape(&d, s.id, {kind = .Picture, rect = {1_000_000, 1_000_000, 4_000_000, 2_000_000}}, AGENT, src)
	testing.expect_value(t, err, deck.Error.None)
	box, _ := deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = {6_000_000, 1_000_000, 1_000_000, 1_000_000}, fill = deck.color_from_rgba({1, 2, 3, 255})}, AGENT)
	testing.expect(t, advertised_as(&b, pic, bridge.EDIT_SET_ALT_TEXT, .Text))
	testing.expect(t, advertised_as(&b, pic, bridge.EDIT_SET_DECORATIVE, .Text))
	testing.expect(t, !advertised_as(&b, box, bridge.EDIT_SET_ALT_TEXT, .Text))

	target :: proc(d: ^deck.Deck, id: dagda.Object_Id) -> dagda.Action_Target {
		_, rev := deck.object_revision(d, id)
		return {id, rev}
	}
	_, sh, _ := deck.find_shape(&d, pic)
	history := deck.history_len(&d)
	text, read := bridge.picture_alt(&d, pic, context.temp_allocator)
	testing.expect(t, read)
	testing.expect_value(t, text, `{"alt_text":"","decorative":false}`)

	// Refused: a control character, a decorative flag that is not one.
	for bad in ([?][2]string{{bridge.EDIT_SET_ALT_TEXT, "bell\x07"}, {bridge.EDIT_SET_DECORATIVE, "maybe"}}) {
		_, out := bridge.preview(&b, target(&d, pic), bad[0], dagda.argument_text(bad[1]))
		testing.expectf(t, out.result != .Applied, "%s %q refused", bad[0], bad[1])
	}
	testing.expect_value(t, deck.history_len(&d), history)

	out := bridge.commit(&b, target(&d, pic), bridge.EDIT_SET_ALT_TEXT, dagda.argument_text("A \"tile\"\non a slide"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, string(sh.alt_text), "A \"tile\"\non a slide")
	testing.expect_value(t, deck.history_len(&d), history + 1)
	text, _ = bridge.picture_alt(&d, pic, context.temp_allocator)
	testing.expect_value(t, text, `{"alt_text":"A \"tile\"\non a slide","decorative":false}`)

	out = bridge.commit(&b, target(&d, pic), bridge.EDIT_SET_DECORATIVE, dagda.argument_text("true"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect(t, sh.decorative)
	testing.expect_value(t, len(sh.alt_text), 0)
	text, _ = bridge.picture_alt(&d, pic, context.temp_allocator)
	testing.expect_value(t, text, `{"alt_text":"","decorative":true}`)
	testing.expect_value(t, deck.history_len(&d), history + 2)

	testing.expect_value(t, deck.undo(&d, AGENT).err, deck.Error.None)
	_, sh, _ = deck.find_shape(&d, pic)
	testing.expect(t, !sh.decorative)
	testing.expect_value(t, string(sh.alt_text), "A \"tile\"\non a slide")
	_, read = bridge.picture_alt(&d, box, context.temp_allocator)
	testing.expect(t, !read)

	// A plan's chip says what the edit does.
	c: bridge.Proposed_Change
	c.edits.allocator = context.temp_allocator
	append(&c.edits, bridge.Proposed_Edit{target = target(&d, pic), edit = bridge.EDIT_SET_ALT_TEXT, arg = dagda.argument_text("Logo")})
	label: [128]u8
	testing.expect_value(t, bridge.change_label(&d, c, label[:]), "Alt text “Logo”")
	c.edits[0] = {target = target(&d, pic), edit = bridge.EDIT_SET_DECORATIVE, arg = dagda.argument_text("true")}
	testing.expect_value(t, bridge.change_label(&d, c, label[:]), "Mark picture decorative")
}
