package main

import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// A preset shape's adjustment handle (#53): the yellow dot that sets a
// rounded rectangle's corner, a triangle's apex, an arrow's head and
// shaft, a chevron's point, a star's inner points or a callout's tail.
// It shows while the shape is the only thing selected and is not locked.
// Dragging it previews the change on the slide; letting go commits it as
// one undo step, and Escape (a cancelled gesture) leaves the shape as it was.

ROLE_ADJUST_HANDLE :: "shape.adjust_handle"
ADJUST_HANDLE_FILL :: dagda.Color{255, 204, 0, 255}
ADJUST_HANDLE_STROKE :: dagda.Color{92, 72, 0, 255}

Adjust_Drag :: struct {
	id:       dagda.Object_Id, // the handle's view ID
	dragging: bool,
	shape:    dagda.Object_Id,
	press:    dagda.Point,
	// The handle where the press began, in the shape's own frame (EMU).
	start:    deck.Shape_Point,
	// The shape as the drag would leave it.
	preview:  deck.Shape,
}

// adjust_target is the shape whose handle shows, if any.
adjust_target :: proc(w: ^Window) -> (sh: ^deck.Shape, pos: int, ok: bool) {
	if w.presenting || w.crop.active || w.painter.mode != .Off || w.layers.open || w.master_view.active { return }
	sel := selected_objects(w)
	if len(sel) != 1 { return }
	s, found, i := deck.find_shape(w.doc, sel[0])
	if found == nil || s.id != w.selected || found.locked || found.hidden || !deck.has_adjust_handle(found^) { return }
	return found, i, true
}

// adjust_handle_center is the handle on the canvas, for the shape drawn at
// its current (perhaps previewed) rectangle.
adjust_handle_center :: proc(w: ^Window, sh: deck.Shape) -> (p: dagda.Point, ok: bool) {
	shown := sh
	shown.rect = preview_rect(w, sh.id, sh.rect)
	if w.adjust.dragging && w.adjust.shape == sh.id {
		r := shown.rect
		shown = w.adjust.preview
		shown.rect = r
	}
	local := deck.shape_adjust_handle(shown) or_return
	sheet := editor_slide_bounds(w)
	sw, sh_h := deck.slide_dimensions(w.doc)
	if sw <= 0 || sh_h <= 0 { return }
	x := (f64(shown.rect.x) + local.x) * f64(sheet.width) / f64(sw)
	y := (f64(shown.rect.y) + local.y) * f64(sheet.height) / f64(sh_h)
	return {sheet.x + f32(x), sheet.y + f32(y)}, true
}

adjust_handle_size :: proc(w: ^Window) -> f32 {
	return editor_handle_size(w) * 1.25
}

// adjust_handle_elements draws the handle above the selection's.
adjust_handle_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> int {
	if len(out) == 0 || w.adjust.id == 0 { return 0 }
	sh, _, ok := adjust_target(w)
	if !ok { return 0 }
	c, shown := adjust_handle_center(w, sh^)
	if !shown { return 0 }
	size := adjust_handle_size(w)
	z := zoom_canvas_scale(w)
	chrome_add_graphic(w, {id = w.adjust.id, fill = ADJUST_HANDLE_FILL, stroke = ADJUST_HANDLE_STROKE, stroke_width = 1 / max(z, 0.01)})
	out[0] = {info = {id = w.adjust.id, role = ROLE_ADJUST_HANDLE}, kind = .Ellipse, bounds = {c.x - size / 2, c.y - size / 2, size, size}}
	return 1
}

// adjust_hit says whether a canvas point is on the handle.
adjust_hit :: proc(w: ^Window, p: dagda.Point) -> bool {
	sh, _, ok := adjust_target(w)
	if !ok { return false }
	c, shown := adjust_handle_center(w, sh^)
	if !shown { return false }
	reach := adjust_handle_size(w) / 2 + 2
	dx, dy := p.x - c.x, p.y - c.y
	return dx * dx + dy * dy <= reach * reach
}

// adjust_pointer drags the handle. handled is false for any gesture that
// does not start on it.
adjust_pointer :: proc(w: ^Window, ev: sdlhost.Pointer_Event) -> (changed, handled: bool) {
	a := &w.adjust
	switch ev.phase {
	case .Press:
		a.dragging = false
		if ev.modifiers != {} || !adjust_hit(w, ev.point) { return }
		sh, _, _ := adjust_target(w)
		start, ok := deck.shape_adjust_handle(sh^)
		if !ok { return }
		a.dragging, a.shape, a.press, a.start, a.preview = true, sh.id, ev.point, start, sh^
		w.keyboard.canvas_active = true
		return true, true
	case .Move, .Release:
		if !a.dragging { return }
		_, sh, pos := deck.find_shape(w.doc, a.shape)
		if sh == nil || sh.locked {
			a.dragging = false
			return true, true
		}
		dx, dy := sheet_to_emu(w.doc, editor_slide_bounds(w), f64(ev.point.x) - f64(a.press.x), f64(ev.point.y) - f64(a.press.y))
		a.preview = deck.shape_adjust_to(sh^, {a.start.x + f64(dx), a.start.y + f64(dy)})
		if ev.phase == .Release {
			a.dragging = false
			if a.preview.adjust != sh.adjust || a.preview.corner_radius != sh.corner_radius {
				_ = deck.modify_shape(w.doc, {sh.id, sh.revision}, a.preview, pos, PERSON)
			}
		}
		return true, true
	case .Cancel:
		if !a.dragging { return }
		a.dragging = false
		return true, true
	}
	return
}
