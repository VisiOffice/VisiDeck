package export

import "core:encoding/xml"
import "core:fmt"
import "core:strings"
import deck "../deck"

// Text hyperlinks in .pptx (#24). A run's link is an a:hlinkClick in its
// a:rPr naming a relationship of the slide part: Type .../hyperlink,
// TargetMode="External", Target the URL.
//
// Export: while a slide part is written, pptx_out_links collects the
// slide's URLs; each run with a link names its relationship (rIdH1,
// rIdH2, ...) and the slide's relationships part lists them.
//
// Import: while a slide's text is read, pptx_in_rels is the slide's
// relationships and pptx_in_deck the deck whose pool takes the URLs. A
// link that jumps within the presentation (an action such as
// ppaction://hlinksldjump), names no external target or is not a
// valid_link_url is left out and its text kept. Master, layout and notes
// text take no links.

@(thread_local, private)
pptx_out_links: ^[dynamic]string

@(thread_local, private)
pptx_in_rels: ^xml.Document

@(thread_local, private)
pptx_in_deck: ^deck.Deck

PPTX_HYPERLINK_REL :: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink"

// pptx_links_out_begin starts collecting a slide part's links in links.
@(private)
pptx_links_out_begin :: proc(links: ^[dynamic]string) {
	clear(links)
	pptx_out_links = links
}

@(private)
pptx_links_out_end :: proc() { pptx_out_links = nil }

// write_run_link writes the a:hlinkClick for a run's link, when a slide
// part is being written and the run has one.
@(private)
write_run_link :: proc(b: ^strings.Builder, link: string) {
	if pptx_out_links == nil || link == "" { return }
	n := -1
	for u, i in pptx_out_links { if u == link { n = i; break } }
	if n < 0 {
		append(pptx_out_links, link)
		n = len(pptx_out_links) - 1
	}
	fmt.sbprintf(b, `<a:hlinkClick r:id="rIdH%d"/>`, n + 1)
}

// run_has_link says whether write_run_link will write something for link.
@(private)
run_has_link :: proc(link: string) -> bool {
	return pptx_out_links != nil && link != ""
}

// write_hyperlink_rels lists links as the slide's external hyperlink
// relationships.
@(private)
write_hyperlink_rels :: proc(b: ^strings.Builder, links: []string) {
	for url, i in links {
		fmt.sbprintf(b, `  <Relationship Id="rIdH%d" Type="` + PPTX_HYPERLINK_REL + `" Target="`, i + 1)
		xml_write_escaped(b, url)
		strings.write_string(b, `" TargetMode="External"/>` + "\n")
	}
}

// pptx_links_in_begin makes runs read until pptx_links_in_end take their
// links from rels, into d's pool.
@(private)
pptx_links_in_begin :: proc(rels: ^xml.Document, d: ^deck.Deck) {
	pptx_in_rels, pptx_in_deck = rels, d
}

@(private)
pptx_links_in_end :: proc() { pptx_in_rels, pptx_in_deck = nil, nil }

// pptx_run_link is the URL a run's properties link to, pooled in the
// importing deck, or "" for none.
@(private)
pptx_run_link :: proc(doc: ^xml.Document, rpr: xml.Element_ID) -> string {
	if pptx_in_rels == nil || pptx_in_deck == nil { return "" }
	hl, found := xml_child(doc, rpr, "hlinkClick")
	if !found || xml_attr(doc, hl, "action") != "" { return "" }
	rid := xml_attr(doc, hl, "r:id")
	if rid == "" { return "" }
	rels := pptx_in_rels
	for el, i in rels.elements {
		if xml_name(el.ident) != "Relationship" { continue }
		idx := xml.Element_ID(i)
		if xml_attr(rels, idx, "Id") != rid { continue }
		if !strings.has_suffix(xml_attr(rels, idx, "Type"), "/hyperlink") || xml_attr(rels, idx, "TargetMode") != "External" { return "" }
		url := strings.trim_space(xml_attr(rels, idx, "Target"))
		if !deck.valid_link_url(url) { return "" }
		pooled, ok := deck.intern_deck_link(pptx_in_deck, url)
		return ok ? pooled : ""
	}
	return ""
}
