package main

import "core:math"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Preset shapes (#53) are drawn as Dagda .Path elements: a closed polygon
// in the element's bounds, from deck.shape_outline. The bounds are the
// outline's box widened by half the outline width, so the whole stroke
// and a callout's tail are drawn. Every view that draws slides (the
// editor and its thumbnails, Present, Presenter View, PNG export, master
// and layout art) fills a Shape_Paths table that its host borrows; when
// a table is missing or full the shape is drawn as its rectangle.
//
// In the editor the shape's own element keeps the shape's rectangle, so
// selection, resizing and its edge zones are a rectangle's, and a second
// element under it, the shape's ID XOR shape_paths.mask, draws the outline.

SHAPE_PATH_POINTS_EACH :: 40 // the average a table is sized for

Shape_Paths :: struct {
	entries: []sdlhost.Element_Path,
	points:  []dagda.Point,
	used, points_used: int,
	// Turned objects' elements (transform.odin): the same views fill it,
	// and their hosts borrow it as App.rotations.
	rotations: []dagda.Element_Rotation,
	rotations_used: int,
	// The editor's outline element IDs: the shape's ID XOR mask.
	mask: dagda.Object_Id,
}

Shape_Path_Storage :: struct($N: int) {
	entries: [N]sdlhost.Element_Path,
	points:  [N * SHAPE_PATH_POINTS_EACH]dagda.Point,
	// A shape and its text label each, and the text boxes.
	rotations: [2 * N + deck.MAX_LAYERS]dagda.Element_Rotation,
}

shape_paths_bind :: proc(p: ^Shape_Paths, storage: ^Shape_Path_Storage($N)) {
	p.entries, p.points = storage.entries[:], storage.points[:]
	p.rotations = storage.rotations[:]
	p.used, p.points_used, p.rotations_used = 0, 0, 0
}

// shape_paths_reset empties the table at the start of a frame.
shape_paths_reset :: proc(p: ^Shape_Paths) {
	if p == nil { return }
	for &e in p.entries[:p.used] { e = {} }
	for &r in p.rotations[:p.rotations_used] { r = {} }
	p.used, p.points_used, p.rotations_used = 0, 0, 0
}

@(private = "file")
Poly :: [2 * deck.MAX_OUTLINE_POINTS + 8][2]f32

// Sutherland–Hodgman against one side of the clip rectangle.
@(private = "file")
clip_side :: proc(src: []([2]f32), dst: ^Poly, axis: int, limit: f32, keep_less: bool) -> int {
	n := 0
	inside :: proc(p: [2]f32, axis: int, limit: f32, keep_less: bool) -> bool {
		return keep_less ? p[axis] <= limit : p[axis] >= limit
	}
	for cur, i in src {
		prev := src[(i + len(src) - 1) % len(src)]
		cin, pin := inside(cur, axis, limit, keep_less), inside(prev, axis, limit, keep_less)
		if cin != pin && n < len(dst) {
			t := (limit - prev[axis]) / (cur[axis] - prev[axis])
			dst[n] = prev + (cur - prev) * t
			n += 1
		}
		if cin && n < len(dst) {
			dst[n] = cur
			n += 1
		}
	}
	return n
}

@(private = "file")
clip_poly :: proc(poly: ^Poly, n: int, c: dagda.Rect) -> int {
	a, b: Poly
	m := n
	a = poly^
	m = clip_side(a[:m], &b, 0, c.x, false)
	m = clip_side(b[:m], &a, 0, c.x + c.width, true)
	m = clip_side(a[:m], &b, 1, c.y, false)
	m = clip_side(b[:m], &a, 1, c.y + c.height, true)
	poly^ = a
	return m
}

// shape_path puts a preset shape's outline in the table for the element
// id, drawn with its rectangle at rect (canvas units) and an outline
// stroke wide. It returns the element's bounds; ok is false when the
// shape is not a preset, the table is full, or a clip leaves nothing.
shape_path :: proc(p: ^Shape_Paths, id: dagda.Object_Id, sh: deck.Shape, rect: dagda.Rect, stroke: f32, clip: Maybe(dagda.Rect) = nil) -> (bounds: dagda.Rect, ok: bool) {
	if p == nil || p.used >= len(p.entries) || !deck.is_preset(sh) || sh.rect.width <= 0 || sh.rect.height <= 0 { return }
	pts: [deck.MAX_OUTLINE_POINTS]deck.Shape_Point
	n := deck.shape_outline(sh, pts[:])
	if n < 3 { return }
	sx, sy := f64(rect.width) / f64(sh.rect.width), f64(rect.height) / f64(sh.rect.height)
	poly: Poly
	// A flip mirrors the outline in its box and a turn turns it about the
	// box's centre (transform.odin), so the path needs no rotation of its own.
	t := sh.transform
	rad := deck.rotation_degrees(t) * math.PI / 180
	cs, sn := math.cos(rad), math.sin(rad)
	mx, my := f64(rect.x) + f64(rect.width) / 2, f64(rect.y) + f64(rect.height) / 2
	for q, i in pts[:n] {
		px, py := q.x, q.y
		if t.flip_h { px = f64(sh.rect.width) - px }
		if t.flip_v { py = f64(sh.rect.height) - py }
		x, y := f64(rect.x) + px * sx, f64(rect.y) + py * sy
		if t.rotation != 0 {
			dx, dy := x - mx, y - my
			x, y = mx + dx * cs - dy * sn, my + dx * sn + dy * cs
		}
		poly[i] = {f32(x), f32(y)}
	}
	c, clipped := clip.?
	if clipped {
		n = clip_poly(&poly, n, c)
		if n < 3 { return }
	}
	x0, y0, x1, y1 := poly[0].x, poly[0].y, poly[0].x, poly[0].y
	for q in poly[1:n] {
		x0, y0, x1, y1 = min(x0, q.x), min(y0, q.y), max(x1, q.x), max(y1, q.y)
	}
	pad := max(stroke, 0) / 2
	bounds = {x0 - pad, y0 - pad, x1 - x0 + 2 * pad, y1 - y0 + 2 * pad}
	if clipped {
		left, top := max(bounds.x, c.x), max(bounds.y, c.y)
		right, bottom := min(bounds.x + bounds.width, c.x + c.width), min(bounds.y + bounds.height, c.y + c.height)
		bounds = {left, top, right - left, bottom - top}
	}
	if !(bounds.width > 0 && bounds.height > 0) || p.points_used + n > len(p.points) { return {}, false }
	out := p.points[p.points_used:][:n]
	for q, i in poly[:n] {
		out[i] = {(q.x - bounds.x) / bounds.width, (q.y - bounds.y) / bounds.height}
	}
	p.entries[p.used] = {id = id, points = out}
	p.used += 1
	p.points_used += n
	return bounds, true
}

// shape_path_view_id is the editor's outline element for a preset shape.
shape_path_view_id :: proc(w: ^Window, shape: dagda.Object_Id) -> dagda.Object_Id {
	return shape ~ w.shape_paths.mask
}

// Choose the outline mask clear of every live, reserved and view ID, and
// of the thumbnail and shape text IDs. Only preset shapes are checked.
shape_path_namespace :: proc(w: ^Window, used: map[dagda.Object_Id]bool) {
	mask := w.shape_paths.mask
	for {
		if mask != 0 && mask != w.thumbs.mask && mask != w.shape_text.mask {
			free := true
			check: for &s in w.doc.slides {
				for &sh in s.shapes {
					if !deck.is_preset(sh) { continue }
					v := sh.id ~ mask
					if used[v] || used[v ~ w.thumbs.mask] || used[v ~ w.shape_text.mask] {
						free = false
						break check
					}
				}
			}
			if free { break }
		}
		mask += 0x6a09_e667_f3bc_c909
	}
	w.shape_paths.mask = mask
}
