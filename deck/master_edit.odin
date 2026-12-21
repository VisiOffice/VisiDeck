package deck

import "core:mem"
import "dagda:dagda"

// Slide Master editing (#40, format v10 slice 10). Every edit of a master or
// one of its layouts is one per-author undo step that holds the whole master
// as it was on the other side of the change: commit swaps a changed copy in
// and keeps the old master, undo and redo swap the two back. A master is a
// few kilobytes, so a step costs little, and one mechanism covers layouts,
// placeholders, art, text styles, backgrounds and themes alike.
//
// The live master's revision names its state: a commit stamps the deck's new
// revision on it, and undo and redo bring back a copy that keeps its own.
// Undo applies only while the master is still as the change left it; redo
// only while it is still as the undo left it. Neither may take away a layout
// that a slide, or a deleted slide undo can bring back, still uses.
//
// Deleting a layout moves the slides that use it to another layout in the
// same step, keeping their content as a layout switch does (Master_Slide_Step).
//
// A slide placeholder without its own rectangle draws where its layout, or
// failing that the master, puts it. The slide keeps a copy of that rectangle
// in its field, which sync_master_slides refreshes after every master change.

// Master_Slide_Step is one slide's move to another layout inside a master change.
Master_Slide_Step :: struct {
	slide:  Slide_Id,
	change: Layout_Change,
}

// Master_Change owns other, the master on the other side of the change,
// and the slides' layout changes; free_master_change releases them.
Master_Change :: struct {
	master: Master_Id,
	other:  Master,
	steps:  [dynamic]Master_Slide_Step,
}

free_master_change :: proc(c: Master_Change, alloc: mem.Allocator) {
	free_master(c.other, alloc)
	for st in c.steps { free_layout_change(st.change, alloc) }
	delete(c.steps)
}

// Master_Object_Kind says what a master or layout object is.
Master_Object_Kind :: enum u8 {
	None,
	Master,
	Layout,
	Placeholder,
	Art,
}

// Master_Object locates an object of a master: the master itself, one of
// its layouts, a placeholder or an art object of the master (layout = -1)
// or of a layout.
Master_Object :: struct {
	kind:   Master_Object_Kind,
	master: int,
	layout: int, // -1 for the master itself
	index:  int, // placeholder or art index
}

// Text_Style_Edit changes one level of a text style. A nil field is left as
// it is; family names a font, interned in the deck's font table ("" puts
// the level back to inheriting its font).
Text_Style_Edit :: struct {
	family:    Maybe(string),
	size:      Maybe(u16), // hundredths of a point, 0 = inherit
	ink:       Maybe(u32), // 0 = inherit
	bold:      Maybe(bool),
	italic:    Maybe(bool),
	underline: Maybe(bool),
	strikethrough: Maybe(bool),
}

// --- Lookup ---

master_index :: proc(d: ^Deck, id: Master_Id) -> int {
	for &m, i in d.masters { if m.id == id { return i } }
	return -1
}

art_object_id :: proc(art: ^Art_Object) -> dagda.Object_Id {
	return art.kind == .Shape ? art.shape.id : art.box.field.info.id
}

// locate_in_master finds id in master m: the master, a layout, or a
// placeholder or art object of either.
locate_in_master :: proc(m: ^Master, id: u64) -> (obj: Master_Object) {
	if id == 0 { return }
	obj.layout = -1
	if u64(m.id) == id { obj.kind = .Master; return }
	for &ph, i in m.placeholders {
		if u64(ph.id) == id { obj.kind, obj.index = .Placeholder, i; return }
	}
	for &art, i in m.art {
		if u64(art_object_id(&art)) == id { obj.kind, obj.index = .Art, i; return }
	}
	for &l, li in m.layouts {
		obj.layout = li
		if u64(l.id) == id { obj.kind = .Layout; return }
		for &ph, i in l.placeholders {
			if u64(ph.id) == id { obj.kind, obj.index = .Placeholder, i; return }
		}
		for &art, i in l.art {
			if u64(art_object_id(&art)) == id { obj.kind, obj.index = .Art, i; return }
		}
	}
	return {}
}

// locate_master_object finds a master, layout, master or layout placeholder,
// or art object anywhere in the deck.
locate_master_object :: proc(d: ^Deck, id: u64) -> Master_Object {
	for &m, i in d.masters {
		obj := locate_in_master(&m, id)
		if obj.kind != .None {
			obj.master = i
			return obj
		}
	}
	return {}
}

// master_object_revision is the revision a driver edits a master object at:
// its master's, which every edit inside the master advances.
master_object_revision :: proc(d: ^Deck, id: u64) -> (dagda.Revision, bool) {
	obj := locate_master_object(d, id)
	if obj.kind == .None { return 0, false }
	return d.masters[obj.master].revision, true
}

// layout_users counts the live slides on a layout.
layout_users :: proc(d: ^Deck, id: Layout_Id) -> int {
	n := 0
	for sid in d.order[:d.count] {
		if s := slide_by_id(d, sid); s != nil && s.layout_id == id { n += 1 }
	}
	return n
}

// --- Cloning and comparison ---

@(private = "file")
clone_art_object :: proc(art: Art_Object, alloc: mem.Allocator) -> (out: Art_Object, err: Error) {
	out.kind = art.kind
	switch art.kind {
	case .Shape:
		out.shape = clone_shape(art.shape, alloc) or_return
	case .Text_Box:
		box := art.box
		out.box = clone_box(&box, alloc) or_return
	}
	return out, .None
}

