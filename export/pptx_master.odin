package export

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import "core:unicode/utf8"
import deck "../deck"

// Exporting a deck with its own template: the mirror of
// pptx_template.odin.
//
// Each master is written as its own slideMaster part with its own theme
// (colour scheme and heading and body fonts), its colour map, background,
// title, body and other text styles (levels 1 to 9), placeholders and art;
// each of its layouts as a slideLayout part with its name, kind, "show
// master shapes", colour map override, background, placeholders and art.
// Scheme colours stay scheme colours, so PowerPoint follows the theme.
//
// Each slide names its own layout. A slide placeholder the slide inherits
// unchanged is written with no position and an empty list style, so
// PowerPoint takes both from the layout and master; one the user moved
// keeps its position, and runs keep what they set themselves. Text that is
// not in a placeholder (text boxes and shape text) is written with the
// look VisiDeck gives it, as PowerPoint and VisiDeck style it differently.
//
// A deck still on the master every new deck starts with is written as
// before (pptx.odin): one generic master and layout, and colours as RGB.

// pptx_template_is_builtin reports whether d's template is the one a new
// or migrated deck has: a single master as deck.build_default_master
// makes it for its theme and font, with its four or seven layouts, none
// of them edited.
pptx_template_is_builtin :: proc(d: ^deck.Deck) -> bool {
	if d == nil || len(d.masters) != 1 { return false }
	// The built-in path writes 16:9 slides only.
	if w, h := deck.slide_dimensions(d); w != deck.SLIDE_WIDTH_EMU || h != deck.SLIDE_HEIGHT_EMU { return false }
	m := &d.masters[0]
	if m.theme_hint > u8(deck.Theme.Sand) || m.major_font != m.minor_font { return false }
	for extended in ([2]bool{false, true}) {
		ref, err := deck.build_default_master(deck.Theme(m.theme_hint), m.major_font, 0, nil, context.allocator, extended)
		if err != .None { return false }
		same := same_master(m, &ref)
		deck.free_master(ref, context.allocator)
		if same { return true }
	}
	return false

	same_master :: proc(a, b: ^deck.Master) -> bool {
		if !deck.name_equal(a.name, b.name) || a.colors != b.colors || a.color_map != b.color_map { return false }
		if a.background != b.background || a.title_style != b.title_style || a.body_style != b.body_style || a.other_style != b.other_style { return false }
		if len(a.art) != 0 || len(a.unknown_ext) != 0 { return false }
		if len(a.placeholders) != len(b.placeholders) || len(a.layouts) != len(b.layouts) { return false }
		for &p, i in a.placeholders {
			q := &b.placeholders[i]
			if p.kind != q.kind || p.index != q.index || p.locked != q.locked || p.rect != q.rect || p.body_props != q.body_props || p.levels != q.levels { return false }
			if p.has_prompt || len(p.unknown_ext) != 0 { return false }
		}
		for &l, i in a.layouts {
			k := &b.layouts[i]
			if !deck.name_equal(l.name, k.name) || l.kind != k.kind || l.show_master_shapes != k.show_master_shapes { return false }
			if l.has_color_map_override || l.background != k.background || len(l.art) != 0 || len(l.unknown_ext) != 0 { return false }
			if len(l.placeholders) != len(k.placeholders) { return false }
			for &p, j in l.placeholders {
				q := &k.placeholders[j]
				if p.kind != q.kind || p.index != q.index || p.locked != q.locked || p.has_rect != q.has_rect || p.body_props != q.body_props || p.levels != q.levels { return false }
				if p.has_rect && p.rect != q.rect { return false }
				if len(p.unknown_ext) != 0 { return false }
			}
		}
		return true
	}
}

// --- Colours and text styles ---

// write_scheme_clr writes a theme colour role, lightened (tint > 0) or
// darkened (tint < 0) as the luminance modifiers the importer reads back.
@(private)
write_scheme_clr :: proc(b: ^strings.Builder, role: deck.Color_Role, tint: i16, alpha: u8) {
	names := PPTX_ROLE_NAMES
	name := names[clamp(int(role), 0, 11)]
	if tint == 0 && alpha == 255 {
		fmt.sbprintf(b, `<a:schemeClr val="%s"/>`, name)
		return
	}
	fmt.sbprintf(b, `<a:schemeClr val="%s">`, name)
	t := int(tint) * 10
	if t > 0 {
		fmt.sbprintf(b, `<a:lumMod val="%d"/><a:lumOff val="%d"/>`, 100000 - t, t)
	} else if t < 0 {
		fmt.sbprintf(b, `<a:lumMod val="%d"/>`, 100000 + t)
	}
	if alpha != 255 {
		fmt.sbprintf(b, `<a:alpha val="%d"/>`, clamp(int(math.round(f64(alpha) * 100000.0 / 255.0)), 0, 100000))
	}
	strings.write_string(b, `</a:schemeClr>`)
}

// write_ink writes a run or style colour: RGB, or a theme role and tint.
@(private = "file")
write_ink :: proc(b: ^strings.Builder, ink: u32) {
	if ink >> 24 == 2 {
		write_scheme_clr(b, deck.Color_Role(ink & 0xFF), i16(u16((ink >> 8) & 0xFFFF)), 255)
	} else {
		write_srgb_clr(b, {u8(ink >> 16), u8(ink >> 8), u8(ink), 255})
	}
}

