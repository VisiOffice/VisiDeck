package export

import "core:fmt"
import "core:image"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import "dagda:dagda"
import "office:opc"
import deck "../deck"

// What one import may read. A PPTX file can come from anyone (a preview
// server imports uploads), and a small file can claim a great deal: a
// part that deflates a thousandfold, a slide listed 100 000 times, a
// picture of 8192 × 8192 pixels in a few kilobytes. Each limit bounds one
// such cost well above what real decks need; a file over one is refused,
// or the pictures over it left out with a note, rather than read.
Pptx_Limits :: struct {
	// ZIP members. A 200-slide deck with notes, layouts and media has a
	// few thousand.
	entries:        int,
	// One XML part, uncompressed. The largest real slides, full of
	// vector art, are a few megabytes.
	part_bytes:     i64,
	// Tags in one XML part; an element has one or two. Each element
	// costs the parsed document about 170 bytes, so this keeps one part's
	// tree under about 85 MB whatever its byte size. The largest real
	// slides have tens of thousands.
	part_elements:  int,
	// All XML read, counting a part again each time it is read (a slide
	// listed twice is parsed twice). This bounds parsing time.
	xml_bytes:      i64,
	// All picture bytes read, counted the same way. This bounds
	// inflating time, and the memory of the pictures the deck keeps.
	picture_bytes:  i64,
	// Pixels of the distinct pictures decoded. Every picture is decoded
	// to check it, and the decoder takes up to 8192 × 8192 pixels from a
	// few kilobytes, so bytes alone do not bound the work. 2^30 is about
	// 85 twelve-megapixel photos.
	picture_pixels: i64,
	// Groups (and alternate-content fallbacks) inside one another. Each
	// level is a native stack frame; real files nest a handful.
	group_depth:    int,
}

PPTX_LIMITS :: Pptx_Limits{
	entries        = 10_000,
	part_bytes     = 16 * 1024 * 1024,
	part_elements  = 500_000,
	xml_bytes      = 256 * 1024 * 1024,
	picture_bytes  = 512 * 1024 * 1024,
	picture_pixels = 1 << 30,
	group_depth    = 32,
}

// Each read is charged at least this much, so a file cannot make the
// importer read a tiny part millions of times within the byte budgets.
PPTX_MIN_READ_COST :: 4096

// An open package and what the import has read from it so far. It is
// read only through office-formats (opc and its zip): part names are
// checked and unique, every read is inflated under its limits, and
// relationships resolve within the package. The importer never extracts
// to disk or follows external relationships.
Pptx_Package :: struct {
	opc:     opc.Package,
	limits:  Pptx_Limits,
	xml_read, picture_read, pixels: i64,
	// The first limit the file met.
	limit:   Import_Limit,
}

// pptx_open_limits are the office-formats limits for an import within
// limits. The importer's own budgets (part_bytes, xml_bytes,
// picture_bytes) are charged before each read, so the archive's are set
// just above them and only stop what those miss: [Content_Types].xml and
// _rels/.rels, which the package reads as it opens.
pptx_open_limits :: proc(limits: Pptx_Limits) -> opc.Limits {
	l := opc.DEFAULT_LIMITS
	l.max_parts = max(limits.entries, 1)
	l.zip.max_entries = max(limits.entries, 0)
	l.zip.max_entry_bytes = u64(max(limits.part_bytes, i64(deck.MAX_PICTURE_BYTES), 0))
	l.zip.max_total_bytes = u64(max(limits.xml_bytes, 0)) + u64(max(limits.picture_bytes, 0)) + u64(l.zip.max_entry_bytes)
	l.xml = pptx_xml_limits(limits)
	return l
}

// pptx_xml_limits are the parser's limits for one part: its defaults
// (depth 128, attributes of 64 KiB, text of 16 MiB), with no more nodes
// than the part may have tags.
pptx_xml_limits :: proc(limits: Pptx_Limits) -> opc.Xml_Limits {
	l := opc.DEFAULT_XML_LIMITS
	l.max_nodes = max(limits.part_elements, 1)
	return l
}

// part_path is the OPC part name of a ZIP member name.
@(private = "file")
part_path :: proc(name: string) -> string {
	return strings.concatenate({"/", name}, context.temp_allocator)
}

@(private = "file")
pptx_charge :: proc(used: ^i64, size, budget: i64) -> bool {
	cost := max(size, PPTX_MIN_READ_COST)
	if cost > budget - used^ { return false }
	used^ += cost
	return true
}

@(private = "file")
pptx_met :: proc(pkg: ^Pptx_Package, limit: Import_Limit) {
	if pkg.limit == .None { pkg.limit = limit }
}

// pptx_xml_limit is the limit a parse error met, or .None for a part that
// is malformed rather than too large.
pptx_xml_limit :: proc(err: opc.Error) -> Import_Limit {
	#partial switch err {
	case .Xml_Depth_Exceeded:      return .Part_Depth
	case .Xml_Nodes_Exceeded:      return .Part_Elements
	case .Xml_Attributes_Exceeded: return .Part_Attributes
	case .Xml_Text_Too_Large:      return .Part_Text
	case .Max_Expanded_Bytes:      return .Bytes
	}
	return .None
}

pptx_xml :: proc(pkg: ^Pptx_Package, name: string) -> ^Xml_Doc {
	if name == "" { return nil }
	part := part_path(name)
	size, found := opc.part_size(&pkg.opc, part)
	if !found { return nil }
	if size > u64(max(pkg.limits.part_bytes, 0)) { pptx_met(pkg, .Part_Size); return nil }
	if !pptx_charge(&pkg.xml_read, i64(size), pkg.limits.xml_bytes) { pptx_met(pkg, .Bytes); return nil }
	// The reader stops at the declared size and checks the CRC, so the
	// charge above is all this can inflate.
	data, err := opc.read_part_bytes(&pkg.opc, part)
	defer delete(data)
	if err != .None {
		if limit := pptx_xml_limit(err); limit != .None { pptx_met(pkg, limit) }
		return nil
	}
	// Every tag starts with '<' (in text it is escaped), so this counts
	// the elements before they are allocated.
	tags := 0
	for c in data { if c == '<' { tags += 1 } }
	if tags > pkg.limits.part_elements { pptx_met(pkg, .Part_Elements); return nil }
	// The parser refuses a DOCTYPE, and with it every entity but the five
	// predefined ones, and stops at its limits before allocating.
	doc, perr := xml_parse_doc(data, pptx_xml_limits(pkg.limits))
	if perr != .None {
		if limit := pptx_xml_limit(perr); limit != .None { pptx_met(pkg, limit) }
		return nil
	}
	return doc
}

// How reading a picture part went.
Pptx_Picture :: enum u8 { Ok, Missing, Too_Large, Format, Over_Limit }