@(private = "file")
clone_art_list :: proc(dst: ^[dynamic]Art_Object, src: []Art_Object, alloc: mem.Allocator) -> Error {
	dst.allocator = alloc
	if reserve(dst, len(src)) != nil { return .Alloc_Failed }
	for art in src {
		c := clone_art_object(art, alloc) or_return
		append(dst, c)
	}
	return .None
}

clone_layout :: proc(l: ^Layout, alloc: mem.Allocator) -> (out: Layout, err: Error) {
	out = l^
	out.placeholders, out.art, out.unknown_ext = nil, nil, nil
	out.placeholders.allocator = alloc
	out.art.allocator = alloc
	ok := false
	defer if !ok { free_layout(out, alloc); out = {} }
	if reserve(&out.placeholders, len(l.placeholders)) != nil { return {}, .Alloc_Failed }
	for ph in l.placeholders {
		c := ph
		c.unknown_ext = clone_bytes(ph.unknown_ext, alloc) or_return
		append(&out.placeholders, c)
	}
	clone_art_list(&out.art, l.art[:], alloc) or_return
	out.unknown_ext = clone_bytes(l.unknown_ext, alloc) or_return
	ok = true
	return out, .None
}

clone_master :: proc(m: ^Master, alloc: mem.Allocator) -> (out: Master, err: Error) {
	out = m^
	out.placeholders, out.art, out.layouts, out.unknown_ext = nil, nil, nil, nil
	out.placeholders.allocator = alloc
	out.art.allocator = alloc
	out.layouts.allocator = alloc
	ok := false
	defer if !ok { free_master(out, alloc); out = {} }
	if reserve(&out.placeholders, len(m.placeholders)) != nil || reserve(&out.layouts, len(m.layouts)) != nil {
		return {}, .Alloc_Failed
	}
	for ph in m.placeholders {
		c := ph
		c.prompt_text, c.unknown_ext = nil, nil
		prompt, perr := clone_bytes(ph.prompt_text, alloc)
		if perr != .None { return {}, perr }
		ext, eerr := clone_bytes(ph.unknown_ext, alloc)
		if eerr != .None { delete(prompt, alloc); return {}, eerr }
		c.prompt_text, c.unknown_ext = prompt, ext
		append(&out.placeholders, c)
	}
	clone_art_list(&out.art, m.art[:], alloc) or_return
	for &l in m.layouts {
		c := clone_layout(&l, alloc) or_return
		append(&out.layouts, c)
	}
	out.unknown_ext = clone_bytes(m.unknown_ext, alloc) or_return
	ok = true
	return out, .None
}

// masters_same reports whether two masters save the same bytes.
masters_same :: proc(a, b: ^Master, alloc: mem.Allocator) -> bool {
	ea, oka := master_encoding(a, alloc)
	defer delete(ea, alloc)
	eb, okb := master_encoding(b, alloc)
	defer delete(eb, alloc)
	return oka && okb && string(ea) == string(eb)
}

// --- IDs ---

@(private = "file")
MASTER_BAND_END :: u64(1) << 48

@(private = "file")
master_band_high :: proc(m: ^Master, high: ^u64) {
	note :: proc(id: u64, high: ^u64) {
		if id >= MASTER_ID_START && id < MASTER_BAND_END { high^ = max(high^, id) }
	}
	note(u64(m.id), high)
	for ph in m.placeholders { note(u64(ph.id), high) }
	for &art in m.art { note(u64(art_object_id(&art)), high) }
	for &l in m.layouts {
		note(u64(l.id), high)
		for ph in l.placeholders { note(u64(ph.id), high) }
		for &art in l.art { note(u64(art_object_id(&art)), high) }
	}
}

@(private = "file")
master_id_taken :: proc(d: ^Deck, work: ^Master, id: u64) -> bool {
	if id == 0 || master_has_id(work, id) || id_in_use(d, id) || d.shape_ids[id] || d.retired_ids[id] { return true }
	for &c in d.history { if c.kind == .Master && master_has_id(&c.master.other, id) { return true } }
	for &e in d.redo { if e.kind == .Master && master_has_id(&e.master.other, id) { return true } }
	return false
}

// fresh_master_object_id is an ID in the master band that nothing in the
// deck, its history or work uses: one past the highest such ID, or the
// lowest free one when the band's top is taken.
fresh_master_object_id :: proc(d: ^Deck, work: ^Master) -> dagda.Object_Id {
	high := MASTER_ID_START - 1
	for &m in d.masters { master_band_high(&m, &high) }
	master_band_high(work, &high)
	for &c in d.history { if c.kind == .Master { master_band_high(&c.master.other, &high) } }
	for &e in d.redo { if e.kind == .Master { master_band_high(&e.master.other, &high) } }
	id := high + 1
	if id >= MASTER_BAND_END { id = MASTER_ID_START }
	for master_id_taken(d, work, id) { id += 1 }
	return dagda.Object_Id(id)
}

// --- Slides that inherit ---

// sync_slide_rects refreshes the rectangle each of a slide's placeholders
// without one of its own takes from its layout and master.
sync_slide_rects :: proc(d: ^Deck, s: ^Slide) {
	m, l := find_layout(d, s.layout_id)
	if l == nil { return }
	sw, sh := slide_dimensions(d)
	for &ph, k in s.placeholders {
		if ph.has_rect || !placeholder_shown(&ph, k) { continue }
		ph.field.rect = clamp_rect_to_slide(layout_placeholder_rect(m, l, ph.kind, ph.index), sw, sh)
	}
}

// sync_master_slides refreshes the inherited rectangles of every slide on
// one of master m's layouts.
sync_master_slides :: proc(d: ^Deck, m: ^Master) {
	for sid in d.order[:d.count] {
		s := slide_by_id(d, sid)
		if s == nil { continue }
		if owner, _ := find_layout(d, s.layout_id); owner == m { sync_slide_rects(d, s) }
	}
}