// write_character writes run properties as tag (a:rPr, a:defRPr): only
// what c sets, so anything else is inherited; a style it turns off is
// written off.
@(private)
write_character :: proc(b: ^strings.Builder, tag: string, c: deck.Character, fonts: ^deck.Font_Table, lang := false) {
	fmt.sbprintf(b, "<%s", tag)
	if lang { strings.write_string(b, ` lang="en-US"`) }
	if c.size != 0 { fmt.sbprintf(b, ` sz="%d"`, c.size) }
	mask := c.bits_mask | c.bits
	Flag :: struct { bit: u8, name, on, off: string }
	flags := [4]Flag{{deck.BOLD, "b", "1", "0"}, {deck.ITALIC, "i", "1", "0"}, {deck.UNDERLINE, "u", "sng", "none"}, {deck.STRIKETHROUGH, "strike", "sngStrike", "noStrike"}}
	for f in flags {
		if mask & f.bit != 0 { fmt.sbprintf(b, ` %s="%s"`, f.name, c.bits & f.bit != 0 ? f.on : f.off) }
	}
	if c.char_spacing != 0 { fmt.sbprintf(b, ` spc="%d"`, c.char_spacing) }
	typeface := ""
	switch c.family {
	case 0:
	case deck.FONT_SCHEME_MAJOR: typeface = "+mj-lt"
	case deck.FONT_SCHEME_MINOR: typeface = "+mn-lt"
	case: typeface = deck.font_name(fonts, c.family)
	}
	link := tag == "a:rPr" && run_has_link(c.link)
	if c.ink == 0 && c.highlight == 0 && typeface == "" && !link {
		strings.write_string(b, "/>")
		return
	}
	strings.write_string(b, ">")
	if c.ink != 0 {
		strings.write_string(b, `<a:solidFill>`)
		write_ink(b, c.ink)
		strings.write_string(b, `</a:solidFill>`)
	}
	if c.highlight != 0 {
		strings.write_string(b, `<a:highlight>`)
		write_ink(b, c.highlight)
		strings.write_string(b, `</a:highlight>`)
	}
	write_latin(b, typeface)
	if link { write_run_link(b, c.link) }
	fmt.sbprintf(b, "</%s>", tag)
}

@(private = "file")
PPTX_AUTONUM :: [deck.Bullet_Kind]string{
	.Inherit = "", .None = "", .Char = "",
	.Arabic = "arabicPeriod", .Alpha_Lower = "alphaLcPeriod", .Alpha_Upper = "alphaUcPeriod",
	.Roman_Lower = "romanLcPeriod", .Roman_Upper = "romanUcPeriod",
}

@(private = "file")
PPTX_ALIGN :: [deck.Paragraph_Align]string{.Inherit = "", .Left = "l", .Center = "ctr", .Right = "r", .Justify = "just"}

// write_paragraph_props writes a paragraph style as tag (a:lvlNpPr or
// a:pPr), with def as its default run properties; extra goes in among its
// attributes.
@(private = "file")
write_paragraph_props :: proc(b: ^strings.Builder, tag: string, ps: deck.Paragraph_Style, def: deck.Character, fonts: ^deck.Font_Table, extra := "") {
	fmt.sbprintf(b, "<%s%s", tag, extra)
	if ps.mask & deck.PARA_MARGIN_LEFT != 0 { fmt.sbprintf(b, ` marL="%d"`, ps.margin_left) }
	if ps.mask & deck.PARA_INDENT != 0 { fmt.sbprintf(b, ` indent="%d"`, ps.indent) }
	aligns := PPTX_ALIGN
	if ps.mask & deck.PARA_ALIGN != 0 && aligns[ps.align] != "" { fmt.sbprintf(b, ` algn="%s"`, aligns[ps.align]) }
	bullet := ps.mask & deck.PARA_BULLET != 0 && ps.bullet_kind != .Inherit
	if ps.mask & (deck.PARA_LINE_SPACING | deck.PARA_SPACE) == 0 && !bullet && def == {} {
		strings.write_string(b, "/>")
		return
	}
	strings.write_string(b, ">")
	if ps.mask & deck.PARA_LINE_SPACING != 0 { fmt.sbprintf(b, `<a:lnSpc><a:spcPct val="%d"/></a:lnSpc>`, int(ps.line_spacing) * 100) }
	if ps.mask & deck.PARA_SPACE != 0 {
		fmt.sbprintf(b, `<a:spcBef><a:spcPts val="%d"/></a:spcBef><a:spcAft><a:spcPts val="%d"/></a:spcAft>`, ps.space_before, ps.space_after)
	}
	if bullet {
		#partial switch ps.bullet_kind {
		case .None: strings.write_string(b, `<a:buNone/>`)
		case .Char: write_bu_char(b, ps.bullet_char)
		case:
			autonum := PPTX_AUTONUM
			fmt.sbprintf(b, `<a:buAutoNum type="%s"/>`, autonum[ps.bullet_kind])
		}
	}
	if def != {} { write_character(b, "a:defRPr", def, fonts) }
	fmt.sbprintf(b, "</%s>", tag)
}

@(private = "file")
write_bu_char :: proc(b: ^strings.Builder, r: rune) {
	bytes, n := utf8.encode_rune(r >= 0x20 ? r : '•')
	strings.write_string(b, `<a:buChar char="`)
	xml_write_escaped(b, string(bytes[:n]))
	strings.write_string(b, `"/>`)
}

// write_style_list writes levels 1 to 9 of a text style list as tag
// (p:titleStyle, a:lstStyle and so on), leaving out levels that set
// nothing.
@(private = "file")
write_style_list :: proc(b: ^strings.Builder, tag: string, list: deck.Text_Style_List, fonts: ^deck.Font_Table) {
	empty := true
	for l in list { if l != {} { empty = false } }
	if empty {
		fmt.sbprintf(b, "<%s/>", tag)
		return
	}
	fmt.sbprintf(b, "<%s>", tag)
	for l, i in list {
		if l == {} { continue }
		write_paragraph_props(b, fmt.tprintf("a:lvl%dpPr", i + 1), l.paragraph, l.character, fonts)
	}
	fmt.sbprintf(b, "</%s>", tag)
}

