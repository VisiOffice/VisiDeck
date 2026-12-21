// Headless, zero-dependency 16:9 PowerPoint (.pptx) exporter for VisiDeck.
//
// Writes a deterministic ECMA-376 / PresentationML OpenXML package as an
// uncompressed (stored) ZIP archive using core:hash CRC-32 with fixed DOS
// date/time metadata (no wall-clock timestamps), so exporting the same deck
// twice produces byte-identical files.
package export

import "core:fmt"
import "core:hash"
import "core:math"
import "core:mem"
import "core:strings"
import aw "../atomic_write"
import deck "../deck"
import "dagda:dagda"

// Standard 16:9 widescreen slide dimensions in EMU (1 pt = 12700 EMU):
// 960 x 540 pt = 13.3333" x 7.5" = 12192000 x 6858000 EMU.
PPTX_SLIDE_CX :: i64(12192000)
PPTX_SLIDE_CY :: i64(6858000)
PPTX_NOTES_CX :: i64(6858000)
PPTX_NOTES_CY :: i64(9144000)

// Bullet indentation in EMU (OOXML supports levels 0..8).
PPTX_BULLET_BASE_MARL :: i64(285750) // 22.5 pt
PPTX_BULLET_STEP_MARL :: i64(285750) // +22.5 pt per nesting level
PPTX_BULLET_INDENT    :: i64(-228600) // -18 pt hanging indent

PPTX_Box :: struct {
	x, y, cx, cy: i64,
}

PPTX_Slide_Placement :: struct {
	title: PPTX_Box,
	body:  PPTX_Box,
}

// pptx_slide_placement returns the title and body placeholder geometry for a
// slide. The deck stores boxes in EMU, PowerPoint's own unit, so they are
// written as they are. Slide 0 (the master and layout) gets the defaults.
pptx_slide_placement :: proc(d: ^deck.Deck, slide_id: deck.Slide_Id) -> PPTX_Slide_Placement {
	title, body := deck.DEFAULT_TITLE_RECT, deck.DEFAULT_BODY_RECT
	if slide_id != 0 {
		if slide := deck.slide_by_id(d, slide_id); slide != nil {
			title, body = deck.title_field(slide).rect, deck.body_field(slide).rect
		}
	}
	xfrm :: proc(r: deck.Box_Rect) -> PPTX_Box {
		return {x = i64(r.x), y = i64(r.y), cx = i64(r.width), cy = i64(r.height)}
	}
	return {title = xfrm(title), body = xfrm(body)}
}

// --- Stored (uncompressed) deterministic ZIP writer ---

@(private)
ZIP_DOS_TIME :: u16(0x0000) // 00:00:00
@(private)
ZIP_DOS_DATE :: u16(0x0021) // 1980-01-01 (constant, valid DOS date, no timestamps)

@(private)
Zip_Entry :: struct {
	name:         string,
	crc:          u32,
	size:         u32,
	local_offset: u32,
}

@(private)
Zip_Writer :: struct {
	allocator: mem.Allocator,
	buf:       [dynamic]u8,
	entries:   [dynamic]Zip_Entry,
}

@(private)
zip_init :: proc(z: ^Zip_Writer, allocator := context.allocator) {
	z.allocator = allocator
	z.buf = make([dynamic]u8, 0, 16384, allocator)
	z.entries = make([dynamic]Zip_Entry, 0, 24, allocator)
}

@(private)
zip_destroy :: proc(z: ^Zip_Writer) {
	for e in z.entries {
		delete(e.name, z.allocator)
	}
	delete(z.entries)
	delete(z.buf)
	z^ = {}
}

@(private)
zip_put_u16 :: proc(buf: ^[dynamic]u8, v: u16) {
	append(buf, u8(v & 0xFF), u8((v >> 8) & 0xFF))
}

@(private)
zip_put_u32 :: proc(buf: ^[dynamic]u8, v: u32) {
	append(buf, u8(v & 0xFF), u8((v >> 8) & 0xFF), u8((v >> 16) & 0xFF), u8((v >> 24) & 0xFF))
}

@(private)
zip_add_stored :: proc(z: ^Zip_Writer, name: string, data: []u8) {
	local_offset := u32(len(z.buf))
	crc := hash.crc32(data)
	size := u32(len(data))
	name_len := u16(len(name))

	// Local file header (30 bytes + name + data).
	zip_put_u32(&z.buf, 0x04034b50)
	zip_put_u16(&z.buf, 20)           // version needed: 2.0
	zip_put_u16(&z.buf, 0)            // flags
	zip_put_u16(&z.buf, 0)            // method: 0 (store)
	zip_put_u16(&z.buf, ZIP_DOS_TIME) // mod time
	zip_put_u16(&z.buf, ZIP_DOS_DATE) // mod date
	zip_put_u32(&z.buf, crc)
	zip_put_u32(&z.buf, size)         // compressed size
	zip_put_u32(&z.buf, size)         // uncompressed size
	zip_put_u16(&z.buf, name_len)
	zip_put_u16(&z.buf, 0)            // extra length
	append(&z.buf, ..transmute([]u8)name)
	append(&z.buf, ..data)

	append(&z.entries, Zip_Entry{
		name         = strings.clone(name, z.allocator),
		crc          = crc,
		size         = size,
		local_offset = local_offset,
	})
}

@(private)
zip_add_string :: proc(z: ^Zip_Writer, name: string, text: string) {
	zip_add_stored(z, name, transmute([]u8)text)
}

@(private)
zip_finish :: proc(z: ^Zip_Writer) -> []u8 {
	cd_offset := u32(len(z.buf))
	for e in z.entries {
		// Central directory file header (46 bytes + name).
		zip_put_u32(&z.buf, 0x02014b50)
		zip_put_u16(&z.buf, 20)           // version made by: 2.0
		zip_put_u16(&z.buf, 20)           // version needed: 2.0
		zip_put_u16(&z.buf, 0)            // flags
		zip_put_u16(&z.buf, 0)            // method: 0 (store)
		zip_put_u16(&z.buf, ZIP_DOS_TIME) // mod time
		zip_put_u16(&z.buf, ZIP_DOS_DATE) // mod date
		zip_put_u32(&z.buf, e.crc)
		zip_put_u32(&z.buf, e.size)
		zip_put_u32(&z.buf, e.size)
		zip_put_u16(&z.buf, u16(len(e.name)))
		zip_put_u16(&z.buf, 0)            // extra length
		zip_put_u16(&z.buf, 0)            // comment length
		zip_put_u16(&z.buf, 0)            // disk number start
		zip_put_u16(&z.buf, 0)            // internal attrs
		zip_put_u32(&z.buf, 0)            // external attrs
		zip_put_u32(&z.buf, e.local_offset)
		append(&z.buf, ..transmute([]u8)e.name)
	}
	cd_size := u32(len(z.buf)) - cd_offset
	entry_count := u16(len(z.entries))

	// End of central directory record (22 bytes).
	zip_put_u32(&z.buf, 0x06054b50)
	zip_put_u16(&z.buf, 0)           // this disk
	zip_put_u16(&z.buf, 0)           // disk with central directory
	zip_put_u16(&z.buf, entry_count) // entries on this disk
	zip_put_u16(&z.buf, entry_count) // total entries
	zip_put_u32(&z.buf, cd_size)
	zip_put_u32(&z.buf, cd_offset)
	zip_put_u16(&z.buf, 0)           // comment length

	for e in z.entries {
		delete(e.name, z.allocator)
	}
	delete(z.entries)
	z.entries = nil
	out := z.buf[:]
	z.buf = nil
	return out
}

// --- XML helpers ---

// write_cnvpr writes a slide object's cNvPr: its own name when it has one,
// else fallback (followed by number when number >= 0), and hidden="1" when
// the person hid it (#55).
@(private)
write_cnvpr :: proc(b: ^strings.Builder, id: int, name: deck.Name_Text, hidden: bool, fallback: string, number := -1) {
	fmt.sbprintf(b, `<p:cNvPr id="%d" name="`, id)
	own := name
	if own.length > 0 {
		xml_write_escaped(b, deck.name_string(&own))
	} else if number >= 0 {
		fmt.sbprintf(b, "%s %d", fallback, number)
	} else {
		strings.write_string(b, fallback)
	}
	strings.write_string(b, hidden ? `" hidden="1"/>` : `"/>`)
}