// --- Committing and replaying ---

@(private = "file")
begin_master :: proc(d: ^Deck, id: u64) -> (work: Master, obj: Master_Object, err: Error) {
	obj = locate_master_object(d, id)
	if obj.kind == .None { return {}, {}, .Unknown_Object }
	work, err = clone_master(&d.masters[obj.master], d.allocator)
	return
}

// commit_master puts work in the place of master at, as one undo step that
// also takes steps' slides to their new layouts. It takes ownership of
// work and steps whatever happens. With apply false it only checks.
@(private = "file")
commit_master :: proc(d: ^Deck, at: int, work: ^Master, actor: Actor, steps: []Master_Slide_Step = nil, picture: []u8 = nil, apply := true) -> Commit_Result {
	release :: proc(d: ^Deck, work: ^Master, steps: []Master_Slide_Step) {
		free_master(work^, d.allocator)
		work^ = {}
		for st in steps { free_layout_change(st.change, d.allocator) }
	}
	live := &d.masters[at]
	if !apply || (len(steps) == 0 && masters_same(live, work, d.allocator)) {
		release(d, work, steps)
		return {revision = live.revision}
	}
	change := Master_Change{master = live.id}
	change.steps.allocator = d.allocator
	if reserve(&d.history, len(d.history) + 1) != nil || !reserve_undo_entry(d) || reserve(&change.steps, len(steps)) != nil {
		delete(change.steps)
		release(d, work, steps)
		return {err = .Alloc_Failed}
	}
	append(&change.steps, ..steps)
	// Dropping redo can release pictures; a new one is not referenced yet.
	clear_redo(d, actor.author)
	if len(picture) > 0 {
		hash := picture_hash(picture)
		if existing := picture_by_hash(d, hash); existing != nil {
			if existing.validation == .Pending { existing.validation = .Verified }
		} else {
			d.pictures.allocator = d.allocator
			data, e := make([]u8, len(picture), d.allocator)
			if e != nil || reserve(&d.pictures, len(d.pictures) + 1) != nil {
				delete(data, d.allocator)
				free_master_change(change, d.allocator)
				free_master(work^, d.allocator)
				work^ = {}
				return {err = .Alloc_Failed}
			}
			copy(data, picture)
			append(&d.pictures, Picture{hash = hash, bytes = data})
		}
	}
	d.revision += 1
	for &st in change.steps {
		s := slide_by_id(d, st.slide)
		switch_layout_side(d, s, &st.change, .Commit)
		s.layer_revision = d.revision
	}
	before := live.revision
	work.revision = d.revision
	change.other = live^
	live^ = work^
	work^ = {}
	settle_master(d, at)
	append(&d.history, Change{
		kind = .Master, actor = actor, object = dagda.Object_Id(live.id), master = change,
		before_revision = before, after_revision = live.revision,
	})
	notify(d, {kind = .Commit, actor = actor, deck_revision = d.revision})
	return {revision = live.revision, changed = true}
}

// commit_master_copy puts work, a changed clone of master at, in its place
// as one undo step (a slide size change's adapted masters, slide_size.odin).
// It takes ownership of work.
commit_master_copy :: proc(d: ^Deck, at: int, work: ^Master, actor: Actor) -> Commit_Result {
	return commit_master(d, at, work, actor)
}

// settle_master brings what follows a master into line after it changes:
// the deck's theme, for its first master, and inherited slide rectangles.
@(private = "file")
settle_master :: proc(d: ^Deck, at: int) {
	m := &d.masters[at]
	if at == 0 && m.theme_hint <= u8(Theme.Sand) { d.theme = Theme(m.theme_hint) }
	sync_master_slides(d, m)
}

// layout_in :: whether master m has a layout with this ID.
@(private = "file")
layout_in :: proc(m: ^Master, id: Layout_Id) -> bool {
	for &l in m.layouts { if l.id == id { return true } }
	return false
}

replay_master :: proc(d: ^Deck, index: int, actor: Actor, undoing: bool) -> Undo_Result {
	entry_object := undoing ? d.history[index].object : d.redo[index].object
	change := undoing ? d.history[index].master : d.redo[index].master
	conflict := Undo_Result{err = undoing ? .Undo_Conflict : .Redo_Conflict, object = entry_object, revision = d.revision}
	at := master_index(d, change.master)
	if at < 0 { return conflict }
	live := &d.masters[at]
	want := undoing ? d.history[index].after_revision : d.redo[index].expected_revision
	if live.revision != want { return conflict }
	// Every slide must still have its layout once the other master is in.
	moving :: proc(steps: []Master_Slide_Step, id: Slide_Id) -> bool {
		for st in steps { if st.slide == id { return true } }
		return false
	}
	for sid in d.order[:d.count] {
		s := slide_by_id(d, sid)
		if moving(change.steps[:], sid) { continue }
		if layout_in(live, s.layout_id) && !layout_in(&change.other, s.layout_id) { return conflict }
	}
	// A slide removed by an undone insert of the same author comes back only
	// by a redo that follows this change's own redo, so it does not block an
	// undo; any other removed slide could come back without its layout.
	held_for_redo :: proc(d: ^Deck, id: Slide_Id, author: Author_Id) -> bool {
		for &e in d.redo {
			if is_insert(e.kind) && Slide_Id(e.object) == id && e.actor.author == author { return true }
		}
		return false
	}
	for &removed in d.deleted {
		if undoing && held_for_redo(d, removed.slide.id, actor.author) { continue }
		if layout_in(live, removed.slide.layout_id) && !layout_in(&change.other, removed.slide.layout_id) { return conflict }
	}
	for &st in change.steps {
		s := slide_by_id(d, st.slide)
		if s == nil { return conflict }
		// The layout the step names lives in the other master on undo.
		if s.layout_id != (undoing ? st.change.after_layout : st.change.before_layout) { return conflict }
	}
	for &st in change.steps {
		s := slide_by_id(d, st.slide)
		if !prepare_layout_replay(d, s, &st.change, undoing) { return {err = .Alloc_Failed, object = entry_object} }
	}
	if undoing {
		ordered_remove(&d.history, index)
	} else {
		if reserve(&d.history, len(d.history) + 1) != nil { return {err = .Alloc_Failed, object = entry_object} }
		ordered_remove(&d.redo, index)
	}
	d.revision += 1
	kind := undoing ? Change_Kind.Undo : Change_Kind.Redo
	if undoing {
		#reverse for &st in change.steps {
			s := slide_by_id(d, st.slide)
			switch_layout_side(d, s, &st.change, kind)
			s.layer_revision = d.revision
		}
	} else {
		for &st in change.steps {
			s := slide_by_id(d, st.slide)
			switch_layout_side(d, s, &st.change, kind)
			s.layer_revision = d.revision
		}
	}
	shown := change.other
	change.other = live^
	live^ = shown
	settle_master(d, at)
	if undoing {
		append(&d.redo, Redo_Entry{kind = .Master, actor = actor, object = entry_object, master = change, expected_revision = live.revision})
	} else {
		append(&d.history, Change{kind = .Master, actor = actor, object = entry_object, master = change,
			before_revision = change.other.revision, after_revision = live.revision})
	}
	notify(d, {kind = kind, actor = actor, deck_revision = d.revision})
	return {object = entry_object, revision = live.revision}
}

