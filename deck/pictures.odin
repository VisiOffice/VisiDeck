package deck

import "core:image"
import "core:math"
import "dagda:dagda"

SLIDE_RECT :: Box_Rect{0, 0, SLIDE_WIDTH_EMU, SLIDE_HEIGHT_EMU}

picture_extension :: proc(bytes: []u8) -> string {
	#partial switch image.which_bytes(bytes) {
	case .PNG:  return ".png"
	case .JPEG: return ".jpg"
	}
	return ""
}

// Fit an image of width x height pixels proportionally inside frame, centred
// in that box so the replacement keeps its frame without distortion.
fit_picture_in_frame :: proc(frame: Box_Rect, width, height: int) -> Box_Rect {
	if frame.width <= 0 || frame.height <= 0 || width <= 0 || height <= 0 {
		return frame
	}
	scale := min(f64(frame.width)/f64(width), f64(frame.height)/f64(height))
	rw := clamp(i32(math.round(f64(width)*scale)), 1, frame.width)
	rh := clamp(i32(math.round(f64(height)*scale)), 1, frame.height)
	return {
		x      = frame.x + (frame.width - rw)/2,
		y      = frame.y + (frame.height - rh)/2,
		width  = rw,
		height = rh,
	}
}

// The document stores the full image rectangle. A crop is its intersection
// with the slide, regardless of how the picture arrived at this position.
visible_picture_rect :: proc(r: Box_Rect, slide_w: i32 = SLIDE_WIDTH_EMU, slide_h: i32 = SLIDE_HEIGHT_EMU) -> Box_Rect {
	x, y := max(0, r.x), max(0, r.y)
	right := min(i64(slide_w), i64(r.x)+i64(r.width))
	bottom := min(i64(slide_h), i64(r.y)+i64(r.height))
	return {x, y, i32(max(0, right-i64(x))), i32(max(0, bottom-i64(y)))}
}

cover_rect :: proc(width, height: int, slide_w: i32 = SLIDE_WIDTH_EMU, slide_h: i32 = SLIDE_HEIGHT_EMU) -> (Box_Rect, bool) {
	if width <= 0 || height <= 0 { return {}, false }
	scale := max(f64(slide_w)/f64(width), f64(slide_h)/f64(height))
	w, h := math.round(f64(width)*scale), math.round(f64(height)*scale)
	if w > f64(max(i32)) || h > f64(max(i32)) { return {}, false }
	return {(slide_w-i32(w))/2, (slide_h-i32(h))/2, i32(w), i32(h)}, true
}

fill_slide :: proc(d: ^Deck, target: dagda.Action_Target, actor: Actor) -> Commit_Result {
	_, sh, index := find_shape(d, target.id)
	if sh == nil || sh.kind != .Picture { return {err=.Unknown_Object} }
	if sh.revision != target.base_revision { return {err=.Stale_Revision, revision=sh.revision} }
	pic := picture_by_hash(d, sh.image)
	w, h, valid := picture_dimensions(pic.bytes)
	sw, sh_h := slide_dimensions(d)
	r, fits := cover_rect(w, h, sw, sh_h)
	if !valid || !fits { return {err=.Invalid_Position, revision=sh.revision} }
	next := sh^
	next.rect, next.crop = r, {}
	return modify_shape(d, target, next, index, actor)
}

// Replace an existing picture's image in place as one undo step, keeping its
// ID, layer order and visible frame (resetting any off-slide crop) while
// preserving the replacement's aspect ratio inside that frame.
replace_picture :: proc(d: ^Deck, target: dagda.Action_Target, bytes: []u8, actor: Actor) -> Commit_Result {
	s, sh, index := find_shape(d, target.id)
	if sh == nil || sh.kind != .Picture { return {err = .Unknown_Object} }
	if sh.revision != target.base_revision { return {err = .Stale_Revision, revision = sh.revision} }
	if len(bytes) > MAX_PICTURE_BYTES { return {err = .Picture_Too_Large, revision = sh.revision} }
	width, height, ok := picture_dimensions(bytes)
	if !ok { return {err = .Invalid_Position, revision = sh.revision} }

	sw, sh_h := slide_dimensions(d)
	new_hash := picture_hash(bytes)
	frame := visible_picture_rect(sh.rect, sw, sh_h)
	if frame.width <= 0 || frame.height <= 0 { frame = sh.rect }
	next := sh^
	next.image = new_hash
	next.crop = {}
	next.rect = fit_picture_in_frame(frame, width, height)
	if !valid_shape(next, sw, sh_h) { return {err = .Invalid_Position, revision = sh.revision} }
	if shape_equal(next, sh^, ignore_revision = true) { return {revision = sh.revision} }

	existing := picture_by_hash(d, new_hash)
	add_asset := existing == nil
	d.pictures.allocator = d.allocator
	if reserve(&d.history, len(d.history)+1) != nil || !reserve_undo_entry(d) {
		return {err = .Alloc_Failed}
	}
	hist_before, berr := clone_shape(sh^, d.allocator)
	if berr != .None { return {err = berr} }
	live_after, lerr := clone_shape(next, d.allocator)
	if lerr != .None { free_shape(hist_before, d.allocator); return {err = lerr} }
	hist_after, herr := clone_shape(next, d.allocator)
	if herr != .None { free_shape(hist_before, d.allocator); free_shape(live_after, d.allocator); return {err = herr} }
	if add_asset {
		if reserve(&d.pictures, len(d.pictures)+1) != nil {
			free_shape(hist_before, d.allocator); free_shape(live_after, d.allocator); free_shape(hist_after, d.allocator)
			return {err = .Alloc_Failed}
		}
		data, e := make([]u8, len(bytes), d.allocator)
		if e != nil {
			free_shape(hist_before, d.allocator); free_shape(live_after, d.allocator); free_shape(hist_after, d.allocator)
			return {err = .Alloc_Failed}
		}
		copy(data, bytes)
		append(&d.pictures, Picture{hash = new_hash, bytes = data})
	} else if existing.validation == .Pending {
		existing.validation = .Verified
	}
	apply_shape_change(d, s, {slide = s.id, before = hist_before, after = hist_after, from = index, to = index}, live_after, actor, .Commit)
	return {revision = d.revision, changed = true}
}

// Use the axis with the larger relative change. A side drag therefore
// follows its own axis, and a corner drag works from any direction.
picture_size :: proc(original, requested: Box_Rect, minimum: i32 = 1) -> Box_Rect {
	if requested.width == original.width && requested.height == original.height { return requested }
	sx := f64(requested.width)/f64(original.width)
	sy := f64(requested.height)/f64(original.height)
	scale := abs(sx-1) >= abs(sy-1) ? sx : sy
	upper := f64(max(i32))/f64(max(original.width, original.height))
	lower := f64(minimum)/f64(min(original.width, original.height))
	scale = clamp(scale, min(lower, upper), upper)
	r := requested
	r.width = max(1, i32(math.round(f64(original.width)*scale)))
	r.height = max(1, i32(math.round(f64(original.height)*scale)))
	return r
}
