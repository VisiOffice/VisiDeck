package deck

import "core:math"
import "dagda:dagda"

// Slide size (#23). A deck's slides are 16:9 (12,192,000 × 6,858,000 EMU,
// 13.333 × 7.5 in) unless it says otherwise; Design > Slide Size also
// offers 4:3 (9,144,000 × 6,858,000 EMU, 10 × 7.5 in). An imported .pptx
// keeps its own size, whatever it is. The size is saved in the optional
// SLSZ section, which a 16:9 deck leaves out, so older files open as 16:9.
//
// Changing the size adapts what is already in the deck, as one undo step.
// Let sx and sy be the new width and height over the old, and s the smaller
// of the two (between 16:9 and 4:3 the height stays, so sy = 1 and
// s = sx = 0.75 or 4/3 → s = 1).
//
//   - Text containers (slide placeholders with a rectangle of their own,
//     text boxes, and master and layout placeholders) stretch with the
//     slide: their edges move by sx across and sy down. Text keeps its point
//     size and wraps again, so a title stays a title-sized title, as the
//     layouts' placeholders do when a presentation app rescales its masters.
//   - Shapes, lines and pictures (on slides, masters and layouts) keep their
//     proportions: they are scaled by s about their centre, and the centre
//     moves by sx and sy. A picture's crop is kept, so it shows the same
//     part of its image; a circle stays a circle. Going wider (s = 1) they
//     keep their size and only move.
//   - A group (plain or stack, with everything nested in it) moves and
//     scales as one piece, as a shape does: its bounds are scaled by s about
//     their centre and every object in it is mapped into the new bounds, so
//     the arrangement keeps its proportions. A stack's frame goes with it
//     and its gap and padding are scaled by s; the stack then lays out again.
//   - Slide placeholders without a rectangle of their own follow their
//     layout, as always.
//   - Guides stay at the same fraction of the slide; the grid spacing stays.
//   - Backgrounds already fill or fit the slide and need nothing.
//   - Locked objects adapt too: a lock keeps an object from being moved by
//     hand, not from following the slide it is on.
//
// This is the "Ensure Fit" behaviour of presentation apps for pictures and
// shapes (nothing is cut off at the new edges) with text kept legible.
// Switching back stretches text containers back exactly; pictures that were
// made smaller stay at their smaller size, which Undo puts right.
//
// History. The change is a batch (batch.odin) of ordinary entries by the
// one author: the size itself (.Slide_Size), each master's adapted copy
// (.Master), each slide's geometry (.Group, marked adapt), and each guide's
// move (.Guides). The deck first grows to the larger of the two sizes on
// each axis, adapts everything there, and then takes the new size, so every
// object is valid at every point and undo and redo can replay the entries
// in order. One undo or redo takes the whole change back or puts it again.

SLIDE_4_3_WIDTH_EMU :: i32(9_144_000)
SLIDE_4_3_HEIGHT_EMU :: i32(6_858_000)

Slide_Size_Preset :: enum u8 {
	Custom,     // any other size, as a .pptx may bring
	Wide,       // 16:9
	Standard,   // 4:3
}

// Slide_Size_Change is one .Slide_Size history entry: the slide size on
// each side, width and height in EMU.
Slide_Size_Change :: struct {
	before, after: [2]i32,
}

preset_dimensions :: proc(p: Slide_Size_Preset) -> (w, h: i32) {
	switch p {
	case .Standard: return SLIDE_4_3_WIDTH_EMU, SLIDE_4_3_HEIGHT_EMU
	case .Wide, .Custom: return SLIDE_WIDTH_EMU, SLIDE_HEIGHT_EMU
	}
	return SLIDE_WIDTH_EMU, SLIDE_HEIGHT_EMU
}

slide_size_preset :: proc(d: ^Deck) -> Slide_Size_Preset {
	w, h := slide_dimensions(d)
	if w == SLIDE_WIDTH_EMU && h == SLIDE_HEIGHT_EMU { return .Wide }
	if w == SLIDE_4_3_WIDTH_EMU && h == SLIDE_4_3_HEIGHT_EMU { return .Standard }
	return .Custom
}

// slide_size_of is the slide's width and height in EMU, as slide_bounds
// takes them.
slide_size_of :: proc(d: ^Deck) -> [2]i32 {
	w, h := slide_dimensions(d)
	return {w, h}
}

