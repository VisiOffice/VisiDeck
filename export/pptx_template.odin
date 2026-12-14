package export

import "core:encoding/xml"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import "dagda:dagda"
import deck "../deck"

// Importing a PowerPoint file's template: its themes, slide masters and
// layouts, and slides that inherit from them.
//
// Each master brings its theme's colours and fonts, colour map,
// background, title, body and other text styles (levels 1 to 9), its
// placeholders and its decorative art; each layout its name, kind,
// placeholders, art, background, colour map override and "show master
// shapes". A slide takes the layout its relationship names, and each of
// its placeholders is matched to the layout's by idx, then by type: one
// without geometry of its own takes the layout's, then the master's.
//
// What the model cannot hold becomes the closest thing it can (a
// gradient's average colour, a pattern's foreground) and is listed in the
// import report. Limits (MAX_MASTERS, MAX_MASTER_LAYOUTS, MAX_ART_OBJECTS,
// MAX_PLACEHOLDERS, MAX_FAMILIES, MAX_SLIDE_OBJECTS) keep the first ones
// and note the rest.

// One placeholder of a master or layout as PowerPoint keys it, with the
// deck key it was given and where it sits once inheritance is resolved.
@(private = "file")
Pptx_Ph :: struct {
	type:     string,
	idx:      u32,
	has_idx:  bool,
	kind:     deck.Placeholder_Type,
	index:    u32,
	rect:     deck.Box_Rect, // resolved
	levels:   deck.Text_Style_List,
}

@(private = "file")
Tpl_Master :: struct {
	part:   string,
	theme:  Pptx_Theme,
	cc:     Pptx_Colors,
	phs:    [dynamic]Pptx_Ph,
	styles: [3]deck.Text_Style_List, // title, body, other
	at:     int,                     // index in d.masters
}

@(private = "file")
Tpl_Layout :: struct {
	part:   string,
	id:     deck.Layout_Id,
	master: int, // index in Tpl.masters
	phs:    [dynamic]Pptx_Ph,
	cc:     Pptx_Colors,
	kind:   deck.Layout_Kind,
}

@(private = "file")
Tpl :: struct {
	pkg:      ^Pptx_Package,
	d:        ^deck.Deck,
	report:   ^Import_Report,
	used:     map[u64]bool,
	cursor:   u64,
	sx, sy:   f64,
	masters:  [dynamic]Tpl_Master,
	layouts:  [dynamic]Tpl_Layout,
	defaults: deck.Text_Style_List, // presentation defaultTextStyle
}

// Child coordinates to slide EMU: x' = ox + x * sx.
@(private = "file")
Xform :: struct { ox, oy, sx, sy: f64 }

// --- Deciding which path a file takes ---

// pptx_is_plain reports whether a package's template carries nothing of
// its own: no master at all, or the single fixed master and layout that
// VisiDeck's own exporter writes under its "VisiDeck Theme", with no art.
// Such files import exactly as they always have, keeping the deck's
// built-in masters and layouts.
pptx_is_plain :: proc(pkg: ^Pptx_Package, pres: ^xml.Document, rels: ^xml.Document) -> bool {
	masters := 0
	for el in pres.elements { if xml_name(el.ident) == "sldMasterId" { masters += 1 } }
	if masters == 0 { return true }
	if masters > 1 { return false }
	master := related_part(rels, "ppt/presentation.xml", "", "/slideMaster")
	if master == "" { return true }
	doc := pptx_xml(pkg, master)
	if doc == nil { return true }
	defer xml.destroy(doc)
	if has_art(doc) { return false }
	mrels := part_relations(pkg, master)
	if mrels == nil { return false }
	defer xml.destroy(mrels)
	layouts := 0
	theme_name := ""
	for el, i in mrels.elements {
		if xml_name(el.ident) != "Relationship" { continue }
		kind := xml_attr(mrels, xml.Element_ID(i), "Type")
		if strings.has_suffix(kind, "/slideLayout") { layouts += 1 }
	}
	if layouts > 1 { return false }
	if theme := related_part(mrels, master, "", "/theme"); theme != "" {
		if tdoc := pptx_xml(pkg, theme); tdoc != nil {
			defer xml.destroy(tdoc)
			if len(tdoc.elements) > 0 { theme_name = strings.clone(xml_attr(tdoc, 0, "name"), context.temp_allocator) }
		}
	}
	if theme_name != "VisiDeck Theme" { return false }
	if layout := related_part(mrels, master, "", "/slideLayout"); layout != "" {
		if ldoc := pptx_xml(pkg, layout); ldoc != nil {
			defer xml.destroy(ldoc)
			if has_art(ldoc) { return false }
		}
	}
	return true

	// has_art reports whether a master or layout's shape tree holds
	// anything but placeholders.
	has_art :: proc(doc: ^xml.Document) -> bool {
		for el, i in doc.elements {
			if xml_name(el.ident) != "spTree" { continue }
			for v in el.value {
				id, ok := v.(xml.Element_ID)
				if !ok { continue }
				name := xml_name(doc.elements[id].ident)
				if name == "nvGrpSpPr" || name == "grpSpPr" || name == "extLst" { continue }
				if name != "sp" { return true }
				nv, has_nv := xml_child(doc, id, "nvSpPr")
				if !has_nv { return true }
				pr, has_pr := xml_child(doc, nv, "nvPr")
				if !has_pr { return true }
				if _, is_ph := xml_child(doc, pr, "ph"); !is_ph { return true }
			}
			_ = i
			break
		}
		return false
	}
}

// --- Small helpers ---

@(private = "file")
tpl_id :: proc(t: ^Tpl) -> u64 {
	return deck.next_master_id(&t.cursor, &t.used)
}

// short_name is text cut to a whole character within MAX_NAME_BYTES with
// control characters left out.
@(private = "file")
short_name :: proc(text: string) -> deck.Name_Text {
	b := strings.builder_make(context.temp_allocator)
	for c in text {
		if c < 0x20 || c == 0x7F || c == 0xFFFE || c == 0xFFFF || c == utf8.RUNE_ERROR { continue }
		bytes, n := utf8.encode_rune(c)
		if strings.builder_len(b) + n > deck.MAX_NAME_BYTES { break }
		strings.write_bytes(&b, bytes[:n])
	}
	name, _ := deck.name_from_string(strings.to_string(b))
	return name
}

@(private = "file")
parse_i64 :: proc(token: string) -> (i64, bool) {
	read: int
	v, ok := strconv.parse_i64(token, 10, &read)
	return v, ok && read == len(token) && token != ""
}

// tpl_xfrm reads an a:xfrm (or p:xfrm) through the transform xf.
@(private = "file")
tpl_xfrm :: proc(doc: ^xml.Document, x: xml.Element_ID, xf: Xform) -> (r: deck.Box_Rect, rotated: bool, ok: bool) {
	off := xml_child(doc, x, "off") or_return
	ext := xml_child(doc, x, "ext") or_return
	px := parse_i64(xml_attr(doc, off, "x")) or_return
	py := parse_i64(xml_attr(doc, off, "y")) or_return
	cx := parse_i64(xml_attr(doc, ext, "cx")) or_return
	cy := parse_i64(xml_attr(doc, ext, "cy")) or_return
	if cx < 0 || cy < 0 { return {}, false, false }
	if rot, has := strconv.parse_int(xml_attr(doc, x, "rot")); has && rot % 21_600_000 != 0 { rotated = true }
	fx := xf.ox + f64(px) * xf.sx
	fy := xf.oy + f64(py) * xf.sy
	fw := f64(cx) * xf.sx
	fh := f64(cy) * xf.sy
	lim :: f64(max(i32) / 2)
	// Written so NaN, from a group scale of inf * 0, fails too.
	if !(abs(fx) <= lim && abs(fy) <= lim && fw >= 0 && fw <= lim && fh >= 0 && fh <= lim) { return {}, rotated, false }
	r = {i32(math.round(fx)), i32(math.round(fy)), i32(math.round(fw)), i32(math.round(fh))}
	return r, rotated, true
}

// spPr's (or grpSpPr's) transform.
@(private = "file")
shape_xfrm :: proc(doc: ^xml.Document, id: xml.Element_ID, xf: Xform) -> (r: deck.Box_Rect, rotated: bool, ok: bool) {
	pr, has := xml_child(doc, id, "spPr")
	if !has { pr, has = xml_child(doc, id, "grpSpPr") }
	if !has { return }
	x := xml_child(doc, pr, "xfrm") or_return
	return tpl_xfrm(doc, x, xf)
}

@(private = "file")
fit_slide :: proc(r: deck.Box_Rect) -> deck.Box_Rect {
	return deck.clamp_rect_to_slide(r, deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU)
}

// The model's kind for a PowerPoint placeholder type.
@(private = "file")
ph_kind :: proc(type: string) -> (deck.Placeholder_Type, bool) {
	switch type {
	case "title", "ctrTitle": return .Title, true
	case "subTitle": return .Subtitle, true
	case "body": return .Body, true
	case "", "obj", "chart", "tbl", "clipArt", "dgm", "media": return .Object, true
	case "pic": return .Picture, true
	case "dt": return .Date, true
	case "ftr": return .Footer, true
	case "sldNum": return .Slide_Number, true
	}
	return .Object, false
}

