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

pptx_style :: proc(d: ^xml.Document, props: xml.Element_ID, base: u8) -> u8 {
	bits := base
	for name, i in ([3]string{"b", "i", "u"}) {
		v := xml_attr(d, props, name)
		if v == "" { continue }
		flag := u8(1 << uint(i))
		if v == "0" || v == "false" || v == "none" { bits &~= flag } else { bits |= flag }
	}
	return bits
}

import_text_body :: proc(d: ^xml.Document, body: xml.Element_ID, f: ^deck.Field, alloc: mem.Allocator) -> bool {
	text := strings.builder_make(allocator = alloc)
	defer strings.builder_destroy(&text)
	f.format.runs.allocator, f.format.aligns.allocator = alloc, alloc
	paragraph := 0
	for value in d.elements[body].value {
		p, ok := value.(xml.Element_ID)
		if !ok || xml_name(d.elements[p].ident) != "p" { continue }
		if paragraph > 0 { strings.write_byte(&text, '\n') }
		alignment := dagda.Label_H_Align.Left
		default_style: u8
		if prop, has := xml_child(d, p, "pPr"); has {
			key := xml_attr(d, prop, "algn")
			if key == "ctr" || key == "r" {
				alignment = key == "ctr" ? .Center : .Right
				if _, e := append(&f.format.aligns, dagda.Text_Paragraph_Align{paragraph, alignment}); e != nil { return false }
			}
			if _, bullet := xml_child(d, prop, "buChar"); bullet {
				level, _ := strconv.parse_int(xml_attr(d, prop, "lvl"))
				for _ in 0..<clamp(level, 0, 8) { strings.write_string(&text, "  ") }
				strings.write_string(&text, "• ")
			}
			if pr, found := xml_child(d, prop, "defRPr"); found { default_style = pptx_style(d, pr, 0) }
		}
		for child in d.elements[p].value {
			run, is_el := child.(xml.Element_ID)
			if !is_el { continue }
			kind := xml_name(d.elements[run].ident)
			if kind == "br" {
				strings.write_byte(&text, '\n')
				paragraph += 1
				if alignment != .Left {
					if _, err := append(&f.format.aligns, dagda.Text_Paragraph_Align{paragraph, alignment}); err != nil { return false }
				}
				continue
			}
			if kind != "r" && kind != "fld" { continue }
			bits := default_style
			if pr, found := xml_child(d, run, "rPr"); found { bits = pptx_style(d, pr, bits) }
			t, found := xml_child(d, run, "t")
			if !found { continue }
			at := strings.builder_len(text)
			for val in d.elements[t].value {
				if chars, is_text := val.(string); is_text { strings.write_string(&text, chars) }
			}
			if !deck.add_run(&f.format, at, strings.builder_len(text), bits) { return false }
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
			if !deck.add_run(&f.format, at, at + len(cluster), deck.style_at(raw, at)) { return false }
		}
	}
	bytes, e := deck.clone_text(strings.to_string(text), alloc)
	if e != .None { return false }
	delete(f.text, alloc)
	f.text = bytes
	return true
}

import_placeholders :: proc(d: ^xml.Document, slide: ^deck.Slide, notes: bool, alloc: mem.Allocator) -> bool {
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
			case "title", "ctrTitle": field = &slide.title
			case "body", "subTitle", "obj", "": field = &slide.body
			case: continue
			}
		}
		seen := field == &slide.title ? &seen_title : &seen_body
		if seen^ { continue }
		seen^ = true
		if !import_text_body(d, tx, field, alloc) { return false }
	}
	return true
}

// Import title, content and notes placeholders into a fresh document. Loading
// its native encoding adopts it atomically and preserves observers on target.
import_pptx :: proc(target: ^deck.Deck, bytes: []u8) -> bool {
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
	count := 0
	for el in pres.elements {
		if xml_name(el.ident) != "sldId" { continue }
		if count == deck.MAX_SLIDES { return false }
		rid: string
		for a in el.attribs { if strings.has_suffix(a.key, ":id") { rid = a.val } }
		if rid == "" { return false }
		part := related_part(rels, main_part, rid, "/slide")
		doc := pptx_xml(&z, part)
		if doc == nil { return false }
		defer xml.destroy(doc)
		if count >= d.count { if _, e := deck.add_slide(&d, "", {}); e != .None { return false } }
		s := deck.slide_by_id(&d, d.order[count])
		if !import_placeholders(doc, s, false, d.allocator) { return false }
		if sr := part_relations(&z, part); sr != nil {
			defer xml.destroy(sr)
			if np := related_part(sr, part, "", "/notesSlide"); np != "" {
				nd := pptx_xml(&z, np)
				if nd == nil { return false }
				defer xml.destroy(nd)
				if !import_placeholders(nd, s, true, d.allocator) { return false }
			}
		}
		count += 1
	}
	if count == 0 { return false }
	if count == 1 { if deck.delete_slide(&d, d.order[1], {}) != .None { return false } }
	data, e := deck.save(&d)
	if e != .None { return false }
	defer delete(data)
	return deck.load(target, data) == .None
}
