package export

import "core:fmt"
import "core:strings"

// What a PowerPoint import could not bring across exactly. Each kind of
// difference is counted once per object it touched, with the first place
// it was seen, so the editor can show a short notice and a list of what
// was approximated or left out. Nothing the model cannot hold is dropped
// without an entry here.
Import_Note_Kind :: enum u8 {
	Gradient_Fill,
	Pattern_Fill,
	Picture_Fill,
	Effect,
	Three_D,
	Line_Style,
	Shape_Geometry,
	Rotation,
	Group,
	Graphic_Frame,
	Picture_Format,
	Picture_Too_Large,
	Tiled_Background,
	Color_Adjustment,
	Picture_List,
	Vertical_Text,
	Slide_Size,
	Slide_Color_Map,
	Too_Many_Masters,
	Too_Many_Layouts,
	Too_Many_Art,
	Too_Many_Placeholders,
	Too_Many_Fonts,
	Too_Many_Objects,
	Too_Many_Slides,
	// Kinds of object a preview would otherwise drop without a word, so a
	// caller can say the preview is partial.
	Table,
	Chart,
	Diagram,
	OLE_Object,
	Media,
	Group_Depth,
	Picture_Missing,
	Picture_Budget,
}

// The limit (Pptx_Limits) a file met, if any.
Import_Limit :: enum u8 {
	None,
	Entries,       // more ZIP members than limits.entries
	Part_Size,     // an XML part over limits.part_bytes
	Part_Elements, // an XML part with more tags than limits.part_elements
	Bytes,         // more XML read in all than limits.xml_bytes
	// The XML parser's own limits (pptx_xml_limits, office-formats'
	// opc.Xml_Limits), which a real part meets only by being built to:
	Part_Depth,      // an XML part with elements nested more than 128 deep
	Part_Attributes, // more than 128 attributes on an element, or 500,000 in a part
	Part_Text,       // an attribute value over 64 KiB
}

IMPORT_NOTE_PLACE_BYTES :: 80

Import_Note :: struct {
	count:     int,
	place:     [IMPORT_NOTE_PLACE_BYTES]u8,
	place_len: int,
}

Import_Report :: struct {
	notes:    [Import_Note_Kind]Import_Note,
	// Whether the file's masters, layouts and theme were imported (false for
	// a file VisiDeck wrote itself, which keeps the deck's built-in look).
	template: bool,
	masters:  int,
	layouts:  int,
	// Slide size of a file that is not 16:9, in EMU.
	slide_cx, slide_cy: i64,
	// The limit the file met. With an import that failed, it is why; with
	// one that succeeded, parts over it were left out.
	limit:    Import_Limit,
}