@(private = "file")
same_type :: proc(a, b: string) -> bool {
	norm :: proc(t: string) -> string {
		switch t {
		case "ctrTitle": return "title"
		case "": return "obj"
		}
		return t
	}
	return norm(a) == norm(b)
}

// The placeholder a slide's or layout's one inherits from: by idx when it
// has one, then by type.
@(private = "file")
match_ph :: proc(phs: []Pptx_Ph, type: string, idx: u32, has_idx: bool) -> ^Pptx_Ph {
	if has_idx {
		for &p in phs { if p.has_idx && p.idx == idx { return &p } }
	}
	for &p in phs { if same_type(p.type, type) { return &p } }
	return nil
}

// The master placeholder a layout's inherits from: by type, where any
// content placeholder (subtitle, object, picture and so on) takes the body.
@(private = "file")
master_ph :: proc(m: ^Tpl_Master, type: string) -> ^Pptx_Ph {
	for &p in m.phs { if same_type(p.type, type) { return &p } }
	kind, _ := ph_kind(type)
	if kind == .Title { return nil }
	if kind != .Date && kind != .Footer && kind != .Slide_Number {
		for &p in m.phs { if p.type == "body" { return &p } }
	}
	return nil
}

@(private = "file")
style_bucket :: proc(m: ^Tpl_Master, kind: deck.Placeholder_Type) -> ^deck.Text_Style_List {
	#partial switch kind {
	case .Title: return &m.styles[0]
	case .Body, .Subtitle, .Object, .Picture: return &m.styles[1]
	}
	return &m.styles[2]
}

@(private = "file")
key_taken :: proc(phs: []Pptx_Ph, kind: deck.Placeholder_Type, index: u32) -> bool {
	for p in phs { if p.kind == kind && p.index == index { return true } }
	return false
}

@(private = "file")
nv_props :: proc(doc: ^xml.Document, id: xml.Element_ID) -> (nv: xml.Element_ID, c_nv: xml.Element_ID, pr: xml.Element_ID, ok: bool) {
	for v in doc.elements[id].value {
		child, is_el := v.(xml.Element_ID)
		if !is_el { continue }
		name := xml_name(doc.elements[child].ident)
		if !strings.has_prefix(name, "nv") { continue }
		nv = child
		for w in doc.elements[child].value {
			g, g_el := w.(xml.Element_ID)
			if !g_el { continue }
			gname := xml_name(doc.elements[g].ident)
			if gname == "nvPr" { pr = g; ok = true }
			if gname == "cNvPr" { c_nv = g }
		}
		return
	}
	return
}

@(private = "file")
placeholder_of :: proc(doc: ^xml.Document, id: xml.Element_ID) -> (ph: xml.Element_ID, ok: bool) {
	_, _, pr, has := nv_props(doc, id)
	if !has { return 0, false }
	return xml_child(doc, pr, "ph")
}

@(private = "file")
ph_idx :: proc(doc: ^xml.Document, ph: xml.Element_ID) -> (u32, bool) {
	v, ok := strconv.parse_int(xml_attr(doc, ph, "idx"))
	if !ok || v < 0 || v > int(max(u32)) { return 0, false }
	return u32(v), true
}

// tpl_picture reads the picture blip names into data. A picture that is
// missing, too large, not PNG or JPEG, or over the package's picture
// limits is noted and ok is false.
@(private = "file")
tpl_picture :: proc(t: ^Tpl, doc: ^xml.Document, blip_fill: xml.Element_ID, rels: ^xml.Document, part: string, place: string, data: ^[dynamic]u8) -> bool {
	blip, has := xml_child(doc, blip_fill, "blip")
	if !has { return false }
	rid := xml_attr(doc, blip, "r:embed")
	if rid == "" { return false }
	got := pptx_picture(t.pkg, t.d, related_part(rels, part, rid, "/image"), data)
	import_picture_note(t.report, got, place)
	return got == .Ok
}

// add_asset puts picture bytes in the deck's assets and names them.
@(private = "file")
add_asset :: proc(d: ^deck.Deck, bytes: []u8) -> (hash: deck.Image_Hash, ok: bool) {
	// A picture the deck has is not decoded again.
	hash = deck.picture_hash(bytes)
	if deck.picture_by_hash(d, hash) != nil { return hash, true }
	if _, _, valid := deck.picture_dimensions(bytes); !valid { return {}, false }
	d.pictures.allocator = d.allocator
	data, e := make([]u8, len(bytes), d.allocator)
	if e != nil { return {}, false }
	copy(data, bytes)
	append(&d.pictures, deck.Picture{hash = hash, bytes = data})
	return hash, true
}

// --- Backgrounds ---

// tpl_background reads a cSld's p:bg as a background, or Inherit when it
// has none.
@(private = "file")
tpl_background :: proc(t: ^Tpl, doc: ^xml.Document, rels: ^xml.Document, part: string, cc: ^Pptx_Colors, theme: ^Pptx_Theme, place: string) -> (bg: deck.Background, picture: [dynamic]u8) {
	bg.kind = .Inherit
	csld, has_csld := xml_child(doc, 0, "cSld"); if !has_csld { return }
	el, has_bg := xml_child(doc, csld, "bg"); if !has_bg { return }
	if ref, is_ref := xml_child(doc, el, "bgRef"); is_ref {
		idx, _ := strconv.parse_int(xml_attr(doc, ref, "idx"))
		color, _ := pptx_color_in(doc, ref, cc, t.report, place)
		fill := pptx_theme_fill(theme, idx, color, cc, t.report, place)
		if fill.color.kind == .Transparent { fill.color = deck.color_scheme(.Bg1) }
		return deck.solid_background(fill.color), nil
	}
	pr, has_pr := xml_child(doc, el, "bgPr"); if !has_pr { return }
	if _, has_fx := xml_child(doc, pr, "effectDag"); has_fx { import_report_add(t.report, .Effect, place) }
	fill := pptx_fill(doc, pr, cc, t.report, place)
	if !fill.found { return }
	if fill.has_blip {
		if !tpl_picture(t, doc, fill.blip, rels, part, place, &picture) {
			delete(picture)
			return deck.solid_background(deck.color_scheme(.Bg1)), nil
		}
		if fill.tiled { import_report_add(t.report, .Tiled_Background, place) }
		fit := deck.Background_Fit.Fill
		if stretch, has_stretch := xml_child(doc, fill.blip, "stretch"); has_stretch {
			if rect, has_rect := xml_child(doc, stretch, "fillRect"); has_rect {
				for side in ([4]string{"l", "t", "r", "b"}) {
					if n, ok := strconv.parse_int(xml_attr(doc, rect, side)); ok && n > 0 { fit = .Fit }
				}
			}
		}
		bg = deck.picture_background({}, fit)
		return
	}
	if fill.color.kind == .Transparent { fill.color = deck.color_scheme(.Bg1) }
	return deck.solid_background(fill.color), nil
}

// --- Objects: shapes, pictures, text boxes and groups ---

// Where objects go: a master's or layout's art, or a slide.
@(private = "file")
Sink :: struct {
	art:    ^[dynamic]deck.Art_Object,
	slide:  ^deck.Slide,
	sc:     ^Slide_Ctx,
	cc:     ^Pptx_Colors,
	theme:  ^Pptx_Theme,
	other:  deck.Text_Style_List, // non-placeholder text's inherited style
	place:  string,
	rels:   ^xml.Document,
	part:   string,
	order:  ^[dynamic]dagda.Object_Id,
}

@(private = "file")
Slide_Ctx :: struct {
	layout:   ^Tpl_Layout,
	master:   ^Tpl_Master,
	filled:   [dynamic]bool, // per s.placeholders slot
	consumed: [dynamic]bool, // a picture placeholder filled by a picture
}

@(private = "file")
Text_Opts :: struct {
	inherit: deck.Text_Style_List,
	bullets: bool, // write bullets the paragraph's style asks for
	bake:    bool, // write the inherited character style into each run
	shape:   bool, // shape text, which is centred unless a paragraph says otherwise
}