@(private)
xml_write_escaped :: proc(b: ^strings.Builder, text: string) {
	for ch in text {
		switch ch {
		case '&':
			strings.write_string(b, "&amp;")
		case '<':
			strings.write_string(b, "&lt;")
		case '>':
			strings.write_string(b, "&gt;")
		case '"':
			strings.write_string(b, "&quot;")
		case '\'':
			strings.write_string(b, "&apos;")
		case:
			// XML 1.0 forbids control characters below 0x20 except tab, LF, CR.
			if ch >= 0x20 || ch == '\t' || ch == '\n' || ch == '\r' {
				strings.write_rune(b, ch)
			}
		}
	}
}

@(private)
write_xfrm :: proc(b: ^strings.Builder, box: PPTX_Box) {
	fmt.sbprintf(b, `<a:xfrm><a:off x="%d" y="%d"/><a:ext cx="%d" cy="%d"/></a:xfrm>`, box.x, box.y, box.cx, box.cy)
}

// --- Package XML builders ---

@(private)
PPTX_ROOT_RELS :: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="ppt/presentation.xml"/>
</Relationships>
`

@(private)
PPTX_SLIDE_MASTER_RELS :: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="../theme/theme1.xml"/>
</Relationships>
`

@(private)
PPTX_SLIDE_LAYOUT_RELS :: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="../slideMasters/slideMaster1.xml"/>
</Relationships>
`

@(private)
PPTX_NOTES_MASTER_RELS :: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="../theme/theme1.xml"/>
</Relationships>
`

@(private)
PPTX_NOTES_MASTER_XML :: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:notesMaster xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
  <p:cSld>
    <p:bg><p:bgPr><a:solidFill><a:schemeClr val="bg1"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>
    <p:spTree>
      <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
      <p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>
      <p:sp>
        <p:nvSpPr><p:cNvPr id="2" name="Slide Image Placeholder 1"/><p:cNvSpPr><a:spLocks noGrp="1" noRot="1" noChangeAspect="1"/></p:cNvSpPr><p:nvPr><p:ph type="sldImg"/></p:nvPr></p:nvSpPr>
        <p:spPr><a:xfrm><a:off x="685800" y="1143000"/><a:ext cx="5486400" cy="3086100"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr>
      </p:sp>
      <p:sp>
        <p:nvSpPr><p:cNvPr id="3" name="Notes Placeholder 2"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr>
        <p:spPr><a:xfrm><a:off x="685800" y="4572000"/><a:ext cx="5486400" cy="3657600"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr>
        <p:txBody><a:bodyPr vert="horz" lIns="91440" tIns="45720" rIns="91440" bIns="45720" rtlCol="0"/><a:lstStyle/><a:p><a:endParaRPr lang="en-US"/></a:p></p:txBody>
      </p:sp>
    </p:spTree>
  </p:cSld>
  <p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>
  <p:notesStyle>
    <a:lvl1pPr marL="0" algn="l"><a:defRPr sz="1200"><a:solidFill><a:schemeClr val="tx1"/></a:solidFill><a:latin typeface="+mn-lt"/></a:defRPr></a:lvl1pPr>
  </p:notesStyle>
