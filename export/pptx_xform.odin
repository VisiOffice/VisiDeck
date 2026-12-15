package export

import "core:encoding/xml"
import "core:math"
import "core:strconv"
import deck "../deck"

// Group transforms, shared by both import paths (#85).
//
// A group shape's xfrm places its box (off, ext) on its parent and says
// which rectangle of child coordinates (chOff, chExt) that box shows, so
// its members are scaled and moved by ext / chExt and off - chOff. Groups
// nest, and each one's transform composes onto its parent's. A flipped
// group mirrors its members' places within its box; a rotated one is
// read as if upright, which the caller notes.

// Child coordinates to slide EMU: x' = ox + x * sx. A negative scale is a
// flip: the edges swap.
Xform :: struct { ox, oy, sx, sy: f64 }

XFORM_IDENTITY :: Xform{sx = 1, sy = 1}

// xform_box maps a box (x, y, cx, cy) in child coordinates through xf. ok
// is false when the result does not fit a slide's coordinates.
xform_box :: proc(xf: Xform, x, y, cx, cy: i64) -> (r: deck.Box_Rect, ok: bool) {
	if cx < 0 || cy < 0 { return {}, false }
	x0, x1 := xf.ox + f64(x) * xf.sx, xf.ox + f64(x + cx) * xf.sx
	y0, y1 := xf.oy + f64(y) * xf.sy, xf.oy + f64(y + cy) * xf.sy
	fx, fy := min(x0, x1), min(y0, y1)
	fw, fh := abs(x1 - x0), abs(y1 - y0)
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

// group_xform is the transform a group shape's members are read through,
// given the one the group itself is read through. A missing chOff or
// chExt, or an empty chExt, leaves that part unscaled and unmoved.
// rotated reports a rotation the members are read without.
group_xform :: proc(doc: ^xml.Document, group: xml.Element_ID, xf: Xform) -> (inner: Xform, rotated: bool) {
	inner = xf
	pr := xml_child(doc, group, "grpSpPr") or_return
	x := xml_child(doc, pr, "xfrm") or_return
	num :: proc(doc: ^xml.Document, el: xml.Element_ID, name: string, fallback: i64) -> i64 {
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
	if attr_on(xml_attr(doc, x, "flipH")) { px, psx = f64(ox) + f64(cx) + f64(cox) * kx, -kx }
	if attr_on(xml_attr(doc, x, "flipV")) { py, psy = f64(oy) + f64(cy) + f64(coy) * ky, -ky }
	inner = {ox = xf.ox + xf.sx * px, oy = xf.oy + xf.sy * py, sx = xf.sx * psx, sy = xf.sy * psy}
	if rot, ok := strconv.parse_int(xml_attr(doc, x, "rot")); ok && rot % 21_600_000 != 0 { rotated = true }
	return inner, rotated

	attr_on :: proc(v: string) -> bool { return v == "1" || v == "true" }
}