@(private)
write_insets :: proc(b: ^strings.Builder, insets: [4]i32) {
	fmt.sbprintf(b, ` lIns="%d" tIns="%d" rIns="%d" bIns="%d"`, insets[0], insets[1], insets[2], insets[3])
}

@(private = "file")
PPTX_ANCHOR :: [deck.Text_V_Align]string{.Inherit = "", .Top = "t", .Middle = "ctr", .Bottom = "b"}

// write_body_pr writes the anchor and insets an object sets itself.
@(private = "file")
write_body_pr :: proc(b: ^strings.Builder, bp: deck.Text_Body_Props) {
	strings.write_string(b, `<a:bodyPr`)
	if bp.has_insets { write_insets(b, bp.insets) }
	anchors := PPTX_ANCHOR
	if anchors[bp.valign] != "" { fmt.sbprintf(b, ` anchor="%s"`, anchors[bp.valign]) }
	strings.write_string(b, `/>`)
}

@(private = "file")
write_color_map :: proc(b: ^strings.Builder, tag: string, cmap: [12]deck.Scheme_Slot) {
	roles, slots := PPTX_ROLE_NAMES, PPTX_SLOT_NAMES
	fmt.sbprintf(b, "<%s", tag)
	for slot, role in cmap { fmt.sbprintf(b, ` %s="%s"`, roles[role], slots[clamp(int(slot), 0, 11)]) }
	strings.write_string(b, "/>")
}

// --- The package being written ---

@(private = "file")
Tpl_Out :: struct {
	d:        ^deck.Deck,
	media:    [dynamic]PPTX_Media,
	has_png:  bool,
	has_jpg:  bool,
	part:     [dynamic]PPTX_Slide_Media, // the pictures of the part being written
	next_rid: int,
	today:    deck.Calendar_Date,
	hf:       bool, // the deck shows dates, footers or slide numbers
}

// add_media puts a picture in the package once.
@(private = "file")
add_media :: proc(o: ^Tpl_Out, hash: deck.Image_Hash, allocator := context.allocator) -> Error {
	if _, seen := find_pptx_media(o.media[:], hash); seen { return .None }
	pic := deck.picture_by_hash(o.d, hash)
	if pic == nil || len(pic.bytes) == 0 { return .None }
	if !deck.verify_picture(pic) { return .Invalid_Picture }
	is_png := pic.bytes[0] == 0x89
	ext := is_png ? "png" : "jpg"
	if is_png { o.has_png = true } else { o.has_jpg = true }
	num := len(o.media) + 1
	append(&o.media, PPTX_Media{
		hash     = hash,
		target   = fmt.aprintf("media/image%d.%s", num, ext, allocator = allocator),
		zip_path = fmt.aprintf("ppt/media/image%d.%s", num, ext, allocator = allocator),
		bytes    = pic.bytes,
		is_png   = is_png,
	})
	return .None
}

@(private = "file")
add_art_media :: proc(o: ^Tpl_Out, art: []deck.Art_Object, allocator := context.allocator) -> Error {
	for a in art {
		if a.kind == .Shape && a.shape.kind == .Picture { add_media(o, a.shape.image, allocator) or_return }
	}
	return .None
}

// begin_part starts a part whose own relationships take rId1 ..
// rId(first-1); its pictures follow.
@(private = "file")
begin_part :: proc(o: ^Tpl_Out, first: int) {
	clear(&o.part)
	o.next_rid = first
}

// part_picture is a picture's rId in the part being written, added to the
// part's relationships when it is new; 0 when the package lacks it.
@(private = "file")
part_picture :: proc(o: ^Tpl_Out, hash: deck.Image_Hash) -> int {
	midx, found := find_pptx_media(o.media[:], hash)
	if !found { return 0 }
	for sm in o.part { if sm.media_idx == midx { return sm.rid } }
	rid := o.next_rid
	o.next_rid += 1
	append(&o.part, PPTX_Slide_Media{media_idx = midx, rid = rid})
	return rid
}

@(private = "file")
write_image_rels :: proc(b: ^strings.Builder, o: ^Tpl_Out) {
	for sm in o.part {
		fmt.sbprintf(b, `  <Relationship Id="rId%d" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="../%s"/>` + "\n", sm.rid, o.media[sm.media_idx].target)
	}
}

@(private = "file")
REL :: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
@(private = "file")
XML_HEAD :: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` + "\n"
@(private = "file")
RELS_HEAD :: XML_HEAD + `<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">` + "\n"
@(private = "file")
NAMESPACES :: `xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"`
@(private = "file")
TREE_HEAD :: `    <p:spTree>` + "\n" +
	`      <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>` + "\n" +
	`      <p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>` + "\n"

// --- Backgrounds, art and placeholders ---

// write_background writes a p:bg: a picture that fills the slide (cropped)
// or fits in it (inset), or a colour. A picture the package cannot place
// is written as the colour it lies on.
@(private = "file")
write_background :: proc(o: ^Tpl_Out, b: ^strings.Builder, p: Pptx_Paint, bg: deck.Background) {
	strings.write_string(b, `<p:bg><p:bgPr>`)
	placed := false
	if bg.kind == .Picture {
		if pic := deck.picture_by_hash(o.d, bg.image); pic != nil {
			sw, sh := deck.slide_dimensions(o.d)
			if w, h, sized := deck.picture_size_from_header(pic.bytes); sized {
				if rect, ok := deck.background_picture_rect(bg.fit, w, h, sw, sh); ok {
					if rid := part_picture(o, bg.image); rid != 0 {
						write_picture_fill(b, rid, bg.fit, rect, sw, sh)
						placed = true
					}
				}
			}
		}
	}
	if !placed {
		strings.write_string(b, `<a:solidFill>`)
		write_paint_color(b, p, bg.color)
		strings.write_string(b, `</a:solidFill>`)
	}
	strings.write_string(b, `<a:effectLst/></p:bgPr></p:bg>`)
}