// sized_default_rect is one of the stock 16:9 rectangles (DEFAULT_TITLE_RECT,
// DEFAULT_BODY_RECT) as it lies on this deck's slides, adapted as a text
// container is when the size changes.
sized_default_rect :: proc(d: ^Deck, r: Box_Rect) -> Box_Rect {
	w, h := slide_dimensions(d)
	if w == SLIDE_WIDTH_EMU && h == SLIDE_HEIGHT_EMU { return r }
	return size_map_text({from = {SLIDE_WIDTH_EMU, SLIDE_HEIGHT_EMU}, to = {w, h}}, r)
}

// slide_aspect is the slide's width over its height.
slide_aspect :: proc(d: ^Deck) -> f64 {
	w, h := slide_dimensions(d)
	return f64(w) / f64(h)
}

// --- Adaptation rules ---

// Size_Map maps geometry from a slide of one size to one of another.
Size_Map :: struct {
	from, to: [2]i32,
}

@(private = "file")
scale_edge :: proc(v: i64, from, to: i32) -> i64 {
	return i64(math.round(f64(v) * f64(to) / f64(from)))
}

// size_map_text maps a text container: each edge moves with the slide.
size_map_text :: proc(m: Size_Map, r: Box_Rect) -> Box_Rect {
	x0, x1 := scale_edge(i64(r.x), m.from.x, m.to.x), scale_edge(i64(r.x) + i64(r.width), m.from.x, m.to.x)
	y0, y1 := scale_edge(i64(r.y), m.from.y, m.to.y), scale_edge(i64(r.y) + i64(r.height), m.from.y, m.to.y)
	out := Box_Rect{i32(x0), i32(y0), i32(max(x1 - x0, 1)), i32(max(y1 - y0, 1))}
	return clamp_rect_to_slide(out, m.to.x, m.to.y)
}

// size_map_shape maps a shape, picture or group's bounds: scaled by the
// smaller of the two axis scales about its centre, which moves with the
// slide.
size_map_shape :: proc(m: Size_Map, r: Box_Rect) -> Box_Rect {
	sx := f64(m.to.x) / f64(m.from.x)
	sy := f64(m.to.y) / f64(m.from.y)
	s := min(sx, sy)
	w := max(i64(math.round(f64(r.width) * s)), 1)
	h := max(i64(math.round(f64(r.height) * s)), 1)
	cx := (f64(r.x) + f64(r.width) / 2) * sx
	cy := (f64(r.y) + f64(r.height) / 2) * sy
	out := Box_Rect{i32(math.round(cx - f64(w) / 2)), i32(math.round(cy - f64(h) / 2)), i32(w), i32(h)}
	return clamp_rect_to_slide(out, m.to.x, m.to.y)
}

@(private = "file")
size_map_spacing :: proc(m: Size_Map, v: i32) -> i32 {
	s := min(f64(m.to.x) / f64(m.from.x), f64(m.to.y) / f64(m.from.y))
	return clamp(i32(math.round(f64(v) * s)), 0, MAX_STACK_SPACING)
}

@(private = "file")
size_map_art :: proc(m: Size_Map, art: ^Art_Object) {
	if art.kind == .Shape {
		art.shape.rect = size_map_shape(m, art.shape.rect)
	} else {
		art.box.field.rect = size_map_text(m, art.box.field.rect)
	}
}

// adapt_master maps every rectangle a master and its layouts hold.
adapt_master :: proc(m: Size_Map, work: ^Master) {
	for &ph in work.placeholders { ph.rect = size_map_text(m, ph.rect) }
	for &art in work.art { size_map_art(m, &art) }
	for &l in work.layouts {
		for &ph in l.placeholders {
			if ph.has_rect { ph.rect = size_map_text(m, ph.rect) }
		}
		for &art in l.art { size_map_art(m, &art) }
	}
}

