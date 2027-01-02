package deck

import "core:math"
import "dagda:dagda"

// Rotation and flip of slide objects: shapes, pictures, lines and text
// boxes, on slides and in master and layout art. A .pptx a:xfrm gives
// them as rot (clockwise, in 60000ths of a degree), flipH and flipV,
// applied about the centre of the object's rectangle: the rectangle is the
// object's box before it turns, as in .pptx, so moving and resizing are
// unchanged. Placeholders (title, body and the others) take none: .pptx
// allows it, but a placeholder's rectangle is inherited from its layout,
// and its text is what a presentation is read by.
//
// A flip mirrors the outline, the fill and a picture's image, but never
// the text: as presentation tools draw it, text turns with the shape, a
// vertical flip turns it a further half turn (text_rotation), and a
// horizontal flip leaves it as it is. A line keeps its flips in its
// line_ends (which corners it runs between), as it always has, so a line's
// transform carries its rotation only.
//
// Saved in the non-critical OBJECT_TRANSFORM sub-tag (0x07) of the
// object's record; see docs/format-v10.md.

// FULL_TURN is 360 degrees in the units of rotation.
FULL_TURN :: 21_600_000
QUARTER_TURN :: FULL_TURN / 4

Object_Transform :: struct {
	rotation: i32, // clockwise, 60000ths of a degree, 0 ..< FULL_TURN
	flip_h, flip_v: bool,
}

// Non-critical Ext_Block sub-tag of a Shape or Text_Box for its transform.
EXT_SUBTAG_OBJECT_TRANSFORM :: u8(0x07)
OBJECT_TRANSFORM_BYTES :: 5

Transform_Op :: enum {Rotate_Right, Rotate_Left, Flip_Horizontal, Flip_Vertical}

// normalize_rotation puts any angle in 60000ths of a degree in 0 ..< FULL_TURN.
normalize_rotation :: proc(r: i64) -> i32 {
	m := r % FULL_TURN
	if m < 0 { m += FULL_TURN }
	return i32(m)
}

valid_transform :: proc(t: Object_Transform) -> bool {
	return t.rotation >= 0 && t.rotation < FULL_TURN
}

// rotation_degrees is the clockwise angle a renderer turns the object by.
rotation_degrees :: proc(t: Object_Transform) -> f64 {
	return f64(t.rotation) / 60_000
}

// text_rotation is the clockwise angle in degrees the object's text turns
// by: a vertical flip turns it upside down rather than mirroring it.
text_rotation :: proc(t: Object_Transform) -> f64 {
	deg := rotation_degrees(t)
	if t.flip_v { deg += 180 }
	return math.mod(deg, 360)
}

// transformed reports whether t draws the object other than upright.
transformed :: proc(t: Object_Transform) -> bool {
	return t != {}
}

// apply_transform_op is t after op. A flip across the slide's vertical
// axis turns the rotation the other way and mirrors the object in its own
// frame; so does a flip across the horizontal axis.
apply_transform_op :: proc(t: Object_Transform, op: Transform_Op) -> Object_Transform {
	out := t
	switch op {
	case .Rotate_Right: out.rotation = normalize_rotation(i64(t.rotation) + QUARTER_TURN)
	case .Rotate_Left: out.rotation = normalize_rotation(i64(t.rotation) - QUARTER_TURN)
	case .Flip_Horizontal:
		out.rotation = normalize_rotation(-i64(t.rotation))
		out.flip_h = !t.flip_h
	case .Flip_Vertical:
		out.rotation = normalize_rotation(-i64(t.rotation))
		out.flip_v = !t.flip_v
	}
	return out
}

// shape_after_op is a shape after op about its own centre: a line's flip
// swaps the corners it runs between instead of setting a flag.
shape_after_op :: proc(sh: Shape, op: Transform_Op) -> Shape {
	out := sh
	out.transform = apply_transform_op(sh.transform, op)
	if sh.kind == .Line {
		out.transform.flip_h, out.transform.flip_v = false, false
		if op == .Flip_Horizontal && sh.rect.width > 1 { out.line_ends ~= 5 }
		if op == .Flip_Vertical && sh.rect.height > 1 { out.line_ends ~= 10 }
	}
	return out
}

