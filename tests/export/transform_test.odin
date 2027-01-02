package export_test

import "core:bytes"
import "core:fmt"
import "core:hash"
import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"
import exporter "../../export"

// Rotation and flip: read from a:xfrm's rot, flipH and flipV on sp, pic
// and cxnSp (composed with their groups'), written back, and drawn in the
// PDF.

@(private = "file")
NS :: `xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"`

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
sp :: proc(id: int, x, y, cx, cy: int, attrs: string, prst := "rect", text_box := false) -> string {
	if text_box {
		return fmt.tprintf(`<p:sp><p:nvSpPr><p:cNvPr id="%d" name="T%d"/><p:cNvSpPr txBox="1"/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm%s><a:off x="%d" y="%d"/><a:ext cx="%d" cy="%d"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr><p:txBody><a:bodyPr/><a:p><a:r><a:t>Turned</a:t></a:r></a:p></p:txBody></p:sp>`, id, id, attrs, x, y, cx, cy)
	}
	return fmt.tprintf(`<p:sp><p:nvSpPr><p:cNvPr id="%d" name="S%d"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm%s><a:off x="%d" y="%d"/><a:ext cx="%d" cy="%d"/></a:xfrm><a:prstGeom prst="%s"><a:avLst/></a:prstGeom><a:solidFill><a:srgbClr val="336699"/></a:solidFill><a:ln w="12700"><a:solidFill><a:srgbClr val="000000"/></a:solidFill></a:ln></p:spPr></p:sp>`, id, id, attrs, x, y, cx, cy, prst)
}

@(private = "file")
cxn :: proc(id: int, x, y, cx, cy: int, attrs: string, prst := "straightConnector1") -> string {
	return fmt.tprintf(`<p:cxnSp><p:nvCxnSpPr><p:cNvPr id="%d" name="C%d"/><p:cNvCxnSpPr/><p:nvPr/></p:nvCxnSpPr><p:spPr><a:xfrm%s><a:off x="%d" y="%d"/><a:ext cx="%d" cy="%d"/></a:xfrm><a:prstGeom prst="%s"><a:avLst/></a:prstGeom><a:ln w="12700"><a:solidFill><a:srgbClr val="000000"/></a:solidFill></a:ln></p:spPr></p:cxnSp>`, id, id, attrs, x, y, cx, cy, prst)
}

