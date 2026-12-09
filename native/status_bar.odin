package main

import "core:fmt"
import "core:math"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

ROLE_POSITION :: "status.position"

// Show the most recent operation while its message applies. A failed
// operation keeps its reason even if the author continues editing.
save_status :: proc(w: ^Window) -> string {
	if w.painter.mode == .Sticky {
		return "Format Painter locked — click targets or press Esc"
	}
	if w.painter.mode == .Once {
		return "Format Painter active — click a target or press Esc"
	}
	if w.shapes.picture_too_large && w.shapes.picture_error_revision == w.doc.revision {
		return "Picture exceeds the 25 MB limit."
	}
	if w.status_is_export {
		if w.export_tried && (w.export_error != .None || w.exported_revision == w.doc.revision) {
			return export_error_message(w.export_kind, w.export_error)
		}
	} else if w.save_tried && (w.save_error != .None || !window_is_dirty(w)) {
		return save_error_message(w.save_error)
	}
	if w.recovery != nil && w.recovery.restored {
		return "Recovered, not saved yet"
	}
	if window_is_dirty(w) {
		return "Unsaved changes"
	}
	return ""
}

status_zoom_width :: proc(w: ^Window, zoom_text: string, px: f32) -> f32 {
	pct := zoom_percent(w)
	if w.zoom.cached_w > 0 && w.zoom.cached_w_px == px && w.zoom.cached_w_pct == pct {
		return w.zoom.cached_w
	}
	sample := len(zoom_text) >= 4 ? zoom_text : "100%"
	width := math.ceil(chrome_measure_text(w, sample, px)) + 20
	w.zoom.cached_w = width
	w.zoom.cached_w_px = px
	w.zoom.cached_w_pct = pct
	return width
}

// Measure how tall the status bar needs to be for the current viewport width
// and text scale. Always one 28px row at normal sizes; wraps to 2 rows only at
// extreme narrow width + large text scale so nothing ever clips.
status_bar_height :: proc(w: ^Window, position, count: int) -> f32 {
	c := &w.chrome
	pos_text := fmt.bprintf(w.position_buf[:], "Slide %d of %d", position, count)
	status_text := save_status(w)
	zoom_text := zoom_label(w)
	pos_w := math.ceil(chrome_measure_text(w, pos_text, c.small_px, true)) + 34
	msg_w := len(status_text) > 0 ? math.ceil(chrome_measure_text(w, status_text, c.small_px, true)) + 34 : 0
	zoom_w := status_zoom_width(w, zoom_text, c.small_px)
	notes_w := math.ceil(chrome_measure_text(w, command_label(w, .Toggle_Notes), c.small_px)) + 20
	needed := 24 + pos_w + 8 + msg_w + (msg_w > 0 ? 8 : 0) + zoom_w + 8 + notes_w
	if needed > w.viewport.width && w.viewport.width > 0 {
		c.status_rows = 2
		return c.status_row_h * 2
	}
	c.status_rows = 1
	return c.status_row_h
}

