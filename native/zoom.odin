// Editor canvas zoom and pan using Dagda's region-scoped Canvas_Zoom.
//
// Zoom is per-window view state: it never dirties the document, enters undo,
// or alters export or Present geometry.
//
// Fit mode (manual == false) uses the fitted 16:9 slide rectangle from
// chrome_fit_slide(stage_rect) directly with Canvas_Zoom inactive (scale == 0),
// so Fit has zero transform overhead and refits automatically on window resize,
// rail/notes split drags, and toolbar/notes toggles.
//
// Manual zoom expresses scale relative to the slide's 960x540 logical-point
// coordinate space (the same base used for slide font scaling) and maps that
// onto Dagda's Canvas_Zoom over stage_rect while keeping all non-stage chrome
// elements in chrome_ids. When zoomed past Fit, themed horizontal/vertical
// scrollbars pan the slide across the full stage with margin.
package main

import "core:fmt"
import "core:math"
import "dagda:dagda"
import "dagda:dagda/sdlhost"

ZOOM_SLIDE_BASE_WIDTH :: f32(960)
ZOOM_SLIDE_BASE_HEIGHT :: f32(540)
ZOOM_MIN :: f32(0.25)
ZOOM_MAX :: f32(4.00)
ZOOM_STEPS :: [?]f32{0.25, 0.33, 0.50, 0.67, 0.75, 1.00, 1.25, 1.50, 2.00, 3.00, 4.00}

ZOOM_SCROLLBAR_THICKNESS :: f32(10)
ZOOM_SCROLLBAR_MARGIN :: f32(2)
ZOOM_SCROLLBAR_MIN_THUMB :: f32(24)
ZOOM_WHEEL_PAN_PX :: f32(48)

ROLE_ZOOM_IN :: "view.zoom_in"
ROLE_ZOOM_OUT :: "view.zoom_out"
ROLE_ZOOM_FIT :: "view.zoom_fit"
ROLE_STATUS_ZOOM :: "status.zoom"
ROLE_ZOOM_VTRACK :: "zoom.vtrack"
ROLE_ZOOM_VTHUMB :: "zoom.vthumb"
ROLE_ZOOM_HTRACK :: "zoom.htrack"
ROLE_ZOOM_HTHUMB :: "zoom.hthumb"

ZOOM_IN_LABEL :: "Zoom In"
ZOOM_OUT_LABEL :: "Zoom Out"
ZOOM_FIT_LABEL :: "Fit Slide"

// Non-Command view IDs owned by Zoom_State (status_id + 4 scrollbar rects).
// The three Command IDs (zoom_in_id, zoom_out_id, zoom_fit_id) are counted by len(Command).
ZOOM_EXTRA_ID_COUNT :: 5

Zoom_Drag_Mode :: enum {
	None,
	VBar,
	HBar,
}

Zoom_State :: struct {
	manual:      bool,
	scale:       f32,
	pan:         dagda.Point, // camera offset from slide center in 960x540 slide points

	canvas_zoom: dagda.Canvas_Zoom,
	chrome_ids:  []dagda.Object_Id,
	chrome_used: int,

	zoom_in_id:  dagda.Object_Id,
	zoom_out_id: dagda.Object_Id,
	zoom_fit_id: dagda.Object_Id,
	status_id:   dagda.Object_Id,
	vtrack_id:   dagda.Object_Id,
	vthumb_id:   dagda.Object_Id,
	htrack_id:   dagda.Object_Id,
	hthumb_id:   dagda.Object_Id,

	vtrack, vthumb: dagda.Rect,
	htrack, hthumb: dagda.Rect,
	has_vbar, has_hbar: bool,

	drag:        Zoom_Drag_Mode,
	drag_grab:   f32,
	drag_origin: dagda.Point,

	label_buf:        [16]u8,
	cached_w:         f32,
	cached_w_px:      f32,
	cached_w_pct:     int,
}

zoom_fit_scale :: proc(w: ^Window) -> f32 {
	slide := editor_slide_bounds(w)
	if slide.width <= 0 {
		return 1.0
	}
	return slide.width / slide_points_wide(w.doc)
}

zoom_effective_scale :: proc(w: ^Window) -> f32 {
	if w.zoom.manual {
		return clamp(w.zoom.scale, ZOOM_MIN, ZOOM_MAX)
	}
	return zoom_fit_scale(w)
}

