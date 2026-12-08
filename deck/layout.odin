package deck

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

Layout_Change :: struct {
	before, after:                  Placement,
	before_layout, after_layout:    Layout_Id,
	before_title_meta, after_title_meta: Placeholder_Meta,
	before_body_meta, after_body_meta:   Placeholder_Meta,
	previous_revisions:             [2]dagda.Revision,
}

placement_of :: proc(s: ^Slide) -> Placement {
	return {s.layout, s.title.rect, s.body.rect}
}

valid_rect :: proc(rect: Box_Rect) -> bool {
	return rect.width > 0 && rect.height > 0 &&
	       rect.x < SLIDE_WIDTH_EMU && rect.y < SLIDE_HEIGHT_EMU &&
	       i64(rect.x) + i64(rect.width) > 0 && i64(rect.y) + i64(rect.height) > 0
}

check_box_rect :: proc(deck: ^Deck, box: dagda.Action_Target, rect: Box_Rect) -> Commit_Result {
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

set_box_rect :: proc{edit_box_rect, group_box_rect}

edit_box_rect :: proc(d: ^Deck, box: dagda.Action_Target, rect: Box_Rect, actor: Actor) -> Commit_Result {
	return write_box_rect(d, box, rect, actor, nil)
}

// A layout reserves and owns the single history entry for both writes.
@(private="file")
Box_Group :: struct {doc: ^Deck, slide: ^Slide, actor: Actor}

@(private="file")
group_box_rect :: proc(group: Box_Group, box: dagda.Action_Target, rect: Box_Rect) -> Commit_Result {
	return write_box_rect(group.doc, box, rect, group.actor, group.slide)
}

@(private="file")
write_box_rect :: proc(deck: ^Deck, box: dagda.Action_Target, rect: Box_Rect, actor: Actor, grouped: ^Slide) -> Commit_Result {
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
	if grouped != nil {
		assert(field == &grouped.title || field == &grouped.body)
		field.rect = rect
		field.revision += 1
		return {revision = field.revision, changed = true}
	}
	return commit_field(deck, field, nil, rect, true, actor)
}

// The editor is the reference layout. Keep the calculation in f64 until
// converting to canvas units so the origin and scale each round only once.
slide_bounds :: proc(rect: Box_Rect, sheet: dagda.Rect) -> dagda.Rect {
	sx := f64(sheet.width) / SLIDE_WIDTH_EMU
	sy := f64(sheet.height) / SLIDE_HEIGHT_EMU
	return {
		x = f32(f64(sheet.x) + f64(rect.x) * sx),
		y = f32(f64(sheet.y) + f64(rect.y) * sy),
		width = f32(f64(rect.width) * sx),
		height = f32(f64(rect.height) * sy),
	}
}

// Map the document box into a view. Each view retains its original text
// insets and line lengths at the default layout. Displacements scale with
// the sheet, and sizes scale in proportion to the stored box.
project_box :: proc(rect, initial: Box_Rect, sheet, initial_bounds: dagda.Rect) -> dagda.Rect {
	return {
		x = initial_bounds.x + f32(i64(rect.x) - i64(initial.x)) * sheet.width / SLIDE_WIDTH_EMU,
		y = initial_bounds.y + f32(i64(rect.y) - i64(initial.y)) * sheet.height / SLIDE_HEIGHT_EMU,
		width = initial_bounds.width * (f32(rect.width) / f32(initial.width)),
		height = initial_bounds.height * (f32(rect.height) / f32(initial.height)),
	}
}

apply_layout :: proc(d: ^Deck, id: Slide_Id, layout: Slide_Layout, actor: Actor) -> Commit_Result {
	s := slide_by_id(d, id)
	if s == nil { return {err = .Unknown_Slide} }
	sw, sh := slide_dimensions(d)
	next := layout_placement(layout)
	next.title = clamp_rect_to_slide(next.title, sw, sh)
	next.body = clamp_rect_to_slide(next.body, sw, sh)
	preset := next
	before := placement_of(s)
	// A locked placeholder keeps its geometry through a layout change or reset.
	if s.title_meta.locked { next.title = before.title }
	if s.body_meta.locked { next.body = before.body }
	if before == next { return {revision = d.revision} }
	if !valid_rect_in(next.title, sw, sh) || !valid_rect_in(next.body, sw, sh) { return {err = .Invalid_Position} }
	if reserve(&d.history, len(d.history)+1) != nil || !reserve_undo_entry(d) { return {err = .Alloc_Failed} }
	after_title_meta := s.title_meta
	after_body_meta := s.body_meta
	t_kind, t_idx, t_matched := unique_placeholder_key(s, .Title, 0, s.title_meta.kind, s.title_meta.index)
	want_body_kind := layout == .Title_Slide ? Placeholder_Type.Subtitle : Placeholder_Type.Body
	b_kind, b_idx, b_matched := unique_placeholder_key(
		s, want_body_kind, 1, s.body_meta.kind, s.body_meta.index,
		has_sibling = true, sibling_kind = t_kind, sibling_index = t_idx,
	)
	if layout == .Blank {
		after_title_meta.present = len(s.title.text) > 0
		after_title_meta.kind = t_kind
		after_title_meta.index = t_idx
		after_title_meta.has_rect = true
		after_body_meta.present = len(s.body.text) > 0
		after_body_meta.kind = b_kind
		after_body_meta.index = b_idx
		after_body_meta.has_rect = true
	} else {
		after_title_meta.present = true
		after_title_meta.kind = t_kind
		after_title_meta.index = t_idx
		after_title_meta.has_rect = !t_matched
		after_body_meta.present = true
		after_body_meta.kind = b_kind
		after_body_meta.index = b_idx
		after_body_meta.has_rect = !b_matched
	}
	// A kept rect inherits from the new layout only where they agree.
	if s.title_meta.locked && layout != .Blank { after_title_meta.has_rect = next.title != preset.title || !t_matched }
	if s.body_meta.locked && layout != .Blank { after_body_meta.has_rect = next.body != preset.body || !b_matched }
	if int(after_title_meta.present) + int(after_body_meta.present) + len(s.extra_placeholders) > MAX_PLACEHOLDERS {
		return {err = .Deck_Full}
	}
	change := Layout_Change{
		before             = before,
		after              = next,
		before_layout      = s.layout_id,
		after_layout       = layout_id_for_preset(d, layout),
		before_title_meta  = s.title_meta,
		after_title_meta   = after_title_meta,
		before_body_meta   = s.body_meta,
		after_body_meta    = after_body_meta,
		previous_revisions = {s.title.revision, s.body.revision},
	}
	record_layout(d, s, change, actor, .Commit)
	return {revision = d.revision, changed = true}
}

reset_slide :: proc(d: ^Deck, id: Slide_Id, actor: Actor) -> Commit_Result {
	s := slide_by_id(d, id)
	if s == nil { return {err = .Unknown_Slide} }
	return apply_layout(d, id, s.layout, actor)
}

// Both rectangles are either presets or previously validated document geometry.
// All fallible allocations precede this point and observers see only the final pair.
record_layout :: proc(d: ^Deck, s: ^Slide, change: Layout_Change, actor: Actor, kind: Change_Kind) {
	undoing := kind == .Undo
	next := undoing ? change.before : change.after
	group := Box_Group{d, s, actor}
	prev := [2]dagda.Revision{s.title.revision, s.body.revision}
	for field, i in ([2]^Field{&s.title, &s.body}) {
		rect := i == 0 ? next.title : next.body
		result := set_box_rect(group, {id = field.info.id, base_revision = field.revision}, rect)
		assert(result.err == .None)
		if result.changed && undoing {
			rebase_history(d, field.info.id, change.previous_revisions[i], result.revision)
		}
		// An intervening text-only edit retains its own undo step.
		if result.changed && kind != .Commit {
			rebase_history(d, field.info.id, prev[i], result.revision)
		}
	}
	s.layout = next.layout
	s.layout_id = undoing ? change.before_layout : change.after_layout
	// Locks change only through set_locked, never with a layout.
	locks := [2]bool{s.title_meta.locked, s.body_meta.locked}
	s.title_meta = undoing ? change.before_title_meta : change.after_title_meta
	s.body_meta = undoing ? change.before_body_meta : change.after_body_meta
	s.title_meta.locked, s.body_meta.locked = locks[0], locks[1]
	id := dagda.Object_Id(s.id)
	d.revision += 1
	if undoing {
		append(&d.redo, Redo_Entry{kind = .Layout, actor = actor, object = id, layout = change})
	} else {
		entry := change
		entry.previous_revisions = prev
		append(&d.history, Change{kind = .Layout, actor = actor, object = id, layout = entry,
			before_revision = d.revision-1, after_revision = d.revision})
		if kind == .Commit { clear_redo(d, actor.author) }
	}
	notify(d, {kind = kind, actor = actor, slide = s.id, deck_revision = d.revision})
}

replay_layout :: proc(d: ^Deck, index: int, actor: Actor, undoing: bool) -> Undo_Result {
	id := undoing ? d.history[index].object : d.redo[index].object
	change := undoing ? d.history[index].layout : d.redo[index].layout
	s := slide_by_id(d, Slide_Id(id))
	expected := undoing ? change.after : change.before
	target := undoing ? change.before : change.after
	if s == nil || placement_of(s) != expected ||
	   (s.title_meta.locked && target.title != expected.title) || (s.body_meta.locked && target.body != expected.body) {
		return {err = undoing ? .Undo_Conflict : .Redo_Conflict, object = id}
	}
	if undoing {
		ordered_remove(&d.history, index)
	} else {
		if reserve(&d.history, len(d.history)+1) != nil { return {err = .Alloc_Failed} }
		ordered_remove(&d.redo, index)
	}
	record_layout(d, s, change, actor, undoing ? .Undo : .Redo)
	return {object = id, revision = d.revision}
}
