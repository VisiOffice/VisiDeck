package deck

// Snapping, smart guides, distance readouts and equal spacing while an
// object is dragged or resized (#87, #91).
//
// Everything here is plain arithmetic on rectangles in EMU, with no window
// and no document: the editor describes the slide around the moving
// object as a Snap_Scene, asks where the object should go, and draws what
// comes back.
//
// The rules:
//   - A line of the moving rectangle snaps to a target line when it comes
//     within scene.threshold of it. The editor sets the threshold to
//     SNAP_DISTANCE_PX screen pixels at the current zoom, so snapping feels
//     the same at every zoom.
//   - Moving, the rectangle's left edge, centre and right edge are tested
//     against vertical targets, and its top, middle and bottom against
//     horizontal ones. Resizing tests only the edges being dragged, and
//     never shrinks the rectangle below scene.min_size.
//   - Targets, each switched on by scene.targets:
//       .Guides   the deck's guides;
//       .Objects  other objects' edges and centres, and (when moving)
//                 equal spacing among the sibling objects;
//       .Slide    the slide's edges and centre;
//       .Grid     the grid.
//   - The nearest target within the threshold wins, on each axis on its
//     own. On a tie, a guide beats an object, an object beats the slide and
//     the slide beats equal spacing.
//   - The grid is a fallback: only when nothing else is within reach, an
//     edge being dragged lands on the nearest grid line, however far it is
//     (moving, whichever of the left and right edges, or top and bottom, is
//     nearer to one).
//   - The lines drawn afterwards (Snap_Result.lines) are every target line
//     the final rectangle meets exactly, so a drawn line is never a near
//     miss. Equal gaps (Snap_Result.gaps) are likewise exact.
//
// Distances (snap_distances) are measured from the rectangle to the
// nearest sibling on each side whose span overlaps it across, or to the
// slide's edge when none does.

// How close a line must come to a target, in screen pixels.
SNAP_DISTANCE_PX :: 6
EMU_PER_POINT :: 12_700

Snap_Target :: enum u8 {
	Objects,
	Slide,
	Guides,
	Grid,
}
Snap_Targets :: bit_set[Snap_Target; u8]
DEFAULT_SNAP_TARGETS :: Snap_Targets{.Objects, .Slide, .Guides}

Snap_Axis :: enum u8 {
	X, // positions along the slide's width: vertical lines
	Y, // positions along its height: horizontal lines
}

Snap_Side :: enum u8 {
	Left,
	Right,
	Top,
	Bottom,
}
Snap_Sides :: bit_set[Snap_Side; u8]
// A move takes every side along.
SNAP_MOVE :: Snap_Sides{.Left, .Right, .Top, .Bottom}

// What a rectangle snapped to on one axis.
Snap_Kind :: enum u8 {
	None,
	Guide,
	Object,
	Slide,
	Equal_Gap,
	Grid,
}

Snap_Scene :: struct {
	width, height: i32,       // the slide, in EMU
	objects:   []Box_Rect,    // everything else shown on the slide: alignment targets
	siblings:  []Box_Rect,    // the objects beside the moving one: distances and equal spacing
	guides:    []Guide,       // in the same EMU as the rectangles
	grid:      i32,           // grid spacing in EMU; 0 for none
	targets:   Snap_Targets,
	threshold: i32,           // EMU
	min_size:  i32,           // the smallest a resize may leave the rectangle
}

// An alignment line. axis .X is the vertical line x = at from y = from to
// y = to; axis .Y the horizontal line y = at from x = from to x = to.
Snap_Line :: struct {
	axis:          Snap_Axis,
	at, from, to:  i32,
}

// A measured gap. axis .X runs from x = from to x = to at y = cross; axis
// .Y from y = from to y = to at x = cross.
Snap_Gap :: struct {
	axis:            Snap_Axis,
	from, to, cross: i32,
}

MAX_SNAP_LINES :: 6
MAX_SNAP_GAPS :: 16

