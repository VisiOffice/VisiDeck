package deck

import "core:mem"
import "dagda:dagda"

SLIDE_WIDTH_EMU :: 12_192_000
SLIDE_HEIGHT_EMU :: 6_858_000

// Coordinates start at the top left. The editor's original sheet is
// 804 by 452.25, with equal horizontal and vertical scale.
Box_Rect :: struct {
	x, y, width, height: i32,
}

// (48, 60, 708, 80) in editor sheet pixels.
DEFAULT_TITLE_RECT :: Box_Rect{727_881, 909_851, 10_736_239, 1_213_134}
// (48, 156, 708, 256) in editor sheet pixels.
DEFAULT_BODY_RECT :: Box_Rect{727_881, 2_365_612, 10_736_239, 3_882_030}

Slide_Layout :: enum u8 {Title_and_Content, Title_Slide, Section_Header, Blank}

Placement :: struct {
	layout: Slide_Layout,
	title, body: Box_Rect,
}

// All positions are EMU. Title Slide centres both boxes on the sheet;
// Section Header begins two thirds of the way down the slide.
layout_placement :: proc(layout: Slide_Layout) -> Placement {
	switch layout {
	case .Blank, .Title_and_Content:
		return {layout, DEFAULT_TITLE_RECT, DEFAULT_BODY_RECT}
	case .Title_Slide:
		return {layout, {1_524_000, 2_000_250, 9_144_000, 1_371_600},
		                {1_524_000, 3_600_450, 9_144_000, 914_400}}
	case .Section_Header:
		return {layout, {727_881, 4_572_000, 10_736_239, 1_143_000},
		                {727_881, 5_829_300, 10_736_239, 685_800}}
	}
	return {}
}

// One placeholder's key, flags and rectangle before and after a layout
// change or reset.
Layout_Ph_Change :: struct {
	id:                       dagda.Object_Id,
	before, after:            Placeholder_Meta,
	before_rect, after_rect:  Box_Rect,
	previous_revision:        dagda.Revision,
}

// A layout change owns copies of the empty placeholders it takes away
// (removed) and makes (added), so undo and redo can put them back with
// the same IDs, and the slide's z-order on each side.
Layout_Change :: struct {
	before_layout, after_layout:               Layout_Id,
	before_preset, after_preset:               Slide_Layout,
	before_master_shapes, after_master_shapes: bool,
	kept:                                      [dynamic]Layout_Ph_Change,
	removed, added:                            [dynamic]Slide_Placeholder,
	before_layers, after_layers:               [dynamic]dagda.Object_Id,
}

free_layout_change :: proc(c: Layout_Change, alloc: mem.Allocator) {
	delete(c.kept)
	for ph in c.removed { free_slide_placeholder(ph, alloc) }
	delete(c.removed)
	for ph in c.added { free_slide_placeholder(ph, alloc) }
	delete(c.added)
	delete(c.before_layers)
	delete(c.after_layers)
}

placement_of :: proc(s: ^Slide) -> Placement {
	return {s.layout, title_field(s).rect, body_field(s).rect}
}

valid_rect :: proc(rect: Box_Rect) -> bool {
	return rect.width > 0 && rect.height > 0 &&
	       rect.x < SLIDE_WIDTH_EMU && rect.y < SLIDE_HEIGHT_EMU &&
	       i64(rect.x) + i64(rect.width) > 0 && i64(rect.y) + i64(rect.height) > 0
}

check_box_rect :: proc(deck: ^Deck, box: dagda.Action_Target, rect: Box_Rect) -> Commit_Result {
	if _, g := group_slide(deck, box.id); g != nil { return check_group_rect(deck, box, rect) }
	sw, sh_h := slide_dimensions(deck)
	_, sh, _ := find_shape(deck, box.id)
	if sh != nil {
		err: Error
		if sh.revision != box.base_revision { err = .Stale_Revision }
		else if !valid_rect_in(rect, sw, sh_h) || (sh.kind == .Picture && !valid_rect_in(picture_size(sh.rect, rect), sw, sh_h)) { err = .Invalid_Position }
		else if sh.locked && (sh.kind == .Picture ? picture_size(sh.rect, rect) : rect) != sh.rect { err = .Object_Locked }
		return {revision=sh.revision, err=err}
	}
	field, err := resolve(deck, box)
	if field == nil {
		return {err = err}
	}
	if err == .None && (field.info.role == ROLE_NOTES || !valid_rect_in(rect, sw, sh_h)) {
		err = .Invalid_Position
	}
	if err == .None && rect != field.rect && object_locked(deck, box.id) {
		err = .Object_Locked
	}
	return {revision = field.revision, err = err}
}

