package deck

import "core:mem"
import "core:unicode/utf8"
import "dagda:dagda"

// v7 uses bit 31 of the bounded shape count to mark a formatted slide.
// Following its shapes are title, body and notes tables. Each starts with
// two u32 counts, then (start:u32,end:u32,flags:u8) and (paragraph:u32,align:u8).
FORMAT_PRESENT :: u32(1 << 31)

slide_format_size :: proc(s: ^Slide) -> u64 {
	total: u64
	for f in ([3]^Field{&s.title, &s.body, &s.notes}) {
		total += u64(len(f.format.runs)) * 9 + u64(len(f.format.aligns)) * 5
	}
	return total == 0 ? 0 : total + 24
}

write_format :: proc(dst: []u8, at: int, f: Formatting) -> int {
	i := put_u32(dst, at, u32(len(f.runs)))
	i = put_u32(dst, i, u32(len(f.aligns)))
	for r in f.runs {
		i = put_u32(dst, i, u32(r.start))
		i = put_u32(dst, i, u32(r.end))
		dst[i] = style_bits(r.style)
		i += 1
	}
	for a in f.aligns {
		i = put_u32(dst, i, u32(a.paragraph))
		dst[i] = u8(a.align)
		i += 1
	}
	return i
}

format_end :: proc(data: []u8, at: int) -> (int, bool) {
	if len(data) - at < 8 { return at, false }
	n := 8 + u64(get_u32(data, at)) * 9 + u64(get_u32(data, at + 4)) * 5
	if n > u64(len(data) - at) { return at, false }
	return at + int(n), true
}

read_format :: proc(data: []u8, text: string, alloc: mem.Allocator) -> (f: Formatting, err: Codec_Error) {
	if len(data) == 0 { return }
	defer if err != .None { free_format(f); f = {} }
	f.runs.allocator, f.aligns.allocator = alloc, alloc
	at := 8
	it := utf8.decode_grapheme_iterator_make(text)
	boundary := 0
	for _ in 0..<get_u32(data, 0) {
		start, end := int(get_u32(data, at)), int(get_u32(data, at + 4))
		bits := data[at + 8]
		if start < 0 || start >= end || end > len(text) || bits == 0 || bits > 7 { return f, .Corrupt }
		if len(f.runs) > 0 {
			last := f.runs[len(f.runs) - 1]
			if start < last.end || (start == last.end && style_bits(last.style) == bits) { return f, .Corrupt }
		}
		// Both the input runs and the iterator advance monotonically.
		for edge in ([2]int{start, end}) {
			for boundary < edge {
				cluster, _, ok := utf8.decode_grapheme_iterate(&it)
				if !ok { return f, .Corrupt }
				boundary += len(cluster)
			}
			if boundary != edge { return f, .Corrupt }
		}
		if !add_run(&f, start, end, bits) { return f, .Alloc_Failed }
		at += 9
	}
	last := -1
	count := paragraph_at(text, len(text)) + 1
	for _ in 0..<get_u32(data, 4) {
		p := int(get_u32(data, at))
		a := dagda.Label_H_Align(data[at + 4])
		if p <= last || p >= count || (a != .Center && a != .Right) { return f, .Corrupt }
		if _, e := append(&f.aligns, dagda.Text_Paragraph_Align{p, a}); e != nil { return f, .Alloc_Failed }
		last = p
		at += 5
	}
	return
}