// pptx_picture reads the picture part name into data and checks the deck
// can take it: present, at most MAX_PICTURE_BYTES, PNG or JPEG, within the
// package's picture budgets, and decodable. A picture the deck already
// holds is not decoded again.
pptx_picture :: proc(pkg: ^Pptx_Package, d: ^deck.Deck, name: string, data: ^[dynamic]u8) -> Pptx_Picture {
	if name == "" { return .Missing }
	part := part_path(name)
	size, found := opc.part_size(&pkg.opc, part)
	if !found { return .Missing }
	if size > u64(deck.MAX_PICTURE_BYTES) { return .Too_Large }
	if !pptx_charge(&pkg.picture_read, i64(size), pkg.limits.picture_bytes) { return .Over_Limit }
	bytes, err := opc.read_part_bytes(&pkg.opc, part)
	defer delete(bytes)
	if err != .None { return err == .Max_Expanded_Bytes ? .Over_Limit : .Missing }
	clear(data)
	append(data, ..bytes)
	if !deck.picture_format_ok(data[:]) { return .Format }
	if deck.picture_by_hash(d, deck.picture_hash(data[:])) != nil { return .Ok }
	if w, h, known := picture_header_size(data[:]); known {
		// The decoder refuses these itself, before allocating.
		if w <= 0 || h <= 0 || w * h > image.MAX_DIMENSIONS { return .Format }
		if !pptx_charge(&pkg.pixels, i64(w) * i64(h), pkg.limits.picture_pixels) { return .Over_Limit }
	}
	if !picture_decodes(data[:]) { return .Format }
	return .Ok
}

// import_picture_note notes a picture pptx_picture turned away.
import_picture_note :: proc(r: ^Import_Report, result: Pptx_Picture, place: string) {
	switch result {
	case .Ok:
	case .Missing:    import_report_add(r, .Picture_Missing, place)
	case .Too_Large:  import_report_add(r, .Picture_Too_Large, place)
	case .Format:     import_report_add(r, .Picture_Format, place)
	case .Over_Limit: import_report_add(r, .Picture_Budget, place)
	}
}

// picture_header_size reads a PNG's or baseline JPEG's pixel size from its
// header, without decoding it.
@(private = "file")
picture_header_size :: proc(b: []u8) -> (w, h: int, ok: bool) {
	be16 :: proc(b: []u8) -> int { return int(b[0]) << 8 | int(b[1]) }
	be32 :: proc(b: []u8) -> int { return int(b[0]) << 24 | int(b[1]) << 16 | int(b[2]) << 8 | int(b[3]) }
	if len(b) >= 24 && b[0] == 0x89 && string(b[12:16]) == "IHDR" {
		return be32(b[16:]), be32(b[20:]), true
	}
	if len(b) < 4 || b[0] != 0xFF || b[1] != 0xD8 { return }
	at := 2
	for at + 4 <= len(b) {
		if b[at] != 0xFF { return }
		marker := b[at + 1]
		if marker == 0xFF { at += 1; continue }
		if marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) { at += 2; continue }
		size := be16(b[at + 2:])
		if size < 2 { return }
		// Start of frame, any kind but DHT (C4), JPG (C8) and DAC (CC).
		if marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC {
			if at + 9 > len(b) { return }
			return be16(b[at + 7:]), be16(b[at + 5:]), true
		}
		at += 2 + size
	}
	return
}

// picture_decodes reports whether bytes decode, as the deck decodes them
// to size and draw them. core:image/png leaks its image and metadata on
// some errors (a broken zlib stream), so the
// check runs under its own tracking allocator and frees whatever the
// decoder left behind; a picture that fails never reaches the deck.
@(private = "file")
picture_decodes :: proc(bytes: []u8) -> bool {
	backing := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, backing, backing)
	defer mem.tracking_allocator_destroy(&track)
	ok: bool
	{
		context.allocator = mem.tracking_allocator(&track)
		_, _, ok = deck.picture_dimensions(bytes)
	}
	for ptr, entry in track.allocation_map { mem.free_with_size(ptr, entry.size, backing) }
	return ok
}

part_relations :: proc(pkg: ^Pptx_Package, part: string) -> ^Xml_Doc {
	name, err := opc.rels_path_for(part_path(part), context.temp_allocator)
	if err != .None { return nil }
	return pptx_xml(pkg, name[1:])
}

// related_part is the ZIP member name of the part a relationship of kind
// names, by id or else the first. Only part names inside the package are
// returned: opc.resolve_target refuses a target with a scheme ("http:",
// "file:"), a backslash, a query or fragment, or one that climbs above the
// package root, and an external relationship is never followed.
related_part :: proc(rels: ^Xml_Doc, part, id, kind: string) -> string {
	if rels == nil { return "" }
	for el, i in rels.nodes {
		if xml_node_tag(el) != "Relationship" { continue }
		idx := Xml_Id(i)
		if (id != "" && xml_attr(rels, idx, "Id") != id) || !strings.has_suffix(xml_attr(rels, idx, "Type"), kind) || xml_attr(rels, idx, "TargetMode") == "External" { continue }
		target := xml_attr(rels, idx, "Target")
		if target == "" { continue }
		name, err := opc.resolve_target(part_path(part), target, context.temp_allocator)
		if err != .None || len(name) < 2 { continue }
		return name[1:]
	}
	return ""
}

// frame_note is the note for a graphic frame the deck cannot hold, by
// what its graphicData carries.
frame_note :: proc(doc: ^Xml_Doc, frame: Xml_Id) -> Import_Note_Kind {
	graphic, has_graphic := xml_child(doc, frame, "graphic")
	if !has_graphic { return .Graphic_Frame }
	data, has_data := xml_child(doc, graphic, "graphicData")
	if !has_data { return .Graphic_Frame }
	uri := xml_attr(doc, data, "uri")
	switch {
	case strings.has_suffix(uri, "/table"): return .Table
	// DrawingML charts, and the newer chartex ones.
	case strings.contains(uri, "chart"):    return .Chart
	case strings.has_suffix(uri, "/diagram"): return .Diagram
	case strings.has_suffix(uri, "/ole"):   return .OLE_Object
	}
	return .Graphic_Frame
}

// pic_is_media reports whether a p:pic is a video or sound, which shows
// only its poster picture.
pic_is_media :: proc(doc: ^Xml_Doc, pic: Xml_Id) -> bool {
	nv, has_nv := xml_child(doc, pic, "nvPicPr"); if !has_nv { return false }
	pr, has_pr := xml_child(doc, nv, "nvPr"); if !has_pr { return false }
	for v := doc.nodes[pr].first_child; v >= 0; v = doc.nodes[v].next_sibling {
		child, ok := xml_element(doc, v)
		if !ok { continue }
		switch xml_tag(doc, child) {
		case "videoFile", "audioFile", "quickTimeFile", "audioCd", "wavAudioFile": return true
		case "extLst":
			// p14:media, for media embedded in the package.
			if _, found := find_descendant(doc, child, "media"); found { return true }
		}
	}
	return false
}