</p:notesMaster>
`

@(private)
PPTX_Media :: struct {
	hash:   deck.Image_Hash,
	target: string, // "media/image1.png"
	zip_path: string, // "ppt/media/image1.png"
	bytes:  []u8,
	is_png: bool,
}

@(private)
PPTX_Slide_Media :: struct {
	media_idx: int,
	rid:       int,
}

@(private)
find_pptx_media :: proc(media: []PPTX_Media, hash: deck.Image_Hash) -> (idx: int, ok: bool) {
	for m, i in media {
		if m.hash == hash {
			return i, true
		}
	}
	return -1, false
}

@(private)
write_srgb_clr :: proc(b: ^strings.Builder, c: dagda.Color) {
	if c.a == 255 {
		fmt.sbprintf(b, `<a:srgbClr val="%02X%02X%02X"/>`, c.r, c.g, c.b)
	} else {
		alpha := clamp(int(math.round(f64(c.a) * 100000.0 / 255.0)), 0, 100000)
		fmt.sbprintf(b, `<a:srgbClr val="%02X%02X%02X"><a:alpha val="%d"/></a:srgbClr>`, c.r, c.g, c.b, alpha)
	}
}

// How a part's shapes are painted: the master and layout their scheme
// colours resolve through, and whether scheme colours are written as they
// are (in a deck exported with its own template) or as the RGB they show.
@(private)
Pptx_Paint :: struct {
	d:      ^deck.Deck,
	m:      ^deck.Master,
	l:      ^deck.Layout,
	scheme: bool,
}

@(private)
slide_paint :: proc(d: ^deck.Deck, slide: ^deck.Slide, scheme := false) -> Pptx_Paint {
	m, l := deck.slide_master_layout(d, slide)
	return {d = d, m = m, l = l, scheme = scheme}
}

// write_paint_color writes a visible colour: as a scheme colour when p
// keeps them, else as the RGB it resolves to.
@(private)
write_paint_color :: proc(b: ^strings.Builder, p: Pptx_Paint, cv: deck.Color_Value) {
	if p.scheme && cv.kind == .Scheme {
		write_scheme_clr(b, cv.role, cv.tint, cv.rgba.a)
	} else {
		write_srgb_clr(b, deck.resolve_color_in(p.m, p.l, cv))
	}
}

@(private)
write_line :: proc(b: ^strings.Builder, p: Pptx_Paint, sh: deck.Shape) {
	if deck.resolve_color_in(p.m, p.l, sh.outline).a > 0 && sh.outline_width > 0 {
		fmt.sbprintf(b, `<a:ln w="%d"><a:solidFill>`, sh.outline_width)
		write_paint_color(b, p, sh.outline)
		strings.write_string(b, `</a:solidFill></a:ln>`)
	} else {
		fmt.sbprintf(b, `<a:ln w="%d"><a:noFill/></a:ln>`, sh.outline_width)
	}
}

@(private)
write_shape_fill_and_line :: proc(b: ^strings.Builder, p: Pptx_Paint, sh: deck.Shape, allow_fill: bool) {
	fill := deck.resolve_color_in(p.m, p.l, sh.fill)
	if allow_fill && fill.a > 0 {
		strings.write_string(b, `<a:solidFill>`)
		write_paint_color(b, p, sh.fill)
		strings.write_string(b, `</a:solidFill>`)
	} else {
		strings.write_string(b, `<a:noFill/>`)
	}
	write_line(b, p, sh)
}

// The no-move and no-resize locks of a locked object, as spLocks/picLocks attributes.
@(private)
lock_attrs :: proc(locked: bool) -> string {
	return locked ? ` noMove="1" noResize="1"` : ""
}

// A shape's cNvSpPr, with its locks when it is locked.
@(private)
write_shape_nv :: proc(b: ^strings.Builder, locked: bool) {
	if locked {
		strings.write_string(b, `<p:cNvSpPr><a:spLocks noMove="1" noResize="1"/></p:cNvSpPr>`)
	} else {
		strings.write_string(b, `<p:cNvSpPr/>`)
	}
}

// Text inside a rectangle or ellipse: wrapped in the shape less its insets,
// anchored top, middle or bottom, centred unless a paragraph says otherwise,
// in the colour that contrasts with the fill unless a run sets one.
@(private)
write_shape_text :: proc(b: ^strings.Builder, p: Pptx_Paint, shape: deck.Shape) {
	if !shape.has_text || len(shape.text.text) == 0 { return }
	sh := shape
	field := deck.shape_text_field(&sh)
	if field == nil { return }
	d := p.d
	// Shape text's insets and anchor do not depend on the slide.
	body := deck.resolve_body_props(d, nil, sh.text.body_props, is_shape = true)
	anchors := [deck.Text_V_Align]string{.Inherit = "ctr", .Top = "t", .Middle = "ctr", .Bottom = "b"}
	look := deck.resolve_character_in(d, p.m, p.l, 0, {}, is_shape = true, shape_fill = sh.fill)
	if p.scheme {
		// Insets only when the shape sets its own (PowerPoint's default is
		// VisiDeck's); the anchor always, as PowerPoint's default (top) is
		// not VisiDeck's (middle).
		strings.write_string(b, `<p:txBody><a:bodyPr wrap="square"`)
		if sh.text.body_props.has_insets { write_insets(b, body.insets) }
		fmt.sbprintf(b, ` anchor="%s" rtlCol="0"/>`, anchors[body.valign])
		write_field_paragraphs(b, field, int(deck.shape_text_points(&sh)) * 100, look.color, &d.fonts, exact = true, font = look.family)
	} else {
		fmt.sbprintf(b, `<p:txBody><a:bodyPr wrap="square" lIns="%d" tIns="%d" rIns="%d" bIns="%d" anchor="%s" rtlCol="0"/>`,
			body.insets[0], body.insets[1], body.insets[2], body.insets[3], anchors[body.valign])
		write_field_paragraphs(b, field, int(deck.shape_text_points(&sh)) * 100, look.color, &d.fonts)
	}
	strings.write_string(b, `</p:txBody>`)
}

// Pptx_Groups writes a slide's groups (#85) as group shapes around their
// objects while the objects are written back to front. Each group's
// transform is the identity: its children keep their slide coordinates.
@(private)
Pptx_Groups :: struct {
	open:    [deck.MAX_SLIDE_GROUPS]dagda.Object_Id,
	n:       int,
	next_id: int, // the cNvPr ID of the next group shape
}

// pptx_groups_enter closes the group shapes id is not in and opens the
// ones it is in, before id is written.
@(private)
pptx_groups_enter :: proc(b: ^strings.Builder, d: ^deck.Deck, s: ^deck.Slide, g: ^Pptx_Groups, id: dagda.Object_Id) {
	if len(s.groups) == 0 && g.n == 0 { return }
	inner: [deck.MAX_SLIDE_GROUPS]dagda.Object_Id
	n := 0
	for p := deck.group_of(s, id); p != 0 && n < len(inner); p = deck.group_of(s, p) {
		inner[n] = p
		n += 1
	}
	chain: [deck.MAX_SLIDE_GROUPS]dagda.Object_Id
	for i in 0 ..< n { chain[i] = inner[n - 1 - i] }
	k := 0
	for k < g.n && k < n && g.open[k] == chain[k] { k += 1 }
	for g.n > k {
		strings.write_string(b, `      </p:grpSp>` + "\n")
		g.n -= 1
	}
	for ; k < n; k += 1 {
		group := deck.group_by_id(s, chain[k])
		bounds, _ := deck.group_bounds(d, s, chain[k])
		strings.write_string(b, `      <p:grpSp><p:nvGrpSpPr>`)
		write_cnvpr(b, g.next_id, group.name, false, "Group")
		g.next_id += 1
		strings.write_string(b, `<p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr>`)
		fmt.sbprintf(b, `<a:xfrm><a:off x="%d" y="%d"/><a:ext cx="%d" cy="%d"/><a:chOff x="%d" y="%d"/><a:chExt cx="%d" cy="%d"/></a:xfrm></p:grpSpPr>` + "\n",
			bounds.x, bounds.y, bounds.width, bounds.height, bounds.x, bounds.y, bounds.width, bounds.height)
		g.open[g.n] = chain[k]
		g.n += 1
	}
}

@(private)
pptx_groups_close :: proc(b: ^strings.Builder, g: ^Pptx_Groups) {
	for ; g.n > 0; g.n -= 1 { strings.write_string(b, `      </p:grpSp>` + "\n") }
}

@(private)
write_slide_shapes :: proc(
	p: Pptx_Paint,
	b: ^strings.Builder,
	shapes: []deck.Shape,
	media: []PPTX_Media,
	slide_media: []PPTX_Slide_Media,
	first: int,
) {
	for sh, i in shapes {
		sp_id := 4 + first + i
		switch sh.kind {
		case .Rectangle:
			strings.write_string(b, `      <p:sp><p:nvSpPr>`)
			write_cnvpr(b, sp_id, sh.name, sh.hidden, pptx_shape_name(sh), i + 1)
			write_shape_nv(b, sh.locked)
			strings.write_string(b, `<p:nvPr/></p:nvSpPr><p:spPr>`)
			write_xfrm(b, {x = i64(sh.rect.x), y = i64(sh.rect.y), cx = i64(sh.rect.width), cy = i64(sh.rect.height)})
			if deck.is_preset(sh) {
				write_preset_geometry(b, sh)
			} else if sh.corner_radius > 0 || sh.geometry == .Rounded_Rectangle {
				min_dim := max(i64(1), min(i64(sh.rect.width), i64(sh.rect.height)))
				adj := clamp(int(math.round(f64(sh.corner_radius) * 100000.0 / f64(min_dim))), 0, 50000)
				fmt.sbprintf(b, `<a:prstGeom prst="roundRect"><a:avLst><a:gd name="adj" fmla="val %d"/></a:avLst></a:prstGeom>`, adj)
			} else {
				strings.write_string(b, `<a:prstGeom prst="rect"><a:avLst/></a:prstGeom>`)
			}
			write_shape_fill_and_line(b, p, sh, true)
			strings.write_string(b, `</p:spPr>`)
			write_shape_text(b, p, sh)
			strings.write_string(b, `</p:sp>` + "\n")
		case .Ellipse:
			strings.write_string(b, `      <p:sp><p:nvSpPr>`)
			write_cnvpr(b, sp_id, sh.name, sh.hidden, "Ellipse", i + 1)
			write_shape_nv(b, sh.locked)
			strings.write_string(b, `<p:nvPr/></p:nvSpPr><p:spPr>`)
			write_xfrm(b, {x = i64(sh.rect.x), y = i64(sh.rect.y), cx = i64(sh.rect.width), cy = i64(sh.rect.height)})
			strings.write_string(b, `<a:prstGeom prst="ellipse"><a:avLst/></a:prstGeom>`)
			write_shape_fill_and_line(b, p, sh, true)
			strings.write_string(b, `</p:spPr>`)
			write_shape_text(b, p, sh)
			strings.write_string(b, `</p:sp>` + "\n")
		case .Line:
			sx := sh.line_ends & 1
			sy := (sh.line_ends >> 1) & 1
			ex := (sh.line_ends >> 2) & 1
			ey := (sh.line_ends >> 3) & 1
			box := PPTX_Box{x = i64(sh.rect.x), y = i64(sh.rect.y), cx = i64(sh.rect.width), cy = i64(sh.rect.height)}
			if sx == ex {
				if sx != 0 {
					box.x += box.cx
				}
				box.cx = 0
			}
			if sy == ey {
				if sy != 0 {
					box.y += box.cy
				}
				box.cy = 0
			}
			flip_h := sx > ex
			flip_v := sy > ey
			// A deck exported with its template writes a line as the
			// connector PowerPoint makes of it.
			if p.scheme {
				strings.write_string(b, `      <p:cxnSp><p:nvCxnSpPr>`)
				write_cnvpr(b, sp_id, sh.name, sh.hidden, "Line", i + 1)
				strings.write_string(b, sh.locked ? `<p:cNvCxnSpPr><a:cxnSpLocks noMove="1" noResize="1"/></p:cNvCxnSpPr>` : `<p:cNvCxnSpPr/>`)
				strings.write_string(b, `<p:nvPr/></p:nvCxnSpPr><p:spPr><a:xfrm`)
			} else {
				strings.write_string(b, `      <p:sp><p:nvSpPr>`)
				write_cnvpr(b, sp_id, sh.name, sh.hidden, "Line", i + 1)
				write_shape_nv(b, sh.locked)
				strings.write_string(b, `<p:nvPr/></p:nvSpPr><p:spPr><a:xfrm`)
			}
			if flip_h {
				strings.write_string(b, ` flipH="1"`)
			}
			if flip_v {
				strings.write_string(b, ` flipV="1"`)
			}
			fmt.sbprintf(b, `><a:off x="%d" y="%d"/><a:ext cx="%d" cy="%d"/></a:xfrm><a:prstGeom prst="line"><a:avLst/></a:prstGeom>`, box.x, box.y, box.cx, box.cy)
			if p.scheme {
				// A connector has no fill.
				write_line(b, p, sh)
				strings.write_string(b, `</p:spPr></p:cxnSp>` + "\n")
			} else {
				write_shape_fill_and_line(b, p, sh, false)
				strings.write_string(b, `</p:spPr></p:sp>` + "\n")
			}
		case .Picture:
			midx, found := find_pptx_media(media, sh.image)
			if !found {
				continue
			}
			rid := 0
			for sm in slide_media {
				if sm.media_idx == midx {
					rid = sm.rid
					break
				}
			}
			if rid == 0 {
				continue
			}
			strings.write_string(b, `      <p:pic><p:nvPicPr>`)
			write_picture_cnvpr(b, sp_id, sh, i + 1)
			fmt.sbprintf(b, `<p:cNvPicPr><a:picLocks noChangeAspect="1"%s/></p:cNvPicPr><p:nvPr/></p:nvPicPr>`, lock_attrs(sh.locked))
			// The frame on the slide, showing the part of the whole image
			// that its crop and the slide's edges leave.
			sw, sh_h := deck.slide_dimensions(p.d)
			visible := deck.visible_picture_rect(sh.rect, sw, sh_h)
			full, _ := deck.picture_draw_rects(sh, sw, sh_h)
			fmt.sbprintf(b, `<p:blipFill><a:blip r:embed="rId%d"/>`, rid)
			if visible != full {
				c := picture_src_rect(full, visible)
				fmt.sbprintf(b, `<a:srcRect l="%d" t="%d" r="%d" b="%d"/>`, c[0], c[1], c[2], c[3])
			}
			strings.write_string(b, `<a:stretch><a:fillRect/></a:stretch></p:blipFill><p:spPr>`)
			write_xfrm(b, {x=i64(visible.x), y=i64(visible.y), cx=i64(visible.width), cy=i64(visible.height)})
			strings.write_string(b, `<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic>` + "\n")
		}
	}
}

@(private)
build_slide_rels :: proc(b: ^strings.Builder, slide_num: int, media: []PPTX_Media, slide_media: []PPTX_Slide_Media, links: []string = nil) {
	strings.builder_reset(b)
	strings.write_string(b, `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` + "\n")
	strings.write_string(b, `<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">` + "\n")
	strings.write_string(b, `  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>` + "\n")
	fmt.sbprintf(b, `  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesSlide" Target="../notesSlides/notesSlide%d.xml"/>` + "\n", slide_num)
	for sm in slide_media {
		fmt.sbprintf(b, `  <Relationship Id="rId%d" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="../%s"/>` + "\n", sm.rid, media[sm.media_idx].target)
	}
	write_hyperlink_rels(b, links)
	strings.write_string(b, `</Relationships>` + "\n")
}

