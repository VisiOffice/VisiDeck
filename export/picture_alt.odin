package export

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import deck "../deck"

// Alt text in .pptx (#28). A picture's description is the descr attribute
// of the cNvPr in its non-visual properties; a decorative picture carries
// the decorative extension there instead. Both are read back on import.

// The extension that marks a picture decorative, as .pptx readers know it.
PPTX_DECORATIVE_EXT_URI :: "{C183D7F6-B498-43B3-948B-1728B52AA6E4}"
PPTX_DECORATIVE_NS :: "http://schemas.microsoft.com/office/drawing/2017/decorative"

// write_picture_cnvpr writes a picture's cNvPr: its name as write_cnvpr
// does, its description as descr, and the decorative marker.
@(private)
write_picture_cnvpr :: proc(b: ^strings.Builder, id: int, sh: deck.Shape, number: int) {
	if len(sh.alt_text) == 0 && !sh.decorative {
		write_cnvpr(b, id, sh.name, sh.hidden, "Picture", number)
		return
	}
	fmt.sbprintf(b, `<p:cNvPr id="%d" name="`, id)
	own := sh.name
	if own.length > 0 {
		xml_write_escaped(b, deck.name_string(&own))
	} else {
		fmt.sbprintf(b, "Picture %d", number)
	}
	strings.write_string(b, `"`)
	if len(sh.alt_text) > 0 && !sh.decorative {
		strings.write_string(b, ` descr="`)
		xml_write_attr_escaped(b, string(sh.alt_text))
		strings.write_string(b, `"`)
	}
	if sh.hidden { strings.write_string(b, ` hidden="1"`) }
	if !sh.decorative {
		strings.write_string(b, `/>`)
		return
	}
	strings.write_string(b, `><a:extLst><a:ext uri="` + PPTX_DECORATIVE_EXT_URI + `"><adec:decorative xmlns:adec="` + PPTX_DECORATIVE_NS + `" val="1"/></a:ext></a:extLst></p:cNvPr>`)
}

// xml_write_attr_escaped escapes text for an attribute value, keeping line
// breaks and tabs as character references so they survive the attribute
// value normalisation of XML readers.
@(private)
xml_write_attr_escaped :: proc(b: ^strings.Builder, text: string) {
	start := 0
	for ch, i in text {
		ref := ""
		switch ch {
		case '\n': ref = "&#10;"
		case '\t': ref = "&#9;"
		case '\r': ref = "&#13;"
		}
		if ref == "" { continue }
		xml_write_escaped(b, text[start:i])
		strings.write_string(b, ref)
		start = i + 1
	}
	xml_write_escaped(b, text[start:])
}

// picture_alt_from_cnvpr reads a picture's description and decorative
// marker from the cNvPr in its non-visual properties. A description that
// cannot be stored is cut at MAX_ALT_TEXT_BYTES and loses its control
// characters; carriage returns become line breaks.
picture_alt_from_cnvpr :: proc(doc: ^Xml_Doc, object: Xml_Id, out: []u8) -> (text: string, decorative: bool) {
	for v := doc.nodes[object].first_child; v >= 0; v = doc.nodes[v].next_sibling {
		nv, ok := xml_element(doc, v)
		if !ok || !strings.has_prefix(xml_tag(doc, nv), "nv") { continue }
		c_nv, found := xml_child(doc, nv, "cNvPr")
		if !found { continue }
		if lst, has_lst := xml_child(doc, c_nv, "extLst"); has_lst {
			for e := doc.nodes[lst].first_child; e >= 0; e = doc.nodes[e].next_sibling {
				ext, is_el := xml_element(doc, e)
				if !is_el || xml_tag(doc, ext) != "ext" { continue }
				if dec, has_dec := xml_child(doc, ext, "decorative"); has_dec {
					val := xml_attr(doc, dec, "val")
					if val == "1" || val == "true" { decorative = true }
				}
			}
		}
		if decorative { return "", true }
		return clean_alt_text(xml_attr(doc, c_nv, "descr"), out), false
	}
	return "", false
}

// clean_alt_text copies what VisiDeck can keep of an imported description
// into out: trimmed, CR LF and CR as LF, other control characters left
// out, cut on a character boundary at len(out).
clean_alt_text :: proc(raw: string, out: []u8) -> string {
	text := strings.trim_space(raw)
	n := 0
	prev_cr := false
	for ch in text {
		c := ch
		if c == '\n' && prev_cr { prev_cr = false; continue }
		prev_cr = c == '\r'
		if c == '\r' { c = '\n' }
		if (c < 0x20 && c != '\n' && c != '\t') || c == 0x7F || c == 0xFFFE || c == 0xFFFF { continue }
		encoded, w := utf8.encode_rune(c)
		if n + w > len(out) { break }
		copy(out[n:], encoded[:w])
		n += w
	}
	return string(out[:n])
}

// PDF (#28). VisiDeck's PDF has no structure tree, so a picture's alt text
// goes on the marked-content sequence that draws it, as the Alt entry of a
// Span property list (as PDF allows for marked content); a decorative
// picture is marked as an artifact. Pictures with neither are drawn as
// before, so their PDFs are unchanged.
@(private)
pdf_picture_alt_begin :: proc(cb: ^strings.Builder, sh: deck.Shape) {
	if sh.decorative {
		strings.write_string(cb, "/Artifact BMC ")
		return
	}
	if len(sh.alt_text) == 0 { return }
	strings.write_string(cb, "/Span << /Alt <FEFF")
	for ch in string(sh.alt_text) {
		c := ch
		if c >= 0x10000 {
			c -= 0x10000
			fmt.sbprintf(cb, "%04X%04X", 0xD800 + (c >> 10), 0xDC00 + (c & 0x3FF))
		} else {
			fmt.sbprintf(cb, "%04X", c)
		}
	}
	strings.write_string(cb, "> >> BDC ")
}

@(private)
pdf_picture_alt_end :: proc(cb: ^strings.Builder, sh: deck.Shape) {
	if sh.decorative || len(sh.alt_text) > 0 { strings.write_string(cb, "EMC\n") }
}
