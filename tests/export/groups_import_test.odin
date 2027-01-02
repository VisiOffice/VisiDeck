package export_test

import "core:bytes"
import "core:fmt"
import "core:hash"
import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import exporter "../../export"

// .pptx files not written by VisiDeck (#85): a group whose child transform
// scales or moves its members comes in as a group with the transform
// applied to them, nested groups compose their transforms, a flipped group
// mirrors its members' places and flips them, and a rotated one turns
// them about its centre.

@(private = "file")
NS :: `xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"`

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

// plain_pptx is a one-slide package with no master, which takes the
// importer's plain path, whose shape tree holds tree.
@(private = "file")
plain_pptx :: proc(tree: string) -> []u8 {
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
rect_sp :: proc(id: int, x, y, cx, cy: int, prst := "rect") -> string {
	return fmt.tprintf(`<p:sp><p:nvSpPr><p:cNvPr id="%d" name="R%d"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x="%d" y="%d"/><a:ext cx="%d" cy="%d"/></a:xfrm><a:prstGeom prst="%s"><a:avLst/></a:prstGeom><a:solidFill><a:srgbClr val="336699"/></a:solidFill></p:spPr></p:sp>`, id, id, x, y, cx, cy, prst)
}

@(private = "file")
group_sp :: proc(id: int, inner: string, off, ext, ch_off, ch_ext: [2]int, attrs := "") -> string {
	return fmt.tprintf(`<p:grpSp><p:nvGrpSpPr><p:cNvPr id="%d" name="Cluster %d"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm%s><a:off x="%d" y="%d"/><a:ext cx="%d" cy="%d"/><a:chOff x="%d" y="%d"/><a:chExt cx="%d" cy="%d"/></a:xfrm></p:grpSpPr>%s</p:grpSp>`,
		id, id, attrs, off.x, off.y, ext.x, ext.y, ch_off.x, ch_off.y, ch_ext.x, ch_ext.y, inner)
}

@(private = "file")
import_plain :: proc(t: ^testing.T, tree: string, d: ^deck.Deck, report: ^exporter.Import_Report) -> ^deck.Slide {
	data := plain_pptx(tree)
	defer delete(data)
	if !testing.expect(t, exporter.import_pptx_report(d, data, report), "imports") { return nil }
	testing.expect(t, !report.template, "takes the plain path")
	return deck.slide_by_id(d, d.order[0])
}

@(private = "file")
shape_rect :: proc(s: ^deck.Slide, i: int) -> deck.Box_Rect {
	return i < len(s.shapes) ? s.shapes[i].rect : {}
}

@(test)
plain_import_scaled_group :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	report: exporter.Import_Report
	// Children laid out on 2 x 1 in of child space, shown at half size
	// at (1 in, 1 in).
	tree := group_sp(10, strings.concatenate({rect_sp(11, 0, 0, 914400, 914400), rect_sp(12, 914400, 0, 914400, 914400)}, context.temp_allocator),
		{914400, 914400}, {914400, 457200}, {0, 0}, {1828800, 914400})
	s := import_plain(t, tree, &d, &report)
	if s == nil { return }
	testing.expect_value(t, exporter.import_report_count(&report), 0)
	if !testing.expect_value(t, len(s.shapes), 2) { return }
	testing.expect_value(t, shape_rect(s, 0), deck.Box_Rect{914400, 914400, 457200, 457200})
	testing.expect_value(t, shape_rect(s, 1), deck.Box_Rect{1371600, 914400, 457200, 457200})
	group := deck.find_named(s, "Cluster 10")
	testing.expect(t, deck.is_group(s, group), "the group shape is a group")
	testing.expect_value(t, deck.group_of(s, s.shapes[0].id), group)
	testing.expect_value(t, deck.group_of(s, s.shapes[1].id), group)
	bounds, _ := deck.group_bounds(&d, s, group)
	testing.expect_value(t, bounds, deck.Box_Rect{914400, 914400, 914400, 457200})
}

@(test)
plain_import_offset_group :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	report: exporter.Import_Report
	tree := group_sp(20, rect_sp(21, 5_000_000, 3_000_000, 914400, 914400), {1_000_000, 500_000}, {914400, 914400}, {5_000_000, 3_000_000}, {914400, 914400})
	s := import_plain(t, tree, &d, &report)
	if s == nil { return }
	testing.expect_value(t, exporter.import_report_count(&report), 0)
	if !testing.expect_value(t, len(s.shapes), 1) { return }
	testing.expect_value(t, shape_rect(s, 0), deck.Box_Rect{1_000_000, 500_000, 914400, 914400})
	testing.expect(t, deck.is_group(s, deck.group_of(s, s.shapes[0].id)), "kept as a group")
}