pptx_style :: proc(d: ^Xml_Doc, props: Xml_Id, base: deck.Character, fonts:^deck.Font_Table) -> (style:deck.Character,ok:bool) {
	style=base
	bits := base.bits
	for name, i in ([3]string{"b", "i", "u"}) {
		v := xml_attr(d, props, name)
		if v == "" { continue }
		flag := u8(1 << uint(i))
		if v == "0" || v == "false" || v == "none" { bits &~= flag } else { bits |= flag }
	}
	if v := xml_attr(d, props, "strike"); v != "" {
		if v == "noStrike" { bits &~= deck.STRIKETHROUGH } else { bits |= deck.STRIKETHROUGH }
	}
	style.bits = bits
	style.bits_mask = bits
	if sz := xml_attr(d,props,"sz"); sz!="" {
		n,valid := strconv.parse_int(sz)
		if !valid || n<1 || n>40000 { return {},false }
		style.size=u16(n)
	}
	if fill,found := xml_child(d,props,"solidFill"); found {
		if rgb,found := xml_child(d,fill,"srgbClr"); found {
			token:=xml_attr(d,rgb,"val")
			n,valid:=strconv.parse_uint(token,16)
			if len(token)!=6 || !valid { return {},false }
			style.ink=deck.INK_PRESENT|u32(n)
		}
	}
	if hl,found := xml_child(d,props,"highlight"); found {
		if rgb,found := xml_child(d,hl,"srgbClr"); found {
			token:=xml_attr(d,rgb,"val")
			n,valid:=strconv.parse_uint(token,16)
			if len(token)!=6 || !valid { return {},false }
			style.highlight=deck.INK_PRESENT|u32(n)
		}
	}
	if latin,found := xml_child(d,props,"latin"); found {
		style.family,ok=deck.intern_font(fonts,xml_attr(d,latin,"typeface"))
		if !ok { return {},false }
	}
	return style,true
}

// Shape text is centred unless a paragraph says otherwise, so for a shape
// every paragraph that is not centred records its alignment.
import_text_body :: proc(d: ^Xml_Doc, body: Xml_Id, f: ^deck.Field, alloc: mem.Allocator, fonts:^deck.Font_Table, shape := false) -> bool {
	// A paragraph's alignment, and for a numbered item its numbering, as
	// one paragraph style.
	record :: proc(f: ^deck.Field, paragraph: int, alignment: dagda.Label_H_Align, shape: bool, numbering := deck.Bullet_Kind.Inherit) -> bool {
		ps: deck.Paragraph_Style
		if shape ? alignment != .Center : alignment != .Left { ps.mask, ps.align = deck.PARA_ALIGN, deck.label_to_para_align(alignment) }
		if numbering != .Inherit { ps.mask |= deck.PARA_BULLET; ps.bullet_kind = numbering }
		return deck.add_paragraph_style(&f.format, paragraph, ps)
	}
	text := strings.builder_make(allocator = alloc)
	defer strings.builder_destroy(&text)
	f.format.runs.allocator, f.format.aligns.allocator, f.format.paragraphs.allocator = alloc, alloc, alloc
	if ls,found:=xml_child(d,body,"lstStyle");found {
		if level,found:=xml_child(d,ls,"lvl1pPr");found {
			if pr,found:=xml_child(d,level,"defRPr");found {
				if latin,found:=xml_child(d,pr,"latin");found && fonts.default_family==0 {
					id,ok:=deck.intern_font(fonts,xml_attr(d,latin,"typeface"))
					if !ok { return false }
					fonts.default_family=id
				}
			}
		}
	}
	paragraph := 0
	for value := d.nodes[body].first_child; value >= 0; value = d.nodes[value].next_sibling {
		p, ok := xml_element(d, value)
		if !ok || xml_tag(d, p) != "p" { continue }
		if paragraph > 0 { strings.write_byte(&text, '\n') }
		alignment := dagda.Label_H_Align.Left
		default_style: deck.Character
		prop, has_prop := xml_child(d, p, "pPr")
		if has_prop {
			switch xml_attr(d, prop, "algn") {
			case "ctr": alignment = .Center
			case "r": alignment = .Right
			case "just", "justLow", "dist", "thaiDist": alignment = .Justify
			}
		}
		numbering := deck.Bullet_Kind.Inherit
		if has_prop && !shape {
			if num, yes := xml_child(d, prop, "buAutoNum"); yes { numbering = pptx_autonum(xml_attr(d, num, "type")) }
		}
		if !record(f, paragraph, alignment, shape, numbering) { return false }
		if has_prop {
			_, bullet := xml_child(d, prop, "buChar")
			if bullet || numbering != .Inherit {
				level, _ := strconv.parse_int(xml_attr(d, prop, "lvl"))
				for _ in 0..<clamp(level, 0, 8) { strings.write_string(&text, "  ") }
				// A number is counted again once the text is read.
				strings.write_string(&text, bullet && numbering == .Inherit ? "• " : "1. ")
			}
			if pr, found := xml_child(d, prop, "defRPr"); found { valid:bool; default_style,valid = pptx_style(d, pr, {},fonts); if !valid { return false } }
		}
		for child := d.nodes[p].first_child; child >= 0; child = d.nodes[child].next_sibling {
			run, is_el := xml_element(d, child)
			if !is_el { continue }
			kind := xml_tag(d, run)
			if kind == "br" {
				strings.write_byte(&text, '\n')
				paragraph += 1
				if !record(f, paragraph, alignment, shape) { return false }
				continue
			}
			if kind != "r" && kind != "fld" { continue }
			bits := default_style
			if pr, found := xml_child(d, run, "rPr"); found {
				valid:bool; bits,valid = pptx_style(d,pr,bits,fonts); if !valid { return false }
				bits.link = pptx_run_link(d, pr)
			}
			t, found := xml_child(d, run, "t")
			if !found { continue }
			at := strings.builder_len(text)
			for val := d.nodes[t].first_child; val >= 0; val = d.nodes[val].next_sibling {
				if chars, is_text := xml_text_node(d, val); is_text { strings.write_string(&text, chars) }
			}
			if !deck.add_character(&f.format, at, strings.builder_len(text), bits) { return false }
		}
		paragraph += 1
	}
	// DrawingML can split a base character and its combining marks across
	// runs. Use the first code point's style for each complete grapheme.
	if len(f.format.runs) > 0 {
		raw := f.format
		defer delete(raw.runs)
		f.format.runs = {}
		f.format.runs.allocator = alloc
		it := utf8.decode_grapheme_iterator_make(strings.to_string(text))
		for {
			cluster, g, ok := utf8.decode_grapheme_iterate(&it)
			if !ok { break }
			at := g.byte_index
			if !deck.add_character(&f.format, at, at + len(cluster), deck.character_at(raw, at)) { return false }
		}
	}
	if !renumber_imported(&text, f, alloc) { return false }
	bytes, e := deck.clone_text(strings.to_string(text), alloc)
	if e != .None { return false }
	delete(f.text, alloc)
	f.text = bytes
	return true
}

// pptx_autonum is the numbering nearest a DrawingML buAutoNum scheme:
// letters, Roman numerals, or else Arabic numbers.
pptx_autonum :: proc(scheme: string) -> deck.Bullet_Kind {
	switch {
	case strings.has_prefix(scheme, "alphaLc"): return .Alpha_Lower
	case strings.has_prefix(scheme, "alphaUc"): return .Alpha_Upper
	case strings.has_prefix(scheme, "romanLc"): return .Roman_Lower
	case strings.has_prefix(scheme, "romanUc"): return .Roman_Upper
	}
	return .Arabic
}