@(private = "file")
write_picture_fill :: proc(b: ^strings.Builder, rid: int, fit: deck.Background_Fit, rect: deck.Box_Rect, sw, sh: i32) {
	fmt.sbprintf(b, `<a:blipFill dpi="0" rotWithShape="1"><a:blip r:embed="rId%d"/>`, rid)
	if fit == .Fill {
		c := picture_src_rect(rect, deck.visible_picture_rect(rect, sw, sh))
		fmt.sbprintf(b, `<a:srcRect l="%d" t="%d" r="%d" b="%d"/><a:stretch><a:fillRect/></a:stretch>`, c[0], c[1], c[2], c[3])
	} else {
		part :: proc(n, whole: i32) -> i64 { return (i64(n) * 100000 + i64(whole) / 2) / i64(whole) }
		fmt.sbprintf(b, `<a:srcRect/><a:stretch><a:fillRect l="%d" t="%d" r="%d" b="%d"/></a:stretch>`,
			part(rect.x, sw), part(rect.y, sh), part(sw - rect.x - rect.width, sw), part(sh - rect.y - rect.height, sh))
	}
	strings.write_string(b, `</a:blipFill>`)
}

// write_text_box writes a text box with the look VisiDeck gives its text
// (its own size, else its master's other style) as its list style.
@(private = "file")
write_text_box :: proc(b: ^strings.Builder, p: Pptx_Paint, box: ^deck.Text_Box, id: int) {
	strings.write_string(b, `      <p:sp><p:nvSpPr>`)
	write_cnvpr(b, id, box.name, box.hidden, "Text Box", id - 1)
	if box.locked {
		strings.write_string(b, `<p:cNvSpPr txBox="1"><a:spLocks noMove="1" noResize="1"/></p:cNvSpPr>`)
	} else {
		strings.write_string(b, `<p:cNvSpPr txBox="1"/>`)
	}
	strings.write_string(b, `<p:nvPr/></p:nvSpPr><p:spPr>`)
	r := box.field.rect
	write_xfrm(b, {i64(r.x), i64(r.y), i64(r.width), i64(r.height)}, box.transform)
	strings.write_string(b, `<a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:noFill/></p:spPr><p:txBody><a:bodyPr wrap="square"`)
	// VisiDeck sets a text box's text at its edges unless it has insets.
	write_insets(b, box.body_props.has_insets ? box.body_props.insets : {})
	anchors := PPTX_ANCHOR
	if anchors[box.body_props.valign] != "" { fmt.sbprintf(b, ` anchor="%s"`, anchors[box.body_props.valign]) }
	strings.write_string(b, ` rtlCol="0"/>`)
	look := deck.resolve_character_in(p.d, p.m, p.l, 0, {}, default_size = box.default_size)
	write_field_paragraphs(b, &box.field, int(look.size != 0 ? look.size : 2200), look.color, &p.d.fonts, exact = true, font = look.family)
	strings.write_string(b, `</p:txBody></p:sp>` + "\n")
}

// write_art writes a master's or layout's art, back to front, from shape
// ID id^ on.
@(private = "file")
write_art :: proc(o: ^Tpl_Out, b: ^strings.Builder, p: Pptx_Paint, art: []deck.Art_Object, id: ^int) {
	for &a in art {
		switch a.kind {
		case .Shape:
			if a.shape.kind == .Picture { _ = part_picture(o, a.shape.image) }
			write_slide_shapes(p, b, ([^]deck.Shape)(&a.shape)[:1], o.media[:], o.part[:], id^ - 4)
		case .Text_Box:
			write_text_box(b, p, &a.box, id^)
		}
		id^ += 1
	}
}

@(private = "file")
PH_TYPES :: [deck.Placeholder_Type]string{.Title = "title", .Body = "body", .Subtitle = "subTitle", .Object = "obj", .Picture = "pic", .Date = "dt", .Footer = "ftr", .Slide_Number = "sldNum"}
@(private = "file")
PH_NAMES :: [deck.Placeholder_Type]string{.Title = "Title", .Body = "Text Placeholder", .Subtitle = "Subtitle", .Object = "Content Placeholder", .Picture = "Picture Placeholder", .Date = "Date Placeholder", .Footer = "Footer Placeholder", .Slide_Number = "Slide Number Placeholder"}

// write_ph_head writes a placeholder's p:sp and p:nvSpPr: its type, and its
// index when that is not 0 (a placeholder without one matches by type).
@(private = "file")
write_ph_head :: proc(b: ^strings.Builder, id: int, kind: deck.Placeholder_Type, index: u32, locked: bool, name: deck.Name_Text = {}, hidden := false) {
	types, names := PH_TYPES, PH_NAMES
	strings.write_string(b, `      <p:sp><p:nvSpPr>`)
	write_cnvpr(b, id, name, hidden, names[kind], id - 1)
	fmt.sbprintf(b, `<p:cNvSpPr><a:spLocks noGrp="1"%s/></p:cNvSpPr><p:nvPr><p:ph type="%s"`, lock_attrs(locked), types[kind])
	if index != 0 { fmt.sbprintf(b, ` idx="%d"`, index) }
	strings.write_string(b, `/></p:nvPr></p:nvSpPr>`)
}

