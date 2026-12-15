package deck

import "core:math"
import "core:unicode/utf8"
import "dagda:dagda"

// Stack layout (#86). A group can lay its children out as a row or a
// column: in order, with a gap between them and padding inside the group,
// aligned across the stack to its start, centre or end. When a child's text
// grows or shrinks, or a child is added, removed, resized, hidden or
// reordered, the stack places its children again.
//
// Rules.
//   - Order. A stack's children are its direct children in stacking order,
//     back to front: the backmost is first (leftmost in a row, topmost in a
//     column). Reordering a child (stack_move, a drag on the desktop) moves
//     it in the stacking order among its siblings, so a reader that knows
//     nothing of stacks still stacks them the same way.
//   - Frame. The stack keeps its outer rectangle, padding included; it is
//     the group's bounds. Along each axis the frame either hugs its children
//     (hug_width, hug_height: their extent plus the padding) or keeps its
//     size. Moving the group moves the frame; resizing it sets the frame and
//     stops it hugging along each axis the resize changed.
//   - Child sizes, each axis apart (Stack_Child):
//       Fixed  the child keeps its size.
//       Hug    text fits its box: width to its longest line, height to its
//              wrapped lines; a stack inside a stack to its own content.
//       Fill   along the stack, an equal share of the room left in a frame
//              that does not hug; across it, the stack's full inner size.
//       Auto   (the default) Hug for the height of an object with text,
//              Fixed otherwise.
//     Pictures, lines and plain groups always keep their size and only move.
//   - Hidden children take no space and do not move. Objects that are not
//     on the slide (empty placeholders) count as hidden.
//   - Locks. A stack holding a locked object anywhere inside it is frozen:
//     it does not lay out until the object is unlocked, and its settings
//     cannot change, as a group with a locked object cannot move.
//   - Nesting. A stack's child may be a stack; its size is worked out first
//     and the outer stack places it. A plain group in a stack moves as one
//     piece.
//
// Storage. The layout is stored on the group (Slide_Group.stack, .frame)
// and each child's sizing on its link or group record (.size), all saved
// in the slide's SLIDE_STACKS sub-tag (stack_codec.odin). Every child's
// computed rectangle is stored as its ordinary rectangle, so renderers,
// exporters and readers that know nothing of stacks draw each object
// where it belongs.
//
// History. After every change the deck lays out the stacks of the slide
// it touched (stack_reflow, called from notify). What moves is recorded
// with that change, in its author's undo step, so undo puts every child
// back with the edit that moved it. Undo and redo lay the stacks out again
// afterwards, which makes two authors editing one stack converge on the
// layout their combined content gives.

ROLE_STACK :: "slide.stack"

Stack_Direction :: enum u8 {None, Row, Column}
Stack_Align :: enum u8 {Start, Center, End}
Stack_Size :: enum u8 {Auto, Fixed, Hug, Fill}

// Stack_Layout is a group's stack settings. gap and padding are in EMU.
Stack_Layout :: struct {
	direction:  Stack_Direction,
	align:      Stack_Align,
	hug_width:  bool,
	hug_height: bool,
	gap:        i32,
	padding:    i32,
}

Stack_Child :: struct {
	width, height: Stack_Size,
}

EMU_PER_POINT :: 12_700
// Gap and padding may each be at most the slide's width.
MAX_STACK_SPACING :: i32(SLIDE_WIDTH_EMU)

// The editor's text insets and line spacing, which hugging text allows for
// so text fits its box on the canvas as well as in exports (Dagda's text
// fields pad 16 points across and 12 down, and space lines 1.35 apart).
STACK_TEXT_INSET_X_PT :: f32(16)
STACK_TEXT_INSET_Y_PT :: f32(12)
STACK_LINE_SPACING :: f32(1.35)

// Stack_Text_Measure measures a field's text at points (its runs may be
// larger) wrapped at wrap_pt: the sum of its lines' heights in points
// (each line as tall as its largest run) and the width of its longest
// unwrapped line. A host with fonts installs one (export.install_stack_measure)
// so hugging text uses the same advances as the PDF and PNG layout; without
// one, an estimate is used.
Stack_Text_Measure :: #type proc(field: ^Field, points: f32, wrap_pt: f32) -> (lines_pt: f32, longest_pt: f32)
stack_text_measure: Stack_Text_Measure

