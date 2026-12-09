package edit_bridge_test

import "core:fmt"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"

// An agent sets, resets and applies a slide's background, and hides its
// background graphics, through the advertised edits; each change is one
// undo step and bad or stale arguments change nothing.
@(test)
test_bridge_background_edits :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Intro", "Backup"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)

	order, _ := deck.slide_order(&d)
	s := deck.slide_by_id(&d, order[1])
	seen: [3]bool
	for e in bridge.advertised_edits(&b) {
		if e.object_id != dagda.Object_Id(s.id) { continue }
		switch e.edit {
		case bridge.EDIT_SET_BACKGROUND: seen[0] = e.argument == .Text
		case bridge.EDIT_HIDE_BACKGROUND_GRAPHICS: seen[1] = e.argument == .Text
		case bridge.EDIT_APPLY_BACKGROUND_TO_ALL: seen[2] = e.argument == .None
		}
	}
	testing.expect(t, seen[0] && seen[1] && seen[2])

	target :: proc(s: ^deck.Slide) -> dagda.Action_Target {
		return {id = dagda.Object_Id(s.id), base_revision = s.layer_revision}
	}
	for bad in ([?]string{"", "#12345", "#GG0000", "scheme accent9", "scheme accent1 20000", "picture stretch 00", "picture fill 0011"}) {
		_, out := bridge.preview(&b, target(s), bridge.EDIT_SET_BACKGROUND, dagda.argument_text(bad))
		testing.expect(t, out.result != .Applied, bad)
	}
	// A picture the deck does not hold is refused.
	missing := bridge.commit(&b, target(s), bridge.EDIT_SET_BACKGROUND, dagda.argument_text("picture fill 0000000000000000000000000000000000000000000000000000000000000001"), AGENT)
	testing.expect(t, missing.result != .Applied)
	testing.expect_value(t, missing.deck_err, deck.Error.Invalid_Position)
	testing.expect_value(t, deck.history_len(&d), 0)

	out := bridge.commit(&b, target(s), bridge.EDIT_SET_BACKGROUND, dagda.argument_text("#1E90FF"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect(t, out.changed)
	testing.expect_value(t, s.background, deck.solid_background(deck.color_from_rgba({0x1E, 0x90, 0xFF, 255})))
	stale := bridge.commit(&b, {id = dagda.Object_Id(s.id), base_revision = out.current_revision - 1}, bridge.EDIT_SET_BACKGROUND, dagda.argument_text("inherit"), AGENT)
	testing.expect(t, stale.result != .Applied)

	out = bridge.commit(&b, target(s), bridge.EDIT_SET_BACKGROUND, dagda.argument_text("scheme accent2 -2500"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, s.background, deck.solid_background(deck.color_scheme(.Accent2, -2500)))

	// A picture the deck holds, by its hash.
	png := #load("../fixtures/shape-tile.png", []u8)
	testing.expect(t, deck.set_slide_background(&d, order[0], deck.picture_background({}), AGENT, png).changed)
	hash := deck.picture_hash(png)
	digits: [64]u8
	for v, i in hash {
		HEX := "0123456789abcdef"
		digits[2 * i], digits[2 * i + 1] = HEX[v >> 4], HEX[v & 15]
	}
	hex := fmt.tprintf("picture fit %s", string(digits[:]))
	out = bridge.commit(&b, target(s), bridge.EDIT_SET_BACKGROUND, dagda.argument_text(hex), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, s.background.kind, deck.Background_Kind.Picture)
	testing.expect_value(t, s.background.fit, deck.Background_Fit.Fit)
	testing.expect_value(t, s.background.image, hash)

	out = bridge.commit(&b, target(s), bridge.EDIT_HIDE_BACKGROUND_GRAPHICS, dagda.argument_text("true"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect(t, !s.show_master_shapes)

	depth := deck.history_len(&d)
	out = bridge.commit(&b, target(s), bridge.EDIT_APPLY_BACKGROUND_TO_ALL, dagda.argument_none(), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	first := deck.slide_by_id(&d, order[0])
	testing.expect_value(t, first.background, s.background)
	testing.expect(t, !first.show_master_shapes)
	testing.expect_value(t, deck.history_len(&d), depth + 1)

	// Undo Apply to All, then the hide, then Reset Background.
	testing.expect_value(t, deck.undo(&d, AGENT).err, deck.Error.None)
	testing.expect(t, first.show_master_shapes)
	testing.expect_value(t, deck.undo(&d, AGENT).err, deck.Error.None)
	testing.expect(t, s.show_master_shapes)
	out = bridge.commit(&b, target(s), bridge.EDIT_SET_BACKGROUND, dagda.argument_text("inherit"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, s.background.kind, deck.Background_Kind.Inherit)
}
