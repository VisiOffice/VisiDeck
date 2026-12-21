package export_test

import "core:fmt"
import "core:strings"
import "core:testing"
import deck "../../deck"
import exporter "../../export"
import ozip "office:zip"

// The importer reads packages through office-formats, whose XML parser
// refuses what the old reader let through: a DOCTYPE (and with it every
// entity), nesting past 128, an attribute over 64 KiB and more than 128
// attributes on an element. tests/pptx_hostile has the full-size files.

@(private = "file")
OF_NS :: `xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"`

// one_slide is a one-slide package, written with the office-formats ZIP
// writer, with prolog before the slide's root element and tree in its
// shape tree.
@(private = "file")
one_slide :: proc(t: ^testing.T, prolog, tree: string) -> []u8 {
	rel :: "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
	slide := fmt.tprintf(`<?xml version="1.0" encoding="UTF-8"?>%s<p:sld %s><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>%s</p:spTree></p:cSld></p:sld>`, prolog, OF_NS, tree)
	text := [?][2]string{
		{"[Content_Types].xml", `<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/></Types>`},
		{"_rels/.rels", fmt.tprintf(`<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="%s/officeDocument" Target="ppt/presentation.xml"/></Relationships>`, rel)},
		{"ppt/presentation.xml", fmt.tprintf(`<p:presentation %s><p:sldIdLst><p:sldId id="256" r:id="rId1"/></p:sldIdLst><p:sldSz cx="12192000" cy="6858000"/></p:presentation>`, OF_NS)},
		{"ppt/_rels/presentation.xml.rels", fmt.tprintf(`<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="%s/slide" Target="slides/slide1.xml"/></Relationships>`, rel)},
		{"ppt/slides/slide1.xml", slide},
	}
	entries: [len(text)]ozip.Write_Entry
	for p, i in text { entries[i] = {name = p[0], data = transmute([]u8)p[1], method = .Deflate} }
	out, err := ozip.write(entries[:], {order = .Preserve})
	testing.expect_value(t, err, ozip.Error.None)
	return out
}

@(private = "file")
OF_RECT :: `<p:sp><p:nvSpPr><p:cNvPr id="3" name="R3"%s/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="100" cy="100"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:sp>`

@(test)
office_formats_refuses_what_the_parser_refuses :: proc(t: ^testing.T) {
	Case :: struct { name, prolog, tree: string, ok: bool, limit: exporter.Import_Limit }
	deep := strings.concatenate({strings.repeat("<p:grpSp>", 200, context.temp_allocator), strings.repeat("</p:grpSp>", 200, context.temp_allocator)}, context.temp_allocator)
	long_name := fmt.tprintf(` descr="%s"`, strings.repeat("x", 70 * 1024, context.temp_allocator))
	many := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 200 { fmt.sbprintf(&many, ` x%d="1"`, i) }
	cases := [?]Case{
		{"plain", "", fmt.tprintf(OF_RECT, ""), true, .None},
		{"doctype", `<!DOCTYPE p:sld [<!ENTITY a "aaaa">]>`, fmt.tprintf(OF_RECT, ""), false, .None},
		{"deep", "", deep, false, .Part_Depth},
		{"huge attribute", "", fmt.tprintf(OF_RECT, long_name), false, .Part_Text},
		{"many attributes", "", fmt.tprintf(OF_RECT, strings.to_string(many)), false, .Part_Attributes},
	}
	for c in cases {
		data := one_slide(t, c.prolog, c.tree)
		defer delete(data)
		d: deck.Deck
		report: exporter.Import_Report
		testing.expectf(t, exporter.import_pptx_report(&d, data, &report) == c.ok, "%s: imports is %v", c.name, c.ok)
		testing.expectf(t, report.limit == c.limit, "%s: limit %v, want %v", c.name, report.limit, c.limit)
		deck.destroy(&d)
	}
}

// Exports are read back by the same reader, and two exports of one deck
// are the same bytes.
@(test)
office_formats_export_round_trip :: proc(t: ^testing.T) {
	d: deck.Deck
	defer deck.destroy(&d)
	testing.expect_value(t, deck.init(&d, {"One", "Two"}), deck.Error.None)
	a, err := exporter.export_pptx_bytes(&d)
	defer delete(a)
	if !testing.expect_value(t, err, exporter.Error.None) { return }
	b, _ := exporter.export_pptx_bytes(&d)
	defer delete(b)
	testing.expect(t, string(a) == string(b), "exports are deterministic")
	back: deck.Deck
	defer deck.destroy(&back)
	testing.expect(t, exporter.import_pptx(&back, a), "the export imports")
	testing.expect_value(t, deck.slide_count(&back), 2)
}