// tpl_text reads a txBody into a field's text and formatting. Runs keep
// what they set themselves; with opts.bake they also take what they
// inherit, and scheme colours in runs are written as RGB, since runs
// carry no colour map. Each paragraph's alignment is recorded, and body
// paragraphs whose style has a bullet get the bullet syntax.
@(private = "file")
tpl_text :: proc(t: ^Tpl, doc: ^xml.Document, body: xml.Element_ID, f: ^deck.Field, alloc: mem.Allocator, cc: ^Pptx_Colors, opts: Text_Opts, place: string) -> (first_size: u16, ok: bool) {
	d := t.d
	text := strings.builder_make(allocator = alloc)
	defer strings.builder_destroy(&text)
	f.format.runs.allocator, f.format.aligns.allocator, f.format.paragraphs.allocator = alloc, alloc, alloc
	styles := opts.inherit
	if ls, has := xml_child(doc, body, "lstStyle"); has {
		styles = merge_lists(pptx_style_list(doc, ls, &d.fonts, cc, t.report, place), opts.inherit)
	}
	if pr, has := xml_child(doc, body, "bodyPr"); has {
		if v := xml_attr(doc, pr, "vert"); v != "" && v != "horz" { import_report_add(t.report, .Vertical_Text, place) }
	}
	first_size = styles[0].character.size
	// A paragraph's alignment, and for a numbered item its numbering, as
	// one paragraph style.
	record :: proc(f: ^deck.Field, paragraph: int, align: deck.Paragraph_Align, shape: bool, numbering := deck.Bullet_Kind.Inherit) -> bool {
		ps: deck.Paragraph_Style
		if shape {
			if align != .Center {
				ps.mask, ps.align = deck.PARA_ALIGN, align == .Inherit || align == .Justify ? deck.Paragraph_Align.Left : align
			}
		} else if align == .Center || align == .Right {
			ps.mask, ps.align = deck.PARA_ALIGN, align
		}
		if numbering != .Inherit { ps.mask |= deck.PARA_BULLET; ps.bullet_kind = numbering }
		return deck.add_paragraph_style(&f.format, paragraph, ps)
	}
	paragraph := 0
	for value in doc.elements[body].value {
		p, is_el := value.(xml.Element_ID)
		if !is_el || xml_name(doc.elements[p].ident) != "p" { continue }
		if paragraph > 0 { strings.write_byte(&text, '\n') }
		level := 0
		style := styles[0]
		own: deck.Text_Level_Style
		prop, has_prop := xml_child(doc, p, "pPr")
		if has_prop {
			if v, valid := strconv.parse_int(xml_attr(doc, prop, "lvl")); valid { level = clamp(v, 0, 8) }
			if def, has_def := xml_child(doc, prop, "defRPr"); has_def {
				own.character = pptx_character(doc, def, &d.fonts, cc, t.report, place)
			}
			own.paragraph = pptx_paragraph(doc, prop, 0, t.report, place)
		}
		style = merge_level(own, styles[level])
		align := style.paragraph.mask & deck.PARA_ALIGN != 0 ? style.paragraph.align : (opts.shape ? deck.Paragraph_Align.Center : .Left)
		// A bullet shows only on a paragraph with text.
		has_text := false
		for child in doc.elements[p].value {
			run, run_el := child.(xml.Element_ID)
			if !run_el { continue }
			kind := xml_name(doc.elements[run].ident)
			if kind != "r" && kind != "fld" { continue }
			if tt, has_t := xml_child(doc, run, "t"); has_t {
				for v in doc.elements[tt].value { if s, is_s := v.(string); is_s && len(s) > 0 { has_text = true } }
			}
		}
		bulleted := opts.bullets && has_text && style.paragraph.mask & deck.PARA_BULLET != 0 && style.paragraph.bullet_kind != .None && style.paragraph.bullet_kind != .Inherit
		numbering := bulleted && style.paragraph.bullet_kind != .Char ? style.paragraph.bullet_kind : deck.Bullet_Kind.Inherit
		if !record(f, paragraph, align, opts.shape, numbering) { return 0, false }
		if bulleted {
			for _ in 0 ..< level { strings.write_string(&text, "  ") }
			// A number is counted again once the text is read.
			strings.write_string(&text, numbering != .Inherit ? "1. " : "• ")
		}
		base := own.character
		if opts.bake { base = style.character }
		for child in doc.elements[p].value {
			run, run_el := child.(xml.Element_ID)
			if !run_el { continue }
			kind := xml_name(doc.elements[run].ident)
			if kind == "br" {
				strings.write_byte(&text, '\n')
				paragraph += 1
				if !record(f, paragraph, align, opts.shape) { return 0, false }
				continue
			}
			if kind != "r" && kind != "fld" { continue }
			ch := base
			if pr, has := xml_child(doc, run, "rPr"); has {
				ch = merge_level({character = pptx_character(doc, pr, &d.fonts, cc, t.report, place)}, {character = base}).character
			}
			ch = run_character(ch, cc)
			tt, has_t := xml_child(doc, run, "t")
			if !has_t { continue }
			at := strings.builder_len(text)
			for v in doc.elements[tt].value {
				if chars, is_text := v.(string); is_text { strings.write_string(&text, chars) }
			}
			if !deck.add_character(&f.format, at, strings.builder_len(text), ch) { return 0, false }
		}
		paragraph += 1
	}
	if len(f.format.runs) > 0 {
		raw := f.format
		defer delete(raw.runs)
		f.format.runs = {}
		f.format.runs.allocator = alloc
		it := utf8.decode_grapheme_iterator_make(strings.to_string(text))
		for {
			cluster, g, more := utf8.decode_grapheme_iterate(&it)
			if !more { break }
			at := g.byte_index
			if !deck.add_character(&f.format, at, at + len(cluster), deck.character_at(raw, at)) { return 0, false }
		}
	}
	if !renumber_imported(&text, f, alloc) { return 0, false }
	bytes, e := deck.clone_text(strings.to_string(text), alloc)
	if e != .None { return 0, false }
	delete(f.text, alloc)
	f.text = bytes
	return first_size, true

	// A run's colour as RGB and its theme fonts as the master's.
	run_character :: proc(c: deck.Character, cc: ^Pptx_Colors) -> deck.Character {
		out := c
		if out.ink >> 24 == 2 {
			role := deck.Color_Role(out.ink & 0xFF)
			tint := i16(u16((out.ink >> 8) & 0xFFFF))
			out.ink = deck.ink_value(pptx_resolve(deck.color_scheme(role, tint), cc))
		}
		if out.highlight >> 24 == 2 {
			role := deck.Color_Role(out.highlight & 0xFF)
			tint := i16(u16((out.highlight >> 8) & 0xFFFF))
			out.highlight = deck.ink_value(pptx_resolve(deck.color_scheme(role, tint), cc))
		}
		if out.family == deck.FONT_SCHEME_MAJOR { out.family = cc.major }
		if out.family == deck.FONT_SCHEME_MINOR { out.family = cc.minor }
		return out
	}
}

// What the slide's shape style (p:style) says.
@(private = "file")
Style_Refs :: struct {
	fill_idx, line_idx: int,
	fill, line, font:   deck.Color_Value,
	has_fill, has_line, has_font: bool,
}

@(private = "file")
style_refs :: proc(t: ^Tpl, doc: ^xml.Document, id: xml.Element_ID, sink: ^Sink) -> (s: Style_Refs) {
	st, has := xml_child(doc, id, "style")
	if !has { return }
	if ref, ok := xml_child(doc, st, "fillRef"); ok {
		s.fill_idx, _ = strconv.parse_int(xml_attr(doc, ref, "idx"))
		s.fill, s.has_fill = pptx_color_in(doc, ref, sink.cc, t.report, sink.place)
	}
	if ref, ok := xml_child(doc, st, "lnRef"); ok {
		s.line_idx, _ = strconv.parse_int(xml_attr(doc, ref, "idx"))
		s.line, s.has_line = pptx_color_in(doc, ref, sink.cc, t.report, sink.place)
	}
	if ref, ok := xml_child(doc, st, "fontRef"); ok {
		s.font, s.has_font = pptx_color_in(doc, ref, sink.cc, t.report, sink.place)
	}
	return
}