// adapt_slide_group is the geometry change that adapts one slide: an
// item per object that moves and, with stacks, the slide's tree.
@(private = "file")
adapt_slide_group :: proc(d: ^Deck, s: ^Slide, m: Size_Map) -> (g: Object_Group, err: Error) {
	g = {slide = s.id, adapt = true}
	g.items.allocator = d.allocator
	add :: proc(g: ^Object_Group, id: dagda.Object_Id, from, to: Box_Rect, has_rect: bool) -> Error {
		if from == to { return .None }
		if _, e := append(&g.items, Object_Edit{id = id, rect = to, expected_rect = from, has_rect = has_rect}); e != nil { return .Alloc_Failed }
		return .None
	}
	grouped :: proc(s: ^Slide, id: dagda.Object_Id) -> bool { return len(s.groups) > 0 && group_of(s, id) != 0 }
	defer if err != .None { free_group(d, g); g = {} }
	for &ph, k in s.placeholders {
		if !placeholder_shown(&ph, k) || grouped(s, ph.field.info.id) { continue }
		// One without a rectangle of its own follows its layout.
		if !ph.has_rect { continue }
		add(&g, ph.field.info.id, ph.field.rect, size_map_text(m, ph.field.rect), true) or_return
	}
	for &b in s.boxes {
		if !b.live || grouped(s, b.field.info.id) { continue }
		add(&g, b.field.info.id, b.field.rect, size_map_text(m, b.field.rect), false) or_return
	}
	for &sh in s.shapes {
		if grouped(s, sh.id) { continue }
		add(&g, sh.id, sh.rect, size_map_shape(m, sh.rect), false) or_return
	}
	if len(s.groups) == 0 { return }
	tree: Group_Tree
	tree_changed := false
	for grp in s.groups {
		if grp.stack.direction == .None { continue }
		tree = clone_tree(d, s, false) or_return
		break
	}
	for &grp in s.groups {
		if grp.parent != 0 || !is_group(s, grp.id) { continue }
		from, ok := group_bounds(d, s, grp.id)
		if !ok { continue }
		to := size_map_shape(m, from)
		leaves: [MAX_LAYERS]dagda.Object_Id
		for id in leaves[:group_leaves(s, grp.id, leaves[:])] {
			r, found := object_rect(d, s, id)
			if !found { continue }
			has_rect := false
			if ph := placeholder_by_id(s, id); ph != nil { has_rect = true }
			if err = add(&g, id, r, clamp_rect_to_slide(scaled_rect(r, from, to), m.to.x, m.to.y), has_rect); err != .None {
				free_group_tree(tree)
				return
			}
		}
		if tree.groups == nil { continue }
		for &t in tree.groups {
			if t.stack.direction == .None || (t.id != grp.id && !group_contains(s, grp.id, t.id)) { continue }
			t.frame = clamp_rect_to_slide(scaled_rect(t.frame, from, to), m.to.x, m.to.y)
			t.stack.gap = size_map_spacing(m, t.stack.gap)
			t.stack.padding = size_map_spacing(m, t.stack.padding)
			tree_changed = true
		}
	}
	if !tree_changed {
		free_group_tree(tree)
		return
	}
	if _, e := append(&g.items, Object_Edit{kind = .Tree, tree = tree, hash = tree_hash(s, false)}); e != nil {
		free_group_tree(tree)
		return g, .Alloc_Failed
	}
	return
}

// --- The change ---

// set_slide_size gives the deck slides of w × h EMU and adapts everything
// in it (see the rules above), as one undo step for actor.author. With
// apply false it only checks. The same size changes nothing.
set_slide_size :: proc(d: ^Deck, w, h: i32, actor: Actor, apply := true) -> Commit_Result {
	if !valid_slide_dimensions(w, h) { return {err = .Invalid_Position, revision = d.revision} }
	ow, oh := slide_dimensions(d)
	if !apply || (ow == w && oh == h) { return {revision = d.revision} }
	m := Size_Map{from = {ow, oh}, to = {w, h}}
	big := [2]i32{max(ow, w), max(oh, h)}
	mark := batch_mark(d)
	res := Commit_Result{revision = d.revision}
	fail :: proc(d: ^Deck, mark: Batch_Mark, actor: Actor, err: Error) -> Commit_Result {
		// Take back what was done: seal it as one batch and undo that.
		if len(d.history) > mark.history {
			batch_seal(d, mark, actor.author)
			undo(d, actor)
			clear_redo(d, actor.author)
		}
		return {err = err, revision = d.revision}
	}
	if big != ([2]i32{ow, oh}) {
		if r := commit_slide_size(d, {ow, oh}, big, actor); r.err != .None { return fail(d, mark, actor, r.err) }
	}
	for i in 0 ..< len(d.masters) {
		work, err := clone_master(&d.masters[i], d.allocator)
		if err != .None { return fail(d, mark, actor, err) }
		adapt_master(m, &work)
		if r := commit_master_copy(d, i, &work, actor); r.err != .None { return fail(d, mark, actor, r.err) }
	}
	for sid in d.order[:d.count] {
		s := slide_by_id(d, sid)
		if s == nil { continue }
		g, err := adapt_slide_group(d, s, m)
		if err != .None { return fail(d, mark, actor, err) }
		if r := commit_group(d, g, actor); r.err != .None { return fail(d, mark, actor, r.err) }
	}
	for i in 0 ..< len(d.guides) {
		g := d.guides[i]
		axis := g.orientation == .Vertical ? 0 : 1
		pos := i32(clamp(scale_edge(i64(g.position), m.from[axis], m.to[axis]), 0, i64(m.to[axis])))
		if r := move_guide(d, i, pos, actor); r.err != .None { return fail(d, mark, actor, r.err) }
	}
	if big != ([2]i32{w, h}) {
		if r := commit_slide_size(d, big, {w, h}, actor); r.err != .None { return fail(d, mark, actor, r.err) }
	}
	batch_seal(d, mark, actor.author)
	res.revision, res.changed = d.revision, true
	return res
}

