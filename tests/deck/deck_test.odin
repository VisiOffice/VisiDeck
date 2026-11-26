package deck_test

import "core:mem"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"

DESKTOP :: deck.Author_Id(1)
REMOTE :: deck.Author_Id(2)

PERSON :: deck.Actor{author = DESKTOP, origin = .Human}
AGENT :: deck.Actor{author = DESKTOP, origin = .Agent}
PEER :: deck.Actor{author = REMOTE, origin = .Human}

FIRST :: "Quarterly results"
SECOND :: "Next steps"

// Seen is an owned copy of one event, so tests can read it after the
// borrowed snapshot it arrived with has gone out of date.
Seen :: struct {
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
	seen:  [16]Seen,
	count: int,
}

record :: proc(user_data: rawptr, event: deck.Event) {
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

seen_text :: proc(s: ^Seen) -> string {
	return string(s.buf[:s.len])
}

Fixture :: struct {
	d:      deck.Deck,
	events: Recorder,
	slides: [deck.SLIDE_COUNT]deck.Slide_Id,
	first:  dagda.Object_Id,
	second: dagda.Object_Id,
}

setup :: proc(t: ^testing.T, f: ^Fixture) {
	testing.expect_value(t, deck.init(&f.d, {FIRST, SECOND}), deck.Error.None)
	testing.expect(t, deck.add_observer(&f.d, record, &f.events))
	f.slides = first_two(&f.d)
	a, a_err := deck.find_title(&f.d, f.slides[0], deck.ROLE_TITLE)
	b, b_err := deck.find_title(&f.d, f.slides[1], deck.ROLE_TITLE)
	testing.expect_value(t, a_err, deck.Error.None)
	testing.expect_value(t, b_err, deck.Error.None)
	f.first = a.object.id
	f.second = b.object.id
}

text_of :: proc(t: ^testing.T, d: ^deck.Deck, id: dagda.Object_Id) -> string {
	snap, err := deck.snapshot(d, id)
	testing.expect_value(t, err, deck.Error.None)
	return snap.text
}

revision_of :: proc(t: ^testing.T, d: ^deck.Deck, id: dagda.Object_Id) -> dagda.Revision {
	snap, err := deck.snapshot(d, id)
	testing.expect_value(t, err, deck.Error.None)
	return snap.revision
}

target_at :: proc(t: ^testing.T, d: ^deck.Deck, id: dagda.Object_Id) -> dagda.Action_Target {
	snap, err := deck.snapshot(d, id)
	testing.expect_value(t, err, deck.Error.None)
	return deck.target_of(snap)
}

// edit commits against the title's current revision and expects it to land.
edit :: proc(t: ^testing.T, d: ^deck.Deck, id: dagda.Object_Id, text: string, actor: deck.Actor) {
	res := deck.commit(d, target_at(t, d, id), text, actor)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, res.changed)
}

// --- 1. Discovery and stable identity across a reorder ---

@(test)
test_discover_by_slide_and_role :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)

	a, _ := deck.find_title(&f.d, f.slides[0], deck.ROLE_TITLE)
	b, _ := deck.find_title(&f.d, f.slides[1], deck.ROLE_TITLE)
	testing.expect_value(t, a.slide, f.slides[0])
	testing.expect_value(t, a.object.role, deck.ROLE_TITLE)
	testing.expect_value(t, a.text, FIRST)
	testing.expect_value(t, a.revision, dagda.Revision(0))
	testing.expect_value(t, b.text, SECOND)
	testing.expect(t, a.object.id != b.object.id)
	testing.expect(t, f.slides[0] != f.slides[1])

	_, role_err := deck.find_title(&f.d, f.slides[0], "slide.subtitle")
	testing.expect_value(t, role_err, deck.Error.Unknown_Role)
	_, slide_err := deck.find_title(&f.d, deck.Slide_Id(999), deck.ROLE_TITLE)
	testing.expect_value(t, slide_err, deck.Error.Unknown_Slide)
	_, object_err := deck.snapshot(&f.d, dagda.Object_Id(999))
	testing.expect_value(t, object_err, deck.Error.Unknown_Object)
}

