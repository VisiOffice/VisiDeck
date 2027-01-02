package deck

import "core:hash"
import "core:mem"
import "core:unicode/utf8"
import "dagda:dagda"

FORMAT_VERSION_V10 :: 10

// Fixed size of one minimal v10 slide with 2 inherited-rect placeholders (Title + Body/Subtitle),
// no shapes, no formatting, no footer override, no ext block.
// Slide header: id(8)+layout_id(8)+flags(1)+bg(1)+notes_id(8)+notes_len(4)+obj_count(2) = 32
// Each inherited placeholder: tag(1)+id(8)+kind(1)+flags(1)+index(4)+body_props(1)+text_len(4) = 20
FORMAT_V10_SLIDE_FIXED_SIZE :: 32 + 2 * 20

// Top-level section tags.
TAG_SLSZ :: [4]u8{'S', 'L', 'S', 'Z'}
TAG_FONT :: [4]u8{'F', 'O', 'N', 'T'}
TAG_MSTR :: [4]u8{'M', 'S', 'T', 'R'}
TAG_HDRF :: [4]u8{'H', 'D', 'R', 'F'}
TAG_SLDS :: [4]u8{'S', 'L', 'D', 'S'}
TAG_GUDE :: [4]u8{'g', 'u', 'd', 'e'}
TAG_ASET :: [4]u8{'A', 'S', 'E', 'T'}

// Record flag bits.
MSTR_FLAG_EXT :: u8(1 << 0)

MPH_FLAG_LOCKED :: u8(1 << 0)
MPH_FLAG_HAS_PROMPT :: u8(1 << 1)
MPH_FLAG_EXT :: u8(1 << 2)

LAYOUT_FLAG_SHOW_MASTER_SHAPES :: u8(1 << 0)
LAYOUT_FLAG_HAS_COLOR_MAP_OVR :: u8(1 << 1)
LAYOUT_FLAG_EXT :: u8(1 << 2)

LPH_FLAG_LOCKED :: u8(1 << 0)
LPH_FLAG_HAS_RECT :: u8(1 << 1)
LPH_FLAG_EXT :: u8(1 << 2)

SLIDE_FLAG_HIDDEN :: u8(1 << 0)
SLIDE_FLAG_SHOW_MASTER_SHAPES :: u8(1 << 1)
SLIDE_FLAG_HAS_FOOTER_OVR :: u8(1 << 2)
SLIDE_FLAG_HAS_NOTES_FMT :: u8(1 << 3)
SLIDE_FLAG_EXT :: u8(1 << 4)

SPH_FLAG_LOCKED :: u8(1 << 0)
SPH_FLAG_HAS_RECT :: u8(1 << 1)
SPH_FLAG_HAS_FORMAT :: u8(1 << 2)
SPH_FLAG_HAS_IMAGE :: u8(1 << 3)
SPH_FLAG_EXT :: u8(1 << 4)

SHAPE_FLAG_LOCKED :: u8(1 << 0)
SHAPE_FLAG_HAS_TEXT :: u8(1 << 1)
SHAPE_FLAG_HAS_TEXT_FMT :: u8(1 << 2)
SHAPE_FLAG_EXT :: u8(1 << 3)

TBOX_FLAG_LOCKED :: u8(1 << 0)
TBOX_FLAG_HAS_FORMAT :: u8(1 << 1)
TBOX_FLAG_EXT :: u8(1 << 2)

OBJ_TAG_PLACEHOLDER :: u8(0)
OBJ_TAG_SHAPE :: u8(1)
OBJ_TAG_TEXT_BOX :: u8(2)

V10_CHARACTER_BYTES :: 16
V10_RUN_BYTES :: 8 + V10_CHARACTER_BYTES // 24 B

// Zero-allocation index of top-level sections borrowing the validated input buffer.
V10_Sections :: struct {
	slsz, font, mstr, hdrf, slds, gude, cmnt, aset: []u8,
	has_slsz, has_font, has_mstr, has_hdrf, has_slds, has_gude, has_cmnt, has_aset: bool,
	slide_count: int,
}

// --- Little-endian primitives ---

put_u16 :: proc(dst: []u8, at: int, value: u16) -> int {
	dst[at] = u8(value)
	dst[at + 1] = u8(value >> 8)
	return at + 2
}

get_u16 :: proc(src: []u8, at: int) -> u16 {
	return u16(src[at]) | (u16(src[at + 1]) << 8)
}

put_i16 :: proc(dst: []u8, at: int, value: i16) -> int {
	return put_u16(dst, at, transmute(u16)value)
}

get_i16 :: proc(src: []u8, at: int) -> i16 {
	return transmute(i16)get_u16(src, at)
}

put_i32 :: proc(dst: []u8, at: int, value: i32) -> int {
	return put_u32(dst, at, transmute(u32)value)
}

get_i32 :: proc(src: []u8, at: int) -> i32 {
	return transmute(i32)get_u32(src, at)
}

// --- Bounds-checked reader ---

@(private = "package")
V10_Reader :: struct {
	data: []u8,
	pos:  int,
	// Set while reading slides: text records' TEXT_LINKS sub-tags are
	// known, and with a pool they are put on the runs (links.odin).
	links: bool,
	pool:  ^Link_Pool,
}

@(private = "package")
r_rem :: proc(r: ^V10_Reader) -> int {
	return len(r.data) - r.pos
}

@(private = "package")
r_u8 :: proc(r: ^V10_Reader) -> (u8, Codec_Error) {
	if r_rem(r) < 1 { return 0, .Truncated }
	v := r.data[r.pos]
	r.pos += 1
	return v, .None
}

@(private = "package")
r_u16 :: proc(r: ^V10_Reader) -> (u16, Codec_Error) {
	if r_rem(r) < 2 { return 0, .Truncated }
	v := get_u16(r.data, r.pos)
	r.pos += 2
	return v, .None
}

@(private = "file")
r_i16 :: proc(r: ^V10_Reader) -> (i16, Codec_Error) {
	v, err := r_u16(r)
	return transmute(i16)v, err
}

@(private = "package")
r_u32 :: proc(r: ^V10_Reader) -> (u32, Codec_Error) {
	if r_rem(r) < 4 { return 0, .Truncated }
	v := get_u32(r.data, r.pos)
	r.pos += 4
	return v, .None
}

@(private = "file")
r_i32 :: proc(r: ^V10_Reader) -> (i32, Codec_Error) {
	v, err := r_u32(r)
	return transmute(i32)v, err
}

@(private = "package")
r_u64 :: proc(r: ^V10_Reader) -> (u64, Codec_Error) {
	if r_rem(r) < 8 { return 0, .Truncated }
	v := get_u64(r.data, r.pos)
	r.pos += 8
	return v, .None
}

@(private = "package")
r_bytes :: proc(r: ^V10_Reader, n: u64) -> ([]u8, Codec_Error) {
	if n > u64(r_rem(r)) { return nil, .Truncated }
	s := r.data[r.pos : r.pos + int(n)]
	r.pos += int(n)
	return s, .None
}

// --- Wire enumeration of slide objects in exact z-order ---

@(private = "package")
Wire_Obj_Kind :: enum u8 {
	Title,
	Body,
	Extra_PH,
	Shape,
	Box,
}

@(private = "package")
Wire_Obj :: struct {
	kind:  Wire_Obj_Kind,
	index: int, // index into shapes / boxes / extra_placeholders
	id:    dagda.Object_Id,
}

@(private = "package")
slide_wire_objects :: proc(s: ^Slide, out: ^[MAX_LAYERS]Wire_Obj) -> int {
	n := 0
	emitted: [MAX_PLACEHOLDERS + FIRST_EXTRA_SLOT]bool
	total := layer_count(s)
	for i in 0 ..< total {
		id := layer_id(s, i)
		if n >= MAX_LAYERS { break }
		if k := placeholder_slot(s, id); k >= 0 {
			ph := &s.placeholders[k]
			if k < len(emitted) { emitted[k] = true }
			// An absent primary title or body is a stand-in and is not saved.
			if k < FIRST_EXTRA_SLOT && !ph.present && len(ph.field.text) == 0 { continue }
			kind := k == TITLE_SLOT ? Wire_Obj_Kind.Title : k == BODY_SLOT ? Wire_Obj_Kind.Body : Wire_Obj_Kind.Extra_PH
			out[n] = {kind = kind, index = k, id = id}
			n += 1
			continue
		}
		found := false
		for sh, si in s.shapes {
			if sh.id == id {
				out[n] = {kind = .Shape, index = si, id = id}
				n += 1
				found = true
				break
			}
		}
		if !found {
			for b, bi in s.boxes {
				if b.live && b.field.info.id == id {
					out[n] = {kind = .Box, index = bi, id = id}
					n += 1
					break
				}
			}
		}
	}
	// A placeholder missing from the z-order still round-trips, on top.
	for k in FIRST_EXTRA_SLOT ..< min(len(s.placeholders), len(emitted)) {
		if emitted[k] || n >= MAX_LAYERS { continue }
		out[n] = {kind = .Extra_PH, index = k, id = s.placeholders[k].field.info.id}
		n += 1
	}
	return n
}

// --- Sizing helpers ---

@(private = "file")
ext_raw_size :: proc(unknown_ext: []u8) -> (size: u64, has_ext: bool) {
	if len(unknown_ext) == 0 {
		return 0, false
	}
	return 4 + u64(len(unknown_ext)), true
}

@(private = "file")
write_ext_raw :: proc(dst: []u8, at: int, unknown_ext: []u8) -> int {
	if len(unknown_ext) == 0 { return at }
	p := put_u32(dst, at, u32(len(unknown_ext)))
	return p + copy(dst[p:], unknown_ext)
}

@(private = "file")
ext_object_size :: proc(name: Name_Text, hidden: bool, unknown_ext: []u8 = nil, crop: Picture_Crop = {}, alt: ^Shape = nil, geom: Geometry_Ext = {}, links: ^Formatting = nil, xform: Object_Transform = {}) -> (size: u64, has_ext: bool) {
	payload := u64(len(unknown_ext)) + geometry_ext_size(geom) + text_links_ext_size(links)
	if xform != {} {
		payload += 3 + OBJECT_TRANSFORM_BYTES
	}
	if alt != nil {
		payload += picture_alt_ext_size(alt)
	}
	if crop != {} {
		payload += 3 + 16
	}
	if name.length > 0 {
		payload += 3 + u64(name.length)
	}
	if hidden {
		payload += 3 + 1
	}
	if payload == 0 {
		return 0, false
	}
	return 4 + payload, true
}

@(private = "file")
write_ext_object :: proc(dst: []u8, at: int, name: Name_Text, hidden: bool, unknown_ext: []u8 = nil, crop: Picture_Crop = {}, alt: ^Shape = nil, geom: Geometry_Ext = {}, links: ^Formatting = nil, text: []u8 = nil, xform: Object_Transform = {}) -> int {
	sz, has := ext_object_size(name, hidden, unknown_ext, crop, alt, geom, links, xform)
	if !has { return at }
	n := name
	p := put_u32(dst, at, u32(sz - 4))
	if n.length > 0 {
		dst[p] = EXT_SUBTAG_OBJECT_NAME
		p = put_u16(dst, p + 1, u16(n.length))
		p += copy(dst[p:], n.bytes[:n.length])
	}
	if hidden {
		dst[p] = EXT_SUBTAG_OBJECT_HIDDEN
		p = put_u16(dst, p + 1, 1)
		dst[p] = 1
		p += 1
	}
	if crop != {} {
		dst[p] = EXT_SUBTAG_PICTURE_CROP
		p = put_u16(dst, p + 1, 16)
		p = put_i32(dst, p, crop.left)
		p = put_i32(dst, p, crop.top)
		p = put_i32(dst, p, crop.right)
		p = put_i32(dst, p, crop.bottom)
	}
	p = write_geometry_ext(dst, p, geom)
	if alt != nil {
		p = write_picture_alt_ext(dst, p, alt)
	}
	p = write_text_links_ext(dst, p, text, links)
	if xform != {} {
		dst[p] = EXT_SUBTAG_OBJECT_TRANSFORM
		p = put_u16(dst, p + 1, OBJECT_TRANSFORM_BYTES)
		p = put_u32(dst, p, u32(xform.rotation))
		dst[p] = (xform.flip_h ? 1 : 0) | (xform.flip_v ? 2 : 0)
		p += 1
	}
	if len(unknown_ext) > 0 {
		p += copy(dst[p:], unknown_ext)
	}
	return p
}

@(private = "file")
v10_bg_size :: proc(bg: Background) -> u64 {
	switch bg.kind {
	case .Inherit: return 1
	case .Solid:   return 9
	case .Picture: return 42
	}
	return 1
}

@(private = "file")
v10_body_props_size :: proc(bp: Text_Body_Props) -> u64 {
	return bp.has_insets ? 17 : 1
}

@(private = "file")
v10_para_style_size :: proc(ps: Paragraph_Style) -> u64 {
	n: u64 = 1
	if ps.mask & PARA_ALIGN != 0 { n += 1 }
	if ps.mask & PARA_BULLET != 0 {
		n += 1
		if ps.bullet_kind == .Char { n += 4 }
	}
	if ps.mask & PARA_LEVEL != 0 { n += 1 }
	if ps.mask & PARA_MARGIN_LEFT != 0 { n += 4 }
	if ps.mask & PARA_INDENT != 0 { n += 4 }
	if ps.mask & PARA_LINE_SPACING != 0 { n += 2 }
	if ps.mask & PARA_SPACE != 0 { n += 4 }
	return n
}

@(private = "file")
v10_text_style_list_size :: proc(list: Text_Style_List) -> u64 {
	n: u64 = 2
	for lvl in list {
		has_p := lvl.paragraph.mask != 0
		has_c := lvl.character != {}
		if !has_p && !has_c { continue }
		n += 1
		if has_p { n += v10_para_style_size(lvl.paragraph) }
		if has_c { n += V10_CHARACTER_BYTES }
	}
	return n
}

@(private = "file")
v10_formatting_has_data :: proc(f: Formatting) -> bool {
	return wire_run_count(f) > 0 || len(f.paragraphs) > 0
}

@(private = "file")
v10_formatting_size :: proc(f: Formatting) -> u64 {
	if !v10_formatting_has_data(f) { return 0 }
	n: u64 = 8 + u64(wire_run_count(f)) * V10_RUN_BYTES
	for p in f.paragraphs {
		n += 4 + v10_para_style_size(p.style)
	}
	return n
}

@(private = "file")
v10_header_footer_size :: proc(hf: Header_Footer) -> u64 {
	return 6 + u64(len(hf.date_text)) + u64(len(hf.footer_text))
}

@(private = "file")
v10_shape_size :: proc(sh: ^Shape) -> (u64, Codec_Error) {
	// obj_tag(1) + id(8) + kind(1) + flags(1) + line_ends(1) + rect(16) + fill(8) + outline(8) + outline_w(4) + corner_r(4) = 52
	n: u64 = 52
	if sh.kind == .Picture {
		n += 32
	}
	if sh.has_text {
		if u64(len(sh.text.text)) > u64(max(u32)) { return 0, .Text_Too_Long }
		n += 2 + v10_body_props_size(sh.text.body_props) + 4 + u64(len(sh.text.text))
		n += v10_formatting_size(sh.text.format)
	}
	ext_sz, _ := ext_object_size(sh.name, sh.hidden, sh.unknown_ext, sh.crop, sh, geometry_ext_of(sh^), shape_links(sh), sh.transform)
	n += ext_sz
	return n, .None
}

