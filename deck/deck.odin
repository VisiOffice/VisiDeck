// Package deck is VisiDeck's headless document model: an in-memory
// deck of slides, each owning one title. Canvas, outline and driver
// front ends are meant to call this one model; none of them lives
// here, and the package depends only on Dagda's core identity types.
//
// Size. A deck holds between MIN_SLIDES and MAX_SLIDES slides. init
// makes one of SLIDE_COUNT slides, add_slide appends one at a time, and
// nothing removes a slide.
//
// Identity. Every slide and every title gets an ID when it is created
// and keeps it for the deck's lifetime. Reordering slides changes their
// order and nothing else, and adding a slide changes no existing ID.
//
// Revisions. Each title carries its own revision, advanced by every
// real change to that title (commit or undo). A dagda.Action_Target
// names a title and the revision the caller last saw, so a proposal
// goes stale only when that same title changes. The deck also carries
// one revision advanced by every change of any kind, which gives
// observers a total order.
//
// History. Every real commit records who made it. Undo is per author:
// it reverts that author's most recent change, and refuses when the
// title has since been changed by anything else. An agent acting for
// an author passes that author's ID with Origin.Agent, so it shares
// the author's undo history while staying distinguishable.
//
// Structural changes, which are reordering slides and adding one, are
// not part of any author's undo history. Undo reverts renames only: it
// never moves a slide back and never removes one. See add_slide.
//
// Text ownership. The deck owns all committed text and all history
// text. Input strings are copied before a call returns and may be
// reused or freed immediately. Returned text is borrowed unless the
// type says otherwise (see Title_Snapshot and Preview).
//
// Threading. A deck is not synchronised. Call it from one thread.
package deck

import "core:mem"
import "core:unicode/utf8"
import "dagda:dagda"

// SLIDE_COUNT is how many slides init creates. MIN_SLIDES and MAX_SLIDES
// bound how many a deck can hold, in memory and in a saved document.
SLIDE_COUNT :: 2
MIN_SLIDES :: SLIDE_COUNT
MAX_SLIDES :: 4
MAX_OBSERVERS :: 4

// Semantic role of a slide's title, as reported in dagda.Object_Info.
ROLE_TITLE :: "slide.title"

Slide_Id :: distinct u64

// Author_Id says whose work a change is: the person or participant
// whose undo history it belongs to.
Author_Id :: distinct u64

// Origin says how a change was produced. It is independent of the
// author: a local agent renaming a title for the desktop author is
// that author's change with Origin.Agent.
Origin :: enum {
	Human,
	Agent,
}

Actor :: struct {
	author: Author_Id,
	origin: Origin,
}

Error :: enum {
	None,
	Unknown_Slide,
	Unknown_Role,
	Unknown_Object,
	Stale_Revision,
	Invalid_Text,
	Invalid_Position,
	Nothing_To_Undo,
	Undo_Conflict,
	Alloc_Failed,
	// The deck already holds MAX_SLIDES slides.
	Deck_Full,
}

Title :: struct {
	info:     dagda.Object_Info,
	revision: dagda.Revision,
	text:     []u8,
}

Slide :: struct {
	id:    Slide_Id,
	title: Title,
}

// One undoable commit. before is the title's text from before the
// commit, owned by the deck until the change is undone or the deck
// is destroyed.
Change :: struct {
	actor:           Actor,
	object:          dagda.Object_Id,
	before_revision: dagda.Revision,
	after_revision:  dagda.Revision,
	before:          []u8,
}

// Change_Info describes one history entry without exposing its text.
Change_Info :: struct {
	actor:           Actor,
	object:          dagda.Object_Id,
	before_revision: dagda.Revision,
	after_revision:  dagda.Revision,
}

Change_Kind :: enum {
	Commit,
	Undo,
	Reorder,
	Add_Slide,
}