@(test)
test_target_survives_reorder :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)

	found, _ := deck.find_title(&f.d, f.slides[1], deck.ROLE_TITLE)
	target := deck.target_of(found)

	testing.expect_value(t, deck.move_slide(&f.d, f.slides[1], 0, PERSON), deck.Error.None)
	testing.expect_value(t, first_two(&f.d), [deck.SLIDE_COUNT]deck.Slide_Id{f.slides[1], f.slides[0]})

	// The same slide and role still lead to the same object.
	again, err := deck.find_title(&f.d, f.slides[1], deck.ROLE_TITLE)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, again.object.id, target.id)
	testing.expect_value(t, again.revision, target.base_revision)

	// The target taken before the move renames the original title.
	res := deck.commit(&f.d, target, "What happens next", AGENT)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.second), "What happens next")
	testing.expect_value(t, text_of(t, &f.d, f.first), FIRST)
}

@(test)
test_reorder_events_and_errors :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)

	testing.expect_value(t, deck.move_slide(&f.d, deck.Slide_Id(999), 0, PERSON), deck.Error.Unknown_Slide)
	testing.expect_value(t, deck.move_slide(&f.d, f.slides[0], deck.SLIDE_COUNT, PERSON), deck.Error.Invalid_Position)
	testing.expect_value(t, deck.move_slide(&f.d, f.slides[0], -1, PERSON), deck.Error.Invalid_Position)
	// Already there: nothing to report.
	testing.expect_value(t, deck.move_slide(&f.d, f.slides[0], 0, PERSON), deck.Error.None)
	testing.expect_value(t, f.events.count, 0)
	testing.expect_value(t, f.d.revision, dagda.Revision(0))

	testing.expect_value(t, deck.move_slide(&f.d, f.slides[0], 1, PEER), deck.Error.None)
	testing.expect_value(t, f.events.count, 1)
	testing.expect_value(t, f.events.seen[0].kind, deck.Change_Kind.Reorder)
	testing.expect_value(t, f.events.seen[0].slide, f.slides[0])
	testing.expect_value(t, f.events.seen[0].actor, PEER)
	testing.expect_value(t, f.events.seen[0].deck_revision, dagda.Revision(1))
	// A reorder is not an undoable title change.
	testing.expect_value(t, deck.history_len(&f.d), 0)
	testing.expect_value(t, deck.undo(&f.d, PEER).err, deck.Error.Nothing_To_Undo)
}

// --- 2. Preview is independent and leaves no trace ---

@(test)
test_preview_is_independent_and_leaves_no_trace :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	edit(t, &f.d, f.first, "Q3 results", PERSON)
	events_before := f.events.count
	deck_revision_before := f.d.revision

	input := [16]u8{}
	n := copy(input[:], "Revenue grew 12%")
	p, revision, err := deck.preview(&f.d, target_at(t, &f.d, f.first), string(input[:n]))
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, revision, dagda.Revision(1))
	// The proposal does not borrow the caller's buffer...
	copy(input[:], "XXXXXXXXXXXXXXXX")
	testing.expect_value(t, p.text, "Revenue grew 12%")

	testing.expect_value(t, text_of(t, &f.d, f.first), "Q3 results")
	testing.expect_value(t, revision_of(t, &f.d, f.first), dagda.Revision(1))
	testing.expect_value(t, f.d.revision, deck_revision_before)
	testing.expect_value(t, deck.history_len(&f.d), 1)
	testing.expect_value(t, f.events.count, events_before)

	// ...or the deck's storage: it outlives a change to the title.
	edit(t, &f.d, f.first, "Something else", PERSON)
	testing.expect_value(t, p.text, "Revenue grew 12%")

	deck.preview_destroy(&p)
	testing.expect_value(t, p.text, "")
	testing.expect_value(t, text_of(t, &f.d, f.first), "Something else")
	testing.expect_value(t, revision_of(t, &f.d, f.first), dagda.Revision(2))
	testing.expect_value(t, deck.history_len(&f.d), 2)
	testing.expect_value(t, f.events.count, events_before + 1)
	// Discarding the preview did not disturb the undo step it was based on.
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.first), "Q3 results")
}

@(test)
test_preview_rejections :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	old := target_at(t, &f.d, f.first)
	edit(t, &f.d, f.first, "Q3 results", PERSON)

	_, stale_revision, stale := deck.preview(&f.d, old, "Too late")
	testing.expect_value(t, stale, deck.Error.Stale_Revision)
	testing.expect_value(t, stale_revision, dagda.Revision(1))
	_, _, unknown := deck.preview(&f.d, {id = 999}, "Nobody home")
	testing.expect_value(t, unknown, deck.Error.Unknown_Object)
	_, _, invalid := deck.preview(&f.d, target_at(t, &f.d, f.first), "\xff")
	testing.expect_value(t, invalid, deck.Error.Invalid_Text)
}

