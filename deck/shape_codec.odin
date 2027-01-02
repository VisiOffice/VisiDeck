package deck

import "core:mem"
import "dagda:dagda"

// id (8), kind and endpoint flags (2), bounds (16), RGBA colors (8),
// stroke width and radius (8), and SHA-256 image reference (32).
SHAPE_RECORD_SIZE :: 74

write_shape :: proc(data: []u8, at: int, s: Shape) -> int {
	p := put_u64(data, at, u64(s.id))
	data[p], data[p+1] = u8(s.kind), s.line_ends
	p += 2
	for n in ([4]i32{s.rect.x, s.rect.y, s.rect.width, s.rect.height}) {
		p = put_u32(data, p, u32(n))
	}
	for color in ([2]dagda.Color{s.fill.rgba, s.outline.rgba}) {
		data[p], data[p+1], data[p+2], data[p+3] = color.r, color.g, color.b, color.a
		p += 4
	}
	p = put_u32(data, p, u32(s.outline_width))
	p = put_u32(data, p, u32(s.corner_radius))
	digest := s.image
	return p + copy(data[p:], digest[:])
}

read_shape :: proc(data: []u8) -> (s: Shape) {
	s.id = dagda.Object_Id(get_u64(data, 0))
	s.kind, s.line_ends = Shape_Kind(data[8]), data[9]
	if s.kind != .Line { s.line_ends = 0 }
	s.rect = {i32(get_u32(data, 10)), i32(get_u32(data, 14)), i32(get_u32(data, 18)), i32(get_u32(data, 22))}
	s.fill = color_from_rgba({data[26], data[27], data[28], data[29]})
	s.outline = color_from_rgba({data[30], data[31], data[32], data[33]})
	s.outline_width, s.corner_radius = i32(get_u32(data, 34)), i32(get_u32(data, 38))
	copy(s.image[:], data[42:74])
	return
}

collect_slide_pictures :: proc(s: ^Slide, used: ^map[Image_Hash]bool) {
	if s.background.kind == .Picture && s.background.image != {} {
		used^[s.background.image] = true
	}
	for sh in s.shapes {
		if sh.kind == .Picture && sh.image != {} {
			used^[sh.image] = true
		}
	}
	for ph in extra_placeholders(s) {
		if ph.kind == .Picture && ph.has_image && ph.image != {} {
			used^[ph.image] = true
		}
	}
}

collect_art_pictures :: proc(art_list: []Art_Object, used: ^map[Image_Hash]bool) {
	for art in art_list {
		if art.kind == .Shape && art.shape.kind == .Picture && art.shape.image != {} {
			used^[art.shape.image] = true
		}
	}
}

// collect_master_pictures marks every picture a master, its layouts and
// their art and backgrounds show.
collect_master_pictures :: proc(m: ^Master, used: ^map[Image_Hash]bool) {
	if m.background.kind == .Picture && m.background.image != {} {
		used^[m.background.image] = true
	}
	collect_art_pictures(m.art[:], used)
	for &l in m.layouts {
		if l.background.kind == .Picture && l.background.image != {} {
			used^[l.background.image] = true
		}
		collect_art_pictures(l.art[:], used)
	}
}

live_picture_hashes :: proc(d: ^Deck) -> (used: map[Image_Hash]bool, err: Codec_Error) {
	if len(d.pictures) == 0 {
		return
	}
	e: mem.Allocator_Error
	used, e = make(map[Image_Hash]bool, len(d.pictures))
	if e != nil {
		return nil, .Alloc_Failed
	}
	for &m in d.masters {
		collect_master_pictures(&m, &used)
	}
	for &slide in d.slides {
		if slide.id == 0 { continue }
		collect_slide_pictures(&slide, &used)
	}
	return used, .None
}