// --- Layouts ---

@(private = "file")
new_layout_placeholder :: proc(d: ^Deck, work: ^Master, kind: Placeholder_Type, index: u32, rect: Box_Rect, has_rect: bool) -> Layout_Placeholder {
	return {id = fresh_master_object_id(d, work), revision = d.revision, kind = kind, index = index, has_rect = has_rect, rect = rect}
}

// add_layout adds a layout to the master that owner names (the master or
// one of its layouts), after the layout after (0 puts it last), titled
// name, with a title and the master's date, footer and slide-number
// placeholders, as PowerPoint's Insert Layout does. It returns the new
// layout's ID.
add_layout :: proc(d: ^Deck, owner: u64, name: string, actor: Actor, after: Layout_Id = 0, apply := true) -> (id: Layout_Id, res: Commit_Result) {
	label, named := name_from_string(name)
	if !named || len(name) == 0 { return 0, {err = .Invalid_Text} }
	work, obj, err := begin_master(d, owner)
	if err != .None { return 0, {err = err} }
	if obj.kind != .Master && obj.kind != .Layout { free_master(work, d.allocator); return 0, {err = .Unknown_Object} }
	if len(work.layouts) >= MAX_MASTER_LAYOUTS { free_master(work, d.allocator); return 0, {err = .Deck_Full, revision = d.masters[obj.master].revision} }
	at := len(work.layouts)
	if after != 0 {
		at = -1
		for &l, i in work.layouts { if l.id == after { at = i + 1 } }
		if at < 0 { free_master(work, d.allocator); return 0, {err = .Unknown_Object} }
	}
	l := Layout{id = Layout_Id(fresh_master_object_id(d, &work)), revision = d.revision, name = label, kind = .Custom, show_master_shapes = true}
	l.placeholders.allocator, l.art.allocator = d.allocator, d.allocator
	if reserve(&l.placeholders, 4) != nil || !insert_layout(&work, at, l) {
		free_layout(l, d.allocator)
		free_master(work, d.allocator)
		return 0, {err = .Alloc_Failed}
	}
	nl := &work.layouts[at]
	append(&nl.placeholders, new_layout_placeholder(d, &work, .Title, 0, {}, false))
	for spec in ([3]struct{kind: Placeholder_Type, index: u32}{{.Date, 10}, {.Footer, 11}, {.Slide_Number, 12}}) {
		append(&nl.placeholders, new_layout_placeholder(d, &work, spec.kind, spec.index, {}, false))
	}
	id = nl.id
	res = commit_master(d, obj.master, &work, actor, apply = apply)
	if !apply || res.err != .None { id = 0 }
	return
}

// duplicate_layout copies a layout, with new IDs for it and everything on
// it, right after the original, named "<name> Copy".
duplicate_layout :: proc(d: ^Deck, layout: Layout_Id, actor: Actor, apply := true) -> (id: Layout_Id, res: Commit_Result) {
	work, obj, err := begin_master(d, u64(layout))
	if err != .None { return 0, {err = err} }
	if obj.kind != .Layout { free_master(work, d.allocator); return 0, {err = .Unknown_Object} }
	if len(work.layouts) >= MAX_MASTER_LAYOUTS { free_master(work, d.allocator); return 0, {err = .Deck_Full, revision = d.masters[obj.master].revision} }
	c, cerr := clone_layout(&work.layouts[obj.layout], d.allocator)
	if cerr != .None { free_master(work, d.allocator); return 0, {err = cerr} }
	if !insert_layout(&work, obj.layout + 1, c) {
		free_layout(c, d.allocator)
		free_master(work, d.allocator)
		return 0, {err = .Alloc_Failed}
	}
	nl := &work.layouts[obj.layout + 1]
	// Fresh IDs, one at a time so each skips those given before it.
	nl.id = 0
	nl.id = Layout_Id(fresh_master_object_id(d, &work))
	for &ph in nl.placeholders { ph.id = 0 }
	for &ph in nl.placeholders { ph.id = fresh_master_object_id(d, &work) }
	for &art in nl.art {
		if art.kind == .Shape { art.shape.id = 0 } else { art.box.field.info.id = 0 }
	}
	for &art in nl.art {
		fresh := fresh_master_object_id(d, &work)
		if art.kind == .Shape { art.shape.id = fresh } else { art.box.field.info.id = fresh }
	}
	base := name_string(&nl.name)
	suffix := " Copy"
	keep := min(len(base), MAX_NAME_BYTES - len(suffix))
	for keep > 0 && keep < len(base) && (base[keep] & 0xC0) == 0x80 { keep -= 1 }
	buf: [MAX_NAME_BYTES]u8
	n := copy(buf[:], base[:keep])
	n += copy(buf[n:], suffix)
	nl.name, _ = name_from_string(string(buf[:n]))
	id = nl.id
	res = commit_master(d, obj.master, &work, actor, apply = apply)
	if !apply || res.err != .None { id = 0 }
	return
}

