package edit_bridge_test

import "core:fmt"
import "core:slice"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"
import plan_scenario "../plan_scenario"

// Plans (#78): an agent proposes, the person decides change by change.

@(private = "file")
Plan_Fixture :: struct {
	d:       deck.Deck,
	b:       bridge.Bridge,
	r:       bridge.Review,
	slide:   deck.Slide_Id,
	title:   dagda.Object_Id,
	picture: dagda.Object_Id,
}

@(private = "file")
plan_fixture :: proc(t: ^testing.T, f: ^Plan_Fixture) {
	testing.expect_value(t, deck.init(&f.d, {"Quarterly plan", "Backup"}), deck.Error.None)
	testing.expect_value(t, bridge.init(&f.b, &f.d), deck.Error.None)
	bridge.review_init(&f.r)
	f.b.review = &f.r
	f.slide = f.d.order[0]
	s := deck.slide_by_id(&f.d, f.slide)
	f.title = deck.title_field(s).info.id
	src := #load("../fixtures/shape-tile.png", []u8)
	pic, err := deck.insert_shape(&f.d, f.slide, {kind = .Picture, rect = {4_000_000, 2_000_000, 2_000_000, 1_000_000}}, PERSON, src)
	testing.expect_value(t, err, deck.Error.None)
	f.picture = pic
	deck.clear_history(&f.d)
}

@(private = "file")
plan_fixture_destroy :: proc(f: ^Plan_Fixture) {
	bridge.review_destroy(&f.r)
	bridge.destroy(&f.b)
	deck.destroy(&f.d)
}

@(private = "file")
saved :: proc(d: ^deck.Deck) -> []u8 {
	data, err := deck.save(d, context.temp_allocator)
	assert(err == .None)
	return data
}

@(private = "file")
rev :: proc(d: ^deck.Deck, id: dagda.Object_Id) -> dagda.Revision {
	r, _ := bridge.current_revision(d, id)
	return r
}

// The issue's plan: text, a picture, the background and a new slide.
@(private = "file")
issue_plan :: proc(f: ^Plan_Fixture) -> string {
	d := &f.d
	return fmt.tprintf(`{{"agent":"Layout helper","summary":"Tidy the opening slide",
		"changes":[{{"edits":[
			{{"object":"%d","revision":"%d","edit":"set_font_family","text":"0,14,Inter"}},
			{{"object":"%d","revision":"%d","edit":"set_character_style","text":"0,14,bold,on"}}]}}],
		"edits":[
			{{"object":"%d","revision":"%d","edit":"replace_text","text":"Plan for the quarter"}},
			{{"object":"%d","revision":"%d","edit":"set_rect","rect":{{"x":1000000,"y":2000000,"width":2000000,"height":1000000}}}},
			{{"object":"%d","revision":"%d","edit":"set_background","text":"#0B1E3A"}},
			{{"object":"%d","revision":"%d","edit":"add_slide","text":"Next steps"}}]}}`,
		f.title, rev(d, f.title), f.title, rev(d, f.title),
		f.title, rev(d, f.title),
		f.picture, rev(d, f.picture),
		f.slide, rev(d, dagda.Object_Id(f.slide)),
		f.slide, rev(d, dagda.Object_Id(f.slide)))
}

