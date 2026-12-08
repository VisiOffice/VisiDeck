package deck

import "core:mem"
import "core:unicode/utf8"
import "dagda:dagda"

// v8 appends a length-prefixed layer table when the slide has an explicit
// stack. Older layouts are implicit: graphics, then title and body.
LAYERS_PRESENT :: u32(1<<30)

layer_bytes :: proc(s: ^Slide) -> u64 {
	if len(s.layers) == 0 { return 0 }
	n := u64(8+8*len(s.layers))
	for b in s.boxes {
		if !b.live { continue }
		n += 40+u64(len(b.field.text))+RUN_BYTES*u64(len(b.field.format.runs))+5*u64(len(b.field.format.aligns))
	}
	return n
}

write_layers :: proc(dst: []u8, at: int, s: ^Slide) -> int {
	p := put_u32(dst, at, u32(layer_bytes(s)-4))
	p = put_u32(dst, p, u32(len(s.layers)-len(s.shapes)-2))
	for &b in s.boxes {
		if !b.live { continue }
		p = put_u64(dst, p, u64(b.field.info.id))
		for v in ([4]i32{b.field.rect.x, b.field.rect.y, b.field.rect.width, b.field.rect.height}) { p = put_u32(dst, p, u32(v)) }
		p = put_u32(dst, p, u32(box_points(&b)))
		p = put_u32(dst, p, u32(len(b.field.text)))
		p += copy(dst[p:], b.field.text)
		p = write_format(dst, p, b.field.format)
	}
	for id in s.layers { p = put_u64(dst, p, u64(id)) }
	return p
}

decode_layers :: proc(saved: Saved_Slide, all: ^map[u64]bool, dest: ^Slide = nil, alloc := context.allocator, revision: dagda.Revision = 0) -> Codec_Error {
	data := saved.extension
	if data == nil { return .None }
	if len(data)<4 { return .Corrupt }
	count := u64(get_u32(data, 0))
	nshapes := len(saved.shapes)/SHAPE_RECORD_SIZE
	if count+u64(nshapes)>MAX_SLIDE_SHAPES { return .Document_Too_Large }
	if count>0 && reserve(all, len(all^)+int(count)) != nil { return .Alloc_Failed }
	expected: [MAX_LAYERS]u64
	expected[0], expected[1] = u64(saved.title), u64(saved.body)
	for i in 0..<nshapes { expected[2+i] = get_u64(saved.shapes, i*SHAPE_RECORD_SIZE) }
	n := 2+nshapes
	if dest != nil { dest.layers.allocator = alloc; dest.boxes.allocator = alloc }
	p := 4
	for _ in 0..<int(count) {
		if len(data)-p<32 { return .Truncated }
		id := get_u64(data, p)
		if id == 0 { return .Invalid_Id }
		if all^[id] { return .Duplicate_Id }
		all^[id] = true
		expected[n] = id; n += 1
		rect := Box_Rect{i32(get_u32(data, p+8)), i32(get_u32(data, p+12)), i32(get_u32(data, p+16)), i32(get_u32(data, p+20))}
		points := get_u32(data, p+24)
		length := u64(get_u32(data, p+28))
		p += 32
		if !valid_rect(rect) || points == 0 || points>400 { return .Corrupt }
		if length>u64(len(data)-p) { return .Truncated }
		text := string(data[p: p+int(length)]); p += int(length)
		if !utf8.valid_string(text) { return .Invalid_Text }
		end, ok := format_end(data, p, saved.version)
		if !ok { return .Truncated }
		if e := validate_format(data[p: end], text, saved.version, saved.family_count); e != .None { return e }
		if dest != nil {
			if reserve(&dest.boxes, len(dest.boxes)+1) != nil { return .Alloc_Failed }
			f, e := read_format(data[p: end], alloc, saved.version)
			if e != .None { return e }
			t, te := clone_text(text, alloc)
			if te != .None { free_format(f); return .Alloc_Failed }
			append(&dest.boxes, Text_Box{field = {text = t, rect = rect, format = f, revision = revision, info = {id = dagda.Object_Id(id), role = ROLE_TEXT_BOX}}, live = true, default_size = u16(points) * 100})
		}
		p = end
	}
	if len(data)-p != n*8 { return .Corrupt }
	if dest != nil && reserve(&dest.layers, n) != nil { return .Alloc_Failed }
	for i in 0..<n {
		id := get_u64(data, p+8*i)
		found := false
		for &candidate in expected[:n] {
			if id != 0 && candidate == id { candidate = 0; found = true; break }
		}
		if !found { return .Corrupt }
		if dest != nil { append(&dest.layers, dagda.Object_Id(id)) }
	}
	return .None
}
