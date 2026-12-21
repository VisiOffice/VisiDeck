package export

import "core:fmt"
import "core:strings"
import "dagda:dagda"
import deck "../deck"

// Text hyperlinks in PDF (#24). Linked text is drawn underlined in the
// theme's hyperlink colour (unless its run sets a colour), as the editor
// draws it. On a slide page, each link that may open (deck.link_opens:
// http, https and mailto) also gets a /Link annotation over its text with
// a /URI action. Other schemes are drawn the same but get no annotation,
// so a PDF viewer is never handed one. Notes pages draw links but do not
// annotate the scaled slide.

@(private)
PDF_Link_Rect :: struct {
	x, y, w, h: f32,
	url:        string,
}

PDF_Links :: struct {
	color:    dagda.Color,
	annotate: bool,
	rects:    [dynamic]PDF_Link_Rect,
}

@(thread_local, private = "file")
pdf_links: ^PDF_Links

@(private)
pdf_links_begin :: proc(links: ^PDF_Links, color: dagda.Color, annotate: bool) {
	clear(&links.rects)
	links.color, links.annotate = color, annotate
	pdf_links = links
}

@(private)
pdf_links_end :: proc() { pdf_links = nil }

// pdf_link_style is how a run with a link is drawn: underlined, in the
// link colour unless it has its own.
@(private)
pdf_link_style :: proc(c: deck.Character, ink: dagda.Color, bits: u8) -> (dagda.Color, u8) {
	if c.link == "" || pdf_links == nil { return ink, bits }
	return c.ink == 0 ? pdf_links.color : ink, bits | deck.UNDERLINE
}

// pdf_link_area records the box a linked run's text was drawn in.
@(private)
pdf_link_area :: proc(c: deck.Character, x, y, w, h: f32) {
	if pdf_links == nil || !pdf_links.annotate || !(w > 0) || !deck.link_opens(c.link) { return }
	if n := len(pdf_links.rects); n > 0 {
		last := &pdf_links.rects[n - 1]
		if last.url == c.link && last.y == y && abs(last.x + last.w - x) < 0.01 {
			last.w = x + w - last.x
			last.h = max(last.h, h)
			return
		}
	}
	append(&pdf_links.rects, PDF_Link_Rect{x, y, w, h, c.link})
}

// pdf_write_uri writes url as a PDF string for a /URI action: 7-bit ASCII,
// with bytes outside it percent-encoded and ( ) \ escaped.
@(private)
pdf_write_uri :: proc(b: ^strings.Builder, url: string) {
	HEX := "0123456789ABCDEF"
	strings.write_byte(b, '(')
	for i in 0 ..< len(url) {
		c := url[i]
		switch {
		case c == '(' || c == ')' || c == '\\':
			strings.write_byte(b, '\\')
			strings.write_byte(b, c)
		case c < 0x21 || c > 0x7E:
			strings.write_byte(b, '%')
			strings.write_byte(b, HEX[c >> 4])
			strings.write_byte(b, HEX[c & 15])
		case:
			strings.write_byte(b, c)
		}
	}
	strings.write_byte(b, ')')
}
