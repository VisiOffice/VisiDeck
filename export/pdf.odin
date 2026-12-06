// Headless 16:9 PDF exporter for VisiDeck.
//
// Lays out every slide in presentation order onto a 16:9 widescreen PDF page
// (960 x 540 pt) from the deck's committed titles and bodies, embeds a subset
// of the TrueType font(s) actually used, and emits real selectable PDF text
// with a Type0 / CIDFontType2 / Identity-H encoding and ToUnicode CMap so
// viewers and tools like pdftotext recover every character cleanly.
package export

import "core:compress/deflate"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:strings"
import "core:unicode/utf8"
import aw "../atomic_write"
import deck "../deck"
import "dagda:dagda"

// Standard 16:9 widescreen slide page dimensions in PDF points (13.333" x 7.5").
PAGE_WIDTH  :: f32(960)
PAGE_HEIGHT :: f32(540)

MARGIN_X :: f32(64)
MARGIN_TOP :: f32(56)
MARGIN_BOTTOM :: f32(48)
CONTENT_WIDTH :: PAGE_WIDTH - 2 * MARGIN_X

TITLE_FONT_PT :: f32(36)
TITLE_LINE_PT :: f32(44)
BODY_FONT_PT  :: f32(22)
BODY_LINE_PT  :: f32(32)

// Portrait notes page dimensions in PDF points (US Letter: 8.5" x 11").
NOTES_PAGE_WIDTH    :: f32(612)
NOTES_PAGE_HEIGHT   :: f32(792)
NOTES_MARGIN_X      :: f32(48)
NOTES_MARGIN_TOP    :: f32(48)
NOTES_MARGIN_BOTTOM :: f32(48)
NOTES_SLIDE_GAP     :: f32(28)
NOTES_FONT_PT       :: f32(13)
NOTES_LINE_PT       :: f32(19)

Error :: enum {
	None,
	Empty_Deck,
	No_Font,
	Invalid_Font,
	Font_Subset_Failed,
	Alloc_Failed,
	Write_Failed,
}

Options :: struct {
	// Path to the primary TrueType (.ttf) font file. When empty, DAGDA_FONT
	// and standard system TrueType paths are searched automatically.
	font_path:           string,
	// Optional fallback TrueType (.ttf) font paths for characters not present
	// in the primary font (such as symbols). When empty, standard system
	// symbol/fallback TrueType paths are checked automatically.
	fallback_font_paths: []string,
}

DEFAULT_PRIMARY_FONTS :: [?]string {
	"/usr/share/fonts/liberation/LiberationSans-Regular.ttf",
	"/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
	"/usr/share/fonts/liberation-sans/LiberationSans-Regular.ttf",
	"/usr/share/fonts/noto/NotoSans-Regular.ttf",
	"/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf",
	"/usr/share/fonts/TTF/DejaVuSans.ttf",
	"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
	"/System/Library/Fonts/Supplemental/Arial.ttf",
	"/Library/Fonts/LiberationSans-Regular.ttf",
	"C:/Windows/Fonts/arial.ttf",
	"C:/Windows/Fonts/segoeui.ttf",
}

DEFAULT_FALLBACK_FONTS :: [?]string {
	"/usr/share/fonts/noto/NotoSansSymbols2-Regular.ttf",
	"/usr/share/fonts/truetype/noto/NotoSansSymbols2-Regular.ttf",
	"/usr/share/fonts/TTF/DejaVuSans.ttf",
	"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
	"/usr/share/fonts/noto/NotoSans-Regular.ttf",
	"/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf",
	"/System/Library/Fonts/Supplemental/Arial Unicode.ttf",
	"C:/Windows/Fonts/seguisym.ttf",
	"C:/Windows/Fonts/malgun.ttf",
}

@(private = "file")
Loaded_Font :: struct {
	bytes: []u8,
	ttf:   TTF_Font,
	path:  string,
}

@(private = "file")
load_ttf_file :: proc(path: string, allocator := context.allocator) -> (lf: Loaded_Font, ok: bool) {
	if path == "" {
		return {}, false
	}
	bytes, err := os.read_entire_file(path, allocator)
	if err != nil {
		return {}, false
	}
	ttf, parsed := ttf_parse(bytes)
	if !parsed {
		delete(bytes, allocator)
		return {}, false
	}
	return Loaded_Font{bytes = bytes, ttf = ttf, path = path}, true
}

