#+test
package main

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../deck"
import bridge "../edit_bridge"

@(private = "file")
review_bytes :: proc(d: ^deck.Deck) -> []u8 {
	data, err := deck.save(d, context.temp_allocator)
	assert(err == .None)
	return data
}

@(private = "file")
find_role :: proc(els: []dagda.Canvas_Element, role, text: string) -> (dagda.Canvas_Element, bool) {
	for el in els { if el.info.role == role && strings.contains(el.text, text) { return el, true } }
	return {}, false
}

@(private = "file")
a11y_name :: proc(w: ^Window, id: dagda.Object_Id) -> string {
	for node in w.chrome.a11y_nodes[:w.chrome.a11y_used] { if node.id == id { return node.name } }
	return ""
}

// An agent's plan shows as chips: the title's beside the title, the
// background's and the new slide's in the bar. Hovering previews a change
// without touching the deck; an agent cannot accept; the person accepts two
// one by one and rejects the rest, and that is one undo step.
@(test)
test_review_chips :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	defer review_destroy(w)
	window_canvas(w)
	original := slice.clone(review_bytes(w.doc), context.temp_allocator)

	s := deck.slide_by_id(w.doc, w.selected)
	title := deck.title_field(s)
	slide := dagda.Object_Id(s.id)
	plan := fmt.tprintf(`{{"agent":"Test agent","edits":[
		{{"object":"%d","revision":"%d","edit":"replace_text","text":"Proposed title"}},
		{{"object":"%d","revision":"%d","edit":"set_background","text":"#0B1E3A"}},
		{{"object":"%d","revision":"%d","edit":"add_slide","text":"Next steps"}}]}}`,
		title.info.id, title.revision, slide, s.layer_revision, slide, s.layer_revision)
	target := dagda.Action_Target{slide, s.layer_revision}
	testing.expect_value(t, window_validate_edit(w, target, bridge.EDIT_PROPOSE_PLAN, dagda.argument_text(plan)), dagda.Edit_Result.Applied)
	testing.expect_value(t, window_agent_edit(w, target, bridge.EDIT_PROPOSE_PLAN, dagda.argument_text(plan)), dagda.Edit_Result.Applied)
	testing.expect(t, slice.equal(review_bytes(w.doc), original))
	testing.expect(t, review_active(w))

	els := window_canvas(w).elements
	testing.expect(t, w.chrome.review_rect.height > 0)
	header, has_header := find_role(els, ROLE_REVIEW_HEADER, "Test agent proposes 3 changes")
	testing.expect(t, has_header, "the bar names the agent")
	_ = header
	chip, on_title := find_role(els, ROLE_REVIEW_CHIP, "Title → “Proposed title”")
	testing.expect(t, on_title)
	bg, has_bg := find_role(els, ROLE_REVIEW_CHIP, "Background → #0B1E3A")
	testing.expect(t, has_bg)
	_, has_new := find_role(els, ROLE_REVIEW_CHIP, "New slide after 1")
	testing.expect(t, has_new)
	// The title's chip is beside the title on the slide, the background's in the bar.
	testing.expect(t, chip.bounds.y >= w.chrome.stage_rect.y)
	testing.expect(t, bg.bounds.y < w.chrome.stage_rect.y)
	testing.expect_value(t, a11y_name(w, w.review.accept_ids[0]), "Accept change: Title → “Proposed title”")
	scope := w.chrome.scopes[REVIEW_SCOPE_INDEX]
	testing.expect_value(t, len(scope.members), 3 * 3 + 2)

	// Hovering the title's chip previews the new title; the deck stays.
	testing.expect(t, review_hover(w, w.review.chip_ids[0]))
	expect_text(t, &f, headline_id(w, title.info.id), "Proposed title")
	testing.expect(t, slice.equal(review_bytes(w.doc), original))
	testing.expect(t, review_hover(w, 0))
	expect_text(t, &f, headline_id(w, title.info.id), FIRST)

	// An agent's Accept is refused.
	changed, handled := review_action(w, w.review.accept_ids[0], .Driver)
	testing.expect(t, handled)
	_ = changed
	testing.expect(t, slice.equal(review_bytes(w.doc), original))

	// The person accepts the title, then the background, and rejects the rest.
	_, handled = review_action(w, w.review.accept_ids[0], .Local)
	testing.expect(t, handled)
	window_canvas(w)
	testing.expect_value(t, w.review.slot_count, 2)
	_, handled = review_action(w, w.review.accept_ids[0], .Local)
	testing.expect(t, handled)
	window_canvas(w)
	_, handled = review_action(w, w.review.reject_all_id, .Local)
	testing.expect(t, handled)
	window_canvas(w)
	testing.expect(t, !review_active(w))
	testing.expect_value(t, deck.slide_count(w.doc), 2)
	testing.expect_value(t, string(deck.title_field(deck.slide_by_id(w.doc, w.selected)).text), "Proposed title")
	testing.expect_value(t, deck.undo_steps(w.doc), 1)
	testing.expect(t, window_undo(w))
	testing.expect(t, slice.equal(review_bytes(w.doc), original))
}

// A change whose object the person edits after the plan arrives is stale:
// its chip says so and its Accept is disabled.
@(test)
test_review_stale_chip :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	defer review_destroy(w)
	window_canvas(w)
	s := deck.slide_by_id(w.doc, w.selected)
	title := deck.title_field(s)
	plan := fmt.tprintf(`{{"edits":[{{"object":"%d","revision":"%d","edit":"replace_text","text":"Later"}}]}}`, title.info.id, title.revision)
	testing.expect_value(t, window_agent_edit(w, {dagda.Object_Id(s.id), s.layer_revision}, bridge.EDIT_PROPOSE_PLAN, dagda.argument_text(plan)), dagda.Edit_Result.Applied)
	testing.expect(t, window_commit(w, title.info.id, "Edited by the person"))
	els := window_canvas(w).elements
	chip, found := find_role(els, ROLE_REVIEW_CHIP, "Stale · Title")
	testing.expect(t, found)
	_ = chip
	for el in els {
		if el.info.id == w.review.accept_ids[0] { testing.expect(t, el.disabled) }
	}
	testing.expect(t, strings.has_prefix(a11y_name(w, w.review.chip_ids[0]), "Stale proposed change"))
	_, handled := review_action(w, w.review.reject_ids[0], .Local)
	testing.expect(t, handled)
	window_canvas(w)
	testing.expect(t, !review_active(w))
}

// Opening another document drops the plans.
@(test)
test_review_new_document_drops_plans :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	defer review_destroy(w)
	window_canvas(w)
	s := deck.slide_by_id(w.doc, w.selected)
	plan := fmt.tprintf(`{{"edits":[{{"object":"%d","revision":"%d","edit":"set_background","text":"#0B1E3A"}}]}}`, s.id, s.layer_revision)
	testing.expect_value(t, window_agent_edit(w, {dagda.Object_Id(s.id), s.layer_revision}, bridge.EDIT_PROPOSE_PLAN, dagda.argument_text(plan)), dagda.Edit_Result.Applied)
	testing.expect(t, review_active(w))
	file_do_new(w)
	testing.expect(t, !review_active(w))
}
