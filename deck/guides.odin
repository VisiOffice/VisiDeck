package deck

// Guides and the grid belong to the deck: every slide shows the same ones.
// Whether they are shown is the viewer's business, not the document's, so
// nothing here records visibility.
//
// Guides are addressed by index in deck.guides. Each add, move or removal of
// a guide and each grid spacing change is one undo step. An undo or redo is
// refused when the guide it would touch is no longer where that change left
// it, so it never moves or deletes someone else's guide.

// The grid spacing a deck stores as 0 means this: half an inch.
DEFAULT_GRID_SPACING_EMU :: i32(457_200)

// One undoable guide or grid change. index names the guide slot; it is -1
// for a grid spacing change. had and has say whether a guide occupied the
// slot before and after the change: an add has only after, a removal has
// only before, and a move has both.
Guide_Change :: struct {
	index:         i32,
	before, after: Guide,
	had, has:      bool,
	spacing:       [2]i32,
	cleared:       [MAX_GUIDES]Guide,
	clear_count:   int,
}

// grid_spacing_of is the spacing the grid is drawn at, in EMU.
grid_spacing_of :: proc(d: ^Deck) -> i32 {
	return d.grid_spacing != 0 ? d.grid_spacing : DEFAULT_GRID_SPACING_EMU
}

// guide_extent is the largest position a guide of this orientation may take:
// the slide's width for a vertical guide and its height for a horizontal one.
guide_extent :: proc(d: ^Deck, orientation: Guide_Orientation) -> i32 {
	w := d.slide_width > 0 ? d.slide_width : SLIDE_WIDTH_EMU
	h := d.slide_height > 0 ? d.slide_height : SLIDE_HEIGHT_EMU
	return orientation == .Vertical ? w : h
}

guide_fits :: proc(d: ^Deck, g: Guide) -> bool {
	if g.orientation != .Vertical && g.orientation != .Horizontal { return false }
	return g.position >= 0 && g.position <= guide_extent(d, g.orientation)
}

// add_guide appends a guide at position (EMU from the slide's left edge for
// a vertical guide, from its top for a horizontal one). With apply false it
// only checks. index is where the guide went.
add_guide :: proc(d: ^Deck, orientation: Guide_Orientation, position: i32, actor: Actor, apply := true) -> (index: int, res: Commit_Result) {
	g := Guide{orientation = orientation, position = position}
	if !guide_fits(d, g) { return -1, {err = .Invalid_Position, revision = d.revision} }
	if len(d.guides) >= MAX_GUIDES { return -1, {err = .Deck_Full, revision = d.revision} }
	if !apply { return len(d.guides), {revision = d.revision} }
	index = len(d.guides)
	res = commit_guide_change(d, {index = i32(index), after = g, has = true}, actor)
	if res.err != .None { index = -1 }
	return
}

// move_guide moves an existing guide along its axis. Moving it to where it
// already is changes nothing.
move_guide :: proc(d: ^Deck, index: int, position: i32, actor: Actor, apply := true) -> Commit_Result {
	if index < 0 || index >= len(d.guides) { return {err = .Unknown_Object, revision = d.revision} }
	before := d.guides[index]
	after := Guide{orientation = before.orientation, position = position}
	if !guide_fits(d, after) { return {err = .Invalid_Position, revision = d.revision} }
	if !apply || before == after { return {revision = d.revision} }
	return commit_guide_change(d, {index = i32(index), before = before, after = after, had = true, has = true}, actor)
}

// remove_guide deletes a guide. Later guides move down one index.
remove_guide :: proc(d: ^Deck, index: int, actor: Actor, apply := true) -> Commit_Result {
	if index < 0 || index >= len(d.guides) { return {err = .Unknown_Object, revision = d.revision} }
	if !apply { return {revision = d.revision} }
	return commit_guide_change(d, {index = i32(index), before = d.guides[index], had = true}, actor)
}

// clear_guides removes every guide as one change for actor.author, so one
// undo puts them all back in order. With no guides it changes nothing.
clear_guides :: proc(d: ^Deck, actor: Actor) -> Commit_Result {
	if len(d.guides) == 0 { return {revision = d.revision} }
	change := Guide_Change{clear_count = len(d.guides)}
	copy(change.cleared[:], d.guides[:])
	return commit_guide_change(d, change, actor)
}

