package deck

import "core:math"
import "dagda:dagda"

// More shapes (#53). A preset shape is a .Rectangle with a geometry: it
// keeps everything a rectangle has (fill, outline, text, locks, layer order,
// snapping, groups, undo) and only its outline differs. The rounded
// rectangle keeps its radius in corner_radius, so a reader without presets
// draws it exactly; every other preset carries the adjust values of the
// .pptx preset of the same shape, in 1/100000 units, and is drawn by such a
// reader as the rectangle around it.
Shape_Geometry :: enum u8 {
	None,
	Rounded_Rectangle,
	Triangle,
	Right_Arrow,
	Left_Arrow,
	Up_Arrow,
	Down_Arrow,
	Chevron,
	Star,
	Callout, // a speech bubble: a rounded rectangle with a tail
}

MAX_SHAPE_ADJUST :: 3
MAX_OUTLINE_POINTS :: 64
// Adjust values are stored as written (a .pptx may hold any) and pinned
// to each preset's range when drawn. Beyond this they are refused.
SHAPE_ADJUST_LIMIT :: 10_000_000

SHAPE_ADJUST_COUNTS :: [Shape_Geometry]int {
	.None = 0, .Rounded_Rectangle = 0, .Triangle = 1,
	.Right_Arrow = 2, .Left_Arrow = 2, .Up_Arrow = 2, .Down_Arrow = 2,
	.Chevron = 1, .Star = 1, .Callout = 3,
}

// The .pptx defaults, which a new shape starts with.
SHAPE_ADJUST_DEFAULTS :: [Shape_Geometry][MAX_SHAPE_ADJUST]i32 {
	.None = {}, .Rounded_Rectangle = {},
	.Triangle = {50000, 0, 0},
	.Right_Arrow = {50000, 50000, 0}, .Left_Arrow = {50000, 50000, 0},
	.Up_Arrow = {50000, 50000, 0}, .Down_Arrow = {50000, 50000, 0},
	.Chevron = {50000, 0, 0},
	.Star = {19098, 0, 0},
	.Callout = {-20833, 62500, 16667},
}

// A new rounded rectangle's corner, as a share of its shorter side.
ROUNDED_RECTANGLE_ADJUST :: 16667

SHAPE_GEOMETRY_NAMES :: [Shape_Geometry]string {
	.None = "Rectangle", .Rounded_Rectangle = "Rounded Rectangle", .Triangle = "Triangle",
	.Right_Arrow = "Right Arrow", .Left_Arrow = "Left Arrow", .Up_Arrow = "Up Arrow", .Down_Arrow = "Down Arrow",
	.Chevron = "Chevron", .Star = "Star", .Callout = "Speech Bubble",
}

// The names agents use for each shape (edit_bridge insert_shape).
SHAPE_GEOMETRY_TOKENS :: [Shape_Geometry]string {
	.None = "rectangle", .Rounded_Rectangle = "rounded_rectangle", .Triangle = "triangle",
	.Right_Arrow = "right_arrow", .Left_Arrow = "left_arrow", .Up_Arrow = "up_arrow", .Down_Arrow = "down_arrow",
	.Chevron = "chevron", .Star = "star", .Callout = "callout",
}

// A point in a shape's own frame: EMU from the top left of its rect.
Shape_Point :: [2]f64

// is_preset reports a shape whose outline is not a plain or rounded
// rectangle: it is drawn from shape_outline.
is_preset :: proc(sh: Shape) -> bool {
	return sh.kind == .Rectangle && sh.geometry > .Rounded_Rectangle && sh.geometry <= .Callout
}

// has_adjust_handle reports a shape with a main adjustment to drag.
has_adjust_handle :: proc(sh: Shape) -> bool {
	return sh.kind == .Rectangle && sh.geometry != .None && sh.geometry <= .Callout
}

shape_display_name :: proc(sh: Shape) -> string {
	names := SHAPE_GEOMETRY_NAMES
	switch sh.kind {
	case .Rectangle: return sh.geometry <= .Callout ? names[sh.geometry] : "Rectangle"
	case .Ellipse: return "Ellipse"
	case .Line: return "Line"
	case .Picture: return "Picture"
	}
	return "Shape"
}

