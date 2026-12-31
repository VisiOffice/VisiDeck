package edit_bridge_test

import "core:mem"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"
import open_scenario "../open_scenario"

DESKTOP :: deck.Author_Id(1)
PERSON :: deck.Actor{author = DESKTOP, origin = .Human}
AGENT :: deck.Actor{author = DESKTOP, origin = .Agent}

SLIDE_A_TITLE :: "Quarterly results"
SLIDE_B_TITLE :: "Next steps"

Seen_Event :: struct {
	kind:          deck.Change_Kind,
	deck_revision: dagda.Revision,
	actor:         deck.Actor,
	slide:         deck.Slide_Id,
	object:        dagda.Object_Id,
	revision:      dagda.Revision,
	buf:           [64]u8,
	len:           int,
}

Recorder :: struct {
	seen:  [16]Seen_Event,
	count: int,
}

record_event :: proc(user_data: rawptr, event: deck.Event) {
	r := (^Recorder)(user_data)
	if r.count >= len(r.seen) {
		return
	}
	s := &r.seen[r.count]
	s.kind = event.kind
	s.deck_revision = event.deck_revision
	s.actor = event.actor
	s.slide = event.slide
	s.object = event.title.object.id
	s.revision = event.title.revision
	s.len = copy(s.buf[:], event.title.text)
	r.count += 1
}

seen_text :: proc(s: ^Seen_Event) -> string {
	return string(s.buf[:s.len])
}

Budget_State :: struct {
	backing: mem.Allocator,
	allowed: int,
}

