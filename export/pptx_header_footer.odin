package export

import "core:encoding/xml"
import "core:fmt"
import "core:strings"
import deck "../deck"

// Headers and footers in PowerPoint files. A deck with none writes exactly
// what it did before. A deck with some writes:
//
//  - on the master, date, footer and slide number placeholders holding the
//    deck's own settings, and <p:hf> saying which of them new slides show,
//    with "Don't show on title slide" kept in a VisiDeck extension;
//  - on each slide, a dt, ftr or sldNum placeholder for each item the slide
//    shows. The slide number is a slidenum field and a date that updates
//    by itself a datetime field, so PowerPoint keeps them current.
//
// Reading one back takes the master's as the deck's settings, and gives a
// slide settings of its own only where what it shows differs from them.

PPTX_HF_EXT_URI :: "{8F3E6A52-5649-5349-4445-434B48460001}"
PPTX_HF_NAMESPACE :: "urn:visideck:header-footer"
@(private = "file")
PPTX_SLIDENUM_FIELD_ID :: "{B6F15528-21DE-4FAA-801E-634DDDAF4B2B}"
@(private = "file")
PPTX_DATETIME_FIELD_ID :: "{8F3E6A52-5649-4B31-9E5D-44415445AAAA}"

PPTX_HF_INDEX :: [3]int{10, 11, 12}
@(private = "file")
PPTX_DATE_FORMAT_NAMES :: [deck.Date_Format]string{.ISO = "iso", .Long = "long", .Short_US = "short_us", .Short_EU = "short_eu", .Month_Year = "month_year"}
@(private = "file")
PPTX_HF_TYPES :: [3]string{"dt", "ftr", "sldNum"}
@(private = "file")
PPTX_HF_NAMES :: [3]string{"Date Placeholder", "Footer Placeholder", "Slide Number Placeholder"}
@(private = "file")
PPTX_HF_KINDS :: [3]deck.Placeholder_Type{.Date, .Footer, .Slide_Number}

// Each date format as a PowerPoint date field type and language.
@(private = "file")
Pptx_Date_Field :: struct { type, lang: string }
@(private = "file")
PPTX_DATE_FIELDS :: [deck.Date_Format]Pptx_Date_Field{
	.ISO        = {"datetime1", "sv-SE"},
	.Long       = {"datetime4", "en-US"},
	.Short_US   = {"datetime1", "en-US"},
	.Short_EU   = {"datetime1", "en-GB"},
	.Month_Year = {"datetime6", "en-US"},
}

@(private = "file")
pptx_date_format :: proc(type, lang: string) -> deck.Date_Format {
	switch type {
	case "datetime1":
		switch lang {
		case "sv-SE": return .ISO
		case "en-GB": return .Short_EU
		}
		return .Short_US
	case "datetime2", "datetime3", "datetime4": return .Long
	case "datetime6", "datetime7": return .Month_Year
	}
	return .Short_US
}

@(private = "file")
write_hf_paragraph :: proc(b: ^strings.Builder, kind: deck.Placeholder_Type, hf: deck.Resolved_Header_Footer, today: deck.Calendar_Date, item: ^deck.Header_Footer_Item) {
	strings.write_string(b, `<a:p>`)
	if item != nil {
		#partial switch item.align {
		case .Left: strings.write_string(b, `<a:pPr algn="l"/>`)
		case .Center: strings.write_string(b, `<a:pPr algn="ctr"/>`)
		case .Right: strings.write_string(b, `<a:pPr algn="r"/>`)
		}
	}
	run_props :: proc(b: ^strings.Builder, lang: string, item: ^deck.Header_Footer_Item) {
		if item == nil {
			fmt.sbprintf(b, `<a:rPr lang="%s"/>`, lang)
			return
		}
		fmt.sbprintf(b, `<a:rPr lang="%s" sz="%d"><a:solidFill>`, lang, item.size)
		write_srgb_clr(b, item.color)
		strings.write_string(b, `</a:solidFill>`)
		write_latin(b, item.family)
		strings.write_string(b, `</a:rPr>`)
	}
	buf: [48]u8
	switch kind {
	case .Date:
		if hf.date_auto {
			fields := PPTX_DATE_FIELDS
			field := fields[hf.date_format]
			fmt.sbprintf(b, `<a:fld id="%s" type="%s">`, PPTX_DATETIME_FIELD_ID, field.type)
			run_props(b, field.lang, item)
			strings.write_string(b, `<a:t>`)
			xml_write_escaped(b, deck.format_date(buf[:], today, hf.date_format))
			strings.write_string(b, `</a:t></a:fld>`)
		} else if len(hf.date_text) > 0 {
			strings.write_string(b, `<a:r>`)
			run_props(b, "en-US", item)
			strings.write_string(b, `<a:t>`)
			xml_write_escaped(b, hf.date_text)
			strings.write_string(b, `</a:t></a:r>`)
		}
	case .Footer:
		if len(hf.footer_text) > 0 {
			strings.write_string(b, `<a:r>`)
			run_props(b, "en-US", item)
			strings.write_string(b, `<a:t>`)
			xml_write_escaped(b, hf.footer_text)
			strings.write_string(b, `</a:t></a:r>`)
		}
	case .Slide_Number:
		fmt.sbprintf(b, `<a:fld id="%s" type="slidenum">`, PPTX_SLIDENUM_FIELD_ID)
		run_props(b, "en-US", item)
		if hf.slide_number > 0 {
			fmt.sbprintf(b, `<a:t>%d</a:t>`, hf.slide_number)
		} else {
			strings.write_string(b, `<a:t>‹#›</a:t>`)
		}
		strings.write_string(b, `</a:fld>`)
	case .Title, .Body, .Subtitle, .Object, .Picture:
	}
	strings.write_string(b, `</a:p>`)
}