shape_kind_token :: proc(sh: Shape) -> string {
	tokens := SHAPE_GEOMETRY_TOKENS
	switch sh.kind {
	case .Rectangle: return sh.geometry <= .Callout ? tokens[sh.geometry] : "rectangle"
	case .Ellipse: return "ellipse"
	case .Line: return "line"
	case .Picture: return "picture"
	}
	return "shape"
}

// with_geometry gives a rectangle the geometry and its default adjustment.
// A rounded rectangle's corner follows its current size.
with_geometry :: proc(sh: Shape, geometry: Shape_Geometry) -> Shape {
	out := sh
	defaults := SHAPE_ADJUST_DEFAULTS
	out.kind = .Rectangle
	out.geometry = geometry
	out.adjust = defaults[geometry]
	if geometry == .Rounded_Rectangle {
		out.corner_radius = i32((i64(min(sh.rect.width, sh.rect.height)) * ROUNDED_RECTANGLE_ADJUST + 50000) / 100000)
	} else if geometry != .None {
		out.corner_radius = 0
	}
	return out
}

valid_shape_geometry :: proc(sh: Shape) -> bool {
	if sh.geometry == .None { return sh.adjust == {} }
	if sh.kind != .Rectangle || u8(sh.geometry) > u8(Shape_Geometry.Callout) { return false }
	counts := SHAPE_ADJUST_COUNTS
	n := counts[sh.geometry]
	for v, i in sh.adjust {
		if i >= n {
			if v != 0 { return false }
			continue
		}
		if v > SHAPE_ADJUST_LIMIT || v < -SHAPE_ADJUST_LIMIT { return false }
		// Only the callout's tail may lie left of or above the centre.
		if v < 0 && !(sh.geometry == .Callout && i < 2) { return false }
	}
	return true
}

@(private = "file")
pin :: proc(v: i32, lo, hi: f64) -> f64 {
	return clamp(f64(v), lo, max(lo, hi))
}

@(private = "file")
Outline :: struct {
	out: []Shape_Point,
	n: int,
}

@(private = "file")
put :: proc(o: ^Outline, x, y: f64) {
	if o.n > 0 && o.out[o.n - 1] == {x, y} { return }
	if o.n < len(o.out) {
		o.out[o.n] = {x, y}
		o.n += 1
	}
}

// A quarter arc from angle a0 to a1 (degrees, y down) around (cx, cy).
@(private = "file")
arc :: proc(o: ^Outline, cx, cy, r, a0, a1: f64) {
	ARC_STEPS :: 6
	if r <= 0 { put(o, cx, cy); return }
	for i in 0 ..= ARC_STEPS {
		a := (a0 + (a1 - a0) * f64(i) / ARC_STEPS) * math.PI / 180
		put(o, cx + r * math.cos(a), cy + r * math.sin(a))
	}
}

// Star proportions of the .pptx star5: its outer points fill the box.
@(private = "file")
STAR_HF :: 105146.0
@(private = "file")
STAR_VF :: 110557.0

@(private = "file")
Star_Frame :: struct { hc, svc, swd2, shd2, iwd2, ihd2: f64 }

@(private = "file")
star_frame :: proc(w, h: f64, adj: i32) -> Star_Frame {
	a := pin(adj, 0, 50000)
	f: Star_Frame
	f.hc = w / 2
	f.swd2 = w / 2 * STAR_HF / 100000
	f.shd2 = h / 2 * STAR_VF / 100000
	f.svc = h / 2 * STAR_VF / 100000
	f.iwd2 = f.swd2 * a / 50000
	f.ihd2 = f.shd2 * a / 50000
	return f
}

@(private = "file")
Callout_Frame :: struct { x_pos, y_pos, u1: f64 }