stack_hash :: proc(st: Stack_Layout, frame: Box_Rect, size: Stack_Child) -> u64 {
	h: u64 = 14695981039346656037
	vals := [?]i64{i64(st.direction), i64(st.align), i64(st.hug_width), i64(st.hug_height), i64(st.gap), i64(st.padding),
		i64(frame.x), i64(frame.y), i64(frame.width), i64(frame.height), i64(size.width), i64(size.height)}
	for v in vals { h = (h ~ u64(v)) * 1099511628211 }
	return h
}

// --- Queries ---

// stack_of is a group's stack settings, or nil when id is not a stack.
stack_of :: proc(s: ^Slide, id: dagda.Object_Id) -> ^Stack_Layout {
	g := group_by_id(s, id)
	if g == nil || g.stack.direction == .None { return nil }
	return &g.stack
}

// stack_frame is a stack's stored frame.
stack_frame :: proc(s: ^Slide, id: dagda.Object_Id) -> (Box_Rect, bool) {
	g := group_by_id(s, id)
	if g == nil || g.stack.direction == .None { return {}, false }
	return g.frame, true
}

// stack_holding is the stack directly holding id, or 0.
stack_holding :: proc(s: ^Slide, id: dagda.Object_Id) -> dagda.Object_Id {
	p := group_of(s, id)
	if p == 0 || stack_of(s, p) == nil { return 0 }
	return p
}

// stack_child_size is how id sizes in the stack holding it.
stack_child_size :: proc(s: ^Slide, id: dagda.Object_Id) -> Stack_Child {
	if g := group_by_id(s, id); g != nil { return g.size }
	for link in s.group_links { if link.object == id { return link.size } }
	return {}
}

// stack_children writes the children a stack lays out, in order: its
// direct children that are shown.
stack_children :: proc(s: ^Slide, group: dagda.Object_Id, out: []dagda.Object_Id) -> int {
	kids: [MAX_LAYERS + MAX_SLIDE_GROUPS]dagda.Object_Id
	n := 0
	for k in kids[:group_children(s, group, kids[:])] {
		shown := group_by_id(s, k) != nil ? is_group(s, k) && !group_hidden(s, k) : layer_shown(s, k)
		if shown && n < len(out) { out[n] = k; n += 1 }
	}
	return n
}

// stack_slot is the index a child dropped at point p (in EMU) takes among
// a stack's other shown children: the number of them whose middle along
// the stack lies before p.
stack_slot :: proc(d: ^Deck, s: ^Slide, group, moving: dagda.Object_Id, p: [2]i32) -> int {
	st := stack_of(s, group)
	if st == nil { return 0 }
	kids: [MAX_LAYERS + MAX_SLIDE_GROUPS]dagda.Object_Id
	n := stack_children(s, group, kids[:])
	at := 0
	for k in kids[:n] {
		if k == moving { continue }
		r, ok := object_rect(d, s, k)
		if !ok { continue }
		mid := st.direction == .Row ? i64(r.x) + i64(r.width) / 2 : i64(r.y) + i64(r.height) / 2
		if i64(st.direction == .Row ? p.x : p.y) > mid { at += 1 }
	}
	return at
}

// stack_place converts stack_slot's index among shown children into the
// place group_move takes among all of the group's other children.
stack_place :: proc(s: ^Slide, group, moving: dagda.Object_Id, slot: int) -> int {
	all: [MAX_LAYERS + MAX_SLIDE_GROUPS]dagda.Object_Id
	n := group_children(s, group, all[:])
	shown := 0
	place := 0
	for k in all[:n] {
		if k == moving { continue }
		is_shown := group_by_id(s, k) != nil ? is_group(s, k) && !group_hidden(s, k) : layer_shown(s, k)
		if is_shown {
			if shown == slot { return place }
			shown += 1
		}
		place += 1
	}
	return place
}

@(private = "file")
any_stack :: proc(s: ^Slide) -> bool {
	for g in s.groups { if g.stack.direction != .None { return true } }
	return false
}

// --- Measuring text ---

@(private = "file")
Text_Spec :: struct {
	field:            ^Field,
	points:           f32,
	inset_x, inset_y: i32, // EMU outside the text area, both sides together
	ok:               bool,
}