// write_template_ph writes a master's (has_rect always) or layout's
// placeholder: its place when it has its own, its anchor and insets, its
// list style, and the deck's date, footer or slide number on a master.
@(private = "file")
write_template_ph :: proc(o: ^Tpl_Out, b: ^strings.Builder, id: int, kind: deck.Placeholder_Type, index: u32, locked, has_rect: bool, rect: deck.Box_Rect, body: deck.Text_Body_Props, levels: deck.Text_Style_List, prompt: []u8, on_master: bool) {
	write_ph_head(b, id, kind, index, locked)
	if has_rect {
		strings.write_string(b, `<p:spPr>`)
		write_xfrm(b, {i64(rect.x), i64(rect.y), i64(rect.width), i64(rect.height)})
		strings.write_string(b, `</p:spPr>`)
	} else {
		strings.write_string(b, `<p:spPr/>`)
	}
	strings.write_string(b, `<p:txBody>`)
	// A master placeholder that leaves its anchor to the engine is drawn at
	// the top; say so, as applications differ where a title goes.
	own := body
	if on_master && own.valign == .Inherit { own.valign = .Top }
	write_body_pr(b, own)
	write_style_list(b, "a:lstStyle", levels, &o.d.fonts)
	if on_master && o.hf && pptx_hf_slot(kind) >= 0 {
		write_master_hf_paragraph(b, o.d, kind, o.today)
	} else if len(prompt) > 0 {
		rest := string(prompt)
		for line in strings.split_lines_iterator(&rest) {
			strings.write_string(b, `<a:p><a:r><a:rPr lang="en-US"/><a:t>`)
			xml_write_escaped(b, line)
			strings.write_string(b, `</a:t></a:r></a:p>`)
		}
	} else {
		strings.write_string(b, `<a:p><a:endParaRPr lang="en-US"/></a:p>`)
	}
	strings.write_string(b, `</p:txBody></p:sp>` + "\n")
}

// --- Parts ---

@(private = "file")
build_theme :: proc(b: ^strings.Builder, d: ^deck.Deck, m: ^deck.Master) {
	strings.builder_reset(b)
	name := deck.name_string(&m.name)
	strings.write_string(b, XML_HEAD)
	strings.write_string(b, `<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="`)
	xml_write_escaped(b, name)
	strings.write_string(b, `">` + "\n" + `  <a:themeElements>` + "\n" + `    <a:clrScheme name="`)
	xml_write_escaped(b, name)
	strings.write_string(b, `">` + "\n")
	slots := PPTX_SLOT_NAMES
	for c, i in m.colors {
		fmt.sbprintf(b, `      <a:%s>`, slots[i])
		write_srgb_clr(b, {c.r, c.g, c.b, 255})
		fmt.sbprintf(b, `</a:%s>` + "\n", slots[i])
	}
	strings.write_string(b, `    </a:clrScheme>` + "\n" + `    <a:fontScheme name="`)
	xml_write_escaped(b, name)
	strings.write_string(b, `">` + "\n")
	for which in ([2]u8{deck.FONT_SCHEME_MAJOR, deck.FONT_SCHEME_MINOR}) {
		tag := which == deck.FONT_SCHEME_MAJOR ? "majorFont" : "minorFont"
		face, _ := deck.resolve_font_family(d, m, which)
		if face == "" { face = "Liberation Sans" }
		fmt.sbprintf(b, `      <a:%s><a:latin typeface="`, tag)
		xml_write_escaped(b, face)
		fmt.sbprintf(b, `"/><a:ea typeface=""/><a:cs typeface=""/></a:%s>` + "\n", tag)
	}
	strings.write_string(b, `    </a:fontScheme>` + "\n")
	strings.write_string(b, PPTX_FMT_SCHEME)
	strings.write_string(b, `  </a:themeElements>` + "\n" + `</a:theme>` + "\n")
}

@(private = "file")
PPTX_FMT_SCHEME :: `    <a:fmtScheme name="VisiDeck">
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
`

// build_master writes master m (its layouts' IDs first_layout_id on, as
// rId1 ..) into b and its relationships into rels.
@(private = "file")
build_master :: proc(o: ^Tpl_Out, b, rels: ^strings.Builder, m: ^deck.Master, number, first_layout, first_layout_id: int) {
	d := o.d
	p := Pptx_Paint{d = d, m = m, scheme = true}
	layouts := len(m.layouts)
	begin_part(o, layouts + 2)
	strings.builder_reset(b)
	strings.write_string(b, XML_HEAD)
	strings.write_string(b, `<p:sldMaster ` + NAMESPACES + `>` + "\n" + `  <p:cSld>`)
	write_background(o, b, p, m.background)
	strings.write_string(b, "\n" + TREE_HEAD)
	id := 2
	write_art(o, b, p, m.art[:], &id)
	has: [3]bool
	for &ph in m.placeholders {
		if slot := pptx_hf_slot(ph.kind); slot >= 0 { has[slot] = true }
		write_template_ph(o, b, id, ph.kind, ph.index, ph.locked, true, ph.rect, ph.body_props, ph.levels, ph.has_prompt ? ph.prompt_text : nil, true)
		id += 1
	}
	// A deck that shows dates, footers or slide numbers needs each on the
	// master, where PowerPoint keeps the text new slides take.
	if o.hf {
		kinds := [3]deck.Placeholder_Type{.Date, .Footer, .Slide_Number}
		for kind, slot in kinds {
			if has[slot] { continue }
			write_master_hf_placeholder(b, d, id, slot, deck.layout_placeholder_rect(m, nil, kind, 0), o.today)
			id += 1
		}
	}
	strings.write_string(b, `    </p:spTree>` + "\n" + `  </p:cSld>` + "\n  ")
	write_color_map(b, "p:clrMap", m.color_map)
	strings.write_string(b, "\n" + `  <p:sldLayoutIdLst>`)
	for j in 0 ..< layouts { fmt.sbprintf(b, `<p:sldLayoutId id="%d" r:id="rId%d"/>`, first_layout_id + j, j + 1) }
	strings.write_string(b, `</p:sldLayoutIdLst>` + "\n")
	if o.hf { write_master_hf(b, d) }
	strings.write_string(b, `  <p:txStyles>`)
	write_style_list(b, "p:titleStyle", m.title_style, &d.fonts)
	write_style_list(b, "p:bodyStyle", m.body_style, &d.fonts)
	write_style_list(b, "p:otherStyle", m.other_style, &d.fonts)
	strings.write_string(b, `</p:txStyles>` + "\n" + `</p:sldMaster>` + "\n")

	strings.builder_reset(rels)
	strings.write_string(rels, RELS_HEAD)
	for j in 0 ..< layouts {
		fmt.sbprintf(rels, `  <Relationship Id="rId%d" Type="` + REL + `slideLayout" Target="../slideLayouts/slideLayout%d.xml"/>` + "\n", j + 1, first_layout + j)
	}
	fmt.sbprintf(rels, `  <Relationship Id="rId%d" Type="` + REL + `theme" Target="../theme/theme%d.xml"/>` + "\n", layouts + 1, number)
	write_image_rels(rels, o)
	strings.write_string(rels, `</Relationships>` + "\n")
}

