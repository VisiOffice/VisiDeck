package export

import "core:encoding/xml"
import "core:fmt"
import "core:strconv"
import "core:strings"
import deck "../deck"

// Preset shapes (#53) in .pptx: each geometry is the preset geometry of
// the same name, with the same adjust values, so a shape round-trips with
// its adjustment.
PPTX_PRESET_NAMES :: [deck.Shape_Geometry]string {
	.None = "rect", .Rounded_Rectangle = "roundRect", .Triangle = "triangle",
	.Right_Arrow = "rightArrow", .Left_Arrow = "leftArrow", .Up_Arrow = "upArrow", .Down_Arrow = "downArrow",
	.Chevron = "chevron", .Star = "star5", .Callout = "wedgeRoundRectCallout",
}

// The cNvPr name an unnamed shape is written with.
pptx_shape_name :: proc(sh: deck.Shape) -> string {
	return sh.geometry == .None ? "Rectangle" : deck.shape_display_name(sh)
}

// write_preset_geometry writes a preset's prstGeom with its adjust values.
write_preset_geometry :: proc(b: ^strings.Builder, sh: deck.Shape) {
	names := PPTX_PRESET_NAMES
	counts := deck.SHAPE_ADJUST_COUNTS
	n := counts[sh.geometry]
	fmt.sbprintf(b, `<a:prstGeom prst="%s"><a:avLst>`, names[sh.geometry])
	for i in 0 ..< n {
		if n == 1 {
			fmt.sbprintf(b, `<a:gd name="adj" fmla="val %d"/>`, sh.adjust[i])
		} else {
			fmt.sbprintf(b, `<a:gd name="adj%d" fmla="val %d"/>`, i + 1, sh.adjust[i])
		}
	}
	strings.write_string(b, `</a:avLst></a:prstGeom>`)
}

// pptx_geometry_of names the geometry a prstGeom's preset becomes, or
// reports a preset that is not one of them. wedgeRectCallout is the
// speech bubble with square corners.
pptx_geometry_of :: proc(prst: string) -> (deck.Shape_Geometry, bool) {
	if prst == "wedgeRectCallout" { return .Callout, true }
	names := PPTX_PRESET_NAMES
	for name, g in names {
		if g > .Rounded_Rectangle && name == prst { return g, true }
	}
	return .None, false
}

// pptx_geometry_adjust reads a preset's adjust values from its avLst,
// keeping the preset's default for each one not given, and bounds them
// as the deck stores them.
pptx_geometry_adjust :: proc(doc: ^xml.Document, geom: xml.Element_ID, g: deck.Shape_Geometry, prst: string) -> (adjust: [deck.MAX_SHAPE_ADJUST]i32) {
	defaults := deck.SHAPE_ADJUST_DEFAULTS
	counts := deck.SHAPE_ADJUST_COUNTS
	adjust = defaults[g]
	if prst == "wedgeRectCallout" { adjust[2] = 0 }
	n := counts[g]
	av, has := xml_child(doc, geom, "avLst")
	if !has { return }
	for v in doc.elements[av].value {
		gd, is_el := v.(xml.Element_ID)
		if !is_el || xml_name(doc.elements[gd].ident) != "gd" { continue }
		name := xml_attr(doc, gd, "name")
		at := -1
		if name == "adj" {
			at = 0
		} else if len(name) == 4 && strings.has_prefix(name, "adj") && name[3] >= '1' && name[3] <= '3' {
			at = int(name[3] - '1')
		}
		if at < 0 || at >= n { continue }
		_, _, num := strings.partition(xml_attr(doc, gd, "fmla"), "val ")
		value, ok := strconv.parse_i64(strings.trim_space(num))
		if !ok { continue }
		lo := g == .Callout && at < 2 ? -i64(deck.SHAPE_ADJUST_LIMIT) : 0
		adjust[at] = i32(clamp(value, lo, i64(deck.SHAPE_ADJUST_LIMIT)))
	}
	return
}

is_pptx_geometry :: proc(prst: string) -> bool {
	_, known := pptx_geometry_of(prst)
	return known
}
