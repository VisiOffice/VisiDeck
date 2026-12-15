package export


import "core:encoding/xml"
import "core:strconv"
import deck "../deck"

// DrawingML measures each omitted margin in thousandths of a percent of
// the full source. Leave at least one unit visible after quantization.
// A frame larger than the image (a picture fitted inside its frame) gives
// negative margins.
picture_src_rect :: proc(full, visible: deck.Box_Rect) -> [4]int {
	margins :: proc(pos, size, clipped_pos, clipped_size: i32) -> (int, int) {
		round :: proc(n, d: i64) -> i64 { return n >= 0 ? (n + d/2)/d : -((-n + d/2)/d) }
		start := i64(clipped_pos)-i64(pos)
		end := i64(size)-i64(clipped_size)-start
		a := min(99999, round(start*100000, i64(size)))
		b := min(99999-a, round(end*100000, i64(size)))
		return int(a), int(b)
	}
	l, r := margins(full.x, full.width, visible.x, visible.width)
	t, b := margins(full.y, full.height, visible.y, visible.height)
	return {l,t,r,b}
}

expand_picture_rect :: proc(visible: deck.Box_Rect, sides: [4]int, d: ^deck.Deck = nil) -> (deck.Box_Rect, bool) {
	for n in sides { if n < 0 || n >= 100000 { return {}, false } }
	axis :: proc(pos, size: i32, near, far: int) -> (i32, i32, bool) {
		span := i64(100000-near-far)
		if span <= 0 { return 0, 0, false }
		full := (i64(size)*100000+span/2)/span
		start := i64(pos)-(i64(size)*i64(near)+span/2)/span
		if full > i64(max(i32)) || start < i64(min(i32)) || start > i64(max(i32)) { return 0, 0, false }
		return i32(start), i32(full), true
	}
	x,w,ok_x := axis(visible.x, visible.width, sides[0], sides[2])
	y,h,ok_y := axis(visible.y, visible.height, sides[1], sides[3])
	full := deck.Box_Rect{x,y,w,h}
	// A slide boundary can stand in for the OOXML crop only on that edge.
	// Keep the previous import framing for an inset crop mask.
	sw, sh := deck.slide_dimensions(d)
	return full, ok_x && ok_y && deck.valid_rect_in(full, sw, sh) && deck.visible_picture_rect(full, sw, sh) == visible
}

// picture_from_src_rect places a picture read from a .pptx frame and its
// a:srcRect sides (l, t, r, b). Margins that only stand for the slide's
// edges give the whole image hanging off the slide, as before crops;
// any other crop is kept as the picture's crop. Sides that cannot be a
// crop leave the picture uncropped in its frame.
picture_from_src_rect :: proc(frame: deck.Box_Rect, sides: [4]int, readable: bool, d: ^deck.Deck = nil) -> (rect: deck.Box_Rect, crop: deck.Picture_Crop) {
	if !readable || sides == {} { return frame, {} }
	if full, ok := expand_picture_rect(frame, sides, d); ok { return full, {} }
	for n in sides { if n < int(min(i32)) || n > int(max(i32)) { return frame, {} } }
	crop = {i32(sides[0]), i32(sides[1]), i32(sides[2]), i32(sides[3])}
	if !deck.valid_picture_crop(frame, crop) { return frame, {} }
	return frame, crop
}

// read_src_rect reads an a:srcRect's l, t, r and b; readable is false when
// one is not a number.
read_src_rect :: proc(doc: ^xml.Document, crop: xml.Element_ID) -> (sides: [4]int, readable: bool) {
	for side, i in ([4]string{"l", "t", "r", "b"}) {
		value := xml_attr(doc, crop, side)
		if value == "" { continue }
		n, ok := strconv.parse_int(value)
		if !ok { return {}, false }
		sides[i] = n
	}
	return sides, true
}
