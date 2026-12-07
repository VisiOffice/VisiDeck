package main

import "core:math"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

BOX_HANDLES :: [?]sdlhost.Edge_Region{.NW, .N, .NE, .E, .SE, .S, .SW, .W}
Box_Edges :: bit_set[sdlhost.Edge_Region]
BOX_DECORATIONS :: 1 + len(BOX_HANDLES)
BOX_HANDLE_SIZE :: 6
// Three handles fit along the shortest edge (about 18 logical editor pixels).
BOX_MIN_EMU :: (3 * BOX_HANDLE_SIZE * deck.SLIDE_WIDTH_EMU + 592 - 1) / 592
BOX_NUDGE_EMU :: 9_525 // one 96-dpi pixel

Box_Drag :: struct {
	target: dagda.Action_Target,
	edge: sdlhost.Edge_Region,
	press: dagda.Point,
	original, preview: deck.Box_Rect,
}

Box_Edit :: struct {
	selected: dagda.Object_Id, // document field, including for the canvas headline
	drag: Box_Drag,

	decorations: [BOX_DECORATIONS+1]sdlhost.Decoration_Color,
}

// The fixed end of a resize stays fixed. Bounds use i64 because both ends
// of a valid, partially visible i32 rectangle need not themselves fit i32.
box_axis :: proc(position, size: i32, delta, limit: i64, low, high: bool) -> (i32, i32) {
	start, length := i64(position), i64(size)
	end := start + length
	if low && high {
		start = clamp(start + delta, 1 - length, limit - 1)
	} else if low {
		start = clamp(start + delta, end - i64(max(i32)), min(limit - 1, end - BOX_MIN_EMU))
		length = end - start
	} else if high {
		length = clamp(length + delta, max(BOX_MIN_EMU, 1 - start), i64(max(i32)))
	}
	return i32(start), i32(length)
}

box_offset :: proc(rect: deck.Box_Rect, edge: sdlhost.Edge_Region, dx, dy: i64) -> deck.Box_Rect {
	r := rect
	r.x, r.width = box_axis(r.x, r.width, dx, deck.SLIDE_WIDTH_EMU,
		edge in Box_Edges{.Border, .NW, .W, .SW}, edge in Box_Edges{.Border, .NE, .E, .SE})
	r.y, r.height = box_axis(r.y, r.height, dy, deck.SLIDE_HEIGHT_EMU,
		edge in Box_Edges{.Border, .NW, .N, .NE}, edge in Box_Edges{.Border, .SW, .S, .SE})
	return r
}

// Hold the opposite corner fixed. Side handles expand around the center
// on the perpendicular axis, just as a uniformly scaled photo does.
picture_drag_rect :: proc(original, requested: deck.Box_Rect, edge: sdlhost.Edge_Region) -> deck.Box_Rect {
	if edge == .Border { return requested }
	r := deck.picture_size(original, requested, i32(BOX_MIN_EMU))
	dw := i64(original.width)-i64(r.width)
	dh := i64(original.height)-i64(r.height)
	x, y := i64(original.x), i64(original.y)
	if (edge in Box_Edges{.W, .NW, .SW}) { x += dw }
	if (edge in Box_Edges{.N, .S}) { x += dw/2 }
	if (edge in Box_Edges{.N, .NE, .NW}) { y += dh }
	if (edge in Box_Edges{.W, .E}) { y += dh/2 }
	r.x = i32(clamp(x, 1-i64(r.width), deck.SLIDE_WIDTH_EMU-1))
	r.y = i32(clamp(y, 1-i64(r.height), deck.SLIDE_HEIGHT_EMU-1))
	return r
}

box_snapshot :: proc(w: ^Window, id: dagda.Object_Id) -> (deck.Field_Snapshot, bool) {
	if id == 0 { return {}, false }
	if s, sh, _ := deck.find_shape(w.doc, id); sh != nil {
		roles := deck.SHAPE_ROLES
		return {slide=s.id, object={id=sh.id, role=roles[sh.kind]}, revision=sh.revision, rect=sh.rect}, true
	}
	return field_snapshot(w, id)
}

