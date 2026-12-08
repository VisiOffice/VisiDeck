package deck

import "dagda:dagda"

Slide_Hidden_Change :: struct {
	before, after: bool,
}

// slide_hidden reports whether a slide is hidden from Present and default PDF export.
slide_hidden :: proc(d: ^Deck, id: Slide_Id) -> (bool, Error) {
	s := slide_by_id(d, id)
	if s == nil {
		return false, .Unknown_Slide
	}
	return s.hidden, .None
}

// set_slide_hidden sets a slide's hidden flag in one per-author undo step.
// Setting the flag to its current value changes nothing and emits no event.
set_slide_hidden :: proc(d: ^Deck, id: Slide_Id, hidden: bool, actor: Actor) -> Commit_Result {
	s := slide_by_id(d, id)
	if s == nil {
		return {err = .Unknown_Slide}
	}
	if s.hidden == hidden {
		return {revision = d.revision}
	}
	if reserve(&d.history, len(d.history) + 1) != nil || !reserve_undo_entry(d) {
		return {err = .Alloc_Failed}
	}
	change := Slide_Hidden_Change{before = s.hidden, after = hidden}
	clear_redo(d, actor.author)
	record_slide_hidden(d, s, change, actor, .Commit)
	return {revision = d.revision, changed = true}
}

@(private = "file")
record_slide_hidden :: proc(d: ^Deck, s: ^Slide, change: Slide_Hidden_Change, actor: Actor, kind: Change_Kind) {
	undoing := kind == .Undo
	s.hidden = undoing ? change.before : change.after
	d.revision += 1
	s.layer_revision = d.revision
	id := dagda.Object_Id(s.id)
	if undoing {
		append(&d.redo, Redo_Entry{
			kind         = .Slide_Hidden,
			actor        = actor,
			object       = id,
			slide_hidden = change,
		})
	} else {
		append(&d.history, Change{
			kind            = .Slide_Hidden,
			actor           = actor,
			object          = id,
			slide_hidden    = change,
			before_revision = d.revision - 1,
			after_revision  = d.revision,
		})
	}
	notify(d, {kind = kind, actor = actor, slide = s.id, deck_revision = d.revision})
}

replay_slide_hidden :: proc(d: ^Deck, index: int, actor: Actor, undoing: bool) -> Undo_Result {
	id := undoing ? d.history[index].object : d.redo[index].object
	change := undoing ? d.history[index].slide_hidden : d.redo[index].slide_hidden
	s := slide_by_id(d, Slide_Id(id))
	expected := undoing ? change.after : change.before
	if s == nil || s.hidden != expected {
		return {err = undoing ? .Undo_Conflict : .Redo_Conflict, object = id, revision = d.revision}
	}
	if undoing {
		ordered_remove(&d.history, index)
	} else {
		if reserve(&d.history, len(d.history) + 1) != nil {
			return {err = .Alloc_Failed}
		}
		ordered_remove(&d.redo, index)
	}
	record_slide_hidden(d, s, change, actor, undoing ? .Undo : .Redo)
	return {object = id, revision = d.revision}
}