@(private = "file")
text_spec :: proc(d: ^Deck, s: ^Slide, id: dagda.Object_Id, rect: Box_Rect) -> (t: Text_Spec) {
	if b := text_box(s, id); b != nil && b.live {
		return {field = &b.field, points = f32(b.default_size != 0 ? b.default_size : 2200) / 100, ok = true}
	}
	if ph := placeholder_by_id(s, id); ph != nil {
		if ph.has_image { return }
		return {field = &ph.field, points = f32(placeholder_text_size(d, s, ph)) / 100, ok = true}
	}
	if _, sh, _ := find_shape(d, id); sh != nil && shape_takes_text(sh.kind) && sh.has_text && len(sh.text.text) > 0 {
		inner := shape_text_rect(d, s, sh, rect)
		return {field = shape_text_field(sh), points = f32(shape_text_points(sh)), inset_x = max(0, rect.width - inner.width), inset_y = max(0, rect.height - inner.height), ok = true}
	}
	return
}

// estimate_text is the measure used without a host's fonts: an average
// advance of 0.55 em, and each line as tall as the base size.
@(private = "file")
estimate_text :: proc(field: ^Field, points: f32, wrap_pt: f32) -> (lines_pt: f32, longest_pt: f32) {
	text := string(field.text)
	start := 0
	for i := 0; i <= len(text); i += 1 {
		if i < len(text) && text[i] != '\n' { continue }
		width := f32(utf8.rune_count_in_string(text[start:i])) * points * 0.55
		longest_pt = max(longest_pt, width)
		lines := max(1, int(math.ceil(width / max(wrap_pt, 1))))
		lines_pt += f32(lines) * points
		start = i + 1
	}
	return
}

@(private = "file")
measure :: proc(t: Text_Spec, wrap_pt: f32) -> (lines_pt: f32, longest_pt: f32) {
	if stack_text_measure != nil { return stack_text_measure(t.field, t.points, wrap_pt) }
	return estimate_text(t.field, t.points, wrap_pt)
}

@(private = "file")
emu :: proc(pt: f32) -> i32 { return i32(math.ceil(f64(pt) * EMU_PER_POINT)) }

// text_width is the width that fits text's longest line.
@(private = "file")
text_width :: proc(t: Text_Spec) -> i32 {
	_, longest := measure(t, 1e9)
	return t.inset_x + emu(longest + 2 * STACK_TEXT_INSET_X_PT + 1)
}

// text_height is the height that fits text wrapped at width.
@(private = "file")
text_height :: proc(t: Text_Spec, width: i32) -> i32 {
	wrap := f32(width - t.inset_x) / EMU_PER_POINT - 2 * STACK_TEXT_INSET_X_PT
	lines, _ := measure(t, max(wrap, t.points))
	return t.inset_y + emu(lines * STACK_LINE_SPACING + 2 * STACK_TEXT_INSET_Y_PT)
}

// --- Layout ---

@(private = "file")
Plan :: struct {
	d:      ^Deck,
	s:      ^Slide,
	rects:  map[dagda.Object_Id]Box_Rect, // objects: planned rectangles
	frames: map[dagda.Object_Id]Box_Rect, // stacks: planned frames
}

@(private = "file")
Kind :: enum {Object, Stack, Group}

@(private = "file")
kind_of :: proc(s: ^Slide, id: dagda.Object_Id) -> Kind {
	if g := group_by_id(s, id); g != nil { return g.stack.direction != .None ? .Stack : .Group }
	return .Object
}

@(private = "file")
leaf_rect :: proc(p: ^Plan, id: dagda.Object_Id) -> Box_Rect {
	if r, ok := p.rects[id]; ok { return r }
	r, _ := object_rect(p.d, p.s, id)
	return r
}

@(private = "file")
plain_bounds :: proc(p: ^Plan, group: dagda.Object_Id) -> Box_Rect {
	leaves: [MAX_LAYERS]dagda.Object_Id
	x0, y0, x1, y1 := max(i64), max(i64), min(i64), min(i64)
	for id in leaves[:group_leaves(p.s, group, leaves[:])] {
		r := leaf_rect(p, id)
		x0, y0 = min(x0, i64(r.x)), min(y0, i64(r.y))
		x1, y1 = max(x1, i64(r.x) + i64(r.width)), max(y1, i64(r.y) + i64(r.height))
	}
	if x0 > x1 { return {} }
	return {i32(x0), i32(y0), i32(x1 - x0), i32(y1 - y0)}
}

