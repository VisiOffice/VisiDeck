package deck

// Comment threads (#90).
//
// A thread hangs on one of three anchors: a slide, an object on a slide
// (a placeholder, shape or text box), or a byte range of an object's text.
// It holds one or more plain-text messages: the first is the comment, the
// rest are replies. It can be resolved, which records who resolved it and
// when, and reopened. The shape follows VisiWrite's threads, so the wire
// format matches across the suite: a thread is {id, anchor, messages:
// [{id, author, text}], resolved}, here with the author's display name,
// creation and edit times and who resolved it added.
//
// Identity. Thread and message IDs come from one sequence that starts at 1
// and only grows. It is saved with the threads, so an ID is never handed out
// twice in a document, across deletes, undo or reopening.
//
// People. Each message names its author by a stable user ID (1 to 64 ASCII
// letters, digits, '-' or '_') and a display name. Only a message's author
// may edit or delete it; those checks compare the stable ID. Deleting a
// whole thread, resolving and reopening are open to anyone the caller lets
// act: the hosted session checks roles before calling in.
//
// Time. The deck never reads a clock. Callers pass the time, in
// milliseconds since 1970-01-01 UTC, so the same calls give the same
// document natively, in the browser and on the server.
//
// Undo. Every add, reply, edit, delete, resolve and reopen is one step in
// the acting author's undo history, like any other edit. A step stores the
// thread as it was before and after it. Undo and redo apply only while the
// thread is still exactly as the step left it (anchor aside), so undoing
// never throws away someone else's reply, edit or resolve: it reports
// Undo_Conflict instead, as other edits do.
//
// Anchors under edits.
//
//   - Deleting the anchored object or slide detaches the thread; it is not
//     removed. comment_attached reports false and the thread is listed by
//     detached_comments instead of comments_on_slide. Undoing the delete
//     brings the object back with its ID and the thread is attached again.
//     A thread saved while detached is saved as orphaned and stays orphaned
//     after reopening, even if a later object takes the old ID.
//   - A text range is carried through every change to its text, from any
//     source (typing, replace, undo, redo, a peer): text inserted strictly
//     inside the range joins it; text inserted at either edge does not;
//     deleted text leaves it; when all of it goes, the range collapses to
//     an empty range where it was and the thread stays. When the text
//     returns to a state it had before (an undo, typically), the range
//     returns to what it was in that state.
//   - Duplicating a slide, copying, pasting or duplicating objects never
//     copies threads: the copies have new IDs and no thread names them.
//   - Moving or resizing an object, or reordering slides, does not touch
//     its threads.

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:unicode/utf8"
import "dagda:dagda"

MAX_COMMENT_TEXT_LEN :: 10_000
MAX_COMMENT_AUTHOR_ID_LEN :: 64
MAX_COMMENT_AUTHOR_NAME_LEN :: 256
MAX_COMMENT_THREADS :: 4096
MAX_COMMENT_MESSAGES :: 1000
// How many earlier text states a range remembers, so an undo that restores
// one of them restores the range too.
COMMENT_MEMO :: 16

Comment_Id :: distinct u64

Comment_Anchor_Kind :: enum u8 {
	Slide,
	Object,
	Text,
}

// object is zero for a slide anchor. start and end are UTF-8 byte offsets
// into the object's text, for a text anchor only; start == end once all of
// the anchored text has been deleted.
Comment_Anchor :: struct {
	kind:       Comment_Anchor_Kind,
	slide:      Slide_Id,
	object:     dagda.Object_Id,
	start, end: int,
}

// A person as a comment names them: a stable user ID for ownership checks
// and the name to show.
Comment_Person :: struct {
	id:   string,
	name: string,
}

// created and edited are milliseconds since 1970-01-01 UTC; edited is 0
// until the text is edited.
Comment_Message :: struct {
	id:      Comment_Id,
	author:  Comment_Person,
	created: i64,
	edited:  i64,
	text:    string,
}

Anchor_Memo :: struct {
	hash:       u64,
	length:     int,
	start, end: int,
}

// What a text range was last carried against: the object's text then, and
// the ranges it had in recent text states.
Anchor_Carry :: struct {
	seen:       []u8,
	memo:       [COMMENT_MEMO]Anchor_Memo,
	memo_count: int,
	memo_next:  int,
}