box_sync :: proc(w: ^Window, title, body: deck.Field_Snapshot, headline: dagda.Object_Id) {
	b := &w.box
	w.shapes.zones[0] = {id=headline, band=3, handle_size=BOX_HANDLE_SIZE}
	w.shapes.zones[1] = {id=body.object.id, band=3, handle_size=BOX_HANDLE_SIZE}
	field, ok := box_snapshot(w, b.selected)
	if !ok || field.slide != w.selected {
		b.selected = 0
	}
	if b.drag.target.id != 0 {
		if b.selected != b.drag.target.id || field.revision != b.drag.target.base_revision {
			b.drag = {}
		}
	}
}

box_bounds :: proc(w: ^Window, field: deck.Field_Snapshot) -> dagda.Rect {
	r := w.box.drag.target.id == field.object.id ? w.box.drag.preview : field.rect
	if _, sh, _ := deck.find_shape(w.doc, field.object.id); sh != nil && sh.kind == .Picture {
		r = deck.visible_picture_rect(r)
	}
	return deck.slide_bounds(r, editor_slide_bounds(w))
}

box_decorations :: proc(w: ^Window, r: dagda.Rect, out: []dagda.Canvas_Element) -> int {
	colors := &w.box.decorations
	out[0] = {info = {id = colors[0].id, role = "box.frame"}, kind = .Frame, bounds = r}
	for edge, i in BOX_HANDLES {
		out[i+1] = {info = {id = colors[i+1].id, role = "box.handle"}, kind = .Handle,
		            bounds = sdlhost.edge_handle_bounds(r, BOX_HANDLE_SIZE, edge)}
	}
	return BOX_DECORATIONS
}

box_pointer_shape :: proc(data: rawptr, ev: sdlhost.Hover_Event) -> sdlhost.Pointer_Shape {
	w := (^Window)(data)
	if w.presenting {
		return present_pointer_shape(data, ev)
	}
	if ev.has_target {
		if ev.target_id == w.chrome.rail_divider_id { return .Resize_EW }
		if ev.target_id == w.chrome.notes_divider_id { return .Resize_NS }
		if view_id, is_mask := chrome_placeholder_for_mask(w, ev.target_id); is_mask {
			if field, ok := box_snapshot(w, view_id); ok {
				switch chrome_edge_region_for_point(box_bounds(w, field), ev.point) {
				case .Border: return .Move
				case .N, .S: return .Resize_NS
				case .E, .W: return .Resize_EW
				case .NW, .SE: return .Resize_NW_SE
				case .NE, .SW: return .Resize_NE_SW
				case .Interior: return .Text
				}
			}
		}
	}
	switch ev.region {
	case .Interior:
		if _, sh, _ := deck.find_shape(w.doc, ev.target_id); sh != nil { return .Move }
		return .Auto
	case .Border: return .Move
	case .N, .S: return .Resize_NS
	case .E, .W: return .Resize_EW
	case .NW, .SE: return .Resize_NW_SE
	case .NE, .SW: return .Resize_NE_SW
	}
	return .Auto
}

box_pointer :: proc(w: ^Window, ev: sdlhost.Pointer_Event) -> bool {
	b := &w.box
	switch ev.phase {
	case .Press:
		target_id := ev.target_id
		edge := ev.region
		if view_id, is_mask := chrome_placeholder_for_mask(w, target_id); is_mask {
			target_id = view_id
			if field, ok := box_snapshot(w, view_id); ok {
				edge = chrome_edge_region_for_point(box_bounds(w, field), ev.point)
			} else {
				edge = .Border
			}
		}
		if _, sh, _ := deck.find_shape(w.doc, target_id); sh != nil && edge == .Interior { edge = .Border }
		if edge == .Interior {
			clear_selection := b.selected != 0 && (target_id == w.slide_id || is_title(w, target_id))
			if clear_selection {
				b.selected = 0
			}
			return clear_selection
		}
		field, ok := box_snapshot(w, target_id)
		if !ok || field.slide != w.selected {
			return false
		}
		b.selected = field.object.id
		b.drag = {target = deck.target_of(field), edge = edge, press = ev.point,
		          original = field.rect, preview = field.rect}
		return true
	case .Move, .Release:
		if b.drag.target.id == 0 {
			return false
		}
		d := &b.drag
		sheet := editor_slide_bounds(w)
		dx := i64(math.round((f64(ev.point.x) - f64(d.press.x)) * deck.SLIDE_WIDTH_EMU / f64(sheet.width)))
		dy := i64(math.round((f64(ev.point.y) - f64(d.press.y)) * deck.SLIDE_HEIGHT_EMU / f64(sheet.height)))
		d.preview = box_offset(d.original, d.edge, dx, dy)
		if _, sh, _ := deck.find_shape(w.doc, d.target.id); sh != nil && sh.kind == .Picture {
			d.preview = picture_drag_rect(d.original, d.preview, d.edge)
		}
		if ev.phase == .Release {
			if ev.point != d.press {
				deck.set_box_rect(w.doc, d.target, d.preview, PERSON)
			}
			b.drag = {}
		}
		return true
	case .Cancel:
		if b.drag.target.id == 0 {
			return false
		}
		b.drag = {}
		return true
	}
	return false
}