// The fill and outline of an sp or cxnSp: its own, else its style's.
@(private = "file")
paint :: proc(t: ^Tpl, doc: ^xml.Document, id: xml.Element_ID, sink: ^Sink, refs: Style_Refs) -> (fill, outline: deck.Color_Value, width: i32, blip: Pptx_Fill) {
	fill, outline = deck.color_transparent(), deck.color_transparent()
	pr, has_pr := xml_child(doc, id, "spPr")
	f: Pptx_Fill
	if has_pr { f = pptx_fill(doc, pr, sink.cc, t.report, sink.place) }
	if f.found {
		if f.has_blip { blip = f } else { fill = f.color }
	} else if refs.has_fill && refs.fill_idx > 0 {
		fill = pptx_theme_fill(sink.theme, refs.fill_idx, refs.fill, sink.cc, t.report, sink.place).color
	}
	ln: xml.Element_ID
	has_ln := false
	if has_pr { ln, has_ln = xml_child(doc, pr, "ln") }
	line_fill: Pptx_Fill
	if has_ln {
		line_fill = pptx_fill(doc, ln, sink.cc, t.report, sink.place)
		if w, ok := strconv.parse_int(xml_attr(doc, ln, "w")); ok && w >= 0 && w <= int(max(i32)) { width = i32(w) } else { width = -1 }
		if dash, has_dash := xml_child(doc, ln, "prstDash"); has_dash && xml_attr(doc, dash, "val") != "solid" { import_report_add(t.report, .Line_Style, sink.place) }
		if _, has_dash := xml_child(doc, ln, "custDash"); has_dash { import_report_add(t.report, .Line_Style, sink.place) }
		for end in ([2]string{"headEnd", "tailEnd"}) {
			if e, has_end := xml_child(doc, ln, end); has_end && xml_attr(doc, e, "type") != "" && xml_attr(doc, e, "type") != "none" {
				import_report_add(t.report, .Line_Style, sink.place)
			}
		}
	} else {
		width = -1
	}
	if line_fill.found {
		outline = line_fill.color
	} else if refs.has_line && refs.line_idx > 0 {
		outline = refs.line
	}
	if width < 0 { width = refs.line_idx > 0 ? pptx_theme_line_width(sink.theme, refs.line_idx) : 9525 }
	if outline.kind == .Transparent { width = max(width, 0) }
	if has_pr {
		if fx, has_fx := xml_child(doc, pr, "effectLst"); has_fx && len(doc.elements[fx].value) > 0 { import_report_add(t.report, .Effect, sink.place) }
		if _, has_fx := xml_child(doc, pr, "effectDag"); has_fx { import_report_add(t.report, .Effect, sink.place) }
		if _, has_3d := xml_child(doc, pr, "scene3d"); has_3d { import_report_add(t.report, .Three_D, sink.place) }
		if _, has_3d := xml_child(doc, pr, "sp3d"); has_3d { import_report_add(t.report, .Three_D, sink.place) }
	}
	return
}

@(private = "file")
locked_of :: proc(doc: ^xml.Document, id: xml.Element_ID) -> bool {
	for v in doc.elements[id].value {
		nv, ok := v.(xml.Element_ID)
		if !ok || !strings.has_prefix(xml_name(doc.elements[nv].ident), "nv") { continue }
		for w in doc.elements[nv].value {
			c, c_ok := w.(xml.Element_ID)
			if !c_ok { continue }
			name := xml_name(doc.elements[c].ident)
			if name == "cNvSpPr" { return pptx_locked(doc, c, "spLocks") }
			if name == "cNvPicPr" { return pptx_locked(doc, c, "picLocks") }
			if name == "cNvCxnSpPr" { return pptx_locked(doc, c, "cxnSpLocks") }
		}
	}
	return false
}

@(private = "file")
hidden_of :: proc(doc: ^xml.Document, id: xml.Element_ID) -> bool {
	_, c_nv, _, _ := nv_props(doc, id)
	if c_nv == 0 { return false }
	v := xml_attr(doc, c_nv, "hidden")
	return v == "1" || v == "true"
}

// emit_shape puts a shape (and its picture bytes) in the sink. The shape's
// text stays the caller's to free.
@(private = "file")
emit_shape :: proc(t: ^Tpl, sink: ^Sink, sh: deck.Shape, bytes: []u8, locked: bool) -> bool {
	sh := sh
	sh.locked = locked
	sh = deck.normalize_shape_colors(sh)
	if !deck.valid_rect(sh.rect) { return true }
	if sink.art != nil {
		if len(sink.art) >= deck.MAX_ART_OBJECTS {
			import_report_add(t.report, .Too_Many_Art, sink.place)
			return true
		}
		if sh.kind == .Picture {
			hash, ok := add_asset(t.d, bytes)
			if !ok { import_report_add(t.report, .Picture_Format, sink.place); return true }
			sh.image = hash
		}
		copy, err := deck.clone_shape(sh, t.d.allocator)
		if err != .None { return false }
		copy.id = dagda.Object_Id(tpl_id(t))
		copy.locked = false
		append(sink.art, deck.Art_Object{kind = .Shape, shape = copy})
		return true
	}
	id, err := deck.insert_shape(t.d, sink.slide.id, sh, {}, bytes)
	if err == .Deck_Full {
		import_report_add(t.report, .Too_Many_Objects, sink.place)
		return true
	}
	if err == .Invalid_Position || err == .Picture_Too_Large { return true }
	if err != .None { return false }
	if locked {
		if _, live, _ := deck.find_shape(t.d, id); live != nil { live.locked = true }
	}
	append(sink.order, id)
	return true
}

// emit_box puts a text box in the sink, taking the field's text and
// formatting.
@(private = "file")
emit_box :: proc(t: ^Tpl, sink: ^Sink, rect: deck.Box_Rect, field: ^deck.Field, size: u16, props: deck.Text_Body_Props, locked: bool) -> bool {
	r := fit_slide(rect)
	if sink.art != nil {
		if len(sink.art) >= deck.MAX_ART_OBJECTS {
			import_report_add(t.report, .Too_Many_Art, sink.place)
			delete(field.text, t.d.allocator)
			deck.free_format(field.format)
			field^ = {}
			return true
		}
		id := dagda.Object_Id(tpl_id(t))
		box := deck.Text_Box{
			field = {info = {id = id, role = deck.ROLE_TEXT_BOX}, text = field.text, format = field.format, rect = r},
			live = true, default_size = size, body_props = props,
		}
		field^ = {}
		append(sink.art, deck.Art_Object{kind = .Text_Box, box = box})
		return true
	}
	points := u16(clamp(int(size != 0 ? size : 1800) / 100, 1, 400))
	id, err := deck.insert_text_box(t.d, sink.slide.id, r, {}, points = points)
	if err == .Deck_Full || err == .Invalid_Position {
		if err == .Deck_Full { import_report_add(t.report, .Too_Many_Objects, sink.place) }
		delete(field.text, t.d.allocator)
		deck.free_format(field.format)
		field^ = {}
		return true
	}
	if err != .None { return false }
	box := deck.text_box(sink.slide, id)
	box.field.text, box.field.format = field.text, field.format
	field^ = {}
	if size != 0 { box.default_size = size }
	box.body_props = props
	box.locked = locked
	append(sink.order, id)
	return true
}

@(private = "file")
RECT_PRESETS :: [?]string{"rect", "flowChartProcess", "snip1Rect", "snip2SameRect", "snip2DiagRect", "snipRoundRect", "round1Rect", "round2SameRect", "round2DiagRect", "plaque", "frame", "bevel"}

// The text inherited by text that is not in a placeholder: the shape
// style's font colour over the master's other style.
@(private = "file")
other_inherit :: proc(sink: ^Sink, refs: Style_Refs) -> deck.Text_Style_List {
	out := sink.other
	if refs.has_font {
		ink := pptx_ink(refs.font, sink.cc)
		for &l in out { l.character.ink = ink }
	}
	return out
}