budget_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	state := (^Budget_State)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed {
		if state.allowed <= 0 {
			return nil, .Out_Of_Memory
		}
		state.allowed -= 1
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
test_discover_preview_stale_retry_and_undo :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {SLIDE_A_TITLE, SLIDE_B_TITLE}), deck.Error.None)
	defer deck.destroy(&d)

	rec: Recorder
	testing.expect(t, deck.add_observer(&d, record_event, &rec))

	b: bridge.Bridge
	defer bridge.destroy(&b)
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)

	// 1. Discover slide B's title through VisiDeck, then discover its
	// advertised replace_text edit through Dagda using its discovered ID.
	slides := first_two(&d)
	slide_b := slides[1]
	snap_b0, find_err := deck.find_title(&d, slide_b, deck.ROLE_TITLE)
	testing.expect_value(t, find_err, deck.Error.None)
	testing.expect_value(t, snap_b0.text, SLIDE_B_TITLE)
	testing.expect_value(t, snap_b0.revision, dagda.Revision(0))
	title_b_id := snap_b0.object.id
	target_b0 := deck.target_of(snap_b0)

	found_edits: [4]dagda.Advertised_Edit
	written, total := dagda.edits_for(bridge.advertised_edits(&b), title_b_id, found_edits[:])
	testing.expect_value(t, written, 4)
	testing.expect_value(t, total, 11)
	testing.expect_value(t, found_edits[0].object_id, title_b_id)
	testing.expect_value(t, found_edits[0].edit, bridge.EDIT_REPLACE_TEXT)
	testing.expect_value(t, found_edits[0].argument, dagda.Edit_Argument_Kind.Text)
	discovered_edit := found_edits[0].edit

	// 2. Preview a rename; verify the preview owns its proposed text,
	// committed state and revision stay unchanged, no event fires, and
	// release the preview cleanly.
	proposed_buf := []u8{'A', 'g', 'e', 'n', 't', ' ', 'p', 'l', 'a', 'n'}
	prev, prev_outcome := bridge.preview(&b, target_b0, discovered_edit, dagda.argument_text(string(proposed_buf)))
	testing.expect_value(t, prev_outcome.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, prev_outcome.deck_err, deck.Error.None)
	testing.expect_value(t, prev_outcome.current_revision, dagda.Revision(0))

	// Mutate source buffer to prove preview owns its text copy.
	proposed_buf[0] = 'X'
	testing.expect_value(t, prev.target, target_b0)
	testing.expect_value(t, prev.edit, discovered_edit)
	testing.expect_value(t, prev.argument.text, "Agent plan")

	after_preview, snap_err := deck.snapshot(&d, title_b_id)
	testing.expect_value(t, snap_err, deck.Error.None)
	testing.expect_value(t, after_preview.text, SLIDE_B_TITLE)
	testing.expect_value(t, after_preview.revision, dagda.Revision(0))
	testing.expect_value(t, rec.count, 0)

	stale_target := prev.target
	dagda.preview_destroy(&prev)
	testing.expect_value(t, prev.edit, "")
	testing.expect_value(t, prev.argument.text, "")

	// 3. Person edits slide B's title first.
	human_res := deck.commit(&d, target_b0, "Human roadmap", PERSON)
	testing.expect_value(t, human_res.err, deck.Error.None)
	testing.expect_value(t, human_res.revision, dagda.Revision(1))
	testing.expect(t, human_res.changed)
	testing.expect_value(t, rec.count, 1)

	// Submit the agent's earlier (revision 0) proposal through Dagda's commit dispatch.
	stale_outcome := bridge.commit(&b, stale_target, discovered_edit, dagda.argument_text("Agent plan"), AGENT)
	testing.expect_value(t, stale_outcome.result, dagda.Edit_Result.Stale_Revision)
	testing.expect_value(t, stale_outcome.deck_err, deck.Error.Stale_Revision)
	testing.expect_value(t, stale_outcome.current_revision, dagda.Revision(1))
	testing.expect(t, !stale_outcome.changed)
	testing.expect(t, stale_outcome.dispatched)

	// Person's text is preserved and no extra observer event fired.
	after_stale, stale_snap_err := deck.snapshot(&d, title_b_id)
	testing.expect_value(t, stale_snap_err, deck.Error.None)
	testing.expect_value(t, after_stale.text, "Human roadmap")
	testing.expect_value(t, after_stale.revision, dagda.Revision(1))
	testing.expect_value(t, rec.count, 1)

	// 4. Retry from a fresh target; verify one mutation, one event,
	// desktop author + agent origin preserved, and undo through VisiDeck history.
	fresh_target := deck.target_of(after_stale)
	testing.expect_value(t, fresh_target.base_revision, stale_outcome.current_revision)

	retry_outcome := bridge.commit(&b, fresh_target, discovered_edit, dagda.argument_text("Agent plan v2"), AGENT)
	testing.expect_value(t, retry_outcome.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, retry_outcome.deck_err, deck.Error.None)
	testing.expect_value(t, retry_outcome.current_revision, dagda.Revision(2))
	testing.expect(t, retry_outcome.changed)
	testing.expect(t, retry_outcome.dispatched)

	after_retry, retry_snap_err := deck.snapshot(&d, title_b_id)
	testing.expect_value(t, retry_snap_err, deck.Error.None)
	testing.expect_value(t, after_retry.text, "Agent plan v2")
	testing.expect_value(t, after_retry.revision, dagda.Revision(2))

	// Exactly one new commit event with desktop author and Agent origin.
	testing.expect_value(t, rec.count, 2)
	testing.expect_value(t, rec.seen[1].kind, deck.Change_Kind.Commit)
	testing.expect_value(t, rec.seen[1].actor, AGENT)
	testing.expect_value(t, rec.seen[1].slide, slide_b)
	testing.expect_value(t, rec.seen[1].object, title_b_id)
	testing.expect_value(t, rec.seen[1].revision, dagda.Revision(2))
	testing.expect_value(t, seen_text(&rec.seen[1]), "Agent plan v2")

	// History entry records desktop author with Agent origin.
	hist_len := deck.history_len(&d)
	testing.expect_value(t, hist_len, 2)
	last_change, ok := deck.history_at(&d, hist_len - 1)
	testing.expect(t, ok)
	testing.expect_value(t, last_change.actor, AGENT)
	testing.expect_value(t, last_change.object, title_b_id)
	testing.expect_value(t, last_change.before_revision, dagda.Revision(1))
	testing.expect_value(t, last_change.after_revision, dagda.Revision(2))

	// Desktop person undoes the agent's change through existing VisiDeck history.
	undo_res := deck.undo(&d, PERSON)
	testing.expect_value(t, undo_res.err, deck.Error.None)
	testing.expect_value(t, undo_res.object, title_b_id)
	testing.expect_value(t, undo_res.revision, dagda.Revision(3))

	after_undo, undo_snap_err := deck.snapshot(&d, title_b_id)
	testing.expect_value(t, undo_snap_err, deck.Error.None)
	testing.expect_value(t, after_undo.text, "Human roadmap")
	testing.expect_value(t, after_undo.revision, dagda.Revision(3))
	testing.expect_value(t, rec.count, 3)
	testing.expect_value(t, rec.seen[2].kind, deck.Change_Kind.Undo)
	testing.expect_value(t, rec.seen[2].actor, PERSON)
	testing.expect_value(t, seen_text(&rec.seen[2]), "Human roadmap")

	// Slide A was never affected.
	slide_a_snap, a_err := deck.find_title(&d, slides[0], deck.ROLE_TITLE)
	testing.expect_value(t, a_err, deck.Error.None)
	testing.expect_value(t, slide_a_snap.text, SLIDE_A_TITLE)
	testing.expect_value(t, slide_a_snap.revision, dagda.Revision(0))
}

