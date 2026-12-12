package export_test

import "core:encoding/xml"
import "core:strings"
import "core:testing"
import deck "../../deck"
import exporter "../../export"

@(private = "file")
MIDNIGHT :: #load("../fixtures/templates/midnight.pptx", []u8)

// A file over a limit is refused, and the report says which limit; under
// the defaults the same file imports. tests/pptx_hostile covers the
// hostile files themselves.
@(test)
test_import_limits_refuse :: proc(t: ^testing.T) {
	Case :: struct { limits: exporter.Pptx_Limits, met: exporter.Import_Limit }
	cases := [?]Case{
		{{entries = 3}, .Entries},
		{{part_bytes = 512}, .Part_Size},
		{{part_elements = 20}, .Part_Elements},
		{{xml_bytes = 8192}, .Bytes},
	}
	for c in cases {
		limits := exporter.PPTX_LIMITS
		if c.limits.entries != 0 { limits.entries = c.limits.entries }
		if c.limits.part_bytes != 0 { limits.part_bytes = c.limits.part_bytes }
		if c.limits.part_elements != 0 { limits.part_elements = c.limits.part_elements }
		if c.limits.xml_bytes != 0 { limits.xml_bytes = c.limits.xml_bytes }
		d: deck.Deck
		report: exporter.Import_Report
		testing.expectf(t, !exporter.import_pptx_limits(&d, MIDNIGHT, &report, limits), "%v refuses", c.met)
		testing.expect_value(t, report.limit, c.met)
		deck.destroy(&d)
	}
	d: deck.Deck
	defer deck.destroy(&d)
	report: exporter.Import_Report
	testing.expect(t, exporter.import_pptx_limits(&d, MIDNIGHT, &report, exporter.PPTX_LIMITS), "imports within the defaults")
	testing.expect_value(t, report.limit, exporter.Import_Limit.None)
}

// Over the picture budgets, pictures are left out with a note and the
// rest of the file still imports.
@(test)
test_import_picture_budget :: proc(t: ^testing.T) {
	limits := exporter.PPTX_LIMITS
	limits.picture_pixels = 1
	d: deck.Deck
	defer deck.destroy(&d)
	report: exporter.Import_Report
	if !testing.expect(t, exporter.import_pptx_limits(&d, MIDNIGHT, &report, limits), "imports") { return }
	testing.expect(t, report.notes[.Picture_Budget].count > 0, "pictures over the budget are noted")
	testing.expect_value(t, len(d.pictures), 0)
}

// A relationship is followed only to a part inside the package.
@(test)
test_related_part_stays_in_package :: proc(t: ^testing.T) {
	Case :: struct { target, want: string }
	cases := [?]Case{
		{"../slideLayouts/slideLayout1.xml", "ppt/slideLayouts/slideLayout1.xml"},
		{"/ppt/media/image1.png", "ppt/media/image1.png"},
		{"../../../etc/passwd", ""},
		{"/../etc/passwd", ""},
		{"file:///etc/passwd", ""},
		{"http://example.com/x.png", ""},
		{"..\\..\\x.png", ""},
		{"", ""},
	}
	for c in cases {
		text := strings.concatenate({`<Relationships><Relationship Id="rId1" Type="http://x/image" Target="`, c.target, `"/></Relationships>`})
		defer delete(text)
		rels, err := xml.parse(text)
		if !testing.expect_value(t, err, xml.Error.None) { continue }
		defer xml.destroy(rels)
		testing.expectf(t, exporter.related_part(rels, "ppt/slides/slide1.xml", "rId1", "/image") == c.want, "%q resolves to %q", c.target, c.want)
	}
}