// tpl_sp imports an sp that is not a placeholder: a shape, a shape with
// text, or a text box.
@(private = "file")
tpl_sp :: proc(t: ^Tpl, doc: ^xml.Document, id: xml.Element_ID, xf: Xform, sink: ^Sink) -> bool {
	rect, rotated, placed := shape_xfrm(doc, id, xf)
	if !placed { return true }
	if rotated { import_report_add(t.report, .Rotation, sink.place) }
	locked := locked_of(doc, id)
	tx, has_tx := xml_child(doc, id, "txBody")
	text_box := false
	if nv, has := xml_child(doc, id, "nvSpPr"); has {
		if cnv, has_cnv := xml_child(doc, nv, "cNvSpPr"); has_cnv { text_box = attr_true(xml_attr(doc, cnv, "txBox")) }
	}
	refs := style_refs(t, doc, id, sink)
	fill, outline, width, blip := paint(t, doc, id, sink, refs)
	pr, _ := xml_child(doc, id, "spPr")
	prst := ""
	custom := false
	geom: xml.Element_ID
	if g, has := xml_child(doc, pr, "prstGeom"); has { prst, geom = xml_attr(doc, g, "prst"), g }
	if _, has := xml_child(doc, pr, "custGeom"); has { custom = true }
	kind := deck.Shape_Kind.Rectangle
	drawable := true
	switch {
	case prst == "ellipse" || prst == "flowChartConnector": kind = .Ellipse
	case prst == "line" || prst == "straightConnector1": kind = .Line
	case prst == "roundRect" || prst == "flowChartAlternateProcess": kind = .Rectangle
	case custom || prst == "": drawable = prst == "" && !custom
	case:
		drawable = false
		for p in RECT_PRESETS { if p == prst { drawable = true } }
	}
	has_words := false
	if has_tx {
		for el in doc.elements[tx].value {
			p, is_el := el.(xml.Element_ID)
			if !is_el || xml_name(doc.elements[p].ident) != "p" { continue }
			for r in doc.elements[p].value {
				run, run_el := r.(xml.Element_ID)
				if !run_el { continue }
				if tt, has_t := xml_child(doc, run, "t"); has_t {
					for v in doc.elements[tt].value { if s, is_s := v.(string); is_s && len(s) > 0 { has_words = true } }
				}
			}
		}
	}
	visible := fill.kind != .Transparent || (outline.kind != .Transparent && width > 0) || blip.has_blip
	// Words in a plain box, or in a shape VisiDeck cannot draw, become a
	// text box so they are kept.
	if has_words && (text_box || !visible || !drawable || kind == .Line) {
		if !drawable && visible { import_report_add(t.report, .Shape_Geometry, sink.place) }
		field: deck.Field
		opts := Text_Opts{inherit = other_inherit(sink, refs), bake = true}
		size, ok := tpl_text(t, doc, tx, &field, t.d.allocator, sink.cc, opts, sink.place)
		if !ok {
			delete(field.text, t.d.allocator)
			deck.free_format(field.format)
			return false
		}
		props: deck.Text_Body_Props
		if bp, has := xml_child(doc, tx, "bodyPr"); has { props = pptx_body_props(doc, bp) }
		return emit_box(t, sink, rect, &field, size != 0 ? size : 1800, props, locked)
	}
	if !visible { return true }
	if !drawable {
		import_report_add(t.report, .Shape_Geometry, sink.place)
		return true
	}
	if blip.has_blip {
		if kind != .Rectangle || prst == "roundRect" { import_report_add(t.report, .Picture_Fill, sink.place) }
		data: [dynamic]u8
		defer delete(data)
		if !tpl_picture(t, doc, blip.blip, sink.rels, sink.part, sink.place, &data) { return true }
		return emit_shape(t, sink, {kind = .Picture, rect = fit_slide(rect)}, data[:], locked)
	}
	sh := deck.Shape{kind = kind, rect = rect, fill = fill, outline = outline, outline_width = outline.kind == .Transparent ? 0 : width}
	if kind == .Line {
		sh.fill = deck.color_transparent()
		sh.line_ends = 12
		if xf_el, has := xml_child(doc, pr, "xfrm"); has {
			if attr_true(xml_attr(doc, xf_el, "flipH")) { sh.line_ends ~= 5 }
			if attr_true(xml_attr(doc, xf_el, "flipV")) { sh.line_ends ~= 10 }
		}
		if rect.width == 0 { sh.rect.width = 1; sh.line_ends &~= 5 }
		if rect.height == 0 { sh.rect.height = 1; sh.line_ends &~= 10 }
	} else if prst == "roundRect" || prst == "flowChartAlternateProcess" {
		adj := 16667
		if av, has := xml_child(doc, geom, "avLst"); has {
			if gd, has_gd := xml_child(doc, av, "gd"); has_gd {
				_, _, v := strings.partition(xml_attr(doc, gd, "fmla"), "val ")
				if n, ok := strconv.parse_int(v); ok { adj = clamp(n, 0, 50000) }
			}
		}
		sh.corner_radius = i32((i64(min(rect.width, rect.height)) * i64(adj) + 50000) / 100000)
	}
	if has_tx && has_words && deck.shape_takes_text(kind) {
		field: deck.Field
		opts := Text_Opts{inherit = other_inherit(sink, refs), bake = true, shape = true}
		size, ok := tpl_text(t, doc, tx, &field, context.allocator, sink.cc, opts, sink.place)
		if !ok {
			delete(field.text)
			deck.free_format(field.format)
			return false
		}
		sh.has_text = true
		sh.text.text, sh.text.format = field.text, field.format
		if size != 0 && size != deck.SHAPE_TEXT_POINTS * 100 { sh.text.default_size = size }
		if bp, has := xml_child(doc, tx, "bodyPr"); has {
			sh.text.body_props = pptx_body_props(doc, bp)
			if xml_attr(doc, bp, "anchor") == "" { sh.text.body_props.valign = .Inherit }
		}
	}
	defer if sh.has_text { deck.free_shape_text(sh.text, context.allocator) }
	return emit_shape(t, sink, sh, nil, locked)

	attr_true :: proc(v: string) -> bool { return v == "1" || v == "true" }
}

@(private = "file")
tpl_pic :: proc(t: ^Tpl, doc: ^xml.Document, id: xml.Element_ID, xf: Xform, sink: ^Sink, rect_override: Maybe(deck.Box_Rect) = nil) -> bool {
	rect, rotated, placed := shape_xfrm(doc, id, xf)
	if r, has := rect_override.?; has && !placed { rect, placed = r, true }
	if !placed { return true }
	if rotated { import_report_add(t.report, .Rotation, sink.place) }
	fill, has_fill := xml_child(doc, id, "blipFill")
	if !has_fill { return true }
	data: [dynamic]u8
	defer delete(data)
	if !tpl_picture(t, doc, fill, sink.rels, sink.part, sink.place, &data) { return true }
	shape := deck.Shape{kind = .Picture, rect = rect}
	if crop, has_crop := xml_child(doc, fill, "srcRect"); has_crop {
		sides: [4]int
		for side, i in ([4]string{"l", "t", "r", "b"}) {
			value := xml_attr(doc, crop, side)
			if value == "" { continue }
			n, ok := strconv.parse_int(value)
			if !ok { sides[i] = -1; break }
			sides[i] = n
		}
		if full, ok := expand_picture_rect(rect, sides); ok { shape.rect = full }
	}
	shape.rect = fit_slide(shape.rect)
	if pr, has := xml_child(doc, id, "spPr"); has {
		if fx, has_fx := xml_child(doc, pr, "effectLst"); has_fx && len(doc.elements[fx].value) > 0 { import_report_add(t.report, .Effect, sink.place) }
	}
	return emit_shape(t, sink, shape, data[:], locked_of(doc, id))
}

// tpl_tree walks a shape tree (or a group) in back-to-front order. depth
// counts the groups and fallbacks it is inside; past the package's
// group_depth they are left out, as each is a stack frame.
@(private = "file")
tpl_tree :: proc(t: ^Tpl, doc: ^xml.Document, tree: xml.Element_ID, xf: Xform, sink: ^Sink, depth := 0) -> bool {
	for v in doc.elements[tree].value {
		id, ok := v.(xml.Element_ID)
		if !ok { continue }
		name := xml_name(doc.elements[id].ident)
		if (name == "AlternateContent" || name == "grpSp") && depth >= t.pkg.limits.group_depth {
			import_report_add(t.report, .Group_Depth, sink.place)
			continue
		}
		if name == "AlternateContent" {
			if fallback, has := xml_child(doc, id, "Fallback"); has {
				if !tpl_tree(t, doc, fallback, xf, sink, depth + 1) { return false }
			}
			continue
		}
		if name != "sp" && name != "pic" && name != "cxnSp" && name != "grpSp" && name != "graphicFrame" && name != "contentPart" { continue }
		// Master and layout art has no hidden state: hidden art is left out.
		// On a slide a hidden object is kept, hidden (#55).
		if sink.slide == nil && hidden_of(doc, id) { continue }
		first := sink.order != nil ? len(sink.order) : 0
		defer if sink.order != nil && sink.slide != nil {
			// A group's members take their own names; hiding the group hides them.
			group_hidden := name == "grpSp" && hidden_of(doc, id)
			for object in sink.order[first:] {
				if name == "grpSp" {
					if group_hidden { _, flag := deck.object_meta(sink.slide, object); if flag != nil { flag^ = true } }
				} else {
					apply_cnvpr(doc, id, sink.slide, object)
				}
			}
			// A group shape on a slide stays a group (#85).
			if name == "grpSp" { _ = add_import_group(t.d, sink.slide, doc, id, sink.order[first:]) }
		}
		if ph, is_ph := placeholder_of(doc, id); is_ph {
			if sink.slide != nil && (name == "sp" || name == "pic") {
				if !tpl_slide_placeholder(t, doc, id, ph, xf, sink) { return false }
			}
			continue
		}
		switch name {
		case "sp", "cxnSp":
			if !tpl_sp(t, doc, id, xf, sink) { return false }
		case "pic":
			if pic_is_media(doc, id) { import_report_add(t.report, .Media, sink.place) }
			if !tpl_pic(t, doc, id, xf, sink) { return false }
		case "grpSp":
			// Art on a master or layout has no groups: its group is taken apart.
			if sink.slide == nil { import_report_add(t.report, .Group, sink.place) }
			pr, has := xml_child(doc, id, "grpSpPr")
			inner := xf
			if has {
				if x, has_x := xml_child(doc, pr, "xfrm"); has_x {
					off, _ := xml_child(doc, x, "off")
					ext, _ := xml_child(doc, x, "ext")
					ch_off, has_choff := xml_child(doc, x, "chOff")
					ch_ext, has_chext := xml_child(doc, x, "chExt")
					ox, _ := parse_i64(xml_attr(doc, off, "x"))
					oy, _ := parse_i64(xml_attr(doc, off, "y"))
					cx, _ := parse_i64(xml_attr(doc, ext, "cx"))
					cy, _ := parse_i64(xml_attr(doc, ext, "cy"))
					cox, coy, ccx, ccy := ox, oy, cx, cy
					if has_choff {
						cox, _ = parse_i64(xml_attr(doc, ch_off, "x"))
						coy, _ = parse_i64(xml_attr(doc, ch_off, "y"))
					}
					if has_chext {
						ccx, _ = parse_i64(xml_attr(doc, ch_ext, "cx"))
						ccy, _ = parse_i64(xml_attr(doc, ch_ext, "cy"))
					}
					kx := ccx > 0 ? f64(cx) / f64(ccx) : 1
					ky := ccy > 0 ? f64(cy) / f64(ccy) : 1
					inner = {
						ox = xf.ox + xf.sx * (f64(ox) - f64(cox) * kx),
						oy = xf.oy + xf.sy * (f64(oy) - f64(coy) * ky),
						sx = xf.sx * kx,
						sy = xf.sy * ky,
					}
					if rot, rot_ok := strconv.parse_int(xml_attr(doc, x, "rot")); rot_ok && rot % 21_600_000 != 0 { import_report_add(t.report, .Rotation, sink.place) }
				}
			}
			if !tpl_tree(t, doc, id, inner, sink, depth + 1) { return false }
		case "graphicFrame":
			import_report_add(t.report, frame_note(doc, id), sink.place)
		case "contentPart":
			import_report_add(t.report, .Graphic_Frame, sink.place)
		}
	}
	return true
}