// The deck owns every string in a thread. Returned threads are borrowed:
// they stay valid until the next change of any kind, load or destroy.
Comment_Thread :: struct {
	id:          Comment_Id,
	anchor:      Comment_Anchor,
	messages:    [dynamic]Comment_Message, // [0] is the comment, then replies
	resolved:    bool,
	resolved_by: Comment_Person,
	resolved_at: i64,
	// Detached when saved, so never attached again (see the file comment).
	orphaned:    bool,
	carry:       Anchor_Carry,
}

Comments :: struct {
	threads: [dynamic]Comment_Thread, // ascending ID
	next_id: Comment_Id,              // the next ID to hand out, at least 1
}

// One undoable comment step: the thread before and after it, nil where it
// did not exist. The change owns both.
Comment_Change :: struct {
	thread:        Comment_Id,
	before, after: ^Comment_Thread,
}

// --- Validation ---

// check_comment_text accepts 1..MAX_COMMENT_TEXT_LEN bytes of valid UTF-8
// with no carriage return. Line feeds separate paragraphs.
check_comment_text :: proc(text: string) -> Error {
	if len(text) == 0 { return .Empty_Comment }
	if len(text) > MAX_COMMENT_TEXT_LEN { return .Comment_Too_Long }
	if !utf8.valid_string(text) || strings.index_byte(text, '\r') >= 0 { return .Invalid_Text }
	return .None
}

// valid_comment_person checks a person. A stable ID is 1..64 ASCII letters,
// digits, '-' or '_' (empty is allowed only for stored, imported comments
// with allow_anonymous); a name is up to 256 bytes of single-line UTF-8.
valid_comment_person :: proc(p: Comment_Person, allow_anonymous := false) -> bool {
	if len(p.id) == 0 && !allow_anonymous { return false }
	if len(p.id) > MAX_COMMENT_AUTHOR_ID_LEN { return false }
	for c in transmute([]u8)p.id {
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_'
		if !ok { return false }
	}
	if len(p.name) > MAX_COMMENT_AUTHOR_NAME_LEN || !utf8.valid_string(p.name) { return false }
	for r in p.name {
		if r < 0x20 || (r >= 0x7F && r <= 0x9F) { return false }
	}
	return true
}

// --- Ownership helpers ---

@(private = "file")
clone_string :: proc(s: string, alloc: mem.Allocator) -> (string, bool) {
	if len(s) == 0 { return "", true }
	out, err := strings.clone(s, alloc)
	return out, err == nil
}

@(private = "file")
free_person :: proc(p: Comment_Person, alloc: mem.Allocator) {
	delete(p.id, alloc)
	delete(p.name, alloc)
}

@(private = "file")
clone_person :: proc(p: Comment_Person, alloc: mem.Allocator) -> (out: Comment_Person, ok: bool) {
	out.id = clone_string(p.id, alloc) or_return
	name, nok := clone_string(p.name, alloc)
	if !nok {
		delete(out.id, alloc)
		return {}, false
	}
	out.name = name
	return out, true
}

@(private = "file")
free_message :: proc(m: Comment_Message, alloc: mem.Allocator) {
	free_person(m.author, alloc)
	delete(m.text, alloc)
}

@(private = "file")
clone_message :: proc(m: Comment_Message, alloc: mem.Allocator) -> (out: Comment_Message, ok: bool) {
	out = m
	out.author = clone_person(m.author, alloc) or_return
	text, tok := clone_string(m.text, alloc)
	if !tok {
		free_person(out.author, alloc)
		return {}, false
	}
	out.text = text
	return out, true
}

@(private = "file")
free_messages :: proc(list: ^[dynamic]Comment_Message, alloc: mem.Allocator) {
	for m in list { free_message(m, alloc) }
	delete(list^)
	list^ = nil
}

@(private = "file")
clone_messages :: proc(src: []Comment_Message, alloc: mem.Allocator, extra := 0) -> (out: [dynamic]Comment_Message, ok: bool) {
	out.allocator = alloc
	if reserve(&out, len(src) + extra) != nil {
		delete(out)
		return nil, false
	}
	for m in src {
		c, cok := clone_message(m, alloc)
		if !cok {
			free_messages(&out, alloc)
			return nil, false
		}
		append(&out, c)
	}
	return out, true
}

free_comment_thread :: proc(th: ^Comment_Thread, alloc: mem.Allocator) {
	free_messages(&th.messages, alloc)
	free_person(th.resolved_by, alloc)
	delete(th.carry.seen, alloc)
	th^ = {}
}