// --- 3. Staleness is per title; no-ops leave no trace ---

@(test)
test_same_title_edit_invalidates_proposal :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)

	target := target_at(t, &f.d, f.first)
	p, _, err := deck.preview(&f.d, target, "Revenue grew 12%")
	testing.expect_value(t, err, deck.Error.None)
	defer deck.preview_destroy(&p)

	edit(t, &f.d, f.first, "Quarterly results!", PERSON)
	events_before := f.events.count

	res := deck.commit(&f.d, p.target, p.text, AGENT)
	testing.expect_value(t, res.err, deck.Error.Stale_Revision)
	testing.expect_value(t, res.revision, dagda.Revision(1))
	testing.expect(t, !res.changed)
	testing.expect_value(t, text_of(t, &f.d, f.first), "Quarterly results!")
	testing.expect_value(t, deck.history_len(&f.d), 1)
	testing.expect_value(t, f.events.count, events_before)

	// The reported revision is the one to retry against.
	retry := deck.commit(&f.d, {id = target.id, base_revision = res.revision}, p.text, AGENT)
	testing.expect_value(t, retry.err, deck.Error.None)
	testing.expect_value(t, retry.revision, dagda.Revision(2))
	testing.expect_value(t, text_of(t, &f.d, f.first), "Revenue grew 12%")
}

@(test)
test_reorder_and_other_title_keep_proposal_valid :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)

	p, _, err := deck.preview(&f.d, target_at(t, &f.d, f.first), "Revenue grew 12%")
	testing.expect_value(t, err, deck.Error.None)
	defer deck.preview_destroy(&p)

	testing.expect_value(t, deck.move_slide(&f.d, f.slides[0], 1, PERSON), deck.Error.None)
	edit(t, &f.d, f.second, "Roadmap", PEER)
	edit(t, &f.d, f.second, "Roadmap 2027", PEER)

	res := deck.commit(&f.d, p.target, p.text, AGENT)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect_value(t, res.revision, dagda.Revision(1))
	testing.expect_value(t, text_of(t, &f.d, f.first), "Revenue grew 12%")
	testing.expect_value(t, text_of(t, &f.d, f.second), "Roadmap 2027")
	testing.expect_value(t, revision_of(t, &f.d, f.second), dagda.Revision(2))
}

@(test)
test_noop_commit_leaves_no_trace :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)

	res := deck.commit(&f.d, target_at(t, &f.d, f.first), FIRST, PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, !res.changed)
	testing.expect_value(t, res.revision, dagda.Revision(0))
	testing.expect_value(t, f.d.revision, dagda.Revision(0))
	testing.expect_value(t, deck.history_len(&f.d), 0)
	testing.expect_value(t, f.events.count, 0)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.Nothing_To_Undo)
	testing.expect_value(t, f.events.count, 0)
}

@(test)
test_rejected_commits_leave_state_untouched :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)

	unknown := deck.commit(&f.d, {id = 999}, "Nobody home", PERSON)
	testing.expect_value(t, unknown.err, deck.Error.Unknown_Object)
	invalid := deck.commit(&f.d, target_at(t, &f.d, f.first), "\xc3\x28", PERSON)
	testing.expect_value(t, invalid.err, deck.Error.Invalid_Text)
	testing.expect_value(t, invalid.revision, dagda.Revision(0))

	testing.expect_value(t, text_of(t, &f.d, f.first), FIRST)
	testing.expect_value(t, f.d.revision, dagda.Revision(0))
	testing.expect_value(t, deck.history_len(&f.d), 0)
	testing.expect_value(t, f.events.count, 0)
}

// --- 4. Per-author undo with a remote participant ---