// renumber_imported counts an imported field's numbered items, written
// as "1. ", so each shows its place in its list.
renumber_imported :: proc(text: ^strings.Builder, f: ^deck.Field, alloc: mem.Allocator) -> bool {
	if !deck.field_has_numbering(f.format) { return true }
	b := strings.builder_make(allocator = alloc)
	out: deck.Formatting
	out.runs.allocator, out.aligns.allocator, out.paragraphs.allocator = alloc, alloc, alloc
	changed, ok := deck.renumber_list(&b, strings.to_string(text^), f.format, &out)
	if !ok || !changed {
		deck.free_format(out)
		strings.builder_destroy(&b)
		return ok
	}
	deck.free_format(f.format)
	f.format = out
	strings.builder_destroy(text)
	text^ = b
	return true
}

// pptx_anchor reads where a text body places its text. Top is a text
// box's and a placeholder's default, so it stays inherited.
pptx_anchor :: proc(doc: ^Xml_Doc, tx: Xml_Id) -> deck.Text_V_Align {
	pr, has := xml_child(doc, tx, "bodyPr")
	if !has { return .Inherit }
	switch xml_attr(doc, pr, "anchor") {
	case "ctr": return .Middle
	case "b": return .Bottom
	}
	return .Inherit
}

// Resolve a shape's transform through xf, the transform of the groups
// holding it (identity on the slide itself). Its rectangle is in EMU.
import_rect :: proc(doc: ^Xml_Doc, id: Xml_Id, xf := XFORM_IDENTITY, d: ^deck.Deck = nil) -> (r: deck.Box_Rect, ok: bool) {
	pr := xml_child(doc, id,"spPr") or_return
	x := xml_child(doc, pr,"xfrm") or_return
	off := xml_child(doc, x,"off") or_return
	ext := xml_child(doc, x,"ext") or_return
	v: [4]i64
	for name, i in ([4]string{"x","y","cx","cy"}) {
		token := xml_attr(doc, i<2 ? off : ext, name)
		read: int
		n, valid := strconv.parse_int(token, 10, &read)
		if !valid || read != len(token) || i64(i32(n)) != i64(n) { return {}, false }
		v[i] = i64(n)
	}
	r = xform_box(xf, v[0], v[1], v[2], v[3]) or_return
	return r, deck.valid_rect_for_deck(d, r)
}

shape_paint :: proc(doc:^Xml_Doc,parent:Xml_Id) -> dagda.Color {
	fill,ok:=xml_child(doc,parent,"solidFill")
	if !ok { return {} }
	rgb,found:=xml_child(doc,fill,"srgbClr")
	if !found { return {} }
	c,valid:=strconv.parse_uint(xml_attr(doc,rgb,"val"),16)
	if !valid { return {} }
	alpha:=u8(255)
	if a,found:=xml_child(doc,rgb,"alpha");found {
		v,ok:=strconv.parse_int(xml_attr(doc,a,"val"))
		if ok { alpha=u8((clamp(v,0,100000)*255+50000)/100000) }
	}
	return {u8(c>>16),u8(c>>8),u8(c),alpha}
}

// Text inside a rectangle or ellipse: its words, formatting, default size,
// anchor and insets. It owns the returned text and formatting.
import_shape_text :: proc(doc: ^Xml_Doc, tx: Xml_Id, d: ^deck.Deck) -> (text: deck.Shape_Text, ok: bool) {
	field: deck.Field
	if !import_text_body(doc, tx, &field, context.allocator, &d.fonts, shape = true) {
		delete(field.text)
		deck.free_format(field.format)
		return {}, false
	}
	text.text, text.format = field.text, field.format
	if ls, yes := xml_child(doc, tx, "lstStyle"); yes {
		if lvl, yes := xml_child(doc, ls, "lvl1pPr"); yes {
			if pr, yes := xml_child(doc, lvl, "defRPr"); yes {
				if v, yes := strconv.parse_int(xml_attr(doc, pr, "sz")); yes {
					points := clamp(v / 100, 1, 400)
					if points != deck.SHAPE_TEXT_POINTS { text.default_size = u16(points) * 100 }
				}
			}
		}
	}
	if pr, yes := xml_child(doc, tx, "bodyPr"); yes {
		switch xml_attr(doc, pr, "anchor") {
		case "t": text.body_props.valign = .Top
		case "b": text.body_props.valign = .Bottom
		}
		insets := deck.DEFAULT_TEXT_INSETS
		for name, i in ([4]string{"lIns", "tIns", "rIns", "bIns"}) {
			token := xml_attr(doc, pr, name)
			if token == "" { continue }
			v, valid := strconv.parse_int(token)
			if valid && v >= 0 && v <= int(max(i32)) { insets[i] = i32(v) }
		}
		if insets != deck.DEFAULT_TEXT_INSETS { text.body_props.has_insets, text.body_props.insets = true, insets }
	}
	return text, true
}

// cnvpr_meta reads an object's name and hidden flag from the cNvPr in its
// non-visual properties (nvSpPr, nvPicPr, nvCxnSpPr or nvGrpSpPr). A name
// PowerPoint or VisiDeck makes up, such as "Rectangle 3", "TextBox 4" or
// "Title 1", is not kept, so the object shows VisiDeck's default name.
cnvpr_meta :: proc(doc: ^Xml_Doc, object: Xml_Id) -> (name: deck.Name_Text, hidden: bool) {
	for v := doc.nodes[object].first_child; v >= 0; v = doc.nodes[v].next_sibling {
		nv, ok := xml_element(doc, v)
		if !ok || !strings.has_prefix(xml_tag(doc, nv), "nv") { continue }
		c_nv, found := xml_child(doc, nv, "cNvPr")
		if !found { continue }
		flag := xml_attr(doc, c_nv, "hidden")
		hidden = flag == "1" || flag == "true"
		text := strings.trim_space(xml_attr(doc, c_nv, "name"))
		if !generated_object_name(text) {
			// A name that cannot be stored (too long, control characters) is dropped.
			name, _ = deck.clean_object_name(text)
		}
		return
	}
	return
}

// generated_object_name reports a name made up by PowerPoint or VisiDeck
// for an unnamed object: one of their kind names, optionally followed by a
// number. An empty name counts as generated.
generated_object_name :: proc(name: string) -> bool {
	base := name
	if at := strings.last_index_byte(base, ' '); at > 0 {
		digits := base[at + 1:]
		number := len(digits) > 0
		for c in digits { if c < '0' || c > '9' { number = false; break } }
		if number { base = base[:at] }
	}
	switch base {
	case "", "Title", "Title Placeholder", "Text Placeholder", "Body Placeholder", "Content Placeholder",
	     "Subtitle", "Subtitle Placeholder", "Picture Placeholder", "Date Placeholder", "Footer Placeholder",
	     "Slide Number Placeholder", "Rectangle", "Rounded Rectangle", "Ellipse", "Oval", "Line",
	     "Straight Connector", "Connector", "Picture", "Text Box", "TextBox", "Shape", "Google Shape",
	     "Triangle", "Isosceles Triangle", "Right Arrow", "Left Arrow", "Up Arrow", "Down Arrow", "Chevron", "Star",
	     "Speech Bubble":
		return true
	}
	return false
}