@(private)
build_notes_slide_rels :: proc(b: ^strings.Builder, slide_num: int) {
	strings.builder_reset(b)
	strings.write_string(b, `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` + "\n")
	strings.write_string(b, `<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">` + "\n")
	strings.write_string(b, `  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesMaster" Target="../notesMasters/notesMaster1.xml"/>` + "\n")
	fmt.sbprintf(b, `  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="../slides/slide%d.xml"/>` + "\n", slide_num)
	strings.write_string(b, `</Relationships>` + "\n")
}

@(private)
PPTX_THEME_XML :: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="VisiDeck Theme">
  <a:themeElements>
    <a:clrScheme name="VisiDeck">
      <a:dk1><a:srgbClr val="171C29"/></a:dk1>
      <a:lt1><a:srgbClr val="FFFFFF"/></a:lt1>
      <a:dk2><a:srgbClr val="2E3545"/></a:dk2>
      <a:lt2><a:srgbClr val="F4F6FA"/></a:lt2>
      <a:accent1><a:srgbClr val="2F6CE0"/></a:accent1>
      <a:accent2><a:srgbClr val="4B83E8"/></a:accent2>
      <a:accent3><a:srgbClr val="5C9A6F"/></a:accent3>
      <a:accent4><a:srgbClr val="D9822B"/></a:accent4>
      <a:accent5><a:srgbClr val="8A5CD9"/></a:accent5>
      <a:accent6><a:srgbClr val="C94A5A"/></a:accent6>
      <a:hlink><a:srgbClr val="2F6CE0"/></a:hlink>
      <a:folHlink><a:srgbClr val="6B4FC7"/></a:folHlink>
    </a:clrScheme>
    <a:fontScheme name="VisiDeck">
      <a:majorFont>
        <a:latin typeface="Liberation Sans"/>
        <a:ea typeface=""/>
        <a:cs typeface=""/>
      </a:majorFont>
      <a:minorFont>
        <a:latin typeface="Liberation Sans"/>
        <a:ea typeface=""/>
        <a:cs typeface=""/>
      </a:minorFont>
    </a:fontScheme>
    <a:fmtScheme name="VisiDeck">
      <a:fillStyleLst>
        <a:solidFill><a:schemeClr val="phClr"/></a:solidFill>
        <a:solidFill><a:schemeClr val="phClr"/></a:solidFill>
        <a:solidFill><a:schemeClr val="phClr"/></a:solidFill>
      </a:fillStyleLst>
      <a:lnStyleLst>
        <a:ln w="9525"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln>
        <a:ln w="19050"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln>
        <a:ln w="25400"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln>
      </a:lnStyleLst>
      <a:effectStyleLst>
        <a:effectStyle><a:effectLst/></a:effectStyle>
        <a:effectStyle><a:effectLst/></a:effectStyle>
        <a:effectStyle><a:effectLst/></a:effectStyle>
      </a:effectStyleLst>
      <a:bgFillStyleLst>
        <a:solidFill><a:schemeClr val="phClr"/></a:solidFill>
        <a:solidFill><a:schemeClr val="phClr"/></a:solidFill>
        <a:solidFill><a:schemeClr val="phClr"/></a:solidFill>
      </a:bgFillStyleLst>
    </a:fmtScheme>
  </a:themeElements>
</a:theme>
`

// build_content_types lists the package's parts: masters masters (each
// with its theme) and layouts layouts in all.
@(private)
build_content_types :: proc(b: ^strings.Builder, slide_count: int, has_png, has_jpg: bool, masters := 1, layouts := 1) {
	strings.builder_reset(b)
	strings.write_string(b, `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` + "\n")
	strings.write_string(b, `<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">` + "\n")
	strings.write_string(b, `  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>` + "\n")
	strings.write_string(b, `  <Default Extension="xml" ContentType="application/xml"/>` + "\n")
	if has_png {
		strings.write_string(b, `  <Default Extension="png" ContentType="image/png"/>` + "\n")
	}
	if has_jpg {
		strings.write_string(b, `  <Default Extension="jpg" ContentType="image/jpeg"/>` + "\n")
	}
	strings.write_string(b, `  <Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>` + "\n")
	for i in 1 ..= masters {
		fmt.sbprintf(b, `  <Override PartName="/ppt/slideMasters/slideMaster%d.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/>` + "\n", i)
	}
	for i in 1 ..= layouts {
		fmt.sbprintf(b, `  <Override PartName="/ppt/slideLayouts/slideLayout%d.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/>` + "\n", i)
	}
	for i in 1 ..= masters {
		fmt.sbprintf(b, `  <Override PartName="/ppt/theme/theme%d.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>` + "\n", i)
	}
	strings.write_string(b, `  <Override PartName="/ppt/notesMasters/notesMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.notesMaster+xml"/>` + "\n")
	for i in 1 ..= slide_count {
		fmt.sbprintf(b, `  <Override PartName="/ppt/slides/slide%d.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>` + "\n", i)
		fmt.sbprintf(b, `  <Override PartName="/ppt/notesSlides/notesSlide%d.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.notesSlide+xml"/>` + "\n", i)
	}
	strings.write_string(b, `</Types>` + "\n")
}