// A press inside an editable field is handled by Dagda before window_pointer.
editor_text_selection :: proc(data: rawptr, selection: sdlhost.Text_Selection) -> bool {
	w := (^Window)(data)
	prior := w.format.selection
	w.format.selection = selection
	moved := prior.id!=selection.id || prior.active!=selection.active || prior.anchor!=selection.anchor || prior.caret!=selection.caret
	if moved { w.format.typing=nil; w.appearance.pending_family=nil }
	if !selection.active { return moved }
	w.thumbs.navigating = false
	if w.box.selected == 0 { return moved }
	field, ok := field_snapshot(w, selection.id)
	if ok && field.object.id != w.box.selected {
		w.box.selected, w.box.drag = 0, {}
		return true
	}
	return moved
}

box_key :: proc(data: rawptr, key: sdlhost.Key, mods: sdlhost.Key_Mods, repeat: bool) -> bool {
	return navigation_key(data,key,mods,repeat,.Local)
}

navigation_key :: proc(data: rawptr, key: sdlhost.Key, mods: sdlhost.Key_Mods, repeat: bool, origin: sdlhost.Action_Origin) -> bool {
	w := (^Window)(data)
	if dialog_open(w) {
		if key != .Escape || mods != {} || w.choosing != .None { return false }
		switch w.file.prompt {
		case .Guard:    return file_guard_choice(w, .Cancel)
		case .Recovery: return recovery_action(w, file_id(w, FILE_ID_PROMPT_CANCEL))
		case .None:     return help_key(w, key, mods)
		}
	}
	if w.presenting {
		return present_key(data, key, mods, repeat)
	}
	if w.appearance.panel != nil && key == .Escape { w.appearance.panel = nil; return true }
	if w.chrome.layout_menu_open && key == .Escape { w.chrome.layout_menu_open = false; return true }
	if w.placement.active && key == .Escape { w.placement.active, w.placement.down = false, false; return true }
	if w.file.prompt == .None && !w.sorter.active && chrome_split_key(w, key, mods) { return true }
	if w.sorter.active { return mods == {} && w.file.prompt == .None && sorter_key(w, key) }
	if w.thumbs.navigating && mods == {} && w.file.prompt == .None && thumbnail_key(w, key) { return true }
	if w.box.selected == 0 || w.box.drag.target.id != 0 || w.file.prompt != .None ||
	   (mods != {} && mods != {.Shift}) {
		return false
	}
	step := i64(.Shift in mods ? 10 * BOX_NUDGE_EMU : BOX_NUDGE_EMU)
	dx, dy: i64
	matched := false
	for bind in BOX_KEY_BINDINGS {
		if bind.key != key {
			continue
		}
		if mods != {} && (!bind.allow_shift || mods != {.Shift}) {
			return false
		}
		switch bind.action {
		case .Nudge_Left:  dx = -step; matched = true
		case .Nudge_Right: dx = step; matched = true
		case .Nudge_Up:    dy = -step; matched = true
		case .Nudge_Down:  dy = step; matched = true
		case .Delete:      return command_run(w, .Shape_Delete, origin)
		}
		break
	}
	if !matched {
		return false
	}
	field, ok := box_snapshot(w, w.box.selected)
	if !ok || field.slide != w.selected {
		return false
	}
	return deck.set_box_rect(w.doc, deck.target_of(field), box_offset(field.rect, .Border, dx, dy), action_actor(origin)).changed
}