// apply_cnvpr gives an imported slide object the name and hidden flag read
// from its element. hide_too hides it as well, for a member of a hidden group.
apply_cnvpr :: proc(doc: ^Xml_Doc, element: Xml_Id, s: ^deck.Slide, object: dagda.Object_Id, hide_too := false) {
	name, hidden := cnvpr_meta(doc, element)
	stored, flag := deck.object_meta(s, object)
	if stored == nil { return }
	if name.length > 0 { stored^ = name }
	flag^ = hidden || hide_too
}

// add_import_group makes a group on s, named from its element, of objects
// imported from a group shape (#85): those not yet in a group join it, and
// groups made from the group shapes inside it become its children. Outside
// undo, for importers. 0 when there is nothing to group.
add_import_group :: proc(d: ^deck.Deck, s: ^deck.Slide, doc: ^Xml_Doc, element: Xml_Id, objects: []dagda.Object_Id) -> dagda.Object_Id {
	if len(objects) == 0 || len(s.groups) >= deck.MAX_SLIDE_GROUPS || !deck.reserve_shape_ids(d, 1) { return 0 }
	s.groups.allocator, s.group_links.allocator = d.allocator, d.allocator
	if reserve(&s.groups, len(s.groups) + 1) != nil || reserve(&s.group_links, len(s.group_links) + len(objects)) != nil { return 0 }
	name, _ := cnvpr_meta(doc, element)
	if name.length == 0 { name = deck.next_group_name(s) }
	id := deck.fresh_shape_id(d)
	d.shape_ids[u64(id)] = true
	d.shape_cursor = u64(id) + 1
	append(&s.groups, deck.Slide_Group{id = id, revision = s.layer_revision, name = name})
	for object in objects {
		top := deck.outermost_group(s, object)
		if top == id { continue }
		if top == object {
			append(&s.group_links, deck.Group_Link{object = object, group = id})
		} else if g := deck.group_by_id(s, top); g != nil {
			g.parent = id
		}
	}
	return id
}

// An object whose locks forbid moving or resizing it is imported locked.
pptx_locked :: proc(doc: ^Xml_Doc, nonvisual: Xml_Id, tag: string) -> bool {
	locks, found := xml_child(doc, nonvisual, tag)
	if !found { return false }
	for attr in ([2]string{"noMove", "noResize"}) {
		v := xml_attr(doc, locks, attr)
		if v == "1" || v == "true" { return true }
	}
	return false
}

import_graphic :: proc(doc:^Xml_Doc,id:Xml_Id,r:deck.Box_Rect,d:^deck.Deck,s:^deck.Slide,report:^Import_Report,place:string,locked:=false,made:^dagda.Object_Id=nil,xf:=XFORM_IDENTITY,connector:=false) -> bool {
	props,ok:=xml_child(doc,id,"spPr"); if !ok { return true }
	geom,found:=xml_child(doc,props,"prstGeom")
	if connector && (!found || (xml_attr(doc,geom,"prst")!="line" && xml_attr(doc,geom,"prst")!="straightConnector1")) {
		import_report_add(report,.Shape_Geometry,place)
		return true
	}
	if !found { return true }
	sh:=deck.Shape{rect=r,fill=deck.color_from_rgba(shape_paint(doc,props))}
	switch xml_attr(doc,geom,"prst") {
	case "rect","roundRect":
		sh.kind=.Rectangle
		if av,ok:=xml_child(doc,geom,"avLst");ok {
			if gd,ok:=xml_child(doc,av,"gd");ok {
				_,_,v:=strings.partition(xml_attr(doc,gd,"fmla"),"val ")
				adj,yes:=strconv.parse_int(v)
				if yes { sh.corner_radius=i32((i64(min(r.width,r.height))*i64(clamp(adj,0,50000))+50000)/100000) }
			}
		}
		if xml_attr(doc,geom,"prst")=="roundRect" { sh.geometry=.Rounded_Rectangle }
	case "ellipse": sh.kind=.Ellipse
	case "line","straightConnector1":
		sh.kind=.Line
		sh.line_ends=12
		// Its flips, and its groups', say which way it runs.
		line_transform(&sh,object_transform(doc,id,xf))
		if r.width==0 { sh.rect.width=1;sh.line_ends &~= 5 }
		if r.height==0 { sh.rect.height=1;sh.line_ends &~= 10 }
	case:
		// The presets VisiDeck draws (#53) keep their adjust values.
		prst:=xml_attr(doc,geom,"prst")
		g,known:=pptx_geometry_of(prst)
		if !known { return true }
		sh.kind=.Rectangle
		sh.geometry=g
		sh.adjust=pptx_geometry_adjust(doc,geom,g,prst)
	}
	if sh.kind!=.Line { sh.transform=object_transform(doc,id,xf) }
	if !deck.valid_rect_for_deck(d, sh.rect) { return true }
	if ln,ok:=xml_child(doc,props,"ln");ok {
		outline_c := shape_paint(doc,ln)
		sh.outline = deck.color_from_rgba(outline_c)
		w,valid:=strconv.parse_int(xml_attr(doc,ln,"w"))
		if valid && w>=0 && w<=int(max(i32)) { sh.outline_width=i32(w) }
		else if outline_c.a>0 { sh.outline_width=12700 }
	}
	if tx, has_text := xml_child(doc, id, "txBody"); has_text && deck.shape_takes_text(sh.kind) {
		text, ok := import_shape_text(doc, tx, d)
		if !ok { return false }
		sh.text = text
		sh.has_text = len(text.text) > 0
		if !sh.has_text {
			delete(text.text)
			deck.free_format(text.format)
			sh.text = {}
		}
	}
	defer if sh.has_text {
		delete(sh.text.text)
		deck.free_format(sh.text.format)
	}
	shape_id,e:=deck.insert_shape(d,s.id,sh,{})
	if e==.Deck_Full { import_report_add(report,.Too_Many_Objects,place); return true }
	if e==.None && locked {
		if _,live,_:=deck.find_shape(d,shape_id); live!=nil { live.locked=true }
	}
	if e==.None { apply_cnvpr(doc, id, s, shape_id); if made != nil { made^ = shape_id } }
	return e==.None
}