@(test)
test_preview_rejects_stale_target_with_current_revision :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {SLIDE_A_TITLE, SLIDE_B_TITLE}), deck.Error.None)
	defer deck.destroy(&d)

	rec: Recorder
	testing.expect(t, deck.add_observer(&d, record_event, &rec))

	b: bridge.Bridge
	defer bridge.destroy(&b)
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)

	slides := first_two(&d)
	snap_b0, find_err := deck.find_title(&d, slides[1], deck.ROLE_TITLE)
	testing.expect_value(t, find_err, deck.Error.None)
	stale_target := deck.target_of(snap_b0)

	// Advance slide B's title to revision 1.
	human_res := deck.commit(&d, stale_target, "Human roadmap", PERSON)
	testing.expect_value(t, human_res.err, deck.Error.None)
	testing.expect_value(t, human_res.revision, dagda.Revision(1))
	testing.expect_value(t, deck.history_len(&d), 1)
	testing.expect_value(t, rec.count, 1)

	// Preview against revision 0 must fail with Stale_Revision and report revision 1.
	prev, outcome := bridge.preview(&b, stale_target, bridge.EDIT_REPLACE_TEXT, dagda.argument_text("Stale draft"))
	testing.expect_value(t, outcome.result, dagda.Edit_Result.Stale_Revision)
	testing.expect_value(t, outcome.deck_err, deck.Error.Stale_Revision)
	testing.expect_value(t, outcome.current_revision, dagda.Revision(1))
	testing.expect_value(t, prev.edit, "")
	testing.expect_value(t, prev.argument.text, "")

	// Title, revision, history, and observer count remain untouched.
	after, snap_err := deck.snapshot(&d, snap_b0.object.id)
	testing.expect_value(t, snap_err, deck.Error.None)
	testing.expect_value(t, after.text, "Human roadmap")
	testing.expect_value(t, after.revision, dagda.Revision(1))
	testing.expect_value(t, deck.history_len(&d), 1)
	testing.expect_value(t, rec.count, 1)
}

@(test)
test_preview_rejects_invalid_utf8_and_exposes_deck_error :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {SLIDE_A_TITLE, SLIDE_B_TITLE}), deck.Error.None)
	defer deck.destroy(&d)

	rec: Recorder
	testing.expect(t, deck.add_observer(&d, record_event, &rec))

	b: bridge.Bridge
	defer bridge.destroy(&b)
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)

	slides := first_two(&d)
	snap_b0, find_err := deck.find_title(&d, slides[1], deck.ROLE_TITLE)
	testing.expect_value(t, find_err, deck.Error.None)
	target_b0 := deck.target_of(snap_b0)

	bad_utf8 := []u8{0xff, 0xfe}
	prev, outcome := bridge.preview(&b, target_b0, bridge.EDIT_REPLACE_TEXT, dagda.argument_text(string(bad_utf8)))
	testing.expect_value(t, outcome.result, dagda.Edit_Result.Not_Handled)
	testing.expect_value(t, outcome.deck_err, deck.Error.Invalid_Text)
	testing.expect_value(t, outcome.current_revision, dagda.Revision(0))
	testing.expect_value(t, prev.edit, "")
	testing.expect_value(t, prev.argument.text, "")

	// Title, revision, history, and observer count remain untouched.
	after, snap_err := deck.snapshot(&d, snap_b0.object.id)
	testing.expect_value(t, snap_err, deck.Error.None)
	testing.expect_value(t, after.text, SLIDE_B_TITLE)
	testing.expect_value(t, after.revision, dagda.Revision(0))
	testing.expect_value(t, deck.history_len(&d), 0)
	testing.expect_value(t, rec.count, 0)
}

@(test)
test_preview_alloc_failure_cleans_up :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {SLIDE_A_TITLE, SLIDE_B_TITLE}), deck.Error.None)
	defer deck.destroy(&d)

	b: bridge.Bridge
	defer bridge.destroy(&b)
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)

	slides := first_two(&d)
	snap_b0, find_err := deck.find_title(&d, slides[1], deck.ROLE_TITLE)
	testing.expect_value(t, find_err, deck.Error.None)
	target_b0 := deck.target_of(snap_b0)

	// Allow only the edit-name clone inside dagda.preview_edit so text clone fails;
	// both temporary deck.Preview and partial dagda allocation must be released cleanly.
	state := Budget_State{backing = context.allocator, allowed = 1}
	failing_alloc := mem.Allocator{procedure = budget_alloc_proc, data = &state}

	prev, outcome := bridge.preview(&b, target_b0, bridge.EDIT_REPLACE_TEXT, dagda.argument_text("Draft"), failing_alloc)
	testing.expect_value(t, outcome.result, dagda.Edit_Result.Alloc_Failed)
	testing.expect_value(t, outcome.deck_err, deck.Error.Alloc_Failed)
	testing.expect_value(t, outcome.current_revision, dagda.Revision(0))
	testing.expect_value(t, prev.edit, "")
	testing.expect_value(t, prev.argument.text, "")
}