// rename_layout names a layout (1 to MAX_NAME_BYTES bytes of text without
// control characters).
rename_layout :: proc(d: ^Deck, layout: Layout_Id, name: string, actor: Actor, apply := true) -> Commit_Result {
	label, ok := name_from_string(name)
	if !ok || len(name) == 0 { return {err = .Invalid_Text} }
	work, obj, err := begin_master(d, u64(layout))
	if err != .None { return {err = err} }
	if obj.kind != .Layout { free_master(work, d.allocator); return {err = .Unknown_Object} }
	work.layouts[obj.layout].name = label
	return commit_master(d, obj.master, &work, actor, apply = apply)
}

// move_layout moves a layout to position to among its master's layouts.
move_layout :: proc(d: ^Deck, layout: Layout_Id, to: int, actor: Actor, apply := true) -> Commit_Result {
	work, obj, err := begin_master(d, u64(layout))
	if err != .None { return {err = err} }
	if obj.kind != .Layout { free_master(work, d.allocator); return {err = .Unknown_Object} }
	if to < 0 || to >= len(work.layouts) { free_master(work, d.allocator); return {err = .Invalid_Position, revision = d.masters[obj.master].revision} }
	l := work.layouts[obj.layout]
	ordered_remove(&work.layouts, obj.layout)
	insert_layout(&work, to, l) // within capacity: one was just removed
	return commit_master(d, obj.master, &work, actor, apply = apply)
}

@(private = "file")
insert_layout :: proc(m: ^Master, at: int, l: Layout) -> bool {
	ok, err := inject_at(&m.layouts, at, l)
	return ok && err == nil
}

// nearest_layout is the layout a deleted layout's slides go to by default:
// the one before it in its master, or else the one after.
nearest_layout :: proc(d: ^Deck, layout: Layout_Id) -> Layout_Id {
	obj := locate_master_object(d, u64(layout))
	if obj.kind != .Layout { return 0 }
	ls := d.masters[obj.master].layouts[:]
	if obj.layout > 0 { return ls[obj.layout - 1].id }
	if len(ls) > 1 { return ls[1].id }
	return 0
}

// delete_layout removes a layout. The slides that use it move to
// replacement (0 for nearest_layout) keeping their content, as a layout
// switch does, in the same undo step. A master keeps at least one layout.
delete_layout :: proc(d: ^Deck, layout: Layout_Id, actor: Actor, replacement: Layout_Id = 0, apply := true) -> Commit_Result {
	obj := locate_master_object(d, u64(layout))
	if obj.kind != .Layout { return {err = .Unknown_Object} }
	rev := d.masters[obj.master].revision
	if len(d.masters[obj.master].layouts) <= MIN_MASTER_LAYOUTS { return {err = .Last_Layout, revision = rev} }
	to := replacement != 0 ? replacement : nearest_layout(d, layout)
	if to == layout { return {err = .Invalid_Position, revision = rev} }
	if _, l := find_layout(d, to); l == nil { return {err = .Unknown_Object, revision = rev} }
	if !apply { return {revision = rev} }

	steps: [dynamic]Master_Slide_Step
	steps.allocator = d.allocator
	defer delete(steps)
	for sid in d.order[:d.count] {
		s := slide_by_id(d, sid)
		if s.layout_id != layout { continue }
		change, unchanged, perr := plan_layout_change(d, s, to)
		if perr == .None && !unchanged {
			if _, e := append(&steps, Master_Slide_Step{slide = sid, change = change}); e != nil {
				free_layout_change(change, d.allocator)
				perr = .Alloc_Failed
			}
		}
		if perr != .None {
			for st in steps { free_layout_change(st.change, d.allocator) }
			return {err = perr, revision = rev}
		}
		// A switch to another layout always changes the slide's layout ID,
		// so every slide on the layout has a step for undo to reverse.
		assert(!unchanged)
	}
	work, cerr := clone_master(&d.masters[obj.master], d.allocator)
	if cerr != .None {
		for st in steps { free_layout_change(st.change, d.allocator) }
		return {err = cerr, revision = rev}
	}
	free_layout(work.layouts[obj.layout], d.allocator)
	ordered_remove(&work.layouts, obj.layout)
	return commit_master(d, obj.master, &work, actor, steps[:])
}

// set_layout_show_master_shapes shows or hides the master's art on a layout.
set_layout_show_master_shapes :: proc(d: ^Deck, layout: Layout_Id, show: bool, actor: Actor, apply := true) -> Commit_Result {
	work, obj, err := begin_master(d, u64(layout))
	if err != .None { return {err = err} }
	if obj.kind != .Layout { free_master(work, d.allocator); return {err = .Unknown_Object} }
	work.layouts[obj.layout].show_master_shapes = show
	return commit_master(d, obj.master, &work, actor, apply = apply)
}