set_box_rect :: proc{edit_box_rect}

edit_box_rect :: proc(deck: ^Deck, box: dagda.Action_Target, rect: Box_Rect, actor: Actor) -> Commit_Result {
	if _, g := group_slide(deck, box.id); g != nil { return set_group_rect(deck, box, rect, actor) }
	check := check_box_rect(deck, box, rect)
	if check.err != .None {
		return check
	}
	if _, sh, i := find_shape(deck, box.id); sh != nil {
		next := sh^
		next.rect = sh.kind == .Picture ? picture_size(sh.rect, rect) : rect
		return modify_shape(deck, box, next, i, actor)
	}
	_, field := field_by_id(deck, box.id)
	if field.rect == rect {
		return check
	}
	return commit_field(deck, field, nil, rect, true, actor)
}

// The editor is the reference layout. Keep the calculation in f64 until
// converting to canvas units so the origin and scale each round only once.
// size is the slide's width and height in EMU (slide_size_of), which the
// sheet shows whole.
slide_bounds :: proc(rect: Box_Rect, sheet: dagda.Rect, size: [2]i32) -> dagda.Rect {
	sx := f64(sheet.width) / f64(size.x)
	sy := f64(sheet.height) / f64(size.y)
	return {
		x = f32(f64(sheet.x) + f64(rect.x) * sx),
		y = f32(f64(sheet.y) + f64(rect.y) * sy),
		width = f32(f64(rect.width) * sx),
		height = f32(f64(rect.height) * sy),
	}
}

// The desktop editor's slide sheet at its default window size is the slide
// fitted into 906 by 464 pixels (824.89 by 464 for 16:9). There an editable
// title or body lays its text out from 16 pixels in from the left of its box
// and 12 below its top (Dagda's text_edit_multiline_layout), and as far in
// from the right and bottom. Exports and Present inset the stored box by
// the same share of the slide, so their text starts where the editor's does.
EDITOR_REFERENCE_SHEET :: [2]f64{906, 464}
EDITOR_TEXT_INSET :: [2]f64{16, 12}

// editor_text_inset is how far in from its box's left and top edges the
// editor starts a title's or body's text, in EMU, on slides of size.
editor_text_inset :: proc(size: [2]i32) -> [2]f64 {
	if size.x <= 0 || size.y <= 0 { return {} }
	scale := min(EDITOR_REFERENCE_SHEET.x / f64(size.x), EDITOR_REFERENCE_SHEET.y / f64(size.y))
	return EDITOR_TEXT_INSET / scale
}

// editor_text_area maps the stored box rect onto sheet less the editor's
// text insets on every side: where the editor lays out the box's text.
// Text anchored at the top starts at its top left; text anchored in the
// middle or at the bottom is centred in it or ends at its bottom.
editor_text_area :: proc(rect: Box_Rect, sheet: dagda.Rect, size: [2]i32) -> dagda.Rect {
	b := slide_bounds(rect, sheet, size)
	if size.x <= 0 || size.y <= 0 { return b }
	inset := editor_text_inset(size)
	ix := min(f32(inset.x * f64(sheet.width) / f64(size.x)), b.width * 0.5)
	iy := min(f32(inset.y * f64(sheet.height) / f64(size.y)), b.height * 0.5)
	return {b.x + ix, b.y + iy, b.width - 2 * ix, b.height - 2 * iy}
}

// slide_layout_placeholder reports whether a slide takes a placeholder of
// this kind from its layout. Date, footer and slide number placeholders
// belong to headers and footers and are not slide content.
slide_layout_placeholder :: proc(kind: Placeholder_Type) -> bool {
	return kind <= .Picture
}