@(private = "file")
LAYOUT_TYPE_NAMES :: [?]struct { kind: deck.Layout_Kind, type: string }{
	{.Title_and_Content, "obj"}, {.Title_Slide, "title"}, {.Section_Header, "secHead"}, {.Blank, "blank"},
	{.Two_Content, "twoObj"}, {.Comparison, "twoTxTwoObj"}, {.Title_Only, "titleOnly"}, {.Picture_With_Caption, "picTx"},
}

@(private = "file")
build_layout :: proc(o: ^Tpl_Out, b, rels: ^strings.Builder, m: ^deck.Master, l: ^deck.Layout, master_number: int) {
	d := o.d
	p := Pptx_Paint{d = d, m = m, l = l, scheme = true}
	begin_part(o, 2)
	type := "cust"
	for entry in LAYOUT_TYPE_NAMES { if entry.kind == l.kind { type = entry.type } }
	strings.builder_reset(b)
	strings.write_string(b, XML_HEAD)
	fmt.sbprintf(b, `<p:sldLayout ` + NAMESPACES + ` type="%s" preserve="1"%s>` + "\n", type, l.show_master_shapes ? "" : ` showMasterSp="0"`)
	strings.write_string(b, `  <p:cSld name="`)
	xml_write_escaped(b, deck.name_string(&l.name))
	strings.write_string(b, `">`)
	if l.background.kind != .Inherit { write_background(o, b, p, l.background) }
	strings.write_string(b, "\n" + TREE_HEAD)
	id := 2
	write_art(o, b, p, l.art[:], &id)
	for &ph in l.placeholders {
		write_template_ph(o, b, id, ph.kind, ph.index, ph.locked, ph.has_rect, ph.rect, ph.body_props, ph.levels, nil, false)
		id += 1
	}
	strings.write_string(b, `    </p:spTree>` + "\n" + `  </p:cSld>` + "\n")
	if l.has_color_map_override {
		strings.write_string(b, `  <p:clrMapOvr>`)
		write_color_map(b, "a:overrideClrMapping", l.color_map_override)
		strings.write_string(b, `</p:clrMapOvr>` + "\n")
	} else {
		strings.write_string(b, `  <p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>` + "\n")
	}
	strings.write_string(b, `</p:sldLayout>` + "\n")

	strings.builder_reset(rels)
	strings.write_string(rels, RELS_HEAD)
	fmt.sbprintf(rels, `  <Relationship Id="rId1" Type="` + REL + `slideMaster" Target="../slideMasters/slideMaster%d.xml"/>` + "\n", master_number)
	write_image_rels(rels, o)
	strings.write_string(rels, `</Relationships>` + "\n")
}