@(test)
test_wrong_argument_kind_never_reaches_handler :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {SLIDE_A_TITLE, SLIDE_B_TITLE}), deck.Error.None)
	defer deck.destroy(&d)

	rec: Recorder
	testing.expect(t, deck.add_observer(&d, record_event, &rec))

	b: bridge.Bridge
	defer bridge.destroy(&b)
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)

	slides := first_two(&d)
	snap_b, find_err := deck.find_title(&d, slides[1], deck.ROLE_TITLE)
	testing.expect_value(t, find_err, deck.Error.None)
	target_b := deck.target_of(snap_b)

	// Rect and None arguments must be rejected by Dagda before handle_edit is invoked.
	rect_outcome := bridge.commit(
		&b,
		target_b,
		bridge.EDIT_REPLACE_TEXT,
		dagda.argument_rect({x = 10, y = 20, width = 100, height = 40}),
		AGENT,
	)
	testing.expect_value(t, rect_outcome.result, dagda.Edit_Result.Wrong_Argument)
	testing.expect(t, !rect_outcome.dispatched)
	testing.expect_value(t, rect_outcome.deck_err, deck.Error.None)

	none_outcome := bridge.commit(&b, target_b, bridge.EDIT_REPLACE_TEXT, dagda.argument_none(), AGENT)
	testing.expect_value(t, none_outcome.result, dagda.Edit_Result.Wrong_Argument)
	testing.expect(t, !none_outcome.dispatched)
	testing.expect_value(t, none_outcome.deck_err, deck.Error.None)

	// Preview also rejects wrong argument kind without allocating or mutating.
	prev, prev_outcome := bridge.preview(&b, target_b, bridge.EDIT_REPLACE_TEXT, dagda.argument_rect({width = 1, height = 1}))
	testing.expect_value(t, prev_outcome.result, dagda.Edit_Result.Wrong_Argument)
	testing.expect_value(t, prev_outcome.deck_err, deck.Error.None)
	testing.expect_value(t, prev.edit, "")
	testing.expect_value(t, prev.argument.text, "")

	// Deck state, history, and observers remain untouched.
	after, snap_err := deck.snapshot(&d, snap_b.object.id)
	testing.expect_value(t, snap_err, deck.Error.None)
	testing.expect_value(t, after.text, SLIDE_B_TITLE)
	testing.expect_value(t, after.revision, dagda.Revision(0))
	testing.expect_value(t, deck.history_len(&d), 0)
	testing.expect_value(t, rec.count, 0)
}

// --- Opening a document over a live deck ---
//
// The checks live in tests/open_scenario so that scripts/test.sh can
// run the same code as js_wasm32. A failure names the check.

@(test)
test_open_replaces_live_document_and_resumes_discovery :: proc(t: ^testing.T) {
	testing.expect_value(t, open_scenario.open_replaces_live_document(), open_scenario.Outcome.Passed)
}

@(test)
test_corrupt_open_leaves_live_deck_and_targets_alone :: proc(t: ^testing.T) {
	testing.expect_value(t, open_scenario.corrupt_open_leaves_live_deck_alone(), open_scenario.Outcome.Passed)
}

// first_two is the order of a two-slide deck as a value that can be
// kept and compared.
first_two :: proc(d: ^deck.Deck) -> [deck.SLIDE_COUNT]deck.Slide_Id {
	order, _ := deck.slide_order(d)
	return {order[0], order[1]}
}