// --- Slide placeholders ---

@(private = "file")
tpl_slide_placeholder :: proc(t: ^Tpl, doc: ^xml.Document, id: xml.Element_ID, ph: xml.Element_ID, xf: Xform, sink: ^Sink) -> bool {
	sc := sink.sc
	s := sink.slide
	d := t.d
	type := xml_attr(doc, ph, "type")
	kind, known := ph_kind(type)
	if !known || kind == .Date || kind == .Footer || kind == .Slide_Number { return true }
	idx, has_idx := ph_idx(doc, ph)
	lph := match_ph(sc.layout.phs[:], type, idx, has_idx)
	index := has_idx ? idx : 0
	if lph != nil { kind, index = lph.kind, lph.index }
	inherited := deck.default_placeholder_rect(kind)
	if lph != nil {
		inherited = lph.rect
	} else if mph := master_ph(sc.master, type); mph != nil {
		inherited = mph.rect
	}
	own, rotated, placed := shape_xfrm(doc, id, xf)
	if rotated { import_report_add(t.report, .Rotation, sink.place) }
	rect := placed ? fit_slide(own) : inherited
	// A picture in a picture placeholder is a picture where the
	// placeholder is; the empty placeholder goes.
	if xml_name(doc.elements[id].ident) == "pic" {
		for &p, k in s.placeholders {
			if k < len(sc.filled) && !sc.filled[k] && !sc.consumed[k] && p.kind == kind && p.index == index {
				sc.consumed[k] = true
				break
			}
		}
		return tpl_pic(t, doc, id, xf, sink, rect)
	}
	tx, has_tx := xml_child(doc, id, "txBody")
	slot := -1
	for &p, k in s.placeholders {
		if k < len(sc.filled) && !sc.filled[k] && !sc.consumed[k] && p.kind == kind && p.index == index { slot = k; break }
	}
	if slot < 0 {
		// The primary title or body a layout without one left absent.
		want := kind == .Title ? deck.TITLE_SLOT : deck.BODY_SLOT
		p := &s.placeholders[want]
		if !sc.filled[want] && !sc.consumed[want] && !p.present && (kind == .Title) == (want == deck.TITLE_SLOT) && (kind == .Title || deck.is_primary_body_kind(kind)) {
			slot = want
			k2, i2 := deck.unique_placeholder_key(s, want, kind, index)
			p.kind, p.index = k2, i2
		}
	}
	if slot < 0 {
		if deck.slide_placeholder_count(s) >= deck.MAX_PLACEHOLDERS {
			import_report_add(t.report, .Too_Many_Placeholders, sink.place)
			return true
		}
		extra, err := deck.append_placeholder(d, s, kind, index, rect, true)
		if err == .Deck_Full {
			import_report_add(t.report, .Too_Many_Placeholders, sink.place)
			return true
		}
		if err != .None { return false }
		append(&sc.filled, false)
		append(&sc.consumed, false)
		slot = len(s.placeholders) - 1
		_ = extra
	}
	p := &s.placeholders[slot]
	sc.filled[slot] = true
	p.present = true
	m, l := deck.slide_master_layout(d, s)
	model := deck.layout_placeholder_rect(m, l, p.kind, p.index)
	if rect == model {
		p.has_rect, p.field.rect = false, model
	} else {
		p.has_rect, p.field.rect = true, rect
	}
	p.locked = locked_of(doc, id)
	if has_tx {
		if bp, has := xml_child(doc, tx, "bodyPr"); has { p.body_props = pptx_body_props(doc, bp) }
		inherit: deck.Text_Style_List
		chain_kind := kind
		if lph != nil { inherit = lph.levels }
		mph := master_ph(sc.master, lph != nil ? lph.type : type)
		if mph != nil { inherit = merge_lists(inherit, mph.levels) }
		inherit = merge_lists(inherit, style_bucket(sc.master, chain_kind)^)
		opts := Text_Opts{inherit = inherit, bullets = kind != .Title}
		if _, ok := tpl_text(t, doc, tx, &p.field, d.allocator, sink.cc, opts, sink.place); !ok { return false }
	}
	append(sink.order, p.field.info.id)
	return true
}

// --- Masters and layouts ---

// tpl_placeholders reads a master's or layout's placeholders. A layout's
// that has no geometry takes its master's (by type), and keeps it as its
// own when the deck's model would not find the same.
@(private = "file")
tpl_placeholders :: proc(t: ^Tpl, doc: ^xml.Document, cc: ^Pptx_Colors, master: ^Tpl_Master, model_master: ^deck.Master, out: ^[dynamic]Pptx_Ph, place: string) -> (master_phs: [dynamic]deck.Master_Placeholder, layout_phs: [dynamic]deck.Layout_Placeholder, ok: bool) {
	alloc := t.d.allocator
	master_phs.allocator, layout_phs.allocator = alloc, alloc
	xf := Xform{sx = t.sx, sy = t.sy}
	for el, i in doc.elements {
		if xml_name(el.ident) != "spTree" { continue }
		for v in el.value {
			id, is_el := v.(xml.Element_ID)
			if !is_el { continue }
			name := xml_name(doc.elements[id].ident)
			if name != "sp" && name != "pic" { continue }
			ph, is_ph := placeholder_of(doc, id)
			if !is_ph { continue }
			type := xml_attr(doc, ph, "type")
			kind, known := ph_kind(type)
			if !known { continue }
			if len(out) >= deck.MAX_PLACEHOLDERS {
				import_report_add(t.report, .Too_Many_Placeholders, place)
				continue
			}
			idx, has_idx := ph_idx(doc, ph)
			p := Pptx_Ph{type = strings.clone(type, context.temp_allocator), idx = idx, has_idx = has_idx, kind = kind, index = has_idx ? idx : 0}
			for key_taken(out[:], p.kind, p.index) { p.index += 1 }
			own, rotated, placed := shape_xfrm(doc, id, xf)
			if rotated { import_report_add(t.report, .Rotation, place) }
			body: deck.Text_Body_Props
			if tx, has_tx := xml_child(doc, id, "txBody"); has_tx {
				if bp, has_bp := xml_child(doc, tx, "bodyPr"); has_bp { body = pptx_body_props(doc, bp) }
				if ls, has_ls := xml_child(doc, tx, "lstStyle"); has_ls { p.levels = pptx_style_list(doc, ls, &t.d.fonts, cc, t.report, place) }
			}
			locked := locked_of(doc, id)
			if master == nil {
				// A master's own placeholder.
				p.rect = placed ? fit_slide(own) : deck.default_placeholder_rect(kind)
				append(&master_phs, deck.Master_Placeholder{
					id = dagda.Object_Id(tpl_id(t)), kind = p.kind, index = p.index, locked = locked,
					rect = p.rect, body_props = body, levels = p.levels,
				})
			} else {
				inherited := deck.default_placeholder_rect(kind)
				if mph := master_ph(master, type); mph != nil { inherited = mph.rect }
				p.rect = placed ? fit_slide(own) : inherited
				has_rect := true
				if !placed {
					model := deck.default_placeholder_rect(kind)
					if mph := deck.match_master_placeholder(model_master, kind, for_text = false); mph != nil { model = mph.rect }
					has_rect = model != p.rect
				}
				append(&layout_phs, deck.Layout_Placeholder{
					id = dagda.Object_Id(tpl_id(t)), kind = p.kind, index = p.index, locked = locked,
					has_rect = has_rect, rect = has_rect ? p.rect : {}, body_props = body, levels = p.levels,
				})
			}
			append(out, p)
		}
		_ = i
		break
	}
	return master_phs, layout_phs, true
}

@(private = "file")
tpl_art :: proc(t: ^Tpl, doc: ^xml.Document, rels: ^xml.Document, part: string, cc: ^Pptx_Colors, theme: ^Pptx_Theme, other: deck.Text_Style_List, place: string, art: ^[dynamic]deck.Art_Object) -> bool {
	art.allocator = t.d.allocator
	sink := Sink{art = art, cc = cc, theme = theme, other = other, place = place, rels = rels, part = part}
	for el, i in doc.elements {
		if xml_name(el.ident) != "spTree" { continue }
		_ = i
		return tpl_tree(t, doc, xml.Element_ID(i), {sx = t.sx, sy = t.sy}, &sink)
	}
	return true
}