// clone_comment_thread deep-copies a thread with its anchor and carry state.
clone_comment_thread :: proc(th: ^Comment_Thread, alloc: mem.Allocator) -> (out: Comment_Thread, ok: bool) {
	out = th^
	out.messages = nil
	out.resolved_by = {}
	out.carry.seen = nil
	msgs, mok := clone_messages(th.messages[:], alloc)
	if !mok { return {}, false }
	out.messages = msgs
	by, bok := clone_person(th.resolved_by, alloc)
	if !bok {
		free_messages(&out.messages, alloc)
		return {}, false
	}
	out.resolved_by = by
	if len(th.carry.seen) > 0 {
		seen, serr := clone_bytes(th.carry.seen, alloc)
		if serr != .None {
			free_comment_thread(&out, alloc)
			return {}, false
		}
		out.carry.seen = seen
	}
	return out, true
}

@(private = "file")
new_thread_copy :: proc(th: ^Comment_Thread, alloc: mem.Allocator) -> ^Comment_Thread {
	copy, ok := clone_comment_thread(th, alloc)
	if !ok { return nil }
	p, err := new(Comment_Thread, alloc)
	if err != nil {
		free_comment_thread(&copy, alloc)
		return nil
	}
	p^ = copy
	return p
}

@(private = "file")
free_thread_copy :: proc(p: ^Comment_Thread, alloc: mem.Allocator) {
	if p == nil { return }
	free_comment_thread(p, alloc)
	free(p, alloc)
}

free_comment_change :: proc(c: Comment_Change, alloc: mem.Allocator) {
	free_thread_copy(c.before, alloc)
	free_thread_copy(c.after, alloc)
}

// free_comments releases every thread. The deck's next ID is kept.
free_comments :: proc(c: ^Comments, alloc: mem.Allocator) {
	for &th in c.threads { free_comment_thread(&th, alloc) }
	delete(c.threads)
	c.threads = nil
}

// --- Reading ---

// comment_threads is every thread in ascending ID order, attached or not.
comment_threads :: proc(d: ^Deck) -> []Comment_Thread {
	return d.comments.threads[:]
}

// comment_thread finds a thread by ID, or nil.
comment_thread :: proc(d: ^Deck, id: Comment_Id) -> ^Comment_Thread {
	i := thread_index(d, id)
	return i < 0 ? nil : &d.comments.threads[i]
}

@(private = "file")
thread_index :: proc(d: ^Deck, id: Comment_Id) -> int {
	if id == 0 { return -1 }
	lo, hi := 0, len(d.comments.threads)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if d.comments.threads[mid].id < id { lo = mid + 1 } else { hi = mid }
	}
	if lo < len(d.comments.threads) && d.comments.threads[lo].id == id { return lo }
	return -1
}

// comment_message finds a message of a thread by ID, with its index.
comment_message :: proc(th: ^Comment_Thread, id: Comment_Id) -> (^Comment_Message, int) {
	if th == nil || id == 0 { return nil, -1 }
	for &m, i in th.messages {
		if m.id == id { return &m, i }
	}
	return nil, -1
}

// anchor_field is the text an anchor names, for a text anchor whose object
// is on its slide, or nil.
anchor_field :: proc(d: ^Deck, a: Comment_Anchor) -> ^Field {
	if a.kind != .Text || !anchor_object_live(d, a) { return nil }
	_, f := text_field_by_id(d, a.object)
	if f == nil || f.info.role == ROLE_NOTES { return nil }
	return f
}

@(private = "file")
anchor_object_live :: proc(d: ^Deck, a: Comment_Anchor) -> bool {
	s := slide_by_id(d, a.slide)
	if s == nil { return false }
	if a.kind == .Slide { return true }
	name, _ := object_meta(s, a.object)
	return name != nil && layer_index(s, a.object) >= 0 && layer_visible(s, a.object)
}

// comment_attached reports whether a thread's slide, object or text is in
// the deck: false once it has been deleted, and always for an orphan.
comment_attached :: proc(d: ^Deck, th: ^Comment_Thread) -> bool {
	if th == nil || th.orphaned { return false }
	if th.anchor.kind == .Text { return anchor_field(d, th.anchor) != nil }
	return anchor_object_live(d, th.anchor)
}

// comments_on_slide writes the IDs of the attached threads on a slide (on
// the slide itself, its objects or their text), in ascending ID order, and
// returns how many there are, which may be more than len(out).
comments_on_slide :: proc(d: ^Deck, slide: Slide_Id, out: []Comment_Id) -> int {
	n := 0
	for &th in d.comments.threads {
		if th.anchor.slide != slide || !comment_attached(d, &th) { continue }
		if n < len(out) { out[n] = th.id }
		n += 1
	}
	return n
}