// PPTX_FIRST_MASTER_ID is the first slide master's ID. Masters and layouts
// share one sequence from it: each master, then its layouts.
@(private)
PPTX_FIRST_MASTER_ID :: 2147483648

// build_presentation_xml lists the masters (rId1 on, IDs master_ids),
// the slides after them and then the notes master.
@(private)
build_presentation_xml :: proc(b: ^strings.Builder, slide_count: int, master_ids: []int = {PPTX_FIRST_MASTER_ID}, size := [2]i32{deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU}) {
	masters := len(master_ids)
	strings.builder_reset(b)
	strings.write_string(b, `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` + "\n")
	strings.write_string(b, `<p:presentation xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">` + "\n")
	strings.write_string(b, `  <p:sldMasterIdLst>`)
	for id, i in master_ids {
		fmt.sbprintf(b, `<p:sldMasterId id="%d" r:id="rId%d"/>`, id, 1 + i)
	}
	strings.write_string(b, `</p:sldMasterIdLst>` + "\n")
	fmt.sbprintf(b, `  <p:notesMasterIdLst><p:notesMasterId r:id="rId%d"/></p:notesMasterIdLst>` + "\n", slide_count + masters + 1)
	strings.write_string(b, `  <p:sldIdLst>` + "\n")
	for i in 0 ..< slide_count {
		fmt.sbprintf(b, `    <p:sldId id="%d" r:id="rId%d"/>` + "\n", 256 + i, masters + 1 + i)
	}
	strings.write_string(b, `  </p:sldIdLst>` + "\n")
	// The deck's slide size (#23): 16:9 and 4:3 by their names, any other
	// size as it is.
	switch size {
	case {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU}:
		fmt.sbprintf(b, `  <p:sldSz cx="%d" cy="%d" type="screen16x9"/>` + "\n", PPTX_SLIDE_CX, PPTX_SLIDE_CY)
	case {deck.SLIDE_4_3_WIDTH_EMU, deck.SLIDE_4_3_HEIGHT_EMU}:
		fmt.sbprintf(b, `  <p:sldSz cx="%d" cy="%d" type="screen4x3"/>` + "\n", size.x, size.y)
	case:
		fmt.sbprintf(b, `  <p:sldSz cx="%d" cy="%d"/>` + "\n", size.x, size.y)
	}
	fmt.sbprintf(b, `  <p:notesSz cx="%d" cy="%d"/>` + "\n", PPTX_NOTES_CX, PPTX_NOTES_CY)
	strings.write_string(b, `</p:presentation>` + "\n")
}

@(private)
build_presentation_rels :: proc(b: ^strings.Builder, slide_count: int, masters := 1) {
	strings.builder_reset(b)
	strings.write_string(b, `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` + "\n")
	strings.write_string(b, `<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">` + "\n")
	for i in 1 ..= masters {
		fmt.sbprintf(b, `  <Relationship Id="rId%d" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="slideMasters/slideMaster%d.xml"/>` + "\n", i, i)
	}
	for i in 1 ..= slide_count {
		fmt.sbprintf(b, `  <Relationship Id="rId%d" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide%d.xml"/>` + "\n", masters + i, i)
	}
	fmt.sbprintf(b, `  <Relationship Id="rId%d" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesMaster" Target="notesMasters/notesMaster1.xml"/>` + "\n", slide_count + masters + 1)
	strings.write_string(b, `</Relationships>` + "\n")
}

@(private)
build_slide_master_xml :: proc(b: ^strings.Builder, placement: PPTX_Slide_Placement, d: ^deck.Deck, today: deck.Calendar_Date) {
	header_footer := deck.deck_uses_header_footer(d)
	strings.builder_reset(b)
	strings.write_string(b, `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` + "\n")
	strings.write_string(b, `<p:sldMaster xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">` + "\n")
	strings.write_string(b, `  <p:cSld>` + "\n")
	strings.write_string(b, `    <p:bg><p:bgPr><a:solidFill><a:schemeClr val="bg1"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>` + "\n")
	strings.write_string(b, `    <p:spTree>` + "\n")
	strings.write_string(b, `      <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>` + "\n")
	strings.write_string(b, `      <p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>` + "\n")
	strings.write_string(b, `      <p:sp><p:nvSpPr><p:cNvPr id="2" name="Title Placeholder 1"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr><p:spPr>`)
	write_xfrm(b, placement.title)
	strings.write_string(b, `</p:spPr><p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:endParaRPr lang="en-US"/></a:p></p:txBody></p:sp>` + "\n")
	strings.write_string(b, `      <p:sp><p:nvSpPr><p:cNvPr id="3" name="Body Placeholder 2"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr><p:spPr>`)
	write_xfrm(b, placement.body)
	strings.write_string(b, `</p:spPr><p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:endParaRPr lang="en-US"/></a:p></p:txBody></p:sp>` + "\n")
	if header_footer { write_master_header_footer(b, d, today) }
	strings.write_string(b, `    </p:spTree>` + "\n")
	strings.write_string(b, `  </p:cSld>` + "\n")
	strings.write_string(b, `  <p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>` + "\n")
	strings.write_string(b, `  <p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst>` + "\n")
	if header_footer { write_master_hf(b, d) }
	strings.write_string(b, `  <p:txStyles>` + "\n")
	strings.write_string(b, `    <p:titleStyle><a:lvl1pPr algn="l"><a:defRPr sz="3600"><a:solidFill><a:schemeClr val="tx1"/></a:solidFill><a:latin typeface="+mj-lt"/></a:defRPr></a:lvl1pPr></p:titleStyle>` + "\n")
	strings.write_string(b, `    <p:bodyStyle>` + "\n")
	for lvl in 0 ..< 9 {
		mar_l := PPTX_BULLET_BASE_MARL + i64(lvl) * PPTX_BULLET_STEP_MARL
		fmt.sbprintf(
			b,
			`      <a:lvl%dpPr marL="%d" indent="%d" algn="l"><a:buChar char="•"/><a:defRPr sz="2200"><a:solidFill><a:schemeClr val="tx1"/></a:solidFill><a:latin typeface="+mn-lt"/></a:defRPr></a:lvl%dpPr>` + "\n",
			lvl + 1, mar_l, PPTX_BULLET_INDENT, lvl + 1,
		)
	}
	strings.write_string(b, `    </p:bodyStyle>` + "\n")
	strings.write_string(b, `  </p:txStyles>` + "\n")
	strings.write_string(b, `</p:sldMaster>` + "\n")
}

@(private)
build_slide_layout_xml :: proc(b: ^strings.Builder, placement: PPTX_Slide_Placement) {
	strings.builder_reset(b)
	strings.write_string(b, `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` + "\n")
	strings.write_string(b, `<p:sldLayout xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" type="obj" preserve="1">` + "\n")
	strings.write_string(b, `  <p:cSld name="Title and Content">` + "\n")
	strings.write_string(b, `    <p:spTree>` + "\n")
	strings.write_string(b, `      <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>` + "\n")
	strings.write_string(b, `      <p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>` + "\n")
	strings.write_string(b, `      <p:sp><p:nvSpPr><p:cNvPr id="2" name="Title 1"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr><p:spPr>`)
	write_xfrm(b, placement.title)
	strings.write_string(b, `</p:spPr><p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:endParaRPr lang="en-US"/></a:p></p:txBody></p:sp>` + "\n")
	strings.write_string(b, `      <p:sp><p:nvSpPr><p:cNvPr id="3" name="Content Placeholder 2"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr><p:spPr>`)
	write_xfrm(b, placement.body)
	strings.write_string(b, `</p:spPr><p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:endParaRPr lang="en-US"/></a:p></p:txBody></p:sp>` + "\n")
	strings.write_string(b, `    </p:spTree>` + "\n")
	strings.write_string(b, `  </p:cSld>` + "\n")
	strings.write_string(b, `  <p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>` + "\n")
	strings.write_string(b, `</p:sldLayout>` + "\n")
}

@(private)
write_latin :: proc(b:^strings.Builder,name:string) {
	if name=="" { return }
	strings.write_string(b,`<a:latin typeface="`)
	xml_write_escaped(b,name)
	strings.write_string(b,`"/>`)
}