@(private = "file")
LAYOUT_TYPES :: [?]struct { type: string, kind: deck.Layout_Kind }{
	{"title", .Title_Slide}, {"obj", .Title_and_Content}, {"tx", .Title_and_Content}, {"secHead", .Section_Header},
	{"blank", .Blank}, {"twoObj", .Two_Content}, {"twoColTx", .Two_Content}, {"twoTxTwoObj", .Comparison},
	{"titleOnly", .Title_Only}, {"picTx", .Picture_With_Caption},
}

@(private = "file")
tpl_layout :: proc(t: ^Tpl, ti: int, m: ^deck.Master, part: string) -> bool {
	tm := &t.masters[ti]
	doc := pptx_xml(t.pkg, part)
	if doc == nil { return true }
	defer xml.destroy(doc)
	if len(doc.elements) == 0 || xml_name(doc.elements[0].ident) != "sldLayout" { return true }
	rels := part_relations(t.pkg, part)
	defer if rels != nil { xml.destroy(rels) }
	alloc := t.d.allocator
	l := deck.Layout{id = deck.Layout_Id(tpl_id(t)), kind = .Custom, show_master_shapes = true}
	l.placeholders.allocator, l.art.allocator = alloc, alloc
	name := ""
	if csld, has := xml_child(doc, 0, "cSld"); has { name = xml_attr(doc, csld, "name") }
	if name == "" { name = fmt.tprintf("Layout %d", len(m.layouts) + 1) }
	l.name = short_name(name)
	place := fmt.tprintf("on layout \"%s\"", deck.name_string(&l.name))
	type := xml_attr(doc, 0, "type")
	for entry in LAYOUT_TYPES { if entry.type == type { l.kind = entry.kind } }
	if v := xml_attr(doc, 0, "showMasterSp"); v == "0" || v == "false" { l.show_master_shapes = false }
	tl := Tpl_Layout{part = strings.clone(part, context.temp_allocator), id = l.id, master = ti, cc = tm.cc, kind = l.kind}
	if ovr, has := xml_child(doc, 0, "clrMapOvr"); has {
		if mapping, is_ovr := xml_child(doc, ovr, "overrideClrMapping"); is_ovr {
			l.has_color_map_override = true
			l.color_map_override = pptx_color_map(doc, mapping)
			tl.cc.cmap = l.color_map_override
		}
	}
	bg, picture := tpl_background(t, doc, rels, part, &tl.cc, &tm.theme, place)
	defer delete(picture)
	if bg.kind == .Picture {
		hash, ok := add_asset(t.d, picture[:])
		if ok { bg.image = hash } else { bg = {kind = .Inherit} }
	}
	l.background = bg
	ok: bool
	_, l.placeholders, ok = tpl_placeholders(t, doc, &tl.cc, tm, m, &tl.phs, place)
	if !ok { deck.free_layout(l, alloc); return false }
	if !tpl_art(t, doc, rels, part, &tl.cc, &tm.theme, merge_lists(tm.styles[2], t.defaults), place, &l.art) {
		deck.free_layout(l, alloc)
		return false
	}
	append(&m.layouts, l)
	append(&t.layouts, tl)
	t.report.layouts += 1
	return true
}

@(private = "file")
tpl_master :: proc(t: ^Tpl, part: string, number: int) -> (m: deck.Master, ok: bool) {
	alloc := t.d.allocator
	doc := pptx_xml(t.pkg, part)
	if doc == nil || len(doc.elements) == 0 || xml_name(doc.elements[0].ident) != "sldMaster" {
		if doc != nil { xml.destroy(doc) }
		return {}, true
	}
	defer xml.destroy(doc)
	rels := part_relations(t.pkg, part)
	defer if rels != nil { xml.destroy(rels) }
	tm := Tpl_Master{part = strings.clone(part, context.temp_allocator)}
	if theme := related_part(rels, part, "", "/theme"); theme != "" {
		tm.theme = pptx_parse_theme(pptx_xml(t.pkg, theme))
	} else {
		tm.theme = pptx_parse_theme(nil)
	}
	m.id = deck.Master_Id(tpl_id(t))
	m.theme_hint = deck.THEME_HINT_CUSTOM
	name := tm.theme.name
	if name == "" { name = fmt.tprintf("Master %d", number) }
	m.name = short_name(name)
	place := fmt.tprintf("on master \"%s\"", deck.name_string(&m.name))
	m.colors = tm.theme.colors
	m.color_map = deck.IDENTITY_COLOR_MAP
	if cmap, has := xml_child(doc, 0, "clrMap"); has { m.color_map = pptx_color_map(doc, cmap) }
	m.major_font = pptx_font_index(&t.d.fonts, tm.theme.major, nil, t.report, place)
	m.minor_font = pptx_font_index(&t.d.fonts, tm.theme.minor, nil, t.report, place)
	tm.cc = {colors = m.colors, cmap = m.color_map, major = m.major_font, minor = m.minor_font}
	m.placeholders.allocator, m.art.allocator, m.layouts.allocator = alloc, alloc, alloc
	defer if !ok { deck.free_master(m, alloc); m = {} }
	bg, picture := tpl_background(t, doc, rels, part, &tm.cc, &tm.theme, place)
	defer delete(picture)
	if bg.kind == .Picture {
		hash, added := add_asset(t.d, picture[:])
		if added { bg.image = hash } else { bg = deck.solid_background(deck.color_scheme(.Bg1)) }
	}
	if bg.kind == .Inherit { bg = deck.solid_background(deck.color_scheme(.Bg1)) }
	m.background = bg
	if styles, has := xml_child(doc, 0, "txStyles"); has {
		names := [3]string{"titleStyle", "bodyStyle", "otherStyle"}
		for n, i in names {
			if list, found := xml_child(doc, styles, n); found {
				tm.styles[i] = pptx_style_list(doc, list, &t.d.fonts, &tm.cc, t.report, place)
			}
		}
	}
	m.title_style, m.body_style, m.other_style = tm.styles[0], tm.styles[1], tm.styles[2]
	phs: [dynamic]deck.Master_Placeholder
	phs, _, ok = tpl_placeholders(t, doc, &tm.cc, nil, nil, &tm.phs, place)
	if !ok { return }
	delete(m.placeholders)
	m.placeholders = phs
	append(&t.masters, tm)
	ti := len(t.masters) - 1
	if !tpl_art(t, doc, rels, part, &t.masters[ti].cc, &t.masters[ti].theme, merge_lists(tm.styles[2], t.defaults), place, &m.art) { ok = false; return }
	// Layouts in the master's own order.
	count := 0
	for el, i in doc.elements {
		if xml_name(el.ident) != "sldLayoutId" { continue }
		rid := ""
		for a in el.attribs { if strings.has_suffix(a.key, ":id") { rid = a.val } }
		_ = i
		target := related_part(rels, part, rid, "/slideLayout")
		if target == "" { continue }
		if count == deck.MAX_MASTER_LAYOUTS {
			import_report_add(t.report, .Too_Many_Layouts, place)
			continue
		}
		if !tpl_layout(t, ti, &m, target) { ok = false; return }
		count = len(m.layouts)
	}
	if len(m.layouts) == 0 {
		l := deck.Layout{id = deck.Layout_Id(tpl_id(t)), kind = .Blank, show_master_shapes = true, background = {kind = .Inherit}}
		l.name, _ = deck.name_from_string("Blank")
		l.placeholders.allocator, l.art.allocator = alloc, alloc
		append(&m.layouts, l)
		append(&t.layouts, Tpl_Layout{id = l.id, master = ti, cc = tm.cc, kind = .Blank})
	}
	t.report.masters += 1
	return m, true
}

// --- Slides ---

@(private = "file")
tpl_slide_background :: proc(t: ^Tpl, doc: ^xml.Document, part: string, s: ^deck.Slide, cc: ^Pptx_Colors, theme: ^Pptx_Theme, place: string) -> bool {
	rels := part_relations(t.pkg, part)
	defer if rels != nil { xml.destroy(rels) }
	bg, picture := tpl_background(t, doc, rels, part, cc, theme, place)
	defer delete(picture)
	switch bg.kind {
	case .Inherit:
		return true
	case .Solid:
		// A colour the slide would have anyway stays inherited.
		if bg.color.kind != .Scheme && deck.resolve_color(t.d, s, bg.color) == deck.resolve_background(t.d, s).color && deck.resolve_background(t.d, s).kind == .Solid { return true }
		res := deck.set_slide_background(t.d, s.id, bg, {})
		return res.err == .None || res.err == .Invalid_Position
	case .Picture:
		res := deck.set_slide_background(t.d, s.id, bg, {}, picture[:])
		return res.err == .None || res.err == .Invalid_Position || res.err == .Picture_Too_Large
	}
	return true
}