Snap_Result :: struct {
	rect:       Box_Rect,
	offset:     [Snap_Axis]i32, // how far the snap moved the rectangle, or the dragged edge
	kind:       [Snap_Axis]Snap_Kind,
	lines:      [MAX_SNAP_LINES]Snap_Line,
	line_count: int,
	gaps:       [MAX_SNAP_GAPS]Snap_Gap, // equal gaps, when moving
	gap_count:  int,
}

Snap_Distance :: struct {
	side:     Snap_Side,
	gap:      Snap_Gap,
	to_slide: bool, // measured to the slide's edge, not an object
}

// The axis-independent view of a rectangle: its start and length along
// the axis, and across it.
@(private = "file")
Span :: struct {
	lo, hi: i64,
}

@(private = "file")
along :: proc(r: Box_Rect, axis: Snap_Axis) -> Span {
	if axis == .X { return {i64(r.x), i64(r.x) + i64(r.width)} }
	return {i64(r.y), i64(r.y) + i64(r.height)}
}

@(private = "file")
across :: proc(r: Box_Rect, axis: Snap_Axis) -> Span {
	return along(r, axis == .X ? .Y : .X)
}

@(private = "file")
mid :: proc(s: Span) -> i64 { return s.lo + (s.hi - s.lo) / 2 }

// overlap is how far two spans share, or 0.
@(private = "file")
overlap :: proc(a, b: Span) -> i64 { return max(0, min(a.hi, b.hi) - max(a.lo, b.lo)) }

@(private = "file")
extent :: proc(s: ^Snap_Scene, axis: Snap_Axis) -> i64 {
	return i64(axis == .X ? s.width : s.height)
}

@(private = "file")
guide_axis :: proc(g: Guide) -> Snap_Axis {
	return g.orientation == .Vertical ? .X : .Y
}

// The lines of a span a snap may move: start, middle and end.
@(private = "file")
Probe :: enum u8 { Lo, Mid, Hi }
@(private = "file")
Probes :: bit_set[Probe; u8]

@(private = "file")
probe_at :: proc(s: Span, p: Probe) -> i64 {
	switch p {
	case .Lo:  return s.lo
	case .Mid: return mid(s)
	case .Hi:  return s.hi
	}
	return s.lo
}

@(private = "file")
probes_for :: proc(sides: Snap_Sides, axis: Snap_Axis) -> Probes {
	lo, hi := axis == .X ? Snap_Side.Left : .Top, axis == .X ? Snap_Side.Right : .Bottom
	switch {
	case lo in sides && hi in sides: return {.Lo, .Mid, .Hi}
	case lo in sides:                return {.Lo}
	case hi in sides:                return {.Hi}
	}
	return {}
}

@(private = "file")
Best :: struct {
	offset: i64,
	kind:   Snap_Kind,
	found:  bool,
}

@(private = "file")
consider :: proc(b: ^Best, offset: i64, kind: Snap_Kind, limit: i64) {
	if abs(offset) > limit { return }
	if b.found && abs(offset) >= abs(b.offset) { return }
	b^ = {offset = offset, kind = kind, found = true}
}

@(private = "file")
floor_div :: proc(a, b: i64) -> i64 {
	q := a / b
	if (a % b != 0) && ((a < 0) != (b < 0)) { q -= 1 }
	return q
}

// moved applies an offset to the probed lines of a span: the whole span
// for a move, else the one dragged end.
@(private = "file")
moved :: proc(s: Span, probes: Probes, offset: i64) -> Span {
	r := s
	if .Lo in probes { r.lo += offset }
	if .Hi in probes { r.hi += offset }
	return r
}

// fits: a resize leaves the span at least min_size long.
@(private = "file")
fits :: proc(s: Span, probes: Probes, offset: i64, min_size: i32) -> bool {
	if probes == {.Lo, .Mid, .Hi} { return true }
	r := moved(s, probes, offset)
	return r.hi - r.lo >= i64(max(min_size, 1))
}

// Sibling gaps on one axis: pairs of siblings side by side along the axis,
// sharing some span across it, with nothing of the row between them.
@(private = "file")
Pair :: struct {
	a, b: Box_Rect,
	gap:  i64,
}

