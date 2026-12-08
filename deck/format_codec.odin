package deck

import "core:mem"
import "core:unicode/utf8"
import "dagda:dagda"

// v7 uses bit 31 of the bounded shape count to mark a formatted slide.
// Following its shapes are title, body and notes tables. Each starts with
// two u32 counts, then (start:u32,end:u32,flags:u8) and (paragraph:u32,align:u8).
// v9 extends each nine-byte run with family:u8, size:u16 and ink:u32.
FORMAT_PRESENT :: u32(1 << 31)

slide_format_size :: proc(s: ^Slide) -> u64 {
	total: u64
	for f in ([3]^Field{title_field(s), body_field(s), &s.notes}) {
		total += u64(len(f.format.runs)) * RUN_BYTES + u64(len(f.format.aligns)) * 5
	}
	return total == 0 ? 0 : total + 24
}

write_format :: proc(dst: []u8, at: int, f: Formatting) -> int {
	i := put_u32(dst, at, u32(len(f.runs)))
	i = put_u32(dst, i, u32(len(f.aligns)))
	for r in f.runs {
		i = put_u32(dst, i, u32(r.start))
		i = put_u32(dst, i, u32(r.end))
		dst[i], dst[i+1] = r.style.bits, r.style.family
		dst[i+2], dst[i+3] = u8(r.style.size), u8(r.style.size>>8)
		i = put_u32(dst, i+4, r.style.ink)
	}
	for a in f.aligns {
		i = put_u32(dst, i, u32(a.paragraph))
		dst[i] = u8(a.align)
		i += 1
	}
	return i
}

RUN_BYTES :: 16
run_bytes :: proc(version: u32) -> int { return version >= 9 ? RUN_BYTES : 9 }

read_character :: proc(data: []u8, at: int, version: u32) -> Character {
	if version < 9 {
		b := data[at+8]
		return {bits = b, bits_mask = b}
	}
	b := data[at+8]
	return {
		bits      = b,
		bits_mask = b,
		family    = data[at+9],
		size      = u16(data[at+10]) | u16(data[at+11])<<8,
		ink       = get_u32(data, at+12),
	}
}

format_end :: proc(data: []u8, at: int, version: u32) -> (int, bool) {
	if len(data) - at < 8 { return at, false }
	n := 8 + u64(get_u32(data, at)) * u64(run_bytes(version)) + u64(get_u32(data, at + 4)) * 5
	if n > u64(len(data) - at) { return at, false }
	return at + int(n), true
}

// parse checks these tables even when its caller only inspects the document
// (for example, before offering a recovery copy). No allocation is needed.
validate_format :: proc(data: []u8, text: string, version:u32, families:u8) -> Codec_Error {
	if len(data) == 0 { return .None }
	at, boundary, previous_end := 8, 0, -1
	previous_style: Character
	it := utf8.decode_grapheme_iterator_make(text)
	for _ in 0 ..< get_u32(data, 0) {
		start, end := int(get_u32(data, at)), int(get_u32(data, at + 4))
		flags := read_character(data,at,version)
		valid_legacy := flags.bits <= 7 && flags.family <= families && flags.size <= 40000 && (flags.ink == 0 || flags.ink>>24 == 1)
		if start < 0 || start >= end || end > len(text) || flags == {} || !valid_legacy { return .Corrupt }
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
		at += run_bytes(version)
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

read_format :: proc(data: []u8, alloc: mem.Allocator, version:u32) -> (f: Formatting, err: Codec_Error) {
	if len(data) == 0 { return }
	defer if err != .None { free_format(f); f = {} }
	f.runs.allocator, f.aligns.allocator, f.paragraphs.allocator = alloc, alloc, alloc
	at := 8
	for _ in 0 ..< get_u32(data, 0) {
		start, end := int(get_u32(data, at)), int(get_u32(data, at + 4))
		if !add_character(&f, start, end, read_character(data,at,version)) { return f, .Alloc_Failed }
		at += run_bytes(version)
	}
	for _ in 0 ..< get_u32(data, 4) {
		if !add_alignment(&f, int(get_u32(data, at)), dagda.Label_H_Align(data[at + 4])) { return f, .Alloc_Failed }
		at += 5
	}
	return
}
