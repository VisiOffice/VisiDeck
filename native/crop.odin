package main

import "core:math"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Picture crop (#82). Arrange > Crop and Fit > Crop (also on the Picture Format tab and a
// picture's context menu) puts the selected picture in crop mode: the
// whole image shows, dimmed outside the frame, and the frame has crop
// handles. Dragging a handle moves that edge of the frame over the image;
// dragging inside moves the image within the frame. Enter, Crop again or a
// click away from the picture keeps the crop as one undo step; Escape
// leaves it as it was. The image itself is never changed (deck/picture_crop.odin).

CROP_ID_FRAME :: 0
CROP_ID_HANDLES :: 1 // eight, in BOX_HANDLES order
CROP_ID_SHADES :: CROP_ID_HANDLES + len(BOX_HANDLES) // four
CROP_VIEW_ID_COUNT :: CROP_ID_SHADES + 4

ROLE_CROP_FRAME :: "crop.frame"
ROLE_CROP_HANDLE :: "crop.handle"
ROLE_CROP_SHADE :: "crop.shade"

// Crop to Aspect Ratio's choices, as width and height.
CROP_ASPECTS :: [?][2]i32{{1, 1}, {4, 3}, {3, 2}, {16, 9}, {3, 4}, {2, 3}, {9, 16}}

Crop_Mode :: struct {
	view_ids: [CROP_VIEW_ID_COUNT]dagda.Object_Id,
	active:   bool,
	target:   dagda.Action_Target,
	slide:    deck.Slide_Id,
	// The frame and where the whole image lies, as being edited.
	frame, image: deck.Box_Rect,
	dragging: bool,
	edge:     sdlhost.Edge_Region, // .Border moves the image
	press:    dagda.Point,
	frame0, image0: deck.Box_Rect,
}

crop_id :: proc(w: ^Window, slot: int) -> dagda.Object_Id {
	return w.crop.view_ids[slot]
}

// crop_picture is the one selected picture crop mode can start on.
crop_picture :: proc(w: ^Window) -> (s: ^deck.Slide, sh: ^deck.Shape) {
	if w.file.prompt != .None || w.presenting || w.sorter.active || w.master_view.active || w.choosing != .None { return }
	ids := selected_objects(w)
	if len(ids) != 1 { return }
	s, sh, _ = deck.find_shape(w.doc, ids[0])
	if sh == nil || sh.kind != .Picture || s.id != w.selected || sh.locked { return nil, nil }
	return
}

crop_active :: proc(w: ^Window) -> bool {
	return w.crop.active
}

crop_begin :: proc(w: ^Window) -> bool {
	s, sh := crop_picture(w)
	if sh == nil { return false }
	image, ok := deck.picture_image_rect(sh.rect, sh.crop)
	if !ok { return false }
	c := &w.crop
	c.active, c.dragging = true, false
	c.target = {sh.id, sh.revision}
	c.slide = s.id
	c.frame, c.image = sh.rect, image
	return true
}

crop_cancel :: proc(w: ^Window) -> bool {
	if !w.crop.active { return false }
	w.crop.active, w.crop.dragging = false, false
	return true
}

// crop_commit keeps the crop being edited as one undo step and leaves crop
// mode.
crop_commit :: proc(w: ^Window, actor := PERSON) -> bool {
	c := &w.crop
	if !c.active { return false }
	c.active, c.dragging = false, false
	crop := deck.picture_crop_between(c.frame, c.image)
	if c.frame == c.image { crop = {} }
	res := deck.set_picture_crop(w.doc, c.target, c.frame, crop, actor)
	if res.err != .None && res.err != .Stale_Revision {
		file_set_message(w, "Could not crop the picture.")
	}
	return true
}

// crop_sync leaves crop mode when its picture is gone, changed, no longer
// the selection or no longer on the selected slide.
crop_sync :: proc(w: ^Window) {
	c := &w.crop
	if !c.active { return }
	_, sh, _ := deck.find_shape(w.doc, c.target.id)
	ids := selected_objects(w)
	if sh == nil || sh.revision != c.target.base_revision || w.selected != c.slide || len(ids) != 1 || ids[0] != c.target.id ||
	   w.presenting || w.sorter.active || w.master_view.active {
		crop_cancel(w)
	}
}

// picture_shown_rects is what the editor draws of a picture at rect: in
// crop mode, the whole image, its frame drawn over it.
picture_shown_rects :: proc(w: ^Window, sh: deck.Shape, rect: deck.Box_Rect, editor := true) -> (full, visible: deck.Box_Rect) {
	if c := &w.crop; editor && c.active && c.target.id == sh.id {
		sw, sh_h := deck.slide_dimensions(w.doc)
		return c.image, deck.rect_overlap(c.image, {0, 0, sw, sh_h})
	}
	shown := sh
	shown.rect = rect
	sw, sh_h := deck.slide_dimensions(w.doc)
	return deck.picture_draw_rects(shown, sw, sh_h)
}

crop_owns :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	return w.crop.active && w.crop.target.id == id
}