// pptx_autonum_type is the DrawingML buAutoNum scheme of a numbering.
pptx_autonum_type :: proc(kind: deck.Bullet_Kind) -> string {
	#partial switch kind {
	case .Alpha_Lower: return "alphaLcPeriod"
	case .Alpha_Upper: return "alphaUcPeriod"
	case .Roman_Lower: return "romanLcPeriod"
	case .Roman_Upper: return "romanUcPeriod"
	}
	return "arabicPeriod"
}

// pptx_anchor_body_pr writes a bodyPr with attrs and the anchor an object
// sets itself; an inherited one is left to the layout.
@(private)
pptx_anchor_body_pr :: proc(b: ^strings.Builder, valign: deck.Text_V_Align, attrs := "") {
	anchors := [deck.Text_V_Align]string{.Inherit = "", .Top = "t", .Middle = "ctr", .Bottom = "b"}
	fmt.sbprintf(b, `<a:bodyPr%s`, attrs)
	if anchors[valign] != "" { fmt.sbprintf(b, ` anchor="%s"`, anchors[valign]) }
	strings.write_string(b, `/>`)
}

// write_field_paragraphs writes a field's text with its look (size, colour
// and font) as the list style its runs inherit. With exact, each run is
// written with everything it sets, including what it turns off, and font
// names the list style's font in place of the deck's default.
write_field_paragraphs :: proc(b: ^strings.Builder, field: ^deck.Field, size: int, color: dagda.Color, fonts:^deck.Font_Table, bullets := false, exact := false, font := "") {
	// Each DrawingML list level inherits independently from the slide master.
	// Body bullets can use all nine. Other text only uses the first level.
	strings.write_string(b, "<a:lstStyle>")
	for level in 1 ..= (bullets ? 9 : 1) {
		fmt.sbprintf(b, `<a:lvl%dpPr><a:defRPr sz="%d"><a:solidFill>`, level, size)
		write_srgb_clr(b, color)
		strings.write_string(b, "</a:solidFill>")
		write_latin(b, exact && font != "" ? font : deck.font_name(fonts, fonts.default_family))
		fmt.sbprintf(b, "</a:defRPr></a:lvl%dpPr>", level)
	}
	strings.write_string(b, "</a:lstStyle>")
	text := string(field.text)
	start, paragraph := 0, 0
	for {
		end := start
		for end<len(text) && text[end]!='\n' && text[end]!='\r' { end+=1 }
		align := deck.is_shape_text(field) ? deck.shape_paragraph_align(field.format,paragraph) : deck.alignment_at(field.format,paragraph)
		aligns := [dagda.Label_H_Align]string{.Left="l",.Center="ctr",.Right="r"}
		fmt.sbprintf(b,`<a:p><a:pPr algn="%s"`,aligns[align])
		at := start
		level,prefix,_,bullet := deck.paragraph_list_item(field.format,paragraph,text[start:end])
		if bullets && bullet {
			level = min(level,8)
			fmt.sbprintf(b,` lvl="%d" marL="%d" indent="%d">`,level,PPTX_BULLET_BASE_MARL+i64(level)*PPTX_BULLET_STEP_MARL,PPTX_BULLET_INDENT)
			// A numbered item's number is PowerPoint's to count.
			ps := deck.paragraph_style_at(field.format,paragraph)
			if deck.is_numbered(ps) { fmt.sbprintf(b,`<a:buAutoNum type="%s"/></a:pPr>`,pptx_autonum_type(ps.bullet_kind)) }
			else { strings.write_string(b,`<a:buChar char="•"/></a:pPr>`) }
			at+=prefix
		} else if bullets {
			strings.write_string(b,` marL="0" indent="0"><a:buNone/></a:pPr>`)
		} else { strings.write_string(b,"/>") }
		if at==end { fmt.sbprintf(b,`<a:endParaRPr lang="en-US" sz="%d"/>`,size) }
		for at<end {
			style,next := deck.character_segment(field.format,at,end)
			if exact {
				strings.write_string(b,`<a:r>`)
				write_character(b,"a:rPr",style,fonts,lang = true)
				strings.write_string(b,"<a:t>")
				xml_write_escaped(b,text[at:next])
				strings.write_string(b,"</a:t></a:r>")
				at=next
				continue
			}
			bits := style.bits
			strings.write_string(b,`<a:r><a:rPr lang="en-US"`)
			if style.size!=0 { fmt.sbprintf(b,` sz="%d"`,style.size) }
			if bits&deck.BOLD!=0 { strings.write_string(b,` b="1"`) }
			if bits&deck.ITALIC!=0 { strings.write_string(b,` i="1"`) }
			if bits&deck.UNDERLINE!=0 { strings.write_string(b,` u="sng"`) }
			if bits&deck.STRIKETHROUGH!=0 { strings.write_string(b,` strike="sngStrike"`) }
			strings.write_string(b,">")
			if style.ink!=0 {
				strings.write_string(b,"<a:solidFill>")
				write_srgb_clr(b,deck.ink_color(style.ink,color))
				strings.write_string(b,"</a:solidFill>")
			}
			if style.highlight!=0 {
				strings.write_string(b,"<a:highlight>")
				write_srgb_clr(b,deck.ink_color(style.highlight,{}))
				strings.write_string(b,"</a:highlight>")
			}
			write_latin(b,deck.font_name(fonts,style.family))
			write_run_link(b,style.link)
			strings.write_string(b,"</a:rPr><a:t>")
			xml_write_escaped(b,text[at:next])
			strings.write_string(b,"</a:t></a:r>")
			at=next
		}
		strings.write_string(b,"</a:p>")
		if end==len(text) { break }
		start=end+1
		if text[end]=='\r' && start<len(text) && text[start]=='\n' { start+=1 }
		paragraph+=1
	}
}

@(private)
build_notes_slide_xml :: proc(b: ^strings.Builder, notes: ^deck.Field, fonts:^deck.Font_Table) {
	strings.builder_reset(b)
	strings.write_string(b, `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` + "\n")
	strings.write_string(b, `<p:notes xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">` + "\n")
	strings.write_string(b, `  <p:cSld>` + "\n")
	strings.write_string(b, `    <p:spTree>` + "\n")
	strings.write_string(b, `      <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>` + "\n")
	strings.write_string(b, `      <p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>` + "\n")
	strings.write_string(b, `      <p:sp><p:nvSpPr><p:cNvPr id="2" name="Slide Image Placeholder 1"/><p:cNvSpPr><a:spLocks noGrp="1" noRot="1" noChangeAspect="1"/></p:cNvSpPr><p:nvPr><p:ph type="sldImg"/></p:nvPr></p:nvSpPr><p:spPr/></p:sp>` + "\n")
	strings.write_string(b, `      <p:sp><p:nvSpPr><p:cNvPr id="3" name="Notes Placeholder 2"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr><p:spPr/><p:txBody><a:bodyPr/>`)
	write_field_paragraphs(b,notes,1200,{0,0,0,255},fonts)
	strings.write_string(b, `</p:txBody></p:sp>` + "\n")
	strings.write_string(b, `    </p:spTree>` + "\n")
	strings.write_string(b, `  </p:cSld>` + "\n")
	strings.write_string(b, `  <p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>` + "\n")
	strings.write_string(b, `</p:notes>` + "\n")
}