// --- Placeholders ---

// PLACEHOLDER_INDEX is the index a new placeholder of each kind asks for,
// as PowerPoint numbers them; a taken index steps up to a free one.
PLACEHOLDER_INDEX :: [Placeholder_Type]u32{.Title = 0, .Body = 1, .Subtitle = 1, .Object = 1, .Picture = 1, .Date = 10, .Footer = 11, .Slide_Number = 12}

// insert_placeholder adds a placeholder of kind to a master or layout
// (owner), at rect (a zero rect takes the kind's default place). A layout
// placeholder gets an index no other placeholder of the layout has; a
// master holds one placeholder of each kind. It returns the new ID.
insert_placeholder :: proc(d: ^Deck, owner: u64, kind: Placeholder_Type, rect: Box_Rect, actor: Actor, apply := true) -> (id: dagda.Object_Id, res: Commit_Result) {
	if u8(kind) > u8(Placeholder_Type.Slide_Number) { return 0, {err = .Invalid_Position} }
	work, obj, err := begin_master(d, owner)
	if err != .None { return 0, {err = err} }
	fail :: proc(d: ^Deck, work: ^Master, obj: Master_Object, err: Error) -> (dagda.Object_Id, Commit_Result) {
		free_master(work^, d.allocator)
		return 0, {err = err, revision = d.masters[obj.master].revision}
	}
	if obj.kind != .Master && obj.kind != .Layout { return fail(d, &work, obj, .Unknown_Object) }
	place := rect == {} ? default_placeholder_rect(kind) : rect
	if !valid_rect_for_deck(d, place) { return fail(d, &work, obj, .Invalid_Position) }
	indexes := PLACEHOLDER_INDEX
	index := indexes[kind]
	if obj.kind == .Master {
		if len(work.placeholders) >= MAX_PLACEHOLDERS { return fail(d, &work, obj, .Deck_Full) }
		for ph in work.placeholders { if ph.kind == kind { return fail(d, &work, obj, .Invalid_Position) } }
		index_taken :: proc(phs: []Master_Placeholder, index: u32) -> bool {
			for ph in phs { if ph.index == index { return true } }
			return false
		}
		for index_taken(work.placeholders[:], index) { index += 1 }
		id = fresh_master_object_id(d, &work)
		append(&work.placeholders, Master_Placeholder{id = id, revision = d.revision, kind = kind, index = index, rect = place})
	} else {
		l := &work.layouts[obj.layout]
		if len(l.placeholders) >= MAX_PLACEHOLDERS { return fail(d, &work, obj, .Deck_Full) }
		layout_index_taken :: proc(phs: []Layout_Placeholder, index: u32) -> bool {
			for ph in phs { if ph.index == index { return true } }
			return false
		}
		for layout_index_taken(l.placeholders[:], index) { index += 1 }
		id = fresh_master_object_id(d, &work)
		l.placeholders.allocator = d.allocator
		append(&l.placeholders, Layout_Placeholder{id = id, revision = d.revision, kind = kind, index = index, has_rect = true, rect = place})
	}
	res = commit_master(d, obj.master, &work, actor, apply = apply)
	if !apply || res.err != .None { id = 0 }
	return
}

// set_master_object_rect moves or resizes a master or layout placeholder or
// art object. A layout placeholder then has a rectangle of its own.
set_master_object_rect :: proc(d: ^Deck, id: dagda.Object_Id, rect: Box_Rect, actor: Actor, apply := true) -> Commit_Result {
	work, obj, err := begin_master(d, u64(id))
	if err != .None { return {err = err} }
	if (obj.kind != .Placeholder && obj.kind != .Art) || !valid_rect_for_deck(d, rect) {
		free_master(work, d.allocator)
		return {err = obj.kind == .Placeholder || obj.kind == .Art ? .Invalid_Position : .Unknown_Object, revision = d.masters[obj.master].revision}
	}
	if obj.kind == .Placeholder {
		if obj.layout < 0 {
			work.placeholders[obj.index].rect = rect
		} else {
			ph := &work.layouts[obj.layout].placeholders[obj.index]
			ph.rect, ph.has_rect = rect, true
		}
	} else {
		art := obj.layout < 0 ? &work.art[obj.index] : &work.layouts[obj.layout].art[obj.index]
		if art.kind == .Shape {
			art.shape.rect = art.shape.kind == .Picture ? picture_size(art.shape.rect, rect) : rect
		} else {
			art.box.field.rect = rect
		}
	}
	return commit_master(d, obj.master, &work, actor, apply = apply)
}

// delete_master_object removes a master or layout placeholder or art object.
delete_master_object :: proc(d: ^Deck, id: dagda.Object_Id, actor: Actor, apply := true) -> Commit_Result {
	work, obj, err := begin_master(d, u64(id))
	if err != .None { return {err = err} }
	switch {
	case obj.kind == .Placeholder && obj.layout < 0:
		free_master_placeholder(work.placeholders[obj.index], d.allocator)
		ordered_remove(&work.placeholders, obj.index)
	case obj.kind == .Placeholder:
		l := &work.layouts[obj.layout]
		delete(l.placeholders[obj.index].unknown_ext, d.allocator)
		ordered_remove(&l.placeholders, obj.index)
	case obj.kind == .Art:
		list := obj.layout < 0 ? &work.art : &work.layouts[obj.layout].art
		free_art_object(list[obj.index], d.allocator)
		ordered_remove(list, obj.index)
	case:
		free_master(work, d.allocator)
		return {err = .Unknown_Object}
	}
	return commit_master(d, obj.master, &work, actor, apply = apply)
}

// --- Text styles ---