// crop_decorations dims the image outside the frame, then draws the frame
// and its crop handles.
crop_decorations :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	c := &w.crop
	if !c.active || len(out) < CROP_VIEW_ID_COUNT { return 0 }
	sheet := editor_slide_bounds(w)
	img, fr := c.image, c.frame
	ix0, iy0, ix1, iy1 := i64(img.x), i64(img.y), i64(img.x) + i64(img.width), i64(img.y) + i64(img.height)
	fx0, fy0, fx1, fy1 := i64(fr.x), i64(fr.y), i64(fr.x) + i64(fr.width), i64(fr.y) + i64(fr.height)
	band :: proc(x0, y0, x1, y1: i64) -> deck.Box_Rect {
		if x1 <= x0 || y1 <= y0 { return {} }
		return {i32(x0), i32(y0), i32(x1 - x0), i32(y1 - y0)}
	}
	my0, my1 := clamp(fy0, iy0, iy1), clamp(fy1, iy0, iy1)
	shades := [4]deck.Box_Rect{
		band(ix0, iy0, ix1, my0),              // above the frame
		band(ix0, my1, ix1, iy1),              // below
		band(ix0, my0, clamp(fx0, ix0, ix1), my1), // left
		band(clamp(fx1, ix0, ix1), my0, ix1, my1), // right
	}
	for r, i in shades {
		if r.width <= 0 || r.height <= 0 { continue }
		id := crop_id(w, CROP_ID_SHADES + i)
		sw, sh_h := deck.slide_dimensions(w.doc)
		visible := deck.rect_overlap(r, {0, 0, sw, sh_h})
		if visible.width <= 0 || visible.height <= 0 { continue }
		out[n] = {info = {id = id, role = ROLE_CROP_SHADE}, kind = .Rectangle, bounds = deck.slide_bounds(visible, sheet, deck.slide_size_of(w.doc))}
		chrome_add_graphic(w, {id = id, fill = {0, 0, 0, 120}})
		n += 1
	}
	bounds := deck.slide_bounds(fr, sheet, deck.slide_size_of(w.doc))
	sx, sy := chrome_device_scale(w)
	z := zoom_canvas_scale(w)
	fid := crop_id(w, CROP_ID_FRAME)
	chrome_add_graphic(w, {id = fid, stroke = w.chrome.tokens.accent, stroke_width = chrome_snap_stroke_width(2, (sx + sy) * 0.5 * z) / z})
	out[n] = {info = {id = fid, role = ROLE_CROP_FRAME}, kind = .Frame, bounds = chrome_snap_rect_device(bounds, sx * z, sy * z)}
	n += 1
	hsize := editor_handle_size(w) * 1.5
	for edge, i in BOX_HANDLES {
		out[n] = {info = {id = crop_id(w, CROP_ID_HANDLES + i), role = ROLE_CROP_HANDLE}, kind = .Handle, bounds = sdlhost.edge_handle_bounds(bounds, hsize, edge)}
		n += 1
	}
	return n
}

