// Package open_scenario is the regression for opening a document over
// a live deck with an attached edit bridge, written without the test
// runner so the same code runs natively and as js_wasm32. Each
// procedure reports the first check that failed.
package open_scenario

import "core:hash"
import "dagda:dagda"
import deck "../../deck"
import bridge "../../edit_bridge"

PERSON :: deck.Actor{author = deck.Author_Id(1), origin = .Human}
AGENT :: deck.Actor{author = deck.Author_Id(1), origin = .Agent}

// Deck A, as init builds it: slide 1 owns title 2, slide 3 owns title 4.
A_FIRST :: "Quarterly results"
A_SECOND :: "Next steps"
A_EDITED :: "Quarterly results, revised"
A_SLIDES :: [deck.SLIDE_COUNT]deck.Slide_Id{1, 3}
A_FIRST_TITLE :: dagda.Object_Id(2)
A_SECOND_TITLE :: dagda.Object_Id(4)

// Deck B reuses title 4, replaces title 2 with title 9, and puts slide
// 3 first.
B_SLIDES :: [deck.SLIDE_COUNT]deck.Slide_Id{3, 1}
B_REUSED_TITLE :: A_SECOND_TITLE
B_NEW_TITLE :: dagda.Object_Id(9)
B_REMOVED_TITLE :: A_FIRST_TITLE
B_REUSED_TEXT :: "Roadmap — café launch"
B_NEW_TEXT :: "Budget"
B_RENAMED :: "Roadmap, renamed by the agent"

B_DOC_SIZE ::
	deck.FORMAT_HEADER_SIZE +
	deck.SLIDE_COUNT * deck.FORMAT_SLIDE_FIXED_SIZE_1 +
	len(B_REUSED_TEXT) +
	len(B_NEW_TEXT) +
	deck.FORMAT_CHECKSUM_SIZE

Outcome :: enum i32 {
	Passed,
	Setup_Failed,
	Open_Failed,
	Discovery_Does_Not_Advertise_Loaded_Titles,
	Deck_Does_Not_Hold_Loaded_Document,
	Removed_Id_Still_Known,
	Old_Target_Not_Stale,
	Stale_Reply_Lacks_Current_Revision,
	Old_History_Survived_Open,
	Fresh_Target_Did_Not_Rename,
	Undo_Did_Not_Restore_Loaded_Text,
	Corrupt_Open_Accepted,
	Corrupt_Open_Changed_Deck,
	Corrupt_Open_Changed_Advertised_Targets,
	Deck_Unusable_After_Corrupt_Open,
}

// deck_b_document writes deck B's version 1 document by hand.
deck_b_document :: proc() -> (doc: [B_DOC_SIZE]u8) {
	at := copy(doc[:], deck.FORMAT_MAGIC)
	at = deck.put_u32(doc[:], at, deck.FORMAT_VERSION_1)
	at = deck.put_u32(doc[:], at, deck.SLIDE_COUNT)
	slides := B_SLIDES
	titles := [deck.SLIDE_COUNT]dagda.Object_Id{B_REUSED_TITLE, B_NEW_TITLE}
	texts := [deck.SLIDE_COUNT]string{B_REUSED_TEXT, B_NEW_TEXT}
	for slide, i in slides {
		at = deck.put_u64(doc[:], at, u64(slide))
		at = deck.put_u64(doc[:], at, u64(titles[i]))
		at = deck.put_u32(doc[:], at, u32(len(texts[i])))
		at += copy(doc[at:], texts[i])
	}
	deck.put_u32(doc[:], at, hash.crc32(doc[:at]))
	return
}

// Live is deck A with a bridge attached, one undoable edit by the
// person, and a target an agent took for the title deck B reuses.
Live :: struct {
	d:          deck.Deck,
	b:          bridge.Bridge,
	old_target: dagda.Action_Target,
}

live_init :: proc(l: ^Live) -> bool {
	if deck.init(&l.d, {A_FIRST, A_SECOND}) != .None {
		return false
	}
	if bridge.init(&l.b, &l.d) != .None {
		return false
	}
	if first_two(&l.d) != A_SLIDES {
		return false
	}
	first, first_err := deck.snapshot(&l.d, A_FIRST_TITLE)
	if first_err != .None || first.text != A_FIRST {
		return false
	}
	if res := deck.commit(&l.d, deck.target_of(first), A_EDITED, PERSON); res.err != .None || !res.changed {
		return false
	}
	second, second_err := deck.snapshot(&l.d, A_SECOND_TITLE)
	if second_err != .None || second.text != A_SECOND {
		return false
	}
	l.old_target = deck.target_of(second)
	return deck.history_len(&l.d) == 1
}

