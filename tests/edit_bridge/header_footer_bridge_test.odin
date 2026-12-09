package edit_bridge_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"

// An agent turns on a slide's footer, date and slide number, applies
// settings to every slide and returns a slide to the deck's, through the
// advertised edits; each change is one undo step and bad or stale
// arguments change nothing.
@(test)
test_bridge_header_footer_edits :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Intro", "Backup"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)

	order, _ := deck.slide_order(&d)
	s := deck.slide_by_id(&d, order[1])
	seen: [2]bool
	for e in bridge.advertised_edits(&b) {
		if e.object_id != dagda.Object_Id(s.id) { continue }
		switch e.edit {
		case bridge.EDIT_SET_HEADER_FOOTER: seen[0] = e.argument == .Text
		case bridge.EDIT_APPLY_HEADER_FOOTER_TO_ALL: seen[1] = e.argument == .Text
		}
	}
	testing.expect(t, seen[0] && seen[1])

	target :: proc(s: ^deck.Slide) -> dagda.Action_Target {
		return {id = dagda.Object_Id(s.id), base_revision = s.layer_revision}
	}
	for bad in ([?]string{"date", "date=sometimes", "date=auto:weekly", "date=fixed", "footer=maybe", "footer=off:x", "number=yes", "title=perhaps", "colour=red", "number=on;number=off"}) {
		_, out := bridge.preview(&b, target(s), bridge.EDIT_SET_HEADER_FOOTER, dagda.argument_text(bad))
		testing.expect(t, out.result != .Applied, bad)
		_, out = bridge.preview(&b, target(s), bridge.EDIT_APPLY_HEADER_FOOTER_TO_ALL, dagda.argument_text(bad))
		testing.expect(t, out.result != .Applied, bad)
	}
	testing.expect_value(t, deck.history_len(&d), 0)

	out := bridge.commit(&b, target(s), bridge.EDIT_SET_HEADER_FOOTER, dagda.argument_text("date=auto:long;footer=on:Quarterly review;number=on"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect(t, out.changed)
	testing.expect(t, s.has_footer_override)
	testing.expect_value(t, s.footer.flags, deck.FOOTER_SHOW_DATE | deck.FOOTER_DATE_AUTO | deck.FOOTER_SHOW_FOOTER | deck.FOOTER_SHOW_SLIDE_NUMBER)
	testing.expect_value(t, s.footer.date_format, deck.Date_Format.Long)
	testing.expect_value(t, string(s.footer.footer_text), "Quarterly review")
	stale := bridge.commit(&b, {id = dagda.Object_Id(s.id), base_revision = out.current_revision - 1}, bridge.EDIT_SET_HEADER_FOOTER, dagda.argument_text("inherit"), AGENT)
	testing.expect(t, stale.result != .Applied)

	// Newline-separated items may hold a semicolon.
	out = bridge.commit(&b, target(s), bridge.EDIT_SET_HEADER_FOOTER, dagda.argument_text("date=fixed:Mon; 8 Dec\nfooter=off\nnumber=off"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, s.footer.flags, deck.FOOTER_SHOW_DATE)
	testing.expect_value(t, string(s.footer.date_text), "Mon; 8 Dec")

	depth := deck.history_len(&d)
	out = bridge.commit(&b, target(s), bridge.EDIT_APPLY_HEADER_FOOTER_TO_ALL, dagda.argument_text("footer=on:All;number=on;title=hide"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, deck.history_len(&d), depth + 1)
	testing.expect(t, !s.has_footer_override)
	testing.expect_value(t, d.footer.flags, deck.FOOTER_SHOW_FOOTER | deck.FOOTER_SHOW_SLIDE_NUMBER | deck.FOOTER_DONT_SHOW_ON_TITLE)

	// Undo Apply to All brings the slide's own back; inherit drops it.
	testing.expect_value(t, deck.undo(&d, AGENT).err, deck.Error.None)
	testing.expect(t, s.has_footer_override)
	out = bridge.commit(&b, target(s), bridge.EDIT_SET_HEADER_FOOTER, dagda.argument_text("inherit"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect(t, !s.has_footer_override)
}