// crop_hit is what a point on the canvas does in crop mode: an edge or
// corner of the frame, .Border to move the image, .Interior for nothing.
crop_hit :: proc(w: ^Window, p: dagda.Point) -> sdlhost.Edge_Region {
	c := &w.crop
	sheet := editor_slide_bounds(w)
	fb := deck.slide_bounds(c.frame, sheet, deck.slide_size_of(w.doc))
	ib := deck.slide_bounds(c.image, sheet, deck.slide_size_of(w.doc))
	reach := editor_handle_size(w) * 1.5
	for edge in BOX_HANDLES {
		h := sdlhost.edge_handle_bounds(fb, reach, edge)
		if p.x >= h.x - 2 && p.x <= h.x + h.width + 2 && p.y >= h.y - 2 && p.y <= h.y + h.height + 2 { return edge }
	}
	inside :: proc(r: dagda.Rect, p: dagda.Point) -> bool {
		return p.x >= r.x && p.x <= r.x + r.width && p.y >= r.y && p.y <= r.y + r.height
	}
	if inside(fb, p) || inside(ib, p) { return .Border }
	return .Interior
}

crop_pointer_shape :: proc(w: ^Window, p: dagda.Point) -> (sdlhost.Pointer_Shape, bool) {
	if !w.crop.active { return .Auto, false }
	switch crop_hit(w, p) {
	case .Interior: return .Auto, true
	case .Border: return .Move, true
	case .N, .S: return .Resize_NS, true
	case .E, .W: return .Resize_EW, true
	case .NW, .SE: return .Resize_NW_SE, true
	case .NE, .SW: return .Resize_NE_SW, true
	}
	return .Auto, true
}

// crop_pointer handles the canvas's pointer in crop mode. A press away
// from the picture keeps the crop and is then handled as usual.
crop_pointer :: proc(w: ^Window, ev: sdlhost.Pointer_Event) -> (changed, handled: bool) {
	c := &w.crop
	if !c.active { return }
	switch ev.phase {
	case .Press:
		if ev.has_target && is_chrome_control(w, ev.target_id) { return }
		edge := crop_hit(w, ev.point)
		if edge == .Interior {
			crop_commit(w)
			return true, false
		}
		c.dragging, c.edge, c.press = true, edge, ev.point
		c.frame0, c.image0 = c.frame, c.image
		return true, true
	case .Move, .Release:
		if !c.dragging { return }
		sheet := editor_slide_bounds(w)
		dx, dy := sheet_to_emu(w.doc, sheet, f64(ev.point.x) - f64(c.press.x), f64(ev.point.y) - f64(c.press.y))
		if c.edge == .Border {
			c.image = crop_move_image(c.frame0, c.image0, dx, dy)
		} else {
			c.frame = box_offset(c.frame0, c.edge, dx, dy, deck.slide_size_of(w.doc))
		}
		if ev.phase == .Release { c.dragging = false }
		return true, true
	case .Cancel:
		if !c.dragging { return }
		c.dragging = false
		c.frame, c.image = c.frame0, c.image0
		return true, true
	}
	return
}

// crop_move_image moves the image by (dx, dy) under its frame, keeping
// some of it in the frame.
crop_move_image :: proc(frame, image: deck.Box_Rect, dx, dy: i64) -> deck.Box_Rect {
	r := image
	keep := i64(BOX_MIN_EMU)
	lo_x := i64(frame.x) - i64(image.width) + keep
	hi_x := i64(frame.x) + i64(frame.width) - keep
	lo_y := i64(frame.y) - i64(image.height) + keep
	hi_y := i64(frame.y) + i64(frame.height) - keep
	r.x = i32(clamp(i64(image.x) + dx, min(lo_x, hi_x), max(lo_x, hi_x)))
	r.y = i32(clamp(i64(image.y) + dy, min(lo_y, hi_y), max(lo_y, hi_y)))
	return r
}