content_kinds_match :: proc(a, b: Placeholder_Type) -> bool {
	return a == b || (is_primary_body_kind(a) && is_primary_body_kind(b))
}

// placeholder_has_content reports whether a layout change must keep a
// placeholder that the new layout has no place for.
placeholder_has_content :: proc(ph: ^Slide_Placeholder) -> bool {
	return len(ph.field.text) > 0 || ph.has_image || ph.locked
}

// apply_layout gives the slide the deck's layout for a built-in preset.
apply_layout :: proc(d: ^Deck, id: Slide_Id, layout: Slide_Layout, actor: Actor) -> Commit_Result {
	if slide_by_id(d, id) == nil { return {err = .Unknown_Slide} }
	lid := layout_id_for_preset(d, layout)
	if _, l := find_layout(d, lid); l == nil || l.kind != preset_to_layout_kind(layout) {
		return {err = .Unknown_Object}
	}
	return apply_layout_id(d, id, lid, actor)
}

// reset_slide puts every unlocked placeholder back where its layout has it,
// clears their text-body overrides, and shows the master's graphics again.
reset_slide :: proc(d: ^Deck, id: Slide_Id, actor: Actor) -> Commit_Result {
	s := slide_by_id(d, id)
	if s == nil { return {err = .Unknown_Slide} }
	return apply_layout_id(d, id, s.layout_id, actor, reset = true)
}

// apply_layout_id gives the slide another of the deck's layouts, keeping its
// content. Each placeholder of the slide is matched to one of the layout's:
// the primary title to the layout's title, the primary body to its first
// content placeholder, then any other by (kind, index) and then by kind,
// where body, subtitle and object are the same kind of content. A matched
// placeholder takes the layout's key and inherits its rectangle unless it
// is locked. An unmatched placeholder with text, a picture or a lock stays
// where it is; an empty one is removed (the primary title and body become
// absent stand-ins). Every layout placeholder left without a match gets a
// new, empty placeholder. The change is one undo step.
apply_layout_id :: proc(d: ^Deck, id: Slide_Id, layout_id: Layout_Id, actor: Actor, reset := false) -> Commit_Result {
	s := slide_by_id(d, id)
	if s == nil { return {err = .Unknown_Slide} }
	change, same, err := plan_layout_change(d, s, layout_id, reset)
	if err != .None { return {err = err} }
	if same { return {revision = d.revision} }
	if reserve(&d.history, len(d.history) + 1) != nil || !reserve_undo_entry(d) {
		free_layout_change(change, d.allocator)
		return {err = .Alloc_Failed}
	}
	record_layout(d, s, &change, actor, .Commit)
	return {revision = d.revision, changed = true}
}