@(private = "file")
resolve_fonts :: proc(opts: Options, allocator := context.allocator) -> (fonts: [dynamic]Loaded_Font, err: Error) {
	fonts = make([dynamic]Loaded_Font, 0, 4, allocator)
	primary: Loaded_Font
	primary_ok := false

	if opts.font_path != "" {
		primary, primary_ok = load_ttf_file(opts.font_path, allocator)
		if !primary_ok {
			delete(fonts)
			return nil, .Invalid_Font
		}
	} else {
		if env_path, has_env := os.lookup_env("DAGDA_FONT", allocator); has_env {
			defer delete(env_path, allocator)
			primary, primary_ok = load_ttf_file(env_path, allocator)
		}
		if !primary_ok {
			for candidate in DEFAULT_PRIMARY_FONTS {
				if lf, ok := load_ttf_file(candidate, allocator); ok {
					primary = lf
					primary_ok = true
					break
				}
			}
		}
		if !primary_ok {
			delete(fonts)
			return nil, .No_Font
		}
	}
	append(&fonts, primary)

	// Load optional fallback TrueType fonts (distinct from primary).
	add_fallback :: proc(fonts: ^[dynamic]Loaded_Font, candidate: string, allocator: mem.Allocator) {
		for existing in fonts^ {
			if existing.path == candidate {
				return
			}
		}
		if lf, ok := load_ttf_file(candidate, allocator); ok {
			append(fonts, lf)
		}
	}
	if len(opts.fallback_font_paths) > 0 {
		for candidate in opts.fallback_font_paths {
			add_fallback(&fonts, candidate, allocator)
		}
	} else {
		for candidate in DEFAULT_FALLBACK_FONTS {
			add_fallback(&fonts, candidate, allocator)
		}
	}
	return fonts, .None
}

@(private = "file")
font_for_rune :: proc(fonts: []Loaded_Font, ch: rune) -> (font_idx: int, gid: u16) {
	for &lf, i in fonts {
		if g := ttf_lookup_glyph(&lf.ttf, ch); g != 0 {
			return i, g
		}
	}
	return 0, 0
}

@(private = "file")
measure_rune_pt :: proc(fonts: []Loaded_Font, ch: rune, font_pt: f32) -> f32 {
	fi, gid := font_for_rune(fonts, ch)
	adv := ttf_advance_width(&fonts[fi].ttf, gid)
	return f32(adv) * font_pt / f32(fonts[fi].ttf.units_per_em)
}

@(private = "file")
measure_text_pt :: proc(fonts: []Loaded_Font, text: string, font_pt: f32) -> f32 {
	total: f32 = 0
	for ch in text {
		total += measure_rune_pt(fonts, ch, font_pt)
	}
	return total
}

// bullet_prefix recognizes plain-text bullet paragraphs matching Present
// (native/bullets.odin): optional leading ASCII spaces (each pair adds one
// level) followed by "- " or "• ".
bullet_prefix :: proc(line: string) -> (level, content_at: int, ok: bool) {
	spaces := 0
	for spaces < len(line) && line[spaces] == ' ' {
		spaces += 1
	}
	for marker in ([2]string{"- ", "• "}) {
		if strings.has_prefix(line[spaces:], marker) {
			return spaces / 2, spaces + len(marker), true
		}
	}
	return 0, 0, false
}

// Body_Line describes one laid-out visual line of a slide body for PDF output.
// x is the PDF point coordinate where the line's first glyph starts, and indent
// is the equivalent leading space count matching Present (native/bullets.odin).
Body_Line :: struct {
	x:         f32,
	indent:    int,
	level:     int,
	is_bullet: bool,
	text:      string,
}

// wrap_at_grapheme matches native/bullets.odin's bullet_wrap_at: prefer the
// last space that fits, falling back to a grapheme boundary for a long word.
@(private = "file")
wrap_at_grapheme :: proc(fonts: []Loaded_Font, text: string, font_pt: f32, width: f32) -> int {
	it := utf8.decode_grapheme_iterator_make(text)
	advance: f32
	end, last_space := 0, 0
	for {
		cluster, _, ok := utf8.decode_grapheme_iterate(&it)
		if !ok {
			return len(text)
		}
		if cluster == " " {
			last_space = end
		}
		advance += measure_text_pt(fonts, cluster, font_pt)
		if advance > width {
			if last_space > 0 {
				return last_space
			}
			return end > 0 ? end : len(cluster)
		}
		end += len(cluster)
	}
}

@(private = "file")
layout_body_lines :: proc(fonts: []Loaded_Font, source: string, font_pt: f32, max_w: f32, out: ^[dynamic]Body_Line) {
	if len(source) == 0 {
		return
	}
	space := max(f32(1), measure_rune_pt(fonts, ' ', font_pt))
	marker := measure_text_pt(fonts, "• ", font_pt)
	hanging := max(1, int(math.round(marker / space)))
	plain_lines := make([dynamic]string, 0, 8, out.allocator)
	defer delete(plain_lines)

	start := 0
	for start < len(source) {
		end := start
		for end < len(source) && source[end] != '\n' && source[end] != '\r' {
			end += 1
		}
		line := source[start:end]
		if level, at, is_bullet := bullet_prefix(line); is_bullet {
			indent := min(2 * level, max(0, int((max_w - marker - font_pt) / space)))
			available := max_w - f32(indent) * space
			remaining := line[at:]
			if len(remaining) == 0 {
				append(out, Body_Line{
					x         = MARGIN_X + f32(indent) * space,
					indent    = indent,
					level     = level,
					is_bullet = true,
					text      = "",
				})
			} else {
				first := true
				line_width := available - marker
				for len(remaining) > 0 {
					cut := wrap_at_grapheme(fonts, remaining, font_pt, line_width)
					line_indent := first ? indent : indent + hanging
					append(out, Body_Line{
						x         = MARGIN_X + f32(line_indent) * space,
						indent    = line_indent,
						level     = level,
						is_bullet = first,
						text      = remaining[:cut],
					})
					remaining = strings.trim_left(remaining[cut:], " ")
					if first {
						first = false
						line_width = available - f32(hanging) * space
					}
				}
			}
		} else {
			clear(&plain_lines)
			wrap_paragraph(fonts, line, font_pt, max_w, &plain_lines)
			for pl in plain_lines {
				append(out, Body_Line{
					x    = MARGIN_X,
					text = pl,
				})
			}
		}
		start = end
		if start < len(source) {
			start += 1
			if source[end] == '\r' && start < len(source) && source[start] == '\n' {
				start += 1
			}
		}
	}
}