@(private = "file")
write_hf_placeholder :: proc(b: ^strings.Builder, shape_id, i: int, rect: deck.Box_Rect, hf: deck.Resolved_Header_Footer, today: deck.Calendar_Date, item: ^deck.Header_Footer_Item, index := -1) {
	types, names, kinds, indices := PPTX_HF_TYPES, PPTX_HF_NAMES, PPTX_HF_KINDS, PPTX_HF_INDEX
	fmt.sbprintf(b, `      <p:sp><p:nvSpPr><p:cNvPr id="%d" name="%s %d"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph type="%s" sz="quarter" idx="%d"/></p:nvPr></p:nvSpPr><p:spPr>`,
		shape_id, names[i], shape_id - 1, types[i], index >= 0 ? index : indices[i])
	write_xfrm(b, {i64(rect.x), i64(rect.y), i64(rect.width), i64(rect.height)})
	strings.write_string(b, `</p:spPr><p:txBody><a:bodyPr anchor="ctr"/><a:lstStyle/>`)
	write_hf_paragraph(b, kinds[i], hf, today, item)
	strings.write_string(b, `</p:txBody></p:sp>` + "\n")
}

// write_master_header_footer writes the master's date, footer and slide
// number placeholders, with the deck's own settings, from shape ID 4 on.
write_master_header_footer :: proc(b: ^strings.Builder, d: ^deck.Deck, today: deck.Calendar_Date) {
	f := d.footer
	hf := deck.Resolved_Header_Footer{
		date_auto = f.flags & deck.FOOTER_DATE_AUTO != 0, date_format = f.date_format,
		date_text = string(f.date_text), footer_text = string(f.footer_text),
	}
	m := len(d.masters) > 0 ? &d.masters[0] : nil
	kinds := PPTX_HF_KINDS
	for kind, i in kinds {
		write_hf_placeholder(b, 4 + i, i, deck.layout_placeholder_rect(m, nil, kind, 0), hf, today, nil)
	}
}

// The deck's own header and footer settings, as a master shows them.
@(private = "file")
deck_header_footer :: proc(d: ^deck.Deck) -> deck.Resolved_Header_Footer {
	f := d.footer
	return {
		date_auto = f.flags & deck.FOOTER_DATE_AUTO != 0, date_format = f.date_format,
		date_text = string(f.date_text), footer_text = string(f.footer_text),
	}
}

// pptx_hf_slot is a date, footer or slide number placeholder kind's place
// among them, or -1 for any other kind.
pptx_hf_slot :: proc(kind: deck.Placeholder_Type) -> int {
	kinds := PPTX_HF_KINDS
	for k, i in kinds { if k == kind { return i } }
	return -1
}

// write_master_hf_paragraph writes the text a master's date, footer or
// slide number placeholder holds: the deck's own settings.
write_master_hf_paragraph :: proc(b: ^strings.Builder, d: ^deck.Deck, kind: deck.Placeholder_Type, today: deck.Calendar_Date) {
	write_hf_paragraph(b, kind, deck_header_footer(d), today, nil)
}

// write_master_hf_placeholder writes a date, footer or slide number
// placeholder (slot as pptx_hf_slot gives it) with the deck's settings,
// for a master that has none of its own.
write_master_hf_placeholder :: proc(b: ^strings.Builder, d: ^deck.Deck, shape_id, slot: int, rect: deck.Box_Rect, today: deck.Calendar_Date) {
	write_hf_placeholder(b, shape_id, slot, rect, deck_header_footer(d), today, nil)
}

