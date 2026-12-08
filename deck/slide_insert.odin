package deck

import "dagda:dagda"

// Compare content, including formatting and geometry, so undo cannot hide
// another author's edits. Revisions can advance when those edits are undone.
Slide_State :: struct {
	title, body, notes, shapes: u64,
	title_rect, body_rect:      Box_Rect,
	layout:                     Slide_Layout,
	layout_id:                  Layout_Id,
	hidden:                     bool,
	show_master_shapes:         bool,
	background:                 Background,
	has_footer_override:        bool,
	footer_hash:                u64,
	title_meta:                 Placeholder_Meta,
	body_meta:                  Placeholder_Meta,
}

slide_state :: proc(s: ^Slide) -> Slide_State {
	return {
		title               = field_hash(&s.title),
		body                = field_hash(&s.body),
		notes               = field_hash(&s.notes),
		shapes              = object_hash(s),
		title_rect          = s.title.rect,
		body_rect           = s.body.rect,
		layout              = s.layout,
		layout_id           = s.layout_id,
		hidden              = s.hidden,
		show_master_shapes  = s.show_master_shapes,
		background          = s.background,
		has_footer_override = s.has_footer_override,
		footer_hash         = s.has_footer_override ? header_footer_hash(s.footer) : 0,
		title_meta          = s.title_meta,
		body_meta           = s.body_meta,
	}
}

is_insert :: proc(kind: Change_Kind) -> bool {
	return kind == .Add_Slide || kind == .Duplicate_Slide
}

reserve_insert :: proc(d: ^Deck) -> bool {
	return reserve_undo_entry(d) && reserve(&d.history, len(d.history)+1) == nil
}

record_insert :: proc(d: ^Deck, s: ^Slide, kind: Change_Kind, actor: Actor) {
	clear_redo(d, actor.author)
	append(&d.history, Change{kind=kind, object=dagda.Object_Id(s.id), actor=actor,
	       inserted=slide_state(s), before_revision=d.revision-1, after_revision=d.revision})
}

detach_slide :: proc(deck: ^Deck, slide: ^Slide) -> Error {
	at := slide_index(deck, slide.id)
	removed := Deleted_Slide{slide = slide^, index = at}
	if at > 0 {
		removed.previous = deck.order[at - 1]
	}
	if at + 1 < deck.count {
		removed.next = deck.order[at + 1]
	}
	if _, err := append(&deck.deleted, removed); err != nil {
		return .Alloc_Failed
	}
	slide^ = {}
	deck.count -= 1
	copy(deck.order[at:deck.count], deck.order[at + 1:deck.count + 1])
	deck.order[deck.count] = 0
	deck.revision += 1
	return .None
}

restore_slide :: proc(deck: ^Deck, removed: Deleted_Slide, i: int) -> ^Slide {
	// Prefer the original successor, then predecessor. If both
	// are gone, restore as close to the old index as possible.
	at := slide_index(deck, removed.next)
	if at < 0 {
		prev := slide_index(deck, removed.previous)
		at = prev >= 0 ? prev + 1 : min(removed.index, deck.count)
	}
	copy(deck.order[at + 1:deck.count + 1], deck.order[at:deck.count])
	deck.order[at] = removed.slide.id
	slide := free_slide_slot(deck)
	slide^ = removed.slide
	deck.count += 1
	deck.revision += 1
	slide.layer_revision = deck.revision
	unordered_remove(&deck.deleted, i)
	// Pre-delete targets stay stale. Earlier text edits can still
	// be undone against the restored incarnation of each field.
	for field in ([3]^Field{&slide.title, &slide.body, &slide.notes}) {
		rebase_history(deck, field.info.id, field.revision, deck.revision)
		field.revision = deck.revision
	}
	for &sh in slide.shapes { sh.revision = deck.revision }
	for &box in slide.boxes {
		rebase_history(deck, box.field.info.id, box.field.revision, deck.revision)
		box.field.revision = deck.revision
	}
	for &ph in slide.extra_placeholders {
		ph.field.revision = deck.revision
	}
	return slide
}