MAX_SNAP_PAIRS :: MAX_LAYERS + MAX_SLIDE_GROUPS

@(private = "file")
sibling_pairs :: proc(siblings: []Box_Rect, axis: Snap_Axis, out: []Pair) -> int {
	n := 0
	for a in siblings {
		sa, ca := along(a, axis), across(a, axis)
		best := -1
		for b, j in siblings {
			sb := along(b, axis)
			if sb.lo < sa.hi || overlap(ca, across(b, axis)) <= 0 { continue }
			if best < 0 || sb.lo < i64(along(siblings[best], axis).lo) { best = j }
		}
		if best < 0 || n >= len(out) { continue }
		b := siblings[best]
		gap := along(b, axis).lo - sa.hi
		if gap > 0 {
			out[n] = {a = a, b = b, gap = gap}
			n += 1
		}
	}
	return n
}

// neighbours are the nearest siblings before and after r along the axis
// that share some of its span across it. slack lets either overlap r by
// that much, so a neighbour stays one while r is pulled onto a gap.
@(private = "file")
neighbours :: proc(siblings: []Box_Rect, r: Box_Rect, axis: Snap_Axis, slack: i64) -> (before, after: Box_Rect, has_before, has_after: bool) {
	s, c := along(r, axis), across(r, axis)
	for o in siblings {
		so := along(o, axis)
		if overlap(c, across(o, axis)) <= 0 { continue }
		if so.hi <= s.lo + slack && so.lo < s.lo {
			if !has_before || so.hi > along(before, axis).hi { before, has_before = o, true }
		} else if so.lo >= s.hi - slack && so.hi > s.hi {
			if !has_after || so.lo < along(after, axis).lo { after, has_after = o, true }
		}
	}
	return
}

// equal_gap_offset is the nearest move along the axis that makes r's gap
// to a neighbour equal to a gap already between siblings, or centres r
// between its two neighbours.
@(private = "file")
equal_gap_offset :: proc(scene: ^Snap_Scene, r: Box_Rect, axis: Snap_Axis, best: ^Best) {
	limit := i64(scene.threshold)
	before, after, has_before, has_after := neighbours(scene.siblings, r, axis, limit)
	if !has_before && !has_after { return }
	s := along(r, axis)
	size := s.hi - s.lo
	if has_before && has_after {
		space := along(after, axis).lo - along(before, axis).hi - size
		if space > 0 {
			consider(best, along(before, axis).hi + space / 2 - s.lo, .Equal_Gap, limit)
		}
	}
	pairs: [MAX_SNAP_PAIRS]Pair
	for p in pairs[:sibling_pairs(scene.siblings, axis, pairs[:])] {
		if has_before {
			consider(best, along(before, axis).hi + p.gap - s.lo, .Equal_Gap, limit)
		}
		if has_after {
			consider(best, along(after, axis).lo - p.gap - size - s.lo, .Equal_Gap, limit)
		}
	}
}

@(private = "file")
snap_axis :: proc(scene: ^Snap_Scene, r: Box_Rect, sides: Snap_Sides, axis: Snap_Axis) -> Best {
	probes := probes_for(sides, axis)
	if probes == {} { return {} }
	s := along(r, axis)
	limit := i64(scene.threshold)
	best: Best
	try :: proc(best: ^Best, scene: ^Snap_Scene, s: Span, probes: Probes, target: i64, kind: Snap_Kind, limit: i64) {
		for p in probes {
			offset := target - probe_at(s, p)
			if fits(s, probes, offset, scene.min_size) { consider(best, offset, kind, limit) }
		}
	}
	if .Guides in scene.targets {
		for g in scene.guides {
			if guide_axis(g) == axis { try(&best, scene, s, probes, i64(g.position), .Guide, limit) }
		}
	}
	if .Objects in scene.targets {
		for o in scene.objects {
			so := along(o, axis)
			for p in Probe { try(&best, scene, s, probes, probe_at(so, p), .Object, limit) }
		}
	}
	if .Slide in scene.targets {
		e := extent(scene, axis)
		for target in ([3]i64{0, e / 2, e}) { try(&best, scene, s, probes, target, .Slide, limit) }
	}
	if .Objects in scene.targets && probes == {.Lo, .Mid, .Hi} {
		equal_gap_offset(scene, r, axis, &best)
	}
	if !best.found && .Grid in scene.targets && scene.grid > 0 {
		g := i64(scene.grid)
		edge: Best
		for p in probes - {.Mid} {
			at := probe_at(s, p)
			// The nearest grid line, rounding halves up.
			line := floor_div(at + g / 2, g) * g
			offset := line - at
			if !fits(s, probes, offset, scene.min_size) { continue }
			if !edge.found || abs(offset) < abs(edge.offset) { edge = {offset = offset, kind = .Grid, found = true} }
		}
		best = edge
	}
	return best
}

