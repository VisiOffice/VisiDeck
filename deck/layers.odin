package deck

import "core:mem"
import "dagda:dagda"

ROLE_TEXT_BOX :: "slide.text_box"
MAX_LAYERS :: MAX_SLIDE_OBJECTS + MAX_PLACEHOLDERS

Text_Box :: struct {
	field:        Field,
	live:         bool,
	default_size: u16, // hundredths of a point (0 = inherit, 1..40000)
	body_props:   Text_Body_Props,
	// Rotation and flip about the box's centre (transform.odin).
	transform:    Object_Transform,
	locked:       bool,
	name:         Name_Text,
	hidden:       bool,
	unknown_ext:  []u8,
}

box_points :: proc(b: ^Text_Box) -> u16 {
	if b == nil || b.default_size == 0 { return 22 }
	return max(u16(1), b.default_size / 100)
}

live_box_count :: proc(s: ^Slide) -> (n: int) {
	if s == nil { return 0 }
	for b in s.boxes {
		if b.live { n += 1 }
	}
	return n
}

slide_object_count :: proc(s: ^Slide) -> int {
	if s == nil { return 0 }
	return len(s.shapes) + live_box_count(s)
}

Layer_Change :: struct {
	slide: Slide_Id,
	id: dagda.Object_Id,
	from, to: int,
	previous, next: dagda.Object_Id,
	hash: u64,
	points: u16,
	rect: Box_Rect,
}

text_box :: proc(s: ^Slide, id: dagda.Object_Id) -> ^Text_Box {
	if s == nil || id == 0 { return nil }
	for &box in s.boxes { if box.field.info.id == id { return &box } }
	return nil
}

layer_count :: proc(s: ^Slide) -> int {
	return len(s.layers) == 0 ? len(s.shapes)+2 : len(s.layers)
}

layer_id :: proc(s: ^Slide, at: int) -> dagda.Object_Id {
	if len(s.layers) != 0 { return s.layers[at] }
	if at < len(s.shapes) { return s.shapes[at].id }
	return at == len(s.shapes) ? title_field(s).info.id : body_field(s).info.id
}

layer_index :: proc(s: ^Slide, id: dagda.Object_Id) -> int {
	for i in 0..<layer_count(s) { if layer_id(s, i) == id { return i } }
	return -1
}

layer_visible :: proc(s: ^Slide, id: dagda.Object_Id) -> bool {
	// An absent primary title or body is a stand-in, shown only once it has
	// text. On a Blank slide the primary title and body show only with text.
	for &ph in s.placeholders[:min(len(s.placeholders), FIRST_EXTRA_SLOT)] {
		if ph.field.info.id == id && (!ph.present || s.layout == .Blank) { return len(ph.field.text) != 0 }
	}
	return true
}

prepare_layers :: proc(s: ^Slide, alloc: mem.Allocator, extra: int) -> bool {
	n := layer_count(s)
	s.layers.allocator = alloc
	if reserve(&s.layers, n+extra) != nil { return false }
	if len(s.layers) == 0 {
		for sh in s.shapes { append(&s.layers, sh.id) }
		append(&s.layers, title_field(s).info.id, body_field(s).info.id)
	}
	return true
}

put_layer :: proc(s: ^Slide, id: dagda.Object_Id, from, to: int) {
	if from >= 0 { ordered_remove(&s.layers, from) }
	if to >= 0 {
		append(&s.layers, id)
		copy(s.layers[to+1:], s.layers[to: len(s.layers)-1])
		s.layers[to] = id
	}
}

free_text_box :: proc(box: Text_Box, alloc: mem.Allocator) {
	free_format(box.field.format)
	delete(box.field.text, alloc)
	delete(box.unknown_ext, alloc)
}

free_text_boxes :: proc(s: ^Slide, alloc: mem.Allocator) {
	for box in s.boxes {
		free_text_box(box, alloc)
	}
	delete(s.boxes)
	delete(s.layers)
}