free_removed_slide :: proc(deck: ^Deck, slide: Slide) {
	local := slide
	free_text_boxes(&local, deck.allocator)
	for sh in slide.shapes { free_shape(sh, deck.allocator) }
	delete(slide.shapes)
	for ph in slide.extra_placeholders { free_slide_placeholder(ph, deck.allocator) }
	delete(slide.extra_placeholders)
	free_header_footer(slide.footer, deck.allocator)
	for field in ([3]Field{slide.title,slide.body,slide.notes}) { free_format(field.format) }
	delete(slide.title.text, deck.allocator)
	delete(slide.body.text, deck.allocator)
	delete(slide.notes.text, deck.allocator)
	delete(slide.title_name, deck.allocator)
	delete(slide.body_name, deck.allocator)
	delete(slide.unknown_ext, deck.allocator)
	delete(slide.title_ext, deck.allocator)
	delete(slide.body_ext, deck.allocator)
}

undo_insert :: proc(d: ^Deck, index: int, actor: Actor) -> Undo_Result {
	change := d.history[index]
	id := Slide_Id(change.object)
	s := slide_by_id(d, id)
	if s == nil || d.count == MIN_SLIDES || slide_state(s) != change.inserted {
		return {object=change.object, revision=d.revision, err=.Undo_Conflict}
	}
	// A peer can still hold a redo against a field even after this author
	// abandons the insertion. Keep its IDs reserved after freeing its data.
	ids := [?]u64{u64(id), u64(s.title.info.id), u64(s.body.info.id), u64(s.notes.info.id)}
	extra_n := len(ids) + len(s.extra_placeholders)
	if d.retired_ids == nil {
		reserved, err := make(map[u64]bool, extra_n, d.allocator)
		if err != nil { return {err=.Alloc_Failed} }
		d.retired_ids = reserved
	} else if reserve(&d.retired_ids, len(d.retired_ids)+extra_n) != nil {
		return {err=.Alloc_Failed}
	}
	extra_ids: [MAX_PLACEHOLDERS]u64
	extra_count := min(len(s.extra_placeholders), MAX_PLACEHOLDERS)
	for i in 0..<extra_count { extra_ids[i] = u64(s.extra_placeholders[i].field.info.id) }
	if err := detach_slide(d, s); err != .None { return {err=err} }
	for reserved in ids { d.retired_ids[reserved] = true }
	for reserved in extra_ids[:extra_count] { d.retired_ids[reserved] = true }
	ordered_remove(&d.history, index)
	append(&d.redo, Redo_Entry{kind=change.kind, object=change.object, actor=actor})
	notify(d, {kind=.Undo, actor=actor, slide=id, deck_revision=d.revision})
	return {object=change.object, revision=d.revision}
}

redo_insert :: proc(d: ^Deck, index: int, actor: Actor) -> Undo_Result {
	entry := d.redo[index]
	if d.count == MAX_SLIDES { return {err=.Redo_Conflict, object=entry.object} }
	for removed, i in d.deleted {
		if removed.slide.id != Slide_Id(entry.object) { continue }
		if reserve(&d.history, len(d.history)+1) != nil { return {err=.Alloc_Failed} }
		s := restore_slide(d, removed, i)
		ordered_remove(&d.redo, index)
		append(&d.history, Change{kind=entry.kind, object=entry.object, actor=actor,
		       inserted=slide_state(s), before_revision=d.revision-1, after_revision=d.revision})
		notify(d, {kind=.Redo, actor=actor, slide=s.id, deck_revision=d.revision, title=snapshot_of(s)})
		return {object=entry.object, revision=d.revision, restored_slide=s.id}
	}
	return {err=.Redo_Conflict, object=entry.object}
}
