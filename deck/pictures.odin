package deck

import "core:math"
import "dagda:dagda"

SLIDE_RECT :: Box_Rect{0, 0, SLIDE_WIDTH_EMU, SLIDE_HEIGHT_EMU}

// The document stores the full image rectangle. A crop is its intersection
// with the slide, regardless of how the picture arrived at this position.
visible_picture_rect :: proc(r: Box_Rect) -> Box_Rect {
	x, y := max(0, r.x), max(0, r.y)
	right := min(i64(SLIDE_WIDTH_EMU), i64(r.x)+i64(r.width))
	bottom := min(i64(SLIDE_HEIGHT_EMU), i64(r.y)+i64(r.height))
	return {x, y, i32(max(0, right-i64(x))), i32(max(0, bottom-i64(y)))}
}

cover_rect :: proc(width, height: int) -> (Box_Rect, bool) {
	if width <= 0 || height <= 0 { return {}, false }
	scale := max(f64(SLIDE_WIDTH_EMU)/f64(width), f64(SLIDE_HEIGHT_EMU)/f64(height))
	w, h := math.round(f64(width)*scale), math.round(f64(height)*scale)
	if w > f64(max(i32)) || h > f64(max(i32)) { return {}, false }
	return {(SLIDE_WIDTH_EMU-i32(w))/2, (SLIDE_HEIGHT_EMU-i32(h))/2, i32(w), i32(h)}, true
}

fill_slide :: proc(d: ^Deck, target: dagda.Action_Target, actor: Actor) -> Commit_Result {
	_, sh, index := find_shape(d, target.id)
	if sh == nil || sh.kind != .Picture { return {err=.Unknown_Object} }
	if sh.revision != target.base_revision { return {err=.Stale_Revision, revision=sh.revision} }
	pic := picture_by_hash(d, sh.image)
	w, h, valid := picture_dimensions(pic.bytes)
	r, fits := cover_rect(w, h)
	if !valid || !fits { return {err=.Invalid_Position, revision=sh.revision} }
	next := sh^
	next.rect = r
	return modify_shape(d, target, next, index, actor)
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