// Redo can be the last owner of a large image. When a new edit abandons
// that redo, keep assets still needed by masters, layouts, slides, or history.
collect_pictures :: proc(d: ^Deck) {
	used, err := live_picture_hashes(d)
	if err != .None || used == nil {
		return
	}
	defer delete(used)
	for &deleted in d.deleted {
		collect_slide_pictures(&deleted.slide, &used)
	}
	for &change in d.history {
		collect_background_pictures(change.background, &used)
		collect_master_pictures(&change.master.other, &used)
		for item in change.group.items { if item.shape.kind == .Picture { used[item.shape.image] = true } }
		if change.kind == .Shape_Edit {
			if change.shape.before.kind == .Picture {
				used[change.shape.before.image] = true
			}
			if change.shape.after.kind == .Picture {
				used[change.shape.after.image] = true
			}
		}
	}
	for &entry in d.redo {
		collect_background_pictures(entry.background, &used)
		collect_master_pictures(&entry.master.other, &used)
		for item in entry.group.items { if item.shape.kind == .Picture { used[item.shape.image] = true } }
		if entry.kind == .Shape_Edit {
			if entry.shape.before.kind == .Picture {
				used[entry.shape.before.image] = true
			}
			if entry.shape.after.kind == .Picture {
				used[entry.shape.after.image] = true
			}
		}
	}
	for i := len(d.pictures)-1; i >= 0; i -= 1 {
		if !used[d.pictures[i].hash] {
			release_picture(d.pictures[i], d.allocator)
			ordered_remove(&d.pictures, i)
		}
	}
}

// The asset table extends from the last slide record to the checksum. Each
// record is a SHA-256 digest, a u32 length, and the original encoded bytes.
validate_shapes :: proc(slides: []Saved_Slide, field_ids: []u64, assets: []u8, picture_check: Picture_Check) -> Codec_Error {
	count := 0
	for slide in slides {
		count += len(slide.shapes)/SHAPE_RECORD_SIZE
	}
	if count == 0 {
		if len(assets) != 0 { return .Corrupt }
		layers := false
		for slide in slides { if slide.extension != nil { layers = true; break } }
		if !layers { return .None }
	}
	ids, e := make(map[u64]bool, count+len(field_ids))
	if e != nil {
		return .Alloc_Failed
	}
	defer delete(ids)
	for id in field_ids {
		ids[id] = true
	}
	missing, me := make(map[Image_Hash]bool, count)
	if me != nil {
		return .Alloc_Failed
	}
	defer delete(missing)
	for slide in slides {
		for p := 0; p < len(slide.shapes); p += SHAPE_RECORD_SIZE {
			data := slide.shapes[p:p+SHAPE_RECORD_SIZE]
			if data[8] > u8(Shape_Kind.Picture) || data[9] >= 16 {
				return .Corrupt
			}
			s := read_shape(data)
			if !valid_shape(s, allow_inherit_zero = false) {
				return .Corrupt
			}
			if s.id == 0 {
				return .Invalid_Id
			}
			if ids[u64(s.id)] {
				return .Duplicate_Id
			}
			ids[u64(s.id)] = true
			if s.kind == .Picture {
				missing[s.image] = true
			}
		}
		if err := decode_layers(slide, &ids); err != .None { return err }
	}
	data := assets
	for len(data) != 0 {
		if len(data) < 36 {
			return .Corrupt
		}
		size := get_u32(data, 32)
		if u64(size) > u64(len(data)-36) {
			return .Corrupt
		}
		bytes := data[36:][:int(size)]
		h := picture_hash(bytes)
		if string(h[:]) != string(data[:32]) {
			return .Corrupt
		}
		if !missing[h] {
			return .Corrupt
		}
		if !picture_format_ok(bytes) { return .Corrupt }
		if picture_check == .On_Load {
			if _, _, ok := picture_dimensions(bytes); !ok { return .Corrupt }
		}
		delete_key(&missing, h)
		data = data[36+int(size):]
	}
	return len(missing) == 0 ? .None : .Corrupt
}

