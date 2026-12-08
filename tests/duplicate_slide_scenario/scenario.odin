// Package duplicate_slide_scenario is the Duplicate Slide acceptance
// run, written without the test runner so the same code runs natively
// and as js_wasm32. run reports the first check that failed.
//
// It opens the six-slide project update, duplicates the slide whose body
// has two lines, edits the copy, undoes those edits, edits it again,
// saves, and loads the result into a fresh deck. Then it duplicates
// until the deck is full and checks that one more changes nothing.
package duplicate_slide_scenario

import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"

MAX :: max(u64)

PERSON :: deck.Actor{author = deck.Author_Id(1), origin = .Human}
AGENT :: deck.Actor{author = deck.Author_Id(1), origin = .Agent}

// tests/fixtures/README.md states what this holds. In presentation
// order its slides are 1, 11, 3, 5, 7, 9.
FIXTURE := #load("../fixtures/six-slides-v2.vdeck")

// The slide that is duplicated, second in the fixture.
SOURCE :: deck.Slide_Id(11)
SOURCE_TITLE :: dagda.Object_Id(12)
SOURCE_BODY :: dagda.Object_Id(MAX - 5)
SOURCE_TEXT :: "Risks"
SOURCE_BODY_TEXT :: "Vendor delay — 2 weeks\nMitigation: second source ✓"

// The copy: the IDs after the highest in the fixture, and the next body
// ID down.
COPY :: deck.Slide_Id(13)
COPY_TITLE :: dagda.Object_Id(14)
COPY_BODY :: dagda.Object_Id(MAX - 6)
COPY_RENAMED :: "Risks — révisé"
COPY_BODY_EDITED :: "Vendor delay — 1 week\nMitigation: second source ✓\nOwner: 佐藤"

COUNT :: 7
EXPECTED_ORDER :: [COUNT]deck.Slide_Id{1, 11, 13, 3, 5, 7, 9}

MAX_DOCUMENT :: 2048

Outcome :: enum i32 {
	Passed,
	Open_Failed,
	Bridge_Failed,
	Duplicate_Failed,
	Ids_Not_As_Expected,
	Copy_Not_After_Source,
	Copy_Text_Differs,
	Copy_Shares_Storage,
	Revision_Not_Advanced_Once,
	History_Changed,
	Source_Changed,
	Other_Slide_Changed,
	Copy_Not_Advertised,
	Copy_Edit_Failed,
	Editing_Copy_Changed_Source,
	Editing_Source_Changed_Copy,
	Undo_Did_Not_Restore_Copied_Text,
	Undo_Removed_Or_Went_Past_The_Copy,
	Save_Failed,
	Load_Failed,
	Slide_Count_Not_Preserved,
	Order_Not_Preserved,
	Ids_Not_Preserved,
	Text_Not_Preserved,
	Did_Not_Fill,
	Full_Deck_Not_Refused,
	Refusal_Changed_The_Deck,
}

// Field_State is one field as the scenario last saw it.
Field_State :: struct {
	id:       dagda.Object_Id,
	revision: dagda.Revision,
	text:     string,
}

// both reads a slide's title and body.
both :: proc(d: ^deck.Deck, slide: deck.Slide_Id) -> (fields: [2]Field_State, ok: bool) {
	title, title_err := deck.find_title(d, slide, deck.ROLE_TITLE)
	body, body_err := deck.find_body(d, slide)
	fields[0] = {title.object.id, title.revision, title.text}
	fields[1] = {body.object.id, body.revision, body.text}
	return fields, title_err == .None && body_err == .None
}

// same reports whether a slide's fields are what they were, down to
// where their text is stored.
same :: proc(now, was: [2]Field_State) -> bool {
	for field, i in now {
		if field.id != was[i].id || field.revision != was[i].revision || field.text != was[i].text || raw_data(field.text) != raw_data(was[i].text) {
			return false
		}
	}
	return true
}

replace :: proc(b: ^bridge.Bridge, id: dagda.Object_Id, text: string, actor: deck.Actor) -> bool {
	snap, err := deck.snapshot(b.d, id)
	if err != .None {
		return false
	}
	done := bridge.commit(b, deck.target_of(snap), bridge.EDIT_REPLACE_TEXT, dagda.argument_text(text), actor)
	return done.result == .Applied && done.changed
}