// write_slide_placeholder writes a slide's placeholder: no place of its
// own when it inherits one, its own anchor and insets, an empty list style
// so its text takes its layout's and master's, and runs with only what
// they set.
@(private = "file")
write_slide_placeholder :: proc(b: ^strings.Builder, d: ^deck.Deck, s: ^deck.Slide, ph: ^deck.Slide_Placeholder, id: int) {
	write_ph_head(b, id, ph.kind, ph.index, ph.locked, ph.name, ph.hidden)
	if ph.has_rect {
		strings.write_string(b, `<p:spPr>`)
		r := ph.field.rect
		write_xfrm(b, {i64(r.x), i64(r.y), i64(r.width), i64(r.height)})
		strings.write_string(b, `</p:spPr>`)
	} else {
		strings.write_string(b, `<p:spPr/>`)
	}
	strings.write_string(b, `<p:txBody>`)
	write_body_pr(b, ph.body_props)
	strings.write_string(b, `<a:lstStyle/>`)
	field := &ph.field
	text := string(field.text)
	// Bullets are '• ' in the text, indented two spaces a level.
	bullets := ph.kind != .Title
	start, paragraph := 0, 0
	for {
		end := start
		for end < len(text) && text[end] != '\n' && text[end] != '\r' { end += 1 }
		own := deck.paragraph_style_at(field.format, paragraph)
		level, prefix, bullet := 0, 0, false
		if bullets { level, prefix, _, bullet = deck.list_item(text[start:end], deck.is_numbered(own)) }
		level = min(level, deck.MAX_TEXT_LEVELS - 1)
		inherited := deck.resolve_paragraph_style(d, s, u8(level), {}, is_placeholder = true, ph_kind = ph.kind, ph_index = ph.index)
		shows := inherited.bullet_kind != .None
		ps := deck.Paragraph_Style{mask = own.mask & (deck.PARA_ALIGN | deck.PARA_LINE_SPACING | deck.PARA_SPACE)}
		ps.align, ps.line_spacing, ps.space_before, ps.space_after = own.align, own.line_spacing, own.space_before, own.space_after
		extra := bullet && level > 0 ? fmt.tprintf(` lvl="%d"`, level) : ""
		numbered := bullet && deck.is_numbered(own)
		if numbered {
			// The number is PowerPoint's to count; the text keeps only the item.
			ps.mask |= deck.PARA_BULLET
			ps.bullet_kind = own.bullet_kind
			if !shows {
				ps.mask |= deck.PARA_MARGIN_LEFT | deck.PARA_INDENT
				ps.margin_left = i32(PPTX_BULLET_BASE_MARL + i64(level) * PPTX_BULLET_STEP_MARL)
				ps.indent = i32(PPTX_BULLET_INDENT)
			}
		} else if bullet && shows && inherited.bullet_kind != .Char {
			// A bullet where its style numbers.
			ps.mask |= deck.PARA_BULLET
			ps.bullet_kind, ps.bullet_char = .Char, '•'
		} else if bullet && !shows {
			// A bullet its style does not have.
			ps.mask |= deck.PARA_BULLET | deck.PARA_MARGIN_LEFT | deck.PARA_INDENT
			ps.bullet_kind, ps.bullet_char = .Char, '•'
			ps.margin_left = i32(PPTX_BULLET_BASE_MARL + i64(level) * PPTX_BULLET_STEP_MARL)
			ps.indent = i32(PPTX_BULLET_INDENT)
		} else if !bullet && bullets && shows {
			// No bullet where its style has one.
			ps.mask |= deck.PARA_BULLET | deck.PARA_MARGIN_LEFT | deck.PARA_INDENT
			ps.bullet_kind = .None
		}
		strings.write_string(b, `<a:p>`)
		if ps.mask != 0 || extra != "" { write_paragraph_props(b, "a:pPr", ps, {}, &d.fonts, extra) }
		at := start + (bullet ? prefix : 0)
		if at == end { strings.write_string(b, `<a:endParaRPr lang="en-US"/>`) }
		for at < end {
			style, next := deck.character_segment(field.format, at, end)
			strings.write_string(b, `<a:r>`)
			write_character(b, "a:rPr", style, &d.fonts, lang = true)
			strings.write_string(b, `<a:t>`)
			xml_write_escaped(b, text[at:next])
			strings.write_string(b, `</a:t></a:r>`)
			at = next
		}
		strings.write_string(b, `</a:p>`)
		if end == len(text) { break }
		start = end + 1
		if text[end] == '\r' && start < len(text) && text[start] == '\n' { start += 1 }
		paragraph += 1
	}
	strings.write_string(b, `</p:txBody></p:sp>` + "\n")
}

@(private = "file")
build_slide :: proc(o: ^Tpl_Out, b, rels: ^strings.Builder, s: ^deck.Slide, slide_num, layout_num: int) {
	d := o.d
	p := slide_paint(d, s, scheme = true)
	links := make([dynamic]string, context.temp_allocator)
	pptx_links_out_begin(&links)
	defer pptx_links_out_end()
	begin_part(o, 3)
	strings.builder_reset(b)
	strings.write_string(b, XML_HEAD)
	strings.write_string(b, `<p:sld ` + NAMESPACES)
	// A hidden slide stays in the file, marked so a show skips it.
	if s.hidden { strings.write_string(b, ` show="0"`) }
	if !s.show_master_shapes { strings.write_string(b, ` showMasterSp="0"`) }
	strings.write_string(b, ">\n  <p:cSld>")
	// Only a background of the slide's own; else its layout's or master's.
	if s.background.kind != .Inherit { write_background(o, b, p, s.background) }
	strings.write_string(b, "\n" + TREE_HEAD)
	// The date, footer and slide number sit beneath the slide's own content.
	write_slide_header_footer(b, d, s, 2, o.today)
	id := 5
	groups := Pptx_Groups{next_id = 5 + deck.layer_count(s)}
	for at in 0 ..< deck.layer_count(s) {
		lid := deck.layer_id(s, at)
		if !deck.layer_visible(s, lid) { continue }
		pptx_groups_enter(b, d, s, &groups, lid)
		if ph := deck.placeholder_by_id(s, lid); ph != nil {
			write_slide_placeholder(b, d, s, ph, id)
		} else if box := deck.text_box(s, lid); box != nil {
			if box.live { write_text_box(b, p, box, id) }
		} else {
			for &sh, i in s.shapes {
				if sh.id != lid { continue }
				if sh.kind == .Picture { _ = part_picture(o, sh.image) }
				write_slide_shapes(p, b, s.shapes[i:i + 1], o.media[:], o.part[:], id - 4)
				break
			}
		}
		id += 1
	}
	pptx_groups_close(b, &groups)
	strings.write_string(b, `    </p:spTree>` + "\n" + `  </p:cSld>` + "\n")
	strings.write_string(b, `  <p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>` + "\n" + `</p:sld>` + "\n")

	strings.builder_reset(rels)
	strings.write_string(rels, RELS_HEAD)
	fmt.sbprintf(rels, `  <Relationship Id="rId1" Type="` + REL + `slideLayout" Target="../slideLayouts/slideLayout%d.xml"/>` + "\n", layout_num)
	fmt.sbprintf(rels, `  <Relationship Id="rId2" Type="` + REL + `notesSlide" Target="../notesSlides/notesSlide%d.xml"/>` + "\n", slide_num)
	write_image_rels(rels, o)
	write_hyperlink_rels(rels, links[:])
	strings.write_string(rels, `</Relationships>` + "\n")
}

