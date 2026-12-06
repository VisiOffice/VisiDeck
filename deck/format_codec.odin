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

// parse checks these tables even when its caller only inspects the document
// (for example, before offering a recovery copy). No allocation is needed.
validate_format :: proc(data: []u8, text: string) -> Codec_Error {
	if len(data) == 0 { return .None }
	at, boundary, previous_end := 8, 0, -1
	previous_style: u8
	it := utf8.decode_grapheme_iterator_make(text)
	for _ in 0 ..< get_u32(data, 0) {
		start, end := int(get_u32(data, at)), int(get_u32(data, at + 4))
		flags := data[at + 8]
		if start < 0 || start >= end || end > len(text) || flags == 0 || flags > 7 { return .Corrupt }
		if start < previous_end || (start == previous_end && flags == previous_style) { return .Corrupt }
		for edge in ([2]int{start, end}) {
			for boundary < edge {
				cluster, _, ok := utf8.decode_grapheme_iterate(&it)
				if !ok { return .Corrupt }
				boundary += len(cluster)
			}
			if boundary != edge { return .Corrupt }
		}
		previous_end, previous_style = end, flags
		at += 9
	}
	paragraph_count := paragraph_at(text, len(text)) + 1
	last := -1
	for _ in 0 ..< get_u32(data, 4) {
		index := int(get_u32(data, at))
		align := dagda.Label_H_Align(data[at + 4])
		if index <= last || index >= paragraph_count || (align != .Center && align != .Right) { return .Corrupt }
		last = index
		at += 5
	}
	return .None
}

read_format :: proc(data: []u8, alloc: mem.Allocator) -> (f: Formatting, err: Codec_Error) {
	if len(data) == 0 { return }
	defer if err != .None { free_format(f); f = {} }
	f.runs.allocator, f.aligns.allocator = alloc, alloc
	at := 8
	for _ in 0 ..< get_u32(data, 0) {
		start, end := int(get_u32(data, at)), int(get_u32(data, at + 4))
		if !add_run(&f, start, end, data[at + 8]) { return f, .Alloc_Failed }
		at += 9
	}
	for _ in 0 ..< get_u32(data, 4) {
		entry := dagda.Text_Paragraph_Align{int(get_u32(data, at)), dagda.Label_H_Align(data[at + 4])}
		if _, e := append(&f.aligns, entry); e != nil { return f, .Alloc_Failed }
		at += 5
	}
	return
}