// plan_layout_change works out what giving slide s the layout layout_id
// changes, as apply_layout_id describes, without changing the slide. It
// reserves the room the change needs on the slide and the deck's new
// placeholder IDs. unchanged is true, with nothing to free, when the slide
// already is as the layout would leave it.
plan_layout_change :: proc(d: ^Deck, s: ^Slide, layout_id: Layout_Id, reset := false) -> (out: Layout_Change, unchanged: bool, err: Error) {
	m, l := find_layout(d, layout_id)
	if l == nil { return {}, false, .Unknown_Object }
	sw, sh := slide_dimensions(d)
	n := len(s.placeholders)
	MAX_SLOTS :: MAX_PLACEHOLDERS + FIRST_EXTRA_SLOT
	if n > MAX_SLOTS { return {}, false, .Deck_Full }

	match: [MAX_SLOTS]int
	for &v in match { v = -1 }
	used: [MAX_PLACEHOLDERS]bool
	lphs := l.placeholders[:min(len(l.placeholders), MAX_PLACEHOLDERS)]

	// The primary title and body go to the layout's title and first content placeholder.
	for j in 0 ..< len(lphs) {
		if lphs[j].kind == .Title && match[TITLE_SLOT] < 0 { match[TITLE_SLOT] = j; used[j] = true }
	}
	for j in 0 ..< len(lphs) {
		if is_primary_body_kind(lphs[j].kind) && !used[j] { match[BODY_SLOT] = j; used[j] = true; break }
	}
	// Further placeholders: exact key, then the same kind of content, those
	// with content first.
	for pass in 0 ..< 3 {
		for k in FIRST_EXTRA_SLOT ..< n {
			ph := &s.placeholders[k]
			if match[k] >= 0 || !placeholder_shown(ph, k) { continue }
			if pass == 1 && !placeholder_has_content(ph) { continue }
			for j in 0 ..< len(lphs) {
				if used[j] || !slide_layout_placeholder(lphs[j].kind) { continue }
				hit := pass == 0 ? (lphs[j].kind == ph.kind && lphs[j].index == ph.index) : content_kinds_match(lphs[j].kind, ph.kind)
				if hit { match[k] = j; used[j] = true; break }
			}
		}
	}

	change := Layout_Change{
		before_layout = s.layout_id, after_layout = l.id,
		before_preset = s.layout, after_preset = layout_kind_to_preset(l.kind),
		before_master_shapes = s.show_master_shapes, after_master_shapes = reset ? true : s.show_master_shapes,
	}
	change.kept.allocator, change.removed.allocator, change.added.allocator = d.allocator, d.allocator, d.allocator
	change.before_layers.allocator, change.after_layers.allocator = d.allocator, d.allocator
	ok := false
	defer if !ok { free_layout_change(change, d.allocator) }
	if reserve(&change.kept, n) != nil { return {}, false, .Alloc_Failed }

	// Keys the new layout hands out, so a kept placeholder can step around them.
	Key :: struct { kind: Placeholder_Type, index: u32 }
	keys: [MAX_SLOTS + MAX_PLACEHOLDERS]Key
	key_n := 0
	for j in 0 ..< len(lphs) {
		if used[j] { keys[key_n] = {lphs[j].kind, lphs[j].index}; key_n += 1 }
	}
	removed_ids: [MAX_SLOTS]dagda.Object_Id
	removed_n := 0
	for k in 0 ..< n {
		ph := &s.placeholders[k]
		pc := Layout_Ph_Change{id = ph.field.info.id, before = placeholder_meta(ph), before_rect = ph.field.rect}
		pc.after, pc.after_rect = pc.before, pc.before_rect
		if match[k] >= 0 {
			lph := &lphs[match[k]]
			resolved := clamp_rect_to_slide(layout_placeholder_rect(m, l, lph.kind, lph.index), sw, sh)
			pc.after.present = true
			pc.after.kind, pc.after.index = lph.kind, lph.index
			if ph.locked {
				pc.after.has_rect = ph.field.rect != resolved
			} else {
				pc.after_rect, pc.after.has_rect = resolved, false
				if reset { pc.after.body_props = {} }
			}
		} else if k < FIRST_EXTRA_SLOT || placeholder_has_content(ph) {
			if k < FIRST_EXTRA_SLOT && !placeholder_has_content(ph) { pc.after.present = false }
			pc.after.has_rect = true
			if pc.after.present || len(ph.field.text) > 0 {
				taken :: proc(keys: []Key, kind: Placeholder_Type, index: u32) -> bool {
					for key in keys { if key.kind == kind && key.index == index { return true } }
					return false
				}
				for taken(keys[:key_n], pc.after.kind, pc.after.index) { pc.after.index += 1 }
				keys[key_n] = {pc.after.kind, pc.after.index}
				key_n += 1
			}
		} else {
			cph, cerr := clone_slide_placeholder(ph^, d.allocator)
			if cerr != .None { return {}, false, cerr }
			if _, e := append(&change.removed, cph); e != nil {
				free_slide_placeholder(cph, d.allocator)
				return {}, false, .Alloc_Failed
			}
			removed_ids[removed_n] = ph.field.info.id
			removed_n += 1
			continue
		}
		append(&change.kept, pc)
	}
	shown_after := 0
	for pc, i in change.kept { if pc.after.present || i >= FIRST_EXTRA_SLOT { shown_after += 1 } }
	for j in 0 ..< len(lphs) {
		if !used[j] && slide_layout_placeholder(lphs[j].kind) { shown_after += 1 }
	}
	if shown_after > MAX_PLACEHOLDERS { return {}, false, .Deck_Full }

	added_n := 0
	for j in 0 ..< len(lphs) {
		if used[j] || !slide_layout_placeholder(lphs[j].kind) { continue }
		added_n += 1
	}
	if added_n > 0 && !reserve_shape_ids(d, added_n) { return {}, false, .Alloc_Failed }
	if reserve(&change.added, added_n) != nil { return {}, false, .Alloc_Failed }

	// Nothing changes: the same layout and every placeholder already as it would be.
	same := change.before_layout == change.after_layout && change.before_preset == change.after_preset &&
	        change.before_master_shapes == change.after_master_shapes && removed_n == 0 && added_n == 0
	for pc in change.kept {
		if pc.before != pc.after || pc.before_rect != pc.after_rect { same = false }
	}
	if same { return {}, true, .None }

	if !prepare_layers(s, d.allocator, added_n) { return {}, false, .Alloc_Failed }
	if reserve(&change.before_layers, len(s.layers)) != nil || reserve(&change.after_layers, len(s.layers) + added_n) != nil { return {}, false, .Alloc_Failed }
	if reserve(&s.placeholders, n + added_n) != nil { return {}, false, .Alloc_Failed }

	// Nothing below can fail but the new placeholders' text storage, which is empty.
	for j in 0 ..< len(lphs) {
		if used[j] || !slide_layout_placeholder(lphs[j].kind) { continue }
		lph := &lphs[j]
		nid := fresh_shape_id(d)
		d.shape_ids[u64(nid)] = true
		d.shape_cursor = u64(nid) + 1
		append(&change.added, Slide_Placeholder{
			field   = {info = {id = nid, role = ROLE_PLACEHOLDER}, rect = clamp_rect_to_slide(layout_placeholder_rect(m, l, lph.kind, lph.index), sw, sh)},
			present = true,
			kind    = lph.kind,
			index   = lph.index,
		})
	}
	for lid in s.layers {
		append(&change.before_layers, lid)
		gone := false
		for rid in removed_ids[:removed_n] { if rid == lid { gone = true } }
		if !gone { append(&change.after_layers, lid) }
	}
	for ph in change.added { append(&change.after_layers, ph.field.info.id) }
	ok = true
	return change, false, .None
}