@(private = "file")
with_span :: proc(r: Box_Rect, axis: Snap_Axis, s: Span) -> Box_Rect {
	out := r
	if axis == .X { out.x, out.width = i32(s.lo), i32(s.hi - s.lo) }
	else { out.y, out.height = i32(s.lo), i32(s.hi - s.lo) }
	return out
}

// snap_rect snaps a rectangle being moved (sides = SNAP_MOVE) or resized
// (sides = the edges being dragged), and describes what it lines up with.
snap_rect :: proc(scene: ^Snap_Scene, rect: Box_Rect, sides: Snap_Sides) -> (res: Snap_Result) {
	res.rect = rect
	for axis in Snap_Axis {
		b := snap_axis(scene, rect, sides, axis)
		if !b.found { continue }
		s := moved(along(res.rect, axis), probes_for(sides, axis), b.offset)
		res.rect = with_span(res.rect, axis, s)
		res.offset[axis] = i32(b.offset)
		res.kind[axis] = b.kind
	}
	snap_annotate(scene, &res, sides)
	return
}

// snap_annotate fills in the alignment lines and equal gaps the result's
// rectangle meets exactly.
snap_annotate :: proc(scene: ^Snap_Scene, res: ^Snap_Result, sides: Snap_Sides) {
	res.line_count, res.gap_count = 0, 0
	r := res.rect
	for axis in Snap_Axis {
		s, c := along(r, axis), across(r, axis)
		full := Span{0, extent(scene, axis == .X ? .Y : .X)}
		for p in probes_for(sides, axis) {
			at := probe_at(s, p)
			span := c
			hit := false
			if .Guides in scene.targets {
				for g in scene.guides {
					if guide_axis(g) == axis && i64(g.position) == at { span = {min(span.lo, full.lo), max(span.hi, full.hi)}; hit = true }
				}
			}
			if .Objects in scene.targets {
				for o in scene.objects {
					so := along(o, axis)
					if probe_at(so, .Lo) == at || probe_at(so, .Mid) == at || probe_at(so, .Hi) == at {
						oc := across(o, axis)
						span = {min(span.lo, oc.lo), max(span.hi, oc.hi)}
						hit = true
					}
				}
			}
			if .Slide in scene.targets {
				e := extent(scene, axis)
				if at == 0 || at == e / 2 || at == e { span = {min(span.lo, full.lo), max(span.hi, full.hi)}; hit = true }
			}
			if hit && res.line_count < MAX_SNAP_LINES {
				res.lines[res.line_count] = {axis = axis, at = i32(at), from = i32(span.lo), to = i32(span.hi)}
				res.line_count += 1
			}
		}
	}
	if sides != SNAP_MOVE || .Objects not_in scene.targets { return }
	for axis in Snap_Axis { equal_gaps(scene, res, axis) }
}

@(private = "file")
add_gap :: proc(res: ^Snap_Result, axis: Snap_Axis, a, b: Box_Rect) {
	if res.gap_count >= MAX_SNAP_GAPS { return }
	sa, sb := along(a, axis), along(b, axis)
	ca, cb := across(a, axis), across(b, axis)
	shared := Span{max(ca.lo, cb.lo), min(ca.hi, cb.hi)}
	g := Snap_Gap{axis = axis, from = i32(sa.hi), to = i32(sb.lo), cross = i32(mid(shared))}
	for have in res.gaps[:res.gap_count] { if have == g { return } }
	res.gaps[res.gap_count] = g
	res.gap_count += 1
}