@(private = "file")
tpl_slide :: proc(t: ^Tpl, part: string, doc: ^xml.Document, number: int) -> bool {
	d := t.d
	place := fmt.tprintf("on slide %d", number)
	srels := part_relations(t.pkg, part)
	defer if srels != nil { xml.destroy(srels) }
	layout_part := related_part(srels, part, "", "/slideLayout")
	li := -1
	for &l, i in t.layouts { if l.part != "" && l.part == layout_part { li = i; break } }
	if li < 0 { li = 0 }
	tl := &t.layouts[li]
	tm := &t.masters[tl.master]
	added, err := deck.add_slide_layout(d, "", {}, tl.id)
	if err != .None { return false }
	s := deck.slide_by_id(d, added.slide)
	if s == nil { return false }
	if len(doc.elements) > 0 && xml_name(doc.elements[0].ident) == "sld" {
		show := xml_attr(doc, 0, "show")
		s.hidden = show == "0" || show == "false"
		master_shapes := xml_attr(doc, 0, "showMasterSp")
		s.show_master_shapes = !(master_shapes == "0" || master_shapes == "false")
	}
	cc := tl.cc
	if ovr, has := xml_child(doc, 0, "clrMapOvr"); has {
		if _, is_ovr := xml_child(doc, ovr, "overrideClrMapping"); is_ovr { import_report_add(t.report, .Slide_Color_Map, place) }
	}
	if !tpl_slide_background(t, doc, part, s, &cc, &tm.theme, place) { return false }
	if !deck.prepare_layers(s, d.allocator, 0) { return false }
	sc := Slide_Ctx{layout = tl, master = tm}
	defer delete(sc.filled)
	defer delete(sc.consumed)
	for _ in s.placeholders { append(&sc.filled, false); append(&sc.consumed, false) }
	order: [dynamic]dagda.Object_Id
	defer delete(order)
	sink := Sink{slide = s, sc = &sc, cc = &cc, theme = &tm.theme, other = merge_lists(tm.styles[2], t.defaults), place = place, rels = srels, part = part, order = &order}
	for el, i in doc.elements {
		if xml_name(el.ident) != "spTree" { continue }
		if !tpl_tree(t, doc, xml.Element_ID(i), {sx = t.sx, sy = t.sy}, &sink) { return false }
		break
	}
	s = deck.slide_by_id(d, added.slide)
	// Placeholders the slide does not have go: further ones are removed,
	// and the primary title and body become absent stand-ins.
	for k := len(s.placeholders) - 1; k >= 0; k -= 1 {
		if k < len(sc.filled) && sc.filled[k] { continue }
		p := &s.placeholders[k]
		if k < deck.FIRST_EXTRA_SLOT {
			p.present = false
			continue
		}
		id := p.field.info.id
		deck.free_slide_placeholder(p^, d.allocator)
		ordered_remove(&s.placeholders, k)
		if at := deck.layer_index(s, id); at >= 0 && len(s.layers) > 0 { ordered_remove(&s.layers, at) }
	}
	// Back to front as the file has them; stand-ins stay at the bottom.
	if len(s.layers) > 0 {
		rest: [dynamic]dagda.Object_Id
		defer delete(rest)
		for id in s.layers {
			seen := false
			for o in order { if o == id { seen = true; break } }
			if !seen { append(&rest, id) }
		}
		clear(&s.layers)
		append(&s.layers, ..rest[:])
		append(&s.layers, ..order[:])
	}
	// Dates, footers and slide numbers the slide shows differently from
	// the deck.
	hf: Pptx_Header_Footer
	read_header_footer_placeholders(doc, &hf)
	if settings := pptx_header_footer_settings(&hf); !shows_the_same(deck.resolve_header_footer(d, s), settings) {
		if deck.set_slide_header_footer(d, s.id, settings, {}).err != .None { return false }
	}
	if np := related_part(srels, part, "", "/notesSlide"); np != "" {
		nd := pptx_xml(t.pkg, np)
		if nd != nil {
			defer xml.destroy(nd)
			if !import_placeholders(nd, s, true, d.allocator, &d.fonts) { return false }
		}
	}
	return true
}

// import_pptx_template builds d from a package whose template is its own.
// d is a freshly initialised deck.
import_pptx_template :: proc(pkg: ^Pptx_Package, pres: ^xml.Document, rels: ^xml.Document, d: ^deck.Deck, report: ^Import_Report) -> bool {
	main_part :: "ppt/presentation.xml"
	t := Tpl{pkg = pkg, d = d, report = report, cursor = deck.MASTER_ID_START, sx = 1, sy = 1}
	t.used.allocator = context.allocator
	defer delete(t.used)
	defer {
		for &m in t.masters {
			pptx_theme_destroy(&m.theme)
			delete(m.phs)
		}
		delete(t.masters)
		for &l in t.layouts { delete(l.phs) }
		delete(t.layouts)
	}
	report.template = true
	// Slide size: anything but 16:9 is stretched to it.
	for el, i in pres.elements {
		if xml_name(el.ident) != "sldSz" { continue }
		cx, ok_x := parse_i64(xml_attr(pres, xml.Element_ID(i), "cx"))
		cy, ok_y := parse_i64(xml_attr(pres, xml.Element_ID(i), "cy"))
		if ok_x && ok_y && cx > 0 && cy > 0 && (cx != i64(deck.SLIDE_WIDTH_EMU) || cy != i64(deck.SLIDE_HEIGHT_EMU)) {
			t.sx, t.sy = f64(deck.SLIDE_WIDTH_EMU) / f64(cx), f64(deck.SLIDE_HEIGHT_EMU) / f64(cy)
			report.slide_cx, report.slide_cy = cx, cy
			import_report_add(report, .Slide_Size, "")
		}
		break
	}
	for el, i in pres.elements {
		if xml_name(el.ident) != "defaultTextStyle" { continue }
		t.defaults = pptx_style_list(pres, xml.Element_ID(i), &d.fonts, &Pptx_Colors{colors = deck.theme_colors(.Office_Light), cmap = deck.IDENTITY_COLOR_MAP}, nil, "")
		// Its colours and fonts come from each master instead.
		for &l in t.defaults { l.character.ink, l.character.family = 0, 0 }
		break
	}
	// Masters, in the presentation's order.
	masters: [dynamic]deck.Master
	masters.allocator = d.allocator
	keep := false
	defer if !keep { deck.free_masters(&masters, d.allocator) }
	for el in pres.elements {
		if xml_name(el.ident) != "sldMasterId" { continue }
		rid := ""
		for a in el.attribs { if strings.has_suffix(a.key, ":id") { rid = a.val } }
		part := related_part(rels, main_part, rid, "/slideMaster")
		if part == "" { continue }
		if len(masters) == deck.MAX_MASTERS {
			import_report_add(report, .Too_Many_Masters, "")
			continue
		}
		m, ok := tpl_master(&t, part, len(masters) + 1)
		if !ok { return false }
		if m.id == 0 { continue }
		t.masters[len(t.masters) - 1].at = len(masters)
		append(&masters, m)
	}
	if len(masters) == 0 { return false }
	deck.free_masters(&d.masters, d.allocator)
	d.masters = masters
	keep = true
	// The body font is the deck's default font.
	if d.masters[0].minor_font != 0 { d.fonts.default_family = d.masters[0].minor_font }
	original, count := deck.slide_order(d)
	// The first master's header and footer are the deck's.
	if master := related_part(rels, main_part, "", "/slideMaster"); master != "" {
		if doc := pptx_xml(pkg, master); doc != nil {
			defer xml.destroy(doc)
			hf: Pptx_Header_Footer
			if read_master_header_footer(doc, &hf) {
				if deck.apply_header_footer_to_all(d, d.order[0], pptx_header_footer_settings(&hf), {}).err != .None { return false }
			}
		}
	}
	slides := 0
	for el in pres.elements {
		if xml_name(el.ident) != "sldId" { continue }
		if slides == deck.MAX_SLIDES {
			import_report_add(report, .Too_Many_Slides, "")
			continue
		}
		rid: string
		for a in el.attribs { if strings.has_suffix(a.key, ":id") { rid = a.val } }
		if rid == "" { return false }
		part := related_part(rels, main_part, rid, "/slide")
		doc := pptx_xml(pkg, part)
		if doc == nil { return false }
		defer xml.destroy(doc)
		if d.count >= deck.MAX_SLIDES {
			// Room for the slides the fresh deck started with goes first.
			for id in original[:count] {
				if deck.slide_by_id(d, id) != nil { _ = deck.delete_slide(d, id, {}) }
			}
		}
		if !tpl_slide(&t, part, doc, slides + 1) { return false }
		slides += 1
	}
	if slides == 0 { return false }
	for id in original[:count] {
		if deck.slide_by_id(d, id) != nil {
			if deck.delete_slide(d, id, {}) != .None { return false }
		}
	}
	return true
}