@(test)
test_author_undo_keeps_remote_edit :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)

	edit(t, &f.d, f.first, "Quarterly results, typed", PERSON)
	edit(t, &f.d, f.second, "Remote next steps", PEER)
	edit(t, &f.d, f.first, "Revenue grew 12%", AGENT)

	// The agent's rename sits in the desktop author's history, marked as an agent's.
	testing.expect_value(t, deck.history_len(&f.d), 3)
	last, ok := deck.history_at(&f.d, 2)
	testing.expect(t, ok)
	testing.expect_value(t, last.actor.author, DESKTOP)
	testing.expect_value(t, last.actor.origin, deck.Origin.Agent)
	testing.expect_value(t, last.object, f.first)
	typed, _ := deck.history_at(&f.d, 0)
	testing.expect_value(t, typed.actor, PERSON)
	_, past_end := deck.history_at(&f.d, 3)
	testing.expect(t, !past_end)

	first_undo := deck.undo(&f.d, PERSON)
	testing.expect_value(t, first_undo.err, deck.Error.None)
	testing.expect_value(t, first_undo.object, f.first)
	testing.expect_value(t, first_undo.revision, dagda.Revision(3))
	testing.expect_value(t, text_of(t, &f.d, f.first), "Quarterly results, typed")
	testing.expect_value(t, text_of(t, &f.d, f.second), "Remote next steps")

	second_undo := deck.undo(&f.d, PERSON)
	testing.expect_value(t, second_undo.err, deck.Error.None)
	testing.expect_value(t, second_undo.revision, dagda.Revision(4))
	testing.expect_value(t, text_of(t, &f.d, f.first), FIRST)
	testing.expect_value(t, text_of(t, &f.d, f.second), "Remote next steps")
	testing.expect_value(t, revision_of(t, &f.d, f.second), dagda.Revision(1))

	// The desktop author has nothing left; the remote author still has theirs.
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.Nothing_To_Undo)
	testing.expect_value(t, deck.history_len(&f.d), 1)
	remaining, _ := deck.history_at(&f.d, 0)
	testing.expect_value(t, remaining.actor, PEER)

	// Three commits and two undos, in deck-revision order, with origin kept.
	testing.expect_value(t, f.events.count, 5)
	testing.expect_value(t, f.events.seen[2].kind, deck.Change_Kind.Commit)
	testing.expect_value(t, f.events.seen[2].actor, AGENT)
	testing.expect_value(t, seen_text(&f.events.seen[2]), "Revenue grew 12%")
	testing.expect_value(t, f.events.seen[3].kind, deck.Change_Kind.Undo)
	testing.expect_value(t, f.events.seen[3].actor, PERSON)
	testing.expect_value(t, f.events.seen[3].object, f.first)
	testing.expect_value(t, f.events.seen[3].slide, f.slides[0])
	testing.expect_value(t, f.events.seen[3].revision, dagda.Revision(3))
	testing.expect_value(t, seen_text(&f.events.seen[3]), "Quarterly results, typed")
	testing.expect_value(t, seen_text(&f.events.seen[4]), FIRST)
	for i in 0 ..< f.events.count {
		testing.expect_value(t, f.events.seen[i].deck_revision, dagda.Revision(i + 1))
	}
}

@(test)
test_undo_refused_when_remote_changed_same_title :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)

	edit(t, &f.d, f.first, "Quarterly results, typed", PERSON)
	edit(t, &f.d, f.first, "Revenue grew 12%", AGENT)
	edit(t, &f.d, f.first, "Revenue grew 12% (audited)", PEER)
	events_before := f.events.count
	deck_revision_before := f.d.revision

	refused := deck.undo(&f.d, PERSON)
	testing.expect_value(t, refused.err, deck.Error.Undo_Conflict)
	testing.expect_value(t, refused.object, f.first)
	testing.expect_value(t, refused.revision, dagda.Revision(3))
	testing.expect_value(t, text_of(t, &f.d, f.first), "Revenue grew 12% (audited)")
	testing.expect_value(t, revision_of(t, &f.d, f.first), dagda.Revision(3))
	testing.expect_value(t, f.d.revision, deck_revision_before)
	testing.expect_value(t, deck.history_len(&f.d), 3)
	testing.expect_value(t, f.events.count, events_before)
	// Asking again as the agent, for the same author, is refused the same way.
	testing.expect_value(t, deck.undo(&f.d, AGENT).err, deck.Error.Undo_Conflict)

	// Once the remote author takes their change back, the desktop
	// author's steps are undoable again, in order.
	testing.expect_value(t, deck.undo(&f.d, PEER).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.first), "Revenue grew 12%")
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.first), "Quarterly results, typed")
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.first), FIRST)
	testing.expect_value(t, deck.history_len(&f.d), 0)
}