// build runs everything up to and including the save, into doc, and
// leaves the deck open in d for the rest of the run.
build :: proc(d: ^deck.Deck, b: ^bridge.Bridge, doc: []u8) -> (written: int, outcome: Outcome) {
	if deck.load(d, FIXTURE) != .None {
		return 0, .Open_Failed
	}
	if bridge.init(b, d) != .None || len(bridge.advertised_edits(b)) != 150 {
		return 0, .Bridge_Failed
	}
	before_order, before_count := deck.slide_order(d)
	before: [deck.MAX_SLIDES][2]Field_State
	for slide, i in before_order[:before_count] {
		before[i], _ = both(d, slide)
	}
	source := before[1]
	if source[0].id != SOURCE_TITLE || source[1].id != SOURCE_BODY || source[0].text != SOURCE_TEXT || source[1].text != SOURCE_BODY_TEXT {
		return 0, .Open_Failed
	}
	deck_revision := d.revision

	// One duplicate: one deck revision, one history entry, a new slide after
	// the source.
	copy, err := bridge.duplicate_slide(b, SOURCE, PERSON)
	if err != .None {
		return 0, .Duplicate_Failed
	}
	if d.revision != deck_revision + 1 {
		return 0, .Revision_Not_Advanced_Once
	}
	if deck.history_len(d) != 1 {
		return 0, .History_Changed
	}
	made, made_ok := both(d, copy.slide)
	if !made_ok || copy.slide != COPY || copy.object.id != COPY_TITLE || made[0].id != COPY_TITLE || made[1].id != COPY_BODY {
		return 0, .Ids_Not_As_Expected
	}
	order, count := deck.slide_order(d)
	expected := EXPECTED_ORDER
	if count != COUNT {
		return 0, .Copy_Not_After_Source
	}
	for slide, i in order[:count] {
		if slide != expected[i] {
			return 0, .Copy_Not_After_Source
		}
	}
	if copy.text != SOURCE_TEXT || made[0].text != SOURCE_TEXT || made[1].text != SOURCE_BODY_TEXT {
		return 0, .Copy_Text_Differs
	}
	if raw_data(made[0].text) == raw_data(source[0].text) || raw_data(made[1].text) == raw_data(source[1].text) {
		return 0, .Copy_Shares_Storage
	}
	if made[0].revision != d.revision || made[1].revision != d.revision {
		return 0, .Revision_Not_Advanced_Once
	}
	for slide, i in before_order[:before_count] {
		now, _ := both(d, slide)
		if !same(now, before[i]) {
			return 0, slide == SOURCE ? .Source_Changed : .Other_Slide_Changed
		}
	}

	// The copy's fields are advertised after the source's.
	advertised := bridge.advertised_edits(b)
	if len(advertised) != 26 * COUNT || advertised[2].object_id != SOURCE_TITLE || advertised[3].object_id != SOURCE_BODY || advertised[4].object_id != COPY_TITLE || advertised[5].object_id != COPY_BODY {
		return 0, .Copy_Not_Advertised
	}

	// Editing the copy leaves the source as it was, and the other way.
	if !replace(b, advertised[4].object_id, COPY_RENAMED, PERSON) || !replace(b, advertised[5].object_id, COPY_BODY_EDITED, AGENT) {
		return 0, .Copy_Edit_Failed
	}
	if now, _ := both(d, SOURCE); !same(now, source) {
		return 0, .Editing_Copy_Changed_Source
	}
	if !replace(b, SOURCE_TITLE, "Risks and issues", PERSON) {
		return 0, .Copy_Edit_Failed
	}
	if now, _ := both(d, COPY); now[0].text != COPY_RENAMED || now[1].text != COPY_BODY_EDITED || now[0].revision != made[0].revision + 1 || now[1].revision != made[1].revision + 1 {
		return 0, .Editing_Source_Changed_Copy
	}

	// The author's undo takes those three edits back, newest first: the
	// source's title, then the copy's body and title to the text they
	// were copied with. The next undo removes the copy and redo restores it.
	for _ in 0 ..< 3 {
		if deck.undo(d, PERSON).err != .None {
			return 0, .Undo_Did_Not_Restore_Copied_Text
		}
	}
	if now, _ := both(d, COPY); now[0].text != SOURCE_TEXT || now[1].text != SOURCE_BODY_TEXT {
		return 0, .Undo_Did_Not_Restore_Copied_Text
	}
	if now, _ := both(d, SOURCE); now[0].text != SOURCE_TEXT || now[1].text != SOURCE_BODY_TEXT {
		return 0, .Undo_Did_Not_Restore_Copied_Text
	}
	if deck.undo(d, PERSON).err != .None || deck.slide_count(d) != COUNT-1 || deck.redo(d, PERSON).restored_slide != COPY {
		return 0, .Undo_Removed_Or_Went_Past_The_Copy
	}

	// Edit the copy again, for the save.
	if !replace(b, COPY_TITLE, COPY_RENAMED, PERSON) || !replace(b, COPY_BODY, COPY_BODY_EDITED, PERSON) {
		return 0, .Copy_Edit_Failed
	}
	n, save_err := deck.save_into(d, doc)
	if save_err != .None {
		return 0, .Save_Failed
	}
	return n, .Passed
}

