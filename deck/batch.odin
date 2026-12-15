package deck

import "core:hash"

// Batches (#78): several history entries that their author undoes and
// redoes as one step. Accepting part of an agent's plan applies each kept
// change through its ordinary edit, then seals the entries those edits
// added into one batch, so one Ctrl+Z takes the whole acceptance back.
//
// A batch is a tag on ordinary history and redo entries; there is no
// second log. undo and redo below act on a whole batch, or on one entry
// when the author's latest entry has no batch, exactly as undo_step and
// redo_step do. A batch is atomic both ways: when any of its entries
// cannot be undone (someone else has changed that object since), the
// entries already undone are redone and the result reports the conflict,
// leaving the deck as it was.

//
// Font families a batch named for the first time are taken out of the
// deck's font table again when the whole batch is undone and nothing else
// uses them, so the undo leaves the deck exactly as it was, saved bytes
// included; redoing the batch puts them back.

Batch_Mark :: struct {
	history: int,
	fonts:   u8,
}

// The families a batch added to the font table, while it is undone.
Batch_Fonts :: struct {
	batch:   u64,
	before:  u8,
	tail:    [dynamic]Family_Name,
	dropped: bool,
}

// batch_mark is where a batch starts: pass it to batch_seal after the
// batch's edits.
batch_mark :: proc(d: ^Deck) -> Batch_Mark {
	return {history = len(d.history), fonts = d.fonts.count}
}

// batch_seal gives every entry of author's added to history since mark a
// new batch ID and returns it, or 0 when there were none. One entry still
// gets an ID, so the change is known as one acceptance.
//
// With join, the entries join that batch instead, when it is the last
// thing in the history before mark: nothing has happened since, so the two
// are still one step (accepting a plan's changes one by one).
batch_seal :: proc(d: ^Deck, mark: Batch_Mark, author: Author_Id, join: u64 = 0) -> u64 {
	if mark.history < 0 || mark.history >= len(d.history) { return 0 }
	id: u64
	if join != 0 && mark.history > 0 && d.history[mark.history - 1].batch == join && d.history[mark.history - 1].actor.author == author {
		id = join
	} else {
		d.batch_cursor += 1
		id = d.batch_cursor
	}
	for &change in d.history[mark.history:] {
		if change.actor.author == author { change.batch = id }
	}
	if d.fonts.count > mark.fonts && batch_fonts(d, id) == nil {
		d.batch_fonts.allocator = d.allocator
		append(&d.batch_fonts, Batch_Fonts{batch = id, before = mark.fonts})
	}
	return id
}

free_batch_fonts :: proc(d: ^Deck) {
	for r in d.batch_fonts { delete(r.tail) }
	delete(d.batch_fonts)
	d.batch_fonts = nil
}

@(private = "file")
batch_fonts :: proc(d: ^Deck, batch: u64) -> ^Batch_Fonts {
	for &r in d.batch_fonts { if r.batch == batch { return &r } }
	return nil
}

// drop_fonts takes a fully undone batch's new families out of the table
// when no saved part of the deck still names them.
@(private = "file")
drop_fonts :: proc(d: ^Deck, batch: u64) {
	r := batch_fonts(d, batch)
	if r == nil || r.dropped || d.fonts.count <= r.before || d.fonts.default_family > r.before { return }
	count := d.fonts.count
	d.fonts.count = r.before
	// The reader refuses a document that names a family past the table's
	// end, so a saved copy that reads back uses none of them.
	data, err := save_snapshot(d, context.temp_allocator)
	in_use := err != .None
	if !in_use {
		at := len(data) - FORMAT_CHECKSUM_SIZE
		put_u32(data, at, hash.crc32(data[:at]))
		_, perr := parse_v10(data, .On_Use)
		in_use = perr != .None
		delete(data, context.temp_allocator)
	}
	if in_use { d.fonts.count = count; return }
	r.tail.allocator = d.allocator
	clear(&r.tail)
	if _, e := append(&r.tail, ..d.fonts.names[r.before:count]); e != nil {
		d.fonts.count = count
		return
	}
	for &name in d.fonts.names[r.before:count] { name = {} }
	r.dropped = true
}

