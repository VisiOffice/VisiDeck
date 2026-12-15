package export_test

import "core:bytes"
import "core:fmt"
import "core:hash"
import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import exporter "../../export"

// Preset shapes (#53) export as .pptx preset geometry with their adjust
// values, import back to the same shapes, and draw as paths in the PDF.

@(private = "file")
preset_deck :: proc(t: ^testing.T, d: ^deck.Deck) -> (ids: [len(deck.Shape_Geometry)]dagda.Object_Id) {
	testing.expect_value(t, deck.init(d, {"Shapes", "End"}), deck.Error.None)
	s := deck.slide_by_id(d, d.order[0])
	for g, i in deck.Shape_Geometry {
		sh := deck.with_geometry({rect = {i32(i % 5) * 2_300_000 + 100_000, i32(i / 5) * 3_000_000 + 400_000, 2_000_000, 1_400_000},
			fill = deck.color_from_rgba({u8(20 * i), 120, 200, 255}), outline = deck.color_from_rgba({0, 0, 0, 255}), outline_width = 12_700}, g)
		#partial switch g {
		case .Triangle: sh.adjust[0] = 20000
		case .Right_Arrow: sh.adjust = {30000, 80000, 0}
		case .Up_Arrow: sh.adjust = {70000, 40000, 0}
		case .Chevron: sh.adjust[0] = 25000
		case .Star: sh.adjust[0] = 38000
		case .Callout: sh.adjust = {45000, -80000, 5000}
		case .Rounded_Rectangle: sh.corner_radius = 300_000
		}
		id, err := deck.insert_shape(d, s.id, sh, {})
		testing.expect_value(t, err, deck.Error.None)
		ids[i] = id
	}
	// Any shape can carry text.
	_, star, _ := deck.find_shape(d, ids[int(deck.Shape_Geometry.Star)])
	testing.expect(t, deck.commit(d, {star.id, star.revision}, "Go", {}).changed)
	return
}

@(test)
preset_shapes_round_trip_through_pptx :: proc(t: ^testing.T) {
	d, imported: deck.Deck
	ids := preset_deck(t, &d)
	defer deck.destroy(&d)
	defer deck.destroy(&imported)
	pptx, e := exporter.export_pptx_bytes(&d)
	defer delete(pptx)
	if !testing.expect_value(t, e, exporter.Error.None) { return }
	text := string(pptx)
	for want in ([?]string{
		`<a:prstGeom prst="rect"><a:avLst/></a:prstGeom>`,
		`<a:prstGeom prst="roundRect"><a:avLst><a:gd name="adj" fmla="val 21429"/></a:avLst></a:prstGeom>`,
		`<a:prstGeom prst="triangle"><a:avLst><a:gd name="adj" fmla="val 20000"/></a:avLst></a:prstGeom>`,
		`<a:prstGeom prst="rightArrow"><a:avLst><a:gd name="adj1" fmla="val 30000"/><a:gd name="adj2" fmla="val 80000"/></a:avLst></a:prstGeom>`,
		`<a:prstGeom prst="leftArrow"><a:avLst><a:gd name="adj1" fmla="val 50000"/><a:gd name="adj2" fmla="val 50000"/></a:avLst></a:prstGeom>`,
		`<a:prstGeom prst="upArrow"><a:avLst><a:gd name="adj1" fmla="val 70000"/><a:gd name="adj2" fmla="val 40000"/></a:avLst></a:prstGeom>`,
		`<a:prstGeom prst="downArrow">`,
		`<a:prstGeom prst="chevron"><a:avLst><a:gd name="adj" fmla="val 25000"/></a:avLst></a:prstGeom>`,
		`<a:prstGeom prst="star5"><a:avLst><a:gd name="adj" fmla="val 38000"/></a:avLst></a:prstGeom>`,
		`<a:prstGeom prst="wedgeRoundRectCallout"><a:avLst><a:gd name="adj1" fmla="val 45000"/><a:gd name="adj2" fmla="val -80000"/><a:gd name="adj3" fmla="val 5000"/></a:avLst></a:prstGeom>`,
		`name="Speech Bubble `, `name="Right Arrow `, `<a:t>Go</a:t>`,
	}) {
		testing.expectf(t, strings.contains(text, want), "pptx has %s", want)
	}

	if !testing.expect(t, exporter.import_pptx(&imported, pptx)) { return }
	r := deck.slide_by_id(&imported, imported.order[0])
	if !testing.expect_value(t, len(r.shapes), len(deck.Shape_Geometry)) { return }
	for g, i in deck.Shape_Geometry {
		_, a, _ := deck.find_shape(&d, ids[i])
		b := r.shapes[i]
		testing.expectf(t, b.kind == .Rectangle && b.geometry == g && b.adjust == a.adjust && b.rect == a.rect, "%v comes back: %v %v", g, b.geometry, b.adjust)
		// Unnamed shapes keep no name.
		testing.expect_value(t, b.name.length, u8(0))
	}
	// The corner travels as a share of the shorter side.
	testing.expect(t, abs(r.shapes[int(deck.Shape_Geometry.Rounded_Rectangle)].corner_radius - 300_000) < 20)
	testing.expect_value(t, string(r.shapes[int(deck.Shape_Geometry.Star)].text.text), "Go")
	// Exporting the imported deck writes the same geometry.
	again, e2 := exporter.export_pptx_bytes(&imported)
	defer delete(again)
	testing.expect_value(t, e2, exporter.Error.None)
	testing.expect(t, strings.contains(string(again), `<a:prstGeom prst="wedgeRoundRectCallout"><a:avLst><a:gd name="adj1" fmla="val 45000"/><a:gd name="adj2" fmla="val -80000"/><a:gd name="adj3" fmla="val 5000"/>`))
}