@(private = "file")
v10_text_box_size :: proc(b: ^Text_Box) -> (u64, Codec_Error) {
	if u64(len(b.field.text)) > u64(max(u32)) { return 0, .Text_Too_Long }
	// obj_tag(1) + id(8) + flags(1) + rect(16) + default_size(2) + body_props + text_len(4) + text + fmt + ext
	n: u64 = 32 + v10_body_props_size(b.body_props) + u64(len(b.field.text)) + v10_formatting_size(b.field.format)
	ext_sz, _ := ext_object_size(b.name, b.hidden, b.unknown_ext, links = &b.field.format, xform = b.transform)
	n += ext_sz
	return n, .None
}

@(private = "file")
v10_placeholder_size :: proc(
	text: []u8,
	format: Formatting,
	has_rect: bool,
	body_props: Text_Body_Props,
	has_image: bool,
	name: Name_Text,
	hidden: bool,
	unknown_ext: []u8 = nil,
) -> (u64, Codec_Error) {
	if u64(len(text)) > u64(max(u32)) { return 0, .Text_Too_Long }
	// obj_tag(1) + id(8) + kind(1) + flags(1) + index(4) + opt rect(16) + body_props + opt image(32) + text_len(4) + text + fmt + ext
	n: u64 = 19 + v10_body_props_size(body_props) + u64(len(text)) + v10_formatting_size(format)
	if has_rect { n += 16 }
	if has_image { n += 32 }
	links := format
	ext_sz, _ := ext_object_size(name, hidden, unknown_ext, links = &links)
	n += ext_sz
	return n, .None
}

@(private = "file")
v10_art_list_size :: proc(art: []Art_Object) -> (n: u64, err: Codec_Error) {
	n = 1
	for &obj in art {
		switch obj.kind {
		case .Shape:
			sz := v10_shape_size(&obj.shape) or_return
			n += sz
		case .Text_Box:
			sz := v10_text_box_size(&obj.box) or_return
			n += sz
		}
	}
	return n, .None
}

@(private = "file")
v10_master_size :: proc(m: ^Master) -> (n: u64, err: Codec_Error) {
	// id(8) + flags(1) + theme_hint(1) + name(1+n) + colors(36) + color_map(12) + major(1) + minor(1) = 61 + name.length
	n = 61 + u64(m.name.length)
	n += v10_bg_size(m.background)
	n += v10_text_style_list_size(m.title_style)
	n += v10_text_style_list_size(m.body_style)
	n += v10_text_style_list_size(m.other_style)
	n += 1 // ph_count
	if len(m.placeholders) > MAX_PLACEHOLDERS { return 0, .Document_Too_Large }
	for &ph in m.placeholders {
		// id(8) + kind(1) + flags(1) + index(4) + rect(16) = 30
		n += 30 + v10_body_props_size(ph.body_props) + v10_text_style_list_size(ph.levels)
		if ph.has_prompt {
			if u64(len(ph.prompt_text)) > u64(max(u32)) { return 0, .Text_Too_Long }
			n += 4 + u64(len(ph.prompt_text))
		}
		mph_ext_sz, _ := ext_raw_size(ph.unknown_ext)
		n += mph_ext_sz
	}
	if len(m.art) > MAX_ART_OBJECTS { return 0, .Document_Too_Large }
	art_sz := v10_art_list_size(m.art[:]) or_return
	n += art_sz
	n += 1 // layout_count
	for &l in m.layouts {
		// id(8) + kind(1) + flags(1) + name(1+n) = 11 + name.length
		n += 11 + u64(l.name.length)
		if l.has_color_map_override { n += 12 }
		n += v10_bg_size(l.background)
		n += 1 // ph_count
		if len(l.placeholders) > MAX_PLACEHOLDERS { return 0, .Document_Too_Large }
		for &lph in l.placeholders {
			// id(8) + kind(1) + flags(1) + index(4) = 14
			lph_ext_sz, _ := ext_raw_size(lph.unknown_ext)
			n += 14 + (lph.has_rect ? 16 : 0) + v10_body_props_size(lph.body_props) + v10_text_style_list_size(lph.levels) + lph_ext_sz
		}
		if len(l.art) > MAX_ART_OBJECTS { return 0, .Document_Too_Large }
		lart_sz := v10_art_list_size(l.art[:]) or_return
		n += lart_sz
		lext_sz, _ := ext_raw_size(l.unknown_ext)
		n += lext_sz
	}
	mext_sz, _ := ext_raw_size(m.unknown_ext)
	n += mext_sz
	return n, .None
}

@(private = "file")
v10_slide_size :: proc(s: ^Slide) -> (n: u64, err: Codec_Error) {
	if u64(len(s.notes.text)) > u64(max(u32)) { return 0, .Text_Too_Long }
	// id(8) + layout_id(8) + flags(1) + bg + opt footer + notes_id(8) + notes_len(4) + notes + opt notes_fmt + obj_count(2)
	n = 31 + v10_bg_size(s.background) + u64(len(s.notes.text)) + v10_formatting_size(s.notes.format)
	if s.has_footer_override {
		n += v10_header_footer_size(s.footer)
	}
	objs: [MAX_LAYERS]Wire_Obj
	count := slide_wire_objects(s, &objs)
	ph_n := 0
	obj_n := 0
	for obj in objs[:count] {
		switch obj.kind {
		case .Title, .Body, .Extra_PH:
			ph_n += 1
			if ph_n > MAX_PLACEHOLDERS { return 0, .Document_Too_Large }
			ph := &s.placeholders[obj.index]
			sz := v10_placeholder_size(ph.field.text, ph.field.format, ph.has_rect, ph.body_props, ph.has_image, ph.name, ph.hidden, ph.unknown_ext) or_return
			n += sz
		case .Shape:
			obj_n += 1
			if obj_n > MAX_SLIDE_OBJECTS { return 0, .Document_Too_Large }
			sz := v10_shape_size(&s.shapes[obj.index]) or_return
			n += sz
		case .Box:
			obj_n += 1
			if obj_n > MAX_SLIDE_OBJECTS { return 0, .Document_Too_Large }
			sz := v10_text_box_size(&s.boxes[obj.index]) or_return
			n += sz
		}
	}
	gsz := slide_groups_size(s, objs[:count])
	if gsz > u64(max(u16)) { return 0, .Document_Too_Large }
	ssz := slide_stacks_size(s, objs[:count])
	if ssz > u64(max(u16)) { return 0, .Document_Too_Large }
	ext := u64(len(s.unknown_ext)) + (gsz > 0 ? 3 + gsz : 0) + (ssz > 0 ? 3 + ssz : 0)
	if ext > 0 { n += 4 + ext }
	return n, .None
}

@(private = "file")
V10_Sizes :: struct {
	slsz_payload: u64,
	font_payload: u64,
	mstr_payload: u64,
	hdrf_payload: u64,
	slds_payload: u64,
	gude_payload: u64,
	cmnt_payload: u64,
	aset_payload: u64,
	has_slsz:     bool,
	has_font:     bool,
	has_hdrf:     bool,
	has_gude:     bool,
	has_cmnt:     bool,
	has_aset:     bool,
	total:        u64,
}

@(private = "file")
v10_compute_sizes :: proc(d: ^Deck, used: map[Image_Hash]bool, defer_validation := false) -> (sz: V10_Sizes, err: Codec_Error) {
	if d.count < MIN_SLIDES || d.count > MAX_SLIDES {
		return {}, .Unsupported_Slide_Count
	}
	if len(d.masters) < MIN_MASTERS || len(d.masters) > MAX_MASTERS {
		return {}, .Corrupt
	}

	sw := d.slide_width != 0 ? d.slide_width : SLIDE_WIDTH_EMU
	sh := d.slide_height != 0 ? d.slide_height : SLIDE_HEIGHT_EMU
	if sw != SLIDE_WIDTH_EMU || sh != SLIDE_HEIGHT_EMU {
		sz.has_slsz = true
		sz.slsz_payload = 8
	}

	if d.fonts.count > 0 {
		sz.has_font = true
		n: u64 = 2
		for &name in d.fonts.names[:d.fonts.count] {
			n += 1 + u64(name.length)
		}
		sz.font_payload = n
	}

	sz.mstr_payload = 1
	for &m in d.masters {
		if len(m.layouts) < MIN_MASTER_LAYOUTS || len(m.layouts) > MAX_MASTER_LAYOUTS {
			return {}, .Corrupt
		}
		msz := v10_master_size(&m) or_return
		sz.mstr_payload += msz
	}
	if sz.mstr_payload > u64(max(u32)) { return {}, .Document_Too_Large }

	if !header_footer_is_empty(d.footer) {
		sz.has_hdrf = true
		sz.hdrf_payload = v10_header_footer_size(d.footer)
	}

	for id in d.order[:d.count] {
		slide := slide_by_id(d, id)
		ssz := v10_slide_size(slide) or_return
		sz.slds_payload += ssz
	}
	if sz.slds_payload > u64(max(u32)) { return {}, .Document_Too_Large }

	if len(d.guides) > MAX_GUIDES { return {}, .Document_Too_Large }
	if d.grid_spacing != 0 || len(d.guides) > 0 {
		sz.has_gude = true
		sz.gude_payload = 5 + 5 * u64(len(d.guides))
	}

	sz.cmnt_payload, sz.has_cmnt = comments_section_size(d) or_return

	for &pic in d.pictures {
		if used[pic.hash] {
			if pic.validation == .Invalid || (!defer_validation && !verify_picture(&pic)) {
				return {}, .Corrupt
			}
			if u64(len(pic.bytes)) > MAX_PICTURE_BYTES || u64(len(pic.bytes)) > u64(max(u32)) {
				return {}, .Document_Too_Large
			}
			sz.has_aset = true
			sz.aset_payload += 36 + u64(len(pic.bytes))
		}
	}
	if sz.aset_payload > u64(max(u32)) { return {}, .Document_Too_Large }

	total: u64 = FORMAT_HEADER_SIZE + FORMAT_CHECKSUM_SIZE
	if sz.has_slsz { total += 8 + sz.slsz_payload }
	if sz.has_font { total += 8 + sz.font_payload }
	total += 8 + sz.mstr_payload
	if sz.has_hdrf { total += 8 + sz.hdrf_payload }
	total += 8 + sz.slds_payload
	if sz.has_gude { total += 8 + sz.gude_payload }
	if sz.has_cmnt { total += 8 + sz.cmnt_payload }
	if sz.has_aset { total += 8 + sz.aset_payload }
	for usec in d.unknown_sections {
		if u64(len(usec.payload)) > u64(max(u32)) { return {}, .Document_Too_Large }
		total += 8 + u64(len(usec.payload))
	}
	if total > u64(max(int)) { return {}, .Document_Too_Large }
	sz.total = total
	return sz, .None
}

// Compute the exact size of the canonical single-master MSTR section payload
// produced by init (used by document_size).
v10_default_mstr_section_size :: proc() -> int {
	// Master(Office Light):
	// id(8)+flags(1)+theme_hint(1)+name(1+12)+colors(36)+color_map(12)+major(1)+minor(1)+bg_solid(9) = 82
	// title_style: mask(2) + lvl0(flags 1 + char 16) = 19
	// body_style:  mask(2) + 9*(flags 1 + char 16) = 155
	// other_style: mask(2) + 9*(flags 1 + char 16) = 155
	// ph_count(1) + 5 * (id 8 + kind 1 + flags 1 + index 4 + rect 16 + bp 1 + levels 2 = 33) = 166
	// art_count(1) = 1
	// layout_count(1) = 1
	// Layout 0 "Title and Content" (17): 11+17 + bg(1) + ph_count(1) + 5*(14+1+2=17) + art(1) = 116
	// Layout 1 "Title Slide" (11): 11+11 + bg(1) + ph_count(1) + 2*(14+16+1+2=33) + art(1) = 91
	// Layout 2 "Section Header" (14): 11+14 + bg(1) + ph_count(1) + 2*(14+16+1+2=33) + art(1) = 94
	// Layout 3 "Blank" (5): 11+5 + bg(1) + ph_count(1) + art(1) = 19
	// A new deck's master also has (Layout_Placeholder 17 B, or 33 B with a rect):
	// Layout 4 "Title Only" (10): 11+10 + bg(1) + ph_count(1) + 4*17 + art(1) = 92
	// Layout 5 "Two Content" (11): 11+11 + 1 + 1 + 17 + 2*33 + 3*17 + 1 = 159
	// Layout 6 "Comparison" (10): 11+10 + 1 + 1 + 17 + 4*33 + 3*17 + 1 = 224
	// MSTR payload = 1 (master_count) + 82+19+155+155+166+1+1 + 116+91+94+19 + 92+159+224 = 1375
	// Plus section header 8 B = 1383 B.
	return 8 + 1 + 82 + 19 + 155 + 155 + 166 + 1 + 1 + 116 + 91 + 94 + 19 + 92 + 159 + 224
}

// --- Writers ---

@(private = "file")
write_section_header :: proc(dst: []u8, at: int, tag: [4]u8, payload_len: u64) -> int {
	t := tag
	p := at + copy(dst[at:], t[:])
	return put_u32(dst, p, u32(payload_len))
}

@(private = "file")
write_rect :: proc(dst: []u8, at: int, r: Box_Rect) -> int {
	p := put_i32(dst, at, r.x)
	p = put_i32(dst, p, r.y)
	p = put_i32(dst, p, r.width)
	return put_i32(dst, p, r.height)
}

@(private = "file")
write_utf8_short :: proc(dst: []u8, at: int, name: Name_Text) -> int {
	n := name
	dst[at] = n.length
	return at + 1 + copy(dst[at + 1:], n.bytes[:n.length])
}

@(private = "file")
write_utf8_long :: proc(dst: []u8, at: int, bytes: []u8) -> int {
	p := put_u32(dst, at, u32(len(bytes)))
	return p + copy(dst[p:], bytes)
}

@(private = "file")
write_color_value :: proc(dst: []u8, at: int, cv: Color_Value) -> int {
	p := at
	dst[p] = u8(cv.kind)
	dst[p + 1] = cv.kind == .Scheme ? u8(cv.role) : 0
	p = put_i16(dst, p + 2, cv.kind == .Scheme ? cv.tint : 0)
	switch cv.kind {
	case .Inherit, .Transparent:
		dst[p], dst[p + 1], dst[p + 2], dst[p + 3] = 0, 0, 0, 0
	case .Direct:
		dst[p], dst[p + 1], dst[p + 2], dst[p + 3] = cv.rgba.r, cv.rgba.g, cv.rgba.b, cv.rgba.a
	case .Scheme:
		dst[p], dst[p + 1], dst[p + 2], dst[p + 3] = 0, 0, 0, cv.rgba.a
	}
	return p + 4
}

@(private = "file")
write_background :: proc(dst: []u8, at: int, bg: Background) -> int {
	dst[at] = u8(bg.kind)
	p := at + 1
	switch bg.kind {
	case .Inherit:
		return p
	case .Solid:
		return write_color_value(dst, p, bg.color)
	case .Picture:
		dst[p] = u8(bg.fit)
		p = write_color_value(dst, p + 1, bg.color)
		img := bg.image
		return p + copy(dst[p:], img[:])
	}
	return p
}

