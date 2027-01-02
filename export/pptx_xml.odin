package export

import "core:strings"
import "office:opc"

// The importer reads every XML part with the office-formats parser
// (opc.xml_parse), which refuses DTDs and entities, non-UTF-8 text and
// undeclared prefixes, and stops at hard limits on depth, nodes,
// attributes and text. These helpers walk its tree the way the importer
// reads a part: by local name, prefixes aside, as DrawingML and
// PresentationML files use several for the same namespace.

Xml_Doc :: opc.Xml_Doc
// A node of an Xml_Doc, by index; the root element is 0.
Xml_Id :: int

// xml_parse_doc parses data with limits into a document of its own, or
// returns nil and the parser's error. Free the document with xml_free.
xml_parse_doc :: proc(data: []u8, limits := opc.DEFAULT_XML_LIMITS) -> (^Xml_Doc, opc.Error) {
	doc, err := opc.xml_parse(data, limits)
	if err != .None { return nil, err }
	out := new(Xml_Doc)
	if out == nil {
		opc.xml_destroy(&doc)
		return nil, .Alloc_Failed
	}
	out^ = doc
	return out, .None
}

// xml_parse_text is xml_parse_doc for text under the default limits, for
// tests and the importer's own small documents.
xml_parse_text :: proc(text: string) -> ^Xml_Doc {
	doc, _ := xml_parse_doc(transmute([]u8)text)
	return doc
}

xml_free :: proc(doc: ^Xml_Doc) {
	if doc == nil { return }
	opc.xml_destroy(doc)
	free(doc)
}

// xml_node_tag is an element's local name; "" for text.
xml_node_tag :: proc(n: opc.Xml_Node) -> string {
	return n.kind == .Element ? n.local : ""
}

xml_tag :: proc(d: ^Xml_Doc, id: Xml_Id) -> string {
	return xml_node_tag(d.nodes[id])
}

// xml_element is id when that node is an element.
xml_element :: proc(d: ^Xml_Doc, id: Xml_Id) -> (Xml_Id, bool) {
	return id, d.nodes[id].kind == .Element
}

// xml_text_node is the text of id when that node is text.
xml_text_node :: proc(d: ^Xml_Doc, id: Xml_Id) -> (string, bool) {
	n := &d.nodes[id]
	return n.text, n.kind == .Text
}

// xml_first is parent's first child element, or -1.
xml_first :: proc(d: ^Xml_Doc, parent: Xml_Id) -> Xml_Id {
	for id := d.nodes[parent].first_child; id >= 0; id = d.nodes[id].next_sibling {
		if d.nodes[id].kind == .Element { return id }
	}
	return -1
}

// xml_child is parent's first child element named name.
xml_child :: proc(d: ^Xml_Doc, parent: Xml_Id, name: string) -> (Xml_Id, bool) {
	for id := d.nodes[parent].first_child; id >= 0; id = d.nodes[id].next_sibling {
		if xml_tag(d, id) == name { return id, true }
	}
	return 0, false
}

// xml_attr is the value of id's attribute key, or "". A key with no
// prefix is an attribute without a namespace, as DrawingML writes its own
// ("val", "sz"); "r:" names one in the relationships namespace ("r:embed").
xml_attr :: proc(d: ^Xml_Doc, id: Xml_Id, key: string) -> string {
	ns := opc.Namespace.None
	local := key
	if prefix, sep, rest := strings.partition(key, ":"); sep != "" {
		if prefix != "r" { return "" }
		ns, local = .R, rest
	}
	val, _ := opc.xml_attr(d, id, ns, local)
	return val
}

xml_node_attrs :: proc(d: ^Xml_Doc, n: opc.Xml_Node) -> []opc.Xml_Attr {
	return d.attrs[n.attr_start:][:n.attr_count]
}

// pml_child is parent's first child element in the PresentationML
// namespace named name (transitional or strict), or -1.
pml_child :: proc(d: ^Xml_Doc, parent: Xml_Id, name: string) -> Xml_Id {
	for id := d.nodes[parent].first_child; id >= 0; id = d.nodes[id].next_sibling {
		n := &d.nodes[id]
		if n.kind == .Element && n.ns == .P && n.local == name { return id }
	}
	return -1
}

// pml_list is the entries of one of the id lists under a PresentationML
// part's root (p:sldIdLst > p:sldId in presentation.xml, p:sldMasterIdLst
// > p:sldMasterId, p:sldLayoutIdLst > p:sldLayoutId in a master), in
// order, allocated in the temp allocator. Only these name slides, masters
// and layouts: an element of the same local name elsewhere, such as the
// p14:sldId entries of a section list in the extension list, does not.
pml_list :: proc(d: ^Xml_Doc, list, entry: string) -> []Xml_Id {
	if len(d.nodes) == 0 || d.nodes[0].kind != .Element || d.nodes[0].ns != .P { return nil }
	lst := pml_child(d, 0, list)
	if lst < 0 { return nil }
	out := make([dynamic]Xml_Id, context.temp_allocator)
	for id := d.nodes[lst].first_child; id >= 0; id = d.nodes[id].next_sibling {
		n := &d.nodes[id]
		if n.kind == .Element && n.ns == .P && n.local == entry { append(&out, id) }
	}
	return out[:]
}

// xml_rel_id is a list entry's relationship id (r:id on p:sldId,
// p:sldMasterId, p:sldLayoutId): its last namespaced "id" attribute.
xml_rel_id :: proc(d: ^Xml_Doc, n: opc.Xml_Node) -> string {
	rid := ""
	for a in xml_node_attrs(d, n) {
		if a.ns != .None && a.local == "id" { rid = a.value }
	}
	return rid
}