@(private = "file")
callout_frame :: proc(w, h: f64, adjust: [MAX_SHAPE_ADJUST]i32) -> Callout_Frame {
	return {
		x_pos = w / 2 + w * f64(adjust[0]) / 100000,
		y_pos = h / 2 + h * f64(adjust[1]) / 100000,
		u1 = min(min(w, h) * pin(adjust[2], 0, 50000) / 100000, min(w, h) / 2),
	}
}

// Shared by the arrows: shaft (a1) and head (a2), pinned as the .pptx
// presets pin them. long is the side the arrow points along.
@(private = "file")
arrow_parts :: proc(sh: Shape, long, across: f64) -> (shaft_half, head: f64) {
	ss := min(long, across)
	if ss <= 0 { return 0, 0 }
	a1 := pin(sh.adjust[0], 0, 100000)
	a2 := pin(sh.adjust[1], 0, 100000 * long / ss)
	return across * a1 / 200000, ss * a2 / 100000
}

// shape_outline is a preset's closed outline in its own frame, clockwise
// from the first point. It returns 0 for shapes drawn as rectangles,
// rounded rectangles, ellipses, lines and pictures.
shape_outline :: proc(sh: Shape, out: []Shape_Point) -> int {
	if !is_preset(sh) { return 0 }
	w, h := f64(sh.rect.width), f64(sh.rect.height)
	if w <= 0 || h <= 0 { return 0 }
	o := Outline{out = out}
	ss := min(w, h)
	#partial switch sh.geometry {
	case .Triangle:
		a := pin(sh.adjust[0], 0, 100000)
		put(&o, w * a / 100000, 0); put(&o, w, h); put(&o, 0, h)
	case .Right_Arrow:
		dy1, dx1 := arrow_parts(sh, w, h)
		x1, y1, y2 := w - dx1, h / 2 - dy1, h / 2 + dy1
		put(&o, 0, y1); put(&o, x1, y1); put(&o, x1, 0); put(&o, w, h / 2)
		put(&o, x1, h); put(&o, x1, y2); put(&o, 0, y2)
	case .Left_Arrow:
		dy1, dx1 := arrow_parts(sh, w, h)
		x2, y1, y2 := dx1, h / 2 - dy1, h / 2 + dy1
		put(&o, 0, h / 2); put(&o, x2, 0); put(&o, x2, y1); put(&o, w, y1)
		put(&o, w, y2); put(&o, x2, y2); put(&o, x2, h)
	case .Up_Arrow:
		dx1, dy2 := arrow_parts(sh, h, w)
		x1, x2, y2 := w / 2 - dx1, w / 2 + dx1, dy2
		put(&o, 0, y2); put(&o, w / 2, 0); put(&o, w, y2); put(&o, x2, y2)
		put(&o, x2, h); put(&o, x1, h); put(&o, x1, y2)
	case .Down_Arrow:
		dx1, dy2 := arrow_parts(sh, h, w)
		x1, x2, y1 := w / 2 - dx1, w / 2 + dx1, h - dy2
		put(&o, x1, 0); put(&o, x2, 0); put(&o, x2, y1); put(&o, w, y1)
		put(&o, w / 2, h); put(&o, 0, y1); put(&o, x1, y1)
	case .Chevron:
		x1 := ss * pin(sh.adjust[0], 0, 100000 * w / ss) / 100000
		x2 := w - x1
		put(&o, 0, 0); put(&o, x2, 0); put(&o, w, h / 2); put(&o, x2, h); put(&o, 0, h); put(&o, x1, h / 2)
	case .Star:
		f := star_frame(w, h, sh.adjust[0])
		rad :: math.PI / 180
		dx1, dx2 := f.swd2 * math.cos(18 * rad), f.swd2 * math.cos(54 * rad)
		dy1, dy2 := f.shd2 * math.sin(18 * rad), f.shd2 * math.sin(54 * rad)
		sdx1, sdx2 := f.iwd2 * math.cos(18 * rad), f.iwd2 * math.cos(54 * rad)
		sdy1, sdy2 := f.ihd2 * math.sin(54 * rad), f.ihd2 * math.sin(18 * rad)
		hc, svc := f.hc, f.svc
		y1, y2 := svc - dy1, svc + dy2
		sy1, sy2, sy3 := svc - sdy1, svc + sdy2, svc + f.ihd2
		put(&o, hc - dx1, y1); put(&o, hc - sdx2, sy1); put(&o, hc, svc - f.shd2); put(&o, hc + sdx2, sy1)
		put(&o, hc + dx1, y1); put(&o, hc + sdx1, sy2); put(&o, hc + dx2, y2); put(&o, hc, sy3)
		put(&o, hc - dx2, y2); put(&o, hc - sdx1, sy2)
	case .Callout:
		// The .pptx wedgeRoundRectCallout: the tail leaves the side nearest
		// its tip, between fixed twelfths of that side.
		f := callout_frame(w, h, sh.adjust)
		dx_pos, dy_pos := f.x_pos - w / 2, f.y_pos - h / 2
		dz := abs(dy_pos) - abs(dx_pos * h / w)
		x1 := w * (dx_pos > 0 ? 7 : 2) / 12
		x2 := w * (dx_pos > 0 ? 10 : 5) / 12
		y1 := h * (dy_pos > 0 ? 7 : 2) / 12
		y2 := h * (dy_pos > 0 ? 10 : 5) / 12
		xl := dz > 0 ? 0 : (dx_pos > 0 ? 0 : f.x_pos)
		yl := dz > 0 ? y1 : (dx_pos > 0 ? y1 : f.y_pos)
		xt := dz > 0 ? (dy_pos > 0 ? x1 : f.x_pos) : x1
		yt := dz > 0 ? (dy_pos > 0 ? 0 : f.y_pos) : 0
		xr := dz > 0 ? w : (dx_pos > 0 ? f.x_pos : w)
		yr := dz > 0 ? y1 : (dx_pos > 0 ? f.y_pos : y1)
		xb := dz > 0 ? (dy_pos > 0 ? f.x_pos : x1) : x1
		yb := dz > 0 ? (dy_pos > 0 ? f.y_pos : h) : h
		u := f.u1
		arc(&o, u, u, u, 180, 270)
		put(&o, x1, 0); put(&o, xt, yt); put(&o, x2, 0)
		arc(&o, w - u, u, u, 270, 360)
		put(&o, w, y1); put(&o, xr, yr); put(&o, w, y2)
		arc(&o, w - u, h - u, u, 0, 90)
		put(&o, x2, h); put(&o, xb, yb); put(&o, x1, h)
		arc(&o, u, h - u, u, 90, 180)
		put(&o, 0, y2); put(&o, xl, yl); put(&o, 0, y1)
	}
	if o.n > 1 && o.out[o.n - 1] == o.out[0] { o.n -= 1 }
	return o.n
}