// State is everything a refused open must leave alone.
State :: struct {
	order:      [deck.SLIDE_COUNT]deck.Slide_Id,
	titles:     [deck.SLIDE_COUNT]dagda.Object_Id,
	revisions:  [deck.SLIDE_COUNT]dagda.Revision,
	texts:      [deck.SLIDE_COUNT][64]u8,
	lengths:    [deck.SLIDE_COUNT]int,
	deck_rev:   dagda.Revision,
	history:    int,
	last:       deck.Change_Info,
	advertised: [31 * deck.SLIDE_COUNT]dagda.Advertised_Edit,
}

state_of :: proc(l: ^Live) -> (s: State) {
	s.order = first_two(&l.d)
	for slide, i in s.order {
		snap, _ := deck.find_title(&l.d, slide, deck.ROLE_TITLE)
		s.titles[i] = snap.object.id
		s.revisions[i] = snap.revision
		s.lengths[i] = copy(s.texts[i][:], snap.text)
	}
	s.deck_rev = l.d.revision
	s.history = deck.history_len(&l.d)
	s.last, _ = deck.history_at(&l.d, s.history - 1)
	copy(s.advertised[:], bridge.advertised_edits(&l.b))
	return
}

same_state :: proc(x, y: State) -> (deck_same: bool, advertised_same: bool) {
	deck_same =
		x.order == y.order &&
		x.titles == y.titles &&
		x.revisions == y.revisions &&
		x.texts == y.texts &&
		x.lengths == y.lengths &&
		x.deck_rev == y.deck_rev &&
		x.history == y.history &&
		x.last == y.last
	advertised_same = true
	for edit, i in x.advertised {
		other := y.advertised[i]
		if edit.object_id != other.object_id || edit.edit != other.edit || edit.argument != other.argument {
			advertised_same = false
		}
	}
	return
}

advertises :: proc(b: ^bridge.Bridge, want: [deck.SLIDE_COUNT]dagda.Object_Id) -> bool {
	edits := bridge.advertised_edits(b)
	// A title and a body for each slide, the title first.
	if len(edits) != 31 * len(want) {
		return false
	}
	for id, i in want {
		if edits[2 * i].object_id != id || edits[2 * i].edit != bridge.EDIT_REPLACE_TEXT || edits[2 * i].argument != .Text {
			return false
		}
	}
	return true
}

// open_replaces_live_document opens deck B over deck A through the
// live bridge, then keeps working through that same bridge.
open_replaces_live_document :: proc() -> Outcome {
	live: Live
	if !live_init(&live) {
		return .Setup_Failed
	}
	defer deck.destroy(&live.d)
	defer bridge.destroy(&live.b)
	// A slice taken before the open, as a driver might hold one.
	held := bridge.advertised_edits(&live.b)
	revision_before := live.d.revision

	doc := deck_b_document()
	if bridge.open(&live.b, doc[:]) != .None {
		return .Open_Failed
	}
	// The bridge keeps nothing of the caller's bytes.
	doc = {}
	loaded := revision_before + 1

	// Discovery, straight away, with no call in between.
	if !advertises(&live.b, {B_REUSED_TITLE, B_NEW_TITLE}) {
		return .Discovery_Does_Not_Advertise_Loaded_Titles
	}
	if held[0].object_id != B_REUSED_TITLE || held[2].object_id != B_NEW_TITLE {
		return .Discovery_Does_Not_Advertise_Loaded_Titles
	}
	if first_two(&live.d) != B_SLIDES {
		return .Deck_Does_Not_Hold_Loaded_Document
	}
	b_slides := B_SLIDES
	for edit, n in bridge.advertised_edits(&live.b)[:2*len(b_slides)] {
		i := n / 2
		snap, err := deck.snapshot(&live.d, edit.object_id)
		// A version 1 document: every body is there and empty.
		want := n % 2 == 1 ? "" : i == 0 ? B_REUSED_TEXT : B_NEW_TEXT
		if err != .None || snap.slide != b_slides[i] || snap.text != want || snap.revision != loaded {
			return .Deck_Does_Not_Hold_Loaded_Document
		}
	}

	// The ID deck B dropped.
	gone := dagda.Action_Target{id = B_REMOVED_TITLE, base_revision = 1}
	text := dagda.argument_text("Written to a title that is gone")
	if _, outcome := bridge.preview(&live.b, gone, bridge.EDIT_REPLACE_TEXT, text); outcome.result != .Unknown_Object {
		return .Removed_Id_Still_Known
	}
	if outcome := bridge.commit(&live.b, gone, bridge.EDIT_REPLACE_TEXT, text, AGENT);
	   outcome.result != .Unknown_Object || outcome.changed {
		return .Removed_Id_Still_Known
	}
	if _, err := deck.snapshot(&live.d, B_REMOVED_TITLE); err != .Unknown_Object {
		return .Removed_Id_Still_Known
	}

	// The target taken from deck A for the ID deck B reuses.
	stale_text := dagda.argument_text("Written from before the open")
	_, stale_preview := bridge.preview(&live.b, live.old_target, bridge.EDIT_REPLACE_TEXT, stale_text)
	stale_commit := bridge.commit(&live.b, live.old_target, bridge.EDIT_REPLACE_TEXT, stale_text, AGENT)
	if stale_preview.result != .Stale_Revision || stale_commit.result != .Stale_Revision || stale_commit.changed {
		return .Old_Target_Not_Stale
	}
	if stale_preview.current_revision != loaded || stale_commit.current_revision != loaded {
		return .Stale_Reply_Lacks_Current_Revision
	}
	reused, _ := deck.snapshot(&live.d, B_REUSED_TITLE)
	if reused.text != B_REUSED_TEXT || reused.revision != loaded {
		return .Old_Target_Not_Stale
	}

	// Deck A's undo step went with deck A.
	if deck.history_len(&live.d) != 0 || deck.undo(&live.d, PERSON).err != .Nothing_To_Undo {
		return .Old_History_Survived_Open
	}

	// A fresh target renames the loaded title.
	fresh := dagda.Action_Target{id = B_REUSED_TITLE, base_revision = stale_commit.current_revision}
	renamed := bridge.commit(&live.b, fresh, bridge.EDIT_REPLACE_TEXT, dagda.argument_text(B_RENAMED), AGENT)
	after, _ := deck.snapshot(&live.d, B_REUSED_TITLE)
	if renamed.result != .Applied || !renamed.changed || renamed.current_revision != loaded + 1 || after.text != B_RENAMED {
		return .Fresh_Target_Did_Not_Rename
	}

	// One undo restores deck B's own text, not anything of deck A's.
	undone := deck.undo(&live.d, PERSON)
	restored, _ := deck.snapshot(&live.d, B_REUSED_TITLE)
	other, _ := deck.snapshot(&live.d, B_NEW_TITLE)
	if undone.err != .None || undone.object != B_REUSED_TITLE || restored.text != B_REUSED_TEXT {
		return .Undo_Did_Not_Restore_Loaded_Text
	}
	if restored.revision != loaded + 2 || other.text != B_NEW_TEXT || deck.history_len(&live.d) != 0 {
		return .Undo_Did_Not_Restore_Loaded_Text
	}
	return .Passed
}