@(private = "file")
write_v10_character :: proc(dst: []u8, at: int, c: Character) -> int {
	s := normalize_character(c)
	dst[at] = s.bits
	dst[at + 1] = s.bits_mask
	dst[at + 2] = s.family
	dst[at + 3] = 0 // reserved
	p := put_u16(dst, at + 4, s.size)
	p = put_u32(dst, p, s.ink)
	p = put_u32(dst, p, s.highlight)
	return put_i16(dst, p, s.char_spacing)
}

@(private = "file")
write_para_style :: proc(dst: []u8, at: int, ps: Paragraph_Style) -> int {
	dst[at] = ps.mask
	p := at + 1
	if ps.mask & PARA_ALIGN != 0 {
		dst[p] = u8(ps.align)
		p += 1
	}
	if ps.mask & PARA_BULLET != 0 {
		dst[p] = u8(ps.bullet_kind)
		p += 1
		if ps.bullet_kind == .Char {
			p = put_u32(dst, p, u32(ps.bullet_char))
		}
	}
	if ps.mask & PARA_LEVEL != 0 {
		dst[p] = ps.level
		p += 1
	}
	if ps.mask & PARA_MARGIN_LEFT != 0 {
		p = put_i32(dst, p, ps.margin_left)
	}
	if ps.mask & PARA_INDENT != 0 {
		p = put_i32(dst, p, ps.indent)
	}
	if ps.mask & PARA_LINE_SPACING != 0 {
		p = put_u16(dst, p, ps.line_spacing)
	}
	if ps.mask & PARA_SPACE != 0 {
		p = put_u16(dst, p, ps.space_before)
		p = put_u16(dst, p, ps.space_after)
	}
	return p
}

@(private = "file")
write_body_props :: proc(dst: []u8, at: int, bp: Text_Body_Props) -> int {
	flags := (u8(bp.valign) & 0x03) | (bp.has_insets ? u8(1 << 2) : 0)
	dst[at] = flags
	p := at + 1
	if bp.has_insets {
		for v in bp.insets {
			p = put_i32(dst, p, v)
		}
	}
	return p
}

@(private = "file")
write_text_style_list :: proc(dst: []u8, at: int, list: Text_Style_List) -> int {
	mask: u16 = 0
	for lvl, i in list {
		if lvl.paragraph.mask != 0 || lvl.character != {} {
			mask |= u16(1) << uint(i)
		}
	}
	p := put_u16(dst, at, mask)
	for lvl in list {
		has_p := lvl.paragraph.mask != 0
		has_c := lvl.character != {}
		if !has_p && !has_c { continue }
		dst[p] = (has_p ? u8(1) : 0) | (has_c ? u8(2) : 0)
		p += 1
		if has_p { p = write_para_style(dst, p, lvl.paragraph) }
		if has_c { p = write_v10_character(dst, p, lvl.character) }
	}
	return p
}

@(private = "file")
write_v10_formatting :: proc(dst: []u8, at: int, f: Formatting) -> int {
	p := put_u32(dst, at, u32(wire_run_count(f)))
	p = put_u32(dst, p, u32(len(f.paragraphs)))
	// Links are not part of the record (links.odin): write each run's
	// style without its link, joining neighbours that then match.
	pending: Run
	has_pending := false
	for r in f.runs {
		style := wire_style(r.style)
		if style == {} { continue }
		if has_pending && pending.end == r.start && pending.style == style { pending.end = r.end; continue }
		if has_pending {
			p = put_u32(dst, p, u32(pending.start))
			p = put_u32(dst, p, u32(pending.end))
			p = write_v10_character(dst, p, pending.style)
		}
		pending, has_pending = Run{r.start, r.end, style}, true
	}
	if has_pending {
		p = put_u32(dst, p, u32(pending.start))
		p = put_u32(dst, p, u32(pending.end))
		p = write_v10_character(dst, p, pending.style)
	}
	for entry in f.paragraphs {
		p = put_u32(dst, p, u32(entry.paragraph))
		p = write_para_style(dst, p, entry.style)
	}
	return p
}

@(private = "file")
write_header_footer :: proc(dst: []u8, at: int, hf: Header_Footer) -> int {
	dst[at] = hf.flags
	dst[at + 1] = u8(hf.date_format)
	p := put_u16(dst, at + 2, u16(len(hf.date_text)))
	p += copy(dst[p:], hf.date_text)
	p = put_u16(dst, p, u16(len(hf.footer_text)))
	p += copy(dst[p:], hf.footer_text)
	return p
}

@(private = "file")
write_v10_shape :: proc(dst: []u8, at: int, sh: ^Shape) -> int {
	_, has_ext := ext_object_size(sh.name, sh.hidden, sh.unknown_ext, sh.crop, sh, geometry_ext_of(sh^), shape_links(sh), sh.transform)
	has_text_fmt := sh.has_text && v10_formatting_has_data(sh.text.format)
	flags: u8 = 0
	if sh.locked { flags |= SHAPE_FLAG_LOCKED }
	if sh.has_text { flags |= SHAPE_FLAG_HAS_TEXT }
	if has_text_fmt { flags |= SHAPE_FLAG_HAS_TEXT_FMT }
	if has_ext { flags |= SHAPE_FLAG_EXT }

	dst[at] = OBJ_TAG_SHAPE
	p := put_u64(dst, at + 1, u64(sh.id))
	dst[p] = u8(sh.kind)
	dst[p + 1] = flags
	dst[p + 2] = sh.kind == .Line ? sh.line_ends : 0
	p = write_rect(dst, p + 3, sh.rect)
	p = write_color_value(dst, p, sh.fill.kind == .Inherit ? color_transparent() : sh.fill)
	p = write_color_value(dst, p, sh.outline.kind == .Inherit ? color_transparent() : sh.outline)
	p = put_i32(dst, p, sh.outline_width)
	p = put_i32(dst, p, sh.corner_radius)
	if sh.kind == .Picture {
		img := sh.image
		p += copy(dst[p:], img[:])
	}
	if sh.has_text {
		p = put_u16(dst, p, sh.text.default_size)
		p = write_body_props(dst, p, sh.text.body_props)
		p = write_utf8_long(dst, p, sh.text.text)
		if has_text_fmt {
			p = write_v10_formatting(dst, p, sh.text.format)
		}
	}
	if has_ext {
		p = write_ext_object(dst, p, sh.name, sh.hidden, sh.unknown_ext, sh.crop, sh, geometry_ext_of(sh^), shape_links(sh), sh.text.text, sh.transform)
	}
	return p
}

@(private = "file")
write_v10_text_box :: proc(dst: []u8, at: int, b: ^Text_Box) -> int {
	_, has_ext := ext_object_size(b.name, b.hidden, b.unknown_ext, links = &b.field.format, xform = b.transform)
	has_fmt := v10_formatting_has_data(b.field.format)
	flags: u8 = 0
	if b.locked { flags |= TBOX_FLAG_LOCKED }
	if has_fmt { flags |= TBOX_FLAG_HAS_FORMAT }
	if has_ext { flags |= TBOX_FLAG_EXT }

	dst[at] = OBJ_TAG_TEXT_BOX
	p := put_u64(dst, at + 1, u64(b.field.info.id))
	dst[p] = flags
	p = write_rect(dst, p + 1, b.field.rect)
	p = put_u16(dst, p, b.default_size)
	p = write_body_props(dst, p, b.body_props)
	p = write_utf8_long(dst, p, b.field.text)
	if has_fmt {
		p = write_v10_formatting(dst, p, b.field.format)
	}
	if has_ext {
		p = write_ext_object(dst, p, b.name, b.hidden, b.unknown_ext, links = &b.field.format, text = b.field.text, xform = b.transform)
	}
	return p
}

@(private = "file")
write_v10_placeholder :: proc(
	dst: []u8,
	at: int,
	id: dagda.Object_Id,
	kind: Placeholder_Type,
	index: u32,
	has_rect: bool,
	rect: Box_Rect,
	body_props: Text_Body_Props,
	locked: bool,
	has_image: bool,
	image: Image_Hash,
	text: []u8,
	format: Formatting,
	name: Name_Text,
	hidden: bool,
	unknown_ext: []u8 = nil,
) -> int {
	links := format
	_, has_ext := ext_object_size(name, hidden, unknown_ext, links = &links)
	has_fmt := v10_formatting_has_data(format)
	flags: u8 = 0
	if locked { flags |= SPH_FLAG_LOCKED }
	if has_rect { flags |= SPH_FLAG_HAS_RECT }
	if has_fmt { flags |= SPH_FLAG_HAS_FORMAT }
	if has_image { flags |= SPH_FLAG_HAS_IMAGE }
	if has_ext { flags |= SPH_FLAG_EXT }

	dst[at] = OBJ_TAG_PLACEHOLDER
	p := put_u64(dst, at + 1, u64(id))
	dst[p] = u8(kind)
	dst[p + 1] = flags
	p = put_u32(dst, p + 2, index)
	if has_rect {
		p = write_rect(dst, p, rect)
	}
	p = write_body_props(dst, p, body_props)
	if has_image {
		img := image
		p += copy(dst[p:], img[:])
	}
	p = write_utf8_long(dst, p, text)
	if has_fmt {
		p = write_v10_formatting(dst, p, format)
	}
	if has_ext {
		p = write_ext_object(dst, p, name, hidden, unknown_ext, links = &links, text = text)
	}
	return p
}

@(private = "file")
write_art_list :: proc(dst: []u8, at: int, art: []Art_Object) -> int {
	dst[at] = u8(len(art))
	p := at + 1
	for &obj in art {
		switch obj.kind {
		case .Shape:
			p = write_v10_shape(dst, p, &obj.shape)
		case .Text_Box:
			p = write_v10_text_box(dst, p, &obj.box)
		}
	}
	return p
}

@(private = "file")
write_v10_master :: proc(dst: []u8, at: int, m: ^Master) -> int {
	p := put_u64(dst, at, u64(m.id))
	dst[p] = len(m.unknown_ext) > 0 ? MSTR_FLAG_EXT : 0
	dst[p + 1] = m.theme_hint
	p = write_utf8_short(dst, p + 2, m.name)
	for c in m.colors {
		dst[p], dst[p + 1], dst[p + 2] = c.r, c.g, c.b
		p += 3
	}
	for slot in m.color_map {
		dst[p] = u8(slot)
		p += 1
	}
	dst[p] = m.major_font
	dst[p + 1] = m.minor_font
	p = write_background(dst, p + 2, m.background)
	p = write_text_style_list(dst, p, m.title_style)
	p = write_text_style_list(dst, p, m.body_style)
	p = write_text_style_list(dst, p, m.other_style)

	dst[p] = u8(len(m.placeholders))
	p += 1
	for &ph in m.placeholders {
		p = put_u64(dst, p, u64(ph.id))
		dst[p] = u8(ph.kind)
		flags: u8 = 0
		if ph.locked { flags |= MPH_FLAG_LOCKED }
		if ph.has_prompt { flags |= MPH_FLAG_HAS_PROMPT }
		if len(ph.unknown_ext) > 0 { flags |= MPH_FLAG_EXT }
		dst[p + 1] = flags
		p = put_u32(dst, p + 2, ph.index)
		p = write_rect(dst, p, ph.rect)
		p = write_body_props(dst, p, ph.body_props)
		p = write_text_style_list(dst, p, ph.levels)
		if ph.has_prompt {
			p = write_utf8_long(dst, p, ph.prompt_text)
		}
		if len(ph.unknown_ext) > 0 {
			p = write_ext_raw(dst, p, ph.unknown_ext)
		}
	}

	p = write_art_list(dst, p, m.art[:])

	dst[p] = u8(len(m.layouts))
	p += 1
	for &l in m.layouts {
		p = put_u64(dst, p, u64(l.id))
		dst[p] = u8(l.kind)
		lflags: u8 = 0
		if l.show_master_shapes { lflags |= LAYOUT_FLAG_SHOW_MASTER_SHAPES }
		if l.has_color_map_override { lflags |= LAYOUT_FLAG_HAS_COLOR_MAP_OVR }
		if len(l.unknown_ext) > 0 { lflags |= LAYOUT_FLAG_EXT }
		dst[p + 1] = lflags
		p = write_utf8_short(dst, p + 2, l.name)
		if l.has_color_map_override {
			for slot in l.color_map_override {
				dst[p] = u8(slot)
				p += 1
			}
		}
		p = write_background(dst, p, l.background)
		dst[p] = u8(len(l.placeholders))
		p += 1
		for &lph in l.placeholders {
			p = put_u64(dst, p, u64(lph.id))
			dst[p] = u8(lph.kind)
			phflags: u8 = 0
			if lph.locked { phflags |= LPH_FLAG_LOCKED }
			if lph.has_rect { phflags |= LPH_FLAG_HAS_RECT }
			if len(lph.unknown_ext) > 0 { phflags |= LPH_FLAG_EXT }
			dst[p + 1] = phflags
			p = put_u32(dst, p + 2, lph.index)
			if lph.has_rect {
				p = write_rect(dst, p, lph.rect)
			}
			p = write_body_props(dst, p, lph.body_props)
			p = write_text_style_list(dst, p, lph.levels)
			if len(lph.unknown_ext) > 0 {
				p = write_ext_raw(dst, p, lph.unknown_ext)
			}
		}
		p = write_art_list(dst, p, l.art[:])
		if len(l.unknown_ext) > 0 {
			p = write_ext_raw(dst, p, l.unknown_ext)
		}
	}
	if len(m.unknown_ext) > 0 {
		p = write_ext_raw(dst, p, m.unknown_ext)
	}
	return p
}

@(private = "file")
write_v10_slide :: proc(dst: []u8, at: int, s: ^Slide) -> int {
	has_notes_fmt := v10_formatting_has_data(s.notes.format)
	flags: u8 = 0
	if s.hidden { flags |= SLIDE_FLAG_HIDDEN }
	if s.show_master_shapes { flags |= SLIDE_FLAG_SHOW_MASTER_SHAPES }
	if s.has_footer_override { flags |= SLIDE_FLAG_HAS_FOOTER_OVR }
	if has_notes_fmt { flags |= SLIDE_FLAG_HAS_NOTES_FMT }
	objs: [MAX_LAYERS]Wire_Obj
	count := slide_wire_objects(s, &objs)
	gsz := slide_groups_size(s, objs[:count])
	ssz := slide_stacks_size(s, objs[:count])
	if len(s.unknown_ext) > 0 || gsz > 0 || ssz > 0 { flags |= SLIDE_FLAG_EXT }

	p := put_u64(dst, at, u64(s.id))
	p = put_u64(dst, p, u64(s.layout_id))
	dst[p] = flags
	p = write_background(dst, p + 1, s.background)
	if s.has_footer_override {
		p = write_header_footer(dst, p, s.footer)
	}
	p = put_u64(dst, p, u64(s.notes.info.id))
	p = write_utf8_long(dst, p, s.notes.text)
	if has_notes_fmt {
		p = write_v10_formatting(dst, p, s.notes.format)
	}

	p = put_u16(dst, p, u16(count))
	for obj in objs[:count] {
		switch obj.kind {
		case .Title, .Body, .Extra_PH:
			ph := &s.placeholders[obj.index]
			p = write_v10_placeholder(
				dst, p, ph.field.info.id, ph.kind, ph.index,
				ph.has_rect, ph.field.rect, ph.body_props,
				ph.locked, ph.has_image, ph.image, ph.field.text, ph.field.format,
				ph.name, ph.hidden, ph.unknown_ext,
			)
		case .Shape:
			p = write_v10_shape(dst, p, &s.shapes[obj.index])
		case .Box:
			p = write_v10_text_box(dst, p, &s.boxes[obj.index])
		}
	}
	if len(s.unknown_ext) > 0 || gsz > 0 || ssz > 0 {
		p = put_u32(dst, p, u32(u64(len(s.unknown_ext)) + (gsz > 0 ? 3 + gsz : 0) + (ssz > 0 ? 3 + ssz : 0)))
		if gsz > 0 {
			dst[p] = EXT_SUBTAG_SLIDE_GROUPS
			p = put_u16(dst, p + 1, u16(gsz))
			p = write_slide_groups(dst, p, s, objs[:count])
		}
		if ssz > 0 {
			dst[p] = EXT_SUBTAG_SLIDE_STACKS
			p = put_u16(dst, p + 1, u16(ssz))
			p = write_slide_stacks(dst, p, s, objs[:count])
		}
		p += copy(dst[p:], s.unknown_ext)
	}
	return p
}