// A slide added to the deck is discoverable and editable through the
// bridge that was already attached, whichever way it was added.
@(test)
test_added_slides_are_discovered_through_the_same_bridge :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {SLIDE_A_TITLE, SLIDE_B_TITLE}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	defer bridge.destroy(&b)
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	// A title and a body for each slide, the title first.
	earlier := bridge.advertised_edits(&b)
	testing.expect_value(t, len(earlier), 84)
	first, second := earlier[0].object_id, earlier[2].object_id
	// A proposal for the second title from before the adds.
	held, _ := deck.snapshot(&d, second)
	pending := deck.target_of(held)

	third, third_err := bridge.add_slide(&b, "Third", PERSON)
	testing.expect_value(t, third_err, deck.Error.None)
	// Straight to the deck, behind the bridge's back.
	fourth, fourth_err := deck.add_slide(&d, "Fourth", AGENT)
	testing.expect_value(t, fourth_err, deck.Error.None)

	now := bridge.advertised_edits(&b)
	testing.expect_value(t, len(now), 168)
	testing.expect_value(t, len(earlier), 84)
	want := [4]dagda.Object_Id{first, second, third.object.id, fourth.object.id}
	for edit, i in now[:2*len(want)] {
		if i % 2 == 0 {
			testing.expect_value(t, edit.object_id, want[i / 2])
		} else {
			body, _ := deck.snapshot(&d, edit.object_id)
			title, _ := deck.snapshot(&d, want[i / 2])
			testing.expect_value(t, body.object.role, deck.ROLE_BODY)
			testing.expect_value(t, body.slide, title.slide)
		}
		testing.expect_value(t, edit.edit, bridge.EDIT_REPLACE_TEXT)
		testing.expect_value(t, edit.argument, dagda.Edit_Argument_Kind.Text)
	}

	// Preview and commit reach both new titles, by the IDs discovery gave.
	for id, i in ([2]dagda.Object_Id{now[4].object_id, now[6].object_id}) {
		snap, _ := deck.snapshot(&d, id)
		text := i == 0 ? "Third, renamed" : "Fourth, renamed"
		prev, shown := bridge.preview(&b, deck.target_of(snap), bridge.EDIT_REPLACE_TEXT, dagda.argument_text(text))
		testing.expect_value(t, shown.result, dagda.Edit_Result.Applied)
		dagda.preview_destroy(&prev)
		done := bridge.commit(&b, deck.target_of(snap), bridge.EDIT_REPLACE_TEXT, dagda.argument_text(text), AGENT)
		testing.expect_value(t, done.result, dagda.Edit_Result.Applied)
		testing.expect(t, done.dispatched && done.changed)
		after, _ := deck.snapshot(&d, id)
		testing.expect_value(t, after.text, text)
	}

	// The earlier proposal is as good as it was.
	late := bridge.commit(&b, pending, bridge.EDIT_REPLACE_TEXT, dagda.argument_text("Second, late"), PERSON)
	testing.expect_value(t, late.result, dagda.Edit_Result.Applied)

	// Every slide up to the limit is advertised, title then body.
	for deck.slide_count(&d) < deck.MAX_SLIDES {
		_, more := bridge.add_slide(&b, "More", PERSON)
		testing.expect_value(t, more, deck.Error.None)
	}
	testing.expect_value(t, len(bridge.advertised_edits(&b)), bridge.MAX_EDITS)
	// A full deck: nothing is added and discovery is unchanged.
	_, full := bridge.add_slide(&b, "One too many", PERSON)
	testing.expect_value(t, full, deck.Error.Deck_Full)
	testing.expect_value(t, len(bridge.advertised_edits(&b)), bridge.MAX_EDITS)

	// Discovery follows a reorder too.
	testing.expect_value(t, deck.move_slide(&d, fourth.slide, 0, PERSON), deck.Error.None)
	testing.expect_value(t, bridge.advertised_edits(&b)[0].object_id, fourth.object.id)
}

// A duplicated slide's title and body are advertised right after its
// source's, through the bridge that was already attached, and a full
// deck is refused with the table as it was.
@(test)
test_duplicated_slides_are_advertised_after_their_source :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {SLIDE_A_TITLE, SLIDE_B_TITLE}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	defer bridge.destroy(&b)
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	slides := first_two(&d)
	earlier := bridge.advertised_edits(&b)
	first_title, first_body, second_title := earlier[0].object_id, earlier[1].object_id, earlier[2].object_id
	body, _ := deck.snapshot(&d, first_body)
	done := bridge.commit(&b, deck.target_of(body), bridge.EDIT_REPLACE_TEXT, dagda.argument_text("one\ntwo"), PERSON)
	testing.expect_value(t, done.result, dagda.Edit_Result.Applied)
	revision := d.revision

	copy, err := bridge.duplicate_slide(&b, slides[0], AGENT)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, d.revision, revision + 1)
	now := bridge.advertised_edits(&b)
	testing.expect_value(t, len(now), 126)
	testing.expect_value(t, now[0].object_id, first_title)
	testing.expect_value(t, now[1].object_id, first_body)
	testing.expect_value(t, now[2].object_id, copy.object.id)
	testing.expect_value(t, now[4].object_id, second_title)
	copied, _ := deck.snapshot(&d, now[3].object_id)
	testing.expect_value(t, copied.slide, copy.slide)
	testing.expect_value(t, copied.object.role, deck.ROLE_BODY)
	testing.expect_value(t, copied.text, "one\ntwo")

	// The copy's body is edited through the bridge by the ID discovery
	// gave; the source's is untouched.
	edited := bridge.commit(&b, deck.target_of(copied), bridge.EDIT_REPLACE_TEXT, dagda.argument_text("one\ntwo\nthree"), AGENT)
	testing.expect_value(t, edited.result, dagda.Edit_Result.Applied)
	source, _ := deck.snapshot(&d, first_body)
	testing.expect_value(t, source.text, "one\ntwo")

	_, unknown := bridge.duplicate_slide(&b, 9999, AGENT)
	testing.expect_value(t, unknown, deck.Error.Unknown_Slide)
	for deck.slide_count(&d) < deck.MAX_SLIDES {
		_, fill_err := bridge.duplicate_slide(&b, copy.slide, AGENT)
		testing.expect_value(t, fill_err, deck.Error.None)
	}
	testing.expect_value(t, len(bridge.advertised_edits(&b)), bridge.MAX_EDITS)
	_, full := bridge.duplicate_slide(&b, slides[0], AGENT)
	testing.expect_value(t, full, deck.Error.Deck_Full)
	testing.expect_value(t, len(bridge.advertised_edits(&b)), bridge.MAX_EDITS)
}