// set_slide_size_preset is set_slide_size for 16:9 or 4:3.
set_slide_size_preset :: proc(d: ^Deck, p: Slide_Size_Preset, actor: Actor, apply := true) -> Commit_Result {
	if p == .Custom { return {err = .Invalid_Position, revision = d.revision} }
	w, h := preset_dimensions(p)
	return set_slide_size(d, w, h, actor, apply)
}

@(private = "file")
commit_slide_size :: proc(d: ^Deck, before, after: [2]i32, actor: Actor) -> Commit_Result {
	if reserve(&d.history, len(d.history) + 1) != nil || !reserve_undo_entry(d) { return {err = .Alloc_Failed, revision = d.revision} }
	clear_redo(d, actor.author)
	record_slide_size(d, {before = before, after = after}, actor, .Commit)
	return {revision = d.revision, changed = true}
}

@(private = "file")
record_slide_size :: proc(d: ^Deck, change: Slide_Size_Change, actor: Actor, kind: Change_Kind) {
	d.revision += 1
	if kind == .Undo {
		d.slide_width, d.slide_height = change.before.x, change.before.y
		append(&d.redo, Redo_Entry{kind = .Slide_Size, actor = actor, slide_size = change})
	} else {
		d.slide_width, d.slide_height = change.after.x, change.after.y
		append(&d.history, Change{kind = .Slide_Size, actor = actor, slide_size = change,
			before_revision = d.revision - 1, after_revision = d.revision})
	}
	notify(d, {kind = kind, actor = actor, deck_revision = d.revision})
}

// deck_fits reports whether every object and guide in the deck lies on a
// slide of w × h EMU, as the file format requires.
deck_fits :: proc(d: ^Deck, w, h: i32) -> bool {
	for sid in d.order[:d.count] {
		s := slide_by_id(d, sid)
		if s == nil { continue }
		for &ph, k in s.placeholders {
			if placeholder_shown(&ph, k) && !valid_rect_in(ph.field.rect, w, h) { return false }
		}
		for &b in s.boxes {
			if b.live && !valid_rect_in(b.field.rect, w, h) { return false }
		}
		for &sh in s.shapes {
			if !valid_rect_in(sh.rect, w, h) { return false }
		}
	}
	art_fits :: proc(art: []Art_Object, w, h: i32) -> bool {
		for &a in art {
			if !valid_rect_in(a.kind == .Shape ? a.shape.rect : a.box.field.rect, w, h) { return false }
		}
		return true
	}
	for &m in d.masters {
		for &ph in m.placeholders { if !valid_rect_in(ph.rect, w, h) { return false } }
		if !art_fits(m.art[:], w, h) { return false }
		for &l in m.layouts {
			for &ph in l.placeholders { if ph.has_rect && !valid_rect_in(ph.rect, w, h) { return false } }
			if !art_fits(l.art[:], w, h) { return false }
		}
	}
	for g in d.guides { if !valid_guide(g, w, h) { return false } }
	return true
}

replay_slide_size :: proc(d: ^Deck, index: int, actor: Actor, undoing: bool) -> Undo_Result {
	change := undoing ? d.history[index].slide_size : d.redo[index].slide_size
	want := undoing ? change.after : change.before
	target := undoing ? change.before : change.after
	w, h := slide_dimensions(d)
	if ([2]i32{w, h}) != want || !deck_fits(d, target.x, target.y) {
		return {err = undoing ? .Undo_Conflict : .Redo_Conflict, revision = d.revision}
	}
	if undoing {
		ordered_remove(&d.history, index)
		record_slide_size(d, change, actor, .Undo)
	} else {
		if reserve(&d.history, len(d.history) + 1) != nil { return {err = .Alloc_Failed, revision = d.revision} }
		ordered_remove(&d.redo, index)
		record_slide_size(d, change, actor, .Redo)
	}
	return {revision = d.revision}
}
