// Package body_scenario is the slide body acceptance run, written
// without the test runner so the same code runs natively and as
// js_wasm32. run reports the first check that failed.
//
// It opens a version 1 document, which has titles only, writes two
// lines into one slide's body, renames that slide's title separately,
// moves the slide to the front, saves, and loads the result into a
// fresh deck.
package body_scenario

import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"
import codec_scenario "../codec_scenario"

// Two lines, with accents, an em dash, a check mark and kanji.
BODY :: "Première ligne — café ✓\nSecond line: 日本語"
TITLE :: "Results, renamed"

PERSON :: deck.Actor{author = deck.Author_Id(1), origin = .Human}
AGENT :: deck.Actor{author = deck.Author_Id(1), origin = .Agent}

// The document this run must save. It was not written by the engine:
// tests/fixtures/README.md states what it holds, and the bytes were laid
// out by hand from the layout in deck/codec.odin.
FIXTURE := #load("../fixtures/two-slides-body-v2.vdeck")

// What the fixture holds, in presentation order.
EXPECTED_SLIDES :: [deck.SLIDE_COUNT]deck.Slide_Id{1, 3}
EXPECTED_TITLES :: [deck.SLIDE_COUNT]dagda.Object_Id{2, 4}
EXPECTED_BODIES :: [deck.SLIDE_COUNT]dagda.Object_Id{dagda.Object_Id(max(u64) - 1), dagda.Object_Id(max(u64))}
EXPECTED_TITLE_TEXTS :: [deck.SLIDE_COUNT]string{TITLE, codec_scenario.EDITED}
EXPECTED_BODY_TEXTS :: [deck.SLIDE_COUNT]string{BODY, ""}

MAX_DOCUMENT :: 2048

Outcome :: enum i32 {
	Passed,
	Open_Failed,
	Title_Only_Document_Changed,
	Body_Not_Discovered,
	Body_Not_Advertised,
	Body_Edit_Failed,
	Body_Edit_Touched_Title,
	Title_Edit_Failed,
	Title_Edit_Touched_Body,
	Stale_Body_Target_Accepted,
	Undo_Failed,
	Reorder_Failed,
	Reorder_Changed_Body,
	Save_Failed,
	Saved_Bytes_Differ,
	Load_Failed,
	Order_Not_Preserved,
	Ids_Not_Preserved,
	Text_Not_Preserved,
	History_Not_Empty_After_Load,
}