// comments_on_object is comments_on_slide for one object and its text.
comments_on_object :: proc(d: ^Deck, object: dagda.Object_Id, out: []Comment_Id) -> int {
	n := 0
	for &th in d.comments.threads {
		if th.anchor.kind == .Slide || th.anchor.object != object || !comment_attached(d, &th) { continue }
		if n < len(out) { out[n] = th.id }
		n += 1
	}
	return n
}

// detached_comments lists the threads whose slide or object is gone, and
// orphans, the same way.
detached_comments :: proc(d: ^Deck, out: []Comment_Id) -> int {
	n := 0
	for &th in d.comments.threads {
		if comment_attached(d, &th) { continue }
		if n < len(out) { out[n] = th.id }
		n += 1
	}
	return n
}

// open_comment_count counts attached, unresolved threads on a slide; with
// slide 0, in the whole deck.
open_comment_count :: proc(d: ^Deck, slide: Slide_Id = 0) -> int {
	n := 0
	for &th in d.comments.threads {
		if th.resolved || (slide != 0 && th.anchor.slide != slide) || !comment_attached(d, &th) { continue }
		n += 1
	}
	return n
}

// --- Changing ---

// add_comment starts a thread on an anchor with its first message. For an
// object or text anchor, slide may be 0 and is then found. A text anchor
// names a non-empty range on character boundaries.
add_comment :: proc(d: ^Deck, anchor: Comment_Anchor, text: string, who: Comment_Person, now: i64, actor: Actor) -> (id: Comment_Id, err: Error) {
	check_comment_text(text) or_return
	if !valid_comment_person(who) { return 0, .Invalid_Author }
	a := anchor
	if a.kind != .Slide && a.slide == 0 {
		if s := object_slide(d, a.object); s != nil { a.slide = s.id }
	}
	if a.kind == .Slide { a.object, a.start, a.end = 0, 0, 0 }
	if a.kind == .Object { a.start, a.end = 0, 0 }
	if a.kind > .Text { return 0, .Unknown_Object }
	if a.kind == .Slide && slide_by_id(d, a.slide) == nil { return 0, .Unknown_Slide }
	if a.kind != .Slide && !anchor_object_live(d, a) { return 0, .Unknown_Object }
	field: ^Field
	if a.kind == .Text {
		field = anchor_field(d, a)
		if field == nil { return 0, .Unknown_Object }
		t := string(field.text)
		if a.start < 0 || a.start >= a.end || a.end > len(t) ||
		   dagda.clamp_grapheme_boundary(t, a.start) != a.start || dagda.clamp_grapheme_boundary(t, a.end) != a.end {
			return 0, .Invalid_Position
		}
	}
	if len(d.comments.threads) >= MAX_COMMENT_THREADS { return 0, .Deck_Full }
	if d.comments.next_id == 0 { d.comments.next_id = 1 }
	if u64(d.comments.next_id) > max(u64) - 2 { return 0, .Deck_Full }

	alloc := d.allocator
	th := Comment_Thread{id = d.comments.next_id, anchor = a}
	th.messages.allocator = alloc
	if reserve(&th.messages, 1) != nil { return 0, .Alloc_Failed }
	msg := Comment_Message{id = th.id + 1, author = who, created = now, text = text}
	owned, ok := clone_message(msg, alloc)
	if !ok {
		delete(th.messages)
		return 0, .Alloc_Failed
	}
	append(&th.messages, owned)
	if field != nil {
		seen, serr := clone_bytes(field.text, alloc)
		if serr != .None {
			free_comment_thread(&th, alloc)
			return 0, .Alloc_Failed
		}
		th.carry.seen = seen
		remember_range(&th)
	}
	after := new_thread_copy(&th, alloc)
	free_comment_thread(&th, alloc)
	if after == nil { return 0, .Alloc_Failed }
	err = commit_comment_change(d, {thread = after.id, after = after}, actor)
	if err != .None {
		free_thread_copy(after, alloc)
		return 0, err
	}
	d.comments.next_id += 2
	return after.id, .None
}