import_slide_objects :: proc(pkg: ^Pptx_Package, part: string, doc: ^Xml_Doc, d: ^deck.Deck, s: ^deck.Slide, report: ^Import_Report, place: string) -> bool {
	rels := part_relations(pkg, part)
	defer if rels != nil { xml_free(rels) }
	has_placeholder := false
	title_locked, body_locked := false, false
	seen_title, seen_body := false, false
	// The tree's objects in back-to-front order, group shapes' members
	// included (#85), each with the transform of the groups holding it.
	Tree_Item :: struct {id: Xml_Id, group: int, xf: Xform}
	Tree_Group :: struct {id: Xml_Id, parent: int, depth: int}
	items: [dynamic]Tree_Item
	groups: [dynamic]Tree_Group
	Tree_Member :: struct {object: dagda.Object_Id, group: int}
	members: [dynamic]Tree_Member // each object read inside a group shape
	defer { delete(items); delete(groups); delete(members) }
	walk :: proc(pkg: ^Pptx_Package, doc: ^Xml_Doc, tree: Xml_Id, group, depth: int, xf: Xform, items: ^[dynamic]Tree_Item, groups: ^[dynamic]Tree_Group, report: ^Import_Report, place: string) -> bool {
		for child := doc.nodes[tree].first_child; child >= 0; child = doc.nodes[child].next_sibling {
			id, ok := xml_element(doc, child)
			if !ok { continue }
			if xml_tag(doc, id) != "grpSp" {
				if _, e := append(items, Tree_Item{id, group, xf}); e != nil { return false }
				continue
			}
			if depth >= pkg.limits.group_depth { import_report_add(report, .Group_Depth, place); continue }
			// A group's transform scales, moves, flips and turns its members.
			inner := group_xform(doc, id, xf)
			if _, e := append(groups, Tree_Group{id, group, depth}); e != nil { return false }
			if !walk(pkg, doc, id, len(groups) - 1, depth + 1, inner, items, groups, report, place) { return false }
		}
		return true
	}
	for el, el_index in doc.nodes {
		if xml_node_tag(el) != "spTree" { continue }
		if !walk(pkg, doc, Xml_Id(el_index), -1, 0, XFORM_IDENTITY, &items, &groups, report, place) { return false }
		for item in items {
			id := item.id
			made: dagda.Object_Id
			defer if made != 0 && item.group >= 0 { append(&members, Tree_Member{made, item.group}) }
			rect, placed := import_rect(doc, id, item.xf, d)
			kind := xml_tag(doc, id)
			// This path takes text, simple shapes and pictures; the
			// rest is noted.
			switch kind {
			case "graphicFrame": import_report_add(report, frame_note(doc, id), place)
			case "cxnSp":
				// A straight connector is a line; the others are noted.
				if placed && !import_graphic(doc, id, rect, d, s, report, place, false, &made, item.xf, connector = true) { return false }
			case "AlternateContent", "contentPart": import_report_add(report, .Graphic_Frame, place)
			}
			if kind == "pic" && placed {
				fill, found := xml_child(doc, id,"blipFill"); if !found { continue }
				blip, has_blip := xml_child(doc, fill,"blip"); if !has_blip { continue }
				rid := xml_attr(doc, blip,"r:embed")
				if rid == "" { continue }
				if pic_is_media(doc, id) { import_report_add(report, .Media, place) }
				data: [dynamic]u8
				defer delete(data)
				if got := pptx_picture(pkg, d, related_part(rels, part, rid, "/image"), &data); got != .Ok {
					import_picture_note(report, got, place)
					continue
				}
				shape := deck.Shape{kind=.Picture, rect=rect, transform=object_transform(doc, id, item.xf)}
				if crop, has_crop := xml_child(doc, fill, "srcRect"); has_crop {
					sides, readable := read_src_rect(doc, crop)
					shape.rect, shape.crop = picture_from_src_rect(rect, sides, readable, d)
				}
				alt_buf: [deck.MAX_ALT_TEXT_BYTES]u8
				alt, decorative := picture_alt_from_cnvpr(doc, id, alt_buf[:])
				shape.alt_text, shape.decorative = transmute([]u8)alt, decorative
				pic_id, err := deck.insert_shape(d, s.id, shape, {}, data[:])
				if err == .Deck_Full { import_report_add(report, .Too_Many_Objects, place); continue }
				if err == .Invalid_Position || err == .Picture_Too_Large { continue }
				if err != .None { return false }
				apply_cnvpr(doc, id, s, pic_id)
				made = pic_id
				if nv, has_nv := xml_child(doc, id, "nvPicPr"); has_nv {
					if cnv, has_cnv := xml_child(doc, nv, "cNvPicPr"); has_cnv && pptx_locked(doc, cnv, "picLocks") {
						if _, live, _ := deck.find_shape(d, pic_id); live != nil { live.locked = true }
					}
				}
				continue
			}
			if kind != "sp" { continue }
			nv, found := xml_child(doc, id,"nvSpPr"); if !found { continue }
			nonvisual, has_nv := xml_child(doc, nv,"cNvSpPr"); if !has_nv { continue }
			tx, has_text := xml_child(doc, id,"txBody")
			locked := pptx_locked(doc, nonvisual, "spLocks")
			if !has_text {
				if !import_graphic(doc,id,rect,d,s,report,place,locked,&made,item.xf) { return false }
				continue
			}
			flag := xml_attr(doc, nonvisual,"txBox")
			if flag == "1" || flag == "true" {
				if !placed { rect = deck.DEFAULT_BODY_RECT }
				points := u16(22)
				if ls,yes := xml_child(doc,tx,"lstStyle"); yes {
					if lvl,yes:=xml_child(doc,ls,"lvl1pPr"); yes {
						if pr,yes:=xml_child(doc,lvl,"defRPr");yes {
							if v,yes:=strconv.parse_int(xml_attr(doc,pr,"sz"));yes { points=u16(clamp(v/100,1,400)) }
						}
					}
				}
				box, e := deck.insert_text_box(d, s.id, rect, {}, points = points)
				if e == .Deck_Full { import_report_add(report, .Too_Many_Objects, place); continue }
				if e != .None || !import_text_body(doc, tx, &deck.text_box(s, box).field, d.allocator,&d.fonts) { return false }
				deck.text_box(s, box).locked = locked
				deck.text_box(s, box).body_props.valign = pptx_anchor(doc, tx)
				deck.text_box(s, box).transform = object_transform(doc, id, item.xf)
				apply_cnvpr(doc, id, s, box)
				made = box
			} else if pr, yes := xml_child(doc, nv,"nvPr"); yes {
				if ph, yes := xml_child(doc, pr,"ph"); yes {
					// A placeholder is read upright (transform.odin).
					if object_transform(doc, id, item.xf).rotation != 0 { import_report_add(report, .Rotation, place) }
					f: ^deck.Field
					ph_kind: deck.Placeholder_Type
					switch xml_attr(doc, ph,"type") {
					case "title","ctrTitle": f, ph_kind = deck.title_field(s), .Title
					case "body": f, ph_kind = deck.body_field(s), .Body
					case "subTitle": f, ph_kind = deck.body_field(s), .Subtitle
					case "obj","": f, ph_kind = deck.body_field(s), .Object
					case: continue
					}
					// The first title and the first body-like placeholder are the
					// slide's own title and body; each further one keeps its text
					// as a placeholder of its own.
					seen := f == deck.title_field(s) ? &seen_title : &seen_body
					if seen^ {
						ph_index := u32(0)
						if v, ok := strconv.parse_int(xml_attr(doc, ph, "idx")); ok && v >= 0 && v <= int(max(u32)) { ph_index = u32(v) }
						if !placed {
							m, l := deck.slide_master_layout(d, s)
							rect = deck.layout_placeholder_rect(m, l, ph_kind, ph_index)
						}
						extra, e := deck.append_placeholder(d, s, ph_kind, ph_index, rect, placed)
						if e == .Deck_Full { continue }
						if e != .None || !import_text_body(doc, tx, &extra.field, d.allocator, &d.fonts) { return false }
						extra.locked = locked
						extra.body_props.valign = pptx_anchor(doc, tx)
						apply_cnvpr(doc, id, s, extra.field.info.id)
						made = extra.field.info.id
						has_placeholder = true
						continue
					}
					seen^ = true
					has_placeholder = true
					own := f == deck.title_field(s) ? deck.title_ph(s) : deck.body_ph(s)
					own.body_props.valign = pptx_anchor(doc, tx)
					if deck.change_layer(d, {id = f.info.id, base_revision = f.revision}, deck.layer_count(s)-1, {}).err != .None { return false }
					// Applied after the loop, since a locked placeholder cannot be restacked.
					if f == deck.title_field(s) { title_locked = locked } else { body_locked = locked }
					apply_cnvpr(doc, id, s, f.info.id)
					made = f.info.id
				} else if !import_graphic(doc, id, rect, d, s, report, place, locked, &made, item.xf) {
					// Some producers attach an empty text body to a graphic.
					return false
				}
			}
		}
		break
	}
	// Each group shape read becomes a group, innermost first.
	for gi := len(groups) - 1; gi >= 0; gi -= 1 {
		objects: [dynamic]dagda.Object_Id
		defer delete(objects)
		for m in members {
			in_group := false
			for at := m.group; at >= 0; at = groups[at].parent { if at == gi { in_group = true; break } }
			if in_group { append(&objects, m.object) }
		}
		// Hiding a group shape hides its members.
		if _, hidden := cnvpr_meta(doc, groups[gi].id); hidden {
			for object in objects { if _, flag := deck.object_meta(s, object); flag != nil { flag^ = true } }
		}
		_ = add_import_group(d, s, doc, groups[gi].id, objects[:])
	}
	deck.title_ph(s).locked, deck.body_ph(s).locked = title_locked, body_locked
	if !has_placeholder {
		s.layout = .Blank
		s.layout_id = deck.layout_id_for_preset(d, .Blank)
		deck.title_ph(s).present = len(deck.title_field(s).text) > 0
		deck.title_ph(s).has_rect = true
		deck.body_ph(s).present = len(deck.body_field(s).text) > 0
		deck.body_ph(s).has_rect = true
	}
	return true
}
import_placeholders :: proc(d: ^Xml_Doc, slide: ^deck.Slide, notes: bool, alloc: mem.Allocator, fonts:^deck.Font_Table) -> bool {
	seen_title, seen_body := false, false
	for el, i in d.nodes {
		if xml_node_tag(el) != "sp" { continue }
		id := Xml_Id(i)
		tx, found := xml_child(d, id, "txBody")
		if !found { continue }
		nv, ok := xml_child(d, id, "nvSpPr"); if !ok { continue }
		pr, has := xml_child(d, nv, "nvPr"); if !has { continue }
		ph, placeholder := xml_child(d, pr, "ph")
		if !placeholder { continue }
		kind := xml_attr(d, ph, "type")
		field: ^deck.Field
		if notes {
			if kind != "body" { continue }
			field = &slide.notes
		} else {
			switch kind {
			case "title", "ctrTitle": field = deck.title_field(slide)
			case "body", "subTitle", "obj", "": field = deck.body_field(slide)
			case: continue
			}
		}
		seen := field == deck.title_field(slide) ? &seen_title : &seen_body
		if seen^ { continue }
		seen^ = true
		if !import_text_body(d, tx, field, alloc,fonts) { return false }
	}
	return true
}