// current is where a child is now in the plan.
@(private = "file")
current :: proc(p: ^Plan, id: dagda.Object_Id) -> Box_Rect {
	switch kind_of(p.s, id) {
	case .Stack:  return p.frames[id]
	case .Group:  return plain_bounds(p, id)
	case .Object: return leaf_rect(p, id)
	}
	return {}
}

// sizing is a child's sizing as the layout applies it.
@(private = "file")
sizing :: proc(p: ^Plan, id: dagda.Object_Id) -> Stack_Child {
	sz := stack_child_size(p.s, id)
	switch kind_of(p.s, id) {
	case .Group: return {.Fixed, .Fixed}
	case .Stack:
		if sz.width == .Auto { sz.width = .Hug }
		if sz.height == .Auto { sz.height = .Hug }
		return sz
	case .Object:
		if _, sh, _ := find_shape(p.d, id); sh != nil && (sh.kind == .Picture || sh.kind == .Line) { return {.Fixed, .Fixed} }
		t := text_spec(p.d, p.s, id, leaf_rect(p, id))
		if sz.width == .Auto || (sz.width == .Hug && !t.ok) { sz.width = .Fixed }
		if sz.height == .Auto { sz.height = t.ok ? .Hug : .Fixed }
		if sz.height == .Hug && !t.ok { sz.height = .Fixed }
	}
	return sz
}

@(private = "file")
Solved :: struct {
	w, h:  i32,
	kids:  [dynamic]dagda.Object_Id,
	sizes: [dynamic][2]i32,
}

// dims is a child's size when given_w or given_h (0: none) is imposed.
@(private = "file")
dims :: proc(p: ^Plan, id: dagda.Object_Id, given_w, given_h: i32) -> (w, h: i32) {
	cur := current(p, id)
	switch kind_of(p.s, id) {
	case .Group: return cur.width, cur.height
	case .Stack:
		r := solve(p, id, given_w, given_h)
		return r.w, r.h
	case .Object:
		sz := sizing(p, id)
		w = given_w
		if w <= 0 {
			w = cur.width
			if sz.width == .Hug { w = text_width(text_spec(p.d, p.s, id, cur)) }
		}
		h = given_h
		if h <= 0 {
			h = cur.height
			if sz.height == .Hug { h = text_height(text_spec(p.d, p.s, id, {cur.x, cur.y, w, cur.height}), w) }
		}
		return max(w, 1), max(h, 1)
	}
	return cur.width, cur.height
}

