package deck

import "dagda:dagda"

// Picture crop (#82). A picture's rect is its frame, the part of the slide
// it occupies. Its crop says which part of the image the frame shows, as
// four insets from the image's edges in thousandths of a percent of the
// image's width or height: the units of a .pptx picture's source rectangle
// (a:srcRect), so the crop travels both ways unchanged. A positive inset
// cuts that side off; a negative one leaves empty space between the image
// and the frame (Fit). The image itself is never changed, so a crop can be
// adjusted or reset at any time.
CROP_WHOLE :: 100_000
// An inset may leave the image as small as a hundredth of its frame.
CROP_MIN :: -4_950_000

Picture_Crop :: struct {
	left, top, right, bottom: i32,
}

Picture_Crop_Op :: enum u8 {
	Reset,  // no crop; the frame becomes the whole image where it was
	Fill,   // the image, at its own proportions, covers the frame
	Fit,    // the whole image, at its own proportions, inside the frame
	Aspect, // the frame takes a ratio, as large as the image allows
}

@(private = "file")
round_div :: proc(a, b: i64) -> i64 {
	if b == 0 { return 0 }
	q, r := a / b, a % b
	if 2 * abs(r) >= abs(b) { q += (a < 0) != (b < 0) ? -1 : 1 }
	return q
}

// picture_image_rect is where the whole image lies on the slide for a frame
// and crop; with no crop it is the frame.
picture_image_rect :: proc(frame: Box_Rect, c: Picture_Crop) -> (Box_Rect, bool) {
	if c == {} { return frame, frame.width > 0 && frame.height > 0 }
	axis :: proc(pos, size, near, far: i32) -> (i32, i32, bool) {
		span := i64(CROP_WHOLE) - i64(near) - i64(far)
		if span <= 0 || size <= 0 { return 0, 0, false }
		full := round_div(i64(size) * CROP_WHOLE, span)
		start := i64(pos) - round_div(i64(size) * i64(near), span)
		if full < 1 || full > i64(max(i32)) || start < i64(min(i32)) || start > i64(max(i32)) { return 0, 0, false }
		return i32(start), i32(full), true
	}
	x, w, ok_x := axis(frame.x, frame.width, c.left, c.right)
	y, h, ok_y := axis(frame.y, frame.height, c.top, c.bottom)
	return {x, y, w, h}, ok_x && ok_y
}

// picture_crop_between is the crop that shows image (where the whole image
// lies) through frame.
picture_crop_between :: proc(frame, image: Box_Rect) -> Picture_Crop {
	if image.width <= 0 || image.height <= 0 { return {} }
	part :: proc(n: i64, whole: i32) -> i32 {
		return i32(clamp(round_div(n * CROP_WHOLE, i64(whole)), i64(min(i32)), i64(max(i32))))
	}
	return {
		left   = part(i64(frame.x) - i64(image.x), image.width),
		top    = part(i64(frame.y) - i64(image.y), image.height),
		right  = part(i64(image.x) + i64(image.width) - i64(frame.x) - i64(frame.width), image.width),
		bottom = part(i64(image.y) + i64(image.height) - i64(frame.y) - i64(frame.height), image.height),
	}
}

valid_picture_crop :: proc(frame: Box_Rect, c: Picture_Crop) -> bool {
	if c == {} { return true }
	for v in ([4]i32{c.left, c.top, c.right, c.bottom}) {
		if v < CROP_MIN || v >= CROP_WHOLE { return false }
	}
	if i64(c.left) + i64(c.right) >= CROP_WHOLE || i64(c.top) + i64(c.bottom) >= CROP_WHOLE { return false }
	image, ok := picture_image_rect(frame, c)
	if !ok { return false }
	// Some of the image shows in the frame.
	return rect_overlap(frame, image).width > 0 && rect_overlap(frame, image).height > 0
}

// rect_overlap is the intersection of a and b, empty (zero width or
// height) when they do not meet.
rect_overlap :: proc(a, b: Box_Rect) -> Box_Rect {
	x0, y0 := max(i64(a.x), i64(b.x)), max(i64(a.y), i64(b.y))
	x1 := min(i64(a.x) + i64(a.width), i64(b.x) + i64(b.width))
	y1 := min(i64(a.y) + i64(a.height), i64(b.y) + i64(b.height))
	return {i32(x0), i32(y0), i32(max(0, x1 - x0)), i32(max(0, y1 - y0))}
}

