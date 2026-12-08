// Package add_slide_scenario is the Add Slide acceptance run, written
// without the test runner so the same code runs natively and as
// js_wasm32. run reports the first check that failed.
//
// It opens an existing two-slide document, appends two slides, renames
// the third by the ID discovery gives for it, moves it to the front,
// saves, and loads the result into a fresh deck.
package add_slide_scenario

import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"
import codec_scenario "../codec_scenario"

THIRD_ADDED :: "Third slide"
THIRD_RENAMED :: "Troisième — café"
FOURTH_ADDED :: "Fourth slide"
// Committed to an original title after both adds, with a target taken
// before them.
PENDING_RENAME :: "Renamed with a target from before the adds"

PERSON :: deck.Actor{author = deck.Author_Id(1), origin = .Human}
AGENT :: deck.Actor{author = deck.Author_Id(1), origin = .Agent}

// The document this run saves, produced natively by
// tests/add_slide_fixture. The same bytes must come out on every target.
FIXTURE := #load("../fixtures/four-slides-v2.vdeck")

// The same deck as it was saved before slides had bodies, in format
// version 1. It is never rewritten. It must open to the same slides,
// titles and order, with an empty body on each slide.
FIXTURE_V1 := #load("../fixtures/four-slides-v1.vdeck")

// What the fixture holds, in presentation order. Slides 3 and 1, with
// titles 4 and 2, are the two-slide document's own. Slides 5 and 7 were
// appended, and slide 5 was then moved to the front.
EXPECTED_COUNT :: 4
EXPECTED_SLIDES :: [EXPECTED_COUNT]deck.Slide_Id{5, 3, 1, 7}
EXPECTED_TITLES :: [EXPECTED_COUNT]dagda.Object_Id{6, 4, 2, 8}
EXPECTED_TEXTS :: [EXPECTED_COUNT]string{THIRD_RENAMED, PENDING_RENAME, codec_scenario.FIRST, FOURTH_ADDED}

MAX_DOCUMENT :: 2048

Outcome :: enum i32 {
	Passed,
	Open_Failed,
	Bridge_Failed,
	Third_Not_Added,
	Fourth_Not_Added,
	Existing_Slides_Changed,
	New_Title_Not_Discovered,
	Rename_By_Discovered_Id_Failed,
	Pending_Target_Did_Not_Survive,
	Reorder_Failed,
	Save_Failed,
	Saved_Bytes_Differ,
	Version_1_Not_Opened,
	Body_Not_Empty,
	Body_Id_In_Use,
	Load_Failed,
	Slide_Count_Not_Preserved,
	Order_Not_Preserved,
	Title_Ids_Not_Preserved,
	Text_Not_Preserved,
	History_Not_Empty_After_Load,
}