// The slide's background as it resolves through its layout and master
// (which are not exported): a solid colour, or a picture that fills the
// slide (cropped) or fits inside it (inset), on the colour it lies on.
@(private)
write_slide_background :: proc(d: ^deck.Deck, b: ^strings.Builder, slide: ^deck.Slide, media: []PPTX_Media, slide_media: []PPTX_Slide_Media) {
	bg := deck.resolve_background(d, slide)
	rid := 0
	_, rect, placed := deck.resolved_background_picture(d, slide)
	if bg.kind == .Picture && placed {
		if midx, found := find_pptx_media(media, bg.image); found {
			for sm in slide_media { if sm.media_idx == midx { rid = sm.rid } }
		}
	}
	if rid == 0 {
		strings.write_string(b, `  <p:cSld><p:bg><p:bgPr><a:solidFill>`)
		write_srgb_clr(b, bg.color)
		strings.write_string(b, `</a:solidFill><a:effectLst/></p:bgPr></p:bg>` + "\n")
		return
	}
	fmt.sbprintf(b, `  <p:cSld><p:bg><p:bgPr><a:blipFill dpi="0" rotWithShape="1"><a:blip r:embed="rId%d"/>`, rid)
	sw, sh := deck.slide_dimensions(d)
	if bg.fit == .Fill {
		c := picture_src_rect(rect, deck.visible_picture_rect(rect, sw, sh))
		fmt.sbprintf(b, `<a:srcRect l="%d" t="%d" r="%d" b="%d"/><a:stretch><a:fillRect/></a:stretch>`, c[0], c[1], c[2], c[3])
	} else {
		part :: proc(n, whole: i32) -> i64 { return (i64(n) * 100000 + i64(whole) / 2) / i64(whole) }
		fmt.sbprintf(b, `<a:srcRect/><a:stretch><a:fillRect l="%d" t="%d" r="%d" b="%d"/></a:stretch>`,
			part(rect.x, sw), part(rect.y, sh), part(sw - rect.x - rect.width, sw), part(sh - rect.y - rect.height, sh))
	}
	strings.write_string(b, `</a:blipFill><a:effectLst/></p:bgPr></p:bg>` + "\n")
}

@(private)
build_slide_xml :: proc(
	d: ^deck.Deck,
	colors: deck.Palette,
	fonts:^deck.Font_Table,
	b: ^strings.Builder,
	placement: PPTX_Slide_Placement,
	slide: ^deck.Slide,
	shapes: []deck.Shape,
	media: []PPTX_Media,
	slide_media: []PPTX_Slide_Media,
	today: deck.Calendar_Date,
) {
	strings.builder_reset(b)
	strings.write_string(b, `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` + "\n")
	strings.write_string(b, `<p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"`)
	// A hidden slide stays in the file, marked so a show skips it.
	if slide != nil && slide.hidden { strings.write_string(b, ` show="0"`) }
	// Hide Background Graphics.
	if slide != nil && !slide.show_master_shapes { strings.write_string(b, ` showMasterSp="0"`) }
	strings.write_string(b, ">\n")
	write_slide_background(d, b, slide, media, slide_media)
	strings.write_string(b, `    <p:spTree>` + "\n")
	strings.write_string(b, `      <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>` + "\n")
	strings.write_string(b, `      <p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>` + "\n")
	// The date, footer and slide number sit beneath the slide's own content.
	if slide != nil { write_slide_header_footer(b, d, slide, 4 + len(shapes) + deck.layer_count(slide), today) }
	groups := Pptx_Groups{next_id = 4 + len(shapes) + deck.layer_count(slide) + 3}
	for at in 0..<deck.layer_count(slide) {
		id := deck.layer_id(slide, at)
		if !deck.layer_visible(slide, id) { continue }
		pptx_groups_enter(b, d, slide, &groups, id)
		switch id {
		case deck.title_field(slide).info.id:
			strings.write_string(b, `      <p:sp><p:nvSpPr>`)
			write_cnvpr(b, 2, deck.title_ph(slide).name, deck.title_ph(slide).hidden, "Title 1")
			fmt.sbprintf(b, `<p:cNvSpPr><a:spLocks noGrp="1"%s/></p:cNvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr><p:spPr>`, lock_attrs(deck.title_ph(slide).locked))
			write_xfrm(b, placement.title)
			strings.write_string(b, `</p:spPr><p:txBody>`)
			pptx_anchor_body_pr(b, deck.title_ph(slide).body_props.valign)
			write_field_paragraphs(b, deck.title_field(slide), 3600, colors.title,fonts)
			strings.write_string(b, `</p:txBody></p:sp>` + "\n")
		case deck.body_field(slide).info.id:
			strings.write_string(b, `      <p:sp><p:nvSpPr>`)
			write_cnvpr(b, 3, deck.body_ph(slide).name, deck.body_ph(slide).hidden, "Content Placeholder 2")
			fmt.sbprintf(b, `<p:cNvSpPr><a:spLocks noGrp="1"%s/></p:cNvSpPr><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr><p:spPr>`, lock_attrs(deck.body_ph(slide).locked))
			write_xfrm(b, placement.body)
			strings.write_string(b, `</p:spPr><p:txBody>`)
			pptx_anchor_body_pr(b, deck.body_ph(slide).body_props.valign)
			write_field_paragraphs(b, deck.body_field(slide), 2200, colors.body,fonts,true)
			strings.write_string(b, `</p:txBody></p:sp>` + "\n")
		case:
			if t, is_text := deck.free_text(d, slide, id); is_text && t.placeholder != nil {
				ph := t.placeholder
				type_names := [deck.Placeholder_Type]string{.Title = "title", .Body = "body", .Subtitle = "subTitle", .Object = "obj", .Picture = "pic", .Date = "dt", .Footer = "ftr", .Slide_Number = "sldNum"}
				shape_names := [deck.Placeholder_Type]string{.Title = "Title", .Body = "Text Placeholder", .Subtitle = "Subtitle", .Object = "Content Placeholder", .Picture = "Picture Placeholder", .Date = "Date Placeholder", .Footer = "Footer Placeholder", .Slide_Number = "Slide Number Placeholder"}
				strings.write_string(b, `      <p:sp><p:nvSpPr>`)
				write_cnvpr(b, 4+len(shapes)+at, ph.name, ph.hidden, shape_names[ph.kind], 4+len(shapes)+at-1)
				fmt.sbprintf(b, `<p:cNvSpPr><a:spLocks noGrp="1"%s/></p:cNvSpPr><p:nvPr><p:ph type="%s" idx="%d"/></p:nvPr></p:nvSpPr><p:spPr>`,
					lock_attrs(ph.locked), type_names[ph.kind], ph.index)
				r := t.field.rect
				write_xfrm(b, {i64(r.x), i64(r.y), i64(r.width), i64(r.height)})
				strings.write_string(b, `</p:spPr><p:txBody>`)
				pptx_anchor_body_pr(b, ph.body_props.valign)
				write_field_paragraphs(b, t.field, int(t.default_size), colors.body, fonts, ph.kind != .Title)
				strings.write_string(b, `</p:txBody></p:sp>` + "\n")
			} else if box := deck.text_box(slide, id); box != nil {
				strings.write_string(b, `<p:sp><p:nvSpPr>`)
				write_cnvpr(b, 4+len(shapes)+at, box.name, box.hidden, "Text Box")
				if box.locked {
					strings.write_string(b, `<p:cNvSpPr txBox="1"><a:spLocks noMove="1" noResize="1"/></p:cNvSpPr><p:nvPr/></p:nvSpPr><p:spPr>`)
				} else {
					strings.write_string(b, `<p:cNvSpPr txBox="1"/><p:nvPr/></p:nvSpPr><p:spPr>`)
				}
				r := box.field.rect
				write_xfrm(b, {i64(r.x), i64(r.y), i64(r.width), i64(r.height)})
				strings.write_string(b,`<a:noFill/></p:spPr><p:txBody>`)
				pptx_anchor_body_pr(b, box.body_props.valign, ` lIns="0" tIns="0" rIns="0" bIns="0"`)
				write_field_paragraphs(b, &box.field, int(box.default_size != 0 ? box.default_size : 2200), colors.body,fonts)
				strings.write_string(b,`</p:txBody></p:sp>`)
			} else {
				for sh, i in shapes {
					if sh.id == id { write_slide_shapes(slide_paint(d, slide), b, shapes[i: i+1], media, slide_media, i); break }
				}
			}
		}
	}
	pptx_groups_close(b, &groups)
	strings.write_string(b, `    </p:spTree>` + "\n")
	strings.write_string(b, `  </p:cSld>` + "\n")
	strings.write_string(b, `  <p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>` + "\n")
	strings.write_string(b, `</p:sld>` + "\n")
}