// export_pptx_template builds the package for a deck with its own
// template: a theme and master per master, a layout part per layout.
@(private)
export_pptx_template :: proc(d: ^deck.Deck, allocator: mem.Allocator, today: deck.Calendar_Date) -> (data: []u8, err: Error) {
	order, count := deck.slide_order(d)
	o := Tpl_Out{d = d, today = today, hf = deck.deck_uses_header_footer(d)}
	o.media.allocator, o.part.allocator = allocator, allocator
	defer {
		for m in o.media {
			delete(m.target, allocator)
			delete(m.zip_path, allocator)
		}
		delete(o.media)
		delete(o.part)
	}
	// Every picture, in the order the parts use them.
	for &m in d.masters {
		if m.background.kind == .Picture { add_media(&o, m.background.image, allocator) or_return }
		add_art_media(&o, m.art[:], allocator) or_return
		for &l in m.layouts {
			if l.background.kind == .Picture { add_media(&o, l.background.image, allocator) or_return }
			add_art_media(&o, l.art[:], allocator) or_return
		}
	}
	for slide_id in order[:count] {
		s := deck.slide_by_id(d, slide_id)
		if s == nil { continue }
		if s.background.kind == .Picture { add_media(&o, s.background.image, allocator) or_return }
		for sh in s.shapes {
			if sh.kind == .Picture { add_media(&o, sh.image, allocator) or_return }
		}
	}

	// Masters and layouts share one ID sequence, each master then its
	// layouts; layout parts are numbered across the deck.
	master_ids := make([]int, len(d.masters), allocator)
	defer delete(master_ids, allocator)
	layouts := 0
	next_id := PPTX_FIRST_MASTER_ID
	for &m, i in d.masters {
		master_ids[i] = next_id
		next_id += 1 + len(m.layouts)
		layouts += len(m.layouts)
	}

	z: Zip_Writer
	zip_init(&z, allocator)
	defer zip_destroy(&z)
	xml := strings.builder_make(0, 4096, allocator)
	defer strings.builder_destroy(&xml)
	rels := strings.builder_make(0, 1024, allocator)
	defer strings.builder_destroy(&rels)
	path_buf: [64]u8

	build_content_types(&xml, count, o.has_png, o.has_jpg, len(d.masters), layouts)
	zip_add_string(&z, "[Content_Types].xml", strings.to_string(xml))
	zip_add_string(&z, "_rels/.rels", PPTX_ROOT_RELS)
	sw, sh := deck.slide_dimensions(d)
	build_presentation_xml(&xml, count, master_ids, {sw, sh})
	zip_add_string(&z, "ppt/presentation.xml", strings.to_string(xml))
	build_presentation_rels(&xml, count, len(d.masters))
	zip_add_string(&z, "ppt/_rels/presentation.xml.rels", strings.to_string(xml))

	first_layout := 1
	for &m, i in d.masters {
		build_theme(&xml, d, &m)
		zip_add_string(&z, fmt.bprintf(path_buf[:], "ppt/theme/theme%d.xml", i + 1), strings.to_string(xml))
		build_master(&o, &xml, &rels, &m, i + 1, first_layout, master_ids[i] + 1)
		zip_add_string(&z, fmt.bprintf(path_buf[:], "ppt/slideMasters/slideMaster%d.xml", i + 1), strings.to_string(xml))
		zip_add_string(&z, fmt.bprintf(path_buf[:], "ppt/slideMasters/_rels/slideMaster%d.xml.rels", i + 1), strings.to_string(rels))
		for &l, j in m.layouts {
			build_layout(&o, &xml, &rels, &m, &l, i + 1)
			zip_add_string(&z, fmt.bprintf(path_buf[:], "ppt/slideLayouts/slideLayout%d.xml", first_layout + j), strings.to_string(xml))
			zip_add_string(&z, fmt.bprintf(path_buf[:], "ppt/slideLayouts/_rels/slideLayout%d.xml.rels", first_layout + j), strings.to_string(rels))
		}
		first_layout += len(m.layouts)
	}

	zip_add_string(&z, "ppt/notesMasters/notesMaster1.xml", PPTX_NOTES_MASTER_XML)
	zip_add_string(&z, "ppt/notesMasters/_rels/notesMaster1.xml.rels", PPTX_NOTES_MASTER_RELS)
	for m in o.media { zip_add_stored(&z, m.zip_path, m.bytes) }

	for slide_id, i in order[:count] {
		s := deck.slide_by_id(d, slide_id)
		if s == nil { continue }
		// The slide's layout part: its number across the deck.
		layout_num, at := 1, 1
		found: for &m in d.masters {
			for &l in m.layouts {
				if l.id == s.layout_id { layout_num = at; break found }
				at += 1
			}
		}
		build_slide(&o, &xml, &rels, s, i + 1, layout_num)
		zip_add_string(&z, fmt.bprintf(path_buf[:], "ppt/slides/slide%d.xml", i + 1), strings.to_string(xml))
		zip_add_string(&z, fmt.bprintf(path_buf[:], "ppt/slides/_rels/slide%d.xml.rels", i + 1), strings.to_string(rels))
		build_notes_slide_xml(&xml, &s.notes, &d.fonts)
		zip_add_string(&z, fmt.bprintf(path_buf[:], "ppt/notesSlides/notesSlide%d.xml", i + 1), strings.to_string(xml))
		build_notes_slide_rels(&xml, i + 1)
		zip_add_string(&z, fmt.bprintf(path_buf[:], "ppt/notesSlides/_rels/notesSlide%d.xml.rels", i + 1), strings.to_string(xml))
	}
	out, written := zip_finish(&z)
	if !written { return nil, .Write_Failed }
	return out, .None
}