@(test)
test_plan_review_accept_two_reject_rest :: proc(t: ^testing.T) {
	f: Plan_Fixture
	plan_fixture(t, &f)
	defer plan_fixture_destroy(&f)
	d := &f.d
	original := slice.clone(saved(d), context.temp_allocator)
	revision := d.revision

	// The agent proposes through the bridge's advertised propose_plan.
	testing.expect(t, advertised_as(&f.b, dagda.Object_Id(f.slide), bridge.EDIT_PROPOSE_PLAN, .Text))
	testing.expect(t, advertised_as(&f.b, dagda.Object_Id(f.slide), bridge.EDIT_ADD_SLIDE, .Text))
	slide_target := dagda.Action_Target{dagda.Object_Id(f.slide), rev(d, dagda.Object_Id(f.slide))}
	plan_text := issue_plan(&f)
	prev, pout := bridge.preview(&f.b, slide_target, bridge.EDIT_PROPOSE_PLAN, dagda.argument_text(plan_text))
	testing.expect_value(t, pout.result, dagda.Edit_Result.Applied)
	dagda.preview_destroy(&prev)
	testing.expect_value(t, len(f.r.plans), 0)
	out := bridge.commit(&f.b, slide_target, bridge.EDIT_PROPOSE_PLAN, dagda.argument_text(plan_text), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect_value(t, len(f.r.plans), 1)

	// A pending plan changes nothing in the deck.
	testing.expect_value(t, d.revision, revision)
	testing.expect_value(t, deck.history_len(d), 0)
	testing.expect(t, slice.equal(saved(d), original))

	p := &f.r.plans[0]
	testing.expect_value(t, p.agent, "Layout helper")
	testing.expect_value(t, len(p.changes), 5)
	want := [5]string{"Title → Inter Bold", "Title → “Plan for the quarter”", "Move picture left", "Background → #0B1E3A", "New slide after 1"}
	places := [5]bridge.Change_Place{.Object, .Object, .Object, .Slide, .New_Slide}
	for c, i in p.changes {
		testing.expect_value(t, c.label, want[i])
		testing.expect_value(t, c.place, places[i])
		testing.expect_value(t, c.slide, f.slide)
		testing.expect_value(t, c.state, bridge.Change_State.Pending)
	}
	testing.expect_value(t, p.changes[2].object, f.picture)

	// Previewing a change shows it on a copy; the deck stays as it was.
	for c in p.changes {
		copy_deck, perr := bridge.preview_change(d, c)
		testing.expect_value(t, perr, bridge.Review_Error.None)
		bridge.preview_deck_destroy(copy_deck)
	}
	bg, _ := bridge.preview_change(d, p.changes[3])
	testing.expect_value(t, deck.slide_by_id(bg, f.slide).background.kind, deck.Background_Kind.Solid)
	testing.expect(t, deck.slide_by_id(bg, f.slide).layer_revision >= bridge.PREVIEW_REVISION_BASE)
	bridge.preview_deck_destroy(bg)
	testing.expect_value(t, d.revision, revision)
	testing.expect(t, slice.equal(saved(d), original))

	// An agent can never accept or reject.
	id := p.id
	testing.expect_value(t, bridge.plan_accept(&f.r, d, id, nil, AGENT).err, bridge.Review_Error.Not_Reviewer)
	testing.expect_value(t, bridge.plan_reject(&f.r, id, nil, AGENT), bridge.Review_Error.Not_Reviewer)
	testing.expect(t, slice.equal(saved(d), original))

	// Accept the picture move and the background: one undo step, the
	// reviewer's, marked as the agent's.
	acc := bridge.plan_accept(&f.r, d, id, []int{2, 3}, PERSON)
	testing.expect_value(t, acc.err, bridge.Review_Error.None)
	testing.expect_value(t, acc.applied, 2)
	testing.expect(t, acc.batch != 0)
	testing.expect_value(t, deck.undo_steps(d), 1)
	for i in 0 ..< deck.history_len(d) {
		info, _ := deck.history_at(d, i)
		testing.expect_value(t, info.batch, acc.batch)
		testing.expect_value(t, info.actor, deck.Actor{author = PERSON.author, origin = .Agent})
	}
	_, sh, _ := deck.find_shape(d, f.picture)
	testing.expect_value(t, sh.rect.x, i32(1_000_000))
	testing.expect_value(t, deck.slide_by_id(d, f.slide).background.kind, deck.Background_Kind.Solid)
	testing.expect_value(t, string(deck.title_field(deck.slide_by_id(d, f.slide)).text), "Quarterly plan")
	testing.expect_value(t, deck.slide_count(d), 2)
	accepted := slice.clone(saved(d), context.temp_allocator)

	// Reject the rest; the plan is done and goes.
	p = bridge.plan_by_id(&f.r, id)
	testing.expect_value(t, p.changes[2].state, bridge.Change_State.Accepted)
	testing.expect_value(t, bridge.plan_reject(&f.r, id, nil, PERSON), bridge.Review_Error.None)
	testing.expect(t, bridge.plan_by_id(&f.r, id) == nil)
	testing.expect(t, slice.equal(saved(d), accepted))

	// One undo restores the deck byte for byte; redo brings both back.
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.history_len(d), 0)
	testing.expect(t, slice.equal(saved(d), original))
	testing.expect_value(t, deck.redo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.undo_steps(d), 1)
	testing.expect(t, slice.equal(saved(d), accepted))
}