// layout_body computes the PDF visual lines and space width for a slide body
// without emitting a full PDF, so headless tests can compare bullet levels and
// horizontal positions directly with Present (native/bullets.odin).
layout_body :: proc(
	text: string,
	opts: Options = {},
	max_w := CONTENT_WIDTH,
	font_pt := BODY_FONT_PT,
	allocator := context.allocator,
) -> (lines: []Body_Line, space_pt: f32, err: Error) {
	fonts, font_err := resolve_fonts(opts, allocator)
	if font_err != .None {
		return nil, 0, font_err
	}
	defer {
		for lf in fonts {
			delete(lf.bytes, allocator)
		}
		delete(fonts)
	}
	space_pt = max(f32(1), measure_rune_pt(fonts[:], ' ', font_pt))
	out := make([dynamic]Body_Line, 0, 16, allocator)
	layout_body_lines(fonts[:], text, font_pt, max_w, &out)
	return out[:], space_pt, .None
}

// wrap_paragraph breaks a single paragraph (no '\n') into lines fitting max_w
// points, preferring word boundaries and falling back to rune boundaries for
// words wider than max_w. Returned slices borrow text.
@(private = "file")
wrap_paragraph :: proc(fonts: []Loaded_Font, text: string, font_pt: f32, max_w: f32, out: ^[dynamic]string) {
	if len(text) == 0 {
		append(out, "")
		return
	}
	pos := 0
	for pos < len(text) {
		// Skip leading spaces on wrapped continuation lines only.
		if pos > 0 {
			for pos < len(text) && text[pos] == ' ' {
				pos += 1
			}
			if pos >= len(text) {
				break
			}
		}
		line_start := pos
		width: f32 = 0
		last_space_end := -1
		i := pos
		for i < len(text) {
			r, size := utf8.decode_rune_in_string(text[i:])
			if size <= 0 {
				break
			}
			rw := measure_rune_pt(fonts, r, font_pt)
			if width + rw > max_w && i > line_start {
				if last_space_end > line_start {
					i = last_space_end
				}
				break
			}
			width += rw
			i += size
			if r == ' ' {
				last_space_end = i
			}
		}
		line_end := i
		// Trim trailing spaces when a wrap occurred.
		if i < len(text) {
			for line_end > line_start && text[line_end - 1] == ' ' {
				line_end -= 1
			}
		}
		append(out, text[line_start:line_end])
		pos = i
	}
}

@(private = "file")
wrap_text :: proc(fonts: []Loaded_Font, text: string, font_pt: f32, max_w: f32, out: ^[dynamic]string) {
	if len(text) == 0 {
		return
	}
	start := 0
	for i := 0; i <= len(text); i += 1 {
		if i == len(text) || text[i] == '\n' {
			para := text[start:i]
			if len(para) > 0 && para[len(para) - 1] == '\r' {
				para = para[:len(para) - 1]
			}
			wrap_paragraph(fonts, para, font_pt, max_w, out)
			start = i + 1
		}
	}
}

@(private = "file")
pdf_scale :: proc(val: i16, upem: u16) -> int {
	return int(math.round(f64(val) * 1000.0 / f64(upem)))
}

@(private = "file")
pdf_scale_u16 :: proc(val: u16, upem: u16) -> int {
	return int(math.round(f64(val) * 1000.0 / f64(upem)))
}

@(private = "file")
build_tounicode_cmap :: proc(sf: ^Subset_Font, allocator := context.allocator) -> []u8 {
	b := strings.builder_make(0, 1024, allocator)
	strings.write_string(&b, "/CIDInit /ProcSet findresource begin\n")
	strings.write_string(&b, "12 dict begin\n")
	strings.write_string(&b, "begincmap\n")
	strings.write_string(&b, "/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n")
	strings.write_string(&b, "/CMapName /Adobe-Identity-UCS def\n")
	strings.write_string(&b, "/CMapType 2 def\n")
	strings.write_string(&b, "1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n")

	mapped := make([dynamic]Subset_Glyph, 0, len(sf.glyphs), allocator)
	defer delete(mapped)
	for g in sf.glyphs {
		if g.has_rune {
			append(&mapped, g)
		}
	}

	// PDF spec 9.10.3: at most 100 entries per beginbfchar/endbfchar section.
	for start := 0; start < len(mapped); start += 100 {
		end := min(start + 100, len(mapped))
		fmt.sbprintf(&b, "%d beginbfchar\n", end - start)
		for g in mapped[start:end] {
			cp := u32(g.ch)
			if cp <= 0xFFFF {
				fmt.sbprintf(&b, "<%04X> <%04X>\n", g.subset_gid, cp)
			} else {
				u := cp - 0x10000
				hi := 0xD800 + (u >> 10)
				lo := 0xDC00 + (u & 0x3FF)
				fmt.sbprintf(&b, "<%04X> <%04X%04X>\n", g.subset_gid, hi, lo)
			}
		}
		strings.write_string(&b, "endbfchar\n")
	}

	strings.write_string(&b, "endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n")
	return transmute([]u8)strings.to_string(b)
}