clone_box :: proc(source: ^Text_Box, alloc: mem.Allocator) -> (box: Text_Box, err: Error) {
	box = source^
	box.field.text = nil
	box.field.format = {}
	box.unknown_ext = nil
	box.field.text = clone_text(string(source.field.text), alloc) or_return
	f, e := clone_format(source.field.format, alloc)
	if e != .None { delete(box.field.text, alloc); return {}, e }
	box.field.format = f
	ext, eerr := clone_bytes(source.unknown_ext, alloc)
	if eerr != .None { free_format(box.field.format); delete(box.field.text, alloc); return {}, eerr }
	box.unknown_ext = ext
	return
}

object_hash :: proc(s: ^Slide) -> u64 {
	h := shape_list_hash(s.shapes[:])
	h = (h ~ text_hash(s.unknown_ext)) * 1099511628211
	if len(s.groups) > 0 || len(s.group_links) > 0 { h = (h ~ tree_hash(s, false)) * 1099511628211 }
	// The primary title and body have their own text hashes in Slide_State.
	for &ph in s.placeholders[:min(len(s.placeholders), FIRST_EXTRA_SLOT)] {
		h = (h ~ text_hash(ph.name.bytes[:ph.name.length]) ~ text_hash(ph.unknown_ext)) * 1099511628211
	}
	for i in 0..<layer_count(s) {
		id := layer_id(s, i)
		h = (h ~ u64(id))*1099511628211
		if b := text_box(s, id); b != nil {
			h = (h ~ field_hash(&b.field) ~ u64(b.default_size) ~ body_props_hash(b.body_props))*1099511628211
			h = (h ~ u64(b.locked ? 1 : 0) ~ (u64(b.hidden ? 1 : 0) << 1) ~ text_hash(b.name.bytes[:b.name.length]) ~ text_hash(b.unknown_ext))*1099511628211
			for v in ([4]i32{b.field.rect.x, b.field.rect.y, b.field.rect.width, b.field.rect.height}) {
				h = (h ~ u64(u32(v)))*1099511628211
			}
			if b.transform != {} {
				h = (h ~ u64(u32(b.transform.rotation)) ~ u64(b.transform.flip_h) << 32 ~ u64(b.transform.flip_v) << 33)*1099511628211
			}
		}
	}
	for &ph in extra_placeholders(s) {
		h = (h ~ u64(ph.field.info.id) ~ u64(ph.kind) ~ (u64(ph.index) << 8))*1099511628211
		h = (h ~ field_hash(&ph.field) ~ body_props_hash(ph.body_props))*1099511628211
		h = (h ~ u64(ph.has_rect ? 1 : 0) ~ (u64(ph.locked ? 1 : 0) << 1) ~ (u64(ph.has_image ? 1 : 0) << 2) ~ (u64(ph.hidden ? 1 : 0) << 3))*1099511628211
		h = (h ~ text_hash(ph.name.bytes[:ph.name.length]) ~ text_hash(ph.unknown_ext))*1099511628211
		for v in ([4]i32{ph.field.rect.x, ph.field.rect.y, ph.field.rect.width, ph.field.rect.height}) {
			h = (h ~ u64(u32(v)))*1099511628211
		}
		if ph.has_image {
			img := ph.image
			h = (h ~ text_hash(img[:]))*1099511628211
		}
	}
	return h
}

object_revision :: proc(d: ^Deck, id: dagda.Object_Id) -> (s: ^Slide, revision: dagda.Revision) {
	if owner, field := field_by_id(d, id); field != nil { return owner, field.revision }
	if owner, sh, _ := find_shape(d, id); sh != nil { return owner, sh.revision }
	if owner, g := group_slide(d, id); g != nil { return owner, g.revision }
	return
}