@(test)
plain_import_nested_groups_compose :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	report: exporter.Import_Report
	// The outer group doubles y; the inner one maps 100..300 child units
	// onto 1 in at (1 in, 0) of the outer group's child space.
	inner := group_sp(31, rect_sp(32, 100, 100, 200, 200), {914400, 0}, {914400, 914400}, {100, 100}, {200, 200})
	outer := group_sp(30, strings.concatenate({rect_sp(33, 0, 0, 914400, 914400), inner}, context.temp_allocator), {0, 0}, {1828800, 1828800}, {0, 0}, {1828800, 914400})
	s := import_plain(t, outer, &d, &report)
	if s == nil { return }
	testing.expect_value(t, exporter.import_report_count(&report), 0)
	if !testing.expect_value(t, len(s.shapes), 2) { return }
	testing.expect_value(t, shape_rect(s, 0), deck.Box_Rect{0, 0, 914400, 1828800})
	testing.expect_value(t, shape_rect(s, 1), deck.Box_Rect{914400, 0, 914400, 1828800})
	outer_id := deck.find_named(s, "Cluster 30")
	inner_id := deck.find_named(s, "Cluster 31")
	testing.expect(t, deck.is_group(s, outer_id) && deck.is_group(s, inner_id), "both are groups")
	testing.expect_value(t, deck.group_of(s, inner_id), outer_id)
	testing.expect_value(t, deck.group_of(s, s.shapes[0].id), outer_id)
	testing.expect_value(t, deck.group_of(s, s.shapes[1].id), inner_id)
}

@(test)
plain_import_flipped_group :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	report: exporter.Import_Report
	// flipH mirrors the members' places within the group's box, and a
	// line in it runs the other way.
	members := strings.concatenate({rect_sp(41, 0, 0, 457200, 914400), rect_sp(42, 457200, 0, 457200, 457200, "line")}, context.temp_allocator)
	tree := group_sp(40, members, {1_000_000, 0}, {914400, 914400}, {0, 0}, {914400, 914400}, ` flipH="1"`)
	s := import_plain(t, tree, &d, &report)
	if s == nil { return }
	testing.expect_value(t, exporter.import_report_count(&report), 0)
	if !testing.expect_value(t, len(s.shapes), 2) { return }
	testing.expect_value(t, shape_rect(s, 0), deck.Box_Rect{1_457_200, 0, 457200, 914400})
	testing.expect_value(t, shape_rect(s, 1), deck.Box_Rect{1_000_000, 0, 457200, 457200})
	testing.expect_value(t, s.shapes[1].kind, deck.Shape_Kind.Line)
	testing.expect_value(t, s.shapes[1].line_ends, u8(12 ~ 5))
}

@(test)
plain_import_rotated_group :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	report: exporter.Import_Report
	// A quarter turn of a 2 by 1 in group: the member on its left half
	// turns about the group's centre to its top half, turned itself.
	members := strings.concatenate({rect_sp(51, 0, 0, 914400, 914400), rect_sp(52, 914400, 0, 914400, 914400, "line")}, context.temp_allocator)
	tree := group_sp(50, members, {0, 0}, {1828800, 914400}, {0, 0}, {1828800, 914400}, ` rot="5400000"`)
	s := import_plain(t, tree, &d, &report)
	if s == nil { return }
	testing.expect_value(t, exporter.import_report_count(&report), 0)
	if !testing.expect_value(t, len(s.shapes), 2) { return }
	testing.expect(t, deck.is_group(s, deck.group_of(s, s.shapes[0].id)), "a rotated group is still a group")
	testing.expect_value(t, shape_rect(s, 0), deck.Box_Rect{457200, -457200, 914400, 914400})
	testing.expect_value(t, s.shapes[0].transform, deck.Object_Transform{rotation = 5_400_000})
	testing.expect_value(t, shape_rect(s, 1), deck.Box_Rect{457200, 457200, 914400, 914400})
	testing.expect_value(t, s.shapes[1].transform, deck.Object_Transform{rotation = 5_400_000})
	_ = dagda.Object_Id(0)
}