v10_saved_size_with_pictures :: proc(d: ^Deck, used: map[Image_Hash]bool, defer_validation := false) -> (int, Codec_Error) {
	sz, err := v10_compute_sizes(d, used, defer_validation)
	if err != .None { return 0, err }
	return int(sz.total), .None
}

write_v10_document_payload :: proc(d: ^Deck, dst: []u8, used: map[Image_Hash]bool, staged: []Staged_Picture = nil) {
	sz, err := v10_compute_sizes(d, used, defer_validation = true)
	assert(err == .None && int(sz.total) == len(dst))

	at := copy(dst, FORMAT_MAGIC)
	at = put_u32(dst, at, FORMAT_VERSION_V10)
	at = put_u32(dst, at, u32(d.count))

	if sz.has_slsz {
		at = write_section_header(dst, at, TAG_SLSZ, sz.slsz_payload)
		sw := d.slide_width != 0 ? d.slide_width : SLIDE_WIDTH_EMU
		sh := d.slide_height != 0 ? d.slide_height : SLIDE_HEIGHT_EMU
		at = put_i32(dst, at, sw)
		at = put_i32(dst, at, sh)
	}

	if sz.has_font {
		at = write_section_header(dst, at, TAG_FONT, sz.font_payload)
		dst[at] = d.fonts.count
		dst[at + 1] = d.fonts.default_family
		at += 2
		for &name in d.fonts.names[:d.fonts.count] {
			dst[at] = name.length
			at += 1 + copy(dst[at + 1:], name.bytes[:name.length])
		}
	}

	// MSTR (required)
	at = write_section_header(dst, at, TAG_MSTR, sz.mstr_payload)
	dst[at] = u8(len(d.masters))
	at += 1
	for &m in d.masters {
		at = write_v10_master(dst, at, &m)
	}

	if sz.has_hdrf {
		at = write_section_header(dst, at, TAG_HDRF, sz.hdrf_payload)
		at = write_header_footer(dst, at, d.footer)
	}

	// SLDS (required)
	at = write_section_header(dst, at, TAG_SLDS, sz.slds_payload)
	for id in d.order[:d.count] {
		slide := slide_by_id(d, id)
		at = write_v10_slide(dst, at, slide)
	}

	if sz.has_gude {
		at = write_section_header(dst, at, TAG_GUDE, sz.gude_payload)
		at = put_i32(dst, at, d.grid_spacing)
		dst[at] = u8(len(d.guides))
		at += 1
		for g in d.guides {
			dst[at] = u8(g.orientation)
			at = put_i32(dst, at + 1, g.position)
		}
	}

	if sz.has_cmnt {
		at = write_section_header(dst, at, TAG_CMNT, sz.cmnt_payload)
		at = write_comments_section(d, dst, at)
	}

	if sz.has_aset {
		at = write_section_header(dst, at, TAG_ASET, sz.aset_payload)
		index := 0
		for &pic in d.pictures {
			if !used[pic.hash] { continue }
			at += copy(dst[at:], pic.hash[:])
			at = put_u32(dst, at, u32(len(pic.bytes)))
			destination := dst[at:][:len(pic.bytes)]
			if staged != nil {
				assert(staged[index].picture.hash == pic.hash)
				staged[index].destination = destination
				index += 1
			} else {
				copy(destination, pic.bytes)
			}
			at += len(destination)
		}
	}

	for usec in d.unknown_sections {
		at = write_section_header(dst, at, usec.tag, u64(len(usec.payload)))
		at += copy(dst[at:], usec.payload)
	}

	assert(at + FORMAT_CHECKSUM_SIZE == len(dst))
}

// --- Readers & Validators ---