insert_text_box :: proc(d: ^Deck, slide: Slide_Id, rect: Box_Rect, actor: Actor, source: ^Text_Box = nil, points: u16 = 22) -> (dagda.Object_Id, Error) {
	s := slide_by_id(d, slide)
	if s == nil { return 0, .Unknown_Slide }
	if slide_object_count(s) >= MAX_SLIDE_OBJECTS || layer_count(s) >= MAX_LAYERS { return 0, .Deck_Full }
	if !valid_rect_for_deck(d, rect) || points == 0 || points>400 { return 0, .Invalid_Position }
	original: Text_Box
	if source != nil { original = source^ }
	slot := len(s.boxes)
	for box, i in s.boxes { if box.field.info.id == 0 { slot = i; break } }
	s.boxes.allocator = d.allocator
	if !reserve_shape_ids(d, 1) || reserve(&s.boxes, slot+1) != nil || !reserve_insert(d) { return 0, .Alloc_Failed }
	box := Text_Box{default_size = points * 100}
	if source != nil {
		cloned, err := clone_box(&original, d.allocator)
		if err != .None { return 0, err }
		box = cloned
		box.locked = false // a copy starts unlocked
	}
	if !prepare_layers(s, d.allocator, 1) {
		free_text_box(box, d.allocator)
		return 0, .Alloc_Failed
	}
	id := fresh_shape_id(d)
	box.field.info = {id = id, role = ROLE_TEXT_BOX}
	box.field.rect = rect
	d.shape_ids[u64(id)] = true
	d.shape_cursor = u64(id)+1
	if slot == len(s.boxes) { append(&s.boxes, box) } else { s.boxes[slot] = box }
	record_layer(d, s, {slide = slide, id = id, from = -1, to = len(s.layers)}, actor, .Commit)
	return id, .None
}

change_layer :: proc(d: ^Deck, target: dagda.Action_Target, to: int, actor: Actor, apply := true) -> Commit_Result {
	s, rev := object_revision(d, target.id)
	if s == nil { return {err = .Unknown_Object} }
	if rev != target.base_revision { return {revision = rev, err = .Stale_Revision} }
	from := layer_index(s, target.id)
	if from<0 || to < -1 || to >= layer_count(s) || (to == -1 && text_box(s, target.id) == nil) { return {revision = rev, err = .Invalid_Position} }
	if from != to && object_locked(d, target.id) { return {revision = rev, err = .Object_Locked} }
	if !apply || from == to { return {revision = rev} }
	if !reserve_insert(d) || !prepare_layers(s, d.allocator, 0) { return {err = .Alloc_Failed} }
	record_layer(d, s, {slide = s.id, id = target.id, from = from, to = to}, actor, .Commit)
	return {revision = d.revision, changed = true}
}

record_layer :: proc(d: ^Deck, s: ^Slide, op: Layer_Change, actor: Actor, kind: Change_Kind) {
	step := op
	if op.from >= 0 {
		step.previous = op.from>0 ? s.layers[op.from-1] : 0
		step.next = op.from+1<len(s.layers) ? s.layers[op.from+1] : 0
	}
	d.revision += 1
	s.layer_revision = d.revision
	f: ^Field
	if b := text_box(s, op.id); b != nil {
		f = &b.field
		b.live = op.to >= 0
		step.hash, step.rect, step.points = field_hash(f), f.rect, b.default_size
	} else if ph := placeholder_by_id(s, op.id); ph != nil { f = &ph.field }
	else if _, sh, _ := find_shape(d, op.id); sh != nil { sh.revision = d.revision }
	if f != nil {
		rebase_history(d, op.id, f.revision, d.revision)
		f.revision = d.revision
	}
	put_layer(s, op.id, op.from, op.to)
	if kind == .Undo {
		step.from, step.to = step.to, step.from
		append(&d.redo, Redo_Entry{kind = .Layer_Edit, object = op.id, actor = actor, layer = step})
	} else {
		append(&d.history, Change{kind = .Layer_Edit, object = op.id, actor = actor, layer = step, before_revision = d.revision-1, after_revision = d.revision})
		if kind == .Commit { clear_redo(d, actor.author) }
	}
	notify(d, {kind = kind, actor = actor, slide = s.id, shape = op.id, deck_revision = d.revision})
}