@(test)
preset_shapes_draw_as_paths_in_the_pdf :: proc(t: ^testing.T) {
	d: deck.Deck
	_ = preset_deck(t, &d)
	defer deck.destroy(&d)
	pdf, err := exporter.export_pdf_bytes(&d)
	defer delete(pdf)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	streams := pdf_streams(pdf)
	// Eight presets each close one polygon: m, l..., h.
	closes := strings.count(streams, " l\nh\n")
	testing.expect(t, closes >= 8, fmt.tprintf("%d polygons", closes))
	// The triangle's apex is a fifth of the way along its top edge.
	x := (f32(2 * 2_300_000 + 100_000) + 0.2 * 2_000_000) / 12700
	testing.expect(t, strings.contains(streams, fmt.tprintf("%.2f ", x)), "triangle apex")
}
// stored_zip writes parts into a ZIP archive without compression.
@(private = "file")
stored_zip :: proc(parts: [][2]string) -> []u8 {
	b: bytes.Buffer
	central: bytes.Buffer
	defer bytes.buffer_destroy(&central)
	u16le :: proc(b: ^bytes.Buffer, v: int) { bytes.buffer_write(b, {u8(v), u8(v >> 8)}) }
	u32le :: proc(b: ^bytes.Buffer, v: u32) { bytes.buffer_write(b, {u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24)}) }
	for part in parts {
		name, data := part[0], transmute([]u8)part[1]
		crc := hash.crc32(data)
		offset := u32(bytes.buffer_length(&b))
		u32le(&b, 0x04034b50); u16le(&b, 20); u16le(&b, 0); u16le(&b, 0); u16le(&b, 0); u16le(&b, 0)
		u32le(&b, crc); u32le(&b, u32(len(data))); u32le(&b, u32(len(data)))
		u16le(&b, len(name)); u16le(&b, 0)
		bytes.buffer_write_string(&b, name)
		bytes.buffer_write(&b, data)
		u32le(&central, 0x02014b50); u16le(&central, 20); u16le(&central, 20); u16le(&central, 0); u16le(&central, 0)
		u16le(&central, 0); u16le(&central, 0)
		u32le(&central, crc); u32le(&central, u32(len(data))); u32le(&central, u32(len(data)))
		u16le(&central, len(name)); u16le(&central, 0); u16le(&central, 0); u16le(&central, 0); u16le(&central, 0)
		u32le(&central, 0); u32le(&central, offset)
		bytes.buffer_write_string(&central, name)
	}
	cd_offset := u32(bytes.buffer_length(&b))
	cd_size := u32(bytes.buffer_length(&central))
	bytes.buffer_write(&b, bytes.buffer_to_bytes(&central))
	u32le(&b, 0x06054b50); u16le(&b, 0); u16le(&b, 0); u16le(&b, len(parts)); u16le(&b, len(parts))
	u32le(&b, cd_size); u32le(&b, cd_offset); u16le(&b, 0)
	return bytes.buffer_to_bytes(&b)
}