@(test)
test_plan_accept_all_text_and_new_slide_undoes_exactly :: proc(t: ^testing.T) {
	f: Plan_Fixture
	plan_fixture(t, &f)
	defer plan_fixture_destroy(&f)
	d := &f.d
	original := slice.clone(saved(d), context.temp_allocator)
	id, out := bridge.plan_propose_json(&f.r, d, issue_plan(&f), AGENT)
	testing.expect_value(t, out.err, bridge.Review_Error.None)
	// Accept everything: the font, the two title changes go together.
	acc := bridge.plan_accept(&f.r, d, id, nil, PERSON)
	testing.expect_value(t, acc.err, bridge.Review_Error.None)
	testing.expect_value(t, acc.applied, 5)
	testing.expect(t, bridge.plan_by_id(&f.r, id) == nil)
	testing.expect_value(t, deck.slide_count(d), 3)
	s := deck.slide_by_id(d, f.slide)
	testing.expect_value(t, string(deck.title_field(s).text), "Plan for the quarter")
	order, _ := deck.slide_order(d)
	testing.expect_value(t, string(deck.title_field(deck.slide_by_id(d, order[1])).text), "Next steps")
	testing.expect_value(t, deck.undo_steps(d), 1)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.slide_count(d), 2)
	testing.expect(t, slice.equal(saved(d), original))
	testing.expect_value(t, deck.redo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.slide_count(d), 3)
}

@(test)
test_plan_stale_changes :: proc(t: ^testing.T) {
	f: Plan_Fixture
	plan_fixture(t, &f)
	defer plan_fixture_destroy(&f)
	d := &f.d
	id, out := bridge.plan_propose_json(&f.r, d, issue_plan(&f), AGENT)
	testing.expect_value(t, out.err, bridge.Review_Error.None)

	// The person retitles the slide after the plan arrived: both title
	// changes are stale; the background and the new slide still fit, and so
	// does the picture.
	snap, _ := deck.find_title(d, f.slide, deck.ROLE_TITLE)
	testing.expect_value(t, deck.commit(d, deck.target_of(snap), "Our plan", PERSON).err, deck.Error.None)
	testing.expect(t, bridge.plan_refresh(&f.r, d))
	p := bridge.plan_by_id(&f.r, id)
	states := [5]bridge.Change_State{.Stale, .Stale, .Pending, .Pending, .Pending}
	for c, i in p.changes { testing.expect_value(t, c.state, states[i]) }

	// A stale change is never applied, and asking for it changes nothing.
	steps := deck.undo_steps(d)
	acc := bridge.plan_accept(&f.r, d, id, []int{0, 2}, PERSON)
	testing.expect_value(t, acc.err, bridge.Review_Error.Stale)
	testing.expect_value(t, acc.change, 0)
	testing.expect_value(t, deck.undo_steps(d), steps)

	// Moving the picture since makes its chip stale too.
	_, sh, _ := deck.find_shape(d, f.picture)
	testing.expect_value(t, deck.set_box_rect(d, {f.picture, sh.revision}, {4_000_000, 3_000_000, 2_000_000, 1_000_000}, PERSON).err, deck.Error.None)
	bridge.plan_refresh(&f.r, d)
	testing.expect_value(t, p.changes[2].state, bridge.Change_State.Stale)

	// Accept All takes what still fits and leaves the stale for the person.
	acc = bridge.plan_accept(&f.r, d, id, nil, PERSON)
	testing.expect_value(t, acc.err, bridge.Review_Error.None)
	testing.expect_value(t, acc.applied, 2)
	testing.expect_value(t, string(deck.title_field(deck.slide_by_id(d, f.slide)).text), "Our plan")
	testing.expect_value(t, deck.slide_count(d), 3)
	p = bridge.plan_by_id(&f.r, id)
	testing.expect(t, p != nil)
	testing.expect_value(t, bridge.pending_changes(&f.r), 3)
	testing.expect_value(t, bridge.plan_accept(&f.r, d, id, []int{1}, PERSON).err, bridge.Review_Error.Stale)
	testing.expect_value(t, bridge.plan_reject(&f.r, id, nil, PERSON), bridge.Review_Error.None)
	testing.expect_value(t, len(f.r.plans), 0)

	// Deleting the picture stales a later plan's move.
	id2, _ := bridge.plan_propose_json(&f.r, d, fmt.tprintf(`{{"edits":[{{"object":"%d","revision":"%d","edit":"set_rect","rect":{{"x":0,"y":0,"width":2000000,"height":1000000}}}}]}}`, f.picture, rev(d, f.picture)), AGENT)
	testing.expect(t, id2 != 0)
	testing.expect(t, bridge.commit(&f.b, {f.picture, rev(d, f.picture)}, "delete_shape", dagda.argument_none(), PERSON).changed)
	bridge.plan_refresh(&f.r, d)
	testing.expect_value(t, bridge.plan_by_id(&f.r, id2).changes[0].state, bridge.Change_State.Stale)
	_, perr := bridge.preview_change(d, bridge.plan_by_id(&f.r, id2).changes[0])
	testing.expect_value(t, perr, bridge.Review_Error.Stale)
}