// Import title, content and notes placeholders into a fresh document. Loading
// its native encoding adopts it atomically and preserves observers on target.
// import_background reads a slide's own <p:bg>: a solid colour (sRGB or a
// theme colour) or a picture, filling the slide or fitted inside it. A
// colour the slide would have anyway stays inherited, so a deck that comes
// back from its own export still follows its theme. Gradients, patterns
// and background references are left to the layout.
@(private = "file")
import_background :: proc(pkg: ^Pptx_Package, part: string, doc: ^Xml_Doc, d: ^deck.Deck, s: ^deck.Slide, report: ^Import_Report, place: string) -> bool {
	csld, has_csld := xml_child(doc, 0, "cSld"); if !has_csld { return true }
	bg, has_bg := xml_child(doc, csld, "bg"); if !has_bg { return true }
	pr, has_pr := xml_child(doc, bg, "bgPr"); if !has_pr { return true }
	if fill, solid := xml_child(doc, pr, "solidFill"); solid {
		color: deck.Color_Value
		if rgb, found := xml_child(doc, fill, "srgbClr"); found {
			c, valid := strconv.parse_uint(xml_attr(doc, rgb, "val"), 16)
			if !valid || c > 0xFFFFFF { return true }
			color = deck.color_from_rgba({u8(c >> 16), u8(c >> 8), u8(c), 255})
		} else if scheme, is_scheme := xml_child(doc, fill, "schemeClr"); is_scheme {
			Named :: struct { name: string, role: deck.Color_Role }
			NAMES :: [?]Named{
				{"bg1", .Bg1}, {"lt1", .Bg1}, {"tx1", .Tx1}, {"dk1", .Tx1}, {"bg2", .Bg2}, {"lt2", .Bg2}, {"tx2", .Tx2}, {"dk2", .Tx2},
				{"accent1", .Accent1}, {"accent2", .Accent2}, {"accent3", .Accent3}, {"accent4", .Accent4}, {"accent5", .Accent5},
				{"accent6", .Accent6}, {"hlink", .Hlink}, {"folHlink", .Fol_Hlink},
			}
			val := xml_attr(doc, scheme, "val")
			role: deck.Color_Role
			known := false
			for named in NAMES { if named.name == val { role, known = named.role, true } }
			if !known { return true }
			color = deck.color_scheme(role)
		} else {
			return true
		}
		inherited := deck.resolve_background(d, s).color
		if s.background.kind == .Inherit && deck.resolve_color(d, s, color) == inherited && color.kind != .Scheme { return true }
		res := deck.set_slide_background(d, s.id, deck.solid_background(color), {})
		return res.err == .None
	}
	fill, has_fill := xml_child(doc, pr, "blipFill"); if !has_fill { return true }
	blip, has_blip := xml_child(doc, fill, "blip"); if !has_blip { return true }
	rid := xml_attr(doc, blip, "r:embed")
	if rid == "" { return true }
	rels := part_relations(pkg, part)
	defer if rels != nil { xml_free(rels) }
	data: [dynamic]u8
	defer delete(data)
	if got := pptx_picture(pkg, d, related_part(rels, part, rid, "/image"), &data); got != .Ok {
		import_picture_note(report, got, place)
		return true
	}
	// Insets on the stretch's fill rectangle fit the picture inside the
	// slide; otherwise it fills it.
	fit := deck.Background_Fit.Fill
	if stretch, has_stretch := xml_child(doc, fill, "stretch"); has_stretch {
		if rect, has_rect := xml_child(doc, stretch, "fillRect"); has_rect {
			for side in ([4]string{"l", "t", "r", "b"}) {
				if n, ok := strconv.parse_int(xml_attr(doc, rect, side)); ok && n > 0 { fit = .Fit }
			}
		}
	}
	res := deck.set_slide_background(d, s.id, deck.picture_background({}, fit), {}, data[:])
	return res.err == .None || res.err == .Invalid_Position
}

// TODO(#90): comment parts are not imported yet; see the note on
// export_pptx_bytes.
import_pptx :: proc(target: ^deck.Deck, bytes: []u8) -> bool {
	return import_pptx_report(target, bytes, nil)
}