// set_grid_spacing stores the grid spacing in EMU: 0 for the default, or
// MIN_GRID_SPACING_EMU through MAX_GRID_SPACING_EMU.
set_grid_spacing :: proc(d: ^Deck, spacing: i32, actor: Actor, apply := true) -> Commit_Result {
	if !valid_grid_spacing(spacing) { return {err = .Invalid_Position, revision = d.revision} }
	if !apply || spacing == d.grid_spacing { return {revision = d.revision} }
	return commit_guide_change(d, {index = -1, spacing = {d.grid_spacing, spacing}}, actor)
}

@(private="file")
commit_guide_change :: proc(d: ^Deck, change: Guide_Change, actor: Actor) -> Commit_Result {
	if reserve(&d.history, len(d.history)+1) != nil || !reserve_undo_entry(d) { return {err = .Alloc_Failed, revision = d.revision} }
	if change.has && !change.had && reserve(&d.guides, len(d.guides)+1) != nil { return {err = .Alloc_Failed, revision = d.revision} }
	clear_redo(d, actor.author)
	record_guide(d, change, actor, .Commit)
	return {revision = d.revision, changed = true}
}

// guide_state_matches reports whether the deck holds what one side of a
// change describes: the guide at its slot, a free place for one, or the
// spacing.
@(private="file")
guide_state_matches :: proc(d: ^Deck, c: Guide_Change, after_side: bool) -> bool {
	if c.clear_count > 0 {
		if after_side { return len(d.guides) == 0 }
		if len(d.guides) != c.clear_count { return false }
		for g, i in d.guides { if g != c.cleared[i] { return false } }
		return true
	}
	if c.index < 0 { return d.grid_spacing == c.spacing[int(after_side)] }
	present := after_side ? c.has : c.had
	g := after_side ? c.after : c.before
	i := int(c.index)
	if present { return i < len(d.guides) && d.guides[i] == g }
	// The guide comes back here, so the deck needs room for it.
	return i <= len(d.guides) && len(d.guides) < MAX_GUIDES
}

// apply_guide_side makes the deck hold one side of a change, starting from
// the other side. Capacity for an insertion is reserved by the caller.
@(private="file")
apply_guide_side :: proc(d: ^Deck, c: Guide_Change, to_after: bool) {
	if c.clear_count > 0 {
		if to_after {
			clear(&d.guides)
		} else {
			// clear retains the capacity reserved for these guides.
			for i in 0 ..< c.clear_count { append(&d.guides, c.cleared[i]) }
		}
		return
	}
	if c.index < 0 {
		d.grid_spacing = c.spacing[int(to_after)]
		return
	}
	i := int(c.index)
	from_present := to_after ? c.had : c.has
	to_present := to_after ? c.has : c.had
	g := to_after ? c.after : c.before
	switch {
	case from_present && to_present: d.guides[i] = g
	case from_present: ordered_remove(&d.guides, i)
	case to_present: inject_at(&d.guides, i, g)
	}
}

@(private="file")
record_guide :: proc(d: ^Deck, change: Guide_Change, actor: Actor, kind: Change_Kind) {
	d.revision += 1
	if kind == .Undo {
		apply_guide_side(d, change, false)
		append(&d.redo, Redo_Entry{kind = .Guides, actor = actor, guide = change})
	} else {
		apply_guide_side(d, change, true)
		append(&d.history, Change{kind = .Guides, actor = actor, guide = change,
			before_revision = d.revision-1, after_revision = d.revision})
	}
	notify(d, {kind = kind, actor = actor, deck_revision = d.revision})
}

replay_guide :: proc(d: ^Deck, index: int, actor: Actor, undoing: bool) -> Undo_Result {
	change := undoing ? d.history[index].guide : d.redo[index].guide
	// Undo starts from the change's result; redo from what it replaced.
	if !guide_state_matches(d, change, undoing) {
		return {err = undoing ? .Undo_Conflict : .Redo_Conflict, revision = d.revision}
	}
	inserting := undoing ? (change.had && !change.has) : (change.has && !change.had)
	if inserting && reserve(&d.guides, len(d.guides)+1) != nil { return {err = .Alloc_Failed, revision = d.revision} }
	if undoing {
		ordered_remove(&d.history, index)
		record_guide(d, change, actor, .Undo)
	} else {
		if reserve(&d.history, len(d.history)+1) != nil { return {err = .Alloc_Failed, revision = d.revision} }
		ordered_remove(&d.redo, index)
		record_guide(d, change, actor, .Redo)
	}
	return {revision = d.revision}
}