// solve works out a stack's outer size and its children's sizes. given_w
// and given_h, when positive, are imposed by the stack holding it.
@(private = "file")
solve :: proc(p: ^Plan, group: dagda.Object_Id, given_w, given_h: i32) -> (r: Solved) {
	g := group_by_id(p.s, group)
	st := g.stack
	frame := p.frames[group]
	row := st.direction == .Row
	r.kids.allocator, r.sizes.allocator = context.temp_allocator, context.temp_allocator
	kids: [MAX_LAYERS + MAX_SLIDE_GROUPS]dagda.Object_Id
	n := stack_children(p.s, group, kids[:])
	pad, gap := st.padding, st.gap
	given_main, given_cross := row ? given_w : given_h, row ? given_h : given_w
	hug_main, hug_cross := row ? st.hug_width : st.hug_height, row ? st.hug_height : st.hug_width
	frame_main, frame_cross := row ? frame.width : frame.height, row ? frame.height : frame.width

	// Across the stack.
	inner_cross: i32
	if given_cross > 0 { inner_cross = given_cross - 2 * pad }
	else if !hug_cross { inner_cross = frame_cross - 2 * pad }
	else {
		for k in kids[:n] {
			w, h := dims(p, k, 0, 0)
			inner_cross = max(inner_cross, row ? h : w)
		}
	}
	inner_cross = max(inner_cross, 1)
	inner_main: i32 = -1
	if given_main > 0 { inner_main = given_main - 2 * pad }
	else if !hug_main { inner_main = frame_main - 2 * pad }

	// Widths first (text height depends on width), then heights.
	ws := make([]i32, n, context.temp_allocator)
	hs := make([]i32, n, context.temp_allocator)
	fills := 0
	used := gap * i32(max(n - 1, 0))
	for k, i in kids[:n] {
		sz := sizing(p, k)
		main_sz := row ? sz.width : sz.height
		cross_sz := row ? sz.height : sz.width
		if row {
			if main_sz == .Fill && inner_main >= 0 { fills += 1; continue }
			ws[i], _ = dims(p, k, 0, 0)
		} else {
			ws[i] = cross_sz == .Fill ? inner_cross : 0
			if ws[i] == 0 { ws[i], _ = dims(p, k, 0, 0) }
		}
	}
	if row {
		for i in 0 ..< n { used += ws[i] }
		share := fills > 0 ? max((inner_main - used) / i32(fills), 1) : 0
		for _, i in kids[:n] { if ws[i] == 0 { ws[i] = share } }
	}
	fills = 0
	used = gap * i32(max(n - 1, 0))
	for k, i in kids[:n] {
		sz := sizing(p, k)
		if row {
			_, hs[i] = dims(p, k, ws[i], sz.height == .Fill ? inner_cross : 0)
		} else {
			if sz.height == .Fill && inner_main >= 0 { fills += 1; continue }
			_, hs[i] = dims(p, k, ws[i], 0)
			used += hs[i]
		}
	}
	if !row && fills > 0 {
		share := max((inner_main - used) / i32(fills), 1)
		for k, i in kids[:n] {
			if hs[i] == 0 { _, hs[i] = dims(p, k, ws[i], share) }
		}
	}

	content_main := gap * i32(max(n - 1, 0))
	for i in 0 ..< n { content_main += row ? ws[i] : hs[i] }
	outer_main := given_main > 0 ? given_main : hug_main ? content_main + 2 * pad : frame_main
	outer_cross := given_cross > 0 ? given_cross : hug_cross ? inner_cross + 2 * pad : frame_cross
	r.w, r.h = row ? outer_main : outer_cross, row ? outer_cross : outer_main
	r.w, r.h = max(r.w, 1), max(r.h, 1)
	for k, i in kids[:n] {
		append(&r.kids, k)
		append(&r.sizes, [2]i32{ws[i], hs[i]})
	}
	return
}

@(private = "file")
translate_group :: proc(p: ^Plan, group: dagda.Object_Id, dx, dy: i32) {
	if dx == 0 && dy == 0 { return }
	leaves: [MAX_LAYERS]dagda.Object_Id
	for id in leaves[:group_leaves(p.s, group, leaves[:])] {
		r := leaf_rect(p, id)
		p.rects[id] = {r.x + dx, r.y + dy, r.width, r.height}
	}
	for g in p.s.groups {
		if g.stack.direction != .None && group_contains(p.s, group, g.id) {
			f := p.frames[g.id]
			p.frames[g.id] = {f.x + dx, f.y + dy, f.width, f.height}
		}
	}
}

// place lays a stack out in its frame at (x, y), with the size imposed on
// it (0: its own).
@(private = "file")
place :: proc(p: ^Plan, group: dagda.Object_Id, x, y, given_w, given_h: i32) {
	g := group_by_id(p.s, group)
	st := g.stack
	r := solve(p, group, given_w, given_h)
	p.frames[group] = {x, y, r.w, r.h}
	row := st.direction == .Row
	pad := st.padding
	inner_cross := (row ? r.h : r.w) - 2 * pad
	at := (row ? x : y) + pad
	for k, i in r.kids {
		w, h := r.sizes[i][0], r.sizes[i][1]
		size_cross := row ? h : w
		cross := (row ? y : x) + pad
		switch st.align {
		case .Start:
		case .Center: cross += (inner_cross - size_cross) / 2
		case .End:    cross += inner_cross - size_cross
		}
		kx, ky := row ? at : cross, row ? cross : at
		switch kind_of(p.s, k) {
		case .Object: p.rects[k] = {kx, ky, w, h}
		case .Stack:  place(p, k, kx, ky, w, h)
		case .Group:
			b := plain_bounds(p, k)
			translate_group(p, k, kx - b.x, ky - b.y)
		}
		at += (row ? w : h) + st.gap
	}
}