// import_pptx_report is import_pptx that also says, in report, what the
// file had that the deck could only approximate or had to leave out. A
// file whose template is its own brings its themes, masters and layouts
// (see pptx_template.odin); one without, or one VisiDeck wrote itself,
// keeps the deck's built-in masters and layouts.
import_pptx_report :: proc(target: ^deck.Deck, bytes: []u8, report: ^Import_Report) -> bool {
	return import_pptx_limits(target, bytes, report, PPTX_LIMITS)
}

// import_pptx_limits is import_pptx_report within limits other than
// PPTX_LIMITS, for a caller that wants to spend less on a file it does not
// trust. When a file meets a limit, report.limit says which: with false,
// that is why the file was refused; with true, parts over it were left
// out.
import_pptx_limits :: proc(target: ^deck.Deck, bytes: []u8, report: ^Import_Report, limits: Pptx_Limits) -> bool {
	local: Import_Report
	report := report != nil ? report : &local
	report^ = {}
	package_state := Pptx_Package{limits = limits}
	pkg := &package_state
	defer report.limit = pkg.limit
	// Opening reads and checks the whole central directory, which is
	// linear in the file's size; the caller bounds that.
	opened, err := opc.open(bytes, pptx_open_limits(limits))
	if err != .None {
		#partial switch err {
		case .Too_Many_Parts: pkg.limit = .Entries
		case: pkg.limit = pptx_xml_limit(err)
		}
		return false
	}
	pkg.opc = opened
	defer opc.close(&pkg.opc)
	main_part :: "ppt/presentation.xml"
	pres := pptx_xml(pkg, main_part)
	if pres == nil { return false }
	defer xml_free(pres)
	rels := part_relations(pkg, main_part)
	if rels == nil { return false }
	defer xml_free(rels)
	d: deck.Deck
	if deck.init(&d, {"", ""}) != .None { return false }
	defer deck.destroy(&d)
	// The deck keeps the file's slide size (#23), its built-in masters
	// adapted to it as a size change adapts them. A size VisiDeck cannot
	// keep (outside 1–56 in) is stretched to 16:9 and noted.
	if cx, cy, stretch := pptx_slide_size(pres); stretch {
		report.slide_cx, report.slide_cy = cx, cy
		import_report_add(report, .Slide_Size, "")
	} else if cx != i64(deck.SLIDE_WIDTH_EMU) || cy != i64(deck.SLIDE_HEIGHT_EMU) {
		if deck.set_slide_size(&d, i32(cx), i32(cy), {}).err != .None { return false }
	}
	if pptx_is_plain(pkg, pres, rels) {
		if !import_pptx_plain(pkg, pres, rels, &d, report) { return false }
	} else {
		if !import_pptx_template(pkg, pres, rels, &d, report) { return false }
	}
	data, e := deck.save(&d)
	if e != .None { return false }
	defer delete(data)
	return deck.load(target, data) == .None
}

// pptx_slide_size is the file's slide size in EMU (16:9 when it gives
// none or one that is not a number); stretch is true when VisiDeck cannot
// keep it and the slides are stretched to 16:9 instead.
pptx_slide_size :: proc(pres: ^Xml_Doc) -> (cx, cy: i64, stretch: bool) {
	cx, cy = i64(deck.SLIDE_WIDTH_EMU), i64(deck.SLIDE_HEIGHT_EMU)
	if len(pres.nodes) == 0 { return }
	sz := pml_child(pres, 0, "sldSz")
	if sz < 0 { return }
	x, ok_x := parse_i64(xml_attr(pres, sz, "cx"))
	y, ok_y := parse_i64(xml_attr(pres, sz, "cy"))
	if !ok_x || !ok_y || x <= 0 || y <= 0 { return }
	cx, cy = x, y
	stretch = x > i64(max(i32)) || y > i64(max(i32)) || !deck.valid_slide_dimensions(i32(x), i32(y))
	return
}

// import_pptx_plain reads the slides of a file without a template of its
// own into d, on the deck's built-in masters and layouts.
@(private = "file")
import_pptx_plain :: proc(pkg: ^Pptx_Package, pres: ^Xml_Doc, rels: ^Xml_Doc, d: ^deck.Deck, report: ^Import_Report) -> bool {
	main_part :: "ppt/presentation.xml"
	// The master's header and footer are the deck's.
	if master := related_part(rels, main_part, "", "/slideMaster"); master != "" {
		if doc := pptx_xml(pkg, master); doc != nil {
			defer xml_free(doc)
			hf: Pptx_Header_Footer
			if read_master_header_footer(doc, &hf) {
				if deck.apply_header_footer_to_all(d, d.order[0], pptx_header_footer_settings(&hf), {}).err != .None { return false }
			}
		}
	}
	count := 0
	// The slides are p:sldIdLst's entries. Sections (p14:sectionLst)
	// only group them under names, which the deck has no place for: their
	// slides are all in the list, so the grouping is left behind.
	for id in pml_list(pres, "sldIdLst", "sldId") {
		if count == deck.MAX_SLIDES {
			import_report_add(report, .Too_Many_Slides, "")
			continue
		}
		rid := xml_rel_id(pres, pres.nodes[id])
		if rid == "" { return false }
		part := related_part(rels, main_part, rid, "/slide")
		place := fmt.tprintf("on slide %d", count + 1)
		doc := pptx_xml(pkg, part)
		if doc == nil { return false }
		defer xml_free(doc)
		if count >= d.count { if _, e := deck.add_slide(d, "", {}); e != .None { return false } }
		s := deck.slide_by_id(d, d.order[count])
		// <p:sld show="0"> marks a hidden slide.
		if len(doc.nodes) > 0 && xml_tag(doc, 0) == "sld" {
			show := xml_attr(doc, 0, "show")
			s.hidden = show == "0" || show == "false"
			// showMasterSp="0" is Hide Background Graphics.
			master_shapes := xml_attr(doc, 0, "showMasterSp")
			s.show_master_shapes = !(master_shapes == "0" || master_shapes == "false")
			if !import_background(pkg, part, doc, d, s, report, place) { return false }
		}
		// The slide's own text takes its hyperlinks (pptx_links.odin).
		link_rels := part_relations(pkg, part)
		pptx_links_in_begin(link_rels, d)
		imported := import_placeholders(doc, s, false, d.allocator,&d.fonts) && import_slide_objects(pkg, part, doc, d, s, report, place)
		pptx_links_in_end()
		xml_free(link_rels)
		if !imported { return false }
		// A slide whose date, footer or slide number differ from the
		// deck's has its own.
		hf: Pptx_Header_Footer
		read_header_footer_placeholders(doc, &hf)
		if settings := pptx_header_footer_settings(&hf); !shows_the_same(deck.resolve_header_footer(d, s), settings) {
			if deck.set_slide_header_footer(d, s.id, settings, {}).err != .None { return false }
		}
		if sr := part_relations(pkg, part); sr != nil {
			defer xml_free(sr)
			if np := related_part(sr, part, "", "/notesSlide"); np != "" {
				nd := pptx_xml(pkg, np)
				if nd == nil { return false }
				defer xml_free(nd)
				if !import_placeholders(nd, s, true, d.allocator,&d.fonts) { return false }
			}
		}
		count += 1
	}
	if count == 0 { return false }
	if count == 1 { if deck.delete_slide(d, d.order[1], {}) != .None { return false } }
	return true
}