@(test)
preview_and_commit_box_use_the_text_revision :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"A", "B"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	defer bridge.destroy(&b)
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	body, _ := deck.find_body(&d, d.order[0])
	target := deck.target_of(body)
	arg := dagda.argument_rect({100, 200, 300, 400})
	p, shown := bridge.preview(&b, target, bridge.EDIT_SET_RECT, arg)
	testing.expect_value(t, shown.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, p.argument.rect, arg.rect)
	dagda.preview_destroy(&p)
	testing.expect_value(t, deck.history_len(&d), 0)
	for bad in ([]dagda.Rect{{0.5, 0, 1, 1}, {0, 0, 0, 1}, {3e10, 0, 1, 1}}) {
		_, rejected := bridge.preview(&b, target, bridge.EDIT_SET_RECT, dagda.argument_rect(bad))
		testing.expect_value(t, rejected.deck_err, deck.Error.Invalid_Position)
	}
	testing.expect(t, bridge.commit(&b, target, bridge.EDIT_REPLACE_TEXT, dagda.argument_text("New"), PERSON).changed)
	_, stale := bridge.preview(&b, target, bridge.EDIT_SET_RECT, arg)
	testing.expect_value(t, stale.result, dagda.Edit_Result.Stale_Revision)
	testing.expect_value(t, bridge.commit(&b, target, bridge.EDIT_SET_RECT, arg, AGENT).result, dagda.Edit_Result.Stale_Revision)
	target.base_revision = stale.current_revision
	testing.expect(t, bridge.commit(&b, target, bridge.EDIT_SET_RECT, arg, AGENT).changed)
	notes, _ := deck.find_notes(&d, body.slide)
	testing.expect_value(t, bridge.commit(&b, deck.target_of(notes), bridge.EDIT_SET_RECT, arg, AGENT).result, dagda.Edit_Result.Unknown_Edit)
}

@(test)
test_shape_discovery_spans_slides_and_grows_past_the_field_table :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"One", "Two"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)
	shape := deck.Shape{kind=.Rectangle, rect={0, 0, 500, 500}}
	for _ in 0..<deck.MAX_SLIDE_SHAPES {
		_, err := deck.insert_shape(&d, d.order[0], shape, {})
		testing.expect_value(t, err, deck.Error.None)
	}
	_, full := deck.insert_shape(&d, d.order[0], shape, {})
	testing.expect_value(t, full, deck.Error.Deck_Full)
	for _ in 1..<deck.MAX_SLIDE_SHAPES {
		_, e := deck.insert_shape(&d, d.order[1], shape, {})
		testing.expect_value(t, e, deck.Error.None)
	}
	third,e:=deck.add_slide(&d,"Three",{})
	testing.expect_value(t,e,deck.Error.None)
	for _ in 0..<deck.MAX_SLIDE_SHAPES {
		_,e:=deck.insert_shape(&d,third.slide,shape,{})
		testing.expect_value(t,e,deck.Error.None)
	}
	last, err := deck.insert_shape(&d, d.order[1], shape, {})
	testing.expect_value(t, err, deck.Error.None)
	all := bridge.advertised_edits(&b)
	testing.expect(t, len(all) > bridge.MAX_EDITS)
	_, sh, _ := deck.find_shape(&d, last)
	target := dagda.Action_Target{id=last, base_revision=sh.revision}
	res := bridge.commit(&b, target, "set_corner_radius", dagda.argument_text("60"), {})
	testing.expect(t, res.changed)
	testing.expect_value(t, sh.corner_radius, 60)
}

@(test)
test_format_edits_preview_reject_stale_and_commit :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"One", "Two"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)
	s := deck.slide_by_id(&d,d.order[0])
	for name,i in ([2]string{bridge.CHAR_STYLE,bridge.PARA_ALIGN}) {
		target := dagda.Action_Target{deck.title_field(s).info.id,deck.title_field(s).revision}
		arg := dagda.argument_text(i==0 ? "0,2,bold,on" : "0,0,center")
		prev,checked := bridge.preview(&b,target,name,arg)
		testing.expect_value(t,checked.result,dagda.Edit_Result.Applied)
		dagda.preview_destroy(&prev)
		testing.expect_value(t,deck.title_field(s).revision,target.base_revision)
		testing.expect(t,bridge.commit(&b,target,name,arg,AGENT).changed)
		_,stale := bridge.preview(&b,target,name,arg)
		testing.expect_value(t,stale.result,dagda.Edit_Result.Stale_Revision)
		testing.expect_value(t,bridge.commit(&b,target,name,arg,AGENT).result,dagda.Edit_Result.Stale_Revision)
	}
}

