package edit_bridge_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"

// An agent links text in a title, a text box and a shape, retargets and
// removes a link, and reads the links back; each change is one undo step
// and bad arguments change nothing. Speaker notes are not offered links.
@(test)
test_bridge_links :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Weekly update", "Backup"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)

	s := deck.slide_by_id(&d, d.order[0])
	title := deck.title_field(s).info.id
	box, _ := deck.insert_text_box(&d, s.id, {1_000_000, 3_000_000, 3_000_000, 600_000}, AGENT)
	rect, _ := deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = {6_000_000, 1_000_000, 1_000_000, 1_000_000}, fill = deck.color_from_rgba({1, 2, 3, 255})}, AGENT)
	testing.expect_value(t, bridge.refresh(&b), deck.Error.None)
	for id in ([3]dagda.Object_Id{title, box, rect}) {
		testing.expect(t, advertised_as(&b, id, bridge.EDIT_SET_LINK, .Text))
	}
	testing.expect(t, !advertised_as(&b, s.notes.info.id, bridge.EDIT_SET_LINK, .Text))

	target :: proc(d: ^deck.Deck, id: dagda.Object_Id) -> dagda.Action_Target {
		snap, _ := deck.text_snapshot(d, id)
		return {id, snap.revision}
	}
	history := deck.history_len(&d)
	for bad in ([?]string{"0,6", "0,x,https://a.example", "0,6,not a url", "0,99,https://a.example", "3,3,https://a.example"}) {
		_, out := bridge.preview(&b, target(&d, title), bridge.EDIT_SET_LINK, dagda.argument_text(bad))
		testing.expectf(t, out.result != .Applied, "%q refused", bad)
	}
	testing.expect_value(t, deck.history_len(&d), history)

	out := bridge.commit(&b, target(&d, title), bridge.EDIT_SET_LINK, dagda.argument_text("0,6,https://example.com/a,b"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, deck.history_len(&d), history + 1)
	text, read := bridge.text_links(&d, title, context.temp_allocator)
	testing.expect(t, read)
	testing.expect_value(t, text, `[{"start":0,"end":6,"url":"https://example.com/a,b","opens":true}]`)

	// At a caret, a new URL retargets the whole link; "" removes it.
	out = bridge.commit(&b, target(&d, title), bridge.EDIT_SET_LINK, dagda.argument_text("2,2,file:///etc/passwd"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	text, _ = bridge.text_links(&d, title, context.temp_allocator)
	testing.expect_value(t, text, `[{"start":0,"end":6,"url":"file:///etc/passwd","opens":false}]`)
	out = bridge.commit(&b, target(&d, title), bridge.EDIT_SET_LINK, dagda.argument_text("2,2,"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	text, _ = bridge.text_links(&d, title, context.temp_allocator)
	testing.expect_value(t, text, `[]`)
	testing.expect_value(t, deck.history_len(&d), history + 3)

	// A text box and a shape's text take links too.
	testing.expect(t, deck.commit(&d, target(&d, box), "Dashboard", AGENT).changed)
	out = bridge.commit(&b, target(&d, box), bridge.EDIT_SET_LINK, dagda.argument_text("0,9,mailto:team@example.com"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect(t, deck.commit(&d, target(&d, rect), "Docs", AGENT).changed)
	out = bridge.commit(&b, target(&d, rect), bridge.EDIT_SET_LINK, dagda.argument_text("0,4,https://example.org/"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	text, _ = bridge.text_links(&d, rect, context.temp_allocator)
	testing.expect_value(t, text, `[{"start":0,"end":4,"url":"https://example.org/","opens":true}]`)
	testing.expect_value(t, deck.undo(&d, AGENT).err, deck.Error.None)
	text, _ = bridge.text_links(&d, rect, context.temp_allocator)
	testing.expect_value(t, text, `[]`)
}