// picture_draw_rects is what every renderer draws for a picture: the whole
// image placed at full, shown only inside visible (its frame, the image
// and the slide all at once). An uncropped picture gives the full rect and
// its part on the slide, as before crops.
picture_draw_rects :: proc(sh: Shape, slide_w: i32 = SLIDE_WIDTH_EMU, slide_h: i32 = SLIDE_HEIGHT_EMU) -> (full, visible: Box_Rect) {
	if sh.crop == {} { return sh.rect, visible_picture_rect(sh.rect, slide_w, slide_h) }
	ok: bool
	full, ok = picture_image_rect(sh.rect, sh.crop)
	if !ok { full = sh.rect }
	visible = rect_overlap(rect_overlap(sh.rect, full), {0, 0, slide_w, slide_h})
	return
}

// picture_pixel_size is a picture's size in pixels, read from its header
// where possible.
picture_pixel_size :: proc(d: ^Deck, image: Image_Hash) -> (w, h: int, ok: bool) {
	pic := picture_by_hash(d, image)
	if pic == nil { return }
	if w, h, ok = picture_size_from_header(pic.bytes); ok && w > 0 && h > 0 { return }
	return picture_dimensions(pic.bytes)
}

// picture_crop_result is a picture's frame and crop after op. ratio is
// the frame's width and height for .Aspect.
picture_crop_result :: proc(d: ^Deck, sh: Shape, op: Picture_Crop_Op, ratio: [2]i32 = {}) -> (frame: Box_Rect, crop: Picture_Crop, ok: bool) {
	if sh.kind != .Picture { return }
	image, has_image := picture_image_rect(sh.rect, sh.crop)
	if !has_image { return }
	frame = sh.rect
	switch op {
	case .Reset:
		return image, {}, true
	case .Fill, .Fit:
		pw, ph, sized := picture_pixel_size(d, sh.image)
		if !sized { return }
		sx := f64(frame.width) / f64(pw)
		sy := f64(frame.height) / f64(ph)
		scale := op == .Fill ? max(sx, sy) : min(sx, sy)
		w := clamp(i64(f64(pw) * scale + 0.5), 1, i64(max(i32)))
		h := clamp(i64(f64(ph) * scale + 0.5), 1, i64(max(i32)))
		if op == .Fill { w, h = max(w, i64(frame.width)), max(h, i64(frame.height)) }
		placed := Box_Rect{
			i32(i64(frame.x) + (i64(frame.width) - w) / 2),
			i32(i64(frame.y) + (i64(frame.height) - h) / 2),
			i32(w), i32(h),
		}
		crop = picture_crop_between(frame, placed)
	case .Aspect:
		if ratio.x <= 0 || ratio.y <= 0 { return }
		w, h := i64(image.width), i64(image.height)
		if w * i64(ratio.y) > h * i64(ratio.x) {
			w = max(1, round_div(h * i64(ratio.x), i64(ratio.y)))
		} else {
			h = max(1, round_div(w * i64(ratio.y), i64(ratio.x)))
		}
		frame = {
			i32(i64(image.x) + (i64(image.width) - w) / 2),
			i32(i64(image.y) + (i64(image.height) - h) / 2),
			i32(w), i32(h),
		}
		crop = picture_crop_between(frame, image)
	}
	return frame, crop, valid_picture_crop(frame, crop)
}

// set_picture_crop gives a picture a new frame and crop in one undo step,
// as the editor's crop mode commits it.
set_picture_crop :: proc(d: ^Deck, target: dagda.Action_Target, frame: Box_Rect, crop: Picture_Crop, actor: Actor) -> Commit_Result {
	_, sh, index := find_shape(d, target.id)
	if sh == nil || sh.kind != .Picture { return {err = .Unknown_Object} }
	if sh.revision != target.base_revision { return {err = .Stale_Revision, revision = sh.revision} }
	if sh.locked && (frame != sh.rect || crop != sh.crop) { return {err = .Object_Locked, revision = sh.revision} }
	sw, sh_h := slide_dimensions(d)
	if !valid_rect_in(frame, sw, sh_h) || !valid_picture_crop(frame, crop) { return {err = .Invalid_Position, revision = sh.revision} }
	next := sh^
	next.rect, next.crop = frame, crop
	return modify_shape(d, target, next, index, actor)
}