crop_key :: proc(w: ^Window, key: sdlhost.Key, mods: sdlhost.Key_Mods, repeat: bool) -> bool {
	if !w.crop.active || mods != {} || repeat { return false }
	#partial switch key {
	case .Enter: return crop_commit(w)
	case .Escape: return crop_cancel(w)
	}
	return false
}

// crop_targets are the selected pictures on the selected slide.
crop_targets :: proc(w: ^Window, out: []dagda.Object_Id) -> []dagda.Object_Id {
	n := 0
	for id in selected_objects(w) {
		if n >= len(out) { break }
		if s, sh, _ := deck.find_shape(w.doc, id); sh != nil && sh.kind == .Picture && s.id == w.selected {
			out[n] = id
			n += 1
		}
	}
	return out[:n]
}

crop_command_available :: proc(w: ^Window, command: Command) -> bool {
	if w.file.prompt != .None || w.presenting || w.sorter.active || w.master_view.active || w.choosing != .None { return false }
	#partial switch command {
	case .Crop: return w.crop.active || crop_begin_possible(w)
	case .Crop_Menu: return crop_command_available(w, .Crop) || crop_command_available(w, .Crop_Fill)
	}
	buf: [deck.MAX_LAYERS]dagda.Object_Id
	ids := crop_targets(w, buf[:])
	if len(ids) == 0 { return false }
	cropped := w.crop.active
	for id in ids {
		if object_locked(w, id) { return false }
		if _, sh, _ := deck.find_shape(w.doc, id); sh != nil && sh.crop != {} { cropped = true }
	}
	// Reset Picture has something to undo only on a cropped picture.
	return command != .Reset_Picture || cropped
}

crop_begin_possible :: proc(w: ^Window) -> bool {
	_, sh := crop_picture(w)
	return sh != nil
}

crop_command :: proc(w: ^Window, command: Command, actor: deck.Actor) -> bool {
	if command == .Crop {
		if w.crop.active { return crop_commit(w, actor) }
		return crop_begin(w)
	}
	// A command on the picture being cropped keeps the crop first.
	committed := crop_commit(w, actor)
	op: deck.Picture_Crop_Op
	ratio: [2]i32
	#partial switch command {
	case .Crop_Fill: op = .Fill
	case .Crop_Fit: op = .Fit
	case .Reset_Picture: op = .Reset
	case .Aspect_1_1 ..= .Aspect_9_16:
		aspects := CROP_ASPECTS
		op, ratio = .Aspect, aspects[int(command) - int(Command.Aspect_1_1)]
	case: return committed
	}
	buf: [deck.MAX_LAYERS]dagda.Object_Id
	ids := crop_targets(w, buf[:])
	if len(ids) == 0 { return committed }
	res := deck.crop_pictures(w.doc, w.selected, ids, op, actor, ratio)
	if res.err == .Object_Locked { file_set_message(w, "A locked picture can't be cropped.") }
	return res.changed || committed
}

crop_command_label :: proc(command: Command) -> string {
	#partial switch command {
	case .Crop: return "Crop"
	case .Crop_Menu: return "Crop and Fit"
	case .Aspect_1_1: return "Crop to 1:1 Square"
	case .Aspect_4_3: return "Crop to 4:3"
	case .Aspect_3_2: return "Crop to 3:2"
	case .Aspect_16_9: return "Crop to 16:9 Wide"
	case .Aspect_3_4: return "Crop to 3:4 Portrait"
	case .Aspect_2_3: return "Crop to 2:3 Portrait"
	case .Aspect_9_16: return "Crop to 9:16 Tall"
	case .Crop_Fill: return "Crop to Fill"
	case .Crop_Fit: return "Fit Picture"
	case .Reset_Picture: return "Reset Picture"
	case .Size_Position: return SIZE_DIALOG_MENU_LABEL
	}
	return ""
}