// reply_comment adds a reply at the end of a thread.
reply_comment :: proc(d: ^Deck, thread: Comment_Id, text: string, who: Comment_Person, now: i64, actor: Actor) -> (id: Comment_Id, err: Error) {
	check_comment_text(text) or_return
	if !valid_comment_person(who) { return 0, .Invalid_Author }
	cur := comment_thread(d, thread)
	if cur == nil { return 0, .Unknown_Comment }
	if len(cur.messages) >= MAX_COMMENT_MESSAGES { return 0, .Deck_Full }
	if d.comments.next_id == 0 { d.comments.next_id = 1 }
	if u64(d.comments.next_id) == max(u64) { return 0, .Deck_Full }
	before, after := begin_comment_change(d, cur) or_return
	msg, ok := clone_message({id = d.comments.next_id, author = who, created = now, text = text}, d.allocator)
	if !ok { return 0, abandon_comment_change(d, before, after) }
	append(&after.messages, msg) // begin_comment_change reserved room
	err = commit_comment_change(d, {thread = thread, before = before, after = after}, actor)
	if err != .None {
		abandon_comment_change(d, before, after)
		return 0, err
	}
	id = d.comments.next_id
	d.comments.next_id += 1
	return id, .None
}

// edit_comment replaces the text of one of who's own messages. The same
// text again changes nothing.
edit_comment :: proc(d: ^Deck, thread, message: Comment_Id, text: string, who: Comment_Person, now: i64, actor: Actor) -> Error {
	check_comment_text(text) or_return
	cur := comment_thread(d, thread)
	if cur == nil { return .Unknown_Comment }
	m, at := comment_message(cur, message)
	if m == nil { return .Unknown_Comment }
	if m.author.id != who.id || len(who.id) == 0 { return .Not_Comment_Author }
	if m.text == text { return .None }
	before, after := begin_comment_change(d, cur) or_return
	new_text, ok := clone_string(text, d.allocator)
	if !ok { return abandon_comment_change(d, before, after) }
	delete(after.messages[at].text, d.allocator)
	after.messages[at].text = new_text
	after.messages[at].edited = now
	return finish_comment_change(d, thread, before, after, actor)
}

// delete_comment removes one of who's own messages. Deleting a thread's last
// message removes the thread.
delete_comment :: proc(d: ^Deck, thread, message: Comment_Id, who: Comment_Person, actor: Actor) -> Error {
	cur := comment_thread(d, thread)
	if cur == nil { return .Unknown_Comment }
	m, at := comment_message(cur, message)
	if m == nil { return .Unknown_Comment }
	if m.author.id != who.id || len(who.id) == 0 { return .Not_Comment_Author }
	if len(cur.messages) == 1 { return delete_comment_thread(d, thread, actor) }
	before, after := begin_comment_change(d, cur) or_return
	free_message(after.messages[at], d.allocator)
	ordered_remove(&after.messages, at)
	return finish_comment_change(d, thread, before, after, actor)
}

// delete_comment_thread removes a thread with all its replies.
delete_comment_thread :: proc(d: ^Deck, thread: Comment_Id, actor: Actor) -> Error {
	cur := comment_thread(d, thread)
	if cur == nil { return .Unknown_Comment }
	before := new_thread_copy(cur, d.allocator)
	if before == nil { return .Alloc_Failed }
	if err := commit_comment_change(d, {thread = thread, before = before}, actor); err != .None {
		free_thread_copy(before, d.allocator)
		return err
	}
	return .None
}

// resolve_comment marks a thread resolved by who at now. A resolved thread
// is left as it is.
resolve_comment :: proc(d: ^Deck, thread: Comment_Id, who: Comment_Person, now: i64, actor: Actor) -> Error {
	if !valid_comment_person(who) { return .Invalid_Author }
	cur := comment_thread(d, thread)
	if cur == nil { return .Unknown_Comment }
	if cur.resolved { return .None }
	before, after := begin_comment_change(d, cur) or_return
	by, ok := clone_person(who, d.allocator)
	if !ok { return abandon_comment_change(d, before, after) }
	free_person(after.resolved_by, d.allocator)
	after.resolved, after.resolved_by, after.resolved_at = true, by, now
	return finish_comment_change(d, thread, before, after, actor)
}

// reopen_comment clears a thread's resolved mark.
reopen_comment :: proc(d: ^Deck, thread: Comment_Id, actor: Actor) -> Error {
	cur := comment_thread(d, thread)
	if cur == nil { return .Unknown_Comment }
	if !cur.resolved { return .None }
	before, after := begin_comment_change(d, cur) or_return
	free_person(after.resolved_by, d.allocator)
	after.resolved, after.resolved_by, after.resolved_at = false, {}, 0
	return finish_comment_change(d, thread, before, after, actor)
}

