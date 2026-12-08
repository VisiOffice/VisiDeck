// Package six_slide_scenario is the six-slide acceptance run: a short
// project update, built through the engine. It is written without the
// test runner so the same code runs natively and as js_wasm32. run
// reports the first check that failed.
//
// It starts with the two slides of a new deck, adds four, gives every
// slide its own title and body through the edit bridge, moves the last
// slide to second place, saves, and loads the result into a fresh deck.
package six_slide_scenario

import "dagda:dagda"
import codec_scenario "../codec_scenario"
import deck "../../deck"
import bridge "../../edit_bridge"

COUNT :: 6
MAX :: max(u64)

PERSON :: deck.Actor{author = deck.Author_Id(1), origin = .Human}
AGENT :: deck.Actor{author = deck.Author_Id(1), origin = .Agent}

// The document this run must save. It was not written by the engine:
// tests/fixtures/README.md states what it holds, and the bytes were laid
// out from the layout in deck/codec.odin.
FIXTURE := #load("../fixtures/six-slides-v2.vdeck")

// A slide as the fixture holds it.
Expected :: struct {
	slide: deck.Slide_Id,
	title: dagda.Object_Id,
	text:  string,
	body:  dagda.Object_Id,
	body_text: string,
}

// The six slides in the order they are created. Slides 1 and 3 are the
// new deck's own; the other four are added.
CREATED :: [COUNT]Expected {
	{1, 2, "Project update — November", dagda.Object_Id(MAX), "Status: on track\nOwner: Zoë"},
	{3, 4, "Progress", dagda.Object_Id(MAX - 1), "Shipped: outline, save, bodies"},
	{5, 6, "Schedule", dagda.Object_Id(MAX - 2), "Bêta: 12 déc.\nLaunch: janvier"},
	{7, 8, "Budget", dagda.Object_Id(MAX - 3), "Spent €48k of €60k"},
	{9, 10, "Next steps", dagda.Object_Id(MAX - 4), "1. Review\n2. 日本語 localisation\n3. Ship"},
	{11, 12, "Risks", dagda.Object_Id(MAX - 5), "Vendor delay — 2 weeks\nMitigation: second source ✓"},
}

// Where each created slide is in the saved order: the last one, Risks,
// has moved to second place.
SAVED_ORDER :: [COUNT]int{0, 5, 1, 2, 3, 4}

// The title the added slides start with, before they are renamed.
PLACEHOLDER :: "Untitled slide"

MAX_DOCUMENT :: 2048

Outcome :: enum i32 {
	Passed,
	Init_Failed,
	Bridge_Failed,
	Slide_Not_Added,
	Ids_Not_As_Expected,
	Not_All_Advertised,
	Title_Edit_Failed,
	Body_Edit_Failed,
	Reorder_Failed,
	Reorder_Changed_A_Slide,
	Save_Failed,
	Saved_Bytes_Differ,
	Load_Failed,
	Slide_Count_Not_Preserved,
	Order_Not_Preserved,
	Ids_Not_Preserved,
	Text_Not_Preserved,
	Ids_Not_Distinct,
	History_Not_Empty_After_Load,
}