@(test)
test_plan_background_fits_until_background_changes :: proc(t: ^testing.T) {
	f: Plan_Fixture
	plan_fixture(t, &f)
	defer plan_fixture_destroy(&f)
	d := &f.d
	slide := dagda.Object_Id(f.slide)
	id, _ := bridge.plan_propose_json(&f.r, d, fmt.tprintf(`{{"edits":[{{"object":"%d","revision":"%d","edit":"set_background","text":"scheme accent2"}}]}}`, slide, rev(d, slide)), AGENT)
	// A new text box changes the slide's layers, not its background.
	_, err := deck.insert_text_box(d, f.slide, {100, 100, 1_000_000, 500_000}, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	bridge.plan_refresh(&f.r, d)
	testing.expect_value(t, bridge.plan_by_id(&f.r, id).changes[0].state, bridge.Change_State.Pending)
	testing.expect_value(t, bridge.plan_by_id(&f.r, id).changes[0].label, "Background → accent2")
	testing.expect_value(t, deck.set_slide_background(d, f.slide, deck.solid_background(deck.color_from_rgba({9, 9, 9, 255})), PERSON).err, deck.Error.None)
	bridge.plan_refresh(&f.r, d)
	testing.expect_value(t, bridge.plan_by_id(&f.r, id).changes[0].state, bridge.Change_State.Stale)
}

@(test)
test_plan_refused_plans :: proc(t: ^testing.T) {
	f: Plan_Fixture
	plan_fixture(t, &f)
	defer plan_fixture_destroy(&f)
	d := &f.d
	bad := [?]string{
		``, `[]`, `{}`, `{"edits":[]}`, `{"changes":[{"edits":[]}]}`,
		`{"edits":[{"object":"x","revision":"1","edit":"set_rect"}]}`,
		`{"edits":[{"revision":"1","edit":"set_rect"}]}`,
	}
	for text in bad {
		_, out := bridge.plan_propose_json(&f.r, d, text, AGENT)
		testing.expectf(t, out.err == .Invalid_Plan, "%q: %v", text, out.err)
	}
	// An unadvertised edit, a stale target and a bad argument say which edit.
	cases := [?]struct{text: string, result: dagda.Edit_Result}{
		{fmt.tprintf(`{{"edits":[{{"object":"%d","revision":"%d","edit":"set_fill","text":"#112233ff"}}]}}`, f.picture, rev(d, f.picture)), .Unknown_Edit},
		{fmt.tprintf(`{{"edits":[{{"object":"%d","revision":"%d","edit":"replace_text","text":"x"}}]}}`, f.title, rev(d, f.title) + 7), .Stale_Revision},
		{fmt.tprintf(`{{"edits":[{{"object":"%d","revision":"%d","edit":"replace_text"}}]}}`, f.title, rev(d, f.title)), .Wrong_Argument},
		{fmt.tprintf(`{{"edits":[{{"object":"%d","revision":"%d","edit":"set_background","text":"plaid"}}]}}`, f.slide, rev(d, dagda.Object_Id(f.slide))), .Not_Handled},
	}
	for c in cases {
		_, out := bridge.plan_propose_json(&f.r, d, c.text, AGENT)
		testing.expect_value(t, out.err, bridge.Review_Error.Refused_Edit)
		testing.expect_value(t, out.result, c.result)
	}
	testing.expect_value(t, len(f.r.plans), 0)
	// Through the bridge, a bad plan is not handled and keeps nothing.
	slide_target := dagda.Action_Target{dagda.Object_Id(f.slide), rev(d, dagda.Object_Id(f.slide))}
	out := bridge.commit(&f.b, slide_target, bridge.EDIT_PROPOSE_PLAN, dagda.argument_text(`{"edits":[]}`), AGENT)
	testing.expect(t, out.result != .Applied)
	testing.expect_value(t, len(f.r.plans), 0)
	// Without a review a bridge refuses plans.
	f.b.review = nil
	out = bridge.commit(&f.b, slide_target, bridge.EDIT_PROPOSE_PLAN, dagda.argument_text(issue_plan(&f)), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Not_Handled)
}

// settings.review.agents = propose: an agent's direct edit waits for the
// person; the person's own edits land as before. Only a person sets it.
@(test)
test_plan_propose_mode :: proc(t: ^testing.T) {
	f: Plan_Fixture
	plan_fixture(t, &f)
	defer plan_fixture_destroy(&f)
	d := &f.d
	testing.expect_value(t, bridge.set_agent_mode(&f.r, .Propose, AGENT), bridge.Review_Error.Not_Reviewer)
	testing.expect_value(t, f.r.agents, bridge.Review_Mode.Edit)
	testing.expect_value(t, bridge.set_agent_mode(&f.r, .Propose, PERSON), bridge.Review_Error.None)
	original := slice.clone(saved(d), context.temp_allocator)
	target := dagda.Action_Target{f.title, rev(d, f.title)}
	out := bridge.commit(&f.b, target, bridge.EDIT_REPLACE_TEXT, dagda.argument_text("Agent's title"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect(t, !out.changed)
	out = bridge.commit(&f.b, {f.picture, rev(d, f.picture)}, bridge.EDIT_SET_RECT, dagda.argument_rect({0, 0, 2_000_000, 1_000_000}), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Applied)
	testing.expect(t, slice.equal(saved(d), original))
	testing.expect_value(t, len(f.r.plans), 1)
	testing.expect_value(t, len(f.r.plans[0].changes), 2)
	testing.expect_value(t, f.r.plans[0].changes[1].label, "Move picture left")
	// A refused edit is still refused.
	out = bridge.commit(&f.b, {f.title, rev(d, f.title) + 3}, bridge.EDIT_REPLACE_TEXT, dagda.argument_text("x"), AGENT)
	testing.expect_value(t, out.result, dagda.Edit_Result.Stale_Revision)
	// The person edits directly.
	out = bridge.commit(&f.b, target, bridge.EDIT_REPLACE_TEXT, dagda.argument_text("Person's title"), PERSON)
	testing.expect(t, out.changed)
	acc := bridge.plan_accept(&f.r, d, f.r.plans[0].id, nil, PERSON)
	testing.expect_value(t, acc.applied, 1) // the title change went stale
	testing.expect_value(t, bridge.set_agent_mode(&f.r, .Edit, PERSON), bridge.Review_Error.None)
	out = bridge.commit(&f.b, {f.title, rev(d, f.title)}, bridge.EDIT_REPLACE_TEXT, dagda.argument_text("Agent's title"), AGENT)
	testing.expect(t, out.changed)
}

// A batch is atomic: when someone else has changed one of its objects since,
// undo refuses and leaves everything as it was.
@(test)
test_plan_batch_undo_conflict_is_atomic :: proc(t: ^testing.T) {
	f: Plan_Fixture
	plan_fixture(t, &f)
	defer plan_fixture_destroy(&f)
	d := &f.d
	id, _ := bridge.plan_propose_json(&f.r, d, issue_plan(&f), AGENT)
	acc := bridge.plan_accept(&f.r, d, id, []int{1, 2}, PERSON)
	testing.expect_value(t, acc.err, bridge.Review_Error.None)
	after := slice.clone(saved(d), context.temp_allocator)
	// Another author moves the picture.
	OTHER :: deck.Actor{author = 77, origin = .Human}
	_, sh, _ := deck.find_shape(d, f.picture)
	testing.expect_value(t, deck.set_box_rect(d, {f.picture, sh.revision}, {0, 0, 2_000_000, 1_000_000}, OTHER).err, deck.Error.None)
	moved := slice.clone(saved(d), context.temp_allocator)
	testing.expect(t, !slice.equal(moved, after))
	res := deck.undo(d, PERSON)
	testing.expect_value(t, res.err, deck.Error.Undo_Conflict)
	testing.expect(t, slice.equal(saved(d), moved))
	testing.expect_value(t, deck.redo_depth(d, PERSON.author), 0)
	// Once the other author undoes their move, the batch undoes whole.
	testing.expect_value(t, deck.undo(d, OTHER).err, deck.Error.None)
	testing.expect(t, slice.equal(saved(d), after))
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, string(deck.title_field(deck.slide_by_id(d, f.slide)).text), "Quarterly plan")
}

// The portable acceptance, which also runs as js_wasm32.
@(test)
test_plan_review_scenario :: proc(t: ^testing.T) {
	testing.expect_value(t, plan_scenario.run(), plan_scenario.Outcome.Passed)
}

// Accepting two chips one by one and rejecting the rest is one undo step,
// as accepting both at once is; anything in between starts a new step.
@(test)
test_plan_accepts_one_by_one_share_a_step :: proc(t: ^testing.T) {
	f: Plan_Fixture
	plan_fixture(t, &f)
	defer plan_fixture_destroy(&f)
	d := &f.d
	original := slice.clone(saved(d), context.temp_allocator)
	id, _ := bridge.plan_propose_json(&f.r, d, issue_plan(&f), AGENT)
	testing.expect_value(t, bridge.plan_accept(&f.r, d, id, []int{2}, PERSON).err, bridge.Review_Error.None)
	testing.expect_value(t, bridge.plan_accept(&f.r, d, id, []int{3}, PERSON).err, bridge.Review_Error.None)
	testing.expect_value(t, bridge.plan_reject(&f.r, id, nil, PERSON), bridge.Review_Error.None)
	testing.expect_value(t, deck.undo_steps(d), 1)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect(t, slice.equal(saved(d), original))

	// The person's own edit between two accepts keeps them apart.
	id, _ = bridge.plan_propose_json(&f.r, d, issue_plan(&f), AGENT)
	testing.expect_value(t, bridge.plan_accept(&f.r, d, id, []int{2}, PERSON).err, bridge.Review_Error.None)
	_, err := deck.insert_text_box(d, f.slide, {100, 100, 1_000_000, 500_000}, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, bridge.plan_accept(&f.r, d, id, []int{3}, PERSON).err, bridge.Review_Error.None)
	testing.expect_value(t, deck.undo_steps(d), 3)
}