// Borrowed view of one committed title. text points into the deck:
// it stays valid until the next successful commit or undo of that
// title, or destroy. Copy it to keep it longer. Reordering slides,
// adding a slide and changes to other titles do not invalidate it.
Title_Snapshot :: struct {
	slide:    Slide_Id,
	object:   dagda.Object_Info,
	revision: dagda.Revision,
	text:     string,
}

// One change, delivered to observers after it has been applied.
// actor is who made the change (for an undo, who asked for it).
// title is the changed title after the change, with the same
// borrowing rule as Title_Snapshot; it is zero for a reorder, which
// reports the moved slide in slide instead. For an added slide, slide
// is the new slide and title is its title.
Event :: struct {
	kind:          Change_Kind,
	deck_revision: dagda.Revision,
	actor:         Actor,
	slide:         Slide_Id,
	title:         Title_Snapshot,
}

// Observers are called synchronously, in registration order, exactly
// once per applied change. An observer must not call back into the
// deck to change it (commit, undo, move_slide, add_slide, add_observer,
// remove_observer, destroy).
Observer :: #type proc(user_data: rawptr, event: Event)

Observer_Slot :: struct {
	callback:  Observer,
	user_data: rawptr,
}

// Storage is owned by the deck from init until destroy. The first
// count entries of slides and of order are in use; a slide keeps its
// place in slides for the deck's lifetime, so a pointer to it stays
// good when another slide is added.
Deck :: struct {
	allocator: mem.Allocator,
	revision:  dagda.Revision,
	count:     int,
	slides:    [MAX_SLIDES]Slide,
	order:     [MAX_SLIDES]Slide_Id,
	history:   [dynamic]Change,
	observers: [MAX_OBSERVERS]Observer_Slot,
}

// An owned copy of proposed text for one title. It shares no storage
// with the deck or with the caller's input, and nothing in the deck
// refers to it: release it with preview_destroy when done. text is
// valid until then, whatever happens to the deck in between.
Preview :: struct {
	target:    dagda.Action_Target,
	text:      string,
	storage:   []u8,
	allocator: mem.Allocator,
}

// revision is the title's current revision after the call. On
// Stale_Revision that is the revision to inspect and retry against.
// It is zero when the object is unknown. changed is false for a
// rejected commit and for a commit of the text already there.
Commit_Result :: struct {
	err:      Error,
	revision: dagda.Revision,
	changed:  bool,
}

// object and revision name the title the undo applied to, or the
// title that blocked it on Undo_Conflict. Both are zero on
// Nothing_To_Undo.
Undo_Result :: struct {
	err:      Error,
	object:   dagda.Object_Id,
	revision: dagda.Revision,
}

clone_text :: proc(text: string, allocator: mem.Allocator) -> ([]u8, Error) {
	if !utf8.valid_string(text) {
		return nil, .Invalid_Text
	}
	storage, err := make([]u8, len(text), allocator)
	if err != nil {
		return nil, .Alloc_Failed
	}
	copy(storage, text)
	return storage, .None
}

// init builds a deck of SLIDE_COUNT slides in the given order, each
// with one title holding a copy of the matching string. Slide and
// title IDs are assigned here and never change. On failure nothing
// stays allocated and the deck is left zeroed.
init :: proc(deck: ^Deck, titles: [SLIDE_COUNT]string, allocator := context.allocator) -> Error {
	deck^ = {}
	texts: [SLIDE_COUNT][]u8
	for text, i in titles {
		storage, err := clone_text(text, allocator)
		if err != .None {
			for j in 0 ..< i {
				delete(texts[j], allocator)
			}
			return err
		}
		texts[i] = storage
	}
	deck.allocator = allocator
	deck.history = make([dynamic]Change, 0, 0, allocator)
	next_id: u64 = 1
	for i in 0 ..< SLIDE_COUNT {
		slide := &deck.slides[i]
		slide.id = Slide_Id(next_id)
		slide.title.info = {id = dagda.Object_Id(next_id + 1), role = ROLE_TITLE}
		slide.title.text = texts[i]
		deck.order[i] = slide.id
		next_id += 2
	}
	deck.count = SLIDE_COUNT
	return .None
}

