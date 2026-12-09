package export

import "core:archive/zip"
import "core:encoding/xml"
import "core:fmt"
import "core:mem"
import path "core:path/slashpath"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import "dagda:dagda"
import deck "../deck"

// OPC part names are ZIP members. Resolve relationships within the package;
// the importer never extracts to disk or follows external relationships.
pptx_xml :: proc(z: ^zip.Reader, name: string) -> ^xml.Document {
	entry, e := zip.find(z, name)
	if e != nil || entry.size < 0 || entry.size > 64 * 1024 * 1024 { return nil }
	data: [dynamic]u8
	defer delete(data)
	if zip.extract(z, entry.handle, &data) != nil { return nil }
	doc, err := xml.parse(data[:])
	if err != .None {
		if doc != nil { xml.destroy(doc) }
		return nil
	}
	return doc
}

xml_name :: proc(tag: string) -> string {
	_, sep, local := strings.partition(tag, ":")
	return sep == "" ? tag : local
}

xml_child :: proc(d: ^xml.Document, parent: xml.Element_ID, name: string) -> (xml.Element_ID, bool) {
	for value in d.elements[parent].value {
		if i, ok := value.(xml.Element_ID); ok && xml_name(d.elements[i].ident) == name { return i, true }
	}
	return 0, false
}

xml_attr :: proc(d: ^xml.Document, id: xml.Element_ID, key: string) -> string {
	val, _ := xml.find_attribute_val_by_key(d, id, key)
	return val
}

part_relations :: proc(z: ^zip.Reader, part: string) -> ^xml.Document {
	name := fmt.aprintf("%s/_rels/%s.rels", path.dir(part, context.temp_allocator), path.base(part), allocator = context.temp_allocator)
	return pptx_xml(z, name)
}

related_part :: proc(rels: ^xml.Document, part, id, kind: string) -> string {
	if rels == nil { return "" }
	for el, i in rels.elements {
		if xml_name(el.ident) != "Relationship" { continue }
		idx := xml.Element_ID(i)
		if (id != "" && xml_attr(rels, idx, "Id") != id) || !strings.has_suffix(xml_attr(rels, idx, "Type"), kind) || xml_attr(rels, idx, "TargetMode") == "External" { continue }
		target := xml_attr(rels, idx, "Target")
		if strings.has_prefix(target, "/") { return target[1:] }
		return path.join({path.dir(part, context.temp_allocator), target}, context.temp_allocator)
	}
	return ""
}

