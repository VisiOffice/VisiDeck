#+test
package main

import "core:slice"
import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../deck"
import bridge "../edit_bridge"

@(private = "file")
agents_check :: proc(w: ^Window) -> bool {
	c := w.menus.checks[REVIEW_AGENTS_CHECK]
	return c.id == w.review.agents_command && (c.checked.? or_else false)
}

// Edit > Review Agent Edits switches settings.review.agents for a person
// only. Checked, an agent's direct edit becomes a chip and leaves the deck
// as it was; it stays checked across opening another document.
@(test)
test_review_agent_edits_toggle :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	defer review_destroy(w)
	window_canvas(w)

	menus := COMMAND_MENU
	roles := COMMAND_ROLES
	testing.expect_value(t, menus[Command.Review_Agent_Edits], Menu.Edit)
	testing.expect_value(t, roles[Command.Review_Agent_Edits], ROLE_REVIEW_AGENTS_MENU)
	testing.expect_value(t, command_label(w, .Review_Agent_Edits), "Review Agent Edits")
	testing.expect(t, command_available(w, .Review_Agent_Edits))
	id := command_id(w, .Review_Agent_Edits)^
	testing.expect(t, id != 0)
	testing.expect_value(t, w.review.store.agents, bridge.Review_Mode.Edit)
	testing.expect(t, !agents_check(w))
	testing.expect(t, w.menus.checks[REVIEW_AGENTS_CHECK].id == id)

	// An agent cannot turn it on (or, later, off).
	_, handled := menu_action(w, id, .Driver)
	testing.expect(t, handled)
	testing.expect_value(t, w.review.store.agents, bridge.Review_Mode.Edit)

	// The person turns it on.
	_, handled = menu_action(w, id, .Local)
	testing.expect(t, handled)
	testing.expect_value(t, w.review.store.agents, bridge.Review_Mode.Propose)
	window_canvas(w)
	testing.expect(t, agents_check(w))
	_, _ = menu_action(w, id, .Driver)
	testing.expect_value(t, w.review.store.agents, bridge.Review_Mode.Propose)

	// An agent's direct edit is now a proposed change, shown as a chip.
	before := slice.clone(deck_bytes(w.doc), context.temp_allocator)
	title := deck.title_field(deck.slide_by_id(w.doc, w.selected))
	result := window_agent_edit(w, {title.info.id, title.revision}, bridge.EDIT_REPLACE_TEXT, dagda.argument_text("Agent title"))
	testing.expect_value(t, result, dagda.Edit_Result.Applied)
	testing.expect(t, slice.equal(deck_bytes(w.doc), before), "the deck is unchanged")
	els := window_canvas(w).elements
	chip := false
	for el in els { if el.info.role == ROLE_REVIEW_CHIP && strings.contains(el.text, "Agent title") { chip = true } }
	testing.expect(t, chip, "the change has a chip")

	// Opening another document drops the plans and keeps the setting.
	review_reset(w)
	testing.expect_value(t, w.review.store.agents, bridge.Review_Mode.Propose)

	// The person turns it off.
	_, _ = menu_action(w, id, .Local)
	testing.expect_value(t, w.review.store.agents, bridge.Review_Mode.Edit)
	window_canvas(w)
	testing.expect(t, !agents_check(w))
}

@(private = "file")
deck_bytes :: proc(d: ^deck.Deck) -> []u8 {
	data, err := deck.save(d, context.temp_allocator)
	assert(err == .None)
	return data
}
