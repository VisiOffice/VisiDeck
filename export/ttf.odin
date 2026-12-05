// Pure-Odin TrueType (.ttf) parser and subsetter for headless PDF export.
// Reads table metrics and glyph outlines from a TrueType SFNT file in memory
// and emits a minimal valid TrueType subset containing only the glyphs used
// by a deck (plus any composite glyph components they reference).
package export

import "core:fmt"
import "core:hash"
import "core:mem"
import "core:slice"
import "core:strings"

TTF_Table_Ref :: struct {
	offset: u32,
	length: u32,
	found:  bool,
}

TTF_Font :: struct {
	data:                []u8,
	units_per_em:        u16,
	x_min:               i16,
	y_min:               i16,
	x_max:               i16,
	y_max:               i16,
	index_to_loc_format: i16,
	ascender:            i16,
	descender:           i16,
	line_gap:            i16,
	cap_height:          i16,
	italic_angle:        f32,
	num_h_metrics:       u16,
	num_glyphs:          u16,
	cmap_fmt4_off:       u32,
	cmap_fmt4_len:       u32,
	cmap_fmt12_off:      u32,
	cmap_fmt12_len:      u32,
	ps_name_buf:         [64]u8,
	ps_name_len:         int,

	tbl_head:            TTF_Table_Ref,
	tbl_hhea:            TTF_Table_Ref,
	tbl_maxp:            TTF_Table_Ref,
	tbl_hmtx:            TTF_Table_Ref,
	tbl_loca:            TTF_Table_Ref,
	tbl_glyf:            TTF_Table_Ref,
	tbl_cmap:            TTF_Table_Ref,
	tbl_os2:             TTF_Table_Ref,
	tbl_name:            TTF_Table_Ref,
	tbl_post:            TTF_Table_Ref,
	tbl_cvt:             TTF_Table_Ref,
	tbl_fpgm:            TTF_Table_Ref,
	tbl_prep:            TTF_Table_Ref,
}

Subset_Glyph :: struct {
	subset_gid: u16,
	source_gid: u16,
	advance:    u16,
	lsb:        i16,
	has_rune:   bool,
	ch:         rune,
}

Subset_Font :: struct {
	allocator:    mem.Allocator,
	ttf_bytes:    []u8,
	tag:          [6]u8,
	base_name:    string,
	units_per_em: u16,
	x_min:        i16,
	y_min:        i16,
	x_max:        i16,
	y_max:        i16,
	ascender:     i16,
	descender:    i16,
	cap_height:   i16,
	italic_angle: f32,
	glyphs:       []Subset_Glyph,
	rune_to_gid:  map[rune]u16,
}

subset_font_destroy :: proc(sf: ^Subset_Font) {
	delete(sf.ttf_bytes, sf.allocator)
	delete(sf.base_name, sf.allocator)
	delete(sf.glyphs, sf.allocator)
	delete(sf.rune_to_gid)
	sf^ = {}
}

@(private = "file")
be_u16 :: proc(data: []u8, at: int) -> u16 {
	return (u16(data[at]) << 8) | u16(data[at + 1])
}

@(private = "file")
be_i16 :: proc(data: []u8, at: int) -> i16 {
	return i16(be_u16(data, at))
}

@(private = "file")
be_u32 :: proc(data: []u8, at: int) -> u32 {
	return (u32(data[at]) << 24) |
		(u32(data[at + 1]) << 16) |
		(u32(data[at + 2]) << 8) |
		u32(data[at + 3])
}

@(private = "file")
be_i32 :: proc(data: []u8, at: int) -> i32 {
	return i32(be_u32(data, at))
}

@(private = "file")
put_be_u16 :: proc(dst: []u8, at: int, v: u16) {
	dst[at] = u8(v >> 8)
	dst[at + 1] = u8(v)
}

@(private = "file")
put_be_u32 :: proc(dst: []u8, at: int, v: u32) {
	dst[at] = u8(v >> 24)
	dst[at + 1] = u8(v >> 16)
	dst[at + 2] = u8(v >> 8)
	dst[at + 3] = u8(v)
}

@(private = "file")
append_be_u16 :: proc(buf: ^[dynamic]u8, v: u16) {
	append(buf, u8(v >> 8), u8(v))
}

