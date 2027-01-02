package export

import "core:math"
import "core:strconv"
import deck "../deck"

// Group transforms, shared by both import paths (#85).
//
// A group shape's xfrm places its box (off, ext) on its parent and says
// which rectangle of child coordinates (chOff, chExt) that box shows, so
// its members are scaled and moved by ext / chExt and off - chOff. A
// flipped group mirrors its members within its box, and a rotated one
// turns them about the box's centre. Groups nest, and each one's
// transform composes onto its parent's.
//
// A member keeps its own rotation and flips, composed with its groups':
// its centre goes exactly where the groups put it, its rotation adds the
// groups' (turned the other way under an odd number of flips), its flips
// add the groups' flips and its size is scaled by the groups' scales along
// its own axes. That is exact unless a group scales across and down by
// different amounts and something inside it is turned by other than a
// half turn: a presentation tool then skews the member, which a box
// cannot hold, and the member keeps its proportions instead.

// Child coordinates to slide EMU: p = (a·x + c·y + ox, b·x + d·y + oy).
// rot (clockwise, 60000ths of a degree) and the signed scales sx and sy
// are the same map as a turn after a scale, for members' own boxes.
Xform :: struct {
	a, b, c, d, ox, oy: f64,
	rot: i64,
	sx, sy: f64,
}

XFORM_IDENTITY :: Xform{a = 1, d = 1, sx = 1, sy = 1}

// xform_scale scales child coordinates by sx and sy, as a slide size
// VisiDeck cannot keep is stretched to 16:9.
xform_scale :: proc(sx, sy: f64) -> Xform {
	return {a = sx, d = sy, sx = sx, sy = sy}
}

// xform_box maps a box (x, y, cx, cy) in child coordinates through xf: the
// member's box before it turns. ok is false when the result does not fit a
// slide's coordinates.
xform_box :: proc(xf: Xform, x, y, cx, cy: i64) -> (r: deck.Box_Rect, ok: bool) {
	if cx < 0 || cy < 0 { return {}, false }
	fx, fy, fw, fh: f64
	if xf.b == 0 && xf.c == 0 {
		x0, x1 := xf.ox + f64(x) * xf.a, xf.ox + f64(x + cx) * xf.a
		y0, y1 := xf.oy + f64(y) * xf.d, xf.oy + f64(y + cy) * xf.d
		fx, fy = min(x0, x1), min(y0, y1)
		fw, fh = abs(x1 - x0), abs(y1 - y0)
	} else {
		mx, my := f64(x) + f64(cx) / 2, f64(y) + f64(cy) / 2
		px, py := xf.a * mx + xf.c * my + xf.ox, xf.b * mx + xf.d * my + xf.oy
		fw, fh = f64(cx) * abs(xf.sx), f64(cy) * abs(xf.sy)
		fx, fy = px - fw / 2, py - fh / 2
	}
	lim :: f64(max(i32) / 2)
	// Written so NaN, from a group scale of inf * 0, fails too.
	if !(abs(fx) <= lim && abs(fy) <= lim && fw >= 0 && fw <= lim && fh >= 0 && fh <= lim) { return {}, false }
	return {i32(math.round(fx)), i32(math.round(fy)), i32(math.round(fw)), i32(math.round(fh))}, true
}

// xform_flips reports whether xf mirrors across x and y, so a line read
// through it runs the other way.
xform_flips :: proc(xf: Xform) -> (h, v: bool) {
	return xf.sx < 0, xf.sy < 0
}

// xfrm_transform reads an a:xfrm's own rot, flipH and flipV.
xfrm_transform :: proc(doc: ^Xml_Doc, x: Xml_Id) -> (t: deck.Object_Transform) {
	if rot, ok := strconv.parse_i64(xml_attr(doc, x, "rot")); ok { t.rotation = deck.normalize_rotation(rot % deck.FULL_TURN) }
	t.flip_h = attr_on(xml_attr(doc, x, "flipH"))
	t.flip_v = attr_on(xml_attr(doc, x, "flipV"))
	return
}

// member_transform composes a member's own transform with its groups'.
member_transform :: proc(xf: Xform, own: deck.Object_Transform) -> deck.Object_Transform {
	t := own
	flip_h, flip_v := xform_flips(xf)
	mirrored := flip_h != flip_v
	t.rotation = deck.normalize_rotation(xf.rot + (mirrored ? -i64(own.rotation) : i64(own.rotation)))
	t.flip_h = own.flip_h != flip_h
	t.flip_v = own.flip_v != flip_v
	return t
}