@(test)
test_agents_justify_paragraphs :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"One", "Two"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)
	body := deck.body_field(deck.slide_by_id(&d, d.order[0]))
	testing.expect(t, deck.commit(&d, {body.info.id, body.revision}, "one\ntwo", AGENT).changed)
	arg := dagda.argument_text("4,4,justify")
	testing.expect(t, bridge.commit(&b, {body.info.id, body.revision}, bridge.PARA_ALIGN, arg, AGENT).changed)
	testing.expect_value(t, deck.alignment_at(body.format, 0), dagda.Label_H_Align.Left)
	testing.expect_value(t, deck.alignment_at(body.format, 1), dagda.Label_H_Align.Justify)
	bad := dagda.argument_text("0,0,justified")
	testing.expect(t, !bridge.commit(&b, {body.info.id, body.revision}, bridge.PARA_ALIGN, bad, AGENT).changed)
}

@(test)
test_agents_strike_through_text :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"One", "Two"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)
	title := deck.title_field(deck.slide_by_id(&d, d.order[0]))
	on := dagda.argument_text("0,3,strikethrough,on")
	testing.expect(t, bridge.commit(&b, {title.info.id, title.revision}, bridge.CHAR_STYLE, on, AGENT).changed)
	testing.expect_value(t, deck.range_state(title.format, 0, 3, deck.STRIKETHROUGH), dagda.Toggle_State.On)
	off := dagda.argument_text("0,3,strikethrough,off")
	testing.expect(t, bridge.commit(&b, {title.info.id, title.revision}, bridge.CHAR_STYLE, off, AGENT).changed)
	testing.expect_value(t, len(title.format.runs), 0)
	bad := dagda.argument_text("0,3,strike,on")
	testing.expect(t, !bridge.commit(&b, {title.info.id, title.revision}, bridge.CHAR_STYLE, bad, AGENT).changed)
}

@(test)
text_box_edits_preview_and_refuse_stale_targets :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Photo","End"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)
	slide := deck.slide_by_id(&d, d.order[0])
	target := dagda.Action_Target{dagda.Object_Id(slide.id), slide.layer_revision}
	rect := dagda.argument_rect({0, 0, 1000000, 300000})
	proposal, shown := bridge.preview(&b, target,"insert_text_box", rect)
	testing.expect_value(t, shown.result, dagda.Edit_Result.Applied)
	dagda.preview_destroy(&proposal)
	testing.expect_value(t, deck.layer_count(slide), 2)
	testing.expect(t, bridge.commit(&b, target,"insert_text_box", rect, AGENT).changed)
	testing.expect_value(t, bridge.commit(&b, target,"insert_text_box", rect, AGENT).result, dagda.Edit_Result.Stale_Revision)
	box := &slide.boxes[0]
	for spec in ([5]struct{name: string, arg: dagda.Edit_Argument}{
		{"replace_text", dagda.argument_text("Caption")}, {"set_font_size", dagda.argument_text("14")},
		{"set_rect", dagda.argument_rect({200000, 100, 1500000, 500000})},
		{"restack", dagda.argument_text("0")}, {"delete_text_box", {}},
	}) {
		target = {box.field.info.id, box.field.revision}
		before := d.revision
		p, check := bridge.preview(&b, target, spec.name, spec.arg)
		testing.expect_value(t, check.result, dagda.Edit_Result.Applied)
		dagda.preview_destroy(&p)
		testing.expect_value(t, d.revision, before)
		testing.expect(t, bridge.commit(&b, target, spec.name, spec.arg, AGENT).changed)
		if box.live { testing.expect_value(t, bridge.commit(&b, target, spec.name, spec.arg, AGENT).result, dagda.Edit_Result.Stale_Revision) }
	}
	testing.expect_value(t, deck.layer_count(slide), 2)
}