// Applies one side of a layout change. Every allocation it needs has been
// reserved: the slide's placeholder list and layers hold room for the
// larger side.
switch_layout_side :: proc(d: ^Deck, s: ^Slide, change: ^Layout_Change, kind: Change_Kind) {
	undoing := kind == .Undo
	for &pc in change.kept {
		ph := placeholder_by_id(s, pc.id)
		if ph == nil { continue }
		meta, rect := undoing ? pc.before : pc.after, undoing ? pc.before_rect : pc.after_rect
		// Locks change only through set_locked, never with a layout.
		meta.locked = ph.locked
		prior := ph.field.revision
		if placeholder_meta(ph) == meta && ph.field.rect == rect { continue }
		set_placeholder_meta(ph, meta)
		ph.field.rect = rect
		ph.field.revision += 1
		if undoing { rebase_history(d, pc.id, pc.previous_revision, ph.field.revision) }
		// An intervening text-only edit retains its own undo step.
		if kind != .Commit { rebase_history(d, pc.id, prior, ph.field.revision) }
		pc.previous_revision = prior
	}
	take := undoing ? change.added[:] : change.removed[:]
	give := undoing ? change.removed[:] : change.added[:]
	for gone in take {
		for k := len(s.placeholders) - 1; k >= FIRST_EXTRA_SLOT; k -= 1 {
			if s.placeholders[k].field.info.id == gone.field.info.id {
				free_slide_placeholder(s.placeholders[k], d.allocator)
				ordered_remove(&s.placeholders, k)
			}
		}
	}
	for ph in give {
		// The copies hold no text, so only their formatting can fail to clone.
		copy, err := clone_slide_placeholder(ph, d.allocator)
		if err != .None { copy = ph; copy.field.format = {}; copy.unknown_ext = nil; copy.field.text = nil }
		copy.field.revision = d.revision + 1
		append(&s.placeholders, copy)
	}
	layers := undoing ? change.before_layers[:] : change.after_layers[:]
	clear(&s.layers)
	append(&s.layers, ..layers)
	s.layout = undoing ? change.before_preset : change.after_preset
	s.layout_id = undoing ? change.before_layout : change.after_layout
	s.show_master_shapes = undoing ? change.before_master_shapes : change.after_master_shapes
}

