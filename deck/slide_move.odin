package deck

// The moved slide starts beside before_anchor and finishes beside after_anchor.
// Neighbor IDs let an unrelated insertion or deletion shift both positions.
Slide_Move :: struct {
	before_anchor, after_anchor: Slide_Id,
	forward: bool,
}

replay_move :: proc(d: ^Deck, entry: int, actor: Actor, undoing: bool) -> Undo_Result {
	object := undoing ? d.history[entry].object : d.redo[entry].object
	move := undoing ? d.history[entry].move : d.redo[entry].move
	source, destination := move.before_anchor, move.after_anchor
	forward := move.forward
	if undoing {
		source, destination = destination, source
		forward = !forward
	}
	id := Slide_Id(object)
	from := slide_index(d, id)
	next := slide_index(d, destination)
	neighbor := from + (forward ? 1 : -1)
	if from < 0 || next < 0 || neighbor < 0 || neighbor >= d.count || d.order[neighbor] != source ||
	   (forward && next <= from) || (!forward && next >= from) {
		return {err = undoing ? .Undo_Conflict : .Redo_Conflict, object = object, revision = d.revision}
	}
	if undoing {
		ordered_remove(&d.history, entry)
		append(&d.redo, Redo_Entry{kind=.Reorder, object=object, move=move, actor=actor})
	} else {
		if reserve(&d.history, len(d.history)+1) != nil { return {err=.Alloc_Failed} }
		ordered_remove(&d.redo, entry)
		append(&d.history, Change{kind=.Reorder, object=object, move=move, actor=actor,
		       before_revision=d.revision, after_revision=d.revision+1})
	}
	shift_slide(d, id, from, next, actor, undoing ? .Undo : .Redo)
	return {object=object, revision=d.revision}
}