@(private = "file")
apply_character_edit :: proc(d: ^Deck, c: ^Character, edit: Text_Style_Edit) -> Error {
	if name, set := edit.family.?; set {
		if name == "" {
			c.family = 0
		} else {
			if !valid_short_text(name) { return .Invalid_Text }
			index, ok := intern_font(&d.fonts, name)
			if !ok { return .Deck_Full }
			c.family = index
		}
	}
	if size, set := edit.size.?; set {
		if size > 40000 { return .Invalid_Position }
		c.size = size
	}
	if ink, set := edit.ink.?; set {
		if !valid_ink(ink) { return .Invalid_Position }
		c.ink = ink
	}
	bits := [4]struct{value: Maybe(bool), bit: u8}{{edit.bold, BOLD}, {edit.italic, ITALIC}, {edit.underline, UNDERLINE}, {edit.strikethrough, STRIKETHROUGH}}
	for b in bits {
		on, set := b.value.?
		if !set { continue }
		c.bits_mask |= b.bit
		if on { c.bits |= b.bit } else { c.bits &~= b.bit }
	}
	return .None
}

// master_style_list is the text style a master placeholder of kind takes:
// the master's title, body or other style.
master_style_list :: proc(m: ^Master, kind: Placeholder_Type) -> ^Text_Style_List {
	#partial switch kind {
	case .Title: return &m.title_style
	case .Body, .Subtitle, .Object, .Picture: return &m.body_style
	}
	return &m.other_style
}

// set_text_style changes one level (0..MAX_TEXT_LEVELS-1, or -1 for every
// level) of a text style. On a master placeholder it is the master's style
// for that kind of placeholder (title, body or other), which every slide
// placeholder of the kind inherits; on a layout placeholder it is that
// placeholder's own levels; on the master itself it is the master's style
// for placeholders of kind bucket.
set_text_style :: proc(d: ^Deck, id: dagda.Object_Id, level: int, edit: Text_Style_Edit, actor: Actor, apply := true, bucket := Placeholder_Type.Title) -> Commit_Result {
	if level < -1 || level >= MAX_TEXT_LEVELS { return {err = .Invalid_Position} }
	work, obj, err := begin_master(d, u64(id))
	if err != .None { return {err = err} }
	list: ^Text_Style_List
	switch {
	case obj.kind == .Master: list = master_style_list(&work, bucket)
	case obj.kind == .Placeholder && obj.layout < 0: list = master_style_list(&work, work.placeholders[obj.index].kind)
	case obj.kind == .Placeholder: list = &work.layouts[obj.layout].placeholders[obj.index].levels
	case:
		free_master(work, d.allocator)
		return {err = .Unknown_Object}
	}
	fonts := d.fonts
	lo, hi := max(level, 0), level < 0 ? MAX_TEXT_LEVELS : level + 1
	for l in lo ..< hi {
		if e := apply_character_edit(d, &list[l].character, edit); e != .None {
			d.fonts = fonts
			free_master(work, d.allocator)
			return {err = e, revision = d.masters[obj.master].revision}
		}
	}
	if !valid_text_style_list(list^, d.fonts.count) {
		d.fonts = fonts
		free_master(work, d.allocator)
		return {err = .Invalid_Position, revision = d.masters[obj.master].revision}
	}
	res := commit_master(d, obj.master, &work, actor, apply = apply)
	if !res.changed { d.fonts = fonts }
	return res
}

// --- Theme and background ---

// apply_master_theme gives a master a built-in theme's colours and name.
// On the deck's first master it is also the deck's theme.
apply_master_theme :: proc(d: ^Deck, owner: u64, theme: Theme, actor: Actor, apply := true) -> Commit_Result {
	if theme > .Sand { return {err = .Invalid_Theme} }
	work, obj, err := begin_master(d, owner)
	if err != .None { return {err = err} }
	if obj.kind != .Master && obj.kind != .Layout { free_master(work, d.allocator); return {err = .Unknown_Object} }
	sync_master_theme(&work, theme)
	return commit_master(d, obj.master, &work, actor, apply = apply)
}

// set_master_background gives a master or layout (owner) a background. A
// layout may go back to its master's (.Inherit); a master may not. A
// picture names an asset the deck holds or brings its bytes in picture.
set_master_background :: proc(d: ^Deck, owner: u64, bg: Background, actor: Actor, picture: []u8 = nil, apply := true) -> Commit_Result {
	obj := locate_master_object(d, owner)
	if obj.kind != .Master && obj.kind != .Layout { return {err = .Unknown_Object} }
	rev := d.masters[obj.master].revision
	next := bg
	if next.kind == .Picture && len(picture) > 0 {
		if len(picture) > MAX_PICTURE_BYTES { return {err = .Picture_Too_Large, revision = rev} }
		if _, _, ok := picture_dimensions(picture); !ok { return {err = .Invalid_Position, revision = rev} }
		next.image = picture_hash(picture)
	} else if next.kind == .Picture {
		pic := picture_by_hash(d, next.image)
		if pic == nil || !verify_picture(pic) { return {err = .Unknown_Object, revision = rev} }
	}
	if !valid_background(next, allow_inherit = obj.kind == .Layout) { return {err = .Invalid_Position, revision = rev} }
	work, cerr := clone_master(&d.masters[obj.master], d.allocator)
	if cerr != .None { return {err = cerr} }
	if obj.kind == .Master { work.background = next } else { work.layouts[obj.layout].background = next }
	return commit_master(d, obj.master, &work, actor, picture = next.kind == .Picture ? picture : nil, apply = apply)
}

// --- Art ---