destroy :: proc(deck: ^Deck) {
	for &slide in deck.slides {
		delete(slide.title.text, deck.allocator)
	}
	for change in deck.history {
		delete(change.before, deck.allocator)
	}
	delete(deck.history)
	deck^ = {}
}

slide_by_id :: proc(deck: ^Deck, id: Slide_Id) -> ^Slide {
	for &slide in deck.slides[:deck.count] {
		if slide.id == id {
			return &slide
		}
	}
	return nil
}

slide_by_title :: proc(deck: ^Deck, id: dagda.Object_Id) -> ^Slide {
	for &slide in deck.slides[:deck.count] {
		if slide.title.info.id == id {
			return &slide
		}
	}
	return nil
}

snapshot_of :: proc(slide: ^Slide) -> Title_Snapshot {
	return {
		slide = slide.id,
		object = slide.title.info,
		revision = slide.title.revision,
		text = string(slide.title.text),
	}
}

notify :: proc(deck: ^Deck, event: Event) {
	for slot in deck.observers {
		if slot.callback != nil {
			slot.callback(slot.user_data, event)
		}
	}
}

// add_observer registers a callback and reports false when all
// MAX_OBSERVERS slots are taken or the callback is nil.
add_observer :: proc(deck: ^Deck, callback: Observer, user_data: rawptr = nil) -> bool {
	if callback == nil {
		return false
	}
	for &slot in deck.observers {
		if slot.callback == nil {
			slot = {callback = callback, user_data = user_data}
			return true
		}
	}
	return false
}

// remove_observer removes the first registration matching both the
// callback and its user_data, keeping the order of the rest.
remove_observer :: proc(deck: ^Deck, callback: Observer, user_data: rawptr = nil) -> bool {
	for i in 0 ..< MAX_OBSERVERS {
		slot := deck.observers[i]
		if slot.callback != callback || slot.user_data != user_data {
			continue
		}
		for j in i ..< MAX_OBSERVERS - 1 {
			deck.observers[j] = deck.observers[j + 1]
		}
		deck.observers[MAX_OBSERVERS - 1] = {}
		return true
	}
	return false
}

// slide_count is how many slides the deck holds.
slide_count :: proc(deck: ^Deck) -> int {
	return deck.count
}

// slide_order returns the slide IDs in presentation order, by value:
// the first count entries of order are the deck's slides and the rest
// are zero. Being a copy, it is the order as it was when taken, whatever
// is moved or added afterwards.
slide_order :: proc(deck: ^Deck) -> (order: [MAX_SLIDES]Slide_Id, count: int) {
	return deck.order, deck.count
}

// id_in_use reports whether a slide or a title has this ID. Slide IDs
// and title IDs share one space.
id_in_use :: proc(deck: ^Deck, id: u64) -> bool {
	for slide in deck.slides[:deck.count] {
		if u64(slide.id) == id || u64(slide.title.info.id) == id {
			return true
		}
	}
	return false
}

// ids_in_use writes every slide and title ID of the deck into ids and
// returns how many there are.
ids_in_use :: proc(deck: ^Deck, ids: ^[2 * MAX_SLIDES]u64) -> (n: int) {
	for slide in deck.slides[:deck.count] {
		ids[n] = u64(slide.id)
		ids[n + 1] = u64(slide.title.info.id)
		n += 2
	}
	return
}