// object_transform reads the transform of an sp, pic or cxnSp (its spPr's
// xfrm) through its groups' xf.
object_transform :: proc(doc: ^Xml_Doc, object: Xml_Id, xf: Xform) -> deck.Object_Transform {
	own: deck.Object_Transform
	if pr, has := xml_child(doc, object, "spPr"); has {
		if x, has_x := xml_child(doc, pr, "xfrm"); has_x { own = xfrm_transform(doc, x) }
	}
	return member_transform(xf, own)
}

// line_transform takes a line's flips into which corners it runs between
// (line_ends): a line's transform keeps only its rotation.
line_transform :: proc(sh: ^deck.Shape, t: deck.Object_Transform) {
	if t.flip_h { sh.line_ends ~= 5 }
	if t.flip_v { sh.line_ends ~= 10 }
	sh.transform = {rotation = t.rotation}
}

// group_xform is the transform a group shape's members are read through,
// given the one the group itself is read through. A missing chOff or
// chExt, or an empty chExt, leaves that part unscaled and unmoved.
group_xform :: proc(doc: ^Xml_Doc, group: Xml_Id, xf: Xform) -> (inner: Xform) {
	pr, has_pr := xml_child(doc, group, "grpSpPr")
	if !has_pr { return xf }
	x, has_x := xml_child(doc, pr, "xfrm")
	if !has_x { return xf }
	num :: proc(doc: ^Xml_Doc, el: Xml_Id, name: string, fallback: i64) -> i64 {
		read: int
		v, ok := strconv.parse_i64(xml_attr(doc, el, name), 10, &read)
		return ok && read > 0 ? v : fallback
	}
	ox, oy, cx, cy: i64
	if off, has := xml_child(doc, x, "off"); has { ox, oy = num(doc, off, "x", 0), num(doc, off, "y", 0) }
	if ext, has := xml_child(doc, x, "ext"); has { cx, cy = num(doc, ext, "cx", 0), num(doc, ext, "cy", 0) }
	cox, coy, ccx, ccy := ox, oy, cx, cy
	if ch, has := xml_child(doc, x, "chOff"); has { cox, coy = num(doc, ch, "x", ox), num(doc, ch, "y", oy) }
	if ch, has := xml_child(doc, x, "chExt"); has { ccx, ccy = num(doc, ch, "cx", cx), num(doc, ch, "cy", cy) }
	kx := ccx > 0 ? f64(cx) / f64(ccx) : 1
	ky := ccy > 0 ? f64(cy) / f64(ccy) : 1
	// On the parent: p = off + (c - chOff) * k, or mirrored within the
	// box, p = off + ext - (c - chOff) * k.
	px, psx := f64(ox) - f64(cox) * kx, kx
	py, psy := f64(oy) - f64(coy) * ky, ky
	own := xfrm_transform(doc, x)
	if own.flip_h { px, psx = f64(ox) + f64(cx) + f64(cox) * kx, -kx }
	if own.flip_v { py, psy = f64(oy) + f64(cy) + f64(coy) * ky, -ky }
	// Then turned about the box's centre: g = R·(diag·c + p - centre) + centre.
	ga, gb, gc, gd, gx, gy := psx, 0.0, 0.0, psy, px, py
	if own.rotation != 0 {
		rad := f64(own.rotation) / 60_000 * math.PI / 180
		cs, sn := math.cos(rad), math.sin(rad)
		mx, my := f64(ox) + f64(cx) / 2, f64(oy) + f64(cy) / 2
		ga, gb, gc, gd = cs * psx, sn * psx, -sn * psy, cs * psy
		dx, dy := px - mx, py - my
		gx, gy = mx + cs * dx - sn * dy, my + sn * dx + cs * dy
	}
	inner = {
		a = xf.a * ga + xf.c * gb, b = xf.b * ga + xf.d * gb,
		c = xf.a * gc + xf.c * gd, d = xf.b * gc + xf.d * gd,
		ox = xf.a * gx + xf.c * gy + xf.ox, oy = xf.b * gx + xf.d * gy + xf.oy,
		sx = xf.sx * psx, sy = xf.sy * psy,
	}
	flip_h, flip_v := xform_flips(xf)
	inner.rot = i64(deck.normalize_rotation(xf.rot + (flip_h != flip_v ? -i64(own.rotation) : i64(own.rotation))))
	return inner
}

@(private = "file")
attr_on :: proc(v: string) -> bool { return v == "1" || v == "true" }