pptx_style :: proc(d: ^xml.Document, props: xml.Element_ID, base: deck.Character, fonts:^deck.Font_Table) -> (style:deck.Character,ok:bool) {
	style=base
	bits := base.bits
	for name, i in ([3]string{"b", "i", "u"}) {
		v := xml_attr(d, props, name)
		if v == "" { continue }
		flag := u8(1 << uint(i))
		if v == "0" || v == "false" || v == "none" { bits &~= flag } else { bits |= flag }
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
import_text_body :: proc(d: ^xml.Document, body: xml.Element_ID, f: ^deck.Field, alloc: mem.Allocator, fonts:^deck.Font_Table, shape := false) -> bool {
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
	for value in d.elements[body].value {
		p, ok := value.(xml.Element_ID)
		if !ok || xml_name(d.elements[p].ident) != "p" { continue }
		if paragraph > 0 { strings.write_byte(&text, '\n') }
		alignment := dagda.Label_H_Align.Left
		default_style: deck.Character
		prop, has_prop := xml_child(d, p, "pPr")
		if has_prop {
			key := xml_attr(d, prop, "algn")
			if key == "ctr" || key == "r" { alignment = key == "ctr" ? .Center : .Right }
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
		for child in d.elements[p].value {
			run, is_el := child.(xml.Element_ID)
			if !is_el { continue }
			kind := xml_name(d.elements[run].ident)
			if kind == "br" {
				strings.write_byte(&text, '\n')
				paragraph += 1
				if !record(f, paragraph, alignment, shape) { return false }
				continue
			}
			if kind != "r" && kind != "fld" { continue }
			bits := default_style
			if pr, found := xml_child(d, run, "rPr"); found { valid:bool; bits,valid = pptx_style(d,pr,bits,fonts); if !valid { return false } }
			t, found := xml_child(d, run, "t")
			if !found { continue }
			at := strings.builder_len(text)
			for val in d.elements[t].value {
				if chars, is_text := val.(string); is_text { strings.write_string(&text, chars) }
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
pptx_anchor :: proc(doc: ^xml.Document, tx: xml.Element_ID) -> deck.Text_V_Align {
	pr, has := xml_child(doc, tx, "bodyPr")
	if !has { return .Inherit }
	switch xml_attr(doc, pr, "anchor") {
	case "ctr": return .Middle
	case "b": return .Bottom
	}
	return .Inherit
}

// Resolve the transform on this shape only. Its rectangle is already in EMU.
import_rect :: proc(doc: ^xml.Document, id: xml.Element_ID) -> (r: deck.Box_Rect, ok: bool) {
	pr := xml_child(doc, id,"spPr") or_return
	x := xml_child(doc, pr,"xfrm") or_return
	off := xml_child(doc, x,"off") or_return
	ext := xml_child(doc, x,"ext") or_return
	for name, i in ([4]string{"x","y","cx","cy"}) {
		token := xml_attr(doc, i<2 ? off : ext, name)
		read: int
		v, valid := strconv.parse_int(token, 10, &read)
		if !valid || read != len(token) || i64(i32(v)) != i64(v) { return {}, false }
		switch i { case 0:r.x = i32(v); case 1:r.y = i32(v); case 2:r.width = i32(v); case 3:r.height = i32(v) }
	}
	return r, deck.valid_rect(r)
}

shape_paint :: proc(doc:^xml.Document,parent:xml.Element_ID) -> dagda.Color {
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
import_shape_text :: proc(doc: ^xml.Document, tx: xml.Element_ID, d: ^deck.Deck) -> (text: deck.Shape_Text, ok: bool) {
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
cnvpr_meta :: proc(doc: ^xml.Document, object: xml.Element_ID) -> (name: deck.Name_Text, hidden: bool) {
	for v in doc.elements[object].value {
		nv, ok := v.(xml.Element_ID)
		if !ok || !strings.has_prefix(xml_name(doc.elements[nv].ident), "nv") { continue }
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
	     "Straight Connector", "Connector", "Picture", "Text Box", "TextBox", "Shape", "Google Shape":
		return true
	}
	return false
}

// apply_cnvpr gives an imported slide object the name and hidden flag read
// from its element. hide_too hides it as well, for a member of a hidden group.
apply_cnvpr :: proc(doc: ^xml.Document, element: xml.Element_ID, s: ^deck.Slide, object: dagda.Object_Id, hide_too := false) {
	name, hidden := cnvpr_meta(doc, element)
	stored, flag := deck.object_meta(s, object)
	if stored == nil { return }
	if name.length > 0 { stored^ = name }
	flag^ = hidden || hide_too
}

// An object whose locks forbid moving or resizing it is imported locked.
pptx_locked :: proc(doc: ^xml.Document, nonvisual: xml.Element_ID, tag: string) -> bool {
	locks, found := xml_child(doc, nonvisual, tag)
	if !found { return false }
	for attr in ([2]string{"noMove", "noResize"}) {
		v := xml_attr(doc, locks, attr)
		if v == "1" || v == "true" { return true }
	}
	return false
}

import_graphic :: proc(doc:^xml.Document,id:xml.Element_ID,r:deck.Box_Rect,d:^deck.Deck,s:^deck.Slide,locked:=false) -> bool {
	props,ok:=xml_child(doc,id,"spPr"); if !ok { return true }
	geom,found:=xml_child(doc,props,"prstGeom"); if !found { return true }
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
	case "ellipse": sh.kind=.Ellipse
	case "line":
		sh.kind=.Line
		sh.line_ends=12
		if xf,ok:=xml_child(doc,props,"xfrm");ok {
			if xml_attr(doc,xf,"flipH")=="1" { sh.line_ends~=5 }
			if xml_attr(doc,xf,"flipV")=="1" { sh.line_ends~=10 }
		}
		if r.width==0 { sh.rect.width=1;sh.line_ends &~= 5 }
		if r.height==0 { sh.rect.height=1;sh.line_ends &~= 10 }
	case: return true
	}
	if !deck.valid_rect(sh.rect) { return true }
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
	if e==.None && locked {
		if _,live,_:=deck.find_shape(d,shape_id); live!=nil { live.locked=true }
	}
	if e==.None { apply_cnvpr(doc, id, s, shape_id) }
	return e==.None
}

import_slide_objects :: proc(z: ^zip.Reader, part: string, doc: ^xml.Document, d: ^deck.Deck, s: ^deck.Slide) -> bool {
	rels := part_relations(z, part)
	defer if rels != nil { xml.destroy(rels) }
	has_placeholder := false
	title_locked, body_locked := false, false
	seen_title, seen_body := false, false
	for el in doc.elements {
		if xml_name(el.ident) != "spTree" { continue }
		for child in el.value {
			id, ok := child.(xml.Element_ID)
			if !ok { continue }
			rect, placed := import_rect(doc, id)
			kind := xml_name(doc.elements[id].ident)
			if kind == "pic" && placed {
				fill, found := xml_child(doc, id,"blipFill"); if !found { continue }
				blip, has_blip := xml_child(doc, fill,"blip"); if !has_blip { continue }
				rid := xml_attr(doc, blip,"r:embed")
				if rid == "" { continue }
				name := related_part(rels, part, rid,"/image")
				entry, e := zip.find(z, name)
				if e != nil || entry.size<0 || entry.size>deck.MAX_PICTURE_BYTES { return false }
				data: [dynamic]u8
				defer delete(data)
				if zip.extract(z, entry.handle, &data) != nil { return false }
				if !deck.picture_format_ok(data[:]) { continue }
				shape := deck.Shape{kind=.Picture, rect=rect}
				if crop, has_crop := xml_child(doc, fill, "srcRect"); has_crop {
					sides: [4]int
					for side, i in ([4]string{"l","t","r","b"}) {
						value := xml_attr(doc, crop, side)
						if value == "" { continue }
						n, ok := strconv.parse_int(value)
						if !ok { sides[i] = -1; break }
						sides[i] = n
					}
					if full, ok := expand_picture_rect(rect, sides); ok { shape.rect = full }
				}
				pic_id, err := deck.insert_shape(d, s.id, shape, {}, data[:])
				if err != .None { return false }
				apply_cnvpr(doc, id, s, pic_id)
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
				if !import_graphic(doc,id,rect,d,s,locked) { return false }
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
				if e != .None || !import_text_body(doc, tx, &deck.text_box(s, box).field, d.allocator,&d.fonts) { return false }
				deck.text_box(s, box).locked = locked
				deck.text_box(s, box).body_props.valign = pptx_anchor(doc, tx)
				apply_cnvpr(doc, id, s, box)
			} else if pr, yes := xml_child(doc, nv,"nvPr"); yes {
				if ph, yes := xml_child(doc, pr,"ph"); yes {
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
				} else if !import_graphic(doc, id, rect, d, s, locked) {
					// Some producers attach an empty text body to a graphic.
					return false
				}
			}
		}
		break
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
import_placeholders :: proc(d: ^xml.Document, slide: ^deck.Slide, notes: bool, alloc: mem.Allocator, fonts:^deck.Font_Table) -> bool {
	seen_title, seen_body := false, false
	for el, i in d.elements {
		if xml_name(el.ident) != "sp" { continue }
		id := xml.Element_ID(i)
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
import_background :: proc(z: ^zip.Reader, part: string, doc: ^xml.Document, d: ^deck.Deck, s: ^deck.Slide) -> bool {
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
	rels := part_relations(z, part)
	defer if rels != nil { xml.destroy(rels) }
	name := related_part(rels, part, rid, "/image")
	entry, e := zip.find(z, name)
	if e != nil || entry.size < 0 || entry.size > deck.MAX_PICTURE_BYTES { return true }
	data: [dynamic]u8
	defer delete(data)
	if zip.extract(z, entry.handle, &data) != nil || !deck.picture_format_ok(data[:]) { return true }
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

import_pptx :: proc(target: ^deck.Deck, bytes: []u8) -> bool {
	return import_pptx_report(target, bytes, nil)
}

// import_pptx_report is import_pptx that also says, in report, what the
// file had that the deck could only approximate or had to leave out. A
// file whose template is its own brings its themes, masters and layouts
// (see pptx_template.odin); one without, or one VisiDeck wrote itself,
// keeps the deck's built-in masters and layouts.
import_pptx_report :: proc(target: ^deck.Deck, bytes: []u8, report: ^Import_Report) -> bool {
	if report != nil { report^ = {} }
	z: zip.Reader
	if zip.open(&z, bytes) != nil { return false }
	defer zip.close(&z)
	main_part :: "ppt/presentation.xml"
	pres := pptx_xml(&z, main_part)
	if pres == nil { return false }
	defer xml.destroy(pres)
	rels := part_relations(&z, main_part)
	if rels == nil { return false }
	defer xml.destroy(rels)
	d: deck.Deck
	if deck.init(&d, {"", ""}) != .None { return false }
	defer deck.destroy(&d)
	if pptx_is_plain(&z, pres, rels) {
		if !import_pptx_plain(&z, pres, rels, &d) { return false }
	} else {
		local: Import_Report
		if !import_pptx_template(&z, pres, rels, &d, report != nil ? report : &local) { return false }
	}
	data, e := deck.save(&d)
	if e != .None { return false }
	defer delete(data)
	return deck.load(target, data) == .None
}

// import_pptx_plain reads the slides of a file without a template of its
// own into d, on the deck's built-in masters and layouts.
@(private = "file")
import_pptx_plain :: proc(z: ^zip.Reader, pres: ^xml.Document, rels: ^xml.Document, d: ^deck.Deck) -> bool {
	main_part :: "ppt/presentation.xml"
	// The master's header and footer are the deck's.
	if master := related_part(rels, main_part, "", "/slideMaster"); master != "" {
		if doc := pptx_xml(z, master); doc != nil {
			defer xml.destroy(doc)
			hf: Pptx_Header_Footer
			if read_master_header_footer(doc, &hf) {
				if deck.apply_header_footer_to_all(d, d.order[0], pptx_header_footer_settings(&hf), {}).err != .None { return false }
			}
		}
	}
	count := 0
	for el in pres.elements {
		if xml_name(el.ident) != "sldId" { continue }
		if count == deck.MAX_SLIDES { return false }
		rid: string
		for a in el.attribs { if strings.has_suffix(a.key, ":id") { rid = a.val } }
		if rid == "" { return false }
		part := related_part(rels, main_part, rid, "/slide")
		doc := pptx_xml(z, part)
		if doc == nil { return false }
		defer xml.destroy(doc)
		if count >= d.count { if _, e := deck.add_slide(d, "", {}); e != .None { return false } }
		s := deck.slide_by_id(d, d.order[count])
		// <p:sld show="0"> marks a hidden slide.
		if len(doc.elements) > 0 && xml_name(doc.elements[0].ident) == "sld" {
			show := xml_attr(doc, 0, "show")
			s.hidden = show == "0" || show == "false"
			// showMasterSp="0" is Hide Background Graphics.
			master_shapes := xml_attr(doc, 0, "showMasterSp")
			s.show_master_shapes = !(master_shapes == "0" || master_shapes == "false")
			if !import_background(z, part, doc, d, s) { return false }
		}
		if !import_placeholders(doc, s, false, d.allocator,&d.fonts) || !import_slide_objects(z, part, doc, d, s) { return false }
		// A slide whose date, footer or slide number differ from the
		// deck's has its own.
		hf: Pptx_Header_Footer
		read_header_footer_placeholders(doc, &hf)
		if settings := pptx_header_footer_settings(&hf); !shows_the_same(deck.resolve_header_footer(d, s), settings) {
			if deck.set_slide_header_footer(d, s.id, settings, {}).err != .None { return false }
		}
		if sr := part_relations(z, part); sr != nil {
			defer xml.destroy(sr)
			if np := related_part(sr, part, "", "/notesSlide"); np != "" {
				nd := pptx_xml(z, np)
				if nd == nil { return false }
				defer xml.destroy(nd)
				if !import_placeholders(nd, s, true, d.allocator,&d.fonts) { return false }
			}
		}
		count += 1
	}
	if count == 0 { return false }
	if count == 1 { if deck.delete_slide(d, d.order[1], {}) != .None { return false } }
	return true
}