@(private = "file")
begin_comment_change :: proc(d: ^Deck, cur: ^Comment_Thread) -> (before, after: ^Comment_Thread, err: Error) {
	before = new_thread_copy(cur, d.allocator)
	if before == nil { return nil, nil, .Alloc_Failed }
	after = new_thread_copy(cur, d.allocator)
	if after == nil {
		free_thread_copy(before, d.allocator)
		return nil, nil, .Alloc_Failed
	}
	if reserve(&after.messages, len(after.messages) + 1) != nil {
		free_thread_copy(before, d.allocator)
		free_thread_copy(after, d.allocator)
		return nil, nil, .Alloc_Failed
	}
	return before, after, .None
}

@(private = "file")
abandon_comment_change :: proc(d: ^Deck, before, after: ^Comment_Thread) -> Error {
	free_thread_copy(before, d.allocator)
	free_thread_copy(after, d.allocator)
	return .Alloc_Failed
}

@(private = "file")
finish_comment_change :: proc(d: ^Deck, thread: Comment_Id, before, after: ^Comment_Thread, actor: Actor) -> Error {
	err := commit_comment_change(d, {thread = thread, before = before, after = after}, actor)
	if err != .None {
		free_thread_copy(before, d.allocator)
		free_thread_copy(after, d.allocator)
	}
	return err
}

// commit_comment_change applies a new change and records it. On error
// nothing changed and the caller still owns the change.
@(private = "file")
commit_comment_change :: proc(d: ^Deck, c: Comment_Change, actor: Actor) -> Error {
	if reserve(&d.history, len(d.history) + 1) != nil || !reserve_undo_entry(d) { return .Alloc_Failed }
	if !apply_comment_side(d, c, true) { return .Alloc_Failed }
	clear_redo(d, actor.author)
	record_comment(d, c, actor, .Comment)
	return .None
}

@(private = "file")
record_comment :: proc(d: ^Deck, c: Comment_Change, actor: Actor, kind: Change_Kind) {
	d.revision += 1
	if kind == .Undo {
		append(&d.redo, Redo_Entry{kind = .Comment, actor = actor, comment = c})
	} else {
		append(&d.history, Change{kind = .Comment, actor = actor, comment = c,
			before_revision = d.revision - 1, after_revision = d.revision})
	}
	slide: Slide_Id
	if c.after != nil { slide = c.after.anchor.slide } else if c.before != nil { slide = c.before.anchor.slide }
	notify(d, {kind = kind, actor = actor, deck_revision = d.revision, slide = slide})
}

// apply_comment_side makes the deck hold one side of a change. It allocates
// everything before changing anything and reports false if it could not.
@(private = "file")
apply_comment_side :: proc(d: ^Deck, c: Comment_Change, to_after: bool) -> bool {
	target := to_after ? c.after : c.before
	at := thread_index(d, c.thread)
	alloc := d.allocator
	if target == nil {
		if at >= 0 {
			free_comment_thread(&d.comments.threads[at], alloc)
			ordered_remove(&d.comments.threads, at)
		}
		return true
	}
	if at < 0 {
		if d.comments.threads.allocator.procedure == nil { d.comments.threads.allocator = alloc }
		if reserve(&d.comments.threads, len(d.comments.threads) + 1) != nil { return false }
		copy, ok := clone_comment_thread(target, alloc)
		if !ok { return false }
		pos := 0
		for pos < len(d.comments.threads) && d.comments.threads[pos].id < copy.id { pos += 1 }
		inject_at(&d.comments.threads, pos, copy)
		return true
	}
	// The thread stays; its messages and resolved state change, its anchor
	// is carried as it is.
	msgs, ok := clone_messages(target.messages[:], alloc)
	if !ok { return false }
	by, bok := clone_person(target.resolved_by, alloc)
	if !bok {
		free_messages(&msgs, alloc)
		return false
	}
	cur := &d.comments.threads[at]
	free_messages(&cur.messages, alloc)
	free_person(cur.resolved_by, alloc)
	cur.messages = msgs
	cur.resolved, cur.resolved_by, cur.resolved_at = target.resolved, by, target.resolved_at
	return true
}