// write_master_hf writes <p:hf>: which items new slides show, and in a
// VisiDeck extension what PowerPoint has no place for: whether the title
// slide shows none, the date's format when it is fixed text, and its text
// when it updates by itself.
write_master_hf :: proc(b: ^strings.Builder, d: ^deck.Deck) {
	f := d.footer
	strings.write_string(b, `  <p:hf hdr="0"`)
	if f.flags & deck.FOOTER_SHOW_SLIDE_NUMBER == 0 { strings.write_string(b, ` sldNum="0"`) }
	if f.flags & deck.FOOTER_SHOW_FOOTER == 0 { strings.write_string(b, ` ftr="0"`) }
	if f.flags & deck.FOOTER_SHOW_DATE == 0 { strings.write_string(b, ` dt="0"`) }
	names := PPTX_DATE_FORMAT_NAMES
	fmt.sbprintf(b, `><p:extLst><p:ext uri="%s"><vd:hf xmlns:vd="%s" notOnTitle="%d" dateFormat="%s"`, PPTX_HF_EXT_URI, PPTX_HF_NAMESPACE, f.flags & deck.FOOTER_DONT_SHOW_ON_TITLE != 0 ? 1 : 0, names[f.date_format])
	if f.flags & deck.FOOTER_DATE_AUTO != 0 && len(f.date_text) > 0 {
		strings.write_string(b, ` dateText="`)
		xml_write_escaped(b, string(f.date_text))
		strings.write_string(b, `"`)
	}
	strings.write_string(b, `/></p:ext></p:extLst></p:hf>` + "\n")
}

// write_slide_header_footer writes a placeholder for each item the slide
// shows, from shape ID first on.
write_slide_header_footer :: proc(b: ^strings.Builder, d: ^deck.Deck, s: ^deck.Slide, first: int, today: deck.Calendar_Date) {
	hf := deck.resolve_header_footer(d, s)
	shown := [3]bool{hf.show_date, hf.show_footer, hf.show_slide_number}
	if !shown[0] && !shown[1] && !shown[2] { return }
	items: deck.Header_Footer_Items
	deck.header_footer_items(d, s, today, &items)
	m, l := deck.slide_master_layout(d, s)
	kinds := PPTX_HF_KINDS
	id := first
	for kind, i in kinds {
		if !shown[i] { continue }
		item: ^deck.Header_Footer_Item
		for &it in items.items[:items.count] { if it.kind == kind { item = &it } }
		rect := item != nil ? item.rect : deck.layout_placeholder_rect(m, l, kind, 0)
		// The index of the placeholder it fills on the layout, else the
		// master, so PowerPoint matches it there.
		index := -1
		if lph := deck.match_layout_placeholder(l, kind, 0); lph != nil && lph.kind == kind {
			index = int(lph.index)
		} else if mph := deck.match_master_placeholder(m, kind); mph != nil && mph.kind == kind {
			index = int(mph.index)
		}
		write_hf_placeholder(b, id, i, rect, hf, today, item, index)
		id += 1
	}
}

// --- Reading ---

// Pptx_Header_Footer is a date, footer and slide number read from a part.
// Its texts are its own.
Pptx_Header_Footer :: struct {
	flags:      u8,
	format:     deck.Date_Format,
	date_buf:   [deck.MAX_FOOTER_BYTES]u8,
	date_len:   int,
	footer_buf: [deck.MAX_FOOTER_BYTES]u8,
	footer_len: int,
}

pptx_header_footer_settings :: proc(p: ^Pptx_Header_Footer) -> deck.Header_Footer {
	return {flags = p.flags, date_format = p.format, date_text = p.date_buf[:p.date_len], footer_text = p.footer_buf[:p.footer_len]}
}

// The parser stores elements in document order, so an element's
// descendants are the elements right after it whose parent is the element
// or one of them. These walk that run forwards rather than recursing, as
// a file can nest elements deeper than the stack goes.

// gather_text writes the text of each a:t at or under id, in order.
@(private = "file")
gather_text :: proc(doc: ^xml.Document, id: xml.Element_ID, b: ^strings.Builder) {
	inside_t := -1 // an a:t whose own descendants are passed over
	for i := int(id); i < len(doc.elements); i += 1 {
		el := &doc.elements[i]
		if i > int(id) && int(el.parent) < int(id) { break }
		if inside_t >= 0 && int(el.parent) >= inside_t { continue }
		inside_t = -1
		if xml_name(el.ident) != "t" { continue }
		for v in el.value { if s, ok := v.(string); ok { strings.write_string(b, s) } }
		inside_t = i
	}
}

// find_descendant is the first element under id named name.
find_descendant :: proc(doc: ^xml.Document, id: xml.Element_ID, name: string) -> (xml.Element_ID, bool) {
	for i := int(id) + 1; i < len(doc.elements); i += 1 {
		el := &doc.elements[i]
		if int(el.parent) < int(id) { break }
		if xml_name(el.ident) == name { return xml.Element_ID(i), true }
	}
	return 0, false
}