@(private = "file")
NS :: `xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"`

@(private = "file")
one_slide_pptx :: proc(tree: string) -> []u8 {
	slide := fmt.tprintf(`<?xml version="1.0" encoding="UTF-8"?><p:sld %s><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>%s</p:spTree></p:cSld></p:sld>`, NS, tree)
	rel :: "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
	parts := [][2]string{
		{"[Content_Types].xml", `<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>`},
		{"_rels/.rels", fmt.tprintf(`<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="%s/officeDocument" Target="ppt/presentation.xml"/></Relationships>`, rel)},
		{"ppt/presentation.xml", fmt.tprintf(`<p:presentation %s><p:sldIdLst><p:sldId id="256" r:id="rId1"/></p:sldIdLst><p:sldSz cx="12192000" cy="6858000"/></p:presentation>`, NS)},
		{"ppt/_rels/presentation.xml.rels", fmt.tprintf(`<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="%s/slide" Target="slides/slide1.xml"/></Relationships>`, rel)},
		{"ppt/slides/slide1.xml", slide},
	}
	return stored_zip(parts)
}

@(private = "file")
preset_sp :: proc(id: int, prst, av: string) -> string {
	return fmt.tprintf(`<p:sp><p:nvSpPr><p:cNvPr id="%d" name="S%d"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x="%d" y="100000"/><a:ext cx="1000000" cy="800000"/></a:xfrm><a:prstGeom prst="%s">%s</a:prstGeom><a:solidFill><a:srgbClr val="336699"/></a:solidFill></p:spPr></p:sp>`, id, id, id * 1_100_000, prst, av)
}

// Presets written elsewhere: missing adjust values take the preset's
// defaults, the square-cornered callout becomes a speech bubble with no
// rounding, and out-of-range values are bounded.
@(test)
pptx_presets_from_other_writers_import :: proc(t: ^testing.T) {
	tree := strings.concatenate({
		preset_sp(1, "star5", `<a:avLst/>`),
		preset_sp(2, "wedgeRectCallout", `<a:avLst><a:gd name="adj1" fmla="val -40000"/><a:gd name="adj2" fmla="val 90000"/></a:avLst>`),
		preset_sp(3, "rightArrow", `<a:avLst><a:gd name="adj2" fmla="val 99999999999"/></a:avLst>`),
		preset_sp(4, "triangle", ``),
		preset_sp(5, "roundRect", `<a:avLst><a:gd name="adj" fmla="val 25000"/></a:avLst>`),
		preset_sp(6, "heart", `<a:avLst/>`),
	}, context.temp_allocator)
	data := one_slide_pptx(tree)
	defer delete(data)
	d: deck.Deck
	defer deck.destroy(&d)
	if !testing.expect(t, exporter.import_pptx(&d, data)) { return }
	s := deck.slide_by_id(&d, d.order[0])
	if !testing.expect_value(t, len(s.shapes), 5) { return }
	testing.expect_value(t, s.shapes[0].geometry, deck.Shape_Geometry.Star)
	testing.expect_value(t, s.shapes[0].adjust[0], i32(19098))
	testing.expect_value(t, s.shapes[1].geometry, deck.Shape_Geometry.Callout)
	testing.expect_value(t, s.shapes[1].adjust, [3]i32{-40000, 90000, 0})
	testing.expect_value(t, s.shapes[2].geometry, deck.Shape_Geometry.Right_Arrow)
	testing.expect_value(t, s.shapes[2].adjust, [3]i32{50000, deck.SHAPE_ADJUST_LIMIT, 0})
	testing.expect_value(t, s.shapes[3].geometry, deck.Shape_Geometry.Triangle)
	testing.expect_value(t, s.shapes[3].adjust[0], i32(50000))
	testing.expect_value(t, s.shapes[4].geometry, deck.Shape_Geometry.Rounded_Rectangle)
	testing.expect_value(t, s.shapes[4].corner_radius, i32(200_000))
	for sh in s.shapes { testing.expect(t, deck.valid_shape(sh)) }
}
