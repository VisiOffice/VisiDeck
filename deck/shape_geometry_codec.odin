package deck

// A preset shape in format v10 (#53, docs/format-v10.md §2.1): the
// non-critical SHAPE_GEOMETRY sub-tag of a .Rectangle Shape's Ext_Block.
//
//   preset: u8 (1 rounded rectangle .. 9 speech bubble, Shape_Geometry)
//   adjust: i32 × the preset's count (0 for the rounded rectangle, whose
//           radius is the record's corner_radius; 1 triangle, chevron and
//           star; 2 each arrow; 3 the speech bubble)
//
// A plain rectangle writes none, so decks without presets save byte for
// byte as before. Readers from before presets keep the sub-tag verbatim
// and draw the shape as its (rounded) rectangle with the same fill,
// outline and text. A preset value this reader does not know is kept
// verbatim the same way, so a later version can add presets.

EXT_SUBTAG_SHAPE_GEOMETRY :: u8(0x06)

Geometry_Ext :: struct {
	geometry: Shape_Geometry,
	adjust:   [MAX_SHAPE_ADJUST]i32,
}

geometry_ext_of :: proc(sh: Shape) -> Geometry_Ext {
	if sh.kind != .Rectangle { return {} }
	return {sh.geometry, sh.adjust}
}

@(private = "file")
geometry_payload_len :: proc(g: Shape_Geometry) -> int {
	counts := SHAPE_ADJUST_COUNTS
	return 1 + 4 * counts[g]
}

geometry_ext_size :: proc(g: Geometry_Ext) -> u64 {
	if g.geometry == .None { return 0 }
	return 3 + u64(geometry_payload_len(g.geometry))
}

write_geometry_ext :: proc(dst: []u8, at: int, g: Geometry_Ext) -> int {
	if g.geometry == .None { return at }
	n := geometry_payload_len(g.geometry)
	dst[at] = EXT_SUBTAG_SHAPE_GEOMETRY
	p := put_u16(dst, at + 1, u16(n))
	dst[p] = u8(g.geometry)
	p += 1
	for i in 0 ..< (n - 1) / 4 {
		p = put_i32(dst, p, g.adjust[i])
	}
	return p
}

// A sub-tag this reader reads as a geometry; any other preset value is
// kept as unknown data.
geometry_ext_known :: proc(sub_tag: u8, payload: []u8) -> bool {
	return sub_tag == EXT_SUBTAG_SHAPE_GEOMETRY && len(payload) > 0 && payload[0] >= 1 && payload[0] <= u8(Shape_Geometry.Callout)
}

read_geometry_ext :: proc(payload: []u8) -> (g: Geometry_Ext, err: Codec_Error) {
	g.geometry = Shape_Geometry(payload[0])
	n := geometry_payload_len(g.geometry)
	if len(payload) != n { return {}, .Corrupt }
	for i in 0 ..< (n - 1) / 4 {
		g.adjust[i] = i32(get_u32(payload, 1 + 4 * i))
	}
	if !valid_shape_geometry({kind = .Rectangle, geometry = g.geometry, adjust = g.adjust}) { return {}, .Corrupt }
	return g, .None
}