@(test)
test_undo_refused_beneath_surviving_remote_change :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)

	edit(t, &f.d, f.first, "Typed", PERSON)
	edit(t, &f.d, f.first, "Typed, then reviewed", PEER)
	edit(t, &f.d, f.first, "Renamed", AGENT)

	// The rename is on top, so it comes off cleanly.
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.first), "Typed, then reviewed")
	// The typing is underneath the remote change: undoing it would discard that change.
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, text_of(t, &f.d, f.first), "Typed, then reviewed")
	// The remote author can still undo their own change.
	testing.expect_value(t, deck.undo(&f.d, PEER).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.first), "Typed")
}

@(test)
test_undo_then_edit_then_undo :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)

	edit(t, &f.d, f.first, "One", PERSON)
	edit(t, &f.d, f.first, "Two", PERSON)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	edit(t, &f.d, f.first, "Three", AGENT)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.first), "One")
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.first), FIRST)
	// Every real change advanced the title's revision exactly once.
	testing.expect_value(t, revision_of(t, &f.d, f.first), dagda.Revision(6))
}

// --- 5. Ownership, storage and observers ---

@(test)
test_commit_copies_caller_text :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)

	input := [8]u8{}
	n := copy(input[:], "Borrowed")
	edit(t, &f.d, f.first, string(input[:n]), PERSON)
	copy(input[:], "XXXXXXXX")
	testing.expect_value(t, text_of(t, &f.d, f.first), "Borrowed")

	// A snapshot of one title stays readable across a reorder and a
	// change to the other title.
	held, _ := deck.snapshot(&f.d, f.first)
	testing.expect_value(t, deck.move_slide(&f.d, f.slides[0], 1, PERSON), deck.Error.None)
	edit(t, &f.d, f.second, "Elsewhere", PEER)
	testing.expect_value(t, held.text, "Borrowed")
}

Fail_State :: struct {
	backing: mem.Allocator,
	failing: bool,
	// allowed counts down allocations while not failing outright; -1 means no limit.
	allowed: int,
}

fail_allocator_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	state := (^Fail_State)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if state.failing || state.allowed == 0 {
			return nil, .Out_Of_Memory
		}
		if state.allowed > 0 {
			state.allowed -= 1
		}
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
test_alloc_failure_leaves_state_untouched :: proc(t: ^testing.T) {
	state := Fail_State{backing = context.allocator, allowed = -1}
	allocator := mem.Allocator{procedure = fail_allocator_proc, data = &state}
	d: deck.Deck
	events: Recorder
	testing.expect_value(t, deck.init(&d, {FIRST, SECOND}, allocator), deck.Error.None)
	defer deck.destroy(&d)
	deck.add_observer(&d, record, &events)
	order := first_two(&d)
	found, _ := deck.find_title(&d, order[0], deck.ROLE_TITLE)
	first := found.object.id
	edit(t, &d, first, "Committed", PERSON)

	state.failing = true
	res := deck.commit(&d, target_at(t, &d, first), "Blocked", PERSON)
	testing.expect_value(t, res.err, deck.Error.Alloc_Failed)
	testing.expect_value(t, res.revision, dagda.Revision(1))
	_, _, preview_err := deck.preview(&d, target_at(t, &d, first), "Blocked")
	testing.expect_value(t, preview_err, deck.Error.Alloc_Failed)
	state.failing = false

	testing.expect_value(t, text_of(t, &d, first), "Committed")
	testing.expect_value(t, revision_of(t, &d, first), dagda.Revision(1))
	testing.expect_value(t, deck.history_len(&d), 1)
	testing.expect_value(t, events.count, 1)
	// Undo needs no allocation, so it works even while allocation fails.
	state.failing = true
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	state.failing = false
	testing.expect_value(t, text_of(t, &d, first), FIRST)
}