// shape_outline_bounds is the box around a shape's drawing in its own
// frame: its rect, and the outline where it reaches outside (a callout's
// tail).
shape_outline_bounds :: proc(sh: Shape) -> (x0, y0, x1, y1: f64) {
	x0, y0, x1, y1 = 0, 0, f64(sh.rect.width), f64(sh.rect.height)
	pts: [MAX_OUTLINE_POINTS]Shape_Point
	for p in pts[:shape_outline(sh, pts[:])] {
		x0, y0 = min(x0, p.x), min(y0, p.y)
		x1, y1 = max(x1, p.x), max(y1, p.y)
	}
	return
}

// preset_text_box is where a preset's text wraps, in its own frame: the
// text rectangle of the .pptx preset.
preset_text_box :: proc(sh: Shape) -> (x0, y0, x1, y1: f64) {
	w, h := f64(sh.rect.width), f64(sh.rect.height)
	x0, y0, x1, y1 = 0, 0, w, h
	if !is_preset(sh) || w <= 0 || h <= 0 { return }
	ss := min(w, h)
	#partial switch sh.geometry {
	case .Triangle:
		a := pin(sh.adjust[0], 0, 100000)
		x0 = w * a / 200000
		x0, y0, x1 = x0, h / 2, x0 + w / 2
	case .Right_Arrow:
		dy1, dx1 := arrow_parts(sh, w, h)
		y0, y1 = h / 2 - dy1, h / 2 + dy1
		x1 = w - dx1 + (h / 2 > 0 ? y0 * dx1 / (h / 2) : 0)
	case .Left_Arrow:
		dy1, dx1 := arrow_parts(sh, w, h)
		y0, y1 = h / 2 - dy1, h / 2 + dy1
		x0 = dx1 - (h / 2 > 0 ? y0 * dx1 / (h / 2) : 0)
	case .Up_Arrow:
		dx1, dy2 := arrow_parts(sh, h, w)
		x0, x1 = w / 2 - dx1, w / 2 + dx1
		y0 = dy2 - (w / 2 > 0 ? x0 * dy2 / (w / 2) : 0)
	case .Down_Arrow:
		dx1, dy2 := arrow_parts(sh, h, w)
		x0, x1 = w / 2 - dx1, w / 2 + dx1
		y1 = h - dy2 + (w / 2 > 0 ? x0 * dy2 / (w / 2) : 0)
	case .Chevron:
		xa := ss * pin(sh.adjust[0], 0, 100000 * w / ss) / 100000
		if w - xa > xa { x0, x1 = xa, w - xa }
	case .Star:
		f := star_frame(w, h, sh.adjust[0])
		rad :: math.PI / 180
		x0, x1 = f.hc - f.iwd2 * math.cos(18 * rad), f.hc + f.iwd2 * math.cos(18 * rad)
		y0, y1 = f.svc - f.ihd2 * math.sin(54 * rad), f.svc + f.ihd2
	}
	return
}