@(private = "file")
PDF_Builder :: struct {
	allocator: mem.Allocator,
	buf:       [dynamic]u8,
	offsets:   [dynamic]int, // 1-based object ID -> byte offset (index 0 unused)
}

@(private = "file")
pdf_init :: proc(p: ^PDF_Builder, allocator := context.allocator) {
	p.allocator = allocator
	p.buf = make([dynamic]u8, 0, 16384, allocator)
	p.offsets = make([dynamic]int, 1, 32, allocator) // slot 0 is free object 0
	append(&p.buf, ..transmute([]u8)string("%PDF-1.4\n%\xE2\xE3\xCF\xD3\n"))
}

@(private = "file")
pdf_destroy :: proc(p: ^PDF_Builder) {
	delete(p.buf)
	delete(p.offsets)
	p^ = {}
}

@(private = "file")
pdf_reserve_obj :: proc(p: ^PDF_Builder) -> int {
	id := len(p.offsets)
	append(&p.offsets, 0)
	return id
}

@(private = "file")
pdf_write_str :: proc(p: ^PDF_Builder, s: string) {
	append(&p.buf, ..transmute([]u8)s)
}

@(private = "file")
pdf_begin_obj :: proc(p: ^PDF_Builder, id: int) {
	p.offsets[id] = len(p.buf)
	tmp: [32]u8
	pdf_write_str(p, fmt.bprintf(tmp[:], "%d 0 obj\n", id))
}

@(private = "file")
pdf_end_obj :: proc(p: ^PDF_Builder) {
	pdf_write_str(p, "endobj\n")
}

@(private = "file")
pdf_write_stream_obj :: proc(p: ^PDF_Builder, id: int, raw: []u8, extra_dict := "", compress := true) {
	compressed: [dynamic]u8
	defer delete(compressed)
	payload := raw
	used_flate := false
	if compress && len(raw) > 0 {
		compressed = make([dynamic]u8, 0, len(raw), p.allocator)
		if deflate.compress_zlib(&compressed, raw, allocator = p.allocator) == nil && len(compressed) < len(raw) {
			payload = compressed[:]
			used_flate = true
		}
	}

	pdf_begin_obj(p, id)
	tmp: [128]u8
	pdf_write_str(p, "<< ")
	if len(extra_dict) > 0 {
		pdf_write_str(p, extra_dict)
		pdf_write_str(p, " ")
	}
	if used_flate {
		pdf_write_str(p, "/Filter /FlateDecode ")
	}
	pdf_write_str(p, fmt.bprintf(tmp[:], "/Length %d >>\nstream\n", len(payload)))
	append(&p.buf, ..payload)
	pdf_write_str(p, "\nendstream\n")
	pdf_end_obj(p)
}

@(private = "file")
pdf_finish :: proc(p: ^PDF_Builder, catalog_id: int) -> []u8 {
	xref_off := len(p.buf)
	tmp: [64]u8
	pdf_write_str(p, fmt.bprintf(tmp[:], "xref\n0 %d\n", len(p.offsets)))
	pdf_write_str(p, "0000000000 65535 f \n")
	for i in 1 ..< len(p.offsets) {
		pdf_write_str(p, fmt.bprintf(tmp[:], "%010d 00000 n \n", p.offsets[i]))
	}
	pdf_write_str(p, fmt.bprintf(tmp[:], "trailer\n<< /Size %d /Root %d 0 R >>\nstartxref\n%d\n%%%%EOF\n",
		len(p.offsets), catalog_id, xref_off))
	out := p.buf[:]
	p.buf = nil
	delete(p.offsets)
	p.offsets = nil
	return out
}

@(private = "file")
Active_Font :: struct {
	src_idx:  int,
	pdf_name: string, // "/F1", "/F2", ...
	font_obj: int,
	subset:   Subset_Font,
}