@(test)
test_history_growth_failure_leaves_state_untouched :: proc(t: ^testing.T) {
	state := Fail_State{backing = context.allocator, allowed = -1}
	allocator := mem.Allocator{procedure = fail_allocator_proc, data = &state}
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {FIRST, SECOND}, allocator), deck.Error.None)
	defer deck.destroy(&d)
	order := first_two(&d)
	found, _ := deck.find_title(&d, order[0], deck.ROLE_TITLE)
	first := found.object.id

	// The first commit allocates the new text and then the history
	// storage. Let the text through and fail the history.
	state.allowed = 1
	res := deck.commit(&d, target_at(t, &d, first), "Blocked", PERSON)
	state.allowed = -1
	testing.expect_value(t, res.err, deck.Error.Alloc_Failed)
	testing.expect_value(t, text_of(t, &d, first), FIRST)
	testing.expect_value(t, revision_of(t, &d, first), dagda.Revision(0))
	testing.expect_value(t, deck.history_len(&d), 0)

	// History keeps growing past its first block without losing steps.
	texts := [?]string{"a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l"}
	for text in texts {
		edit(t, &d, first, text, PERSON)
	}
	testing.expect_value(t, deck.history_len(&d), len(texts))
	for _ in texts {
		testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	}
	testing.expect_value(t, text_of(t, &d, first), FIRST)
}

@(test)
test_init_failure_cleans_up :: proc(t: ^testing.T) {
	state := Fail_State{backing = context.allocator, allowed = 1}
	allocator := mem.Allocator{procedure = fail_allocator_proc, data = &state}
	d: deck.Deck
	// The first title is cloned, the second fails: the first must be released.
	testing.expect_value(t, deck.init(&d, {FIRST, SECOND}, allocator), deck.Error.Alloc_Failed)
	testing.expect(t, mem.check_zero_ptr(&d, size_of(d)))

	testing.expect_value(t, deck.init(&d, {FIRST, "\xff"}), deck.Error.Invalid_Text)
	testing.expect(t, mem.check_zero_ptr(&d, size_of(d)))
	// Destroying a deck that never initialised is harmless.
	deck.destroy(&d)
}

@(test)
test_destroy_releases_pending_history :: proc(t: ^testing.T) {
	// The test runner reports leaks, so leaving undo steps and an
	// undone change behind checks that destroy frees all of them.
	f: Fixture
	setup(t, &f)
	edit(t, &f.d, f.first, "One", PERSON)
	edit(t, &f.d, f.second, "Two", PEER)
	edit(t, &f.d, f.first, "Three", AGENT)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	deck.destroy(&f.d)
	testing.expect(t, mem.check_zero_ptr(&f.d, size_of(f.d)))
}

@(test)
test_observers_register_in_order_and_detach :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {FIRST, SECOND}), deck.Error.None)
	defer deck.destroy(&d)
	order := first_two(&d)
	found, _ := deck.find_title(&d, order[0], deck.ROLE_TITLE)
	first := found.object.id

	recorders: [deck.MAX_OBSERVERS + 1]Recorder
	testing.expect(t, !deck.add_observer(&d, nil))
	for i in 0 ..< deck.MAX_OBSERVERS {
		testing.expect(t, deck.add_observer(&d, record, &recorders[i]))
	}
	testing.expect(t, !deck.add_observer(&d, record, &recorders[deck.MAX_OBSERVERS]))

	edit(t, &d, first, "One", PERSON)
	for i in 0 ..< deck.MAX_OBSERVERS {
		testing.expect_value(t, recorders[i].count, 1)
	}

	// The same callback is told apart by its user data.
	testing.expect(t, deck.remove_observer(&d, record, &recorders[1]))
	testing.expect(t, !deck.remove_observer(&d, record, &recorders[1]))
	edit(t, &d, first, "Two", PERSON)
	testing.expect_value(t, recorders[0].count, 2)
	testing.expect_value(t, recorders[1].count, 1)
	testing.expect_value(t, recorders[2].count, 2)
	testing.expect_value(t, recorders[3].count, 2)

	// The freed slot is reusable.
	testing.expect(t, deck.add_observer(&d, record, &recorders[deck.MAX_OBSERVERS]))
	edit(t, &d, first, "Three", PERSON)
	testing.expect_value(t, recorders[deck.MAX_OBSERVERS].count, 1)
	testing.expect_value(t, recorders[deck.MAX_OBSERVERS].seen[0].revision, dagda.Revision(3))
}

// first_two is the order of a two-slide deck as a value that can be
// kept and compared.
first_two :: proc(d: ^deck.Deck) -> [deck.SLIDE_COUNT]deck.Slide_Id {
	order, _ := deck.slide_order(d)
	return {order[0], order[1]}
}
