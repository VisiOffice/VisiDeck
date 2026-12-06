package export


import deck "../deck"

// DrawingML measures each omitted margin in thousandths of a percent of
// the full source. Leave at least one unit visible after quantization.
picture_src_rect :: proc(full, visible: deck.Box_Rect) -> [4]int {
	margins :: proc(pos, size, clipped_pos, clipped_size: i32) -> (int, int) {
		start := i64(clipped_pos)-i64(pos)
		end := i64(size)-i64(clipped_size)-start
		a := min(99999, (start*100000+i64(size)/2)/i64(size))
		b := min(99999-a, (end*100000+i64(size)/2)/i64(size))
		return int(a), int(b)
	}
	l, r := margins(full.x, full.width, visible.x, visible.width)
	t, b := margins(full.y, full.height, visible.y, visible.height)
	return {l,t,r,b}
}

expand_picture_rect :: proc(visible: deck.Box_Rect, sides: [4]int) -> (deck.Box_Rect, bool) {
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
	return full, ok_x && ok_y && deck.valid_rect(full) && deck.visible_picture_rect(full) == visible
}