// holds_expected loads a document into a fresh deck and checks the
// seven slides: the fixture's six, unchanged, with the edited copy
// after its source.
holds_expected :: proc(document: []u8) -> Outcome {
	original, fresh: deck.Deck
	if deck.load(&original, FIXTURE) != .None || deck.load(&fresh, document) != .None {
		deck.destroy(&original)
		return .Load_Failed
	}
	defer deck.destroy(&original)
	defer deck.destroy(&fresh)
	order, count := deck.slide_order(&fresh)
	if count != COUNT {
		return .Slide_Count_Not_Preserved
	}
	expected := EXPECTED_ORDER
	for slide, i in order[:count] {
		if slide != expected[i] {
			return .Order_Not_Preserved
		}
		now, _ := both(&fresh, slide)
		if slide == COPY {
			if now[0].id != COPY_TITLE || now[1].id != COPY_BODY {
				return .Ids_Not_Preserved
			}
			if now[0].text != COPY_RENAMED || now[1].text != COPY_BODY_EDITED {
				return .Text_Not_Preserved
			}
			continue
		}
		was, found := both(&original, slide)
		if !found || now[0].id != was[0].id || now[1].id != was[1].id {
			return .Ids_Not_Preserved
		}
		if now[0].text != was[0].text || now[1].text != was[1].text {
			return .Text_Not_Preserved
		}
	}
	return .Passed
}

run :: proc() -> Outcome {
	d: deck.Deck
	b: bridge.Bridge
	defer bridge.destroy(&b)
	doc: [MAX_DOCUMENT]u8
	defer deck.destroy(&d)
	n, built := build(&d, &b, doc[:])
	if built != .Passed {
		return built
	}
	if outcome := holds_expected(doc[:n]); outcome != .Passed {
		return outcome
	}

	// Duplicate up to the capacity, then once more.
	for deck.slide_count(&d) < deck.MAX_SLIDES {
		if _, err := deck.duplicate_slide(&d, COPY, AGENT); err != .None {
			return .Did_Not_Fill
		}
	}
	full, save_err := deck.save(&d)
	if save_err != .None {
		return .Save_Failed
	}
	defer delete(full)
	revision, depth := d.revision, deck.history_len(&d)
	refused, err := bridge.duplicate_slide(&b, COPY, PERSON)
	if err != .Deck_Full || refused != {} {
		return .Full_Deck_Not_Refused
	}
	again, again_err := deck.save(&d)
	if again_err != .None {
		return .Save_Failed
	}
	defer delete(again)
	if d.revision != revision || deck.slide_count(&d) != deck.MAX_SLIDES || deck.history_len(&d) != depth || string(again) != string(full) {
		return .Refusal_Changed_The_Deck
	}
	return .Passed
}