// zoom_canvas_scale returns the factor applied to the fitted editor slide
// sheet (1.0 in Fit, Present, or Slide Sorter; >0 otherwise).
zoom_canvas_scale :: proc(w: ^Window) -> f32 {
	if !w.zoom.manual || w.presenting || w.sorter.active || w.layers.open {
		return 1.0
	}
	fit := zoom_fit_scale(w)
	if !(fit > 0) {
		return 1.0
	}
	return zoom_effective_scale(w) / fit
}

zoom_percent :: proc(w: ^Window) -> int {
	return max(1, int(math.round(zoom_effective_scale(w) * 100.0)))
}

zoom_label :: proc(w: ^Window) -> string {
	return fmt.bprintf(w.zoom.label_buf[:], "%d%%", zoom_percent(w))
}

zoom_max_pan :: proc(w: ^Window) -> dagda.Point {
	if !w.zoom.manual {
		return {}
	}
	s := zoom_effective_scale(w)
	if !(s > 0) {
		return {}
	}
	stage := w.chrome.stage_rect
	base_w, base_h := zoom_slide_base(w)
	sw := base_w * s
	sh := base_h * s
	excess_x := max(f32(0), sw + 2 * STAGE_MARGIN - stage.width)
	excess_y := max(f32(0), sh + 2 * STAGE_MARGIN - stage.height)
	return {excess_x * 0.5 / s, excess_y * 0.5 / s}
}

zoom_clamp_pan :: proc(w: ^Window) {
	if !w.zoom.manual {
		w.zoom.pan = {}
		return
	}
	mp := zoom_max_pan(w)
	w.zoom.pan.x = clamp(w.zoom.pan.x, -mp.x, mp.x)
	w.zoom.pan.y = clamp(w.zoom.pan.y, -mp.y, mp.y)
}

zoom_set_manual :: proc(w: ^Window, next_scale: f32, anchor: Maybe(dagda.Point) = nil) -> bool {
	if !(next_scale > 0) || math.is_nan(next_scale) || math.is_inf(next_scale) {
		return false
	}
	old_scale := zoom_effective_scale(w)
	old_pan := w.zoom.manual ? w.zoom.pan : dagda.Point{}
	clamped := clamp(next_scale, ZOOM_MIN, ZOOM_MAX)
	if p, has_anchor := anchor.?; has_anchor && old_scale > 0 && clamped > 0 {
		stage := w.chrome.stage_rect
		stage_cx := stage.x + stage.width * 0.5
		stage_cy := stage.y + stage.height * 0.5
		w.zoom.pan.x = old_pan.x + (p.x - stage_cx) * (1.0 / old_scale - 1.0 / clamped)
		w.zoom.pan.y = old_pan.y + (p.y - stage_cy) * (1.0 / old_scale - 1.0 / clamped)
	} else {
		w.zoom.pan = old_pan
	}
	w.zoom.manual = true
	w.zoom.scale = clamped
	zoom_clamp_pan(w)
	return true
}

zoom_can_in :: proc(w: ^Window) -> bool {
	return zoom_effective_scale(w) < ZOOM_MAX - 0.005
}

zoom_can_out :: proc(w: ^Window) -> bool {
	return zoom_effective_scale(w) > ZOOM_MIN + 0.005
}

zoom_in :: proc(w: ^Window) -> bool {
	cur := zoom_effective_scale(w)
	for step in ZOOM_STEPS {
		if step > cur + 0.005 {
			return zoom_set_manual(w, step)
		}
	}
	if cur < ZOOM_MAX - 0.005 {
		return zoom_set_manual(w, ZOOM_MAX)
	}
	return false
}

zoom_out :: proc(w: ^Window) -> bool {
	cur := zoom_effective_scale(w)
	steps := ZOOM_STEPS
	for i := len(steps) - 1; i >= 0; i -= 1 {
		if steps[i] < cur - 0.005 {
			return zoom_set_manual(w, steps[i])
		}
	}
	if cur > ZOOM_MIN + 0.005 {
		return zoom_set_manual(w, ZOOM_MIN)
	}
	return false
}

zoom_fit :: proc(w: ^Window) -> bool {
	w.zoom.manual = false
	w.zoom.scale = 0
	w.zoom.pan = {}
	w.zoom.drag = .None
	return true
}