// crop_pictures applies op to every picture among ids on a slide, as one
// undo step. Other objects are passed over; a locked picture refuses.
crop_pictures :: proc(d: ^Deck, slide: Slide_Id, ids: []dagda.Object_Id, op: Picture_Crop_Op, actor: Actor, ratio: [2]i32 = {}) -> Commit_Result {
	s := slide_by_id(d, slide)
	if s == nil { return {err = .Unknown_Slide} }
	sw, sh_h := slide_dimensions(d)
	g := Object_Group{slide = slide}
	g.items.allocator = d.allocator
	pictures := 0
	for id in ids {
		owner, sh, _ := find_shape(d, id)
		if sh == nil || sh.kind != .Picture { continue }
		if owner.id != slide { free_group(d, g); return {err = .Unknown_Object} }
		pictures += 1
		frame, crop, ok := picture_crop_result(d, sh^, op, ratio)
		if !ok || !valid_rect_in(frame, sw, sh_h) { free_group(d, g); return {err = .Invalid_Position, revision = sh.revision} }
		if frame == sh.rect && crop == sh.crop { continue }
		if sh.locked { free_group(d, g); return {err = .Object_Locked, revision = sh.revision} }
		next := sh^
		next.rect, next.crop = frame, crop
		after, aerr := clone_shape(next, d.allocator)
		if aerr != .None { free_group(d, g); return {err = aerr} }
		expected, eerr := clone_shape(sh^, d.allocator)
		if eerr != .None { free_shape(after, d.allocator); free_group(d, g); return {err = eerr} }
		if _, e := append(&g.items, Object_Edit{id = id, kind = .Shape, shape = after, expected_shape = expected}); e != nil {
			free_shape(after, d.allocator); free_shape(expected, d.allocator); free_group(d, g)
			return {err = .Alloc_Failed}
		}
	}
	if pictures == 0 { free_group(d, g); return {err = .Unknown_Object} }
	return commit_group(d, g, actor)
}

// Size_Request sets some of an object's width, height and position
// exactly (EMU). With lock_aspect, a width or height given alone scales
// the other side with it.
Size_Request :: struct {
	width, height, x, y: i32,
	set_width, set_height, set_x, set_y: bool,
	lock_aspect: bool,
}

// sized_rect is r after a size request.
sized_rect :: proc(r: Box_Rect, req: Size_Request) -> Box_Rect {
	out := r
	if req.set_width { out.width = req.width }
	if req.set_height { out.height = req.height }
	if req.lock_aspect && r.width > 0 && r.height > 0 {
		if req.set_width && !req.set_height {
			out.height = i32(clamp(round_div(i64(r.height) * i64(req.width), i64(r.width)), 1, i64(max(i32))))
		} else if req.set_height && !req.set_width {
			out.width = i32(clamp(round_div(i64(r.width) * i64(req.height), i64(r.height)), 1, i64(max(i32))))
		}
	}
	if req.set_x { out.x = req.x }
	if req.set_y { out.y = req.y }
	return out
}

// size_objects sets the size and position of each target (an object or a
// group; a group scales its objects) in one undo step. A picture's crop
// scales with its frame.
size_objects :: proc(d: ^Deck, slide: Slide_Id, targets: []dagda.Action_Target, req: Size_Request, actor: Actor) -> Commit_Result {
	s := slide_by_id(d, slide)
	if s == nil { return {err = .Unknown_Slide} }
	if len(targets) > MAX_LAYERS { return {err = .Invalid_Position} }
	if (req.set_width && req.width <= 0) || (req.set_height && req.height <= 0) { return {err = .Invalid_Position} }
	rects: [MAX_LAYERS]Box_Rect
	for t, i in targets {
		r, ok := object_rect(d, s, t.id)
		if !ok { return {err = .Unknown_Object} }
		rects[i] = sized_rect(r, req)
	}
	return group_geometry(d, slide, targets, rects[:len(targets)], actor)
}