// build runs everything up to and including the save, into doc.
build :: proc(doc: []u8) -> (written: int, outcome: Outcome) {
	// Open the existing two-slide file: slide 3 with title 4, then
	// slide 1 with title 2.
	d: deck.Deck
	golden := codec_scenario.GOLDEN
	if deck.load(&d, golden[:]) != .None {
		return 0, .Open_Failed
	}
	defer deck.destroy(&d)
	b: bridge.Bridge
	defer bridge.destroy(&b)
	if bridge.init(&b, &d) != .None || len(bridge.advertised_edits(&b)) != 50 {
		return 0, .Bridge_Failed
	}
	// A rename someone has in mind for an original title, not yet sent.
	before, _ := deck.snapshot(&d, 4)
	pending := deck.target_of(before)
	untouched, _ := deck.snapshot(&d, 2)

	// Append two slides: one through the bridge, one straight to the
	// deck, which the same bridge must notice on its own.
	third, third_err := bridge.add_slide(&b, THIRD_ADDED, PERSON)
	if third_err != .None || third.slide != 5 || third.object.id != 6 || third.text != THIRD_ADDED || deck.slide_count(&d) != 3 {
		return 0, .Third_Not_Added
	}
	fourth, fourth_err := deck.add_slide(&d, FOURTH_ADDED, AGENT)
	if fourth_err != .None || fourth.slide != 7 || fourth.object.id != 8 || deck.slide_count(&d) != 4 {
		return 0, .Fourth_Not_Added
	}
	order, count := deck.slide_order(&d)
	if count != 4 || order[0] != 3 || order[1] != 1 || order[2] != 5 || order[3] != 7 {
		return 0, .Existing_Slides_Changed
	}
	for was in ([2]deck.Title_Snapshot{before, untouched}) {
		now, err := deck.snapshot(&d, was.object.id)
		if err != .None || now.slide != was.slide || now.revision != was.revision || now.text != was.text || raw_data(now.text) != raw_data(was.text) {
			return 0, .Existing_Slides_Changed
		}
	}
	if deck.history_len(&d) != 2 {
		return 0, .Existing_Slides_Changed
	}

	// Discover the third title through the same bridge and rename it by
	// the ID discovery gives.
	advertised := bridge.advertised_edits(&b)
	// A title and a body are advertised for each slide, the title first.
	if len(advertised) != 100 || advertised[4].object_id != third.object.id || advertised[6].object_id != fourth.object.id {
		return 0, .New_Title_Not_Discovered
	}
	discovered, find_err := deck.snapshot(&d, advertised[4].object_id)
	if find_err != .None || discovered.slide != third.slide {
		return 0, .New_Title_Not_Discovered
	}
	renamed := bridge.commit(&b, deck.target_of(discovered), bridge.EDIT_REPLACE_TEXT, dagda.argument_text(THIRD_RENAMED), PERSON)
	if renamed.result != .Applied || !renamed.changed {
		return 0, .Rename_By_Discovered_Id_Failed
	}

	// Reorder it to the front.
	if deck.move_slide(&d, third.slide, 0, PERSON) != .None {
		return 0, .Reorder_Failed
	}

	// The target from before the adds, the rename and the move still lands.
	if res := deck.commit(&d, pending, PENDING_RENAME, PERSON); res.err != .None || !res.changed {
		return 0, .Pending_Target_Did_Not_Survive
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
	expected := codec_scenario.default_v10(FIXTURE, {2, 0, 1, 3})
	defer delete(expected)
	if string(doc[:n]) != string(expected) {
		return .Saved_Bytes_Differ
	}

	// What was just saved, and the version 1 fixture, hold the same deck.
	if outcome := holds_expected(doc[:n]); outcome != .Passed {
		return outcome
	}
	if outcome := holds_expected(FIXTURE); outcome != .Passed {
		return outcome
	}
	if outcome := holds_expected(FIXTURE_V1); outcome != .Passed {
		return outcome == .Load_Failed ? .Version_1_Not_Opened : outcome
	}
	return .Passed
}

// holds_expected loads a document into a fresh deck and checks all four
// slides: order, IDs, titles, and an empty body on each whose ID nothing
// else in the deck has.
holds_expected :: proc(document: []u8) -> Outcome {
	fresh: deck.Deck
	if deck.load(&fresh, document) != .None {
		return .Load_Failed
	}
	defer deck.destroy(&fresh)
	all, count := deck.slide_order(&fresh)
	if count != EXPECTED_COUNT {
		return .Slide_Count_Not_Preserved
	}
	order := all[:count]
	expected := EXPECTED_SLIDES
	for slide, i in order {
		if slide != expected[i] {
			return .Order_Not_Preserved
		}
	}
	titles := EXPECTED_TITLES
	texts := EXPECTED_TEXTS
	for slide, i in order {
		title, err := deck.find_title(&fresh, slide, deck.ROLE_TITLE)
		if err != .None || title.object.id != titles[i] {
			return .Title_Ids_Not_Preserved
		}
		if title.text != texts[i] {
			return .Text_Not_Preserved
		}
		body, body_err := deck.find_body(&fresh, slide)
		if body_err != .None || body.text != "" || body.object.role != deck.ROLE_BODY {
			return .Body_Not_Empty
		}
		for other, j in order {
			other_body, _ := deck.find_body(&fresh, other)
			if body.object.id == titles[j] || u64(body.object.id) == u64(other) || (i != j && body.object.id == other_body.object.id) {
				return .Body_Id_In_Use
			}
		}
	}
	if deck.history_len(&fresh) != 0 {
		return .History_Not_Empty_After_Load
	}
	return .Passed
}