@(private = "file")
IMPORT_NOTE_TEXT := [Import_Note_Kind][2]string{
	.Gradient_Fill         = {"gradient fill drawn in its first colour", "gradient fills drawn in their first colour"},
	.Pattern_Fill          = {"pattern fill drawn in its foreground colour", "pattern fills drawn in their foreground colour"},
	.Picture_Fill          = {"shape filled with a picture drawn as a rectangular picture", "shapes filled with a picture drawn as rectangular pictures"},
	.Effect                = {"shadow, glow or other effect left off", "shadows, glows or other effects left off"},
	.Three_D               = {"3-D effect left off", "3-D effects left off"},
	.Line_Style            = {"dashed line or arrowhead drawn as a plain line", "dashed lines or arrowheads drawn as plain lines"},
	.Shape_Geometry        = {"shape VisiDeck cannot draw left out", "shapes VisiDeck cannot draw left out"},
	.Rotation              = {"rotated object drawn upright", "rotated objects drawn upright"},
	.Group                 = {"group taken apart into its objects", "groups taken apart into their objects"},
	.Graphic_Frame         = {"ink or other object VisiDeck cannot show left out", "ink or other objects VisiDeck cannot show left out"},
	.Picture_Format        = {"picture that is not PNG or JPEG left out", "pictures that are not PNG or JPEG left out"},
	.Picture_Too_Large     = {"picture over 25 MB left out", "pictures over 25 MB left out"},
	.Tiled_Background      = {"tiled picture background stretched to fill the slide", "tiled picture backgrounds stretched to fill the slide"},
	.Color_Adjustment      = {"colour adjustment approximated", "colour adjustments approximated"},
	.Picture_List          = {"picture list shown with bullets", "picture lists shown with bullets"},
	.Vertical_Text         = {"vertical text shown horizontally", "vertical texts shown horizontally"},
	.Slide_Size            = {"", ""},
	.Slide_Color_Map       = {"slide colour mapping ignored", "slide colour mappings ignored"},
	.Too_Many_Masters      = {"master beyond 8 left out; its slides use the first master", "masters beyond 8 left out; their slides use the first master"},
	.Too_Many_Layouts      = {"layout beyond 32 in a master left out", "layouts beyond 32 in a master left out"},
	.Too_Many_Art          = {"object beyond 64 on a master or layout left out", "objects beyond 64 on a master or layout left out"},
	.Too_Many_Placeholders = {"placeholder beyond 16 left out", "placeholders beyond 16 left out"},
	.Too_Many_Fonts        = {"font beyond 64 shown in the default font", "fonts beyond 64 shown in the default font"},
	.Too_Many_Objects      = {"object beyond 200 on a slide left out", "objects beyond 200 on a slide left out"},
	.Too_Many_Slides       = {"slide beyond 200 left out", "slides beyond 200 left out"},
	.Table                 = {"table left out", "tables left out"},
	.Chart                 = {"chart left out", "charts left out"},
	.Diagram               = {"diagram left out", "diagrams left out"},
	.OLE_Object            = {"embedded object left out", "embedded objects left out"},
	.Media                 = {"video or sound shown as a still picture", "videos or sounds shown as still pictures"},
	.Group_Depth           = {"group nested too deeply left out", "groups nested too deeply left out"},
	.Picture_Missing       = {"picture missing from the file left out", "pictures missing from the file left out"},
	.Picture_Budget        = {"picture beyond the import's picture limit left out", "pictures beyond the import's picture limit left out"},
}

// import_report_add counts one more of kind, remembering where the first
// one was.
import_report_add :: proc(r: ^Import_Report, kind: Import_Note_Kind, place: string) {
	if r == nil { return }
	note := &r.notes[kind]
	if note.count == 0 {
		// Cut at a whole UTF-8 sequence.
		n := min(len(place), IMPORT_NOTE_PLACE_BYTES)
		for n > 0 && n < len(place) && place[n] & 0xC0 == 0x80 { n -= 1 }
		note.place_len = copy(note.place[:], place[:n])
	}
	note.count += 1
}

import_report_count :: proc(r: ^Import_Report) -> (n: int) {
	if r == nil { return 0 }
	for note in r.notes { if note.count > 0 { n += 1 } }
	return n
}

// import_report_line writes kind's entry as one sentence, such as
// "2 gradient fills drawn in their first colour (first on layout "Title Slide")",
// or returns "" when there is none.
import_report_line :: proc(r: ^Import_Report, kind: Import_Note_Kind, buf: []u8) -> string {
	note := &r.notes[kind]
	if note.count == 0 { return "" }
	b := strings.builder_from_bytes(buf)
	if kind == .Slide_Size {
		fmt.sbprintf(&b, "Slides of %.2f × %.2f in stretched to 16:9", f64(r.slide_cx) / 914_400, f64(r.slide_cy) / 914_400)
		return strings.to_string(b)
	}
	text := IMPORT_NOTE_TEXT[kind]
	if note.count == 1 {
		fmt.sbprintf(&b, "1 %s", text[0])
	} else {
		fmt.sbprintf(&b, "%d %s", note.count, text[1])
	}
	if note.place_len > 0 {
		fmt.sbprintf(&b, note.count == 1 ? " (%s)" : " (first %s)", string(note.place[:note.place_len]))
	}
	return strings.to_string(b)
}

// import_report_summary is the notice's one line: how many kinds of
// difference there were.
import_report_summary :: proc(r: ^Import_Report, buf: []u8) -> string {
	n := import_report_count(r)
	if n == 0 { return "" }
	if n == 1 { return fmt.bprintf(buf, "Imported from PowerPoint with 1 difference") }
	return fmt.bprintf(buf, "Imported from PowerPoint with %d differences", n)
}
