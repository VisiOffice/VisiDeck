package main

import "core:math"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

BOX_HANDLES :: [?]sdlhost.Edge_Region{.NW, .N, .NE, .E, .SE, .S, .SW, .W}
Box_Edges :: bit_set[sdlhost.Edge_Region]
BOX_SELECT_MODS :: sdlhost.Key_Mods{.Shift, .Ctrl, .GUI}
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
	ending_edit: dagda.Object_Id,
	multi: Object_Selection,
	entered: dagda.Object_Id, // the group a double-click entered (#85)
	extra_ids: [(deck.MAX_LAYERS - 1) * BOX_DECORATIONS + 1]dagda.Object_Id,

	decorations: [BOX_DECORATIONS+1]sdlhost.Decoration_Color,
}

// The host reconciles its text session against the editable targets on rebuild.
select_frame :: proc(w: ^Window, id: dagda.Object_Id, leave_text := false) {
	w.box.multi.count, w.box.multi.moving = 0, false
	w.box.selected = id
	if id != 0 {
		w.keyboard.canvas_active = true
	}
	selection := w.format.selection
	if selection.active {
		field, ok := field_snapshot(w, selection.id)
		if leave_text || !ok || field.object.id != id { w.box.ending_edit = selection.id }
	}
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

// size is the slide's (deck.slide_size_of): the box keeps a part on it.
box_offset :: proc(rect: deck.Box_Rect, edge: sdlhost.Edge_Region, dx, dy: i64, size: [2]i32) -> deck.Box_Rect {
	r := rect
	r.x, r.width = box_axis(r.x, r.width, dx, i64(size.x),
		edge in Box_Edges{.Border, .NW, .W, .SW}, edge in Box_Edges{.Border, .NE, .E, .SE})
	r.y, r.height = box_axis(r.y, r.height, dy, i64(size.y),
		edge in Box_Edges{.Border, .NW, .N, .NE}, edge in Box_Edges{.Border, .SW, .S, .SE})
	return r
}

// Hold the opposite corner fixed. Side handles expand around the center
// on the perpendicular axis, just as a uniformly scaled photo does.
picture_drag_rect :: proc(original, requested: deck.Box_Rect, edge: sdlhost.Edge_Region, size: [2]i32) -> deck.Box_Rect {
	if edge == .Border { return requested }
	r := deck.picture_size(original, requested, i32(BOX_MIN_EMU))
	dw := i64(original.width)-i64(r.width)
	dh := i64(original.height)-i64(r.height)
	x, y := i64(original.x), i64(original.y)
	if (edge in Box_Edges{.W, .NW, .SW}) { x += dw }
	if (edge in Box_Edges{.N, .S}) { x += dw/2 }
	if (edge in Box_Edges{.N, .NE, .NW}) { y += dh }
	if (edge in Box_Edges{.W, .E}) { y += dh/2 }
	r.x = i32(clamp(x, 1-i64(r.width), i64(size.x)-1))
	r.y = i32(clamp(y, 1-i64(r.height), i64(size.y)-1))
	return r
}

box_snapshot :: proc(w: ^Window, id: dagda.Object_Id) -> (deck.Field_Snapshot, bool) {
	if id == 0 { return {}, false }
	if s, sh, _ := deck.find_shape(w.doc, id); sh != nil {
		roles := deck.SHAPE_ROLES
		return {slide=s.id, object={id=sh.id, role=roles[sh.kind]}, revision=sh.revision, rect=sh.rect}, true
	}
	if g, ok := group_snapshot(w, id); ok { return g, true }
	return field_snapshot(w, id)
}

editor_handle_size :: proc(w: ^Window) -> f32 {
	z := zoom_canvas_scale(w)
	return clamp(f32(BOX_HANDLE_SIZE) / z, 2.5, 24.0)
}

editor_edge_band :: proc(w: ^Window) -> f32 {
	z := zoom_canvas_scale(w)
	return clamp(f32(3) / z, 1.5, 12.0)
}

box_sync :: proc(w: ^Window, title, body: deck.Field_Snapshot, headline: dagda.Object_Id) {
	b := &w.box
	if w.painter.mode == .Off {
		band, hsize := editor_edge_band(w), editor_handle_size(w)
		w.shapes.zones[0] = {id=headline, band=band, handle_size=hsize}
		w.shapes.zones[1] = {id=body.object.id, band=band, handle_size=hsize}
	}
	ids := selected_objects(w)
	n := 0
	for id in ids {
		field, ok := box_snapshot(w, id)
		if ok && field.slide == w.selected {
			b.multi.ids[n] = id
			n += 1
		}
	}
	if n != len(ids) { b.drag = {}; b.multi.moving = false }
	b.multi.count = n
	b.selected = n > 0 ? b.multi.ids[0] : 0
	if b.multi.moving {
		for target in b.multi.targets[: b.multi.move_count] {
			field, ok := box_snapshot(w, target.id)
			if !ok || target.base_revision != field.revision {
				b.multi.moving = false
				b.drag = {}
				break
			}
		}
	} else if b.drag.target.id != 0 {
		field, _ := box_snapshot(w, b.selected)
		if b.selected != b.drag.target.id || field.revision != b.drag.target.base_revision {
			b.drag = {}
			b.multi.moving = false
		}
	}
	crop_sync(w)
}

box_bounds :: proc(w: ^Window, field: deck.Field_Snapshot) -> dagda.Rect {
	r := preview_rect(w, field.object.id, field.rect)
	// A turned object is framed by the upright box around it; its handles
	// resize the object's own box.
	t, _ := deck.object_transform(w.doc, field.object.id)
	if _, sh, _ := deck.find_shape(w.doc, field.object.id); sh != nil && sh.kind == .Picture {
		sw, sh_h := deck.slide_dimensions(w.doc)
		r = deck.visible_picture_rect(r, sw, sh_h)
	}
	if t.rotation != 0 { r = deck.transformed_bounds(t, r) }
	return deck.slide_bounds(r, editor_slide_bounds(w), deck.slide_size_of(w.doc))
}

box_decorations :: proc(w: ^Window, r: dagda.Rect, out: []dagda.Canvas_Element, index := 0, locked := false) -> int {
	ids: [BOX_DECORATIONS]dagda.Object_Id
	if index == 0 { for color, i in w.box.decorations[: BOX_DECORATIONS] { ids[i] = color.id } }
	else { copy(ids[:], w.box.extra_ids[(index - 1) * BOX_DECORATIONS: index * BOX_DECORATIONS]) }
	if locked { return lock_decorations(w, r, ids[:], out) }
	sx, sy := chrome_device_scale(w)
	z := zoom_canvas_scale(w)
	hsize := editor_handle_size(w)
	chrome_add_graphic(w, {
		id = ids[0],
		stroke       = w.chrome.tokens.accent,
		stroke_width = chrome_snap_stroke_width(2, (sx + sy) * 0.5 * z) / z,
	})
	// Whole device pixels keep the 2 px frame crisp: Dagda anti-aliases
	// stroked rectangles, so a frame on fractional pixels would blur.
	out[0] = {info = {id = ids[0], role = "box.frame"}, kind = .Frame, bounds = chrome_snap_rect_device(r, sx * z, sy * z)}
	for edge, i in BOX_HANDLES {
		out[i + 1] = {info = {id = ids[i + 1], role = "box.handle"}, kind = .Handle,
		            bounds = sdlhost.edge_handle_bounds(r, hsize, edge)}
	}
	return BOX_DECORATIONS
}

box_pointer_shape :: proc(data: rawptr, event: sdlhost.Hover_Event) -> sdlhost.Pointer_Shape {
	w := (^Window)(data)
	if w.presenting {
		return present_pointer_shape(data, event)
	}
	ev := event
	if ev.has_target {
		if shape := shape_text_hit(w, ev.target_id); shape != 0 { ev.target_id, ev.region = shape, .Interior }
	}
	if shape, ok := crop_pointer_shape(w, ev.point); ok { return shape }
	if adjust_hit(w, ev.point) { return .Hand }
	if shape, ok := guide_pointer_shape(w, ev.target_id); ok { return shape }
	if ev.has_target {
		if ev.target_id == w.chrome.rail_divider_id { return .Resize_EW }
		if ev.target_id == w.chrome.notes_divider_id { return .Resize_NS }
		if ev.target_id == w.selection_pane.divider_id { return .Resize_EW }
		if w.painter.mode != .Off {
			return painter_on_slide_canvas(w, ev) ? PAINTER_CURSOR : .Auto
		}
		if doc_id, _, is_border := border_owner(w, ev.target_id); is_border {
			if shape, locked := lock_pointer_shape(w, doc_id); locked { return shape }
			if w.box.multi.count > 1 && object_selected(w, doc_id) { return .Move }
			switch border_region(w, doc_id, ev.point) {
			case .Interior: return .Auto
			case .Border: return .Move
			case .N, .S: return .Resize_NS
			case .E, .W: return .Resize_EW
			case .NW, .SE: return .Resize_NW_SE
			case .NE, .SW: return .Resize_NE_SW
			}
		}
		if w.box.multi.count > 1 && ev.region != .Interior {
			if f, ok := box_snapshot(w, ev.target_id); ok && object_selected(w, f.object.id) { return .Move }
		}
	}
	if w.painter.mode != .Off { return .Auto }
	if ev.has_target {
		if shape, locked := lock_pointer_shape(w, ev.target_id); locked && ev.region != .Interior { return shape }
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

// Claim Shift+click and Ctrl/Cmd+click inside editable slide text objects so
// they toggle object selection instead of placing the caret. Shift+click alone
// inside the field currently being edited keeps extending its text selection,
// and speaker notes are never canvas objects.
box_claim_modified_press :: proc(data: rawptr, hit: sdlhost.Hover_Event, mods: sdlhost.Key_Mods) -> bool {
	w := (^Window)(data)
	if w.presenting || w.sorter.active || dialog_open(w) || w.choosing != .None || w.placement.active {
		return false
	}
	if mods & BOX_SELECT_MODS == {} {
		return false
	}
	field, ok := field_snapshot(w, hit.target_id)
	if !ok || field.slide != w.selected || field.object.role == deck.ROLE_NOTES {
		return false
	}
	if mods == {.Shift} && w.format.selection.active && w.format.selection.id == hit.target_id {
		return false
	}
	return true
}

box_pointer :: proc(w: ^Window, ev: sdlhost.Pointer_Event) -> bool {
	b := &w.box
	m := &b.multi
	if m.marquee {
		m.end = ev.point
		switch ev.phase {
		case .Release: m.marquee = false; select_objects(w, marquee_bounds(m))
		case .Cancel: m.marquee = false
		case .Move, .Press:
		}
		return true
	}
	switch ev.phase {
	case .Press:
		if ev.target_id == w.slide_id {
			w.box.entered = 0
			select_frame(w, 0, true)
			w.keyboard.canvas_active = true
			m.marquee, m.start, m.end = true, ev.point, ev.point
			return true
		}
		target_id := ev.target_id
		edge := ev.region
		is_border := false
		if doc_id, _, ok := border_owner(w, target_id); ok {
			target_id = doc_id
			edge = border_region(w, doc_id, ev.point)
			is_border = true
		}
		toggle_mod := ev.modifiers & BOX_SELECT_MODS != {}
		if _, sh, _ := deck.find_shape(w.doc, target_id); sh != nil && edge == .Interior { edge = .Border }
		// An object in a group selects the group, or in an entered group the
		// child holding it; the press moves what it selects.
		if picked := click_target(w, target_id); picked != target_id {
			target_id, is_border, edge = picked, true, .Border
		} else if window_is_group(w, target_id) && edge == .Interior {
			edge = .Border
		}
		if edge == .Interior {
			if is_title(w, target_id) {
				w.keyboard.canvas_active = false
				clear_selection := b.selected != 0
				if clear_selection {
					b.selected = 0
					m.count = 0
				}
				return clear_selection
			}
			if toggle_mod {
				if field, ok := box_snapshot(w, target_id); ok && field.slide == w.selected && field.object.role != deck.ROLE_NOTES {
					toggle_object_selection(w, field.object.id)
					return true
				}
			}
			return false
		}
		field, ok := box_snapshot(w, target_id)
		if !ok || field.slide != w.selected {
			return false
		}
		if toggle_mod && edge == .Border {
			toggle_object_selection(w, field.object.id, ev.region == .Border || is_border)
			return true
		}
		if m.count > 1 {
			for id in selected_objects(w) {
				if field.object.id == id {
					// A locked member stays put; the unlocked ones still move.
					if !group_begin_move(w) { return true }
					b.drag = {target = deck.target_of(field), edge = .Border, press = ev.point, original = field.rect, preview = field.rect}
					return true
				}
			}
		}
		select_frame(w, field.object.id)
		if object_locked(w, field.object.id) { return true }
		b.drag = {target = deck.target_of(field), edge = edge, press = ev.point,
		          original = field.rect, preview = field.rect}
		return true
	case .Move, .Release:
		if b.drag.target.id == 0 {
			return false
		}
		if m.moving {
			group_pointer_move(w, ev.point, ev.modifiers)
			if ev.phase == .Release { group_finish_move(w); b.drag = {}; snap_end(w) }
			return true
		}
		d := &b.drag
		sheet := editor_slide_bounds(w)
		dx, dy := sheet_to_emu(w.doc, sheet, f64(ev.point.x) - f64(d.press.x), f64(ev.point.y) - f64(d.press.y))
		d.preview = snap_box_drag(w, d, dx, dy, ev.modifiers)
		if _, sh, _ := deck.find_shape(w.doc, d.target.id); sh != nil && sh.kind == .Picture {
			d.preview = picture_drag_rect(d.original, d.preview, d.edge, deck.slide_size_of(w.doc))
		}
		snap_settle(w, d.preview, snap_sides(d.edge))
		if ev.phase == .Release {
			if ev.point != d.press && !stack_drop(w, d^) {
				deck.set_box_rect(w.doc, d.target, d.preview, PERSON)
			}
			b.drag = {}
			snap_end(w)
		}
		return true
	case .Cancel:
		if b.drag.target.id == 0 {
			return false
		}
		b.drag = {}
		m.moving = false
		snap_end(w)
		return true
	}
	return false
}

// A press inside an editable field is handled by Dagda before window_pointer.
editor_text_selection :: proc(data: rawptr, selection: sdlhost.Text_Selection) -> bool {
	w := (^Window)(data)
	if selection_pane_rename_selected(w, selection) { return true }
	prior := w.format.selection
	w.format.selection = selection
	shape_text_selection(w, selection)
	moved := prior.id!=selection.id || prior.active!=selection.active || prior.anchor!=selection.anchor || prior.caret!=selection.caret
	if moved { w.format.typing=nil; w.appearance.pending_family=nil }
	if !selection.active { w.box.ending_edit = 0; w.painter.clear_ending_next = false; return moved }
	if w.painter.pending_apply {
		w.painter.pending_apply = false
		if painter_apply_text_selection(w, PERSON) { return true }
	}
	w.thumbs.navigating = false
	w.keyboard.canvas_active = false
	if w.box.selected == 0 { return moved }
	field, ok := field_snapshot(w, selection.id)
	if ok && (field.object.id != w.box.selected || w.box.multi.count > 1) {
		w.box.selected, w.box.multi.count, w.box.multi.moving = 0, 0, false
		w.box.drag = {}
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
		if w.symbol.open {
			return symbol_key(w, key, mods, origin)
		}
		if w.size_dialog.open && w.file.prompt == .None { return size_dialog_key(w, key, mods) }
		if w.slide_size_dialog.open && w.file.prompt == .None { return slide_size_dialog_key(w, key, mods) }
		if w.alt_text.open && w.file.prompt == .None { return alt_text_key(w, key, mods) }
		if w.links.dialog.open && w.file.prompt == .None { return link_key(w, key, mods) }
		if key != .Escape || mods != {} || w.choosing != .None { return false }
		switch w.file.prompt {
		case .Guard:    return file_guard_choice(w, .Cancel)
		case .Recovery: return recovery_action(w, file_id(w, FILE_ID_PROMPT_CANCEL))
		case .None:
			if w.png_export.open { return png_export_key(w, key, mods) }
			if w.format_bg.open { return format_background_key(w, key, mods) }
			if w.hf.open { return header_footer_key(w, key, mods) }
			if w.stack.open { return stack_dialog_key(w, key, mods) }
			if w.comments.open { return comments_key(w, key, mods) }
			return help_key(w, key, mods)
		}
	}
	if w.presenting {
		if key == .Enter && mods == {} {
			return present_commit_number(w)
		}
		return present_key(data, key, mods, repeat)
	}
	if w.layers.open && w.file.prompt == .None { return layers_key(w, key, mods) }
	if w.crop.active && origin == .Local && crop_key(w, key, mods, repeat) { return true }
	if w.appearance.panel != nil && key == .Escape { w.appearance.panel = nil; return true }
	if w.chrome.layout_menu_open && key == .Escape { w.chrome.layout_menu_open = false; return true }
	if ribbon_popover_open(w) && key == .Escape { ribbon_close_popover(w); return true }
	if w.placement.active && key == .Escape { w.placement.active, w.placement.down = false, false; return true }
	if w.find.open && key == .Escape && mods == {} && !selection_pane_has_focus(w) { return find_close(w) }
	if w.painter.mode != .Off && key == .Escape && mods == {} { painter_cancel(w); return true }
	if w.file.prompt == .None && !w.sorter.active && chrome_split_key(w, key, mods) { return true }
	if w.master_view.active { return w.file.prompt == .None && master_view_key(w, key, mods) }
	if w.sorter.active { return mods == {} && w.file.prompt == .None && sorter_key(w, key) }
	if w.file.prompt == .None && selection_pane_key(w, key, mods) { return true }
	if w.thumbs.navigating && mods == {} && w.file.prompt == .None && thumbnail_key(w, key) { return true }
	if key == .Escape && mods == {} && w.format.selection.active && origin == .Local {
		if repeat || sdlhost.current_composition().active {
			return false
		}
		field, ok := field_snapshot(w, w.format.selection.id)
		if !ok || field.slide != w.selected {
			return false
		}
		w.box.multi.count, w.box.multi.moving = 0, false
		w.box.drag = {}
		w.box.ending_edit = 0
		w.thumbs.navigating = false
		w.keyboard.canvas_active = true
		w.box.selected = field.object.role == deck.ROLE_NOTES ? 0 : field.object.id
		if field.object.id == w.shape_text.editing { w.shape_text.editing, w.shape_text.pending = 0, false }
		if !sdlhost.blur_text_focus() {
			// Headless tests have no SDL host to invoke editor_text_selection.
			w.format.selection = {}
			w.format.typing = nil
			w.appearance.pending_family = nil
		}
		return true
	}
	// Enter on a selected rectangle or ellipse starts editing its text.
	if key == .Enter && mods == {} && !repeat && origin == .Local && w.box.selected != 0 && w.box.multi.count <= 1 &&
	   !w.format.selection.active && w.file.prompt == .None {
		if _, sh, _ := deck.find_shape(w.doc, w.box.selected); sh != nil && deck.shape_takes_text(sh.kind) {
			return edit_text_object(w, sh.id)
		}
	}
	if key == .Escape && mods == {} && !repeat && w.box.selected != 0 && origin == .Local && group_escape(w) { return true }
	if key == .Escape && mods == {} && !repeat && (w.box.selected != 0 || w.keyboard.canvas_active) && origin == .Local {
		w.box.entered = 0
		select_frame(w, 0)
		w.keyboard.canvas_active = false
		return true
	}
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
	if origin == .Local && len(selected_objects(w)) > 1 {
		if !group_begin_move(w) { return false }
		group_delta(w, dx, dy)
		return group_finish_move(w)
	}
	if object_locked(w, field.object.id) { return false }
	return deck.set_box_rect(w.doc, deck.target_of(field), box_offset(field.rect, .Border, dx, dy, deck.slide_size_of(w.doc)), action_actor(origin)).changed
}