@(private = "file")
emit_text_line :: proc(
	sb: ^strings.Builder,
	active_fonts: []Active_Font,
	line: string,
	x, baseline_y: f32,
	font_pt: f32,
	prefix := "",
) {
	if len(prefix) == 0 && len(line) == 0 {
		return
	}
	fmt.sbprintf(sb, "BT 1 0 0 1 %.2f %.2f Tm\n", x, baseline_y)
	cur_font := -1
	in_hex := false
	emit_part :: proc(sb: ^strings.Builder, active_fonts: []Active_Font, part: string, font_pt: f32, cur_font: ^int, in_hex: ^bool) {
		for ch in part {
			// Find which active subset font owns this rune (primary always owns unmapped fallback runes).
			fi := 0
			gid: u16 = 0
			for &af, idx in active_fonts {
				if g, ok := af.subset.rune_to_gid[ch]; ok {
					fi = idx
					gid = g
					break
				}
			}
			if fi != cur_font^ {
				if in_hex^ {
					strings.write_string(sb, "> Tj\n")
					in_hex^ = false
				}
				fmt.sbprintf(sb, "%s %.2f Tf <", active_fonts[fi].pdf_name, font_pt)
				cur_font^ = fi
				in_hex^ = true
			}
			fmt.sbprintf(sb, "%04X", gid)
		}
	}
	emit_part(sb, active_fonts, prefix, font_pt, &cur_font, &in_hex)
	emit_part(sb, active_fonts, line, font_pt, &cur_font, &in_hex)
	if in_hex {
		strings.write_string(sb, "> Tj\n")
	}
	strings.write_string(sb, "ET\n")
}

@(private = "file")
emit_slide_stream :: proc(
	cb: ^strings.Builder,
	fonts: []Loaded_Font,
	active_fonts: []Active_Font,
	primary_ascent_ratio: f32,
	title: deck.Field_Snapshot,
	body: deck.Field_Snapshot,
	title_lines: ^[dynamic]string,
	body_lines: ^[dynamic]Body_Line,
) {
	page := dagda.Rect{width = PAGE_WIDTH, height = PAGE_HEIGHT}
	// Keep the PDF's original spacing for empty and wrapped titles.
	// Measure at the stock width so resizing or moving the title does
	// not move the independently positioned body.
	clear(title_lines)
	wrap_text(fonts, title.text, TITLE_FONT_PT, CONTENT_WIDTH, title_lines)
	title_ascent := TITLE_FONT_PT * primary_ascent_ratio
	body_top := min(PAGE_HEIGHT - MARGIN_BOTTOM,
		MARGIN_TOP + title_ascent + f32(len(title_lines)) * TITLE_LINE_PT - 18 + 24)
	title_box := deck.project_box(title.rect, deck.DEFAULT_TITLE_RECT, page,
		{MARGIN_X, MARGIN_TOP, CONTENT_WIDTH, max(TITLE_LINE_PT, body_top - MARGIN_TOP)})
	body_box := deck.project_box(body.rect, deck.DEFAULT_BODY_RECT, page,
		{MARGIN_X, body_top, CONTENT_WIDTH, max(BODY_LINE_PT, PAGE_HEIGHT - body_top - MARGIN_BOTTOM)})
	if title_box.width != CONTENT_WIDTH {
		clear(title_lines)
		wrap_text(fonts, title.text, TITLE_FONT_PT, title_box.width, title_lines)
	}
	clear(body_lines)
	layout_body_lines(fonts, body.text, BODY_FONT_PT, body_box.width, body_lines)

	// Slide sheet background.
	fmt.sbprintf(cb, "0.98 0.985 0.995 rg 0 0 %.2f %.2f re f\n", PAGE_WIDTH, PAGE_HEIGHT)

	// Title text.
	y := PAGE_HEIGHT - title_box.y - TITLE_FONT_PT * primary_ascent_ratio
	strings.write_string(cb, "0.09 0.11 0.16 rg\n")
	for line in title_lines^ {
		if y < PAGE_HEIGHT - title_box.y - title_box.height {
			break
		}
		emit_text_line(cb, active_fonts, line, title_box.x, y, TITLE_FONT_PT)
		y -= TITLE_LINE_PT
	}

	// Subtle horizontal rule separating title and body.
	rule_y := max(y + 18, MARGIN_BOTTOM + 24)
	fmt.sbprintf(cb, "0.80 0.84 0.90 RG 1.25 w %.2f %.2f m %.2f %.2f l S\n",
		title_box.x, rule_y, title_box.x + title_box.width, rule_y)

	// Body text.
	body_y := PAGE_HEIGHT - body_box.y - BODY_FONT_PT * primary_ascent_ratio
	strings.write_string(cb, "0.18 0.21 0.27 rg\n")
	for line in body_lines^ {
		if body_y < PAGE_HEIGHT - body_box.y - body_box.height {
			break
		}
		if line.is_bullet {
			emit_text_line(cb, active_fonts, line.text, body_box.x + (line.x - MARGIN_X), body_y, BODY_FONT_PT, prefix = "• ")
		} else if len(line.text) > 0 {
			emit_text_line(cb, active_fonts, line.text, body_box.x + (line.x - MARGIN_X), body_y, BODY_FONT_PT)
		}
		body_y -= BODY_LINE_PT
	}
}

