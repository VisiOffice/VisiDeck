// The ruler (#91): View > Ruler shows a strip along the top and the left
// of the slide area, in inches, or in centimetres when the deck's grid
// spacing is metric, counted from the slide's top-left corner. It follows
// zoom and scrolling, marks the extent of the selection (or of what is
// being dragged), and dragging from it into the slide makes a guide:
// from the top ruler a horizontal one, from the left ruler a vertical one,
// in one undo step. Escape during the drag, or releasing off the slide,
// makes none.
//
// The ruler is chrome: it is drawn over the stage's edge in window
// coordinates and never zooms itself. Whether it is shown is the person's
// view (snap.odin keeps it with the snap targets). Present, thumbnails and
// exports never draw it.
package main

import "core:fmt"
import "core:math"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

ROLE_RULER_TOP :: "ruler.top"
ROLE_RULER_LEFT :: "ruler.left"
ROLE_RULER_CORNER :: "ruler.corner"
ROLE_RULER_TICK :: "ruler.tick"
ROLE_RULER_NUMBER :: "ruler.number"
ROLE_RULER_EXTENT :: "ruler.selection"
ROLE_RULER_SLIDE :: "ruler.slide"
ROLE_RULER_GUIDE :: "ruler.new_guide"
ROLE_RULER_GUIDE_POSITION :: "ruler.new_guide_position"

RULER_PX :: f32(18)
RULER_TICK_CAP :: 200
RULER_LABEL_CAP :: 72
// The finest ticks stay this far apart on screen; numbers this far.
RULER_MIN_TICK_PX :: f64(5)
RULER_MIN_NUMBER_PX :: f64(30)

// Slots after SNAP_ID_RULER.
RULER_ID_TOP :: 0
RULER_ID_LEFT :: 1
RULER_ID_CORNER :: 2
RULER_ID_SLIDE :: 3 // and 4
RULER_ID_EXTENT :: 5 // and 6
RULER_ID_TICKS :: 7
RULER_ID_LABELS :: RULER_ID_TICKS + RULER_TICK_CAP
RULER_ID_PREVIEW :: RULER_ID_LABELS + RULER_LABEL_CAP
RULER_ID_PREVIEW_TEXT :: RULER_ID_PREVIEW + 1
RULER_ID_COUNT :: RULER_ID_PREVIEW_TEXT + 1
RULER_ELEMENT_COUNT :: RULER_ID_PREVIEW // the preview is drawn with the slide
RULER_GRAPHIC_COUNT :: RULER_ID_LABELS + 1

Ruler_Drag :: struct {
	active:      bool,
	orientation: deck.Guide_Orientation,
	point:       dagda.Point, // in the slide's (zoomed) coordinates
	position:    i32,         // EMU along the guide's axis, in the deck's slide size
	inside:      bool,        // released here, a guide is made
}

// A ruler unit: its length in EMU, its name, and how finely it divides.
Ruler_Unit :: struct {
	emu:       f64,
	name:      string,
	divisions: []int, // finest first
}

RULER_INCH_DIVISIONS := [?]int{8, 4, 2, 1}
RULER_CM_DIVISIONS := [?]int{10, 2, 1}

// ruler_unit is centimetres when the grid spacing is a whole number of
// millimetres, as every metric spacing VisiDeck offers is and none of the
// inch ones; otherwise inches.
ruler_unit :: proc(w: ^Window) -> Ruler_Unit {
	if deck.grid_spacing_of(w.doc) % 36_000 == 0 {
		return {emu = 360_000, name = "cm", divisions = RULER_CM_DIVISIONS[:]}
	}
	return {emu = 914_400, name = "in", divisions = RULER_INCH_DIVISIONS[:]}
}

// ruler_steps picks the finest division whose ticks are at least
// RULER_MIN_TICK_PX apart, and how many units apart the numbers go.
ruler_steps :: proc(unit: Ruler_Unit, px_per_unit: f64) -> (division: int, number_every: int) {
	division = 1
	for d in unit.divisions {
		if px_per_unit / f64(d) >= RULER_MIN_TICK_PX { division = d; break }
	}
	number_every = 1
	for k in ([?]int{1, 2, 5, 10, 20, 50}) {
		number_every = k
		if px_per_unit * f64(k) >= RULER_MIN_NUMBER_PX { break }
	}
	return
}

// ruler_zoom maps the slide's canvas coordinates to the window's, as
// zoom_sync_canvas_zoom tells the host to.
Ruler_Map :: struct {
	active: bool,
	scale:  f32,
	pan, c: dagda.Point,
}