record_layout :: proc(d: ^Deck, s: ^Slide, change: ^Layout_Change, actor: Actor, kind: Change_Kind) {
	undoing := kind == .Undo
	switch_layout_side(d, s, change, kind)
	id := dagda.Object_Id(s.id)
	d.revision += 1
	s.layer_revision = d.revision
	if undoing {
		append(&d.redo, Redo_Entry{kind = .Layout, actor = actor, object = id, layout = change^})
	} else {
		append(&d.history, Change{kind = .Layout, actor = actor, object = id, layout = change^,
			before_revision = d.revision-1, after_revision = d.revision})
		if kind == .Commit { clear_redo(d, actor.author) }
	}
	notify(d, {kind = kind, actor = actor, slide = s.id, deck_revision = d.revision})
}

replay_layout :: proc(d: ^Deck, index: int, actor: Actor, undoing: bool) -> Undo_Result {
	id := undoing ? d.history[index].object : d.redo[index].object
	change := undoing ? d.history[index].layout : d.redo[index].layout
	conflict := Undo_Result{err = undoing ? .Undo_Conflict : .Redo_Conflict, object = id}
	s := slide_by_id(d, Slide_Id(id))
	if s == nil || !layout_change_replays(d, s, &change, undoing) { return conflict }
	if !prepare_layout_replay(d, s, &change, undoing) { return {err = .Alloc_Failed, object = id} }
	if undoing {
		ordered_remove(&d.history, index)
	} else {
		if reserve(&d.history, len(d.history)+1) != nil { return {err = .Alloc_Failed} }
		ordered_remove(&d.redo, index)
	}
	record_layout(d, s, &change, actor, undoing ? .Undo : .Redo)
	return {object = id, revision = d.revision}
}

// layout_change_replays reports whether slide s is still as one side of a
// layout change left it, so undo (or redo) can take it to the other side,
// and whether the layout that side names is still in the deck.
layout_change_replays :: proc(d: ^Deck, s: ^Slide, change: ^Layout_Change, undoing: bool) -> bool {
	if s.layout_id != (undoing ? change.after_layout : change.before_layout) { return false }
	if _, l := find_layout(d, undoing ? change.before_layout : change.after_layout); l == nil { return false }
	for pc in change.kept {
		ph := placeholder_by_id(s, pc.id)
		if ph == nil { return false }
		meta, rect := undoing ? pc.after : pc.before, undoing ? pc.after_rect : pc.before_rect
		target := undoing ? pc.before_rect : pc.after_rect
		meta.locked = ph.locked
		if placeholder_meta(ph) != meta || ph.field.rect != rect { return false }
		if ph.locked && target != rect { return false }
	}
	// The placeholders this step takes away must still be empty; those it
	// gives back must not have come back some other way.
	for ph in (undoing ? change.added[:] : change.removed[:]) {
		live := placeholder_by_id(s, ph.field.info.id)
		if live == nil || placeholder_has_content(live) { return false }
	}
	for ph in (undoing ? change.removed[:] : change.added[:]) {
		if placeholder_by_id(s, ph.field.info.id) != nil { return false }
	}
	expected := undoing ? change.after_layers[:] : change.before_layers[:]
	if layer_count(s) != len(expected) { return false }
	for lid, i in expected { if layer_id(s, i) != lid { return false } }
	return true
}

// prepare_layout_replay reserves the room switch_layout_side needs to take
// slide s to the other side of change.
prepare_layout_replay :: proc(d: ^Deck, s: ^Slide, change: ^Layout_Change, undoing: bool) -> bool {
	grow := len(undoing ? change.removed : change.added)
	return prepare_layers(s, d.allocator, grow) && reserve(&s.placeholders, len(s.placeholders) + grow) == nil
}