// fresh_ids_among picks two IDs that are not among used, neither of
// them zero. They are the two after the highest. A loaded deck can hold
// IDs so high that there are not two after them; then they are the two
// lowest IDs not in use, which fills gaps. used holds at most
// 2 * MAX_SLIDES IDs, so that search is short and cannot fail.
fresh_ids_among :: proc(used: []u64) -> (slide: u64, title: u64) {
	highest: u64
	for id in used {
		highest = max(highest, id)
	}
	if highest <= max(u64) - 2 {
		return highest + 1, highest + 2
	}
	found: [2]u64
	n := 0
	search: for id := u64(1); n < 2; id += 1 {
		for other in used {
			if other == id {
				continue search
			}
		}
		found[n] = id
		n += 1
	}
	return found[0], found[1]
}

// fresh_ids is the slide ID and title ID the next add_slide gives out.
fresh_ids :: proc(deck: ^Deck) -> (slide: u64, title: u64) {
	used: [2 * MAX_SLIDES]u64
	return fresh_ids_among(used[:ids_in_use(deck, &used)])
}

// upcoming_title_ids is the title ID each further add_slide will give
// out, in order, until the deck is full: one entry per slide the deck
// still has room for, none when it is full or was never opened. The
// deck is not changed.
//
// A caller that draws its own elements beside the deck's titles, in one
// ID space, uses this to keep clear of the IDs titles will take. The
// list holds until the deck is loaded over: adding a slide removes the
// first entry and leaves the rest as they were.
upcoming_title_ids :: proc(deck: ^Deck) -> (titles: [MAX_SLIDES]dagda.Object_Id, count: int) {
	if deck.count == 0 {
		return
	}
	used: [2 * MAX_SLIDES]u64
	n := ids_in_use(deck, &used)
	for deck.count + count < MAX_SLIDES {
		slide, title := fresh_ids_among(used[:n])
		used[n] = slide
		used[n + 1] = title
		n += 2
		titles[count] = dagda.Object_Id(title)
		count += 1
	}
	return
}

// add_slide appends a slide after the last one, with one title holding
// a copy of the given text, and returns a snapshot of that title. The
// snapshot's slide and object.id are the new slide's and title's IDs,
// which they keep for the deck's lifetime, and target_of(snapshot) is
// ready to rename the title.
//
// Nothing that existed before is touched: every slide and title keeps
// its ID, every title keeps its text and revision, the order of the
// existing slides is the same, and the undo history is as it was. A
// target, snapshot or preview taken before the add is exactly as valid
// afterwards.
//
// Like a reorder, an add is a structural change. It advances the deck
// revision by one and emits one Add_Slide event. The new title starts
// at that new deck revision, which is higher than any revision this
// deck has reported, so a target left over from an earlier document
// that happens to name the new title's ID is stale, never accepted.
//
// Undo. An add is not part of any author's undo history, so
// history_len does not change and undo never removes the slide: an
// author's undo goes on reverting that author's renames, of old titles
// and of the new one. A rename of the new title can be undone back to
// the text it was added with, and no further.
//
// The new IDs are ones no slide or title of the deck uses; see
// fresh_ids. On an error (Deck_Full at MAX_SLIDES or for a deck that is
// not open, Invalid_Text, Alloc_Failed) nothing has changed and no
// event is emitted.
add_slide :: proc(deck: ^Deck, title: string, actor: Actor) -> (added: Title_Snapshot, err: Error) {
	// A zeroed deck has no allocator and room for nothing.
	if deck.count >= MAX_SLIDES || deck.allocator.procedure == nil {
		return {}, .Deck_Full
	}
	text := clone_text(title, deck.allocator) or_return
	// Nothing below can fail.
	slide_id, title_id := fresh_ids(deck)
	deck.revision += 1
	slide := &deck.slides[deck.count]
	slide^ = {
		id = Slide_Id(slide_id),
		title = {info = {id = dagda.Object_Id(title_id), role = ROLE_TITLE}, revision = deck.revision, text = text},
	}
	deck.order[deck.count] = slide.id
	deck.count += 1
	added = snapshot_of(slide)
	notify(deck, Event{kind = .Add_Slide, deck_revision = deck.revision, actor = actor, slide = slide.id, title = added})
	return added, .None
}