ruler_map :: proc(w: ^Window) -> (m: Ruler_Map) {
	z := &w.zoom
	if !z.manual || w.presenting || w.sorter.active { return }
	zoom_clamp_pan(w)
	slide := editor_slide_bounds(w)
	stage := w.chrome.stage_rect
	fit := zoom_fit_scale(w)
	m.active = true
	m.scale = fit > 0 ? zoom_effective_scale(w) / fit : 1
	m.c = {stage.x + stage.width * 0.5, stage.y + stage.height * 0.5}
	m.pan = {(slide.x + slide.width * 0.5) - m.c.x + z.pan.x * fit, (slide.y + slide.height * 0.5) - m.c.y + z.pan.y * fit}
	return
}

ruler_to_window :: proc(m: Ruler_Map, p: dagda.Point) -> dagda.Point {
	if !m.active { return p }
	return {m.c.x + (p.x - m.c.x - m.pan.x) * m.scale, m.c.y + (p.y - m.c.y - m.pan.y) * m.scale}
}

ruler_from_window :: proc(m: Ruler_Map, q: dagda.Point) -> dagda.Point {
	if !m.active || m.scale <= 0 { return q }
	return {(q.x - m.c.x) / m.scale + m.c.x + m.pan.x, (q.y - m.c.y) / m.scale + m.c.y + m.pan.y}
}

ruler_shown :: proc(w: ^Window) -> bool {
	return w.snap.ruler && !w.presenting && !w.sorter.active && w.chrome.stage_rect.width > 2 * RULER_PX && w.chrome.stage_rect.height > 2 * RULER_PX
}

ruler_strips :: proc(w: ^Window) -> (top, left: dagda.Rect) {
	s := w.chrome.stage_rect
	return {s.x, s.y, s.width, RULER_PX}, {s.x, s.y, RULER_PX, s.height}
}

// ruler_extent is the box around the selection, as it is being dragged.
ruler_extent :: proc(w: ^Window) -> (deck.Box_Rect, bool) {
	ids := selected_objects(w)
	if len(ids) == 0 { return {}, false }
	rects: [deck.MAX_LAYERS]deck.Box_Rect
	n := 0
	for id in ids {
		f, ok := box_snapshot(w, id)
		if !ok || f.slide != w.selected { continue }
		rects[n] = preview_rect(w, id, f.rect)
		n += 1
	}
	if n == 0 { return {}, false }
	return snap_union(rects[:n]), true
}