// App.on_zoom callback: Ctrl+wheel over the editor stage and trackpad pinch
// gestures zoom smoothly around the pointer.
window_zoom :: proc(user_data: rawptr, ev: sdlhost.Zoom_Event) -> bool {
	w := (^Window)(user_data)
	if w.presenting || w.sorter.active || dialog_open(w) || w.choosing != .None {
		return false
	}
	if !(ev.scale > 0) || math.is_nan(ev.scale) || math.is_inf(ev.scale) {
		return false
	}
	in_stage := dagda.contains(w.chrome.stage_rect, ev.point)
	if ev.source == .Wheel && !in_stage {
		return false
	}
	cur := zoom_effective_scale(w)
	next := clamp(cur * ev.scale, ZOOM_MIN, ZOOM_MAX)
	if math.abs(next - cur) < 1e-4 {
		return false
	}
	anchor: Maybe(dagda.Point)
	if in_stage {
		anchor = ev.point
	}
	return zoom_set_manual(w, next, anchor)
}

// App.on_wheel callback: when zoomed past Fit, plain wheel pans vertically,
// Shift+wheel (and native horizontal trackpad scroll) pans horizontally over
// the slide stage, clamped to the same bounds as the scrollbars.
window_wheel :: proc(user_data: rawptr, ev: sdlhost.Wheel_Event) -> bool {
	w := (^Window)(user_data)
	if !w.zoom.manual || w.zoom.drag != .None || w.presenting || w.sorter.active ||
	   dialog_open(w) || w.choosing != .None || w.chrome.layout_menu_open || ribbon_popover_open(w) {
		return false
	}
	if .Ctrl in ev.modifiers || .GUI in ev.modifiers {
		return false
	}
	if !dagda.contains(w.chrome.stage_rect, ev.window_point) {
		return false
	}
	mp := zoom_max_pan(w)
	if mp.x <= 0.5 && mp.y <= 0.5 {
		return false
	}
	s := zoom_effective_scale(w)
	if !(s > 0) {
		return false
	}
	dx := (math.is_nan(ev.dx) || math.is_inf(ev.dx)) ? f32(0) : ev.dx
	dy := (math.is_nan(ev.dy) || math.is_inf(ev.dy)) ? f32(0) : ev.dy
	if dx == 0 && dy == 0 {
		return false
	}
	step := ZOOM_WHEEL_PAN_PX / s
	before := w.zoom.pan
	if mp.x > 0.5 && dx != 0 {
		w.zoom.pan.x = clamp(w.zoom.pan.x + dx * step, -mp.x, mp.x)
	}
	if mp.y > 0.5 && dy != 0 {
		w.zoom.pan.y = clamp(w.zoom.pan.y - dy * step, -mp.y, mp.y)
	}
	return w.zoom.pan != before
}