// follow moves a stack's frame with its children when something that
// knows nothing of stacks moved them all by the same amount (an older
// reader, a paste with an offset, a scaled plain group): the children are
// compared with where the frame, at their present sizes, would put them.
@(private = "file")
follow :: proc(p: ^Plan, group: dagda.Object_Id) {
	g := group_by_id(p.s, group)
	st := g.stack
	frame := p.frames[group]
	kids: [MAX_LAYERS + MAX_SLIDE_GROUPS]dagda.Object_Id
	n := stack_children(p.s, group, kids[:])
	if n == 0 { return }
	row := st.direction == .Row
	pad := st.padding
	inner_cross := (row ? frame.height : frame.width) - 2 * pad
	at := (row ? frame.x : frame.y) + pad
	dx, dy: i32
	for k, i in kids[:n] {
		c := current(p, k)
		size_cross := row ? c.height : c.width
		cross := (row ? frame.y : frame.x) + pad
		switch st.align {
		case .Start:
		case .Center: cross += (inner_cross - size_cross) / 2
		case .End:    cross += inner_cross - size_cross
		}
		ex, ey := row ? at : cross, row ? cross : at
		ox, oy := c.x - ex, c.y - ey
		if i == 0 { dx, dy = ox, oy } else if ox != dx || oy != dy { return }
		at += (row ? c.width : c.height) + st.gap
	}
	p.frames[group] = {frame.x + dx, frame.y + dy, frame.width, frame.height}
}

// plan_slide lays out every stack on s that can and writes, into g, the
// geometry and frame changes that needs. A stack holding a locked object is
// left as it is.
plan_slide :: proc(d: ^Deck, s: ^Slide, g: ^Object_Group) -> Error {
	if !any_stack(s) { return .None }
	p := Plan{d = d, s = s}
	p.rects = make(map[dagda.Object_Id]Box_Rect, 16, context.temp_allocator)
	p.frames = make(map[dagda.Object_Id]Box_Rect, 16, context.temp_allocator)
	for &grp in s.groups {
		if grp.stack.direction == .None || !is_group(s, grp.id) { continue }
		f := grp.frame
		if f.width <= 0 || f.height <= 0 {
			// A frame never laid out starts around the stack's objects.
			f = plain_bounds(&p, grp.id)
			pad := grp.stack.padding
			f = {f.x - pad, f.y - pad, f.width + 2 * pad, f.height + 2 * pad}
		}
		p.frames[grp.id] = f
	}
	// Roots: stacks not placed by a stack holding them; frozen ones are left.
	roots: [MAX_SLIDE_GROUPS]dagda.Object_Id
	rn := 0
	for grp in s.groups {
		if grp.stack.direction == .None || !is_group(s, grp.id) { continue }
		if stack_holding(s, grp.id) != 0 { continue }
		if group_any_locked(s, grp.id) { continue }
		roots[rn] = grp.id
		rn += 1
	}
	if rn == 0 { return .None }
	// Frames follow moved children, innermost first.
	for depth := len(s.groups); depth >= 0; depth -= 1 {
		for grp in s.groups {
			if grp.stack.direction == .None || !is_group(s, grp.id) || group_depth(s, grp.id) != depth { continue }
			root := grp.id
			for stack_holding(s, root) != 0 { root = stack_holding(s, root) }
			if group_any_locked(s, root) { continue }
			follow(&p, grp.id)
		}
	}
	// Outer stacks first (a plain group's stacks after it moves).
	for depth in 0 ..= len(s.groups) {
		for root in roots[:rn] {
			if group_depth(s, root) != depth { continue }
			f := p.frames[root]
			place(&p, root, f.x, f.y, 0, 0)
		}
	}

	sw, sh := slide_dimensions(d)
	for id, r in p.rects {
		old, ok := object_rect(d, s, id)
		if !ok { continue }
		next := r
		next.width, next.height = max(next.width, 1), max(next.height, 1)
		next.x = clamp(next.x, 1 - next.width, sw - 1)
		next.y = clamp(next.y, 1 - next.height, sh - 1)
		if _, shape, _ := find_shape(d, id); shape != nil && shape.kind == .Picture { next.width, next.height = old.width, old.height }
		if next == old { continue }
		if _, e := append(&g.items, Object_Edit{id = id, kind = .Geometry, rect = next, expected_rect = old, has_rect = true}); e != nil { return .Alloc_Failed }
	}
	frames_changed := false
	for grp in s.groups {
		if f, ok := p.frames[grp.id]; ok && f != grp.frame { frames_changed = true }
	}
	if frames_changed {
		t := clone_tree(d, s, false) or_return
		for &grp in t.groups {
			if f, ok := p.frames[grp.id]; ok { grp.frame = f }
		}
		if _, e := append(&g.items, Object_Edit{kind = .Tree, tree = t, hash = tree_hash(s, false)}); e != nil {
			free_group_tree(t)
			return .Alloc_Failed
		}
	}
	return .None
}