@(test)
guide_edits_preview_commit_and_undo :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Guides","End"}), deck.Error.None)
	defer deck.destroy(&d)
	slide := deck.slide_by_id(&d, d.order[1])
	// The window offers the deck's guide edits on the slide it shows.
	table: [bridge.MAX_EDITS]dagda.Advertised_Edit
	n := bridge.advertise_into(&d, table[:], slide.id)
	edits := table[:n]
	for name in bridge.GUIDE_EDITS {
		found := 0
		for e in edits { if e.edit == name { found += 1; testing.expect_value(t, e.object_id, dagda.Object_Id(slide.id)) } }
		testing.expectf(t, found == 1, "%s offered once", name)
	}
	commit :: proc(d: ^deck.Deck, edits: []dagda.Advertised_Edit, target: dagda.Action_Target, name, arg: string) -> bridge.Commit_Outcome {
		return bridge.commit_declared(d, edits, target, name, dagda.argument_text(arg), AGENT)
	}
	target := dagda.Action_Target{dagda.Object_Id(slide.id), slide.layer_revision}
	before := d.revision
	check := bridge.guide_edit(&d, target, "add_guide", "vertical", AGENT, false)
	testing.expect_value(t, check.err, deck.Error.None)
	testing.expect_value(t, d.revision, before)
	testing.expect(t, commit(&d, edits, target, "add_guide", "vertical").changed)
	testing.expect_value(t, d.guides[0], deck.Guide{.Vertical, deck.SLIDE_WIDTH_EMU / 2})
	// Guide edits leave slide targets current.
	testing.expect(t, commit(&d, edits, target, "add_guide", "horizontal 100").changed)
	testing.expect(t, commit(&d, edits, target, "move_guide", "1 200").changed)
	testing.expect_value(t, d.guides[1], deck.Guide{.Horizontal, 200})
	testing.expect(t, commit(&d, edits, target, "set_grid_spacing", "360000").changed)
	testing.expect_value(t, d.grid_spacing, 360_000)
	testing.expect(t, commit(&d, edits, target, "remove_guide", "0").changed)
	testing.expect_value(t, len(d.guides), 1)
	for bad in ([?]struct{name, arg: string}{
		{"add_guide", "diagonal"}, {"add_guide", "vertical -5"}, {"move_guide", "0"},
		{"move_guide", "7 10"}, {"remove_guide", "x"}, {"set_grid_spacing", "3"},
	}) {
		testing.expectf(t, !commit(&d, edits, target, bad.name, bad.arg).changed, "%s %s refused", bad.name, bad.arg)
	}
	testing.expect_value(t, deck.undo(&d, AGENT).err, deck.Error.None)
	testing.expect_value(t, len(d.guides), 2)
	stale := dagda.Action_Target{dagda.Object_Id(slide.id), slide.layer_revision + 1}
	testing.expect_value(t, commit(&d, edits, stale, "remove_guide", "0").result, dagda.Edit_Result.Stale_Revision)
}

@(test)
shape_text_edits_preview_refuse_stale_targets_and_skip_lines :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"One", "Two"}), deck.Error.None)
	defer deck.destroy(&d)
	b: bridge.Bridge
	testing.expect_value(t, bridge.init(&b, &d), deck.Error.None)
	defer bridge.destroy(&b)
	ellipse, _ := deck.insert_shape(&d, d.order[0], {kind = .Ellipse, rect = {0, 0, 2_000_000, 1_000_000}}, {})
	line, _ := deck.insert_shape(&d, d.order[0], {kind = .Line, rect = {0, 0, 2_000_000, 1}}, {})
	_, sh, _ := deck.find_shape(&d, ellipse)
	for spec in ([6]struct{name, arg: string}{
		{"replace_text", "Label"}, {bridge.CHAR_STYLE, "0,5,bold,on"}, {bridge.PARA_ALIGN, "0,0,right"},
		{bridge.SIZE, "0,5,30"}, {"set_font_size", "28"}, {bridge.VALIGN, "top"},
	}) {
		target := dagda.Action_Target{ellipse, sh.revision}
		arg := dagda.argument_text(spec.arg)
		before := d.revision
		p, check := bridge.preview(&b, target, spec.name, arg)
		testing.expect_value(t, check.result, dagda.Edit_Result.Applied)
		dagda.preview_destroy(&p)
		testing.expect_value(t, d.revision, before)
		testing.expect(t, bridge.commit(&b, target, spec.name, arg, AGENT).changed)
		testing.expect_value(t, bridge.commit(&b, target, spec.name, arg, AGENT).result, dagda.Edit_Result.Stale_Revision)
		_, sh, _ = deck.find_shape(&d, ellipse)
	}
	testing.expect_value(t, string(sh.text.text), "Label")
	testing.expect_value(t, sh.text.body_props.valign, deck.Text_V_Align.Top)
	testing.expect_value(t, deck.shape_text_points(sh), u16(28))
	testing.expect_value(t, deck.shape_paragraph_align(sh.text.format, 0), dagda.Label_H_Align.Right)
	_, lsh, _ := deck.find_shape(&d, line)
	res := bridge.commit(&b, {line, lsh.revision}, "replace_text", dagda.argument_text("x"), AGENT)
	testing.expect_value(t, res.result, dagda.Edit_Result.Unknown_Edit)
	testing.expect_value(t, deck.undo(&d, AGENT).err, deck.Error.None)
	_, sh, _ = deck.find_shape(&d, ellipse)
	testing.expect_value(t, sh.text.body_props.valign, deck.Text_V_Align.Inherit)
}