@(private = "file")
append_be_u32 :: proc(buf: ^[dynamic]u8, v: u32) {
	append(buf, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

@(private = "file")
table_slice :: proc(data: []u8, ref: TTF_Table_Ref) -> ([]u8, bool) {
	if !ref.found {
		return nil, false
	}
	end := u64(ref.offset) + u64(ref.length)
	if end > u64(len(data)) {
		return nil, false
	}
	return data[ref.offset:][:ref.length], true
}

@(private = "file")
extract_ps_name :: proc(f: ^TTF_Font) {
	tbl, ok := table_slice(f.data, f.tbl_name)
	if !ok || len(tbl) < 6 {
		return
	}
	count := int(be_u16(tbl, 2))
	str_off := int(be_u16(tbl, 4))
	if 6 + count * 12 > len(tbl) || str_off > len(tbl) {
		return
	}

	write_sanitized :: proc(f: ^TTF_Font, raw: []u8, utf16be: bool) -> bool {
		n := 0
		if utf16be {
			for i := 0; i + 1 < len(raw) && n < len(f.ps_name_buf); i += 2 {
				ch := be_u16(raw, i)
				if ch >= '!' && ch <= '~' && ch != '/' && ch != '(' && ch != ')' && ch != '<' && ch != '>' && ch != '[' && ch != ']' && ch != '%' && ch != '#' {
					f.ps_name_buf[n] = u8(ch)
					n += 1
				}
			}
		} else {
			for b in raw {
				if n >= len(f.ps_name_buf) {
					break
				}
				if b >= '!' && b <= '~' && b != '/' && b != '(' && b != ')' && b != '<' && b != '>' && b != '[' && b != ']' && b != '%' && b != '#' {
					f.ps_name_buf[n] = b
					n += 1
				}
			}
		}
		if n > 0 {
			f.ps_name_len = n
			return true
		}
		return false
	}

	// Pass 1: Windows Unicode BMP (platform 3, encoding 1), nameID 6 (PostScript name).
	for i in 0 ..< count {
		rec := 6 + i * 12
		plat := be_u16(tbl, rec)
		enc := be_u16(tbl, rec + 2)
		name_id := be_u16(tbl, rec + 6)
		length := int(be_u16(tbl, rec + 8))
		off := str_off + int(be_u16(tbl, rec + 10))
		if name_id == 6 && plat == 3 && (enc == 1 || enc == 10) && off + length <= len(tbl) {
			if write_sanitized(f, tbl[off:][:length], true) {
				return
			}
		}
	}
	// Pass 2: Mac Roman (platform 1, encoding 0), nameID 6.
	for i in 0 ..< count {
		rec := 6 + i * 12
		plat := be_u16(tbl, rec)
		enc := be_u16(tbl, rec + 2)
		name_id := be_u16(tbl, rec + 6)
		length := int(be_u16(tbl, rec + 8))
		off := str_off + int(be_u16(tbl, rec + 10))
		if name_id == 6 && plat == 1 && enc == 0 && off + length <= len(tbl) {
			if write_sanitized(f, tbl[off:][:length], false) {
				return
			}
		}
	}
}

ttf_ps_name :: proc(f: ^TTF_Font) -> string {
	if f.ps_name_len > 0 {
		return string(f.ps_name_buf[:f.ps_name_len])
	}
	return "VisiDeckSans"
}

// ttf_parse validates a TrueType SFNT byte slice and populates table references
// and font metrics. The returned TTF_Font borrows data.
ttf_parse :: proc(data: []u8) -> (f: TTF_Font, ok: bool) {
	if len(data) < 12 {
		return {}, false
	}
	sfnt := be_u32(data, 0)
	if sfnt != 0x00010000 && sfnt != 0x74727565 { // 0x00010000 or 'true'
		return {}, false
	}
	num_tables := int(be_u16(data, 4))
	if num_tables <= 0 || 12 + num_tables * 16 > len(data) {
		return {}, false
	}
	f.data = data

	for i in 0 ..< num_tables {
		rec := 12 + i * 16
		tag := string(data[rec:][:4])
		off := be_u32(data, rec + 8)
		length := be_u32(data, rec + 12)
		if u64(off) + u64(length) > u64(len(data)) {
			return {}, false
		}
		ref := TTF_Table_Ref{offset = off, length = length, found = true}
		switch tag {
		case "head": f.tbl_head = ref
		case "hhea": f.tbl_hhea = ref
		case "maxp": f.tbl_maxp = ref
		case "hmtx": f.tbl_hmtx = ref
		case "loca": f.tbl_loca = ref
		case "glyf": f.tbl_glyf = ref
		case "cmap": f.tbl_cmap = ref
		case "OS/2": f.tbl_os2 = ref
		case "name": f.tbl_name = ref
		case "post": f.tbl_post = ref
		case "cvt ": f.tbl_cvt = ref
		case "fpgm": f.tbl_fpgm = ref
		case "prep": f.tbl_prep = ref
		}
	}

	head, head_ok := table_slice(data, f.tbl_head)
	hhea, hhea_ok := table_slice(data, f.tbl_hhea)
	maxp, maxp_ok := table_slice(data, f.tbl_maxp)
	hmtx, hmtx_ok := table_slice(data, f.tbl_hmtx)
	loca, loca_ok := table_slice(data, f.tbl_loca)
	_, glyf_ok := table_slice(data, f.tbl_glyf)
	cmap, cmap_ok := table_slice(data, f.tbl_cmap)
	if !head_ok || !hhea_ok || !maxp_ok || !hmtx_ok || !loca_ok || !glyf_ok || !cmap_ok {
		return {}, false
	}
	if len(head) < 54 || len(hhea) < 36 || len(maxp) < 6 || len(cmap) < 4 {
		return {}, false
	}

	f.units_per_em = be_u16(head, 18)
	if f.units_per_em == 0 {
		return {}, false
	}
	f.x_min = be_i16(head, 36)
	f.y_min = be_i16(head, 38)
	f.x_max = be_i16(head, 40)
	f.y_max = be_i16(head, 42)
	f.index_to_loc_format = be_i16(head, 50)
	if f.index_to_loc_format != 0 && f.index_to_loc_format != 1 {
		return {}, false
	}

	f.ascender = be_i16(hhea, 4)
	f.descender = be_i16(hhea, 6)
	f.line_gap = be_i16(hhea, 8)
	f.num_h_metrics = be_u16(hhea, 34)
	f.num_glyphs = be_u16(maxp, 4)
	if f.num_glyphs == 0 || f.num_h_metrics == 0 || f.num_h_metrics > f.num_glyphs {
		return {}, false
	}
	min_hmtx := int(f.num_h_metrics) * 4 + int(f.num_glyphs - f.num_h_metrics) * 2
	if len(hmtx) < min_hmtx {
		return {}, false
	}
	min_loca := (int(f.num_glyphs) + 1) * (f.index_to_loc_format == 0 ? 2 : 4)
	if len(loca) < min_loca {
		return {}, false
	}

	f.cap_height = i16(f32(f.ascender) * 0.72)
	if os2, os2_ok := table_slice(data, f.tbl_os2); os2_ok && len(os2) >= 90 {
		if be_u16(os2, 0) >= 2 {
			ch := be_i16(os2, 88)
			if ch > 0 {
				f.cap_height = ch
			}
		}
	}
	if post, post_ok := table_slice(data, f.tbl_post); post_ok && len(post) >= 8 {
		f.italic_angle = f32(be_i32(post, 4)) / 65536.0
	}
	extract_ps_name(&f)

	// Locate best Unicode cmap subtables (Format 12 and Format 4).
	num_sub := int(be_u16(cmap, 2))
	if 4 + num_sub * 8 > len(cmap) {
		return {}, false
	}
	for i in 0 ..< num_sub {
		rec := 4 + i * 8
		plat := be_u16(cmap, rec)
		enc := be_u16(cmap, rec + 2)
		sub_off := be_u32(cmap, rec + 4)
		if u64(sub_off) + 4 > u64(len(cmap)) {
			continue
		}
		is_unicode := (plat == 3 && (enc == 1 || enc == 10)) || (plat == 0)
		if !is_unicode {
			continue
		}
		fmt_id := be_u16(cmap, int(sub_off))
		if fmt_id == 12 && u64(sub_off) + 16 <= u64(len(cmap)) {
			sub_len := be_u32(cmap, int(sub_off) + 4)
			if u64(sub_off) + u64(sub_len) <= u64(len(cmap)) {
				if f.cmap_fmt12_len == 0 || plat == 3 {
					f.cmap_fmt12_off = f.tbl_cmap.offset + sub_off
					f.cmap_fmt12_len = sub_len
				}
			}
		} else if fmt_id == 4 && u64(sub_off) + 14 <= u64(len(cmap)) {
			sub_len := u32(be_u16(cmap, int(sub_off) + 2))
			if u64(sub_off) + u64(sub_len) <= u64(len(cmap)) {
				if f.cmap_fmt4_len == 0 || plat == 3 {
					f.cmap_fmt4_off = f.tbl_cmap.offset + sub_off
					f.cmap_fmt4_len = sub_len
				}
			}
		}
	}
	if f.cmap_fmt4_len == 0 && f.cmap_fmt12_len == 0 {
		return {}, false
	}
	return f, true
}

ttf_lookup_glyph :: proc(f: ^TTF_Font, ch: rune) -> u16 {
	cp := u32(ch)
	if f.cmap_fmt12_len >= 16 {
		sub := f.data[f.cmap_fmt12_off:][:f.cmap_fmt12_len]
		n_groups := int(be_u32(sub, 12))
		if 16 + n_groups * 12 <= len(sub) {
			lo, hi := 0, n_groups - 1
			for lo <= hi {
				mid := (lo + hi) / 2
				rec := 16 + mid * 12
				start_cp := be_u32(sub, rec)
				end_cp := be_u32(sub, rec + 4)
				if cp < start_cp {
					hi = mid - 1
				} else if cp > end_cp {
					lo = mid + 1
				} else {
					start_gid := be_u32(sub, rec + 8)
					gid := start_gid + (cp - start_cp)
					if gid < u32(f.num_glyphs) {
						return u16(gid)
					}
					return 0
				}
			}
		}
	}
	if f.cmap_fmt4_len >= 14 && cp <= 0xFFFF {
		sub := f.data[f.cmap_fmt4_off:][:f.cmap_fmt4_len]
		seg_count := int(be_u16(sub, 6)) / 2
		end_off := 14
		start_off := end_off + seg_count * 2 + 2
		delta_off := start_off + seg_count * 2
		range_off := delta_off + seg_count * 2
		if range_off + seg_count * 2 > len(sub) {
			return 0
		}
		lo, hi := 0, seg_count - 1
		for lo <= hi {
			mid := (lo + hi) / 2
			end_code := u32(be_u16(sub, end_off + mid * 2))
			if cp > end_code {
				lo = mid + 1
			} else {
				start_code := u32(be_u16(sub, start_off + mid * 2))
				if cp < start_code {
					hi = mid - 1
				} else {
					ro := int(be_u16(sub, range_off + mid * 2))
					gid: u16
					if ro == 0 {
						delta := be_u16(sub, delta_off + mid * 2)
						gid = u16((cp + u32(delta)) & 0xFFFF)
					} else {
						idx_pos := range_off + mid * 2 + ro + int(cp - start_code) * 2
						if idx_pos + 2 > len(sub) {
							return 0
						}
						gid = be_u16(sub, idx_pos)
						if gid != 0 {
							delta := be_u16(sub, delta_off + mid * 2)
							gid = u16((u32(gid) + u32(delta)) & 0xFFFF)
						}
					}
					if gid < f.num_glyphs {
						return gid
					}
					return 0
				}
			}
		}
	}
	return 0
}

ttf_hmetric :: proc(f: ^TTF_Font, gid: u16) -> (advance: u16, lsb: i16) {
	hmtx, ok := table_slice(f.data, f.tbl_hmtx)
	if !ok || gid >= f.num_glyphs {
		return f.units_per_em / 2, 0
	}
	if gid < f.num_h_metrics {
		at := int(gid) * 4
		return be_u16(hmtx, at), be_i16(hmtx, at + 2)
	}
	last_adv := be_u16(hmtx, int(f.num_h_metrics - 1) * 4)
	lsb_at := int(f.num_h_metrics) * 4 + int(gid - f.num_h_metrics) * 2
	return last_adv, be_i16(hmtx, lsb_at)
}

ttf_advance_width :: proc(f: ^TTF_Font, gid: u16) -> u16 {
	adv, _ := ttf_hmetric(f, gid)
	return adv
}

@(private = "file")
ttf_glyph_bytes :: proc(f: ^TTF_Font, gid: u16) -> ([]u8, bool) {
	if gid >= f.num_glyphs {
		return nil, false
	}
	loca, loca_ok := table_slice(f.data, f.tbl_loca)
	glyf, glyf_ok := table_slice(f.data, f.tbl_glyf)
	if !loca_ok || !glyf_ok {
		return nil, false
	}
	off0, off1: u32
	if f.index_to_loc_format == 0 {
		off0 = u32(be_u16(loca, int(gid) * 2)) * 2
		off1 = u32(be_u16(loca, (int(gid) + 1) * 2)) * 2
	} else {
		off0 = be_u32(loca, int(gid) * 4)
		off1 = be_u32(loca, (int(gid) + 1) * 4)
	}
	if off0 > off1 || u64(off1) > u64(len(glyf)) {
		return nil, false
	}
	return glyf[off0:off1], true
}

@(private = "file")
ttf_table_checksum :: proc(bytes: []u8) -> u32 {
	sum: u32 = 0
	i := 0
	for i + 4 <= len(bytes) {
		sum += be_u32(bytes, i)
		i += 4
	}
	if i < len(bytes) {
		tail: [4]u8
		copy(tail[:], bytes[i:])
		sum += be_u32(tail[:], 0)
	}
	return sum
}

@(private = "file")
build_subset_cmap :: proc(glyphs: []Subset_Glyph, allocator := context.allocator) -> []u8 {
	Entry :: struct {
		cp:  u32,
		gid: u16,
	}
	entries := make([dynamic]Entry, 0, len(glyphs), allocator)
	defer delete(entries)
	for g in glyphs {
		if g.has_rune {
			append(&entries, Entry{cp = u32(g.ch), gid = g.subset_gid})
		}
	}
	slice.sort_by(entries[:], proc(a, b: Entry) -> bool {
		return a.cp < b.cp
	})

	// Build Format 12 subtable (covers all Unicode planes cleanly and compactly).
	Group :: struct {
		start_cp:  u32,
		end_cp:    u32,
		start_gid: u32,
	}
	groups := make([dynamic]Group, 0, len(entries), allocator)
	defer delete(groups)
	for e in entries {
		if len(groups) > 0 {
			last := &groups[len(groups) - 1]
			if e.cp == last.end_cp + 1 && u32(e.gid) == last.start_gid + (e.cp - last.start_cp) {
				last.end_cp = e.cp
				continue
			}
		}
		append(&groups, Group{start_cp = e.cp, end_cp = e.cp, start_gid = u32(e.gid)})
	}

	// Build Format 4 subtable for BMP entries (required by older PDF consumers).
	bmp_groups := make([dynamic]Group, 0, len(groups), allocator)
	defer delete(bmp_groups)
	for g in groups {
		if g.start_cp <= 0xFFFF {
			end_cp := min(g.end_cp, 0xFFFF)
			append(&bmp_groups, Group{start_cp = g.start_cp, end_cp = end_cp, start_gid = g.start_gid})
		}
	}
	// Format 4 requires a terminating 0xFFFF segment.
	append(&bmp_groups, Group{start_cp = 0xFFFF, end_cp = 0xFFFF, start_gid = 0})

	fmt4 := make([dynamic]u8, 0, 16 + len(bmp_groups) * 8, allocator)
	defer delete(fmt4)
	seg_count := u16(len(bmp_groups))
	seg_count_x2 := seg_count * 2
	search_range := u16(2)
	entry_selector := u16(0)
	for search_range * 2 <= seg_count_x2 {
		search_range *= 2
		entry_selector += 1
	}
	range_shift := seg_count_x2 - search_range
	fmt4_len := u16(16 + int(seg_count) * 8)

	append_be_u16(&fmt4, 4) // format
	append_be_u16(&fmt4, fmt4_len)
	append_be_u16(&fmt4, 0) // language
	append_be_u16(&fmt4, seg_count_x2)
	append_be_u16(&fmt4, search_range)
	append_be_u16(&fmt4, entry_selector)
	append_be_u16(&fmt4, range_shift)
	for g in bmp_groups {
		append_be_u16(&fmt4, u16(g.end_cp))
	}
	append_be_u16(&fmt4, 0) // reservedPad
	for g in bmp_groups {
		append_be_u16(&fmt4, u16(g.start_cp))
	}
	for g, idx in bmp_groups {
		if idx == len(bmp_groups) - 1 {
			append_be_u16(&fmt4, 1) // 0xFFFF + 1 == 0 mod 65536
		} else {
			delta := u16((i32(g.start_gid) - i32(g.start_cp)) & 0xFFFF)
			append_be_u16(&fmt4, delta)
		}
	}
	for _ in bmp_groups {
		append_be_u16(&fmt4, 0) // idRangeOffset = 0 (direct delta)
	}

	// Format 12 subtable.
	fmt12 := make([dynamic]u8, 0, 16 + len(groups) * 12, allocator)
	defer delete(fmt12)
	fmt12_len := u32(16 + len(groups) * 12)
	append_be_u16(&fmt12, 12)
	append_be_u16(&fmt12, 0)
	append_be_u32(&fmt12, fmt12_len)
	append_be_u32(&fmt12, 0) // language
	append_be_u32(&fmt12, u32(len(groups)))
	for g in groups {
		append_be_u32(&fmt12, g.start_cp)
		append_be_u32(&fmt12, g.end_cp)
		append_be_u32(&fmt12, g.start_gid)
	}

	// Assemble cmap table with 2 encoding records: (3, 1 -> fmt4) and (3, 10 -> fmt12).
	out := make([dynamic]u8, 0, 4 + 16 + len(fmt4) + len(fmt12), allocator)
	append_be_u16(&out, 0) // version
	append_be_u16(&out, 2) // numTables
	fmt4_off := u32(4 + 16)
	fmt12_off := fmt4_off + u32(len(fmt4))
	// Record 0: platform 3, encoding 1 (Windows Unicode BMP)
	append_be_u16(&out, 3)
	append_be_u16(&out, 1)
	append_be_u32(&out, fmt4_off)
	// Record 1: platform 3, encoding 10 (Windows Unicode full)
	append_be_u16(&out, 3)
	append_be_u16(&out, 10)
	append_be_u32(&out, fmt12_off)
	append(&out, ..fmt4[:])
	append(&out, ..fmt12[:])
	return out[:]
}

// ttf_build_subset builds a minimal valid TrueType font containing only the
// glyphs needed for used_runes (plus any composite glyph components and any
// fallback_unmapped runes assigned distinct .notdef-outline GIDs so ToUnicode
// preserves every codepoint for text extraction).
ttf_build_subset :: proc(
	f: ^TTF_Font,
	used_runes: []rune,
	fallback_unmapped: []rune = nil,
	allocator := context.allocator,
) -> (sf: Subset_Font, ok: bool) {
	sf.allocator = allocator
	sf.units_per_em = f.units_per_em
	sf.x_min = f.x_min
	sf.y_min = f.y_min
	sf.x_max = f.x_max
	sf.y_max = f.y_max
	sf.ascender = f.ascender
	sf.descender = f.descender
	sf.cap_height = f.cap_height
	sf.italic_angle = f.italic_angle
	sf.rune_to_gid = make(map[rune]u16, len(used_runes) + len(fallback_unmapped) + 8, allocator)

	glyphs := make([dynamic]Subset_Glyph, 0, len(used_runes) + len(fallback_unmapped) + 16, allocator)
	defer {
		if !ok {
			delete(glyphs)
			subset_font_destroy(&sf)
		}
	}

	// Track source GID -> subset GID for real font glyphs (so composite components share GIDs).
	src_to_sub := make(map[u16]u16, len(used_runes) + 16, allocator)
	defer delete(src_to_sub)

	// GID 0 is always .notdef (source GID 0).
	adv0, lsb0 := ttf_hmetric(f, 0)
	append(&glyphs, Subset_Glyph{subset_gid = 0, source_gid = 0, advance = adv0, lsb = lsb0})
	src_to_sub[0] = 0

	// 1. Add all used runes mapped in this font.
	for ch in used_runes {
		if ch in sf.rune_to_gid {
			continue
		}
		src_gid := ttf_lookup_glyph(f, ch)
		if src_gid == 0 {
			continue
		}
		if existing, found := src_to_sub[src_gid]; found {
			// Two distinct codepoints sharing one source glyph still need distinct
			// subset GIDs so ToUnicode maps each back to its exact codepoint.
			if glyphs[existing].has_rune && glyphs[existing].ch != ch {
				sub_gid := u16(len(glyphs))
				adv, lsb := ttf_hmetric(f, src_gid)
				append(&glyphs, Subset_Glyph{
					subset_gid = sub_gid,
					source_gid = src_gid,
					advance    = adv,
					lsb        = lsb,
					has_rune   = true,
					ch         = ch,
				})
				sf.rune_to_gid[ch] = sub_gid
			} else {
				glyphs[existing].has_rune = true
				glyphs[existing].ch = ch
				sf.rune_to_gid[ch] = existing
			}
			continue
		}
		sub_gid := u16(len(glyphs))
		adv, lsb := ttf_hmetric(f, src_gid)
		append(&glyphs, Subset_Glyph{
			subset_gid = sub_gid,
			source_gid = src_gid,
			advance    = adv,
			lsb        = lsb,
			has_rune   = true,
			ch         = ch,
		})
		src_to_sub[src_gid] = sub_gid
		sf.rune_to_gid[ch] = sub_gid
	}

	// 2. Add any unmapped fallback runes as distinct subset GIDs copying .notdef's outline
	//    so each unmapped codepoint gets an exact 1:1 ToUnicode entry.
	for ch in fallback_unmapped {
		if ch in sf.rune_to_gid {
			continue
		}
		sub_gid := u16(len(glyphs))
		append(&glyphs, Subset_Glyph{
			subset_gid = sub_gid,
			source_gid = 0,
			advance    = adv0,
			lsb        = lsb0,
			has_rune   = true,
			ch         = ch,
		})
		sf.rune_to_gid[ch] = sub_gid
	}

	// 3. Breadth-first closure over composite glyphs: include all component source GIDs
	//    and build the subset glyf + loca tables with rewritten component GIDs.
	glyf_out := make([dynamic]u8, 0, len(glyphs) * 64, allocator)
	defer delete(glyf_out)
	loca_offsets := make([dynamic]u32, 0, len(glyphs) + 1, allocator)
	defer delete(loca_offsets)

	for idx := 0; idx < len(glyphs); idx += 1 {
		append(&loca_offsets, u32(len(glyf_out)))
		src_gid := glyphs[idx].source_gid
		raw, raw_ok := ttf_glyph_bytes(f, src_gid)
		if !raw_ok {
			return {}, false
		}
		if len(raw) == 0 {
			continue
		}
		start := len(glyf_out)
		append(&glyf_out, ..raw)
		if len(raw) >= 10 && be_i16(raw, 0) < 0 {
			// Composite glyph: rewrite each component's source GID to its subset GID.
			pos := 10
			for pos + 4 <= len(raw) {
				flags := be_u16(raw, pos)
				comp_src := be_u16(raw, pos + 2)
				comp_sub, mapped := src_to_sub[comp_src]
				if !mapped {
					comp_sub = u16(len(glyphs))
					adv, lsb := ttf_hmetric(f, comp_src)
					append(&glyphs, Subset_Glyph{
						subset_gid = comp_sub,
						source_gid = comp_src,
						advance    = adv,
						lsb        = lsb,
					})
					src_to_sub[comp_src] = comp_sub
				}
				put_be_u16(glyf_out[:], start + pos + 2, comp_sub)
				pos += 4
				pos += (flags & 0x0001) != 0 ? 4 : 2 // ARG_1_AND_2_ARE_WORDS
				if (flags & 0x0008) != 0 { // WE_HAVE_A_SCALE
					pos += 2
				} else if (flags & 0x0040) != 0 { // WE_HAVE_AN_X_AND_Y_SCALE
					pos += 4
				} else if (flags & 0x0080) != 0 { // WE_HAVE_A_TWO_BY_TWO
					pos += 8
				}
				if (flags & 0x0020) == 0 { // MORE_COMPONENTS
					break
				}
			}
		}
		// 4-byte align each glyph entry in glyf for clean loca offsets.
		for len(glyf_out) % 4 != 0 {
			append(&glyf_out, 0)
		}
	}
	append(&loca_offsets, u32(len(glyf_out)))
	// PDF consumers reject a zero-length glyf table; add 4 zero bytes if all glyphs were empty.
	if len(glyf_out) == 0 {
		append(&glyf_out, 0, 0, 0, 0)
	}

	num_sub := u16(len(glyphs))

	// Build head (54 bytes), hhea (36 bytes), maxp, hmtx, loca, post (32 bytes), cmap.
	src_head, _ := table_slice(f.data, f.tbl_head)
	head_out := make([]u8, len(src_head), allocator)
	defer delete(head_out)
	copy(head_out, src_head)
	put_be_u32(head_out, 8, 0) // checkSumAdjustment zeroed before whole-font checksum
	put_be_u16(head_out, 50, 1) // indexToLocFormat = 1 (32-bit loca)

	src_hhea, _ := table_slice(f.data, f.tbl_hhea)
	hhea_out := make([]u8, len(src_hhea), allocator)
	defer delete(hhea_out)
	copy(hhea_out, src_hhea)
	put_be_u16(hhea_out, 34, num_sub) // numberOfHMetrics

	src_maxp, _ := table_slice(f.data, f.tbl_maxp)
	maxp_out := make([]u8, len(src_maxp), allocator)
	defer delete(maxp_out)
	copy(maxp_out, src_maxp)
	put_be_u16(maxp_out, 4, num_sub) // numGlyphs

	hmtx_out := make([]u8, int(num_sub) * 4, allocator)
	defer delete(hmtx_out)
	for g, i in glyphs {
		put_be_u16(hmtx_out, i * 4, g.advance)
		put_be_u16(hmtx_out, i * 4 + 2, u16(g.lsb))
	}

	loca_out := make([]u8, len(loca_offsets) * 4, allocator)
	defer delete(loca_out)
	for off, i in loca_offsets {
		put_be_u32(loca_out, i * 4, off)
	}

	post_out := make([]u8, 32, allocator)
	defer delete(post_out)
	put_be_u32(post_out, 0, 0x00030000) // Format 3.0 (no glyph names)
	if src_post, post_ok := table_slice(f.data, f.tbl_post); post_ok && len(src_post) >= 32 {
		copy(post_out[4:32], src_post[4:32])
	}

	cmap_out := build_subset_cmap(glyphs[:], allocator)
	defer delete(cmap_out)

	Table_Entry :: struct {
		tag:  string,
		data: []u8,
	}
	tables := make([dynamic]Table_Entry, 0, 12, allocator)
	defer delete(tables)
	append(&tables,
		Table_Entry{"cmap", cmap_out},
		Table_Entry{"glyf", glyf_out[:]},
		Table_Entry{"head", head_out},
		Table_Entry{"hhea", hhea_out},
		Table_Entry{"hmtx", hmtx_out},
		Table_Entry{"loca", loca_out},
		Table_Entry{"maxp", maxp_out},
		Table_Entry{"post", post_out},
	)
	if os2, os2_ok := table_slice(f.data, f.tbl_os2); os2_ok {
		append(&tables, Table_Entry{"OS/2", os2})
	}
	if cvt, cvt_ok := table_slice(f.data, f.tbl_cvt); cvt_ok {
		append(&tables, Table_Entry{"cvt ", cvt})
	}
	if fpgm, fpgm_ok := table_slice(f.data, f.tbl_fpgm); fpgm_ok {
		append(&tables, Table_Entry{"fpgm", fpgm})
	}
	if prep, prep_ok := table_slice(f.data, f.tbl_prep); prep_ok {
		append(&tables, Table_Entry{"prep", prep})
	}
	slice.sort_by(tables[:], proc(a, b: Table_Entry) -> bool {
		return a.tag < b.tag
	})

	// Compute total SFNT size and write offset table + table records + padded tables.
	n_tables := u16(len(tables))
	dir_size := 12 + int(n_tables) * 16
	total_size := dir_size
	for tbl in tables {
		total_size += (len(tbl.data) + 3) & ~int(3)
	}
	ttf_buf := make([]u8, total_size, allocator)
	put_be_u32(ttf_buf, 0, 0x00010000)
	put_be_u16(ttf_buf, 4, n_tables)
	sr := u16(16)
	es := u16(0)
	for sr * 2 <= n_tables * 16 {
		sr *= 2
		es += 1
	}
	put_be_u16(ttf_buf, 6, sr)
	put_be_u16(ttf_buf, 8, es)
	put_be_u16(ttf_buf, 10, n_tables * 16 - sr)

	head_file_off := 0
	cursor := dir_size
	for tbl, i in tables {
		rec := 12 + i * 16
		copy(ttf_buf[rec:][:4], tbl.tag)
		put_be_u32(ttf_buf, rec + 4, ttf_table_checksum(tbl.data))
		put_be_u32(ttf_buf, rec + 8, u32(cursor))
		put_be_u32(ttf_buf, rec + 12, u32(len(tbl.data)))
		if tbl.tag == "head" {
			head_file_off = cursor
		}
		copy(ttf_buf[cursor:], tbl.data)
		cursor += (len(tbl.data) + 3) & ~int(3)
	}
	whole_sum := ttf_table_checksum(ttf_buf)
	put_be_u32(ttf_buf, head_file_off + 8, 0xB1B0AFBA - whole_sum)

	// Deterministic 6-letter uppercase PDF subset prefix tag (PDF spec 9.6.4).
	h := hash.crc32(ttf_buf)
	for i in 0 ..< 6 {
		sf.tag[i] = 'A' + u8((h >> uint(i * 5)) % 26)
	}
	sf.base_name = fmt.aprintf("%s+%s", string(sf.tag[:]), ttf_ps_name(f), allocator = allocator)
	sf.ttf_bytes = ttf_buf
	sf.glyphs = glyphs[:]
	ok = true
	return sf, true
}