// The importer's plain path: own rotations and flips, a text box, a
// straight connector whose flips say which way it runs, and members of a
// flipped and turned group.
@(test)
plain_import_reads_rotation_and_flip :: proc(t: ^testing.T) {
	M :: 1_000_000
	group := fmt.tprintf(`<p:grpSp><p:nvGrpSpPr><p:cNvPr id="20" name="G"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm rot="10800000" flipH="1"><a:off x="%d" y="%d"/><a:ext cx="%d" cy="%d"/><a:chOff x="0" y="0"/><a:chExt cx="%d" cy="%d"/></a:xfrm></p:grpSpPr>%s</p:grpSp>`,
		6 * M, 3 * M, 2 * M, M, 2 * M, M, sp(21, 0, 0, M, M, ` rot="600000"`))
	tree := strings.concatenate({
		sp(2, M, M, 2 * M, M, ` rot="2700000" flipH="1"`),
		sp(3, M, 3 * M, 2 * M, M, ` rot="-5400000" flipV="true"`, "ellipse"),
		sp(4, 4 * M, M, 2 * M, M, ` rot="16200000"`, text_box = true),
		cxn(5, 4 * M, 3 * M, M, M, ` rot="5400000" flipH="1"`),
		cxn(6, 4 * M, 5 * M, M, M, ``, "bentConnector3"),
		group,
	}, context.temp_allocator)
	data := plain_pptx(tree)
	defer delete(data)
	d: deck.Deck
	defer deck.destroy(&d)
	report: exporter.Import_Report
	if !testing.expect(t, exporter.import_pptx_report(&d, data, &report)) { return }
	testing.expect(t, !report.template, "takes the plain path")
	// A bent connector is not drawn, and says so.
	testing.expect_value(t, report.notes[.Shape_Geometry].count, 1)
	testing.expect_value(t, report.notes[.Rotation].count, 0)
	s := deck.slide_by_id(&d, d.order[0])
	if !testing.expect_value(t, len(s.shapes), 4) { return }
	testing.expect_value(t, s.shapes[0].transform, deck.Object_Transform{rotation = 2_700_000, flip_h = true})
	testing.expect_value(t, s.shapes[0].rect, deck.Box_Rect{M, M, 2 * M, M})
	testing.expect_value(t, s.shapes[1].transform, deck.Object_Transform{rotation = 16_200_000, flip_v = true})
	// The connector's flip is its direction; its transform is a turn.
	testing.expect_value(t, s.shapes[2].kind, deck.Shape_Kind.Line)
	testing.expect_value(t, s.shapes[2].line_ends, u8(12 ~ 5))
	testing.expect_value(t, s.shapes[2].transform, deck.Object_Transform{rotation = 5_400_000})
	// In the group: mirrored (so its own turn runs the other way), then
	// turned a half turn, about the group's centre (7, 3.5) M. Its box at
	// (0..1, 0..1) mirrors to the right half, then turns to the left half.
	testing.expect_value(t, s.shapes[3].rect, deck.Box_Rect{6 * M, 3 * M, M, M})
	testing.expect_value(t, s.shapes[3].transform, deck.Object_Transform{rotation = 10_800_000 - 600_000, flip_h = true})
	if !testing.expect_value(t, len(s.boxes), 1) { return }
	testing.expect_value(t, s.boxes[0].transform, deck.Object_Transform{rotation = 16_200_000})
}

@(private = "file")
turned_deck :: proc(t: ^testing.T, d: ^deck.Deck, art: bool) {
	testing.expect_value(t, deck.init(d, {"Turns", "End"}), deck.Error.None)
	s := deck.slide_by_id(d, d.order[0])
	M :: 1_000_000
	red := deck.color_from_rgba({200, 30, 30, 255})
	_, e1 := deck.insert_shape(d, s.id, deck.with_geometry({rect = {M, M, 2 * M, M}, fill = red, transform = {rotation = 2_700_000, flip_h = true}}, .Right_Arrow), {})
	_, e2 := deck.insert_shape(d, s.id, {kind = .Ellipse, rect = {M, 3 * M, 2 * M, M}, fill = red, transform = {rotation = 100, flip_v = true}}, {})
	_, e3 := deck.insert_shape(d, s.id, {kind = .Line, rect = {4 * M, M, M, M}, outline = red, outline_width = 12_700, line_ends = 12 ~ 5, transform = {rotation = 5_400_000}}, {})
	src := #load("../fixtures/shape-tile.png", []u8)
	_, e4 := deck.insert_shape(d, s.id, {kind = .Picture, rect = {4 * M, 3 * M, 2 * M, M}, transform = {flip_h = true, flip_v = true, rotation = 60_000}}, {}, src)
	box, e5 := deck.insert_text_box(d, s.id, {7 * M, M, 3 * M, M}, {})
	for e in ([?]deck.Error{e1, e2, e3, e4, e5}) { testing.expect_value(t, e, deck.Error.None) }
	b := deck.text_box(s, box)
	testing.expect(t, deck.commit(d, {box, b.field.revision}, "Sideways", {}).changed)
	b = deck.text_box(s, box)
	testing.expect(t, deck.set_object_transform(d, {box, b.field.revision}, {rotation = 16_200_000}, {}).changed)
	if art {
		m := &d.masters[0]
		append(&m.art, deck.Art_Object{kind = .Shape, shape = {id = dagda.Object_Id(deck.MASTER_ID_START + 900), kind = .Rectangle, rect = {0, 0, M, M}, fill = red, transform = {rotation = 1_800_000}}})
	}
}