// transform_point maps a point of the object's upright rectangle r to where
// t draws it (same units as r).
transform_point :: proc(t: Object_Transform, r: Box_Rect, p: [2]f64) -> [2]f64 {
	cx, cy := f64(r.x) + f64(r.width) / 2, f64(r.y) + f64(r.height) / 2
	dx, dy := p.x - cx, p.y - cy
	if t.flip_h { dx = -dx }
	if t.flip_v { dy = -dy }
	rad := rotation_degrees(t) * math.PI / 180
	cs, sn := math.cos(rad), math.sin(rad)
	return {cx + dx * cs - dy * sn, cy + dx * sn + dy * cs}
}

// transformed_bounds is the upright box around r as t draws it.
transformed_bounds :: proc(t: Object_Transform, r: Box_Rect) -> Box_Rect {
	if t.rotation == 0 || t.rotation == FULL_TURN / 2 { return r }
	x0, y0 := math.F64_MAX, math.F64_MAX
	x1, y1 := -math.F64_MAX, -math.F64_MAX
	for corner in ([4][2]f64{{0, 0}, {1, 0}, {1, 1}, {0, 1}}) {
		p := transform_point(t, r, {f64(r.x) + corner.x * f64(r.width), f64(r.y) + corner.y * f64(r.height)})
		x0, y0, x1, y1 = min(x0, p.x), min(y0, p.y), max(x1, p.x), max(y1, p.y)
	}
	lim :: f64(max(i32) / 2)
	x0, y0 = clamp(math.round(x0), -lim, lim), clamp(math.round(y0), -lim, lim)
	x1, y1 = clamp(math.round(x1), -lim, lim), clamp(math.round(y1), -lim, lim)
	return {i32(x0), i32(y0), i32(x1 - x0), i32(y1 - y0)}
}

// object_transform is the stored transform of a slide object: a shape's or
// a text box's. Placeholders, notes and groups have none.
object_transform :: proc(d: ^Deck, id: dagda.Object_Id) -> (t: Object_Transform, ok: bool) {
	if _, sh, _ := find_shape(d, id); sh != nil { return sh.transform, true }
	if owner, f := field_by_id(d, id); f != nil {
		if b := text_box(owner, id); b != nil && b.live { return b.transform, true }
	}
	return {}, false
}

// can_transform reports whether id is an object that takes a rotation or
// flip: a shape, a text box, or a group holding one.
can_transform :: proc(d: ^Deck, id: dagda.Object_Id) -> bool {
	if s, g := group_slide(d, id); g != nil {
		members: [MAX_LAYERS]dagda.Object_Id
		n := expand_groups(s, []dagda.Object_Id{id}, members[:])
		for m in members[:n] { if _, ok := object_transform(d, m); ok { return true } }
		return false
	}
	_, ok := object_transform(d, id)
	return ok
}