zoom_scrollbar_rects :: proc(w: ^Window) {
	z := &w.zoom
	z.has_vbar, z.has_hbar = false, false
	z.vtrack, z.vthumb = {}, {}
	z.htrack, z.hthumb = {}, {}
	if !z.manual || w.presenting || w.sorter.active {
		return
	}
	stage := w.chrome.stage_rect
	s := zoom_effective_scale(w)
	if !(s > 0) || stage.width <= ZOOM_SCROLLBAR_THICKNESS + 4 || stage.height <= ZOOM_SCROLLBAR_THICKNESS + 4 {
		return
	}
	mp := zoom_max_pan(w)
	z.has_vbar = mp.y > 0.5
	z.has_hbar = mp.x > 0.5
	if !z.has_vbar && !z.has_hbar {
		return
	}
	base_w, base_h := zoom_slide_base(w)
	content_w := base_w * s + 2 * STAGE_MARGIN
	content_h := base_h * s + 2 * STAGE_MARGIN
	if z.has_vbar {
		bottom_pad := z.has_hbar ? (ZOOM_SCROLLBAR_THICKNESS + ZOOM_SCROLLBAR_MARGIN * 2) : ZOOM_SCROLLBAR_MARGIN
		track := dagda.Rect{
			x      = stage.x + stage.width - ZOOM_SCROLLBAR_THICKNESS - ZOOM_SCROLLBAR_MARGIN,
			y      = stage.y + ZOOM_SCROLLBAR_MARGIN,
			width  = ZOOM_SCROLLBAR_THICKNESS,
			height = max(stage.height - ZOOM_SCROLLBAR_MARGIN - bottom_pad, 1),
		}
		ratio := clamp(stage.height / max(content_h, 1), 0, 1)
		thumb_h := clamp(track.height * ratio, min(ZOOM_SCROLLBAR_MIN_THUMB, track.height), track.height)
		travel := max(track.height - thumb_h, 0)
		t := clamp((z.pan.y + mp.y) / (2 * mp.y), 0, 1)
		z.vtrack = track
		z.vthumb = {
			x      = track.x + 1,
			y      = track.y + travel * t,
			width  = max(track.width - 2, 1),
			height = thumb_h,
		}
	}
	if z.has_hbar {
		right_pad := z.has_vbar ? (ZOOM_SCROLLBAR_THICKNESS + ZOOM_SCROLLBAR_MARGIN * 2) : ZOOM_SCROLLBAR_MARGIN
		track := dagda.Rect{
			x      = stage.x + ZOOM_SCROLLBAR_MARGIN,
			y      = stage.y + stage.height - ZOOM_SCROLLBAR_THICKNESS - ZOOM_SCROLLBAR_MARGIN,
			width  = max(stage.width - ZOOM_SCROLLBAR_MARGIN - right_pad, 1),
			height = ZOOM_SCROLLBAR_THICKNESS,
		}
		ratio := clamp(stage.width / max(content_w, 1), 0, 1)
		thumb_w := clamp(track.width * ratio, min(ZOOM_SCROLLBAR_MIN_THUMB, track.width), track.width)
		travel := max(track.width - thumb_w, 0)
		t := clamp((z.pan.x + mp.x) / (2 * mp.x), 0, 1)
		z.htrack = track
		z.hthumb = {
			x      = track.x + travel * t,
			y      = track.y + 1,
			width  = thumb_w,
			height = max(track.height - 2, 1),
		}
	}
}

zoom_scrollbar_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	zoom_clamp_pan(w)
	zoom_scrollbar_rects(w)
	z := &w.zoom
	if !z.has_vbar && !z.has_hbar {
		return 0
	}
	t := w.chrome.tokens
	track_col := t.surface_sunken
	track_col.a = 200
	thumb_idle := t.border_strong
	thumb_idle.a = 220
	thumb_drag := t.accent

	if z.has_vbar {
		chrome_add_graphic(w, {id = z.vtrack_id, fill = track_col, corner_radius = 4})
		out[n] = {info = {id = z.vtrack_id, role = ROLE_ZOOM_VTRACK}, kind = .Rectangle, bounds = z.vtrack}
		n += 1
		chrome_add_graphic(w, {id = z.vthumb_id, fill = z.drag == .VBar ? thumb_drag : thumb_idle, corner_radius = 4})
		out[n] = {info = {id = z.vthumb_id, role = ROLE_ZOOM_VTHUMB}, kind = .Rectangle, bounds = z.vthumb}
		n += 1
	}
	if z.has_hbar {
		chrome_add_graphic(w, {id = z.htrack_id, fill = track_col, corner_radius = 4})
		out[n] = {info = {id = z.htrack_id, role = ROLE_ZOOM_HTRACK}, kind = .Rectangle, bounds = z.htrack}
		n += 1
		chrome_add_graphic(w, {id = z.hthumb_id, fill = z.drag == .HBar ? thumb_drag : thumb_idle, corner_radius = 4})
		out[n] = {info = {id = z.hthumb_id, role = ROLE_ZOOM_HTHUMB}, kind = .Rectangle, bounds = z.hthumb}
		n += 1
	}
	return n
}