// --- History ---

// stack_reflow lays out the stacks of the slide an event changed (every
// slide when it names none) after the change, before observers hear of it.
// What moves joins the change's undo step when the change is the last
// one in history and its actor's; after an undo, or a change history does
// not keep, it is applied without a step of its own. Called from notify.
stack_reflow :: proc(d: ^Deck, event: ^Event) {
	any := false
	for &s in d.slides {
		if s.id != 0 && len(s.groups) > 0 && any_stack(&s) { any = true; break }
	}
	if !any { return }
	record := event.kind != .Undo && len(d.history) > 0 && d.history[len(d.history) - 1].actor == event.actor
	for &s in d.slides {
		if s.id == 0 || len(s.groups) == 0 { continue }
		if event.slide != 0 && s.id != event.slide { continue }
		g := Object_Group{slide = s.id}
		g.items.allocator = d.allocator
		if plan_slide(d, &s, &g) != .None || len(g.items) == 0 || group_prepare(d, g) != .None {
			free_group(d, g)
			continue
		}
		last := record ? &d.history[len(d.history) - 1] : nil
		if last != nil {
			last.reflows.allocator = d.allocator
			if reserve(&last.reflows, len(last.reflows) + 1) != nil { free_group(d, g); continue }
		}
		swap_group(d, g, .Commit)
		// Moving an object for its stack does not stand in the way of
		// undoing the edits that set its text or shape.
		for item in g.items {
			if item.kind == .Tree { continue }
			rebase_history(d, item.id, item.prior_revision, d.revision)
			for &entry in d.redo {
				if entry.object == item.id && entry.expected_revision == item.prior_revision {
					entry.expected_revision = d.revision
					entry.expected_rect = item.expected_rect // the rectangle the swap installed
				}
			}
		}
		if last != nil { append(&last.reflows, g) } else { free_group(d, g) }
	}
	event.deck_revision = d.revision
	if id := event.title.object.id; id != 0 {
		if owner, f := text_field_by_id(d, id); f != nil { event.title = field_snapshot(owner, f) }
	}
}

free_reflows :: proc(d: ^Deck, reflows: [dynamic]Object_Group) {
	for g in reflows { free_group(d, g) }
	delete(reflows)
}

// undo is undo_change with the stack layouts the change brought about put
// back first. When something since has moved those children, they are
// left for the layout that follows the undo.
undo :: proc(d: ^Deck, actor: Actor) -> Undo_Result {
	index := -1
	#reverse for change, i in d.history {
		if change.actor.author == actor.author { index = i; break }
	}
	if index < 0 || len(d.history[index].reflows) == 0 { return undo_change(d, actor) }
	reflows := d.history[index].reflows
	d.history[index].reflows = nil
	fits := true
	for g in reflows { if group_prepare(d, g) != .None { fits = false; break } }
	if fits {
		#reverse for g in reflows { swap_group(d, g, .Undo) }
	}
	res := undo_change(d, actor)
	if res.err != .None {
		if fits { for g in reflows { swap_group(d, g, .Redo) } }
		d.history[index].reflows = reflows
		return res
	}
	free_reflows(d, reflows)
	return res
}

// --- Edits ---

// stack_settings_valid checks settings an edit would store.
stack_settings_valid :: proc(st: Stack_Layout) -> bool {
	return st.direction <= .Column && st.align <= .End && st.gap >= 0 && st.gap <= MAX_STACK_SPACING && st.padding >= 0 && st.padding <= MAX_STACK_SPACING
}