// Both import paths read back what export writes: without art the deck's
// .pptx takes the plain path, with master art the template path.
@(test)
rotation_and_flip_round_trip_through_pptx :: proc(t: ^testing.T) {
	for art in ([2]bool{false, true}) {
		d: deck.Deck
		turned_deck(t, &d, art)
		defer deck.destroy(&d)
		pptx, err := exporter.export_pptx_bytes(&d)
		defer delete(pptx)
		if !testing.expect_value(t, err, exporter.Error.None) { return }
		back: deck.Deck
		defer deck.destroy(&back)
		report: exporter.Import_Report
		if !testing.expect(t, exporter.import_pptx_report(&back, pptx, &report)) { return }
		testing.expect_value(t, report.template, art)
		testing.expect_value(t, report.notes[.Rotation].count, 0)
		a, b := deck.slide_by_id(&d, d.order[0]), deck.slide_by_id(&back, back.order[0])
		if !testing.expect_value(t, len(b.shapes), len(a.shapes)) { continue }
		for sh, i in a.shapes {
			got := b.shapes[i]
			testing.expectf(t, got.kind == sh.kind && got.rect == sh.rect && got.transform == sh.transform && got.line_ends == sh.line_ends,
				"%v comes back %v %v ends %d (art %v)", sh.kind, got.rect, got.transform, got.line_ends, art)
		}
		if testing.expect_value(t, len(b.boxes), 1) {
			testing.expect_value(t, b.boxes[0].transform, deck.Object_Transform{rotation = 16_200_000})
		}
		if art {
			found := false
			for obj in back.masters[0].art {
				if obj.kind == .Shape && obj.shape.transform == {rotation = 1_800_000} { found = true }
			}
			testing.expect(t, found, "the master's turned art comes back")
		}
	}
}

@(test)
rotation_and_flip_draw_in_the_pdf :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	testing.expect_value(t, deck.init(&d, {"Turns", "End"}), deck.Error.None)
	s := deck.slide_by_id(&d, d.order[0])
	red := deck.color_from_rgba({200, 30, 30, 255})
	// A quarter turn about (2, 1.5) in: cos 0, sin 1 on a page whose y runs up.
	_, _ = deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = {914_400, 914_400, 2 * 914_400, 914_400}, fill = red, transform = {rotation = 5_400_000}}, {})
	_, _ = deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = {914_400, 3 * 914_400, 914_400, 914_400}, fill = red, transform = {flip_h = true}}, {})
	box, _ := deck.insert_text_box(&d, s.id, {5 * 914_400, 914_400, 2 * 914_400, 914_400}, {})
	b := deck.text_box(s, box)
	testing.expect(t, deck.commit(&d, {box, b.field.revision}, "Upside down", {}).changed)
	b = deck.text_box(s, box)
	testing.expect(t, deck.set_object_transform(&d, {box, b.field.revision}, {flip_v = true, flip_h = true}, {}).changed)
	pdf, err := exporter.export_pdf_bytes(&d)
	defer delete(pdf)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	streams := pdf_streams(pdf)
	page_h := f64(deck.SLIDE_HEIGHT_EMU) / 12700
	cx, cy := 144.0, page_h - 108.0
	turn := fmt.tprintf("q 0.00000 -1.00000 1.00000 0.00000 %.3f %.3f cm", cx - cy, cy + cx)
	testing.expectf(t, strings.contains(streams, turn), "the turned rectangle: %s", turn)
	testing.expect(t, strings.contains(streams, "q -1.00000 0.00000 0.00000 1.00000 216.000 0.000 cm"), "the mirrored square")
	// Text is never mirrored: flipped both ways, it is turned a half turn.
	tx, ty := 5.0 * 72 + 72, page_h - 108.0
	half := fmt.tprintf("q -1.00000 -0.00000 0.00000 -1.00000 %.3f %.3f cm", 2 * tx, 2 * ty)
	testing.expectf(t, strings.contains(streams, half), "the upside-down text: %s", half)
}