// restore_fonts puts a batch's families back before it is redone. They
// must come back at the same places, so the table may not have grown since.
@(private = "file")
restore_fonts :: proc(d: ^Deck, batch: u64) -> bool {
	r := batch_fonts(d, batch)
	if r == nil || !r.dropped { return true }
	if d.fonts.count != r.before || int(r.before) + len(r.tail) > MAX_FAMILIES { return false }
	copy(d.fonts.names[r.before:], r.tail[:])
	d.fonts.count = r.before + u8(len(r.tail))
	r.dropped = false
	return true
}

@(private = "file")
latest_change :: proc(d: ^Deck, author: Author_Id) -> int {
	#reverse for change, i in d.history {
		if change.actor.author == author { return i }
	}
	return -1
}

@(private = "file")
latest_redo :: proc(d: ^Deck, author: Author_Id) -> int {
	#reverse for entry, i in d.redo {
		if entry.actor.author == author { return i }
	}
	return -1
}

// undo reverts actor.author's latest change, or the whole batch it belongs
// to, as one step. See undo_step for one change and its rules.
undo :: proc(d: ^Deck, actor: Actor) -> Undo_Result {
	at := latest_change(d, actor.author)
	if at < 0 || d.history[at].batch == 0 { return undo_step(d, actor) }
	batch := d.history[at].batch
	res: Undo_Result
	done := 0
	for {
		at = latest_change(d, actor.author)
		if at < 0 || d.history[at].batch != batch { break }
		before := len(d.redo)
		step := undo_step(d, actor)
		if step.err != .None {
			// Put back what this undo had already taken back.
			for _ in 0 ..< done {
				was := len(d.history)
				if redo_step(d, actor).err != .None { break }
				if len(d.history) > was { d.history[len(d.history) - 1].batch = batch }
			}
			return step
		}
		if len(d.redo) > before { d.redo[len(d.redo) - 1].batch = batch }
		if res.restored_slide == 0 { res.restored_slide = step.restored_slide }
		res.object, res.revision = step.object, step.revision
		done += 1
	}
	drop_fonts(d, batch)
	return res
}

// redo reapplies actor.author's latest undone change, or the whole batch
// it belongs to, as one step. See redo_step for one change and its rules.
redo :: proc(d: ^Deck, actor: Actor) -> Redo_Result {
	at := latest_redo(d, actor.author)
	if at < 0 || d.redo[at].batch == 0 { return redo_step(d, actor) }
	batch := d.redo[at].batch
	if !restore_fonts(d, batch) { return {err = .Redo_Conflict, object = d.redo[at].object} }
	res: Redo_Result
	done := 0
	for {
		at = latest_redo(d, actor.author)
		if at < 0 || d.redo[at].batch != batch { break }
		before := len(d.history)
		step := redo_step(d, actor)
		if step.err != .None {
			for _ in 0 ..< done {
				was := len(d.redo)
				if undo_step(d, actor).err != .None { break }
				if len(d.redo) > was { d.redo[len(d.redo) - 1].batch = batch }
			}
			drop_fonts(d, batch)
			return step
		}
		if len(d.history) > before { d.history[len(d.history) - 1].batch = batch }
		if res.restored_slide == 0 { res.restored_slide = step.restored_slide }
		res.object, res.revision = step.object, step.revision
		done += 1
	}
	return res
}

// undo_steps is how many steps can still be undone across all authors:
// a batch counts once.
undo_steps :: proc(d: ^Deck) -> int {
	n := 0
	for change, i in d.history {
		if change.batch != 0 {
			counted := false
			for earlier in d.history[:i] {
				if earlier.batch == change.batch { counted = true; break }
			}
			if counted { continue }
		}
		n += 1
	}
	return n
}