zoom_pointer :: proc(w: ^Window, ev: sdlhost.Pointer_Event) -> bool {
	z := &w.zoom
	if !z.manual || w.presenting || w.sorter.active {
		z.drag = .None
		return false
	}
	mp := zoom_max_pan(w)
	switch ev.phase {
	case .Press:
		if !ev.has_target {
			return false
		}
		if z.has_vbar && (ev.target_id == z.vthumb_id || ev.target_id == z.vtrack_id) && mp.y > 0 {
			z.drag = .VBar
			z.drag_origin = z.pan
			if ev.target_id == z.vthumb_id {
				z.drag_grab = ev.point.y - z.vthumb.y
				return true
			}
			// Track click jumps thumb center to ev.point.y.
			travel := max(z.vtrack.height - z.vthumb.height, 1)
			t := clamp((ev.point.y - z.vtrack.y - z.vthumb.height * 0.5) / travel, 0, 1)
			z.drag_grab = z.vthumb.height * 0.5
			z.pan.y = -mp.y + t * 2 * mp.y
			zoom_clamp_pan(w)
			return true
		}
		if z.has_hbar && (ev.target_id == z.hthumb_id || ev.target_id == z.htrack_id) && mp.x > 0 {
			z.drag = .HBar
			z.drag_origin = z.pan
			if ev.target_id == z.hthumb_id {
				z.drag_grab = ev.point.x - z.hthumb.x
				return true
			}
			travel := max(z.htrack.width - z.hthumb.width, 1)
			t := clamp((ev.point.x - z.htrack.x - z.hthumb.width * 0.5) / travel, 0, 1)
			z.drag_grab = z.hthumb.width * 0.5
			z.pan.x = -mp.x + t * 2 * mp.x
			zoom_clamp_pan(w)
			return true
		}
		return false
	case .Move, .Release:
		if z.drag == .None {
			return false
		}
		if z.drag == .VBar && z.has_vbar && mp.y > 0 {
			travel := max(z.vtrack.height - z.vthumb.height, 1)
			t := clamp((ev.point.y - z.drag_grab - z.vtrack.y) / travel, 0, 1)
			z.pan.y = -mp.y + t * 2 * mp.y
			zoom_clamp_pan(w)
		} else if z.drag == .HBar && z.has_hbar && mp.x > 0 {
			travel := max(z.htrack.width - z.hthumb.width, 1)
			t := clamp((ev.point.x - z.drag_grab - z.htrack.x) / travel, 0, 1)
			z.pan.x = -mp.x + t * 2 * mp.x
			zoom_clamp_pan(w)
		}
		if ev.phase == .Release {
			z.drag = .None
		}
		return true
	case .Cancel:
		if z.drag == .None {
			return false
		}
		z.pan = z.drag_origin
		z.drag = .None
		zoom_clamp_pan(w)
		return true
	}
	return false
}

zoom_sync_canvas_zoom :: proc(w: ^Window, elements: []dagda.Canvas_Element, slide_start, slide_end: int) {
	z := &w.zoom
	z.chrome_used = 0
	if !z.manual || w.presenting || w.sorter.active || w.layers.open {
		z.canvas_zoom = {}
		return
	}
	zoom_clamp_pan(w)
	slide := editor_slide_bounds(w)
	stage := w.chrome.stage_rect
	fit := zoom_fit_scale(w)
	scale := fit > 0 ? zoom_effective_scale(w) / fit : 1.0
	slide_cx := slide.x + slide.width * 0.5
	slide_cy := slide.y + slide.height * 0.5
	stage_cx := stage.x + stage.width * 0.5
	stage_cy := stage.y + stage.height * 0.5
	canvas_pan := dagda.Point{
		x = (slide_cx - stage_cx) + z.pan.x * fit,
		y = (slide_cy - stage_cy) + z.pan.y * fit,
	}
	for el in elements[:slide_start] {
		if z.chrome_used < len(z.chrome_ids) {
			z.chrome_ids[z.chrome_used] = el.info.id
			z.chrome_used += 1
		}
	}
	for el in elements[slide_end:] {
		if z.chrome_used < len(z.chrome_ids) {
			z.chrome_ids[z.chrome_used] = el.info.id
			z.chrome_used += 1
		}
	}
	z.canvas_zoom = {
		scale      = scale,
		pan        = canvas_pan,
		region     = stage,
		chrome_ids = z.chrome_ids[:z.chrome_used],
	}
}

zoom_append_chrome_ids :: proc(w: ^Window, extra: []dagda.Canvas_Element) {
	z := &w.zoom
	if !(z.canvas_zoom.scale > 0) {
		return
	}
	for el in extra {
		if z.chrome_used < len(z.chrome_ids) {
			z.chrome_ids[z.chrome_used] = el.info.id
			z.chrome_used += 1
		}
	}
	z.canvas_zoom.chrome_ids = z.chrome_ids[:z.chrome_used]
}