// keep copies text to buf when it is a text the deck takes; otherwise none.
@(private = "file")
keep :: proc(buf: []u8, text: string) -> int {
	if len(text) > len(buf) || !deck.header_footer_text_ok(text) { return 0 }
	return copy(buf, text)
}

// read_header_footer_placeholders reads the dt, ftr and sldNum
// placeholders in a slide's or master's shape tree.
read_header_footer_placeholders :: proc(doc: ^xml.Document, out: ^Pptx_Header_Footer) {
	for el, i in doc.elements {
		if xml_name(el.ident) != "sp" { continue }
		id := xml.Element_ID(i)
		nv, ok := xml_child(doc, id, "nvSpPr"); if !ok { continue }
		pr, has := xml_child(doc, nv, "nvPr"); if !has { continue }
		ph, placeholder := xml_child(doc, pr, "ph"); if !placeholder { continue }
		tx, has_text := xml_child(doc, id, "txBody")
		text := strings.builder_make(context.temp_allocator)
		if has_text { gather_text(doc, tx, &text) }
		switch xml_attr(doc, ph, "type") {
		case "dt":
			out.flags |= deck.FOOTER_SHOW_DATE
			if has_text {
				if fld, is_field := find_descendant(doc, tx, "fld"); is_field && strings.has_prefix(xml_attr(doc, fld, "type"), "datetime") {
					out.flags |= deck.FOOTER_DATE_AUTO
					lang := ""
					if rpr, has_rpr := xml_child(doc, fld, "rPr"); has_rpr { lang = xml_attr(doc, rpr, "lang") }
					out.format = pptx_date_format(xml_attr(doc, fld, "type"), lang)
					continue
				}
			}
			out.date_len = keep(out.date_buf[:], strings.to_string(text))
		case "ftr":
			out.flags |= deck.FOOTER_SHOW_FOOTER
			out.footer_len = keep(out.footer_buf[:], strings.to_string(text))
		case "sldNum":
			out.flags |= deck.FOOTER_SHOW_SLIDE_NUMBER
		}
	}
}

// read_master_header_footer reads a master's settings: its placeholders'
// texts, and from <p:hf> which items show. A master without <p:hf> has
// none, and present is false.
read_master_header_footer :: proc(doc: ^xml.Document, out: ^Pptx_Header_Footer) -> (present: bool) {
	if doc == nil || len(doc.elements) == 0 { return false }
	hf, has := xml_child(doc, 0, "hf")
	if !has { return false }
	read_header_footer_placeholders(doc, out)
	out.flags = out.flags & deck.FOOTER_DATE_AUTO
	off :: proc(v: string) -> bool { return v == "0" || v == "false" }
	if !off(xml_attr(doc, hf, "dt")) { out.flags |= deck.FOOTER_SHOW_DATE }
	if !off(xml_attr(doc, hf, "ftr")) { out.flags |= deck.FOOTER_SHOW_FOOTER }
	if !off(xml_attr(doc, hf, "sldNum")) { out.flags |= deck.FOOTER_SHOW_SLIDE_NUMBER }
	// VisiDeck's own extension.
	for el in doc.elements {
		if xml_name(el.ident) != "hf" { continue }
		for a in el.attribs {
			switch xml_name(a.key) {
			case "notOnTitle":
				if a.val == "1" { out.flags |= deck.FOOTER_DONT_SHOW_ON_TITLE }
			case "dateFormat":
				for name, format in PPTX_DATE_FORMAT_NAMES { if name == a.val { out.format = format } }
			case "dateText":
				if out.flags & deck.FOOTER_DATE_AUTO != 0 { out.date_len = keep(out.date_buf[:], a.val) }
			}
		}
	}
	return true
}

// shows_the_same reports whether a slide following the deck's settings
// would show what read does.
shows_the_same :: proc(r: deck.Resolved_Header_Footer, read: deck.Header_Footer) -> bool {
	if r.show_date != (read.flags & deck.FOOTER_SHOW_DATE != 0) { return false }
	if r.show_footer != (read.flags & deck.FOOTER_SHOW_FOOTER != 0) { return false }
	if r.show_slide_number != (read.flags & deck.FOOTER_SHOW_SLIDE_NUMBER != 0) { return false }
	if r.show_date {
		auto := read.flags & deck.FOOTER_DATE_AUTO != 0
		if r.date_auto != auto { return false }
		if auto && r.date_format != read.date_format { return false }
		if !auto && r.date_text != string(read.date_text) { return false }
	}
	return !r.show_footer || r.footer_text == string(read.footer_text)
}