// comment_content_equal compares what people wrote and did, not where the
// anchor has been carried.
@(private = "file")
comment_content_equal :: proc(a, b: ^Comment_Thread) -> bool {
	if a == nil || b == nil { return a == b }
	if a.id != b.id || a.resolved != b.resolved || a.resolved_at != b.resolved_at ||
	   a.resolved_by != b.resolved_by || len(a.messages) != len(b.messages) {
		return false
	}
	for m, i in a.messages {
		n := b.messages[i]
		if m.id != n.id || m.author != n.author || m.created != n.created || m.edited != n.edited || m.text != n.text {
			return false
		}
	}
	return true
}

replay_comment :: proc(d: ^Deck, index: int, actor: Actor, undoing: bool) -> Undo_Result {
	c := undoing ? d.history[index].comment : d.redo[index].comment
	// Undo starts from the change's result; redo from what it replaced.
	expected := undoing ? c.after : c.before
	if !comment_content_equal(comment_thread(d, c.thread), expected) {
		return {err = undoing ? .Undo_Conflict : .Redo_Conflict, revision = d.revision}
	}
	if !undoing && reserve(&d.history, len(d.history) + 1) != nil { return {err = .Alloc_Failed, revision = d.revision} }
	if !apply_comment_side(d, c, !undoing) { return {err = .Alloc_Failed, revision = d.revision} }
	if undoing {
		ordered_remove(&d.history, index)
		record_comment(d, c, actor, .Undo)
	} else {
		ordered_remove(&d.redo, index)
		record_comment(d, c, actor, .Redo)
	}
	return {revision = d.revision}
}

// --- Carrying text ranges ---

@(private = "file")
remember_range :: proc(th: ^Comment_Thread) {
	c := &th.carry
	c.memo[c.memo_next] = {hash = text_hash(c.seen), length = len(c.seen), start = th.anchor.start, end = th.anchor.end}
	c.memo_next = (c.memo_next + 1) % COMMENT_MEMO
	c.memo_count = min(c.memo_count + 1, COMMENT_MEMO)
}

@(private = "file")
continuation :: #force_inline proc(b: u8) -> bool { return b & 0xC0 == 0x80 }

// carry_range maps a range from old text to new text: see the file comment.
carry_range :: proc(old, new: string, start, end: int) -> (int, int) {
	n := min(len(old), len(new))
	p := 0
	for p < n && old[p] == new[p] { p += 1 }
	for p > 0 && ((p < len(old) && continuation(old[p])) || (p < len(new) && continuation(new[p]))) { p -= 1 }
	s := 0
	for s < n - p && old[len(old) - 1 - s] == new[len(new) - 1 - s] { s += 1 }
	for s > 0 && (continuation(old[len(old) - s]) || continuation(new[len(new) - s])) { s -= 1 }
	old_end, new_end := len(old) - s, len(new) - s
	delta := len(new) - len(old)
	ns, ne: int
	switch {
	case start >= old_end: ns = start + delta
	case start <= p:       ns = start
	case:                  ns = new_end
	}
	switch {
	case end <= p:       ne = end
	case end >= old_end: ne = end + delta
	case:                ne = p
	}
	if ns > ne { ns, ne = p, p }
	return ns, ne
}

// carry_comment_anchors brings every attached text range up to date with
// its object's current text. notify calls it before observers, so it runs
// once after every change, whatever made it.
carry_comment_anchors :: proc(d: ^Deck) {
	for &th in d.comments.threads {
		if th.anchor.kind != .Text || th.orphaned { continue }
		f := anchor_field(d, th.anchor)
		if f == nil { continue }
		if string(f.text) == string(th.carry.seen) { continue }
		seen, err := clone_bytes(f.text, d.allocator)
		if err != .None { continue } // try again after the next change
		h, length := text_hash(f.text), len(f.text)
		found := false
		for m in th.carry.memo[:th.carry.memo_count] {
			if m.hash == h && m.length == length && m.end <= length {
				th.anchor.start, th.anchor.end = m.start, m.end
				found = true
				break
			}
		}
		if !found {
			th.anchor.start, th.anchor.end = carry_range(string(th.carry.seen), string(f.text), th.anchor.start, th.anchor.end)
		}
		delete(th.carry.seen, d.allocator)
		th.carry.seen = seen
		if !found { remember_range(&th) }
	}
}