// ruler_elements draws both rulers, in the window's (unzoomed) coordinates.
ruler_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	if !ruler_shown(w) || len(out) < RULER_ELEMENT_COUNT { return 0 }
	v := &w.snap
	ids := v.ids[SNAP_ID_RULER:]
	t := w.chrome.tokens
	top, left := ruler_strips(w)
	m := ruler_map(w)
	sheet := editor_slide_bounds(w)
	a := ruler_to_window(m, {sheet.x, sheet.y})
	b := ruler_to_window(m, {sheet.x + sheet.width, sheet.y + sheet.height})
	add :: proc(w: ^Window, out: []dagda.Canvas_Element, n: ^int, id: dagda.Object_Id, role: string, kind: dagda.Element_Kind, r: dagda.Rect, fill: dagda.Color, stroke := dagda.Color{}) {
		// A frame paints only its outline, so a tick's is as wide as the tick.
		edge, width := stroke, stroke.a > 0 ? f32(1) : 0
		if kind == .Frame { edge, width = fill, min(r.width, r.height) }
		chrome_add_graphic(w, {id = id, fill = fill, stroke = edge, stroke_width = width})
		out[n^] = {info = {id = id, role = role}, kind = kind, bounds = r}
		n^ += 1
	}
	clip :: proc(lo, hi, min_v, max_v: f32) -> (f32, f32) { return max(lo, min_v), min(hi, max_v) }

	add(w, out, &n, ids[RULER_ID_TOP], ROLE_RULER_TOP, .Rectangle, top, t.surface, t.border)
	add(w, out, &n, ids[RULER_ID_LEFT], ROLE_RULER_LEFT, .Rectangle, left, t.surface, t.border)
	// The slide's span is the brighter part of each ruler.
	x0, x1 := clip(a.x, b.x, top.x + RULER_PX, top.x + top.width)
	y0, y1 := clip(a.y, b.y, left.y + RULER_PX, left.y + left.height)
	if x1 > x0 { add(w, out, &n, ids[RULER_ID_SLIDE], ROLE_RULER_SLIDE, .Rectangle, {x0, top.y + 2, x1 - x0, RULER_PX - 4}, t.surface_sunken) }
	if y1 > y0 { add(w, out, &n, ids[RULER_ID_SLIDE + 1], ROLE_RULER_SLIDE, .Rectangle, {left.x + 2, y0, RULER_PX - 4, y1 - y0}, t.surface_sunken) }
	if r, ok := ruler_extent(w); ok {
		band := t.accent
		band.a = 90
		sw, sh_h := f64(w.doc.slide_width), f64(w.doc.slide_height)
		if sw <= 0 || sh_h <= 0 { sw, sh_h = deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU }
		p := ruler_to_window(m, {sheet.x + f32(f64(r.x) * f64(sheet.width) / sw), sheet.y + f32(f64(r.y) * f64(sheet.height) / sh_h)})
		q := ruler_to_window(m, {sheet.x + f32(f64(i64(r.x) + i64(r.width)) * f64(sheet.width) / sw), sheet.y + f32(f64(i64(r.y) + i64(r.height)) * f64(sheet.height) / sh_h)})
		ex0, ex1 := clip(p.x, q.x, top.x + RULER_PX, top.x + top.width)
		ey0, ey1 := clip(p.y, q.y, left.y + RULER_PX, left.y + left.height)
		if ex1 > ex0 { add(w, out, &n, ids[RULER_ID_EXTENT], ROLE_RULER_EXTENT, .Rectangle, {ex0, top.y + 2, ex1 - ex0, RULER_PX - 4}, band) }
		if ey1 > ey0 { add(w, out, &n, ids[RULER_ID_EXTENT + 1], ROLE_RULER_EXTENT, .Rectangle, {left.x + 2, ey0, RULER_PX - 4, ey1 - ey0}, band) }
	}

	unit := ruler_unit(w)
	ink := chrome_muted_text(w)
	ticks, labels := 0, 0
	font := max(w.chrome.small_px - 2, 8)
	for axis in ([2]deck.Guide_Orientation{.Vertical, .Horizontal}) {
		// A vertical guide's positions run along the top ruler.
		extent := f64(deck.guide_extent(w.doc, axis))
		lo, hi := axis == .Vertical ? a.x : a.y, axis == .Vertical ? b.x : b.y
		if extent <= 0 || hi <= lo { continue }
		px_per_emu := f64(hi - lo) / extent
		division, every := ruler_steps(unit, unit.emu * px_per_emu)
		step := unit.emu / f64(division)
		strip := axis == .Vertical ? top : left
		start := axis == .Vertical ? strip.x + RULER_PX : strip.y + RULER_PX
		stop := axis == .Vertical ? strip.x + strip.width : strip.y + strip.height
		count := int(extent / step + 1e-6)
		for k in 0 ..= count {
			at := lo + f32(f64(k) * step * px_per_emu)
			if at < start || at > stop { continue }
			if ticks >= RULER_TICK_CAP { break }
			whole := k % division == 0
			half := division % 2 == 0 && k % (division / 2) == 0
			length := whole ? RULER_PX * 0.5 : half ? RULER_PX * 0.35 : RULER_PX * 0.2
			r := axis == .Vertical ? dagda.Rect{math.floor(at), strip.y + RULER_PX - length, 1, length} : dagda.Rect{strip.x + RULER_PX - length, math.floor(at), length, 1}
			add(w, out, &n, ids[RULER_ID_TICKS + ticks], ROLE_RULER_TICK, .Frame, r, ink)
			ticks += 1
			units := k / division
			if !whole || units == 0 || units % every != 0 || labels >= RULER_LABEL_CAP { continue }
			text := fmt.bprintf(v.ruler_labels[labels][:], "%d", units)
			id := ids[RULER_ID_LABELS + labels]
			lr := axis == .Vertical ? dagda.Rect{at + 2, strip.y, 28, RULER_PX * 0.6} : dagda.Rect{strip.x, at + 1, RULER_PX * 0.75, font + 2}
			if axis == .Vertical && lr.x + lr.width > stop || axis == .Horizontal && lr.y + lr.height > stop { continue }
			out[n] = {info = {id = id, role = ROLE_RULER_NUMBER}, kind = .Label, text = text, bounds = lr}
			chrome_add_label_style(w, id, {box = .None, color = ink, font_size = font, align = axis == .Vertical ? .Left : .Center, valign = .Top})
			n += 1
			labels += 1
		}
	}
	add(w, out, &n, ids[RULER_ID_CORNER], ROLE_RULER_CORNER, .Rectangle, {top.x, top.y, RULER_PX, RULER_PX}, t.surface, t.border)
	return
}