// shape_adjust_handle is where a shape's adjustment handle sits in its own
// frame.
shape_adjust_handle :: proc(sh: Shape) -> (p: Shape_Point, ok: bool) {
	if !has_adjust_handle(sh) { return }
	w, h := f64(sh.rect.width), f64(sh.rect.height)
	ss := min(w, h)
	if ss <= 0 { return }
	switch sh.geometry {
	case .None: return
	case .Rounded_Rectangle: p = {min(f64(sh.corner_radius), ss / 2), 0}
	case .Triangle: p = {w * pin(sh.adjust[0], 0, 100000) / 100000, 0}
	case .Right_Arrow:
		dy1, dx1 := arrow_parts(sh, w, h)
		p = {w - dx1, h / 2 - dy1}
	case .Left_Arrow:
		dy1, dx1 := arrow_parts(sh, w, h)
		p = {dx1, h / 2 - dy1}
	case .Up_Arrow:
		dx1, dy2 := arrow_parts(sh, h, w)
		p = {w / 2 - dx1, dy2}
	case .Down_Arrow:
		dx1, dy2 := arrow_parts(sh, h, w)
		p = {w / 2 - dx1, h - dy2}
	case .Chevron: p = {w - ss * pin(sh.adjust[0], 0, 100000 * w / ss) / 100000, 0}
	case .Star:
		f := star_frame(w, h, sh.adjust[0])
		p = {f.hc, f.svc - f.ihd2}
	case .Callout:
		f := callout_frame(w, h, sh.adjust)
		p = {f.x_pos, f.y_pos}
	}
	return p, true
}

@(private = "file")
adjust_value :: proc(v, lo, hi: f64) -> i32 {
	return i32(math.round(clamp(v, lo, max(lo, hi))))
}