// Stage owned arrays before replacing a live deck, including on allocation failure.
load_shapes :: proc(saved: []Saved_Slide, allocator: mem.Allocator, revision: dagda.Revision,
                    picture_check: Picture_Check, lists: ^[MAX_SLIDES][dynamic]Shape, assets: ^[dynamic]Picture, ids: ^map[u64]bool) -> Codec_Error {
	count := 0
	for slide in saved {
		count += len(slide.shapes)/SHAPE_RECORD_SIZE
	}
	if count > 0 {
		table, err := make(map[u64]bool, count, allocator)
		if err != nil {
			return .Alloc_Failed
		}
		ids^ = table
	}
	assets.allocator = allocator
	for slide, i in saved {
		dst := &lists[i]
		dst.allocator = allocator
		if reserve(dst, len(slide.shapes)/SHAPE_RECORD_SIZE) != nil {
			return .Alloc_Failed
		}
		for p := 0; p < len(slide.shapes); p += SHAPE_RECORD_SIZE {
			sh := read_shape(slide.shapes[p:])
			sh.revision = revision
			ids^[u64(sh.id)] = true
			append(dst, sh)
		}
	}
	data := saved[0].assets
	for len(data) != 0 {
		n := int(get_u32(data, 32))
		picture: Picture
		copy(picture.hash[:], data[:32])
		bytes, err := make([]u8, n, allocator)
		if err != nil {
			return .Alloc_Failed
		}
		copy(bytes, data[36:][:n])
		picture.bytes = bytes
		if picture_check == .On_Use { picture.validation = .Pending }
		if _, e := append(assets, picture); e != nil {
			delete(bytes, allocator)
			return .Alloc_Failed
		}
		data = data[36+n:]
	}
	return .None
}

// Slide deletion can only be redone while the restored slide still has
// the same graphics in the same order. Revisions themselves are transient.
shape_list_hash :: proc(shapes: []Shape) -> u64 {
	h: u64 = 14695981039346656037
	mix :: proc(h: ^u64, v: u64) {
		h^ = (h^ ~ v) * 1099511628211
	}
	mix_color :: proc(h: ^u64, c: Color_Value) {
		mix(h, u64(c.kind) | u64(c.role)<<8 | u64(u16(c.tint))<<16)
		mix(h, u64(c.rgba.r) | u64(c.rgba.g)<<8 | u64(c.rgba.b)<<16 | u64(c.rgba.a)<<24)
	}
	for &sh in shapes {
		mix(&h, u64(sh.id))
		mix(&h, u64(sh.kind) | u64(sh.line_ends)<<8 | u64(sh.locked ? 1 : 0)<<16 | u64(sh.hidden ? 1 : 0)<<17 | u64(sh.has_text ? 1 : 0)<<18)
		for n in ([4]i32{sh.rect.x, sh.rect.y, sh.rect.width, sh.rect.height}) { mix(&h, u64(u32(n))) }
		mix_color(&h, sh.fill)
		mix_color(&h, sh.outline)
		mix(&h, u64(u32(sh.outline_width)))
		mix(&h, u64(u32(sh.corner_radius)))
		mix(&h, text_hash(sh.name.bytes[:sh.name.length]))
		mix(&h, text_hash(sh.unknown_ext))
		img := sh.image
		mix(&h, text_hash(img[:]))
		if sh.crop != {} {
			for n in ([4]i32{sh.crop.left, sh.crop.top, sh.crop.right, sh.crop.bottom}) { mix(&h, u64(u32(n))) }
		}
		if sh.transform != {} {
			mix(&h, u64(u32(sh.transform.rotation)) | u64(sh.transform.flip_h) << 32 | u64(sh.transform.flip_v) << 33)
		}
		if len(sh.alt_text) > 0 || sh.decorative {
			mix(&h, text_hash(sh.alt_text) ~ u64(sh.decorative ? 1 : 0))
		}
		if sh.geometry != .None {
			mix(&h, u64(sh.geometry))
			for n in sh.adjust { mix(&h, u64(u32(n))) }
		}
		if sh.has_text {
			mix(&h, shape_text_hash(sh.text))
		}
	}
	return h
}