// transform_objects rotates or flips each target on one slide as a single
// undo step. An object turns or flips about its own centre; a group turns
// or flips as a whole, about the centre of its bounds, so its members
// move too. Placeholders are passed over (see above). A locked object
// refuses, as it refuses moving; a stale target is refused.
transform_objects :: proc(d: ^Deck, slide: Slide_Id, targets: []dagda.Action_Target, op: Transform_Op, actor: Actor) -> Commit_Result {
	s := slide_by_id(d, slide)
	if s == nil { return {err = .Unknown_Slide} }
	if len(targets) == 0 || len(targets) > MAX_LAYERS { return {err = .Unknown_Object} }
	sw, sh_h := slide_dimensions(d)
	g := Object_Group{slide = slide}
	g.items.allocator = d.allocator
	fail :: proc(d: ^Deck, g: Object_Group, err: Error, revision: dagda.Revision = 0) -> Commit_Result {
		free_group(d, g)
		return {err = err, revision = revision}
	}
	for target in targets {
		owner, revision := object_revision(d, target.id)
		if owner == nil || owner.id != slide { return fail(d, g, .Unknown_Object) }
		if revision != target.base_revision { return fail(d, g, .Stale_Revision, revision) }
		members: [MAX_LAYERS]dagda.Object_Id
		n := 1
		members[0] = target.id
		pivot: Maybe([2]f64)
		if group_by_id(s, target.id) != nil {
			n = expand_groups(s, []dagda.Object_Id{target.id}, members[:])
			bounds, ok := object_rect(d, s, target.id)
			if !ok { return fail(d, g, .Unknown_Object) }
			pivot = [2]f64{f64(bounds.x) + f64(bounds.width) / 2, f64(bounds.y) + f64(bounds.height) / 2}
		}
		for id in members[:n] {
			if placeholder_by_id(s, id) != nil { continue }
			for item in g.items { if item.id == id { return fail(d, g, .Invalid_Position) } }
			rect, has := object_rect(d, s, id)
			if !has { return fail(d, g, .Unknown_Object) }
			if c, grouped := pivot.?; grouped { rect = rect_about(rect, c, op) }
			if rect.width <= 0 || rect.height <= 0 || !valid_rect_in(rect, sw, sh_h) { return fail(d, g, .Invalid_Position, revision) }
			if _, sh, _ := find_shape(d, id); sh != nil {
				next := shape_after_op(sh^, op)
				next.rect = rect
				if shape_equal(next, sh^, ignore_revision = true) { continue }
				if sh.locked { return fail(d, g, .Object_Locked, revision) }
				after, aerr := clone_shape(next, d.allocator)
				if aerr != .None { return fail(d, g, aerr) }
				expected, eerr := clone_shape(sh^, d.allocator)
				if eerr != .None { free_shape(after, d.allocator); return fail(d, g, eerr) }
				if _, e := append(&g.items, Object_Edit{id = id, kind = .Shape, shape = after, expected_shape = expected}); e != nil {
					free_shape(after, d.allocator); free_shape(expected, d.allocator)
					return fail(d, g, .Alloc_Failed)
				}
				continue
			}
			b := text_box(s, id)
			if b == nil || !b.live { return fail(d, g, .Unknown_Object) }
			if b.locked { return fail(d, g, .Object_Locked, revision) }
			item := Object_Edit{id = id, kind = .Transform, transform = apply_transform_op(b.transform, op), expected_transform = b.transform, rect = rect, expected_rect = b.field.rect}
			if _, e := append(&g.items, item); e != nil { return fail(d, g, .Alloc_Failed) }
		}
	}
	return commit_group(d, g, actor)

	// The rectangle of a group member after op about the group's centre c:
	// its centre turns or mirrors about c, its size is kept.
	rect_about :: proc(r: Box_Rect, c: [2]f64, op: Transform_Op) -> Box_Rect {
		mx, my := f64(r.x) + f64(r.width) / 2, f64(r.y) + f64(r.height) / 2
		dx, dy := mx - c.x, my - c.y
		switch op {
		case .Rotate_Right: mx, my = c.x - dy, c.y + dx
		case .Rotate_Left: mx, my = c.x + dy, c.y - dx
		case .Flip_Horizontal: mx = c.x - dx
		case .Flip_Vertical: my = c.y - dy
		}
		lim :: f64(max(i32) / 2)
		x, y := math.round(mx - f64(r.width) / 2), math.round(my - f64(r.height) / 2)
		if !(abs(x) <= lim && abs(y) <= lim) { return {} }
		return {i32(x), i32(y), r.width, r.height}
	}
}

// set_object_transform gives one shape or text box a transform, for a
// free rotation and for clients that send the result (the edit bridge and
// the hosted editor). A line's flips are refused: they are its line_ends.
set_object_transform :: proc(d: ^Deck, target: dagda.Action_Target, t: Object_Transform, actor: Actor) -> Commit_Result {
	if !valid_transform(t) { return {err = .Invalid_Position} }
	if s, sh, index := find_shape(d, target.id); sh != nil {
		_ = s
		if sh.revision != target.base_revision { return {err = .Stale_Revision, revision = sh.revision} }
		if sh.kind == .Line && (t.flip_h || t.flip_v) { return {err = .Invalid_Position, revision = sh.revision} }
		if sh.transform == t { return {revision = sh.revision} }
		if sh.locked { return {err = .Object_Locked, revision = sh.revision} }
		next := sh^
		next.transform = t
		return modify_shape(d, target, next, index, actor)
	}
	owner, f := field_by_id(d, target.id)
	if f == nil { return {err = .Unknown_Object} }
	b := text_box(owner, target.id)
	if b == nil || !b.live { return {err = .Unknown_Object} }
	if f.revision != target.base_revision { return {err = .Stale_Revision, revision = f.revision} }
	if b.transform == t { return {revision = f.revision} }
	if b.locked { return {err = .Object_Locked, revision = f.revision} }
	g := Object_Group{slide = owner.id}
	g.items.allocator = d.allocator
	if _, e := append(&g.items, Object_Edit{id = target.id, kind = .Transform, transform = t, expected_transform = b.transform, rect = f.rect, expected_rect = f.rect}); e != nil {
		free_group(d, g)
		return {err = .Alloc_Failed}
	}
	return commit_group(d, g, actor)
}