status_bar_elements :: proc(w: ^Window, out: []dagda.Canvas_Element, position, count: int) -> (n: int) {
	c := &w.chrome
	t := c.tokens
	bar := c.status_rect
	if bar.width <= 0 || bar.height <= 0 {
		return 0
	}

	// Status bar surface + 1px top divider.
	chrome_add_graphic(w, {id = c.status_bg_id, fill = t.surface})
	out[n] = {info = {id = c.status_bg_id}, kind = .Rectangle, bounds = bar}
	n += 1
	chrome_add_graphic(w, {id = c.status_border_id, fill = t.border})
	out[n] = {info = {id = c.status_border_id}, kind = .Rectangle, bounds = {bar.x, bar.y, bar.width, 1}}
	n += 1

	pos_text := fmt.bprintf(w.position_buf[:], "Slide %d of %d", position, count)
	status_text := save_status(w)
	zoom_text := zoom_label(w)
	notes_label := command_label(w, .Toggle_Notes)
	px := c.small_px
	row_h := c.status_row_h
	btn_h := max(f32(22), min(row_h - 4, math.ceil(px) + 10))
	pad_x := f32(12)

	pos_w := math.ceil(chrome_measure_text(w, pos_text, px, true)) + 34
	zoom_w := status_zoom_width(w, zoom_text, px)
	notes_w := math.ceil(chrome_measure_text(w, notes_label, px)) + 20
	msg_w := len(status_text) > 0 ? math.ceil(chrome_measure_text(w, status_text, px, true)) + 34 : f32(48)

	pos_rect, msg_rect, zoom_rect, notes_rect: dagda.Rect
	if c.status_rows == 1 {
		// Use Dagda's layout_row for the single-row status bar.
		row_els: [5]dagda.Canvas_Element
		row_canvas := dagda.Canvas{size = {bar.width, bar.height}, elements = row_els[:]}
		avail_msg := max(f32(24), bar.width - 2 * pad_x - pos_w - 8 - zoom_w - 8 - notes_w - 16)
		actual_msg_w := min(msg_w, avail_msg)
		children := [5]dagda.Layout_Node{
			dagda.layout_element(0, width = dagda.layout_fixed(pos_w), height = dagda.layout_fixed(row_h - 2)),
			dagda.layout_element(1, width = dagda.layout_fixed(actual_msg_w), height = dagda.layout_fixed(row_h - 2)),
			dagda.layout_element(2, grow = 1, height = dagda.layout_fixed(1)),
			dagda.layout_element(3, width = dagda.layout_fixed(zoom_w), height = dagda.layout_fixed(btn_h)),
			dagda.layout_element(4, width = dagda.layout_fixed(notes_w), height = dagda.layout_fixed(btn_h)),
		}
		row := dagda.layout_row(
			children[:],
			width = dagda.layout_fixed(bar.width),
			height = dagda.layout_fixed(bar.height),
			gap = 4,
			padding = {top = 1, right = pad_x, bottom = 0, left = 0},
			align = .Center,
		)
		_ = dagda.layout_compute(&row_canvas, row, allocator = context.temp_allocator)
		offset :: proc(r: dagda.Rect, bx, by: f32) -> dagda.Rect { return {r.x + bx, r.y + by, r.width, r.height} }
		pos_rect = offset(row_els[0].bounds, bar.x, bar.y)
		msg_rect = offset(row_els[1].bounds, bar.x, bar.y)
		zoom_rect = offset(row_els[3].bounds, bar.x, bar.y)
		notes_rect = offset(row_els[4].bounds, bar.x, bar.y)
	} else {
		// Narrow/large-scale 2-row fallback: position + message on row 1, zoom + Notes on row 2.
		pos_rect = {bar.x + pad_x, bar.y + 1, min(pos_w, max(16, bar.width - 2 * pad_x)), row_h - 2}
		msg_x := pos_rect.x + pos_rect.width + 12
		msg_rect = {msg_x, bar.y + 1, max(0, bar.x + bar.width - pad_x - msg_x), row_h - 2}
		row2_y := bar.y + row_h + (row_h - btn_h) * 0.5
		notes_rect = {bar.x + max(pad_x, bar.width - pad_x - notes_w), row2_y, min(notes_w, bar.width - 2 * pad_x), btn_h}
		zoom_x := max(bar.x + pad_x, notes_rect.x - 8 - zoom_w)
		zoom_rect = {zoom_x, row2_y, min(zoom_w, max(16, notes_rect.x - 4 - zoom_x)), btn_h}
	}

	// Plain text, no boxes.
	plain_style := dagda.Label_Style{
		box       = .None,
		color     = t.text_muted,
		font_size = px,
		align     = .Left,
		valign    = .Middle,
	}
	out[n] = {
		info   = {id = w.status_id, role = ROLE_POSITION},
		kind   = .Label,
		text   = pos_text,
		bounds = pos_rect,
	}
	chrome_add_label_style(w, w.status_id, plain_style)
	n += 1

	out[n] = {
		info   = {id = w.save_status_id, role = ROLE_SAVE_STATUS},
		kind   = .Label,
		text   = status_text,
		bounds = msg_rect,
	}
	msg_style := plain_style
	if w.painter.mode != .Off {
		msg_style.color = t.accent
	}
	chrome_add_label_style(w, w.save_status_id, msg_style)
	n += 1

	zoom_avail := command_available(w, .Zoom_Fit)
	w.tooltips[len(TOOLBAR_COMMANDS) + len(Appearance) + 1] = {
		id      = w.zoom.status_id,
		text    = ZOOM_FIT_LABEL,
		command = w.zoom.zoom_fit_id,
	}
	out[n] = {
		info   = {id = w.zoom.status_id, role = ROLE_STATUS_ZOOM},
		kind   = zoom_avail ? .Button : .Label,
		text   = zoom_text,
		bounds = zoom_rect,
	}
	if zoom_avail {
		chrome_add_button_style(w, w.zoom.status_id, chrome_ghost_button_style(w, false, px))
		chrome_add_a11y(w, {id = w.zoom.status_id, role = .Button, name = "Zoom level, fit slide"})
	} else {
		chrome_add_label_style(w, w.zoom.status_id, chrome_disabled_label_style(w, px))
	}
	n += 1

	w.notes_toggle[0] = {id = w.status_notes_id, state = w.notes_shown ? dagda.Toggle_State.On : dagda.Toggle_State.Off}
	notes_avail := command_available(w, .Toggle_Notes)
	out[n] = {
		info   = {id = w.status_notes_id, role = ROLE_STATUS_NOTES},
		kind   = notes_avail ? .Button : .Label,
		text   = notes_label,
		bounds = notes_rect,
	}
	if notes_avail {
		chrome_add_button_style(w, w.status_notes_id, chrome_ghost_button_style(w, w.notes_shown, px))
	} else {
		chrome_add_label_style(w, w.status_notes_id, chrome_disabled_label_style(w, px))
	}
	n += 1

	when TEST_ADD_SLIDE {
		out[n] = {
			info   = {id = w.debug_status_id, role = "deck.status"},
			kind   = .Label,
			text   = fmt.bprintf(w.debug_status_buf[:], "revision %d, undo depth %d", u64(w.doc.revision), deck.history_len(w.doc)),
			bounds = {x = -1024, y = bar.y, width = 256, height = 32},
		}
		n += 1
	}
	return n
}