replay_layer :: proc(d: ^Deck, index: int, actor: Actor, undoing: bool) -> Undo_Result {
	op := undoing ? d.history[index].layer : d.redo[index].layer
	if undoing { op.from, op.to = op.to, op.from }
	bad := Undo_Result{err = undoing ? .Undo_Conflict : .Redo_Conflict, object = op.id}
	s := slide_by_id(d, op.slide)
	if s == nil { return bad }
	at := layer_index(s, op.id)
	if (op.from<0) != (at<0) { return bad }
	if at >= 0 && object_locked(d, op.id) { return bad }
	if op.to<0 {
		b := text_box(s, op.id)
		if b == nil || field_hash(&b.field) != op.hash || b.field.rect != op.rect || b.default_size != op.points { return bad }
		op.from = at
	} else {
		if at<0 && (slide_object_count(s) >= MAX_SLIDE_OBJECTS || layer_count(s) >= MAX_LAYERS || text_box(s, op.id) == nil) { return bad }
		if at >= 0 && at != op.from { return bad }
		to := layer_index(s, op.next)
		if to<0 {
			p := layer_index(s, op.previous)
			if p >= 0 { to = p+1 }
		}
		if to >= 0 {
			if at >= 0 && at<to { to -= 1 }
			op.to = to
		} else { op.to = clamp(op.to, 0, len(s.layers)-int(at >= 0)) }
	}
	if !undoing && reserve(&d.history, len(d.history)+1) != nil { return {err = .Alloc_Failed} }
	if op.from<0 && reserve(&s.layers, len(s.layers)+1) != nil { return {err = .Alloc_Failed} }
	if undoing { ordered_remove(&d.history, index) } else { ordered_remove(&d.redo, index) }
	record_layer(d, s, op, actor, undoing ? .Undo : .Redo)
	return {object = op.id, revision = d.revision}
}

set_box_size :: proc(d: ^Deck, target: dagda.Action_Target, points: int, actor: Actor, apply := true) -> Commit_Result {
	s, f := field_by_id(d, target.id)
	if f == nil || f.info.role != ROLE_TEXT_BOX { return {err = .Unknown_Object} }
	if f.revision != target.base_revision { return {revision = f.revision, err = .Stale_Revision} }
	if points < 1 || points > 400 { return {revision = f.revision, err = .Invalid_Position} }
	box := text_box(s, target.id)
	next_size := u16(points) * 100
	if !apply || box.default_size == next_size { return {revision = f.revision} }
	if !reserve_insert(d) { return {err = .Alloc_Failed} }
	clear_redo(d, actor.author)
	record_box_size(d, s, box, {box.default_size, next_size}, actor, .Commit)
	return {revision = f.revision, changed = true}
}

record_box_size :: proc(d: ^Deck, s: ^Slide, b: ^Text_Box, sizes: [2]u16, actor: Actor, kind: Change_Kind) {
	before := b.field.revision
	d.revision += 1
	rebase_history(d, b.field.info.id, before, d.revision)
	b.field.revision = d.revision
	if kind == .Undo {
		b.default_size = sizes[0]
		append(&d.redo, Redo_Entry{kind = .Box_Size, object = b.field.info.id, actor = actor, point_sizes = sizes})
	} else {
		b.default_size = sizes[1]
		append(&d.history, Change{kind = .Box_Size, object = b.field.info.id, actor = actor, point_sizes = sizes, before_revision = before, after_revision = d.revision})
	}
	notify(d, {kind = kind, actor = actor, slide = s.id, shape = b.field.info.id, deck_revision = d.revision})
}

replay_box_size :: proc(d: ^Deck, index: int, actor: Actor, undoing: bool) -> Undo_Result {
	id := undoing ? d.history[index].object : d.redo[index].object
	sizes := undoing ? d.history[index].point_sizes : d.redo[index].point_sizes
	s, f := field_by_id(d, id)
	if f == nil || text_box(s, id).default_size != sizes[int(undoing)] {
		return {object = id, err = undoing ? .Undo_Conflict : .Redo_Conflict}
	}
	if undoing { ordered_remove(&d.history, index) }
	else {
		if reserve(&d.history, len(d.history)+1) != nil { return {err = .Alloc_Failed} }
		ordered_remove(&d.redo, index)
	}
	record_box_size(d, s, text_box(s, id), sizes, actor, undoing ? .Undo : .Redo)
	return {object = id, revision = d.revision}
}