// insert_art adds a shape, picture or text box (art) above the art of a
// master or layout (owner); its ID is given here. A picture brings its PNG
// or JPEG bytes in picture, or names an asset the deck holds. It returns
// the new ID.
insert_art :: proc(d: ^Deck, owner: u64, art: Art_Object, actor: Actor, picture: []u8 = nil, apply := true) -> (id: dagda.Object_Id, res: Commit_Result) {
	obj := locate_master_object(d, owner)
	if obj.kind != .Master && obj.kind != .Layout { return 0, {err = .Unknown_Object} }
	rev := d.masters[obj.master].revision
	m := &d.masters[obj.master]
	count := obj.kind == .Master ? len(m.art) : len(m.layouts[obj.layout].art)
	if count >= MAX_ART_OBJECTS { return 0, {err = .Deck_Full, revision = rev} }
	next := art
	switch next.kind {
	case .Shape:
		if u8(next.shape.kind) > u8(Shape_Kind.Picture) || !valid_rect_for_deck(d, next.shape.rect) { return 0, {err = .Invalid_Position, revision = rev} }
		if next.shape.kind == .Picture {
			if len(picture) > 0 {
				if len(picture) > MAX_PICTURE_BYTES { return 0, {err = .Picture_Too_Large, revision = rev} }
				if _, _, ok := picture_dimensions(picture); !ok { return 0, {err = .Invalid_Position, revision = rev} }
				next.shape.image = picture_hash(picture)
			} else if pic := picture_by_hash(d, next.shape.image); pic == nil || !verify_picture(pic) {
				return 0, {err = .Unknown_Object, revision = rev}
			}
		}
		if next.shape.has_text && !shape_takes_text(next.shape.kind) { return 0, {err = .Invalid_Position, revision = rev} }
		if next.shape.fill.kind == .Inherit { next.shape.fill = color_transparent() }
		if next.shape.outline.kind == .Inherit { next.shape.outline = color_transparent() }
	case .Text_Box:
		if !valid_rect_for_deck(d, next.box.field.rect) { return 0, {err = .Invalid_Position, revision = rev} }
	case:
		return 0, {err = .Invalid_Position, revision = rev}
	}
	work, cerr := clone_master(m, d.allocator)
	if cerr != .None { return 0, {err = cerr} }
	copy, aerr := clone_art_object(next, d.allocator)
	if aerr != .None { free_master(work, d.allocator); return 0, {err = aerr} }
	id = fresh_master_object_id(d, &work)
	if copy.kind == .Shape {
		copy.shape.id, copy.shape.revision = id, d.revision
	} else {
		copy.box.field.info = {id = id, role = ROLE_TEXT_BOX}
		copy.box.field.revision = d.revision
		copy.box.live = true
	}
	list := obj.kind == .Master ? &work.art : &work.layouts[obj.layout].art
	list.allocator = d.allocator
	if _, e := append(list, copy); e != nil {
		free_art_object(copy, d.allocator)
		free_master(work, d.allocator)
		return 0, {err = .Alloc_Failed}
	}
	res = commit_master(d, obj.master, &work, actor, picture = picture, apply = apply)
	if !apply || res.err != .None { id = 0 }
	return
}

// art_object finds an art object by ID: its master and owner, and the object.
art_object :: proc(d: ^Deck, id: dagda.Object_Id) -> (obj: Master_Object, art: ^Art_Object) {
	obj = locate_master_object(d, u64(id))
	if obj.kind != .Art { return {}, nil }
	m := &d.masters[obj.master]
	return obj, obj.layout < 0 ? &m.art[obj.index] : &m.layouts[obj.layout].art[obj.index]
}

// set_art_text replaces the text of an art text box, or of an art rectangle
// or ellipse, dropping its character formatting.
set_art_text :: proc(d: ^Deck, id: dagda.Object_Id, text: string, actor: Actor, apply := true) -> Commit_Result {
	work, obj, err := begin_master(d, u64(id))
	if err != .None { return {err = err} }
	if obj.kind != .Art { free_master(work, d.allocator); return {err = .Unknown_Object} }
	art := obj.layout < 0 ? &work.art[obj.index] : &work.layouts[obj.layout].art[obj.index]
	field: ^Field
	if art.kind == .Text_Box {
		field = &art.box.field
	} else if shape_takes_text(art.shape.kind) {
		art.shape.has_text = true
		field = &art.shape.text.field
	} else {
		free_master(work, d.allocator)
		return {err = .Invalid_Position, revision = d.masters[obj.master].revision}
	}
	storage, terr := clone_text(text, d.allocator)
	if terr != .None { free_master(work, d.allocator); return {err = terr} }
	delete(field.text, d.allocator)
	free_format(field.format)
	field.text, field.format = storage, {}
	if art.kind == .Shape && len(text) == 0 { art.shape.has_text = false }
	return commit_master(d, obj.master, &work, actor, apply = apply)
}

// set_art_colors gives an art shape a fill and an outline (Inherit keeps
// the one it has).
set_art_colors :: proc(d: ^Deck, id: dagda.Object_Id, fill, outline: Color_Value, actor: Actor, apply := true) -> Commit_Result {
	if !valid_color_value(fill) || !valid_color_value(outline) { return {err = .Invalid_Position} }
	work, obj, err := begin_master(d, u64(id))
	if err != .None { return {err = err} }
	art := obj.kind == .Art ? (obj.layout < 0 ? &work.art[obj.index] : &work.layouts[obj.layout].art[obj.index]) : nil
	if art == nil || art.kind != .Shape { free_master(work, d.allocator); return {err = .Unknown_Object} }
	if fill.kind != .Inherit { art.shape.fill = fill }
	if outline.kind != .Inherit { art.shape.outline = outline }
	return commit_master(d, obj.master, &work, actor, apply = apply)
}