// move_slide puts a slide at a zero-based position, shifting the
// slides in between. Titles, their revisions and the undo history
// are untouched, so targets taken before the move stay valid. Moving
// a slide to where it already is changes nothing and emits no event.
// A reorder is not part of any author's undo history.
move_slide :: proc(deck: ^Deck, slide: Slide_Id, index: int, actor: Actor) -> Error {
	from := -1
	for id, i in deck.order[:deck.count] {
		if id == slide {
			from = i
			break
		}
	}
	if from < 0 {
		return .Unknown_Slide
	}
	if index < 0 || index >= deck.count {
		return .Invalid_Position
	}
	if from == index {
		return .None
	}
	step := index > from ? 1 : -1
	for i := from; i != index; i += step {
		deck.order[i] = deck.order[i + step]
	}
	deck.order[index] = slide
	deck.revision += 1
	notify(deck, Event{kind = .Reorder, deck_revision = deck.revision, actor = actor, slide = slide})
	return .None
}

// find_title discovers a title by the slide that owns it and its
// semantic role. The returned snapshot borrows the deck's text.
find_title :: proc(deck: ^Deck, slide: Slide_Id, role: string) -> (Title_Snapshot, Error) {
	owner := slide_by_id(deck, slide)
	if owner == nil {
		return {}, .Unknown_Slide
	}
	objects := [1]dagda.Object_Info{owner.title.info}
	ids: [1]dagda.Object_Id
	if written, _ := dagda.find_by_role(objects[:], role, ids[:]); written == 0 {
		return {}, .Unknown_Role
	}
	return snapshot_of(owner), .None
}

// snapshot re-reads a title by an ID discovered earlier.
snapshot :: proc(deck: ^Deck, id: dagda.Object_Id) -> (Title_Snapshot, Error) {
	owner := slide_by_title(deck, id)
	if owner == nil {
		return {}, .Unknown_Object
	}
	return snapshot_of(owner), .None
}

// target_of turns a snapshot into the target for a proposal based on
// what that snapshot showed.
target_of :: proc(snap: Title_Snapshot) -> dagda.Action_Target {
	return {id = snap.object.id, base_revision = snap.revision}
}

// resolve finds the title a target names and checks the target with
// dagda.check_target. The title is nil only for Unknown_Object.
resolve :: proc(deck: ^Deck, target: dagda.Action_Target) -> (^Title, Error) {
	owner := slide_by_title(deck, target.id)
	if owner == nil {
		return nil, .Unknown_Object
	}
	title := &owner.title
	switch dagda.check_target(target, title.info, title.revision) {
	case .None:
		return title, .None
	case .Unknown_Object:
		return nil, .Unknown_Object
	case .Stale_Revision:
		return title, .Stale_Revision
	}
	return title, .None
}

// preview checks the target and returns an owned copy of the
// proposed text. The deck, its revisions, its history and its
// observers are not touched, and the deck keeps no record of the
// preview: discarding it is preview_destroy and nothing else.
// revision is the title's current revision, as in Commit_Result.
preview :: proc(deck: ^Deck, target: dagda.Action_Target, new_text: string) -> (p: Preview, revision: dagda.Revision, err: Error) {
	title, check := resolve(deck, target)
	if title == nil {
		return {}, 0, check
	}
	if check != .None {
		return {}, title.revision, check
	}
	storage, clone_err := clone_text(new_text, deck.allocator)
	if clone_err != .None {
		return {}, title.revision, clone_err
	}
	p = Preview{target = target, text = string(storage), storage = storage, allocator = deck.allocator}
	return p, title.revision, .None
}

preview_destroy :: proc(p: ^Preview) {
	delete(p.storage, p.allocator)
	p^ = {}
}