@(private = "file")
export_pdf_bytes_internal :: proc(d: ^deck.Deck, opts: Options, include_notes: bool, allocator := context.allocator) -> (data: []u8, err: Error) {
	if d == nil || deck.slide_count(d) == 0 {
		return nil, .Empty_Deck
	}
	fonts, font_err := resolve_fonts(opts, allocator)
	if font_err != .None {
		return nil, font_err
	}
	defer {
		for lf in fonts {
			delete(lf.bytes, allocator)
		}
		delete(fonts)
	}

	// 1. Collect all runes used across every slide's title, body (and notes when requested), bucketed by font.
	per_font_runes := make([][dynamic]rune, len(fonts), allocator)
	defer {
		for &rlist in per_font_runes {
			delete(rlist)
		}
		delete(per_font_runes)
	}
	for i in 0 ..< len(fonts) {
		per_font_runes[i] = make([dynamic]rune, 0, 64, allocator)
	}
	unmapped_runes := make([dynamic]rune, 0, 16, allocator)
	defer delete(unmapped_runes)

	collect_text :: proc(fonts: []Loaded_Font, per_font: [][dynamic]rune, unmapped: ^[dynamic]rune, text: string) {
		for ch in text {
			if ch == '\n' || ch == '\r' {
				continue
			}
			fi, gid := font_for_rune(fonts, ch)
			if gid != 0 {
				append(&per_font[fi], ch)
			} else {
				append(unmapped, ch)
			}
		}
	}

	collect_body :: proc(fonts: []Loaded_Font, per_font: [][dynamic]rune, unmapped: ^[dynamic]rune, text: string) {
		has_bullet := false
		start := 0
		for start < len(text) {
			end := start
			for end < len(text) && text[end] != '\n' && text[end] != '\r' {
				end += 1
			}
			line := text[start:end]
			if _, at, ok := bullet_prefix(line); ok {
				has_bullet = true
				collect_text(fonts, per_font, unmapped, line[at:])
			} else {
				collect_text(fonts, per_font, unmapped, line)
			}
			start = end
			if start < len(text) {
				start += 1
				if text[end] == '\r' && start < len(text) && text[start] == '\n' {
					start += 1
				}
			}
		}
		if has_bullet {
			collect_text(fonts, per_font, unmapped, "• ")
		}
	}

	order, count := deck.slide_order(d)
	for slide_id in order[:count] {
		title, _ := deck.find_title(d, slide_id, deck.ROLE_TITLE)
		body, _ := deck.find_body(d, slide_id)
		collect_text(fonts[:], per_font_runes, &unmapped_runes, title.text)
		collect_body(fonts[:], per_font_runes, &unmapped_runes, body.text)
		if include_notes {
			notes, nerr := deck.find_notes(d, slide_id)
			if nerr == .None && len(notes.text) > 0 {
				collect_text(fonts[:], per_font_runes, &unmapped_runes, notes.text)
			}
		}
	}

	// 2. Build subset fonts: always build primary (index 0); build fallbacks only if used.
	active_fonts := make([dynamic]Active_Font, 0, len(fonts), allocator)
	defer {
		for &af in active_fonts {
			subset_font_destroy(&af.subset)
			delete(af.pdf_name, allocator)
		}
		delete(active_fonts)
	}

	for &lf, i in fonts {
		if i > 0 && len(per_font_runes[i]) == 0 {
			continue
		}
		extra := i == 0 ? unmapped_runes[:] : nil
		sf, sub_ok := ttf_build_subset(&lf.ttf, per_font_runes[i][:], extra, allocator)
		if !sub_ok {
			return nil, .Font_Subset_Failed
		}
		pdf_name := fmt.aprintf("/F%d", len(active_fonts) + 1, allocator = allocator)
		append(&active_fonts, Active_Font{
			src_idx  = i,
			pdf_name = pdf_name,
			subset   = sf,
		})
	}

	// 3. Emit PDF objects: Catalog, Pages, Subset Fonts, and one Page + Contents per slide.
	pdf: PDF_Builder
	pdf_init(&pdf, allocator)
	defer pdf_destroy(&pdf)

	catalog_id := pdf_reserve_obj(&pdf)
	pages_id := pdf_reserve_obj(&pdf)

	// Emit each active subset font as Type0 + CIDFontType2 + FontDescriptor + FontFile2 + ToUnicode.
	for &af in active_fonts {
		type0_id := pdf_reserve_obj(&pdf)
		cid_id := pdf_reserve_obj(&pdf)
		desc_id := pdf_reserve_obj(&pdf)
		file_id := pdf_reserve_obj(&pdf)
		uni_id := pdf_reserve_obj(&pdf)
		af.font_obj = type0_id

		// FontFile2 stream (compressed subset TrueType font).
		len1_buf: [32]u8
		pdf_write_stream_obj(&pdf, file_id, af.subset.ttf_bytes, fmt.bprintf(len1_buf[:], "/Length1 %d", len(af.subset.ttf_bytes)))

		// ToUnicode CMap stream.
		cmap_bytes := build_tounicode_cmap(&af.subset, allocator)
		defer delete(cmap_bytes, allocator)
		pdf_write_stream_obj(&pdf, uni_id, cmap_bytes)

		// FontDescriptor.
		upem := af.subset.units_per_em
		desc_str := fmt.aprintf(
			"<< /Type /FontDescriptor /FontName /%s /Flags 32 /FontBBox [%d %d %d %d] /ItalicAngle %.2f /Ascent %d /Descent %d /CapHeight %d /StemV 80 /FontFile2 %d 0 R >>\n",
			af.subset.base_name,
			pdf_scale(af.subset.x_min, upem),
			pdf_scale(af.subset.y_min, upem),
			pdf_scale(af.subset.x_max, upem),
			pdf_scale(af.subset.y_max, upem),
			af.subset.italic_angle,
			pdf_scale(af.subset.ascender, upem),
			pdf_scale(af.subset.descender, upem),
			pdf_scale(af.subset.cap_height, upem),
			file_id,
			allocator = allocator,
		)
		defer delete(desc_str, allocator)
		pdf_begin_obj(&pdf, desc_id)
		pdf_write_str(&pdf, desc_str)
		pdf_end_obj(&pdf)

		// CIDFontType2 with exact /W widths in 1000-unit PDF space.
		wb := strings.builder_make(0, 512, allocator)
		defer strings.builder_destroy(&wb)
		fmt.sbprintf(&wb,
			"<< /Type /Font /Subtype /CIDFontType2 /BaseFont /%s /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /FontDescriptor %d 0 R /DW %d /CIDToGIDMap /Identity /W [ 0 [",
			af.subset.base_name,
			desc_id,
			len(af.subset.glyphs) > 0 ? pdf_scale_u16(af.subset.glyphs[0].advance, upem) : 500,
		)
		for g in af.subset.glyphs {
			fmt.sbprintf(&wb, " %d", pdf_scale_u16(g.advance, upem))
		}
		strings.write_string(&wb, " ] ] >>\n")
		pdf_begin_obj(&pdf, cid_id)
		pdf_write_str(&pdf, strings.to_string(wb))
		pdf_end_obj(&pdf)

		// Type0 composite font.
		t0_str := fmt.aprintf(
			"<< /Type /Font /Subtype /Type0 /BaseFont /%s /Encoding /Identity-H /DescendantFonts [ %d 0 R ] /ToUnicode %d 0 R >>\n",
			af.subset.base_name,
			cid_id,
			uni_id,
			allocator = allocator,
		)
		defer delete(t0_str, allocator)
		pdf_begin_obj(&pdf, type0_id)
		pdf_write_str(&pdf, t0_str)
		pdf_end_obj(&pdf)
	}

	// Build shared font resources dictionary snippet.
	font_res_b := strings.builder_make(0, 128, allocator)
	defer strings.builder_destroy(&font_res_b)
	strings.write_string(&font_res_b, "<< ")
	for af in active_fonts {
		fmt.sbprintf(&font_res_b, "%s %d 0 R ", af.pdf_name, af.font_obj)
	}
	strings.write_string(&font_res_b, ">>")
	font_res := strings.to_string(font_res_b)

	// Emit one page per slide in presentation order.
	page_ids := make([dynamic]int, 0, count, allocator)
	defer delete(page_ids)

	primary_ascent_ratio := f32(active_fonts[0].subset.ascender) / f32(active_fonts[0].subset.units_per_em)

	title_lines := make([dynamic]string, 0, 8, allocator)
	defer delete(title_lines)
	body_lines := make([dynamic]Body_Line, 0, 32, allocator)
	defer delete(body_lines)
	notes_lines := make([dynamic]string, 0, 32, allocator)
	defer delete(notes_lines)

	page_w := include_notes ? NOTES_PAGE_WIDTH : PAGE_WIDTH
	page_h := include_notes ? NOTES_PAGE_HEIGHT : PAGE_HEIGHT

	for slide_id in order[:count] {
		title, _ := deck.find_title(d, slide_id, deck.ROLE_TITLE)
		body, _ := deck.find_body(d, slide_id)

		cb := strings.builder_make(0, 1024, allocator)
		defer strings.builder_destroy(&cb)

		if !include_notes {
			emit_slide_stream(&cb, fonts[:], active_fonts[:], primary_ascent_ratio, title, body, &title_lines, &body_lines)
		} else {
			// Portrait notes page: white sheet, scaled 16:9 slide preview in
			// the upper half with a light frame, speaker notes below.
			fmt.sbprintf(&cb, "1 1 1 rg 0 0 %.2f %.2f re f\n", NOTES_PAGE_WIDTH, NOTES_PAGE_HEIGHT)
			preview_w := NOTES_PAGE_WIDTH - 2 * NOTES_MARGIN_X
			preview_scale := preview_w / PAGE_WIDTH
			preview_h := PAGE_HEIGHT * preview_scale
			preview_x := NOTES_MARGIN_X
			preview_y := NOTES_PAGE_HEIGHT - NOTES_MARGIN_TOP - preview_h

			fmt.sbprintf(&cb, "q %.6f 0 0 %.6f %.2f %.2f cm\n", preview_scale, preview_scale, preview_x, preview_y)
			emit_slide_stream(&cb, fonts[:], active_fonts[:], primary_ascent_ratio, title, body, &title_lines, &body_lines)
			strings.write_string(&cb, "Q\n")
			fmt.sbprintf(&cb, "0.76 0.80 0.86 RG 0.75 w %.2f %.2f %.2f %.2f re S\n", preview_x, preview_y, preview_w, preview_h)

			notes, nerr := deck.find_notes(d, slide_id)
			if nerr == .None && len(notes.text) > 0 {
				clear(&notes_lines)
				wrap_text(fonts[:], notes.text, NOTES_FONT_PT, preview_w, &notes_lines)
				ny := preview_y - NOTES_SLIDE_GAP - NOTES_FONT_PT * primary_ascent_ratio
				strings.write_string(&cb, "0.14 0.16 0.21 rg\n")
				for line in notes_lines {
					if ny < NOTES_MARGIN_BOTTOM {
						break
					}
					if len(line) > 0 {
						emit_text_line(&cb, active_fonts[:], line, NOTES_MARGIN_X, ny, NOTES_FONT_PT)
					}
					ny -= NOTES_LINE_PT
				}
			}
		}

		contents_id := pdf_reserve_obj(&pdf)
		page_id := pdf_reserve_obj(&pdf)
		append(&page_ids, page_id)

		pdf_write_stream_obj(&pdf, contents_id, transmute([]u8)strings.to_string(cb))

		page_str := fmt.aprintf(
			"<< /Type /Page /Parent %d 0 R /MediaBox [0 0 %.2f %.2f] /Resources << /Font %s >> /Contents %d 0 R >>\n",
			pages_id,
			page_w,
			page_h,
			font_res,
			contents_id,
			allocator = allocator,
		)
		defer delete(page_str, allocator)
		pdf_begin_obj(&pdf, page_id)
		pdf_write_str(&pdf, page_str)
		pdf_end_obj(&pdf)
	}

	// Pages dictionary.
	pages_b := strings.builder_make(0, 128, allocator)
	defer strings.builder_destroy(&pages_b)
	strings.write_string(&pages_b, "<< /Type /Pages /Kids [")
	for pid in page_ids {
		fmt.sbprintf(&pages_b, " %d 0 R", pid)
	}
	fmt.sbprintf(&pages_b, " ] /Count %d >>\n", len(page_ids))
	pdf_begin_obj(&pdf, pages_id)
	pdf_write_str(&pdf, strings.to_string(pages_b))
	pdf_end_obj(&pdf)

	// Catalog dictionary.
	cat_buf: [64]u8
	pdf_begin_obj(&pdf, catalog_id)
	pdf_write_str(&pdf, fmt.bprintf(cat_buf[:], "<< /Type /Catalog /Pages %d 0 R >>\n", pages_id))
	pdf_end_obj(&pdf)

	return pdf_finish(&pdf, catalog_id), .None
}