// build runs everything up to and including the save, into doc.
build :: proc(doc: []u8) -> (written: int, outcome: Outcome) {
	// The title-only document: slide 3 with title 4, then slide 1 with
	// title 2.
	d: deck.Deck
	older := codec_scenario.GOLDEN_V1
	if deck.load(&d, older[:]) != .None {
		return 0, .Open_Failed
	}
	defer deck.destroy(&d)
	order, count := deck.slide_order(&d)
	if count != 2 || order[0] != 3 || order[1] != 1 {
		return 0, .Title_Only_Document_Changed
	}
	title, _ := deck.find_title(&d, 1, deck.ROLE_TITLE)
	other_title, _ := deck.find_title(&d, 3, deck.ROLE_TITLE)
	if title.object.id != 2 || title.text != codec_scenario.FIRST || other_title.object.id != 4 || other_title.text != codec_scenario.EDITED {
		return 0, .Title_Only_Document_Changed
	}

	// Discover the body of slide 1, by slide and role and through the
	// bridge's advertised edits.
	body, body_err := deck.find_body(&d, 1)
	if body_err != .None || body.slide != 1 || body.object.role != deck.ROLE_BODY || body.text != "" {
		return 0, .Body_Not_Discovered
	}
	if body.object.id == title.object.id || body.object.id == other_title.object.id || u64(body.object.id) == 1 || u64(body.object.id) == 3 {
		return 0, .Body_Not_Discovered
	}
	b: bridge.Bridge
	defer bridge.destroy(&b)
	if bridge.init(&b, &d) != .None {
		return 0, .Body_Not_Advertised
	}
	// Slide 3's title and body, then slide 1's.
	advertised := bridge.advertised_edits(&b)
	if len(advertised) != 50 || advertised[2].object_id != title.object.id || advertised[3].object_id != body.object.id {
		return 0, .Body_Not_Advertised
	}
	if advertised[3].edit != bridge.EDIT_REPLACE_TEXT || advertised[3].argument != .Text {
		return 0, .Body_Not_Advertised
	}

	// Write the body through the bridge. The title's revision and text
	// stay as they were, and a target for the title is still good.
	title_target := deck.target_of(title)
	stale_body_target := deck.target_of(body)
	wrote := bridge.commit(&b, deck.target_of(body), bridge.EDIT_REPLACE_TEXT, dagda.argument_text(BODY), AGENT)
	if wrote.result != .Applied || !wrote.changed {
		return 0, .Body_Edit_Failed
	}
	body_now, _ := deck.find_body(&d, 1)
	if body_now.text != BODY || body_now.revision != wrote.current_revision || body_now.revision == body.revision || body_now.object.id != body.object.id {
		return 0, .Body_Edit_Failed
	}
	title_now, _ := deck.snapshot(&d, title.object.id)
	if title_now.revision != title.revision || title_now.text != codec_scenario.FIRST {
		return 0, .Body_Edit_Touched_Title
	}
	// The body's own earlier target is stale now, for the body only.
	if res := deck.commit(&d, stale_body_target, "late", PERSON); res.err != .Stale_Revision || res.revision != body_now.revision {
		return 0, .Stale_Body_Target_Accepted
	}

	// Rename the title with the target from before the body edit.
	renamed := deck.commit(&d, title_target, "Scratch title", PERSON)
	if renamed.err != .None || !renamed.changed {
		return 0, .Title_Edit_Failed
	}
	body_after, _ := deck.find_body(&d, 1)
	if body_after.revision != body_now.revision || body_after.text != BODY {
		return 0, .Title_Edit_Touched_Body
	}
	// Undo is per author and per field: the person's rename comes off
	// and the agent's body stays. Then the rename that is kept.
	undone := deck.undo(&d, PERSON)
	if undone.err != .None || undone.object != title.object.id {
		return 0, .Undo_Failed
	}
	if kept, _ := deck.find_body(&d, 1); kept.text != BODY || kept.revision != body_now.revision {
		return 0, .Undo_Failed
	}
	current, _ := deck.snapshot(&d, title.object.id)
	if res := deck.commit(&d, deck.target_of(current), TITLE, PERSON); res.err != .None || !res.changed {
		return 0, .Title_Edit_Failed
	}

	// Move the slide to the front. Its body goes with it, unchanged.
	if deck.move_slide(&d, 1, 0, PERSON) != .None {
		return 0, .Reorder_Failed
	}
	moved, moved_err := deck.snapshot(&d, body.object.id)
	if moved_err != .None || moved.slide != 1 || moved.revision != body_now.revision || moved.text != BODY || raw_data(moved.text) != raw_data(body_now.text) {
		return 0, .Reorder_Changed_Body
	}

	n, save_err := deck.save_into(&d, doc)
	if save_err != .None {
		return 0, .Save_Failed
	}
	return n, .Passed
}

run :: proc() -> Outcome {
	doc: [MAX_DOCUMENT]u8
	n, built := build(doc[:])
	if built != .Passed {
		return built
	}
	expected := codec_scenario.default_v10(FIXTURE, {1, 0})
	defer delete(expected)
	if string(doc[:n]) != string(expected) {
		return .Saved_Bytes_Differ
	}
	if outcome := holds_expected(doc[:n]); outcome != .Passed {
		return outcome
	}
	return holds_expected(FIXTURE)
}

// holds_expected loads a document into a fresh deck and checks it
// against what the fixture is stated to hold.
holds_expected :: proc(document: []u8) -> Outcome {
	fresh: deck.Deck
	if deck.load(&fresh, document) != .None {
		return .Load_Failed
	}
	defer deck.destroy(&fresh)
	order, count := deck.slide_order(&fresh)
	slides := EXPECTED_SLIDES
	if count != len(slides) || order[0] != slides[0] || order[1] != slides[1] {
		return .Order_Not_Preserved
	}
	titles := EXPECTED_TITLES
	bodies := EXPECTED_BODIES
	title_texts := EXPECTED_TITLE_TEXTS
	body_texts := EXPECTED_BODY_TEXTS
	for slide, i in slides {
		title, title_err := deck.find_title(&fresh, slide, deck.ROLE_TITLE)
		body, body_err := deck.find_body(&fresh, slide)
		if title_err != .None || body_err != .None || title.object.id != titles[i] || body.object.id != bodies[i] {
			return .Ids_Not_Preserved
		}
		if title.object.role != deck.ROLE_TITLE || body.object.role != deck.ROLE_BODY {
			return .Ids_Not_Preserved
		}
		if title.text != title_texts[i] || body.text != body_texts[i] {
			return .Text_Not_Preserved
		}
	}
	if deck.history_len(&fresh) != 0 {
		return .History_Not_Empty_After_Load
	}
	return .Passed
}