// equal_gaps marks r's gaps to its neighbours on one axis when they equal
// each other or a gap between two siblings, with those siblings' gaps.
@(private = "file")
equal_gaps :: proc(scene: ^Snap_Scene, res: ^Snap_Result, axis: Snap_Axis) {
	r := res.rect
	before, after, has_before, has_after := neighbours(scene.siblings, r, axis, 0)
	s := along(r, axis)
	gap_before := has_before ? s.lo - along(before, axis).hi : -1
	gap_after := has_after ? along(after, axis).lo - s.hi : -1
	pairs: [MAX_SNAP_PAIRS]Pair
	n := sibling_pairs(scene.siblings, axis, pairs[:])
	mark_before, mark_after := false, false
	if gap_before > 0 && gap_before == gap_after { mark_before, mark_after = true, true }
	for p in pairs[:n] {
		// A pair r now sits inside is not a gap any more.
		if has_before && has_after && p.a == before && p.b == after { continue }
		hit := false
		if gap_before > 0 && p.gap == gap_before { mark_before, hit = true, true }
		if gap_after > 0 && p.gap == gap_after { mark_after, hit = true, true }
		if hit { add_gap(res, axis, p.a, p.b) }
	}
	if mark_before { add_gap(res, axis, before, r) }
	if mark_after { add_gap(res, axis, r, after) }
}

// snap_distances measures from r to the nearest sibling on each side that
// shares some of its span across, or else to the slide's edge when r is
// inside it on that side.
snap_distances :: proc(scene: ^Snap_Scene, r: Box_Rect) -> (out: [4]Snap_Distance, n: int) {
	for axis in Snap_Axis {
		before, after, has_before, has_after := neighbours(scene.siblings, r, axis, 0)
		s, c := along(r, axis), across(r, axis)
		e := extent(scene, axis)
		lo_side, hi_side := axis == .X ? Snap_Side.Left : .Top, axis == .X ? Snap_Side.Right : .Bottom
		// Across, the line sits in the middle of what both share, kept on the slide.
		cross :: proc(a, b: Span, limit: i64) -> i32 {
			shared := Span{max(a.lo, b.lo), min(a.hi, b.hi)}
			shared = {max(shared.lo, 0), min(shared.hi, limit)}
			if shared.hi < shared.lo { return i32(clamp(mid(a), 0, limit)) }
			return i32(mid(shared))
		}
		limit := extent(scene, axis == .X ? .Y : .X)
		if has_before {
			b := along(before, axis)
			out[n] = {side = lo_side, gap = {axis = axis, from = i32(b.hi), to = i32(s.lo), cross = cross(c, across(before, axis), limit)}}
			n += 1
		} else if s.lo > 0 && s.lo <= e {
			out[n] = {side = lo_side, gap = {axis = axis, from = 0, to = i32(s.lo), cross = cross(c, c, limit)}, to_slide = true}
			n += 1
		}
		if has_after {
			a := along(after, axis)
			out[n] = {side = hi_side, gap = {axis = axis, from = i32(s.hi), to = i32(a.lo), cross = cross(c, across(after, axis), limit)}}
			n += 1
		} else if s.hi < e && s.hi >= 0 {
			out[n] = {side = hi_side, gap = {axis = axis, from = i32(s.hi), to = i32(e), cross = cross(c, c, limit)}, to_slide = true}
			n += 1
		}
	}
	return
}

// snap_gap_points is a gap's length in points, rounded to a tenth.
snap_gap_points :: proc(g: Snap_Gap) -> f64 {
	emu := f64(i64(g.to) - i64(g.from))
	return f64(i64(emu * 10 / EMU_PER_POINT + (emu >= 0 ? 0.5 : -0.5))) / 10
}