// settle_loaded_comments runs after a load: it orphans threads whose target
// is gone, clamps ranges to their text and starts carrying them.
settle_loaded_comments :: proc(d: ^Deck) {
	for &th in d.comments.threads {
		if !th.orphaned && !comment_attached(d, &th) { th.orphaned = true }
		if th.orphaned || th.anchor.kind != .Text { continue }
		f := anchor_field(d, th.anchor)
		t := string(f.text)
		th.anchor.end = dagda.clamp_grapheme_boundary(t, min(th.anchor.end, len(t)))
		th.anchor.start = dagda.clamp_grapheme_boundary(t, min(th.anchor.start, th.anchor.end))
		if seen, err := clone_bytes(f.text, d.allocator); err == .None {
			th.carry.seen = seen
			remember_range(&th)
		}
	}
}

// --- Wire format ---

// write_comment_thread_json writes one thread as JSON, the shape VisiWrite
// uses with Deck's anchor and the extra fields:
//
//	{"id":"3","anchor":{"kind":"text","slide":"1","object":"2","ranges":[["0","5"]]},
//	 "messages":[{"id":"4","author":"ann","author_name":"Ann","created":"1765...","text":"..."}],
//	 "resolved":true,"resolved_by":"bo","resolved_by_name":"Bo","resolved_at":"1765...",
//	 "attached":true}
//
// IDs, offsets and times are decimal strings. A collapsed text range has
// "ranges":[]; "edited" appears on edited messages only, and the resolved_*
// members on resolved threads only.
write_comment_thread_json :: proc(b: ^strings.Builder, d: ^Deck, th: ^Comment_Thread) {
	kinds := [Comment_Anchor_Kind]string{.Slide = "slide", .Object = "object", .Text = "text"}
	fmt.sbprintf(b, `{{"id":"%d","anchor":{{"kind":"%s","slide":"%d"`, u64(th.id), kinds[th.anchor.kind], u64(th.anchor.slide))
	if th.anchor.kind != .Slide { fmt.sbprintf(b, `,"object":"%d"`, u64(th.anchor.object)) }
	if th.anchor.kind == .Text {
		strings.write_string(b, `,"ranges":[`)
		if th.anchor.start < th.anchor.end { fmt.sbprintf(b, `["%d","%d"]`, th.anchor.start, th.anchor.end) }
		strings.write_byte(b, ']')
	}
	strings.write_string(b, `},"messages":[`)
	for m, i in th.messages {
		if i > 0 { strings.write_byte(b, ',') }
		fmt.sbprintf(b, `{{"id":"%d","author":`, u64(m.id))
		write_json_string(b, m.author.id)
		strings.write_string(b, `,"author_name":`)
		write_json_string(b, m.author.name)
		fmt.sbprintf(b, `,"created":"%d"`, m.created)
		if m.edited != 0 { fmt.sbprintf(b, `,"edited":"%d"`, m.edited) }
		strings.write_string(b, `,"text":`)
		write_json_string(b, m.text)
		strings.write_byte(b, '}')
	}
	fmt.sbprintf(b, `],"resolved":%v`, th.resolved)
	if th.resolved {
		strings.write_string(b, `,"resolved_by":`)
		write_json_string(b, th.resolved_by.id)
		strings.write_string(b, `,"resolved_by_name":`)
		write_json_string(b, th.resolved_by.name)
		fmt.sbprintf(b, `,"resolved_at":"%d"`, th.resolved_at)
	}
	fmt.sbprintf(b, `,"attached":%v}}`, comment_attached(d, th))
}

// comments_json writes the threads on one slide as a JSON array, or every
// thread with slide 0. Detached threads are included only with slide 0.
comments_json :: proc(b: ^strings.Builder, d: ^Deck, slide: Slide_Id = 0) {
	strings.write_byte(b, '[')
	first := true
	for &th in d.comments.threads {
		if slide != 0 && (th.anchor.slide != slide || !comment_attached(d, &th)) { continue }
		if !first { strings.write_byte(b, ',') }
		first = false
		write_comment_thread_json(b, d, &th)
	}
	strings.write_byte(b, ']')
}

@(private = "file")
write_json_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for r in s {
		switch r {
		case '"':  strings.write_string(b, `\"`)
		case '\\': strings.write_string(b, `\\`)
		case '\n': strings.write_string(b, `\n`)
		case '\t': strings.write_string(b, `\t`)
		case:
			if r < 0x20 || r == 0x2028 || r == 0x2029 {
				fmt.sbprintf(b, `\u%04x`, int(r))
			} else {
				strings.write_rune(b, r)
			}
		}
	}
	strings.write_byte(b, '"')
}