status_keep_focus :: proc(user_data: rawptr, hit: sdlhost.Hover_Event) -> bool {
	w := (^Window)(user_data)
	if w.presenting {
		return false
	}
	if hit.has_target {
		if _, view_id, is_border := border_owner(w, hit.target_id); is_border {
			return w.format.selection.active && w.format.selection.id == view_id
		}
		for id in w.appearance.ids[:7] { if hit.target_id == id { return true } }
		if fp := toolbar_cmd_index(.Format_Painter); fp >= 0 && hit.target_id == w.toolbar_ids[fp] { return true }
		for id in w.toolbar_ids[TOOLBAR_PRESENT:] { if hit.target_id == id { return true } }
		if hit.target_id == w.chrome.toolbar_bg_id || hit.target_id == w.chrome.toolbar_border_id {
			return true
		}
		for id in w.chrome.toolbar_div_ids {
			if hit.target_id == id { return true }
		}
		if find_keep_focus_target(w, hit.target_id) {
			return true
		}
		if ribbon_keeps_text_focus(w, hit.target_id) {
			return true
		}
		return hit.target_id == w.status_id || hit.target_id == w.save_status_id ||
		       hit.target_id == w.zoom.status_id ||
		       hit.target_id == w.zoom.vtrack_id || hit.target_id == w.zoom.vthumb_id ||
		       hit.target_id == w.zoom.htrack_id || hit.target_id == w.zoom.hthumb_id ||
		       hit.target_id == w.chrome.status_bg_id || hit.target_id == w.chrome.status_border_id
	}
	bar := w.chrome.status_rect
	return hit.point.x >= bar.x && hit.point.x < bar.x + bar.width &&
	       hit.point.y >= bar.y && hit.point.y < bar.y + bar.height
}
