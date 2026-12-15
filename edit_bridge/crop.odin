package edit_bridge

import "core:encoding/json"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "dagda:dagda"
import deck "../deck"

// Crop and exact size (#82). Every shape and group advertises set_size;
// pictures also advertise crop_picture and set_picture_crop. Each is one
// undo step. picture_crop reads a picture's crop for an agent.
//
//   set_size          {"width":…, "height":…, "x":…, "y":…, "lock_aspect":bool}
//                     in EMU; any field may be left out. With lock_aspect a
//                     width or height given alone scales the other side. A
//                     group scales its objects; a picture's crop scales with
//                     its frame.
//   crop_picture      "fill", "fit", "reset" or an aspect ratio "W:H" (the
//                     largest centred crop of that shape).
//   set_picture_crop  "left,top,right,bottom": how much of the original
//                     image each side cuts off, in 1/100000 of the image
//                     (the .pptx source rectangle's units; negative pads).
//                     The image stays where it is and the frame moves to
//                     show that part of it; "0,0,0,0" shows the whole image.
EDIT_SET_SIZE :: "set_size"
EDIT_CROP_PICTURE :: "crop_picture"
EDIT_SET_PICTURE_CROP :: "set_picture_crop"

is_crop_edit :: proc(edit: string) -> bool {
	return edit == EDIT_SET_SIZE || edit == EDIT_CROP_PICTURE || edit == EDIT_SET_PICTURE_CROP
}

crop_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, edit, arg: string, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	if edit == EDIT_SET_SIZE { return size_edit(d, target, arg, actor, apply) }
	s, sh, _ := deck.find_shape(d, target.id)
	if sh == nil || sh.kind != .Picture { return {err = .Unknown_Object} }
	if sh.revision != target.base_revision { return {err = .Stale_Revision, revision = sh.revision} }
	bad := deck.Commit_Result{err = .Invalid_Position, revision = sh.revision}
	sw, sh_h := deck.slide_dimensions(d)
	if edit == EDIT_CROP_PICTURE {
		op, ratio, ok := parse_crop_op(arg)
		if !ok { return bad }
		frame, crop, valid := deck.picture_crop_result(d, sh^, op, ratio)
		if !valid || !deck.valid_rect_in(frame, sw, sh_h) { return bad }
		if sh.locked && (frame != sh.rect || crop != sh.crop) { return {err = .Object_Locked, revision = sh.revision} }
		if !apply { return {revision = sh.revision} }
		if frame == sh.rect && crop == sh.crop { return {revision = sh.revision} }
		ids := [1]dagda.Object_Id{sh.id}
		return deck.crop_pictures(d, s.id, ids[:], op, actor, ratio)
	}
	crop, ok := parse_insets(arg)
	if !ok { return bad }
	image, has := deck.picture_image_rect(sh.rect, sh.crop)
	if !has { return bad }
	frame, framed := frame_for_crop(image, crop)
	if !framed || !deck.valid_rect_in(frame, sw, sh_h) || !deck.valid_picture_crop(frame, crop) { return bad }
	if sh.locked && (frame != sh.rect || crop != sh.crop) { return {err = .Object_Locked, revision = sh.revision} }
	if !apply { return {revision = sh.revision} }
	return deck.set_picture_crop(d, target, frame, crop, actor)
}

@(private = "file")
size_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, arg: string, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	s: ^deck.Slide
	revision: dagda.Revision
	locked: bool
	if gs, g := deck.group_slide(d, target.id); g != nil {
		s, revision, locked = gs, g.revision, deck.group_any_locked(gs, target.id)
	} else if owner, sh, _ := deck.find_shape(d, target.id); sh != nil {
		s, revision, locked = owner, sh.revision, sh.locked
	} else {
		return {err = .Unknown_Object}
	}
	if revision != target.base_revision { return {err = .Stale_Revision, revision = revision} }
	req, ok := parse_size_request(arg)
	r, has := deck.object_rect(d, s, target.id)
	if !ok || !has { return {err = .Invalid_Position, revision = revision} }
	next := deck.sized_rect(r, req)
	sw, sh_h := deck.slide_dimensions(d)
	if next.width <= 0 || next.height <= 0 || !deck.valid_rect_in(next, sw, sh_h) { return {err = .Invalid_Position, revision = revision} }
	if locked && next != r { return {err = .Object_Locked, revision = revision} }
	if !apply { return {revision = revision} }
	targets := [1]dagda.Action_Target{target}
	return deck.size_objects(d, s.id, targets[:], req, actor)
}