// set_stack gives a group stack settings, or with direction .None takes
// them away, as one undo step that also holds the layout they give. The
// target revision is the group's. Turning a group into a stack starts its
// frame around its objects, so the first child stays where it is.
set_stack :: proc(d: ^Deck, target: dagda.Action_Target, st: Stack_Layout, actor: Actor, apply := true) -> Commit_Result {
	s, g := group_slide(d, target.id)
	if g == nil || !is_group(s, g.id) { return {err = .Unknown_Object} }
	if g.revision != target.base_revision { return {revision = g.revision, err = .Stale_Revision} }
	if !stack_settings_valid(st) { return {revision = g.revision, err = .Invalid_Position} }
	next := st
	if next.direction == .None { next = {} }
	if next == g.stack { return {revision = g.revision} }
	if group_any_locked(s, g.id) { return {revision = g.revision, err = .Object_Locked} }
	if !apply { return {revision = g.revision} }
	t, err := clone_tree(d, s, false)
	if err != .None { return {err = err} }
	for &other in t.groups {
		if other.id != g.id { continue }
		if next.direction == .None {
			other.frame = {}
		} else if g.stack.direction == .None {
			b, _ := group_bounds(d, s, g.id)
			pad := next.padding
			other.frame = {b.x - pad, b.y - pad, b.width + 2 * pad, b.height + 2 * pad}
		} else if next.padding != g.stack.padding {
			// The children stay put when only the padding changes.
			dp := next.padding - g.stack.padding
			other.frame = {other.frame.x - dp, other.frame.y - dp, other.frame.width + 2 * dp, other.frame.height + 2 * dp}
		}
		other.stack = next
	}
	return commit_tree(d, s, t, actor)
}

// set_stack_child sets how an object or group sizes in the stack holding
// it, as one undo step.
set_stack_child :: proc(d: ^Deck, slide: Slide_Id, id: dagda.Object_Id, size: Stack_Child, actor: Actor, apply := true) -> Commit_Result {
	s := slide_by_id(d, slide)
	if s == nil { return {err = .Unknown_Slide} }
	parent := stack_holding(s, id)
	if parent == 0 { return {err = .Unknown_Object, revision = s.layer_revision} }
	if size.width > .Fill || size.height > .Fill { return {err = .Invalid_Position, revision = s.layer_revision} }
	if stack_child_size(s, id) == size { return {revision = s.layer_revision} }
	if group_any_locked(s, parent) { return {revision = s.layer_revision, err = .Object_Locked} }
	if !apply { return {revision = s.layer_revision} }
	t, err := clone_tree(d, s, false)
	if err != .None { return {err = err} }
	for &grp in t.groups { if grp.id == id { grp.size = size } }
	for &link in t.links { if link.object == id { link.size = size } }
	return commit_tree(d, s, t, actor)
}

// stack_move moves a child of a stack to index among the stack's shown
// children (0 first), as one undo step; the stack lays out again. It is
// group_move within the stack, so it changes the stacking order.
stack_move :: proc(d: ^Deck, slide: Slide_Id, id: dagda.Object_Id, index: int, actor: Actor, apply := true) -> Commit_Result {
	s := slide_by_id(d, slide)
	if s == nil { return {err = .Unknown_Slide} }
	parent := stack_holding(s, id)
	if parent == 0 { return {err = .Unknown_Object, revision = s.layer_revision} }
	if group_any_locked(s, parent) { return {revision = s.layer_revision, err = .Object_Locked} }
	return group_move(d, slide, id, parent, stack_place(s, parent, id, max(index, 0)), actor, apply)
}

// stack_frame_items adds to an edit moving or resizing groups the frames
// of the stacks at or inside them, so each stack goes where its group
// goes. A stack resized along an axis stops hugging along it.
stack_frame_item :: proc(d: ^Deck, s: ^Slide, targets: []dagda.Action_Target, rects: []Box_Rect) -> (item: Object_Edit, needed: bool, err: Error) {
	if !any_stack(s) { return }
	for t in targets {
		if g := group_by_id(s, t.id); g != nil { needed = true }
	}
	if !needed { return }
	needed = false
	tree := clone_tree(d, s, false) or_return
	for t, i in targets {
		if group_by_id(s, t.id) == nil { continue }
		from, ok := group_bounds(d, s, t.id)
		if !ok { continue }
		to := rects[i]
		for &grp in tree.groups {
			if grp.stack.direction == .None || (grp.id != t.id && !group_contains(s, t.id, grp.id)) { continue }
			grp.frame = scaled_rect(grp.frame, from, to)
			if grp.id == t.id {
				grp.frame = to
				if to.width != from.width { grp.stack.hug_width = false }
				if to.height != from.height { grp.stack.hug_height = false }
			}
			needed = true
		}
	}
	if !needed { free_group_tree(tree); return }
	return {kind = .Tree, tree = tree, hash = tree_hash(s, false)}, true, .None
}