@(private = "file")
valid_tag_bytes :: proc(tag: [4]u8) -> (critical: bool, ok: bool) {
	if tag[0] >= 'A' && tag[0] <= 'Z' {
		critical = true
	} else if tag[0] >= 'a' && tag[0] <= 'z' {
		critical = false
	} else {
		return false, false
	}
	for i in 1 ..< 4 {
		b := tag[i]
		good := (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') || (b >= '0' && b <= '9') || b == '_'
		if !good { return false, false }
	}
	return critical, true
}

@(private = "file")
read_rect :: proc(r: ^V10_Reader, slide_w, slide_h: i32) -> (rect: Box_Rect, err: Codec_Error) {
	x := r_i32(r) or_return
	y := r_i32(r) or_return
	w := r_i32(r) or_return
	h := r_i32(r) or_return
	rect = Box_Rect{x, y, w, h}
	if !valid_rect_in(rect, slide_w, slide_h) {
		return {}, .Corrupt
	}
	return rect, .None
}

@(private = "file")
read_utf8_short :: proc(r: ^V10_Reader, allow_empty := true) -> (out: Name_Text, err: Codec_Error) {
	n := r_u8(r) or_return
	if int(n) > MAX_NAME_BYTES || (!allow_empty && n == 0) { return {}, .Corrupt }
	raw := r_bytes(r, u64(n)) or_return
	s := string(raw)
	if !utf8.valid_string(s) { return {}, .Invalid_Text }
	for c in s {
		if c < 0x20 || c == 0x7F || c == 0xFFFE || c == 0xFFFF { return {}, .Corrupt }
	}
	out.length = n
	copy(out.bytes[:], raw)
	return out, .None
}

@(private = "file")
read_utf8_long :: proc(r: ^V10_Reader) -> (raw: []u8, err: Codec_Error) {
	n := r_u32(r) or_return
	raw = r_bytes(r, u64(n)) or_return
	if !utf8.valid_string(string(raw)) { return nil, .Invalid_Text }
	return raw, .None
}

@(private = "file")
read_color_value :: proc(r: ^V10_Reader, allow_inherit := true) -> (cv: Color_Value, err: Codec_Error) {
	raw := r_bytes(r, 8) or_return
	if raw[0] > u8(Color_Kind.Scheme) { return {}, .Corrupt }
	cv = Color_Value{
		kind = Color_Kind(raw[0]),
		role = Color_Role(raw[1]),
		tint = get_i16(raw, 2),
		rgba = {raw[4], raw[5], raw[6], raw[7]},
	}
	if !valid_color_value(cv, allow_inherit) { return {}, .Corrupt }
	return cv, .None
}

@(private = "file")
read_background :: proc(r: ^V10_Reader, allow_inherit: bool, needed_images: ^map[Image_Hash]bool) -> (bg: Background, err: Codec_Error) {
	k := r_u8(r) or_return
	if k > u8(Background_Kind.Picture) { return {}, .Corrupt }
	bg = Background{kind = Background_Kind(k)}
	switch bg.kind {
	case .Inherit:
		if !allow_inherit { return {}, .Corrupt }
	case .Solid:
		bg.color = read_color_value(r, allow_inherit = false) or_return
	case .Picture:
		fit := r_u8(r) or_return
		if fit > u8(Background_Fit.Fit) { return {}, .Corrupt }
		bg.fit = Background_Fit(fit)
		bg.color = read_color_value(r, allow_inherit = false) or_return
		img := r_bytes(r, 32) or_return
		copy(bg.image[:], img)
		if bg.image == {} { return {}, .Corrupt }
		if needed_images != nil {
			needed_images^[bg.image] = true
		}
	}
	return bg, .None
}

@(private = "file")
read_v10_character :: proc(r: ^V10_Reader, families: u8) -> (c: Character, err: Codec_Error) {
	raw := r_bytes(r, V10_CHARACTER_BYTES) or_return
	if raw[3] != 0 { return {}, .Corrupt } // reserved byte
	c = Character{
		bits         = raw[0],
		bits_mask    = raw[1],
		family       = raw[2],
		size         = get_u16(raw, 4),
		ink          = get_u32(raw, 6),
		highlight    = get_u32(raw, 10),
		char_spacing = get_i16(raw, 14),
	}
	if !valid_character(c, families, require_mask = true) { return {}, .Corrupt }
	return c, .None
}

@(private = "file")
read_para_style :: proc(r: ^V10_Reader) -> (ps: Paragraph_Style, err: Codec_Error) {
	mask := r_u8(r) or_return
	if mask == 0 || (mask & ~PARA_MASK_ALL) != 0 { return {}, .Corrupt }
	ps = Paragraph_Style{mask = mask}
	if mask & PARA_ALIGN != 0 {
		a := r_u8(r) or_return
		if a < u8(Paragraph_Align.Left) || a > u8(Paragraph_Align.Justify) { return {}, .Corrupt }
		ps.align = Paragraph_Align(a)
	}
	if mask & PARA_BULLET != 0 {
		bk := r_u8(r) or_return
		if bk < u8(Bullet_Kind.None) || bk > u8(Bullet_Kind.Roman_Upper) { return {}, .Corrupt }
		ps.bullet_kind = Bullet_Kind(bk)
		if ps.bullet_kind == .Char {
			ch := r_u32(r) or_return
			if ch == 0 || ch > 0x10FFFF || !utf8.valid_rune(rune(ch)) { return {}, .Corrupt }
			ps.bullet_char = rune(ch)
		}
	}
	if mask & PARA_LEVEL != 0 {
		lvl := r_u8(r) or_return
		if lvl >= MAX_TEXT_LEVELS { return {}, .Corrupt }
		ps.level = lvl
	}
	if mask & PARA_MARGIN_LEFT != 0 {
		ml := r_i32(r) or_return
		if ml < 0 { return {}, .Corrupt }
		ps.margin_left = ml
	}
	if mask & PARA_INDENT != 0 {
		ps.indent = r_i32(r) or_return
	}
	if mask & PARA_LINE_SPACING != 0 {
		ls := r_u16(r) or_return
		if ls < 500 || ls > 10000 { return {}, .Corrupt }
		ps.line_spacing = ls
	}
	if mask & PARA_SPACE != 0 {
		sb := r_u16(r) or_return
		sa := r_u16(r) or_return
		if sb > 40000 || sa > 40000 { return {}, .Corrupt }
		ps.space_before = sb
		ps.space_after = sa
	}
	return ps, .None
}

@(private = "file")
read_body_props :: proc(r: ^V10_Reader) -> (bp: Text_Body_Props, err: Codec_Error) {
	flags := r_u8(r) or_return
	if flags & ~u8(0x07) != 0 { return {}, .Corrupt }
	bp = Text_Body_Props{
		valign     = Text_V_Align(flags & 0x03),
		has_insets = (flags & 0x04) != 0,
	}
	if bp.has_insets {
		for &v in bp.insets {
			val := r_i32(r) or_return
			if val < 0 { return {}, .Corrupt }
			v = val
		}
	}
	return bp, .None
}

@(private = "file")
read_text_style_list :: proc(r: ^V10_Reader, families: u8) -> (list: Text_Style_List, err: Codec_Error) {
	mask := r_u16(r) or_return
	if mask & ~u16((1 << MAX_TEXT_LEVELS) - 1) != 0 { return {}, .Corrupt }
	for i in 0 ..< MAX_TEXT_LEVELS {
		if mask & (u16(1) << uint(i)) == 0 { continue }
		lflags := r_u8(r) or_return
		if lflags == 0 || lflags & ~u8(0x03) != 0 { return {}, .Corrupt }
		if lflags & 0x01 != 0 {
			list[i].paragraph = read_para_style(r) or_return
		}
		if lflags & 0x02 != 0 {
			c := read_v10_character(r, families) or_return
			if c == {} { return {}, .Corrupt }
			list[i].character = c
		}
	}
	return list, .None
}

@(private = "file")
read_v10_formatting :: proc(
	r: ^V10_Reader,
	text: string,
	families: u8,
	alloc: mem.Allocator,
	materialize: bool,
) -> (f: Formatting, err: Codec_Error) {
	defer if err != .None { free_format(f); f = {} }
	run_count := r_u32(r) or_return
	para_count := r_u32(r) or_return
	if run_count == 0 && para_count == 0 { return {}, .Corrupt }

	if materialize {
		f.runs.allocator = alloc
		f.aligns.allocator = alloc
		f.paragraphs.allocator = alloc
		if u64(run_count) * V10_RUN_BYTES > u64(r_rem(r)) { return {}, .Truncated }
		if reserve(&f.runs, int(run_count)) != nil { return {}, .Alloc_Failed }
	}

	boundary, previous_end := 0, -1
	previous_style: Character
	it := utf8.decode_grapheme_iterator_make(text)
	for _ in 0 ..< run_count {
		start_u := r_u32(r) or_return
		end_u := r_u32(r) or_return
		style := read_v10_character(r, families) or_return
		if u64(start_u) >= u64(end_u) || u64(end_u) > u64(len(text)) || style == {} {
			return {}, .Corrupt
		}
		start, end := int(start_u), int(end_u)
		if start < previous_end || (start == previous_end && style == previous_style) {
			return {}, .Corrupt
		}
		for edge in ([2]int{start, end}) {
			for boundary < edge {
				cluster, _, ok := utf8.decode_grapheme_iterate(&it)
				if !ok { return {}, .Corrupt }
				boundary += len(cluster)
			}
			if boundary != edge { return {}, .Corrupt }
		}
		previous_end, previous_style = end, style
		if materialize {
			append(&f.runs, Run{start = start, end = end, style = style})
		}
	}

	total_paras := paragraph_at(text, len(text)) + 1
	if materialize {
		if u64(para_count) * 5 > u64(r_rem(r)) { return {}, .Truncated }
		if reserve(&f.paragraphs, int(para_count)) != nil { return {}, .Alloc_Failed }
	}
	last_para := -1
	for _ in 0 ..< para_count {
		idx_u := r_u32(r) or_return
		ps := read_para_style(r) or_return
		if u64(idx_u) >= u64(total_paras) || int(idx_u) <= last_para {
			return {}, .Corrupt
		}
		idx := int(idx_u)
		last_para = idx
		if materialize {
			append(&f.paragraphs, Paragraph_Entry{paragraph = idx, style = ps})
		}
	}
	if materialize {
		if !sync_aligns_from_paragraphs(&f) { return {}, .Alloc_Failed }
	}
	return f, .None
}

@(private = "file")
read_header_footer :: proc(
	r: ^V10_Reader,
	is_slide_override: bool,
	alloc: mem.Allocator,
	materialize: bool,
) -> (hf: Header_Footer, err: Codec_Error) {
	defer if err != .None { free_header_footer(hf, alloc); hf = {} }
	flags := r_u8(r) or_return
	if flags & ~FOOTER_FLAGS_ALL != 0 { return {}, .Corrupt }
	if is_slide_override && (flags & FOOTER_DONT_SHOW_ON_TITLE != 0) { return {}, .Corrupt }
	df := r_u8(r) or_return
	if df > u8(Date_Format.Month_Year) { return {}, .Corrupt }
	date_len := r_u16(r) or_return
	if date_len > MAX_FOOTER_BYTES { return {}, .Corrupt }
	date_raw := r_bytes(r, u64(date_len)) or_return
	if !utf8.valid_string(string(date_raw)) { return {}, .Invalid_Text }
	footer_len := r_u16(r) or_return
	if footer_len > MAX_FOOTER_BYTES { return {}, .Corrupt }
	footer_raw := r_bytes(r, u64(footer_len)) or_return
	if !utf8.valid_string(string(footer_raw)) { return {}, .Invalid_Text }

	hf.flags = flags
	hf.date_format = Date_Format(df)
	if materialize {
		if len(date_raw) > 0 {
			dt, cerr := clone_text(string(date_raw), alloc)
			if cerr != .None { return {}, .Alloc_Failed }
			hf.date_text = dt
		}
		if len(footer_raw) > 0 {
			ft, cerr := clone_text(string(footer_raw), alloc)
			if cerr != .None { return {}, .Alloc_Failed }
			hf.footer_text = ft
		}
	}
	return hf, .None
}

@(private = "file")
read_ext_block :: proc(
	r: ^V10_Reader,
	allow_object_tags: bool,
	alloc: mem.Allocator = {},
	materialize := false,
	groups: ^[]u8 = nil, // a slide's: receives its SLIDE_GROUPS payload
	stacks: ^[]u8 = nil, // a slide's: receives its SLIDE_STACKS payload
	crop: ^Picture_Crop = nil, // a picture shape's: receives its PICTURE_CROP
	geom: ^Geometry_Ext = nil, // a rectangle's: receives its SHAPE_GEOMETRY
	alt: ^Picture_Alt_Read = nil, // a picture shape's: receives its PICTURE_ALT
	links: ^[]u8 = nil, // a slide text record's: receives its TEXT_LINKS payload
	xform: ^Object_Transform = nil, // a shape's or text box's: receives its OBJECT_TRANSFORM
) -> (name: Name_Text, hidden: bool, unknown_ext: []u8, err: Codec_Error) {
	byte_len := r_u32(r) or_return
	if byte_len == 0 { return {}, false, nil, .Corrupt }
	block := r_bytes(r, u64(byte_len)) or_return
	er := V10_Reader{data = block}
	seen_name := false
	seen_hidden := false
	seen_xform := false
	unknown_bytes := 0
	for r_rem(&er) > 0 {
		if r_rem(&er) < 3 { return {}, false, nil, .Corrupt }
		sub_tag := r_u8(&er) or_return
		sub_len := r_u16(&er) or_return
		if sub_tag == 0x00 { return {}, false, nil, .Corrupt }
		if int(sub_len) > r_rem(&er) { return {}, false, nil, .Corrupt }
		payload := r_bytes(&er, u64(sub_len)) or_return
		if allow_object_tags && sub_tag == EXT_SUBTAG_OBJECT_NAME {
			if seen_name || sub_len == 0 || sub_len > MAX_NAME_BYTES { return {}, false, nil, .Corrupt }
			seen_name = true
			s := string(payload)
			if !utf8.valid_string(s) { return {}, false, nil, .Invalid_Text }
			for c in s {
				if c < 0x20 || c == 0x7F || c == 0xFFFE || c == 0xFFFF { return {}, false, nil, .Corrupt }
			}
			name.length = u8(sub_len)
			copy(name.bytes[:], payload)
		} else if allow_object_tags && sub_tag == EXT_SUBTAG_OBJECT_HIDDEN {
			if seen_hidden || sub_len != 1 || payload[0] > 1 { return {}, false, nil, .Corrupt }
			seen_hidden = true
			hidden = payload[0] == 1
		} else if groups != nil && sub_tag == EXT_SUBTAG_SLIDE_GROUPS {
			if len(groups^) > 0 || sub_len == 0 { return {}, false, nil, .Corrupt }
			groups^ = payload
		} else if stacks != nil && sub_tag == EXT_SUBTAG_SLIDE_STACKS {
			if len(stacks^) > 0 || sub_len == 0 { return {}, false, nil, .Corrupt }
			stacks^ = payload
		} else if crop != nil && sub_tag == EXT_SUBTAG_PICTURE_CROP {
			if crop^ != {} || sub_len != 16 { return {}, false, nil, .Corrupt }
			cr := V10_Reader{data = payload}
			c: Picture_Crop
			c.left = r_i32(&cr) or_return
			c.top = r_i32(&cr) or_return
			c.right = r_i32(&cr) or_return
			c.bottom = r_i32(&cr) or_return
			if c == {} { return {}, false, nil, .Corrupt }
			crop^ = c
		} else if geom != nil && geometry_ext_known(sub_tag, payload) {
			if geom.geometry != .None { return {}, false, nil, .Corrupt }
			geom^ = read_geometry_ext(payload) or_return
		} else if alt != nil && sub_tag == EXT_SUBTAG_PICTURE_ALT {
			if e := read_picture_alt_payload(alt, payload); e != .None { return {}, false, nil, e }
		} else if links != nil && sub_tag == EXT_SUBTAG_TEXT_LINKS {
			if len(links^) > 0 || sub_len == 0 { return {}, false, nil, .Corrupt }
			links^ = payload
		} else if xform != nil && sub_tag == EXT_SUBTAG_OBJECT_TRANSFORM {
			// Written only when not upright; flag bits other than the two flips are reserved.
			if seen_xform || sub_len != OBJECT_TRANSFORM_BYTES { return {}, false, nil, .Corrupt }
			seen_xform = true
			xr := V10_Reader{data = payload}
			rot := r_u32(&xr) or_return
			flags := r_u8(&xr) or_return
			t := Object_Transform{rotation = i32(rot), flip_h = flags & 1 != 0, flip_v = flags & 2 != 0}
			if rot >= FULL_TURN || flags & ~u8(3) != 0 || t == {} { return {}, false, nil, .Corrupt }
			xform^ = t
		} else if sub_tag & 0x80 != 0 {
			return {}, false, nil, .Unsupported_Version
		} else {
			unknown_bytes += 3 + int(sub_len)
		}
	}
	if materialize && unknown_bytes > 0 {
		buf, aerr := make([]u8, unknown_bytes, alloc)
		if aerr != nil { return {}, false, nil, .Alloc_Failed }
		p := 0
		er2 := V10_Reader{data = block}
		for r_rem(&er2) > 0 {
			entry_start := er2.pos
			sub_tag, _ := r_u8(&er2)
			sub_len, _ := r_u16(&er2)
			payload2, _ := r_bytes(&er2, u64(sub_len))
			known := geom != nil && geometry_ext_known(sub_tag, payload2) || allow_object_tags && (sub_tag == EXT_SUBTAG_OBJECT_NAME || sub_tag == EXT_SUBTAG_OBJECT_HIDDEN) || groups != nil && sub_tag == EXT_SUBTAG_SLIDE_GROUPS || stacks != nil && sub_tag == EXT_SUBTAG_SLIDE_STACKS || crop != nil && sub_tag == EXT_SUBTAG_PICTURE_CROP || alt != nil && sub_tag == EXT_SUBTAG_PICTURE_ALT || links != nil && sub_tag == EXT_SUBTAG_TEXT_LINKS || xform != nil && sub_tag == EXT_SUBTAG_OBJECT_TRANSFORM
			if !known {
				p += copy(buf[p:], block[entry_start:er2.pos])
			}
		}
		unknown_ext = buf
	}
	return name, hidden, unknown_ext, .None
}

@(private = "file")
register_id :: proc(ids: ^map[u64]bool, id: u64) -> Codec_Error {
	if id == 0 { return .Invalid_Id }
	if ids != nil {
		if ids^[id] { return .Duplicate_Id }
		ids^[id] = true
	}
	return .None
}

@(private = "file")
PH_Key :: struct {
	kind:  Placeholder_Type,
	index: u32,
}

@(private = "file")
read_v10_shape :: proc(
	r: ^V10_Reader,
	slide_w, slide_h: i32,
	families: u8,
	ids: ^map[u64]bool,
	needed_images: ^map[Image_Hash]bool,
	revision: dagda.Revision,
	alloc: mem.Allocator,
	materialize: bool,
) -> (sh: Shape, err: Codec_Error) {
	defer if err != .None && materialize { free_shape(sh, alloc); sh = {} }

	id := r_u64(r) or_return
	register_id(ids, id) or_return
	kind_u := r_u8(r) or_return
	if kind_u > u8(Shape_Kind.Picture) { return {}, .Corrupt }
	flags := r_u8(r) or_return
	if flags & ~(SHAPE_FLAG_LOCKED | SHAPE_FLAG_HAS_TEXT | SHAPE_FLAG_HAS_TEXT_FMT | SHAPE_FLAG_EXT) != 0 {
		return {}, .Corrupt
	}
	line_ends := r_u8(r) or_return
	kind := Shape_Kind(kind_u)
	if kind == .Line {
		if line_ends >= 16 { return {}, .Corrupt }
	} else {
		if line_ends != 0 { return {}, .Corrupt }
	}
	has_text := (flags & SHAPE_FLAG_HAS_TEXT) != 0
	has_text_fmt := (flags & SHAPE_FLAG_HAS_TEXT_FMT) != 0
	if has_text && kind != .Rectangle && kind != .Ellipse { return {}, .Corrupt }
	if has_text_fmt && !has_text { return {}, .Corrupt }

	rect := read_rect(r, slide_w, slide_h) or_return
	fill := read_color_value(r, allow_inherit = false) or_return
	outline := read_color_value(r, allow_inherit = false) or_return
	outline_w := r_i32(r) or_return
	corner_r := r_i32(r) or_return
	if outline_w < 0 || corner_r < 0 { return {}, .Corrupt }

	sh = {
		id            = dagda.Object_Id(id),
		revision      = revision,
		kind          = kind,
		rect          = rect,
		fill          = fill,
		outline       = outline,
		outline_width = outline_w,
		corner_radius = corner_r,
		line_ends     = line_ends,
		locked        = (flags & SHAPE_FLAG_LOCKED) != 0,
		has_text      = has_text,
	}

	if kind == .Picture {
		img := r_bytes(r, 32) or_return
		copy(sh.image[:], img)
		if sh.image == {} { return {}, .Corrupt }
		if needed_images != nil { needed_images^[sh.image] = true }
	}

	txt_raw: []u8
	if has_text {
		def_sz := r_u16(r) or_return
		if def_sz > 40000 { return {}, .Corrupt }
		bp := read_body_props(r) or_return
		txt_raw = read_utf8_long(r) or_return
		fmt_val: Formatting
		if has_text_fmt {
			fmt_val = read_v10_formatting(r, string(txt_raw), families, alloc, materialize) or_return
		}
		sh.text.default_size = def_sz
		sh.text.body_props = bp
		sh.text.format = fmt_val
		if materialize && len(txt_raw) > 0 {
			cloned, cerr := clone_text(string(txt_raw), alloc)
			if cerr != .None { return {}, .Alloc_Failed }
			sh.text.text = cloned
		}
	}

	if flags & SHAPE_FLAG_EXT != 0 {
		crop: Picture_Crop
		geom: Geometry_Ext
		alt: Picture_Alt_Read
		is_picture := kind == .Picture
		links: []u8
		xform: Object_Transform
		sh.name, sh.hidden, sh.unknown_ext = read_ext_block(r, allow_object_tags = true, alloc = alloc, materialize = materialize, crop = is_picture ? &crop : nil, geom = kind == .Rectangle ? &geom : nil, alt = is_picture ? &alt : nil, links = r.links && has_text ? &links : nil, xform = &xform) or_return
		// A line's flips are its line_ends.
		if kind == .Line && (xform.flip_h || xform.flip_v) { err = .Corrupt; return }
		sh.transform = xform
		if len(links) > 0 {
			read_text_links(links, string(txt_raw), &sh.text.format, materialize ? r.pool : nil, alloc) or_return
		}
		if crop != {} && !valid_picture_crop(sh.rect, crop) { return {}, .Corrupt }
		sh.crop = crop
		sh.geometry, sh.adjust = geom.geometry, geom.adjust
		sh.decorative = alt.decorative
		if materialize && len(alt.text) > 0 {
			text, cerr := clone_bytes(alt.text, alloc)
			if cerr != .None { free_shape(sh, alloc); return {}, .Alloc_Failed }
			sh.alt_text = text
		}
	}
	return sh, .None
}

@(private = "file")
read_v10_text_box :: proc(
	r: ^V10_Reader,
	slide_w, slide_h: i32,
	families: u8,
	ids: ^map[u64]bool,
	revision: dagda.Revision,
	alloc: mem.Allocator,
	materialize: bool,
) -> (box: Text_Box, err: Codec_Error) {
	defer if err != .None && materialize {
		free_text_box(box, alloc)
		box = {}
	}

	id := r_u64(r) or_return
	register_id(ids, id) or_return
	flags := r_u8(r) or_return
	if flags & ~(TBOX_FLAG_LOCKED | TBOX_FLAG_HAS_FORMAT | TBOX_FLAG_EXT) != 0 {
		return {}, .Corrupt
	}
	rect := read_rect(r, slide_w, slide_h) or_return
	def_sz := r_u16(r) or_return
	if def_sz > 40000 { return {}, .Corrupt }
	bp := read_body_props(r) or_return
	txt_raw := read_utf8_long(r) or_return
	fmt_val: Formatting
	if flags & TBOX_FLAG_HAS_FORMAT != 0 {
		fmt_val = read_v10_formatting(r, string(txt_raw), families, alloc, materialize) or_return
	}
	name: Name_Text
	hidden := false
	unknown_ext: []u8
	xform: Object_Transform
	if flags & TBOX_FLAG_EXT != 0 {
		links: []u8
		name, hidden, unknown_ext = read_ext_block(r, allow_object_tags = true, alloc = alloc, materialize = materialize, links = r.links ? &links : nil, xform = &xform) or_return
		if len(links) > 0 {
			if e := read_text_links(links, string(txt_raw), &fmt_val, materialize ? r.pool : nil, alloc); e != .None {
				free_format(fmt_val)
				delete(unknown_ext, alloc)
				return {}, e
			}
		}
	}

	box = {
		field = {
			info     = {id = dagda.Object_Id(id), role = ROLE_TEXT_BOX},
			revision = revision,
			rect     = rect,
			format   = fmt_val,
		},
		live         = true,
		default_size = def_sz,
		body_props   = bp,
		transform    = xform,
		locked       = (flags & TBOX_FLAG_LOCKED) != 0,
		name         = name,
		hidden       = hidden,
		unknown_ext  = unknown_ext,
	}
	if materialize {
		cloned, cerr := clone_text(string(txt_raw), alloc)
		if cerr != .None { return {}, .Alloc_Failed }
		box.field.text = cloned
	}
	return box, .None
}

@(private = "file")
read_v10_slide_placeholder :: proc(
	r: ^V10_Reader,
	slide_w, slide_h: i32,
	families: u8,
	ids: ^map[u64]bool,
	needed_images: ^map[Image_Hash]bool,
	revision: dagda.Revision,
	alloc: mem.Allocator,
	materialize: bool,
) -> (ph: Slide_Placeholder, err: Codec_Error) {
	defer if err != .None && materialize {
		free_slide_placeholder(ph, alloc)
		ph = {}
	}

	id := r_u64(r) or_return
	register_id(ids, id) or_return
	kind_u := r_u8(r) or_return
	if kind_u > u8(Placeholder_Type.Slide_Number) { return {}, .Corrupt }
	flags := r_u8(r) or_return
	if flags & ~(SPH_FLAG_LOCKED | SPH_FLAG_HAS_RECT | SPH_FLAG_HAS_FORMAT | SPH_FLAG_HAS_IMAGE | SPH_FLAG_EXT) != 0 {
		return {}, .Corrupt
	}
	index := r_u32(r) or_return
	kind := Placeholder_Type(kind_u)
	has_rect := (flags & SPH_FLAG_HAS_RECT) != 0
	has_fmt := (flags & SPH_FLAG_HAS_FORMAT) != 0
	has_image := (flags & SPH_FLAG_HAS_IMAGE) != 0
	if has_image && kind != .Picture { return {}, .Corrupt }

	rect: Box_Rect
	if has_rect {
		rect = read_rect(r, slide_w, slide_h) or_return
	}
	bp := read_body_props(r) or_return
	image: Image_Hash
	if has_image {
		img := r_bytes(r, 32) or_return
		copy(image[:], img)
		if image == {} { return {}, .Corrupt }
		if needed_images != nil { needed_images^[image] = true }
	}
	txt_raw := read_utf8_long(r) or_return
	fmt_val: Formatting
	if has_fmt {
		fmt_val = read_v10_formatting(r, string(txt_raw), families, alloc, materialize) or_return
	}
	name: Name_Text
	hidden := false
	unknown_ext: []u8
	if flags & SPH_FLAG_EXT != 0 {
		links: []u8
		name, hidden, unknown_ext = read_ext_block(r, allow_object_tags = true, alloc = alloc, materialize = materialize, links = r.links ? &links : nil) or_return
		if len(links) > 0 {
			if e := read_text_links(links, string(txt_raw), &fmt_val, materialize ? r.pool : nil, alloc); e != .None {
				free_format(fmt_val)
				delete(unknown_ext, alloc)
				return {}, e
			}
		}
	}

	ph = {
		field = {
			info     = {id = dagda.Object_Id(id), role = ROLE_PLACEHOLDER},
			revision = revision,
			rect     = rect,
			format   = fmt_val,
		},
		kind        = kind,
		index       = index,
		has_rect    = has_rect,
		body_props  = bp,
		locked      = (flags & SPH_FLAG_LOCKED) != 0,
		has_image   = has_image,
		image       = image,
		name        = name,
		hidden      = hidden,
		unknown_ext = unknown_ext,
	}
	if materialize {
		cloned, cerr := clone_text(string(txt_raw), alloc)
		if cerr != .None { return {}, .Alloc_Failed }
		ph.field.text = cloned
	}
	return ph, .None
}

@(private = "file")
read_art_list :: proc(
	r: ^V10_Reader,
	slide_w, slide_h: i32,
	families: u8,
	ids: ^map[u64]bool,
	needed_images: ^map[Image_Hash]bool,
	revision: dagda.Revision,
	alloc: mem.Allocator,
	materialize: bool,
) -> (art: [dynamic]Art_Object, err: Codec_Error) {
	defer if err != .None && materialize {
		for a in art { free_art_object(a, alloc) }
		delete(art)
		art = nil
	}
	count := r_u8(r) or_return
	if int(count) > MAX_ART_OBJECTS { return nil, .Document_Too_Large }
	if materialize {
		art.allocator = alloc
		if reserve(&art, int(count)) != nil { return nil, .Alloc_Failed }
	}
	for _ in 0 ..< int(count) {
		tag := r_u8(r) or_return
		switch tag {
		case OBJ_TAG_SHAPE:
			sh := read_v10_shape(r, slide_w, slide_h, families, ids, needed_images, revision, alloc, materialize) or_return
			if materialize { append(&art, Art_Object{kind = .Shape, shape = sh}) }
		case OBJ_TAG_TEXT_BOX:
			tb := read_v10_text_box(r, slide_w, slide_h, families, ids, revision, alloc, materialize) or_return
			if materialize { append(&art, Art_Object{kind = .Text_Box, box = tb}) }
		case:
			return nil, .Corrupt
		}
	}
	return art, .None
}

@(private = "file")
read_v10_font_section :: proc(data: []u8, out: ^Font_Table) -> Codec_Error {
	r := V10_Reader{data = data}
	count := r_u8(&r) or_return
	if count == 0 { return .Corrupt }
	if int(count) > MAX_FAMILIES { return .Document_Too_Large }
	def_fam := r_u8(&r) or_return
	if def_fam > count { return .Corrupt }
	table: Font_Table
	for i in 0 ..< int(count) {
		name := read_utf8_short(&r, allow_empty = false) or_return
		id, ok := intern_font(&table, name_string(&name))
		if !ok || int(id) != i + 1 { return .Corrupt }
	}
	if r_rem(&r) != 0 { return .Corrupt }
	table.default_family = def_fam
	if out != nil { out^ = table }
	return .None
}

@(private = "file")
read_v10_mstr_section :: proc(
	data: []u8,
	slide_w, slide_h: i32,
	families: u8,
	ids: ^map[u64]bool,
	layout_ids: ^map[Layout_Id]bool,
	needed_images: ^map[Image_Hash]bool,
	revision: dagda.Revision,
	alloc: mem.Allocator,
	materialize: bool,
) -> (masters: [dynamic]Master, err: Codec_Error) {
	defer if err != .None && materialize {
		free_masters(&masters, alloc)
	}
	r := V10_Reader{data = data}
	m_count := r_u8(&r) or_return
	if m_count == 0 { return nil, .Corrupt }
	if int(m_count) > MAX_MASTERS { return nil, .Document_Too_Large }
	if materialize {
		masters.allocator = alloc
		if reserve(&masters, int(m_count)) != nil { return nil, .Alloc_Failed }
	}

	for _ in 0 ..< int(m_count) {
		m: Master
		m_ok := false
		defer if !m_ok && materialize { free_master(m, alloc) }

		mid := r_u64(&r) or_return
		register_id(ids, mid) or_return
		mflags := r_u8(&r) or_return
		if mflags & ~MSTR_FLAG_EXT != 0 { return nil, .Corrupt }
		hint := r_u8(&r) or_return
		if !valid_theme_hint(hint) { return nil, .Corrupt }
		mname := read_utf8_short(&r, allow_empty = true) or_return
		colors_raw := r_bytes(&r, 36) or_return
		cmap_raw := r_bytes(&r, 12) or_return
		for b in cmap_raw {
			if b > u8(Scheme_Slot.Fol_Hlink) { return nil, .Corrupt }
		}
		major := r_u8(&r) or_return
		minor := r_u8(&r) or_return
		if major > families || minor > families { return nil, .Corrupt }
		bg := read_background(&r, allow_inherit = false, needed_images = needed_images) or_return
		title_st := read_text_style_list(&r, families) or_return
		body_st := read_text_style_list(&r, families) or_return
		other_st := read_text_style_list(&r, families) or_return

		m.id = Master_Id(mid)
		m.revision = revision
		m.theme_hint = hint
		m.name = mname
		for i in 0 ..< 12 {
			m.colors[i] = {colors_raw[3*i], colors_raw[3*i + 1], colors_raw[3*i + 2], 255}
			m.color_map[i] = Scheme_Slot(cmap_raw[i])
		}
		m.major_font = major
		m.minor_font = minor
		m.background = bg
		m.title_style = title_st
		m.body_style = body_st
		m.other_style = other_st

		// Master placeholders
		ph_count := r_u8(&r) or_return
		if int(ph_count) > MAX_PLACEHOLDERS { return nil, .Document_Too_Large }
		if materialize {
			m.placeholders.allocator = alloc
			if reserve(&m.placeholders, int(ph_count)) != nil { return nil, .Alloc_Failed }
		}
		mph_keys: [MAX_PLACEHOLDERS]PH_Key
		for pi in 0 ..< int(ph_count) {
			ph_id := r_u64(&r) or_return
			register_id(ids, ph_id) or_return
			kind_u := r_u8(&r) or_return
			if kind_u > u8(Placeholder_Type.Slide_Number) { return nil, .Corrupt }
			pflags := r_u8(&r) or_return
			if pflags & ~(MPH_FLAG_LOCKED | MPH_FLAG_HAS_PROMPT | MPH_FLAG_EXT) != 0 { return nil, .Corrupt }
			idx := r_u32(&r) or_return
			key := PH_Key{Placeholder_Type(kind_u), idx}
			for prev in mph_keys[:pi] {
				if prev == key { return nil, .Corrupt }
			}
			mph_keys[pi] = key
			rect := read_rect(&r, slide_w, slide_h) or_return
			bp := read_body_props(&r) or_return
			lvls := read_text_style_list(&r, families) or_return
			prompt_raw: []u8
			has_prompt := (pflags & MPH_FLAG_HAS_PROMPT) != 0
			if has_prompt {
				prompt_raw = read_utf8_long(&r) or_return
			}
			mph_ext: []u8
			if pflags & MPH_FLAG_EXT != 0 {
				_, _, mph_ext = read_ext_block(&r, allow_object_tags = false, alloc = alloc, materialize = materialize) or_return
			}
			if materialize {
				prompt_copy: []u8
				if has_prompt && len(prompt_raw) > 0 {
					pc, cerr := clone_text(string(prompt_raw), alloc)
					if cerr != .None { delete(mph_ext, alloc); return nil, .Alloc_Failed }
					prompt_copy = pc
				}
				append(&m.placeholders, Master_Placeholder{
					id          = dagda.Object_Id(ph_id),
					revision    = revision,
					kind        = Placeholder_Type(kind_u),
					index       = idx,
					locked      = (pflags & MPH_FLAG_LOCKED) != 0,
					has_prompt  = has_prompt,
					rect        = rect,
					body_props  = bp,
					levels      = lvls,
					prompt_text = prompt_copy,
					unknown_ext = mph_ext,
				})
			}
		}

		// Master art
		m.art = read_art_list(&r, slide_w, slide_h, families, ids, needed_images, revision, alloc, materialize) or_return

		// Layouts
		l_count := r_u8(&r) or_return
		if l_count == 0 { return nil, .Corrupt }
		if int(l_count) > MAX_MASTER_LAYOUTS { return nil, .Document_Too_Large }
		if materialize {
			m.layouts.allocator = alloc
			if reserve(&m.layouts, int(l_count)) != nil { return nil, .Alloc_Failed }
		}
		for _ in 0 ..< int(l_count) {
			l: Layout
			l_ok := false
			defer if !l_ok && materialize { free_layout(l, alloc) }

			lid := r_u64(&r) or_return
			register_id(ids, lid) or_return
			if layout_ids != nil { layout_ids^[Layout_Id(lid)] = true }
			lkind_u := r_u8(&r) or_return
			if !valid_layout_kind(Layout_Kind(lkind_u)) { return nil, .Corrupt }
			lflags := r_u8(&r) or_return
			if lflags & ~(LAYOUT_FLAG_SHOW_MASTER_SHAPES | LAYOUT_FLAG_HAS_COLOR_MAP_OVR | LAYOUT_FLAG_EXT) != 0 {
				return nil, .Corrupt
			}
			lname := read_utf8_short(&r, allow_empty = true) or_return
			has_ovr := (lflags & LAYOUT_FLAG_HAS_COLOR_MAP_OVR) != 0
			ovr: [12]Scheme_Slot
			if has_ovr {
				ovr_raw := r_bytes(&r, 12) or_return
				for b, ci in ovr_raw {
					if b > u8(Scheme_Slot.Fol_Hlink) { return nil, .Corrupt }
					ovr[ci] = Scheme_Slot(b)
				}
			}
			lbg := read_background(&r, allow_inherit = true, needed_images = needed_images) or_return

			l.id = Layout_Id(lid)
			l.revision = revision
			l.kind = Layout_Kind(lkind_u)
			l.show_master_shapes = (lflags & LAYOUT_FLAG_SHOW_MASTER_SHAPES) != 0
			l.has_color_map_override = has_ovr
			l.color_map_override = ovr
			l.name = lname
			l.background = lbg

			lph_count := r_u8(&r) or_return
			if int(lph_count) > MAX_PLACEHOLDERS { return nil, .Document_Too_Large }
			if materialize {
				l.placeholders.allocator = alloc
				if reserve(&l.placeholders, int(lph_count)) != nil { return nil, .Alloc_Failed }
			}
			lph_keys: [MAX_PLACEHOLDERS]PH_Key
			for lpi in 0 ..< int(lph_count) {
				lph_id := r_u64(&r) or_return
				register_id(ids, lph_id) or_return
				pk_u := r_u8(&r) or_return
				if pk_u > u8(Placeholder_Type.Slide_Number) { return nil, .Corrupt }
				pf := r_u8(&r) or_return
				if pf & ~(LPH_FLAG_LOCKED | LPH_FLAG_HAS_RECT | LPH_FLAG_EXT) != 0 { return nil, .Corrupt }
				pidx := r_u32(&r) or_return
				key := PH_Key{Placeholder_Type(pk_u), pidx}
				for prev in lph_keys[:lpi] {
					if prev == key { return nil, .Corrupt }
				}
				lph_keys[lpi] = key
				has_rect := (pf & LPH_FLAG_HAS_RECT) != 0
				rect: Box_Rect
				if has_rect {
					rect = read_rect(&r, slide_w, slide_h) or_return
				}
				bp := read_body_props(&r) or_return
				lvls := read_text_style_list(&r, families) or_return
				lph_ext: []u8
				if pf & LPH_FLAG_EXT != 0 {
					_, _, lph_ext = read_ext_block(&r, allow_object_tags = false, alloc = alloc, materialize = materialize) or_return
				}
				if materialize {
					append(&l.placeholders, Layout_Placeholder{
						id          = dagda.Object_Id(lph_id),
						revision    = revision,
						kind        = Placeholder_Type(pk_u),
						index       = pidx,
						locked      = (pf & LPH_FLAG_LOCKED) != 0,
						has_rect    = has_rect,
						rect        = rect,
						body_props  = bp,
						levels      = lvls,
						unknown_ext = lph_ext,
					})
				}
			}

			l.art = read_art_list(&r, slide_w, slide_h, families, ids, needed_images, revision, alloc, materialize) or_return

			if lflags & LAYOUT_FLAG_EXT != 0 {
				_, _, l.unknown_ext = read_ext_block(&r, allow_object_tags = false, alloc = alloc, materialize = materialize) or_return
			}
			l_ok = true
			if materialize { append(&m.layouts, l) }
		}

		if mflags & MSTR_FLAG_EXT != 0 {
			_, _, m.unknown_ext = read_ext_block(&r, allow_object_tags = false, alloc = alloc, materialize = materialize) or_return
		}
		m_ok = true
		if materialize { append(&masters, m) }
	}

	if r_rem(&r) != 0 { return nil, .Corrupt }
	return masters, .None
}

// --- Top-level v10 parse (Pass 1 + Pass 2 validation) ---

parse_v10 :: proc(data: []u8, picture_check := Picture_Check.On_Load) -> (sec: V10_Sections, err: Codec_Error) {
	if len(data) < FORMAT_HEADER_SIZE + FORMAT_CHECKSUM_SIZE {
		return {}, .Truncated
	}
	declared := get_u32(data, len(FORMAT_MAGIC) + 4)
	sections_end := len(data) - FORMAT_CHECKSUM_SIZE

	// Pass 1a: linear framing walk with a running CRC-32 so any truncation returns
	// .Truncated before CRC check, while valid documents followed by trailing bytes
	// return .Corrupt in O(N) time.
	running_crc := hash.crc32(data[:FORMAT_HEADER_SIZE])
	at := FORMAT_HEADER_SIZE
	for at < sections_end {
		if get_u32(data, at) == running_crc {
			return {}, .Corrupt
		}
		if sections_end - at < 8 { return {}, .Truncated }
		length := u64(get_u32(data, at + 4))
		if length > u64(sections_end - (at + 8)) { return {}, .Truncated }
		next := at + 8 + int(length)
		running_crc = hash.crc32(data[at:next], running_crc)
		at = next
	}

	// Pass 1b: CRC-32 verification (reuses the running CRC computed in Pass 1a).
	if get_u32(data, sections_end) != running_crc {
		return {}, .Corrupt
	}

	// Pass 1c: index sections, check tag syntax, criticality, duplicates, required tags.
	at = FORMAT_HEADER_SIZE
	for at < sections_end {
		tag := [4]u8{data[at], data[at + 1], data[at + 2], data[at + 3]}
		length := int(get_u32(data, at + 4))
		payload := data[at + 8 : at + 8 + length]
		at += 8 + length

		critical, tag_ok := valid_tag_bytes(tag)
		if !tag_ok { return {}, .Corrupt }

		switch tag {
		case TAG_SLSZ:
			if sec.has_slsz { return {}, .Corrupt }
			sec.has_slsz, sec.slsz = true, payload
		case TAG_FONT:
			if sec.has_font { return {}, .Corrupt }
			sec.has_font, sec.font = true, payload
		case TAG_MSTR:
			if sec.has_mstr { return {}, .Corrupt }
			sec.has_mstr, sec.mstr = true, payload
		case TAG_HDRF:
			if sec.has_hdrf { return {}, .Corrupt }
			sec.has_hdrf, sec.hdrf = true, payload
		case TAG_SLDS:
			if sec.has_slds { return {}, .Corrupt }
			sec.has_slds, sec.slds = true, payload
		case TAG_GUDE:
			if sec.has_gude { return {}, .Corrupt }
			sec.has_gude, sec.gude = true, payload
		case TAG_CMNT:
			if sec.has_cmnt { return {}, .Corrupt }
			sec.has_cmnt, sec.cmnt = true, payload
		case TAG_ASET:
			if sec.has_aset { return {}, .Corrupt }
			sec.has_aset, sec.aset = true, payload
		case:
			if critical { return {}, .Unsupported_Version }
			// Unknown ancillary section skipped.
		}
	}

	if !sec.has_mstr || !sec.has_slds { return {}, .Corrupt }
	if declared < MIN_SLIDES || declared > MAX_SLIDES {
		return {}, .Unsupported_Slide_Count
	}
	sec.slide_count = int(declared)

	// Pass 2: semantic validation in canonical order.
	slide_w, slide_h: i32 = SLIDE_WIDTH_EMU, SLIDE_HEIGHT_EMU
	if sec.has_slsz {
		sr := V10_Reader{data = sec.slsz}
		w := r_i32(&sr) or_return
		h := r_i32(&sr) or_return
		if r_rem(&sr) != 0 || !valid_slide_dimensions(w, h) { return {}, .Corrupt }
		slide_w, slide_h = w, h
	}

	fonts: Font_Table
	if sec.has_font {
		read_v10_font_section(sec.font, &fonts) or_return
	}

	ids, id_err := make(map[u64]bool, 64)
	if id_err != nil { return {}, .Alloc_Failed }
	defer delete(ids)

	layout_ids, lid_err := make(map[Layout_Id]bool, 16)
	if lid_err != nil { return {}, .Alloc_Failed }
	defer delete(layout_ids)

	needed_images, img_err := make(map[Image_Hash]bool, 8)
	if img_err != nil { return {}, .Alloc_Failed }
	defer delete(needed_images)

	// Validate MSTR.
	_, err = read_v10_mstr_section(sec.mstr, slide_w, slide_h, fonts.count, &ids, &layout_ids, &needed_images, 0, {}, false)
	if err != .None { return {}, err }

	// Validate HDRF.
	if sec.has_hdrf {
		hr := V10_Reader{data = sec.hdrf}
		_ = read_header_footer(&hr, false, {}, false) or_return
		if r_rem(&hr) != 0 { return {}, .Corrupt }
	}

	// Validate SLDS.
	{
		sr := V10_Reader{data = sec.slds, links = true}
		for _ in 0 ..< sec.slide_count {
			sid := r_u64(&sr) or_return
			register_id(&ids, sid) or_return
			lid := r_u64(&sr) or_return
			if !layout_ids[Layout_Id(lid)] { return {}, .Corrupt }
			sflags := r_u8(&sr) or_return
			if sflags & ~(SLIDE_FLAG_HIDDEN | SLIDE_FLAG_SHOW_MASTER_SHAPES | SLIDE_FLAG_HAS_FOOTER_OVR | SLIDE_FLAG_HAS_NOTES_FMT | SLIDE_FLAG_EXT) != 0 {
				return {}, .Corrupt
			}
			_ = read_background(&sr, allow_inherit = true, needed_images = &needed_images) or_return
			if sflags & SLIDE_FLAG_HAS_FOOTER_OVR != 0 {
				_ = read_header_footer(&sr, true, {}, false) or_return
			}
			notes_id := r_u64(&sr) or_return
			register_id(&ids, notes_id) or_return
			notes_raw := read_utf8_long(&sr) or_return
			if sflags & SLIDE_FLAG_HAS_NOTES_FMT != 0 {
				_ = read_v10_formatting(&sr, string(notes_raw), fonts.count, {}, false) or_return
			}
			obj_count := r_u16(&sr) or_return
			if int(obj_count) > MAX_LAYERS { return {}, .Document_Too_Large }

			ph_keys: [MAX_PLACEHOLDERS]PH_Key
			ph_n := 0
			slide_obj_n := 0
			for _ in 0 ..< int(obj_count) {
				tag := r_u8(&sr) or_return
				switch tag {
				case OBJ_TAG_PLACEHOLDER:
					if ph_n >= MAX_PLACEHOLDERS { return {}, .Document_Too_Large }
					ph := read_v10_slide_placeholder(&sr, slide_w, slide_h, fonts.count, &ids, &needed_images, 0, {}, false) or_return
					key := PH_Key{ph.kind, ph.index}
					for prev in ph_keys[:ph_n] {
						if prev == key { return {}, .Corrupt }
					}
					ph_keys[ph_n] = key
					ph_n += 1
				case OBJ_TAG_SHAPE:
					if slide_obj_n >= MAX_SLIDE_OBJECTS { return {}, .Document_Too_Large }
					_ = read_v10_shape(&sr, slide_w, slide_h, fonts.count, &ids, &needed_images, 0, {}, false) or_return
					slide_obj_n += 1
				case OBJ_TAG_TEXT_BOX:
					if slide_obj_n >= MAX_SLIDE_OBJECTS { return {}, .Document_Too_Large }
					_ = read_v10_text_box(&sr, slide_w, slide_h, fonts.count, &ids, 0, {}, false) or_return
					slide_obj_n += 1
				case:
					return {}, .Corrupt
				}
			}
			if sflags & SLIDE_FLAG_EXT != 0 {
				groups, stacks: []u8
				_, _, _ = read_ext_block(&sr, allow_object_tags = false, groups = &groups, stacks = &stacks) or_return
				if len(groups) > 0 { validate_slide_groups(groups) or_return }
				if len(stacks) > 0 { validate_slide_stacks(stacks) or_return }
			}
		}
		if r_rem(&sr) != 0 { return {}, .Corrupt }
	}

	// Validate gude.
	if sec.has_gude {
		gr := V10_Reader{data = sec.gude}
		spacing := r_i32(&gr) or_return
		if !valid_grid_spacing(spacing) { return {}, .Corrupt }
		gcount := r_u8(&gr) or_return
		if int(gcount) > MAX_GUIDES { return {}, .Document_Too_Large }
		for _ in 0 ..< int(gcount) {
			ori := r_u8(&gr) or_return
			if ori > u8(Guide_Orientation.Horizontal) { return {}, .Corrupt }
			pos := r_i32(&gr) or_return
			if !valid_guide({Guide_Orientation(ori), pos}, slide_w, slide_h) { return {}, .Corrupt }
		}
		if r_rem(&gr) != 0 { return {}, .Corrupt }
	}

	// Validate cmnt.
	if sec.has_cmnt {
		_ = read_comments_section(sec.cmnt, context.allocator, false) or_return
	}

	// Validate ASET.
	if !sec.has_aset {
		if len(needed_images) != 0 { return {}, .Corrupt }
	} else {
		if len(sec.aset) == 0 { return {}, .Corrupt }
		ar := V10_Reader{data = sec.aset}
		for r_rem(&ar) > 0 {
			hraw := r_bytes(&ar, 32) or_return
			size := r_u32(&ar) or_return
			if size == 0 { return {}, .Corrupt }
			if size > MAX_PICTURE_BYTES { return {}, .Document_Too_Large }
			raw := r_bytes(&ar, u64(size)) or_return
			h := picture_hash(raw)
			if string(h[:]) != string(hraw) { return {}, .Corrupt }
			if !needed_images[h] { return {}, .Corrupt }
			if !picture_format_ok(raw) { return {}, .Corrupt }
			if picture_check == .On_Load {
				if _, _, ok := picture_dimensions(raw); !ok { return {}, .Corrupt }
			}
			delete_key(&needed_images, h)
		}
		if len(needed_images) != 0 { return {}, .Corrupt }
	}

	return sec, .None
}

// --- Materialize validated v10 document atomically into Deck ---

load_v10_prepared :: proc(d: ^Deck, doc: ^Prepared_Document, allocator: mem.Allocator) -> Codec_Error {
	sec := doc.v10
	if sec.slide_count < MIN_SLIDES || sec.slide_count > MAX_SLIDES { return .Corrupt }
	is_open := d.allocator.procedure != nil
	alloc := is_open ? d.allocator : allocator
	next_rev := d.revision + 1

	slide_w, slide_h: i32 = SLIDE_WIDTH_EMU, SLIDE_HEIGHT_EMU
	if sec.has_slsz {
		slide_w = get_i32(sec.slsz, 0)
		slide_h = get_i32(sec.slsz, 4)
	}

	fonts: Font_Table
	if sec.has_font {
		read_v10_font_section(sec.font, &fonts) or_return
	}

	// Track all IDs present in the file so we can allocate non-colliding
	// in-memory dummy IDs for omitted title/body placeholders on Blank slides.
	all_ids, id_err := make(map[u64]bool, 64)
	if id_err != nil { return .Alloc_Failed }
	defer delete(all_ids)

	staged_ok := false

	masters, merr := read_v10_mstr_section(sec.mstr, slide_w, slide_h, fonts.count, &all_ids, nil, nil, next_rev, alloc, true)
	if merr != .None { return merr }
	defer if !staged_ok { free_masters(&masters, alloc) }

	deck_footer: Header_Footer
	if sec.has_hdrf {
		hr := V10_Reader{data = sec.hdrf}
		ferr: Codec_Error
		deck_footer, ferr = read_header_footer(&hr, false, alloc, true)
		if ferr != .None { return ferr }
	}
	defer if !staged_ok { free_header_footer(deck_footer, alloc) }

	guides: [dynamic]Guide
	guides.allocator = alloc
	grid_spacing: i32 = 0
	if sec.has_gude {
		gr := V10_Reader{data = sec.gude}
		grid_spacing, _ = r_i32(&gr)
		gcount, _ := r_u8(&gr)
		if gcount > 0 {
			if reserve(&guides, int(gcount)) != nil { return .Alloc_Failed }
			for _ in 0 ..< int(gcount) {
				ori, _ := r_u8(&gr)
				pos, _ := r_i32(&gr)
				append(&guides, Guide{orientation = Guide_Orientation(ori), position = pos})
			}
		}
	}
	defer if !staged_ok { delete(guides) }

	comments: Comments
	if sec.has_cmnt {
		comments = read_comments_section(sec.cmnt, alloc, true) or_return
	}
	defer if !staged_ok { free_comments(&comments, alloc) }

	// Collect unknown ancillary sections verbatim so re-saving preserves them.
	unknown_sections: [dynamic]Unknown_Section
	unknown_sections.allocator = alloc
	defer if !staged_ok { free_unknown_sections(&unknown_sections, alloc) }
	{
		uat := FORMAT_HEADER_SIZE
		uend := len(doc.data) - FORMAT_CHECKSUM_SIZE
		for uat < uend {
			tag := [4]u8{doc.data[uat], doc.data[uat + 1], doc.data[uat + 2], doc.data[uat + 3]}
			ulen := int(get_u32(doc.data, uat + 4))
			upayload := doc.data[uat + 8 : uat + 8 + ulen]
			uat += 8 + ulen
			switch tag {
			case TAG_SLSZ, TAG_FONT, TAG_MSTR, TAG_HDRF, TAG_SLDS, TAG_GUDE, TAG_CMNT, TAG_ASET:
				// Known section.
			case:
				payload_copy, cerr := clone_bytes(upayload, alloc)
				if cerr != .None { return .Alloc_Failed }
				if _, aerr := append(&unknown_sections, Unknown_Section{tag = tag, payload = payload_copy}); aerr != nil {
					delete(payload_copy, alloc)
					return .Alloc_Failed
				}
			}
		}
	}

	// Load pictures from ASET.
	pics: [dynamic]Picture
	pics.allocator = alloc
	defer if !staged_ok {
		for pic in pics { release_picture(pic, alloc) }
		delete(pics)
	}
	if sec.has_aset {
		ar := V10_Reader{data = sec.aset}
		for r_rem(&ar) > 0 {
			hraw, _ := r_bytes(&ar, 32)
			size, _ := r_u32(&ar)
			raw, _ := r_bytes(&ar, u64(size))
			bytes, berr := make([]u8, int(size), alloc)
			if berr != nil { return .Alloc_Failed }
			copy(bytes, raw)
			pic: Picture
			copy(pic.hash[:], hraw)
			pic.bytes = bytes
			if doc.picture_check == .On_Use { pic.validation = .Pending }
			if _, aerr := append(&pics, pic); aerr != nil {
				delete(bytes, alloc)
				return .Alloc_Failed
			}
		}
	}

	// Stage slides.
	slides := new([MAX_SLIDES]Slide)
	defer free(slides)
	loaded_slides := 0
	defer if !staged_ok {
		for i in 0 ..< loaded_slides {
			s := &slides[i]
			free_slide_contents(s, alloc)
		}
	}

	shape_ids: map[u64]bool
	defer if !staged_ok { delete(shape_ids) }

	// Helper to find master+layout in staged masters.
	find_staged_layout :: proc(masters: []Master, id: Layout_Id) -> (^Master, ^Layout) {
		for &m in masters {
			for &l in m.layouts {
				if l.id == id { return &m, &l }
			}
		}
		return nil, nil
	}

	resolve_staged_ph_rect :: proc(m: ^Master, l: ^Layout, kind: Placeholder_Type, index: u32) -> Box_Rect {
		if lph := match_layout_placeholder(l, kind, index); lph != nil && lph.has_rect {
			return lph.rect
		}
		if mph := match_master_placeholder(m, kind, false); mph != nil {
			return mph.rect
		}
		return default_placeholder_rect(kind)
	}

	// Decode SLDS. Links go straight into the deck's pool, which only
	// grows: on a failed open into a fresh deck it is freed again.
	if d.links.urls.allocator.procedure == nil { d.links.urls.allocator = alloc }
	defer if !staged_ok && !is_open { free_link_pool(&d.links) }
	sr := V10_Reader{data = sec.slds, links = true, pool = &d.links}
	has_any_shapes_or_boxes := false
	group_payloads: [MAX_SLIDES][]u8
	stack_payloads: [MAX_SLIDES][]u8
	for si in 0 ..< sec.slide_count {
		s := &slides[si]
		loaded_slides = si + 1
		s.shapes.allocator = alloc
		s.boxes.allocator = alloc
		s.layers.allocator = alloc
		list, list_ok := new_placeholders(alloc)
		if !list_ok { return .Alloc_Failed }
		s.placeholders = list

		sid, _ := r_u64(&sr)
		all_ids[sid] = true
		lid, _ := r_u64(&sr)
		sflags, _ := r_u8(&sr)
		sbg, _ := read_background(&sr, allow_inherit = true, needed_images = nil)
		has_fovr := (sflags & SLIDE_FLAG_HAS_FOOTER_OVR) != 0
		sfooter: Header_Footer
		if has_fovr {
			ferr: Codec_Error
			sfooter, ferr = read_header_footer(&sr, true, alloc, true)
			if ferr != .None { return ferr }
		}
		notes_id, _ := r_u64(&sr)
		all_ids[notes_id] = true
		notes_raw, _ := read_utf8_long(&sr)
		notes_text, nerr := clone_text(string(notes_raw), alloc)
		if nerr != .None { free_header_footer(sfooter, alloc); return .Alloc_Failed }
		notes_fmt: Formatting
		if sflags & SLIDE_FLAG_HAS_NOTES_FMT != 0 {
			nferr: Codec_Error
			notes_fmt, nferr = read_v10_formatting(&sr, string(notes_raw), fonts.count, alloc, true)
			if nferr != .None { delete(notes_text, alloc); free_header_footer(sfooter, alloc); return nferr }
		}

		sm, sl := find_staged_layout(masters[:], Layout_Id(lid))
		preset := sl != nil ? layout_kind_to_preset(sl.kind) : Slide_Layout.Title_and_Content
		place := layout_placement(preset)

		s.id = Slide_Id(sid)
		s.layout_id = Layout_Id(lid)
		s.layout = preset
		s.layer_revision = next_rev
		s.hidden = (sflags & SLIDE_FLAG_HIDDEN) != 0
		s.show_master_shapes = (sflags & SLIDE_FLAG_SHOW_MASTER_SHAPES) != 0
		s.background = sbg
		s.has_footer_override = has_fovr
		s.footer = sfooter
		s.notes = {info = {id = dagda.Object_Id(notes_id), role = ROLE_NOTES}, revision = next_rev, text = notes_text, format = notes_fmt}
		title_field(s)^ = {info = {role = ROLE_TITLE}, revision = next_rev, rect = place.title}
		body_field(s)^ = {info = {role = ROLE_BODY}, revision = next_rev, rect = place.body}
		set_placeholder_meta(title_ph(s), {present = false, kind = .Title, index = 0, has_rect = preset == .Blank})
		set_placeholder_meta(body_ph(s), {present = false, kind = preset == .Title_Slide ? .Subtitle : .Body, index = 1, has_rect = preset == .Blank})

		obj_count, _ := r_u16(&sr)

		// Decoded objects in wire (z) order, so the primary title and body
		// can be picked before the placeholder list and layers are built.
		Raw_Obj_Kind :: enum u8 { PH, Shape, Box }
		Raw_Obj :: struct {
			kind: Raw_Obj_Kind,
			idx:  int,
			id:   dagda.Object_Id,
		}
		raw_objs: [MAX_LAYERS]Raw_Obj
		raw_n := 0
		temp_phs: [MAX_PLACEHOLDERS]Slide_Placeholder
		temp_ph_n := 0
		defer for tpi in 0 ..< temp_ph_n {
			if temp_phs[tpi].field.info.id != 0 {
				free_slide_placeholder(temp_phs[tpi], alloc)
			}
		}

		for _ in 0 ..< int(obj_count) {
			tag, _ := r_u8(&sr)
			switch tag {
			case OBJ_TAG_PLACEHOLDER:
				ph, ph_err := read_v10_slide_placeholder(&sr, slide_w, slide_h, fonts.count, &all_ids, nil, next_rev, alloc, true)
				if ph_err != .None { return ph_err }
				if !ph.has_rect {
					ph.field.rect = resolve_staged_ph_rect(sm, sl, ph.kind, ph.index)
				}
				temp_phs[temp_ph_n] = ph
				raw_objs[raw_n] = {kind = .PH, idx = temp_ph_n, id = ph.field.info.id}
				temp_ph_n += 1
				raw_n += 1
			case OBJ_TAG_SHAPE:
				sh, sh_err := read_v10_shape(&sr, slide_w, slide_h, fonts.count, &all_ids, nil, next_rev, alloc, true)
				if sh_err != .None { return sh_err }
				if shape_ids == nil {
					m_ids, me := make(map[u64]bool, 8, alloc)
					if me != nil { free_shape(sh, alloc); return .Alloc_Failed }
					shape_ids = m_ids
				}
				if _, aerr := append(&s.shapes, sh); aerr != nil { free_shape(sh, alloc); return .Alloc_Failed }
				shape_ids[u64(sh.id)] = true
				has_any_shapes_or_boxes = true
				raw_objs[raw_n] = {kind = .Shape, idx = len(s.shapes) - 1, id = sh.id}
				raw_n += 1
			case OBJ_TAG_TEXT_BOX:
				tb, tb_err := read_v10_text_box(&sr, slide_w, slide_h, fonts.count, &all_ids, next_rev, alloc, true)
				if tb_err != .None { return tb_err }
				if shape_ids == nil {
					m_ids, me := make(map[u64]bool, 8, alloc)
					if me != nil { free_text_box(tb, alloc); return .Alloc_Failed }
					shape_ids = m_ids
				}
				if _, aerr := append(&s.boxes, tb); aerr != nil { free_text_box(tb, alloc); return .Alloc_Failed }
				shape_ids[u64(tb.field.info.id)] = true
				has_any_shapes_or_boxes = true
				raw_objs[raw_n] = {kind = .Box, idx = len(s.boxes) - 1, id = tb.field.info.id}
				raw_n += 1
			}
		}

		if sflags & SLIDE_FLAG_EXT != 0 {
			sext_err: Codec_Error
			_, _, s.unknown_ext, sext_err = read_ext_block(&sr, allow_object_tags = false, alloc = alloc, materialize = true, groups = &group_payloads[si], stacks = &stack_payloads[si])
			if sext_err != .None { return sext_err }
		}

		// Pick primary Title and primary Body/Subtitle/Object placeholders for Slide.title / Slide.body.
		// Selection is layout-aware and independent of wire/z-order so save/reload never swaps
		// the primary body with an extra placeholder (Spec 1.5).
		pick_primary_title :: proc(sl: ^Layout, phs: []Slide_Placeholder) -> int {
			if sl != nil {
				for lph in sl.placeholders {
					if lph.kind != .Title { continue }
					for ph, i in phs {
						if ph.kind == .Title && ph.index == lph.index { return i }
					}
				}
			}
			for ph, i in phs {
				if ph.kind == .Title && ph.index == 0 { return i }
			}
			best := -1
			for ph, i in phs {
				if ph.kind == .Title && (best < 0 || ph.index < phs[best].index) {
					best = i
				}
			}
			return best
		}
		pick_primary_body :: proc(sl: ^Layout, phs: []Slide_Placeholder) -> int {
			if sl != nil {
				// 1. Exact (kind, index) match against a content placeholder on the slide's layout.
				for lph in sl.placeholders {
					if !is_primary_body_kind(lph.kind) { continue }
					for ph, i in phs {
						if ph.kind == lph.kind && ph.index == lph.index { return i }
					}
				}
				// 2. Kind match against a content placeholder on the slide's layout (lowest index).
				for lph in sl.placeholders {
					if !is_primary_body_kind(lph.kind) { continue }
					best := -1
					for ph, i in phs {
						if ph.kind == lph.kind && (best < 0 || ph.index < phs[best].index) {
							best = i
						}
					}
					if best >= 0 { return best }
				}
			}
			// 3. Deterministic canonical preference (Body/Subtitle/Object), independent of wire order.
			pref := (sl != nil && sl.kind == .Title_Slide) ? [3]Placeholder_Type{.Subtitle, .Body, .Object} : [3]Placeholder_Type{.Body, .Subtitle, .Object}
			for k in pref {
				for ph, i in phs {
					if ph.kind == k && ph.index == 1 { return i }
				}
			}
			for k in pref {
				best := -1
				for ph, i in phs {
					if ph.kind == k && (best < 0 || ph.index < phs[best].index) {
						best = i
					}
				}
				if best >= 0 { return best }
			}
			return -1
		}
		title_ph_idx := pick_primary_title(sl, temp_phs[:temp_ph_n])
		body_ph_idx := pick_primary_body(sl, temp_phs[:temp_ph_n])

		// The primary title and body take the first two slots; every
		// other placeholder follows in wire order. All of them keep
		// their place in the slide's z-order.
		extra_count := temp_ph_n - (title_ph_idx >= 0 ? 1 : 0) - (body_ph_idx >= 0 ? 1 : 0)
		if reserve(&s.placeholders, FIRST_EXTRA_SLOT + extra_count) != nil { return .Alloc_Failed }
		if extra_count > 0 && shape_ids == nil {
			m_ids, me := make(map[u64]bool, extra_count, alloc)
			if me != nil { return .Alloc_Failed }
			shape_ids = m_ids
		}
		for slot, which in ([2]int{title_ph_idx, body_ph_idx}) {
			if slot < 0 { continue }
			ph := temp_phs[slot]
			ph.present = true
			ph.field.info.role = which == 0 ? ROLE_TITLE : ROLE_BODY
			s.placeholders[which] = ph
			temp_phs[slot] = {}
		}
		if reserve(&s.layers, raw_n + 2) != nil { return .Alloc_Failed }
		for ro in raw_objs[:raw_n] {
			if ro.kind == .PH && ro.idx != title_ph_idx && ro.idx != body_ph_idx {
				ph := temp_phs[ro.idx]
				ph.present = true
				ph.field.info.role = ROLE_PLACEHOLDER
				append(&s.placeholders, ph)
				shape_ids[u64(ph.field.info.id)] = true
				temp_phs[ro.idx] = {}
			}
			append(&s.layers, ro.id)
		}
	}

	// Assign non-colliding in-memory IDs to any omitted title/body placeholders
	// (e.g. Blank slides) and append them to s.layers as absent stand-ins.
	dummy_title_cursor: u64 = 1
	dummy_body_cursor: u64 = max(u64)
	for si in 0 ..< sec.slide_count {
		s := &slides[si]
		if title_field(s).info.id == 0 {
			for all_ids[dummy_title_cursor] { dummy_title_cursor += 1 }
			title_field(s).info.id = dagda.Object_Id(dummy_title_cursor)
			all_ids[dummy_title_cursor] = true
			dummy_title_cursor += 1
			append(&s.layers, title_field(s).info.id)
		}
		if body_field(s).info.id == 0 {
			for all_ids[dummy_body_cursor] { dummy_body_cursor -= 1 }
			body_field(s).info.id = dagda.Object_Id(dummy_body_cursor)
			all_ids[dummy_body_cursor] = true
			dummy_body_cursor -= 1
			append(&s.layers, body_field(s).info.id)
		}
		// If layers matches implicit legacy order (shapes..., title, body) and no boxes,
		// keep layers nil only when both title and body are present and order is implicit.
		if len(s.boxes) == 0 && len(s.placeholders) == FIRST_EXTRA_SLOT && len(s.layers) == len(s.shapes) + 2 {
			is_implicit := true
			for sh, idx in s.shapes {
				if s.layers[idx] != sh.id { is_implicit = false; break }
			}
			if is_implicit && s.layers[len(s.shapes)] == title_field(s).info.id && s.layers[len(s.shapes) + 1] == body_field(s).info.id {
				delete(s.layers)
				s.layers = nil
			}
		}
	}

	// Groups, once every slide's objects and every ID are known.
	for si in 0 ..< sec.slide_count {
		if len(group_payloads[si]) == 0 { continue }
		load_slide_groups(&slides[si], group_payloads[si], &all_ids, &shape_ids, next_rev, alloc) or_return
		if len(stack_payloads[si]) > 0 { load_slide_stacks(&slides[si], stack_payloads[si]) or_return }
	}

	// Nothing below can fail — swap staged data atomically into Deck.
	staged_ok = true
	if is_open {
		for pic in d.pictures { release_picture(pic, alloc) }
		delete(d.pictures)
		free_masters(&d.masters, alloc)
		free_header_footer(d.footer, alloc)
		delete(d.guides)
		free_comments(&d.comments, alloc)
		free_unknown_sections(&d.unknown_sections, alloc)
		delete(d.shape_ids)
		delete(d.retired_ids)
		d.retired_ids = nil
		for &slide in d.slides {
			free_slide_contents(&slide, alloc)
		}
		clear_history(d)
		clear_all_redo(d)
	} else {
		d.allocator = alloc
		d.deleted.allocator = alloc
		d.history = make([dynamic]Change, 0, 0, alloc)
		d.redo = make([dynamic]Redo_Entry, 0, 0, alloc)
	}

	d.revision = next_rev
	d.slides = {}
	d.order = {}
	d.count = sec.slide_count
	d.fonts = fonts
	d.masters = masters
	d.footer = deck_footer
	d.guides = guides
	d.grid_spacing = grid_spacing
	d.slide_width = slide_w
	d.slide_height = slide_h
	d.unknown_sections = unknown_sections
	d.theme = len(masters) > 0 && masters[0].theme_hint <= u8(Theme.Sand) ? Theme(masters[0].theme_hint) : .Office_Light
	d.pictures = pics
	d.shape_ids = shape_ids
	d.shape_cursor = has_any_shapes_or_boxes ? u64(1) << 48 : 0

	for si in 0 ..< sec.slide_count {
		d.slides[si] = slides[si]
		d.order[si] = slides[si].id
	}
	d.comments = comments
	if d.comments.next_id == 0 { d.comments.next_id = 1 }
	settle_loaded_comments(d)
	return .None
}

// master_encoding is a master's MSTR record, the bytes a save would write
// for it. Two masters with the same encoding save and draw the same, so
// master edits compare them to tell a change from a no-op. Revisions are
// not part of it.
master_encoding :: proc(m: ^Master, alloc: mem.Allocator) -> (out: []u8, ok: bool) {
	n, err := v10_master_size(m)
	if err != .None || n > u64(max(int)) { return nil, false }
	buf, e := make([]u8, int(n), alloc)
	if e != nil { return nil, false }
	write_v10_master(buf, 0, m)
	return buf, true
}