// build runs everything up to and including the save, into doc.
build :: proc(doc: []u8) -> (written: int, outcome: Outcome) {
	created := CREATED
	d: deck.Deck
	// The two starting slides get the titles they keep. The four added
	// ones start as placeholders and are renamed below.
	if deck.init(&d, {created[0].text, created[1].text}) != .None {
		return 0, .Init_Failed
	}
	defer deck.destroy(&d)
	b: bridge.Bridge
	defer bridge.destroy(&b)
	if bridge.init(&b, &d) != .None {
		return 0, .Bridge_Failed
	}
	for want, i in created[deck.SLIDE_COUNT:] {
		added, err := bridge.add_slide(&b, PLACEHOLDER, i % 2 == 0 ? PERSON : AGENT)
		if err != .None || deck.slide_count(&d) != deck.SLIDE_COUNT + i + 1 {
			return 0, .Slide_Not_Added
		}
		if added.slide != want.slide || added.object.id != want.title {
			return 0, .Ids_Not_As_Expected
		}
	}

	// A title and a body are advertised for every slide, the title first.
	advertised := bridge.advertised_edits(&b)
	if len(advertised) != 25 * COUNT {
		return 0, .Not_All_Advertised
	}
	for want, i in created {
		if advertised[2 * i].object_id != want.title || advertised[2 * i + 1].object_id != want.body {
			return 0, .Ids_Not_As_Expected
		}
	}

	// Every title and body is written through the bridge, by the ID
	// discovery gave. The first two titles are already as wanted.
	for want, i in created {
		title, _ := deck.snapshot(&d, advertised[2 * i].object_id)
		if title.slide != want.slide {
			return 0, .Ids_Not_As_Expected
		}
		if i >= deck.SLIDE_COUNT {
			res := bridge.commit(&b, deck.target_of(title), bridge.EDIT_REPLACE_TEXT, dagda.argument_text(want.text), PERSON)
			if res.result != .Applied || !res.changed {
				return 0, .Title_Edit_Failed
			}
		}
		body, _ := deck.snapshot(&d, advertised[2 * i + 1].object_id)
		if body.slide != want.slide || body.object.role != deck.ROLE_BODY || body.text != "" {
			return 0, .Ids_Not_As_Expected
		}
		res := bridge.commit(&b, deck.target_of(body), bridge.EDIT_REPLACE_TEXT, dagda.argument_text(want.body_text), AGENT)
		if res.result != .Applied || !res.changed {
			return 0, .Body_Edit_Failed
		}
	}

	// Move the last slide to second place. Nothing else about any slide
	// changes: not an ID, not a revision, not where its text is stored.
	before: [2 * COUNT]deck.Title_Snapshot
	for want, i in created {
		before[2 * i], _ = deck.snapshot(&d, want.title)
		before[2 * i + 1], _ = deck.snapshot(&d, want.body)
	}
	if deck.move_slide(&d, created[COUNT - 1].slide, 1, PERSON) != .None {
		return 0, .Reorder_Failed
	}
	for was in before {
		now, err := deck.snapshot(&d, was.object.id)
		if err != .None || now.slide != was.slide || now.revision != was.revision || raw_data(now.text) != raw_data(was.text) {
			return 0, .Reorder_Changed_A_Slide
		}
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
	expected := codec_scenario.default_v10(FIXTURE, {0, 5, 1, 2, 3, 4}, true)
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
	if count != COUNT {
		return .Slide_Count_Not_Preserved
	}
	created := CREATED
	saved_order := SAVED_ORDER
	seen: [3 * COUNT]u64
	for slide, position in order[:count] {
		want := created[saved_order[position]]
		if slide != want.slide {
			return .Order_Not_Preserved
		}
		title, title_err := deck.find_title(&fresh, slide, deck.ROLE_TITLE)
		body, body_err := deck.find_body(&fresh, slide)
		if title_err != .None || body_err != .None || title.object.id != want.title || body.object.id != want.body {
			return .Ids_Not_Preserved
		}
		if title.object.role != deck.ROLE_TITLE || body.object.role != deck.ROLE_BODY {
			return .Ids_Not_Preserved
		}
		if title.text != want.text || body.text != want.body_text {
			return .Text_Not_Preserved
		}
		seen[3 * position] = u64(slide)
		seen[3 * position + 1] = u64(title.object.id)
		seen[3 * position + 2] = u64(body.object.id)
	}
	for id, i in seen {
		for other in seen[:i] {
			if id == other || id == 0 {
				return .Ids_Not_Distinct
			}
		}
	}
	if deck.history_len(&fresh) != 0 {
		return .History_Not_Empty_After_Load
	}
	return .Passed
}