// ruler_position is where a guide dragged out of the ruler to canvas point
// p (in the slide's coordinates) would go, and whether p is on the slide.
ruler_position :: proc(w: ^Window, o: deck.Guide_Orientation, p: dagda.Point) -> (position: i32, inside: bool) {
	sheet := editor_slide_bounds(w)
	extent := f64(deck.guide_extent(w.doc, o))
	along, start, size := p.x, sheet.x, sheet.width
	if o == .Horizontal { along, start, size = p.y, sheet.y, sheet.height }
	if size <= 0 { return 0, false }
	inside = along >= start && along <= start + size
	emu := math.round(f64(along - start) * extent / f64(size))
	return i32(clamp(emu, 0, extent)), inside
}

// ruler_pointer drags a new guide out of the ruler.
ruler_pointer :: proc(w: ^Window, ev: sdlhost.Pointer_Event) -> (changed: bool, handled: bool) {
	d := &w.snap.ruler_drag
	switch ev.phase {
	case .Press:
		if !ruler_shown(w) || !ev.has_target { return false, false }
		ids := w.snap.ids[SNAP_ID_RULER:]
		top, left := ruler_strips(w)
		mine := false
		for id in ids[:RULER_ID_PREVIEW] { if id == ev.target_id { mine = true; break } }
		if !mine { return false, false }
		corner := dagda.Rect{top.x, top.y, RULER_PX, RULER_PX}
		if dagda.contains(corner, ev.point) || len(w.doc.guides) >= deck.MAX_GUIDES || w.choosing != .None { return false, true }
		o := dagda.contains(top, ev.point) ? deck.Guide_Orientation.Horizontal : .Vertical
		d^ = {active = true, orientation = o}
		return true, true
	case .Move, .Release:
		if !d.active { return false, false }
		d.point = ruler_from_window(ruler_map(w), ev.point)
		d.position, d.inside = ruler_position(w, d.orientation, d.point)
		if ev.phase == .Release {
			o, position, inside := d.orientation, d.position, d.inside
			d^ = {}
			if inside {
				if _, res := deck.add_guide(w.doc, o, position, PERSON); res.changed { w.guides.guides_hidden = false }
			}
		}
		return true, true
	case .Cancel:
		if !d.active { return false, false }
		d^ = {}
		return true, true
	}
	return false, false
}

// ruler_readout says where the new guide would go, in the ruler's units.
ruler_readout :: proc(w: ^Window, position: i32) -> string {
	unit := ruler_unit(w)
	return fmt.bprintf(w.snap.readout[:], "%.2f %s", f64(position) / unit.emu, unit.name)
}

// ruler_preview_elements draws the guide being dragged out of the ruler
// across the slide, in the slide's (zoomed) coordinates.
ruler_preview_elements :: proc(w: ^Window, sheet: dagda.Rect, out: []dagda.Canvas_Element) -> (n: int) {
	d := &w.snap.ruler_drag
	if !d.active || len(out) < 2 || !ruler_shown(w) { return 0 }
	ids := w.snap.ids[SNAP_ID_RULER:]
	z := max(zoom_canvas_scale(w), 1e-3)
	color := dagda.Color{224, 128, 0, d.inside ? 235 : 110}
	line: dagda.Rect
	if d.orientation == .Vertical {
		x := clamp(d.point.x, sheet.x, sheet.x + sheet.width)
		line = {x, sheet.y, 1 / z, sheet.height}
	} else {
		y := clamp(d.point.y, sheet.y, sheet.y + sheet.height)
		line = {sheet.x, y, sheet.width, 1 / z}
	}
	chrome_add_graphic(w, {id = ids[RULER_ID_PREVIEW], fill = color, stroke = color, stroke_width = 1 / z})
	out[n] = {info = {id = ids[RULER_ID_PREVIEW], role = ROLE_RULER_GUIDE}, kind = .Frame, bounds = line}
	n += 1
	if !d.inside { return }
	text := ruler_readout(w, d.position)
	width := (f32(math.ceil(chrome_measure_text(w, text, w.chrome.small_px))) + 14) / z
	height := (math.ceil(w.chrome.small_px) + 10) / z
	offset := 10 / z
	id := ids[RULER_ID_PREVIEW_TEXT]
	out[n] = {info = {id = id, role = ROLE_RULER_GUIDE_POSITION}, kind = .Label, text = text,
	          bounds = {d.point.x + offset, d.point.y + offset, width, height}}
	chrome_add_label_style(w, id, {box = .Box, font_size = w.chrome.small_px / z, align = .Center, valign = .Middle})
	n += 1
	return
}