// shape_adjust_to moves a shape's adjustment so that its handle follows a
// point in the shape's own frame, as far as the preset allows. The result
// is the shape to commit.
shape_adjust_to :: proc(sh: Shape, p: Shape_Point) -> Shape {
	out := sh
	if !has_adjust_handle(sh) { return out }
	w, h := f64(sh.rect.width), f64(sh.rect.height)
	ss := min(w, h)
	if ss <= 0 { return out }
	switch sh.geometry {
	case .None:
	case .Rounded_Rectangle: out.corner_radius = adjust_value(p.x, 0, ss / 2)
	case .Triangle: out.adjust[0] = adjust_value(p.x * 100000 / w, 0, 100000)
	case .Right_Arrow:
		out.adjust[0] = adjust_value((h / 2 - p.y) * 200000 / h, 0, 100000)
		out.adjust[1] = adjust_value((w - p.x) * 100000 / ss, 0, 100000 * w / ss)
	case .Left_Arrow:
		out.adjust[0] = adjust_value((h / 2 - p.y) * 200000 / h, 0, 100000)
		out.adjust[1] = adjust_value(p.x * 100000 / ss, 0, 100000 * w / ss)
	case .Up_Arrow:
		out.adjust[0] = adjust_value((w / 2 - p.x) * 200000 / w, 0, 100000)
		out.adjust[1] = adjust_value(p.y * 100000 / ss, 0, 100000 * h / ss)
	case .Down_Arrow:
		out.adjust[0] = adjust_value((w / 2 - p.x) * 200000 / w, 0, 100000)
		out.adjust[1] = adjust_value((h - p.y) * 100000 / ss, 0, 100000 * h / ss)
	case .Chevron: out.adjust[0] = adjust_value((w - p.x) * 100000 / ss, 0, 100000 * w / ss)
	case .Star:
		f := star_frame(w, h, 0)
		out.adjust[0] = adjust_value(f.shd2 > 0 ? (f.svc - p.y) * 50000 / f.shd2 : 0, 0, 50000)
	case .Callout:
		limit := f64(SHAPE_ADJUST_LIMIT)
		out.adjust[0] = adjust_value((p.x - w / 2) * 100000 / w, -limit, limit)
		out.adjust[1] = adjust_value((p.y - h / 2) * 100000 / h, -limit, limit)
	}
	return out
}

// set_shape_adjust gives a preset shape new adjust values as one undo
// step. Locked shapes keep their geometry.
set_shape_adjust :: proc(d: ^Deck, target: dagda.Action_Target, adjust: [MAX_SHAPE_ADJUST]i32, actor: Actor, apply := true) -> Commit_Result {
	_, sh, i := find_shape(d, target.id)
	if sh == nil { return {err = .Unknown_Object} }
	if sh.revision != target.base_revision { return {err = .Stale_Revision, revision = sh.revision} }
	if sh.locked { return {err = .Object_Locked, revision = sh.revision} }
	next := sh^
	next.adjust = adjust
	if !is_preset(sh^) || !valid_shape_geometry(next) { return {err = .Invalid_Position, revision = sh.revision} }
	if !apply { return {revision = sh.revision} }
	return modify_shape(d, target, next, i, actor)
}

// default_new_shape is a shape as Insert makes it: the theme's colours, in
// the middle of a slide of the given size. Rectangles keep the small
// rounding they have always had; presets start with their default
// adjustment, squares for the triangle and star, upright for the up and
// down arrows.
default_new_shape :: proc(theme: Theme, kind: Shape_Kind, geometry: Shape_Geometry = .None, size := [2]i32{SLIDE_WIDTH_EMU, SLIDE_HEIGHT_EMU}) -> Shape {
	colors := palette(theme)
	sh := Shape{kind = kind, rect = {(size.x - 3_048_000) / 2, 2_286_000, 3_048_000, 1_714_500},
	        fill = color_from_rgba(colors.accent), outline = color_from_rgba(kind == .Line ? colors.line : colors.outline), outline_width = 28_575,
	        corner_radius = kind == .Rectangle ? 114_300 : 0, line_ends = kind == .Line ? 12 : 0}
	if kind != .Rectangle || geometry == .None { return sh }
	w, h: i32 = 3_048_000, 1_714_500
	#partial switch geometry {
	case .Triangle, .Star: w, h = 2_286_000, 2_286_000
	case .Up_Arrow, .Down_Arrow: w, h = 1_714_500, 2_286_000
	}
	sh.rect = {(size.x - w) / 2, (size.y - h) / 2, w, h}
	return with_geometry(sh, geometry)
}