// corrupt_open_leaves_live_deck_alone tries damaged copies of deck B's
// document while deck A still has its undo step.
corrupt_open_leaves_live_deck_alone :: proc() -> Outcome {
	live: Live
	if !live_init(&live) {
		return .Setup_Failed
	}
	defer deck.destroy(&live.d)
	defer bridge.destroy(&live.b)
	before := state_of(&live)
	if !advertises(&live.b, {A_FIRST_TITLE, A_SECOND_TITLE}) {
		return .Setup_Failed
	}

	good := deck_b_document()
	damaged := good
	damaged[deck.FORMAT_HEADER_SIZE + deck.FORMAT_SLIDE_FIXED_SIZE_1 + 2] ~= 0x20 // one letter of a title
	attempts := [?]struct {
		doc:  []u8,
		want: deck.Codec_Error,
	}{{damaged[:], .Corrupt}, {good[:len(good) - 7], .Truncated}, {good[:3], .Truncated}, {nil, .Truncated}}
	for attempt in attempts {
		if bridge.open(&live.b, attempt.doc) != attempt.want {
			return .Corrupt_Open_Accepted
		}
		deck_same, advertised_same := same_state(state_of(&live), before)
		if !deck_same {
			return .Corrupt_Open_Changed_Deck
		}
		if !advertised_same || !advertises(&live.b, {A_FIRST_TITLE, A_SECOND_TITLE}) {
			return .Corrupt_Open_Changed_Advertised_Targets
		}
	}

	// Deck A carries on: the agent's target still lands, and the
	// person's undo step is still theirs to take.
	landed := bridge.commit(&live.b, live.old_target, bridge.EDIT_REPLACE_TEXT, dagda.argument_text("Agent edit"), AGENT)
	if landed.result != .Applied || !landed.changed {
		return .Deck_Unusable_After_Corrupt_Open
	}
	if deck.undo(&live.d, PERSON).err != .None || deck.undo(&live.d, PERSON).err != .None {
		return .Deck_Unusable_After_Corrupt_Open
	}
	first, _ := deck.snapshot(&live.d, A_FIRST_TITLE)
	second, _ := deck.snapshot(&live.d, A_SECOND_TITLE)
	if first.text != A_FIRST || second.text != A_SECOND || deck.history_len(&live.d) != 0 {
		return .Deck_Unusable_After_Corrupt_Open
	}
	return .Passed
}

// first_two is the order of a two-slide deck as a value that can be
// kept and compared.
first_two :: proc(d: ^deck.Deck) -> [deck.SLIDE_COUNT]deck.Slide_Id {
	order, _ := deck.slide_order(d)
	return {order[0], order[1]}
}