// picture_crop writes a picture's frame, where its whole image lies and its
// crop as JSON: {"frame":[x,y,w,h],"image":[x,y,w,h],"crop":[l,t,r,b]}
// (EMU, and 1/100000 of the image). The caller frees the string.
picture_crop :: proc(d: ^deck.Deck, id: dagda.Object_Id, allocator := context.allocator) -> (text: string, ok: bool) {
	_, sh, _ := deck.find_shape(d, id)
	if sh == nil || sh.kind != .Picture { return "", false }
	image, has := deck.picture_image_rect(sh.rect, sh.crop)
	if !has { return "", false }
	f, c := sh.rect, sh.crop
	return fmt.aprintf(`{{"frame":[%d,%d,%d,%d],"image":[%d,%d,%d,%d],"crop":[%d,%d,%d,%d]}}`,
		f.x, f.y, f.width, f.height, image.x, image.y, image.width, image.height,
		c.left, c.top, c.right, c.bottom, allocator = allocator), true
}

@(private = "file")
parse_crop_op :: proc(arg: string) -> (op: deck.Picture_Crop_Op, ratio: [2]i32, ok: bool) {
	switch arg {
	case "fill":  return .Fill, {}, true
	case "fit":   return .Fit, {}, true
	case "reset": return .Reset, {}, true
	}
	a, sep, b := strings.partition(arg, ":")
	if sep == "" { return }
	w, wok := parse_i32(a)
	h, hok := parse_i32(b)
	if !wok || !hok || w <= 0 || h <= 0 || w > 1000 || h > 1000 { return }
	return .Aspect, {w, h}, true
}

@(private = "file")
parse_insets :: proc(arg: string) -> (crop: deck.Picture_Crop, ok: bool) {
	v: [4]i32
	rest := arg
	for &x, i in v {
		token, sep, tail := strings.partition(rest, ",")
		if (i < 3) != (sep != "") { return }
		x = parse_i32(strings.trim_space(token)) or_return
		rest = tail
	}
	return {v[0], v[1], v[2], v[3]}, true
}

@(private = "file")
parse_i32 :: proc(s: string) -> (v: i32, ok: bool) {
	read: int
	n, parsed := strconv.parse_int(s, 10, &read)
	if !parsed || read != len(s) || i64(n) < i64(min(i32)) || i64(n) > i64(max(i32)) { return }
	return i32(n), true
}

// frame_for_crop is the frame that shows image cut by crop.
@(private = "file")
frame_for_crop :: proc(image: deck.Box_Rect, c: deck.Picture_Crop) -> (deck.Box_Rect, bool) {
	axis :: proc(pos, size, near, far: i32) -> (i32, i32, bool) {
		if size <= 0 { return 0, 0, false }
		a := i64(pos) + i64(size) * i64(near) / deck.CROP_WHOLE
		b := i64(pos) + i64(size) - i64(size) * i64(far) / deck.CROP_WHOLE
		if b <= a || a < i64(min(i32)) || b - a > i64(max(i32)) { return 0, 0, false }
		return i32(a), i32(b - a), true
	}
	x, w, xok := axis(image.x, image.width, c.left, c.right)
	y, h, yok := axis(image.y, image.height, c.top, c.bottom)
	return {x, y, w, h}, xok && yok
}

@(private = "file")
parse_size_request :: proc(arg: string) -> (req: deck.Size_Request, ok: bool) {
	parsed, err := json.parse_string(arg, parse_integers = true, allocator = context.temp_allocator)
	if err != .None { return }
	obj, is_obj := parsed.(json.Object)
	if !is_obj { return }
	known := 0
	if v, has := obj["lock_aspect"]; has {
		b, is_bool := v.(json.Boolean)
		if !is_bool { return }
		req.lock_aspect = b
		known += 1
	}
	sides := [4]string{"width", "height", "x", "y"}
	values: [4]i32
	given: [4]bool
	for name, i in sides {
		v, has := obj[name]
		if !has { continue }
		n, is_int := v.(json.Integer)
		if !is_int { return }
		big := i64(n)
		if big < i64(min(i32)) || big > i64(max(i32)) { return }
		values[i] = i32(big)
		given[i] = true
		known += 1
	}
	if known != len(obj) { return }
	req.width, req.height, req.x, req.y = values[0], values[1], values[2], values[3]
	req.set_width, req.set_height, req.set_x, req.set_y = given[0], given[1], given[2], given[3]
	return req, given[0] || given[1] || given[2] || given[3]
}
