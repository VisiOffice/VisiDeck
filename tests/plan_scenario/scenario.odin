// Package plan_scenario is the agent plan review acceptance (#78), written
// without the test runner so the same code runs natively and as js_wasm32.
// run reports the first check that failed.
//
// An agent proposes a plan touching a title's text, the background and a
// new slide through the bridge's propose_plan edit. The pending plan leaves
// the saved deck alone; a preview shows a change on a copy; the person
// accepts two changes and rejects the rest in one undo step, and that undo
// gives back the original bytes.
package plan_scenario

import "core:fmt"
import "core:slice"
import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"

PERSON :: deck.Actor{author = deck.Author_Id(1), origin = .Human}
AGENT :: deck.Actor{author = deck.Author_Id(1), origin = .Agent}

Outcome :: enum i32 {
	Passed,
	Setup_Failed,
	Not_Advertised,
	Plan_Refused,
	Plan_Changed_Deck,
	Wrong_Labels,
	Preview_Failed,
	Agent_Accepted,
	Accept_Failed,
	Not_One_Step,
	Reject_Failed,
	Undo_Not_Exact,
	Not_Stale,
}

run :: proc() -> Outcome {
	d := new(deck.Deck)
	defer free(d)
	if deck.init(d, {"Quarterly plan", "Backup"}) != .None { return .Setup_Failed }
	defer deck.destroy(d)
	b := new(bridge.Bridge)
	defer free(b)
	if bridge.init(b, d) != .None { return .Setup_Failed }
	defer bridge.destroy(b)
	r: bridge.Review
	bridge.review_init(&r)
	defer bridge.review_destroy(&r)
	b.review = &r

	s := deck.slide_by_id(d, d.order[0])
	slide := dagda.Object_Id(s.id)
	title := deck.title_field(s)
	found := false
	for e in bridge.advertised_edits(b) {
		if e.object_id == slide && e.edit == bridge.EDIT_PROPOSE_PLAN { found = true }
	}
	if !found { return .Not_Advertised }

	original, err := deck.save(d)
	if err != .None { return .Setup_Failed }
	defer delete(original)
	text := fmt.aprintf(`{{"agent":"Test agent","edits":[
		{{"object":"%d","revision":"%d","edit":"replace_text","text":"Plan for the quarter"}},
		{{"object":"%d","revision":"%d","edit":"set_background","text":"#0B1E3A"}},
		{{"object":"%d","revision":"%d","edit":"add_slide","text":"Next steps"}}]}}`,
		title.info.id, title.revision, slide, s.layer_revision, slide, s.layer_revision)
	defer delete(text)
	out := bridge.commit(b, {slide, s.layer_revision}, bridge.EDIT_PROPOSE_PLAN, dagda.argument_text(text), AGENT)
	if out.result != .Applied || len(r.plans) != 1 { return .Plan_Refused }
	if !same_bytes(d, original) || deck.history_len(d) != 0 { return .Plan_Changed_Deck }

	p := &r.plans[0]
	want := [3]string{"Title → “Plan for the quarter”", "Background → #0B1E3A", "New slide after 1"}
	if len(p.changes) != 3 { return .Wrong_Labels }
	for c, i in p.changes { if c.label != want[i] { return .Wrong_Labels } }

	preview, perr := bridge.preview_change(d, p.changes[1])
	if perr != .None || deck.slide_by_id(preview, s.id).background.kind != .Solid { return .Preview_Failed }
	bridge.preview_deck_destroy(preview)
	if !same_bytes(d, original) { return .Preview_Failed }

	id := p.id
	if bridge.plan_accept(&r, d, id, nil, AGENT).err != .Not_Reviewer { return .Agent_Accepted }
	acc := bridge.plan_accept(&r, d, id, []int{0, 2}, PERSON)
	if acc.err != .None || acc.applied != 2 { return .Accept_Failed }
	if deck.undo_steps(d) != 1 || deck.slide_count(d) != 3 { return .Not_One_Step }
	if bridge.plan_reject(&r, id, nil, PERSON) != .None || len(r.plans) != 0 { return .Reject_Failed }
	if deck.undo(d, PERSON).err != .None || !same_bytes(d, original) { return .Undo_Not_Exact }

	// A plan made before the person edits the title goes stale.
	title = deck.title_field(deck.slide_by_id(d, s.id))
	again := fmt.aprintf(`{{"edits":[{{"object":"%d","revision":"%d","edit":"replace_text","text":"Later"}}]}}`, title.info.id, title.revision)
	defer delete(again)
	if _, o := bridge.plan_propose_json(&r, d, again, AGENT); o.err != .None { return .Plan_Refused }
	snap, _ := deck.find_title(d, s.id, deck.ROLE_TITLE)
	if deck.commit(d, deck.target_of(snap), "Edited by the person", PERSON).err != .None { return .Setup_Failed }
	bridge.plan_refresh(&r, d)
	if r.plans[0].changes[0].state != .Stale { return .Not_Stale }
	return .Passed
}

same_bytes :: proc(d: ^deck.Deck, want: []u8) -> bool {
	now, err := deck.save(d)
	if err != .None { return false }
	defer delete(now)
	return slice.equal(now, want)
}