// commit applies a revision-checked rename on behalf of actor. A
// rejected commit (unknown object, stale revision, invalid UTF-8,
// failed allocation) leaves text, revisions, history and observers
// untouched. Committing the text already there succeeds without
// advancing a revision, recording history or emitting an event.
commit :: proc(deck: ^Deck, target: dagda.Action_Target, new_text: string, actor: Actor) -> Commit_Result {
	title, check := resolve(deck, target)
	if title == nil {
		return {err = check}
	}
	if check != .None {
		return {err = check, revision = title.revision}
	}
	if !utf8.valid_string(new_text) {
		return {err = .Invalid_Text, revision = title.revision}
	}
	if new_text == string(title.text) {
		return {revision = title.revision}
	}
	storage, clone_err := clone_text(new_text, deck.allocator)
	if clone_err != .None {
		return {err = clone_err, revision = title.revision}
	}
	// Make room for the history entry before changing anything, so a
	// failed allocation cannot leave a commit without its undo step.
	if len(deck.history) == cap(deck.history) {
		if reserve(&deck.history, max(8, 2 * cap(deck.history))) != nil {
			delete(storage, deck.allocator)
			return {err = .Alloc_Failed, revision = title.revision}
		}
	}
	append(
		&deck.history,
		Change {
			actor = actor,
			object = title.info.id,
			before_revision = title.revision,
			after_revision = title.revision + 1,
			before = title.text,
		},
	)
	title.text = storage
	title.revision += 1
	deck.revision += 1
	owner := slide_by_title(deck, title.info.id)
	notify(deck, Event{kind = .Commit, deck_revision = deck.revision, actor = actor, slide = owner.id, title = snapshot_of(owner)})
	return {revision = title.revision, changed = true}
}

// undo reverts the most recent change still in history that belongs
// to actor.author, whatever its origin, and advances the title's
// revision. Changes by other authors, to this or any other title,
// are never reverted by it.
//
// The undo is refused with Undo_Conflict, changing nothing, when the
// title is no longer in the state that change left it in: someone
// else has changed it since, and restoring the old text would
// overwrite their work. The refused change stays in history and
// becomes undoable again if the later change is itself undone.
//
// actor.origin records who asked for the undo in the emitted event.
undo :: proc(deck: ^Deck, actor: Actor) -> Undo_Result {
	index := -1
	#reverse for change, i in deck.history {
		if change.actor.author == actor.author {
			index = i
			break
		}
	}
	if index < 0 {
		return {err = .Nothing_To_Undo}
	}
	change := deck.history[index]
	owner := slide_by_title(deck, change.object)
	title := &owner.title
	expected := dagda.Action_Target{id = change.object, base_revision = change.after_revision}
	if dagda.check_target(expected, title.info, title.revision) != .None {
		return {err = .Undo_Conflict, object = change.object, revision = title.revision}
	}
	delete(title.text, deck.allocator)
	title.text = change.before
	title.revision += 1
	deck.revision += 1
	ordered_remove(&deck.history, index)
	// The title now holds exactly what the preceding change to it
	// produced, under a new revision. Point that change at the new
	// revision so its author can still undo it.
	for &earlier in deck.history {
		if earlier.object == change.object && earlier.after_revision == change.before_revision {
			earlier.after_revision = title.revision
		}
	}
	notify(deck, Event{kind = .Undo, deck_revision = deck.revision, actor = actor, slide = owner.id, title = snapshot_of(owner)})
	return {object = change.object, revision = title.revision}
}

// history_len is the number of changes that can still be undone,
// across all authors.
history_len :: proc(deck: ^Deck) -> int {
	return len(deck.history)
}

// history_at describes one undoable change, oldest first.
history_at :: proc(deck: ^Deck, index: int) -> (Change_Info, bool) {
	if index < 0 || index >= len(deck.history) {
		return {}, false
	}
	change := deck.history[index]
	return {
			actor = change.actor,
			object = change.object,
			before_revision = change.before_revision,
			after_revision = change.after_revision,
		},
		true
}