// export_pdf_bytes lays out every slide of d onto 16:9 pages (960 x 540 pt)
// with embedded subsetted TrueType font(s) and real selectable text, returning
// the complete PDF document bytes owned by the caller (free with delete).
// Slides only: speaker notes are omitted (see export_pdf_notes_bytes).
export_pdf_bytes :: proc(d: ^deck.Deck, opts: Options = {}, allocator := context.allocator) -> (data: []u8, err: Error) {
	return export_pdf_bytes_internal(d, opts, false, allocator)
}

// export_pdf_notes_bytes is an opt-in PDF exporter that lays out one portrait
// notes page per slide (scaled 16:9 slide preview above its speaker notes).
export_pdf_notes_bytes :: proc(d: ^deck.Deck, opts: Options = {}, allocator := context.allocator) -> (data: []u8, err: Error) {
	return export_pdf_bytes_internal(d, opts, true, allocator)
}

@(private = "file")
export_pdf_file_internal :: proc(d: ^deck.Deck, path: string, opts: Options, include_notes: bool) -> Error {
	if path == "" {
		return .Write_Failed
	}
	// Refuse directories, FIFOs, devices, etc. before building PDF bytes.
	exists, perm, inspect_err := aw.inspect(path)
	if inspect_err != .None {
		return .Write_Failed
	}

	data, err := export_pdf_bytes_internal(d, opts, include_notes)
	if err != .None {
		return err
	}
	defer delete(data)

	if aw.write_bytes(path, data, exists, perm) != .None {
		return .Write_Failed
	}
	return .None
}

// export_pdf_file writes the exported slides-only PDF atomically (temp file
// beside path + sync + rename) so an interrupted export never leaves a
// half-written PDF.
export_pdf_file :: proc(d: ^deck.Deck, path: string, opts: Options = {}) -> Error {
	return export_pdf_file_internal(d, path, opts, false)
}

// export_pdf_notes_file is the opt-in file writer for portrait PDF notes pages
// (slide preview + speaker notes). File > Export PDF keeps calling
// export_pdf_file to export slides only.
export_pdf_notes_file :: proc(d: ^deck.Deck, path: string, opts: Options = {}) -> Error {
	return export_pdf_file_internal(d, path, opts, true)
}