// export_pptx_bytes builds a complete, deterministic 16:9 PowerPoint (.pptx)
// package in memory for every slide of d in presentation order. The returned
// bytes are owned by the caller (free with delete).
//
// today is the date a date that updates by itself shows; left out, it is
// today on this computer's clock.
// TODO(#90): comment threads (deck/comments.odin) are not exported. The
// format's standard comment parts are ppt/commentAuthors.xml with
// ppt/comments/commentN.xml per slide (replies by the threadingInfo
// extension, no resolved state), or the newer threaded parts
// (ppt/authors.xml, ppt/comments/modernComment_*.xml) that carry replies,
// resolved state and object/text anchors. Pick one, then write it from both
// export paths (here and export_pptx_template) and read it in import_pptx
// and the template importer, mapping each author to a stable ID.
export_pptx_bytes :: proc(d: ^deck.Deck, allocator := context.allocator, today := deck.Calendar_Date{}) -> (data: []u8, err: Error) {
	if d == nil || deck.slide_count(d) == 0 {
		return nil, .Empty_Deck
	}
	order, count := deck.slide_order(d)
	today := deck.deck_uses_header_footer(d) ? today_or_local(today) : today
	// A deck with a template of its own writes its masters and layouts
	// (pptx_master.odin); one on the built-in template is written as it
	// always has been.
	if !pptx_template_is_builtin(d) { return export_pptx_template(d, allocator, today) }

	z: Zip_Writer
	zip_init(&z, allocator)
	defer zip_destroy(&z)

	xml := strings.builder_make(0, 2048, allocator)
	defer strings.builder_destroy(&xml)

	default_placement := pptx_slide_placement(d, 0)

	has_png, has_jpg := false, false
	media := make([dynamic]PPTX_Media, 0, 8, allocator)
	defer {
		for m in media {
			delete(m.target, allocator)
			delete(m.zip_path, allocator)
		}
		delete(media)
	}
	for slide_id in order[:count] {
		if slide := deck.slide_by_id(d, slide_id); slide != nil {
			// A picture background is the slide's first picture.
			backdrop: [1]deck.Shape
			pictures := 0
			if bg := deck.resolve_background(d, slide); bg.kind == .Picture {
				if _, _, placed := deck.resolved_background_picture(d, slide); placed {
					backdrop[0] = {kind = .Picture, image = bg.image}
					pictures = 1
				}
			}
			for i in 0 ..< pictures + len(slide.shapes) {
				sh := i < pictures ? backdrop[0] : slide.shapes[i - pictures]
				if sh.kind != .Picture {
					continue
				}
				if _, seen := find_pptx_media(media[:], sh.image); seen {
					continue
				}
				pic := deck.picture_by_hash(d, sh.image)
				if pic == nil || len(pic.bytes) == 0 {
					continue
				}
				if !deck.verify_picture(pic) { return nil, .Invalid_Picture }
				is_png := pic.bytes[0] == 0x89
				ext := is_png ? "png" : "jpg"
				if is_png {
					has_png = true
				} else {
					has_jpg = true
				}
				num := len(media) + 1
				append(&media, PPTX_Media{
					hash     = sh.image,
					target   = fmt.aprintf("media/image%d.%s", num, ext, allocator = allocator),
					zip_path = fmt.aprintf("ppt/media/image%d.%s", num, ext, allocator = allocator),
					bytes    = pic.bytes,
					is_png   = is_png,
				})
			}
		}
	}

	build_content_types(&xml, count, has_png, has_jpg)
	zip_add_string(&z, "[Content_Types].xml", strings.to_string(xml))

	zip_add_string(&z, "_rels/.rels", PPTX_ROOT_RELS)

	build_presentation_xml(&xml, count)
	zip_add_string(&z, "ppt/presentation.xml", strings.to_string(xml))

	build_presentation_rels(&xml, count)
	zip_add_string(&z, "ppt/_rels/presentation.xml.rels", strings.to_string(xml))

	zip_add_string(&z, "ppt/theme/theme1.xml", PPTX_THEME_XML)

	build_slide_master_xml(&xml, default_placement, d, today)
	zip_add_string(&z, "ppt/slideMasters/slideMaster1.xml", strings.to_string(xml))
	zip_add_string(&z, "ppt/slideMasters/_rels/slideMaster1.xml.rels", PPTX_SLIDE_MASTER_RELS)

	build_slide_layout_xml(&xml, default_placement)
	zip_add_string(&z, "ppt/slideLayouts/slideLayout1.xml", strings.to_string(xml))
	zip_add_string(&z, "ppt/slideLayouts/_rels/slideLayout1.xml.rels", PPTX_SLIDE_LAYOUT_RELS)

	zip_add_string(&z, "ppt/notesMasters/notesMaster1.xml", PPTX_NOTES_MASTER_XML)
	zip_add_string(&z, "ppt/notesMasters/_rels/notesMaster1.xml.rels", PPTX_NOTES_MASTER_RELS)

	for m in media {
		zip_add_stored(&z, m.zip_path, m.bytes)
	}

	slide_media := make([dynamic]PPTX_Slide_Media, 0, 8, allocator)
	defer delete(slide_media)
	links := make([dynamic]string, 0, 8, allocator)
	defer delete(links)

	path_buf: [64]u8
	for slide_id, i in order[:count] {
		slide_num := i + 1
		placement := pptx_slide_placement(d, slide_id)
		slide := deck.slide_by_id(d, slide_id)
		shapes := slide != nil ? slide.shapes[:] : nil

		clear(&slide_media)
		next_rid := 3
		backdrop: [1]deck.Shape
		pictures := 0
		if slide != nil {
			if bg := deck.resolve_background(d, slide); bg.kind == .Picture {
				if _, _, placed := deck.resolved_background_picture(d, slide); placed {
					backdrop[0] = {kind = .Picture, image = bg.image}
					pictures = 1
				}
			}
		}
		for i in 0 ..< pictures + len(shapes) {
			sh := i < pictures ? backdrop[0] : shapes[i - pictures]
			if sh.kind != .Picture {
				continue
			}
			midx, found := find_pptx_media(media[:], sh.image)
			if !found {
				continue
			}
			already := false
			for sm in slide_media {
				if sm.media_idx == midx {
					already = true
					break
				}
			}
			if !already {
				append(&slide_media, PPTX_Slide_Media{media_idx = midx, rid = next_rid})
				next_rid += 1
			}
		}

		pptx_links_out_begin(&links)
		build_slide_xml(d, deck.palette(d.theme),&d.fonts, &xml, placement, slide, shapes, media[:], slide_media[:], today)
		pptx_links_out_end()
		slide_path := fmt.bprintf(path_buf[:], "ppt/slides/slide%d.xml", slide_num)
		zip_add_string(&z, slide_path, strings.to_string(xml))

		build_slide_rels(&xml, slide_num, media[:], slide_media[:], links[:])
		rels_path := fmt.bprintf(path_buf[:], "ppt/slides/_rels/slide%d.xml.rels", slide_num)
		zip_add_string(&z, rels_path, strings.to_string(xml))

		build_notes_slide_xml(&xml, &slide.notes,&d.fonts)
		notes_path := fmt.bprintf(path_buf[:], "ppt/notesSlides/notesSlide%d.xml", slide_num)
		zip_add_string(&z, notes_path, strings.to_string(xml))

		build_notes_slide_rels(&xml, slide_num)
		notes_rels_path := fmt.bprintf(path_buf[:], "ppt/notesSlides/_rels/notesSlide%d.xml.rels", slide_num)
		zip_add_string(&z, notes_rels_path, strings.to_string(xml))
	}

	return zip_finish(&z), .None
}

// export_pptx_file writes the exported PowerPoint (.pptx) atomically using the
// shared atomic writer so an interrupted export never leaves a partial file.
export_pptx_file :: proc(d: ^deck.Deck, path: string) -> Error {
	if path == "" {
		return .Write_Failed
	}
	// Refuse directories, FIFOs, devices, etc. before building PPTX bytes.
	exists, perm, inspect_err := aw.inspect(path)
	if inspect_err != .None {
		return .Write_Failed
	}

	data, err := export_pptx_bytes(d)
	if err != .None {
		return err
	}
	defer delete(data)

	if aw.write_bytes(path, data, exists, perm) != .None {
		return .Write_Failed
	}
	return .None
}