// Free_Text is text the editor draws in its own rectangle, apart from the
// slide's primary title and body: a live text box or a further
// placeholder. default_size is its unformatted text size in hundredths of
// a point.
Free_Text :: struct {
	field:        ^Field,
	box:          ^Text_Box,
	placeholder:  ^Slide_Placeholder,
	default_size: u16,
}

// next_free_text walks a slide's live text boxes, then its further
// placeholders: `it := 0; for t in next_free_text(d, s, &it) {...}`.
next_free_text :: proc(d: ^Deck, s: ^Slide, it: ^int) -> (t: Free_Text, ok: bool) {
	if s == nil { return }
	for it^ < len(s.boxes) {
		b := &s.boxes[it^]
		it^ += 1
		if b.live {
			return {field = &b.field, box = b, default_size = b.default_size != 0 ? b.default_size : 2200}, true
		}
	}
	k := FIRST_EXTRA_SLOT + it^ - len(s.boxes)
	if k < len(s.placeholders) {
		it^ += 1
		ph := &s.placeholders[k]
		return {field = &ph.field, placeholder = ph, default_size = placeholder_text_size(d, s, ph)}, true
	}
	return
}

// free_text finds a live text box or further placeholder by its ID.
free_text :: proc(d: ^Deck, s: ^Slide, id: dagda.Object_Id) -> (t: Free_Text, ok: bool) {
	if s == nil || id == 0 { return }
	if b := text_box(s, id); b != nil && b.live {
		return {field = &b.field, box = b, default_size = b.default_size != 0 ? b.default_size : 2200}, true
	}
	if ph := placeholder_by_id(s, id); ph != nil && placeholder_slot(s, id) >= FIRST_EXTRA_SLOT {
		return {field = &ph.field, placeholder = ph, default_size = placeholder_text_size(d, s, ph)}, true
	}
	return
}

// is_free_text reports whether id is a live text box or further placeholder.
is_free_text :: proc(s: ^Slide, id: dagda.Object_Id) -> bool {
	if b := text_box(s, id); b != nil && b.live { return true }
	return s != nil && id != 0 && placeholder_slot(s, id) >= FIRST_EXTRA_SLOT
}

// placeholder_text_size is the size a placeholder's unformatted text takes
// from its layout and master, in hundredths of a point.
placeholder_text_size :: proc(d: ^Deck, s: ^Slide, ph: ^Slide_Placeholder) -> u16 {
	size := resolve_character(d, s, 0, {}, true, ph.kind, ph.index).size
	return size != 0 ? size : 2200
}

// append_placeholder puts a new, empty placeholder on top of a slide that
// is still being built, outside undo, for importers. A key the slide
// already uses moves to the next free index.
append_placeholder :: proc(d: ^Deck, s: ^Slide, kind: Placeholder_Type, index: u32, rect: Box_Rect, has_rect: bool) -> (^Slide_Placeholder, Error) {
	if slide_placeholder_count(s) >= MAX_PLACEHOLDERS || layer_count(s) >= MAX_LAYERS { return nil, .Deck_Full }
	if !reserve_shape_ids(d, 1) || !prepare_layers(s, d.allocator, 1) || reserve(&s.placeholders, len(s.placeholders) + 1) != nil {
		return nil, .Alloc_Failed
	}
	key_kind, key_index := unique_placeholder_key(s, -1, kind, index)
	id := fresh_shape_id(d)
	d.shape_ids[u64(id)] = true
	d.shape_cursor = u64(id) + 1
	d.revision += 1
	append(&s.placeholders, Slide_Placeholder{
		field    = {info = {id = id, role = ROLE_PLACEHOLDER}, revision = d.revision, rect = rect},
		present  = true,
		kind     = key_kind,
		index    = key_index,
		has_rect = has_rect,
	})
	append(&s.layers, id)
	s.layer_revision = d.revision
	return &s.placeholders[len(s.placeholders) - 1], .None
}
