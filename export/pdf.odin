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
import "core:image"
import _ "core:image/jpeg"
import _ "core:image/png"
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

// The page is the slide (#23): 7.5 in tall for 16:9 and 4:3 alike, as
// wide as the deck's slides. PAGE_WIDTH and PAGE_HEIGHT are a 16:9 page's.
pdf_page_width :: proc(d: ^deck.Deck) -> f32 {
	w, _ := deck.slide_dimensions(d)
	return f32(w) / PDF_EMU_PER_PT
}

pdf_page_height :: proc(d: ^deck.Deck) -> f32 {
	_, h := deck.slide_dimensions(d)
	return f32(h) / PDF_EMU_PER_PT
}

pdf_content_width :: proc(d: ^deck.Deck) -> f32 {
	return pdf_page_width(d) - 2 * MARGIN_X
}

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
	Invalid_Picture,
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
	// Hidden slides are left out unless this is set. A deck whose slides
	// are all hidden exports nothing (.Empty_Deck) without it.
	include_hidden:      bool,
	// The date an auto-updating header or footer date shows; zero means
	// today on this computer's clock.
	today:               deck.Calendar_Date,
}

// export_slide_order is the deck's presentation order with hidden slides
// left out unless include_hidden is set.
export_slide_order :: proc(d: ^deck.Deck, include_hidden: bool) -> (order: [deck.MAX_SLIDES]deck.Slide_Id, count: int) {
	all, total := deck.slide_order(d)
	for id in all[:total] {
		s := deck.slide_by_id(d, id)
		if s == nil || (s.hidden && !include_hidden) { continue }
		order[count] = id
		count += 1
	}
	return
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
	"/usr/share/fonts/noto/NotoSansSymbols-Regular.ttf",
	"/usr/share/fonts/truetype/noto/NotoSansSymbols-Regular.ttf",
	"/usr/share/fonts/noto/NotoSansMath-Regular.ttf",
	"/usr/share/fonts/truetype/noto/NotoSansMath-Regular.ttf",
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
	families: bit_set[0..=deck.MAX_FAMILIES], // index 0 is the deck default
	named_only: bool,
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
	return Loaded_Font{bytes = bytes, ttf = ttf, path = strings.clone(path, allocator)}, true
}

@(private = "file")
resolve_fonts :: proc(opts: Options, allocator := context.allocator, table: ^deck.Font_Table = nil) -> (fonts: [dynamic]Loaded_Font, err: Error) {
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
	if table != nil {
		for index in 1 ..= int(table.count) {
			name := deck.font_name(table, u8(index))
			path := installed_truetype_path(name, allocator)
			if path == "" { continue }
			defer delete(path, allocator)
			slot := -1
			for lf, i in fonts {
				if lf.path == path { slot = i; break }
			}
			if slot < 0 {
				lf, ok := load_ttf_file(path, allocator)
				if !ok { continue }
				lf.named_only = true
				slot = len(fonts)
				append(&fonts, lf)
			}
			fonts[slot].families += {index}
			if index == int(table.default_family) { fonts[slot].families += {0} }
		}
	}
	return fonts, .None
}

// Fontconfig may return a substitute even when the requested family is
// missing. Only embed an exact family match and a face our TTF reader supports.
@(private = "file")
installed_truetype_path :: proc(name: string, allocator: mem.Allocator) -> string {
	when ODIN_OS == .Linux {
		state, out, errors, err := os.process_exec({
			command = {"fc-match", "--format", "%{family}\n%{file}\n%{index}", "--", name},
		}, allocator)
		defer delete(out, allocator)
		defer delete(errors, allocator)
		if err != nil || !state.exited || state.exit_code != 0 { return "" }
		lines := strings.split(string(out), "\n", allocator)
		defer delete(lines, allocator)
		if len(lines) != 3 || lines[2] != "0" { return "" }
		names := lines[0]
		for alias in strings.split_iterator(&names, ",") {
			if strings.equal_fold(strings.trim_space(alias), strings.trim_space(name)) {
				return strings.clone(lines[1], allocator)
			}
		}
	}
	return ""
}

// At most this many fontconfig processes per export, so a deck full of
// characters no installed font covers cannot stall the export.
MAX_FONTCONFIG_LOOKUPS :: 32

// Query fontconfig on Linux for a single-face TrueType font covering ch.
@(private = "file")
fallback_truetype_for_rune :: proc(ch: rune, allocator: mem.Allocator) -> string {
	when ODIN_OS == .Linux {
		pat_buf: [64]u8
		pat := fmt.bprintf(pat_buf[:], "sans-serif:charset=%x:fontformat=TrueType", u32(ch))
		state, out, errors, err := os.process_exec({
			command = {"fc-match", "--format", "%{file}\n%{index}", "--", pat},
		}, allocator)
		defer delete(out, allocator)
		defer delete(errors, allocator)
		if err != nil || !state.exited || state.exit_code != 0 { return "" }
		lines := strings.split(string(out), "\n", allocator)
		defer delete(lines, allocator)
		if len(lines) != 2 || lines[1] != "0" || len(lines[0]) == 0 { return "" }
		return strings.clone(lines[0], allocator)
	}
	return ""
}

@(private = "file")
font_for_rune :: proc(fonts: []Loaded_Font, ch: rune, family: u8 = 0) -> (font_idx: int, gid: u16) {
	for &lf, i in fonts {
		if int(family) in lf.families {
			if g := ttf_lookup_glyph(&lf.ttf, ch); g != 0 { return i, g }
			break
		}
	}
	for &lf, i in fonts {
		if lf.named_only { continue }
		if g := ttf_lookup_glyph(&lf.ttf, ch); g != 0 {
			return i, g
		}
	}
	return 0, 0
}

@(private = "file")
measure_rune_pt :: proc(fonts: []Loaded_Font, ch: rune, font_pt: f32, family: u8 = 0) -> f32 {
	fi, gid := font_for_rune(fonts, ch, family)
	adv := ttf_advance_width(&fonts[fi].ttf, gid)
	return f32(adv) * font_pt / f32(fonts[fi].ttf.units_per_em)
}

@(private = "file")
measure_text_pt :: proc(fonts: []Loaded_Font, text: string, font_pt: f32, family: u8 = 0) -> f32 {
	total: f32 = 0
	for ch in text {
		total += measure_rune_pt(fonts, ch, font_pt, family)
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
	marker:    string, // drawn before a list item's first line: "• " or its number
}

// wrap_at_grapheme matches native/bullets.odin's bullet_wrap_at: prefer the
// last space that fits, falling back to a grapheme boundary for a long word.
@(private = "file")
wrap_at_grapheme :: proc(fonts: []Loaded_Font, text: string, font_pt: f32, width: f32, field:^deck.Field=nil) -> int {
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
		style := pdf_character_at(field,text,end)
		advance += measure_text_pt(fonts, cluster, style.size == 0 ? font_pt : f32(style.size)/100, style.family)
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
layout_body_lines :: proc(fonts: []Loaded_Font, source: string, font_pt: f32, max_w: f32, out: ^[dynamic]Body_Line, field:^deck.Field=nil) {
	if len(source) == 0 {
		return
	}
	space := max(f32(1), measure_rune_pt(fonts, ' ', font_pt))
	plain_lines := make([dynamic]string, 0, 8, out.allocator)
	defer delete(plain_lines)

	start, paragraph := 0, 0
	for start < len(source) {
		end := start
		for end < len(source) && source[end] != '\n' && source[end] != '\r' {
			end += 1
		}
		line := source[start:end]
		// A numbered item draws its number where a bullet draws "• ".
		level, at, marker_text, is_bullet := deck.list_item(line, false)
		if field != nil { level, at, marker_text, is_bullet = deck.paragraph_list_item(field.format, paragraph, line) }
		if is_bullet {
			marker := measure_text_pt(fonts, marker_text, font_pt)
			hanging := max(1, int(math.round(marker / space)))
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
					marker    = marker_text,
				})
			} else {
				first := true
				line_width := available - marker
				for len(remaining) > 0 {
					cut := wrap_at_grapheme(fonts, remaining, font_pt, line_width,field)
					line_indent := first ? indent : indent + hanging
					append(out, Body_Line{
						x         = MARGIN_X + f32(line_indent) * space,
						indent    = line_indent,
						level     = level,
						is_bullet = first,
						text      = remaining[:cut],
						marker    = first ? marker_text : "",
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
			wrap_paragraph(fonts, line, font_pt, max_w, &plain_lines,field)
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
			paragraph += 1
		}
	}
}

// layout_body computes the PDF visual lines and space width for a slide body
// without emitting a full PDF, so headless tests can compare bullet levels and
// horizontal positions directly with Present (native/bullets.odin).
layout_body :: proc(
	text: string,
	opts: Options = {},
	max_w := CONTENT_WIDTH, // a 16:9 page's; pdf_content_width gives another deck's
	font_pt := BODY_FONT_PT,
	allocator := context.allocator,
	field: ^deck.Field = nil, // the field text is from, for its numbered items
) -> (lines: []Body_Line, space_pt: f32, err: Error) {
	fonts, font_err := resolve_fonts(opts, allocator)
	if font_err != .None {
		return nil, 0, font_err
	}
	defer {
		for lf in fonts {
			delete(lf.bytes, allocator)
			delete(lf.path, allocator)
		}
		delete(fonts)
	}
	space_pt = max(f32(1), measure_rune_pt(fonts[:], ' ', font_pt))
	out := make([dynamic]Body_Line, 0, 16, allocator)
	layout_body_lines(fonts[:], text, font_pt, max_w, &out, field)
	return out[:], space_pt, .None
}

// wrap_paragraph breaks a single paragraph (no '\n') into lines fitting max_w
// points, preferring word boundaries and falling back to rune boundaries for
// words wider than max_w. Returned slices borrow text.
@(private = "file")
wrap_paragraph :: proc(fonts: []Loaded_Font, text: string, font_pt: f32, max_w: f32, out: ^[dynamic]string, field:^deck.Field=nil) {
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
			style := pdf_character_at(field,text,i)
			rw := measure_rune_pt(fonts, r, style.size == 0 ? font_pt : f32(style.size)/100, style.family)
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
wrap_text :: proc(fonts: []Loaded_Font, text: string, font_pt: f32, max_w: f32, out: ^[dynamic]string, field:^deck.Field=nil) {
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
			wrap_paragraph(fonts, para, font_pt, max_w, out,field)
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
	fonts: []Loaded_Font,
	active_fonts: []Active_Font,
	line: string,
	x, baseline_y: f32,
	font_pt: f32,
	prefix := "",
	bits: u8 = 0,
	family: u8 = 0,
) {
	if len(prefix) == 0 && len(line) == 0 {
		return
	}
	fmt.sbprintf(sb, "BT 1 0 %.3f 1 %.2f %.2f Tm\n", bits & deck.ITALIC != 0 ? 0.212 : 0.0, x, baseline_y)
	if bits & deck.BOLD != 0 { fmt.sbprintf(sb,"%.3f w 2 Tr\n", font_pt*0.032) }
	cur_font := -1
	in_hex := false
	emit_part :: proc(sb: ^strings.Builder, fonts: []Loaded_Font, family: u8, active_fonts: []Active_Font, part: string, font_pt: f32, cur_font: ^int, in_hex: ^bool) {
		for ch in part {
			source, _ := font_for_rune(fonts, ch, family)
			fi := 0
			gid: u16 = 0
			for &af, idx in active_fonts {
				if af.src_idx == source {
					fi = idx
					gid = af.subset.rune_to_gid[ch]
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
	emit_part(sb, fonts, family, active_fonts, prefix, font_pt, &cur_font, &in_hex)
	emit_part(sb, fonts, family, active_fonts, line, font_pt, &cur_font, &in_hex)
	if in_hex {
		strings.write_string(sb, "> Tj\n")
	}
	strings.write_string(sb, "ET\n")
}

@(private = "file")
// Wrapped lines borrow slices of the source field. Locate each run in the
// original UTF-8 text even when a bullet prefix or wrap space was omitted.
pdf_character_at :: proc(field: ^deck.Field, text: string, offset: int) -> deck.Character {
	if field == nil || len(field.format.runs) == 0 || len(text) == 0 { return {} }
	start := int(uintptr(raw_data(text)) - uintptr(raw_data(field.text)))
	return deck.character_at(field.format, start+offset)
}

line_points :: proc(field:^deck.Field,line:string,base:f32) -> f32 {
	if len(line)==0 { return base }
	at:=int(uintptr(raw_data(line))-uintptr(raw_data(field.text)))
	end:=at+len(line)
	height:f32
	for at<end {
		c,next:=deck.character_segment(field.format,at,end)
		height=max(height,c.size==0 ? base : f32(c.size)/100)
		at=next
	}
	return height
}

// base is the style bits the field's text takes where its runs do not set
// them: a placeholder's master emphasis (deck.look_bits).
emit_field_line :: proc(b: ^strings.Builder, fonts: []Loaded_Font, active: []Active_Font, f: ^deck.Field, line: string, x,y,pt,width: f32, color: dagda.Color, prefix := "", base: u8 = 0) {
	shape := deck.is_shape_text(f)
	if !shape && base==0 && len(f.format.runs)==0 && len(f.format.aligns)==0 { emit_text_line(b,fonts,active,line,x,y,pt,prefix); return }
	start := len(line)>0 ? int(uintptr(raw_data(line))-uintptr(raw_data(f.text))) : 0
	paragraph := deck.paragraph_at(string(f.text),start)
	a := shape ? deck.shape_paragraph_align(f.format,paragraph) : deck.alignment_at(f.format,paragraph)
	prefix_w := measure_text_pt(fonts,prefix,pt)
	advance:f32
	for at:=0;at<len(line); {
		c,next:=deck.character_segment(f.format,start+at,start+len(line))
		advance+=measure_text_pt(fonts,line[at:next-start],c.size==0 ? pt : f32(c.size)/100,c.family)
		at=next-start
	}
	spare := max(0,width-prefix_w-advance)
	pen := x + (a == .Center ? spare/2 : a == .Right ? spare : 0)
	if prefix!="" { emit_text_line(b,fonts,active,prefix,pen,y,pt); pen+=prefix_w }
	for at:=0; at<len(line); {
		c, next := deck.character_segment(f.format, start+at, start+len(line))
		end := next - start
		part := line[at:end]
		bits:=(base&~c.bits_mask)|c.bits
		points:=c.size==0 ? pt : f32(c.size)/100
		ink:=deck.ink_color(c.ink,color)
		ink,bits=pdf_link_style(c,ink,bits)
		w := measure_text_pt(fonts,part,points,c.family)
		pdf_link_area(c,pen,y-points*0.25,w,points*1.2)
		if c.highlight!=0 {
			// The highlight fills the run's line box behind its glyphs.
			hl:=deck.ink_color(c.highlight,{})
			fmt.sbprintf(b,"q %.5f %.5f %.5f rg %.3f %.3f %.3f %.3f re f Q\n",f32(hl.r)/255,f32(hl.g)/255,f32(hl.b)/255,pen,y-points*0.25,w,points*1.2)
		}
		fmt.sbprintf(b,"q %.4f %.4f %.4f RG\n",f32(ink.r)/255,f32(ink.g)/255,f32(ink.b)/255)
		write_pdf_color(b,ink)
		emit_text_line(b,fonts,active,part,pen,y,points,bits=bits,family=c.family)
		if bits&deck.UNDERLINE!=0 { fmt.sbprintf(b,"%.3f %.3f %.3f %.3f re f\n",pen,y-points*0.12,w,points*0.055) }
		// Strikethrough crosses the run where the editor draws it, near the middle of its lowercase letters.
		if bits&deck.STRIKETHROUGH!=0 { fmt.sbprintf(b,"%.3f %.3f %.3f %.3f re f\n",pen,y+points*0.28,w,points*0.055) }
		strings.write_string(b,"Q\n")
		pen+=w
		at=end
	}
}

PDF_EMU_PER_PT :: f32(12700)

// Cubic Bezier control-point factor for a quarter-circle arc: 4*(sqrt(2)-1)/3.
@(private = "file")
PDF_BEZIER_KAPPA :: f32(0.55228475)

@(private = "file")
PDF_Image :: struct {
	hash:     deck.Image_Hash,
	pdf_name: string, // "/Im1", "/Im2", ...
	xobj_id:  int,
}

@(private = "file")
PDF_Alpha_State :: struct {
	fill_a:   u8,
	stroke_a: u8,
	pdf_name: string, // "/GS1", "/GS2", ...
	obj_id:   int,
}

@(private = "file")
find_pdf_image :: proc(images: []PDF_Image, hash: deck.Image_Hash) -> (string, bool) {
	for im in images {
		if im.hash == hash {
			return im.pdf_name, true
		}
	}
	return "", false
}

@(private = "file")
find_pdf_alpha :: proc(states: []PDF_Alpha_State, fill_a, stroke_a: u8) -> (string, bool) {
	for st in states {
		if st.fill_a == fill_a && st.stroke_a == stroke_a {
			return st.pdf_name, true
		}
	}
	return "", false
}

@(private = "file")
emit_pdf_image_xobject :: proc(pdf: ^PDF_Builder, pic: ^deck.Picture, allocator: mem.Allocator) -> (xobj_id: int, ok: bool) {
	if pic == nil || len(pic.bytes) == 0 {
		return 0, false
	}
	kind := image.which_bytes(pic.bytes)
	if kind == .JPEG {
		img, err := image.load_from_bytes(pic.bytes)
		defer image.destroy(img)
		if err != nil || img == nil || img.width <= 0 || img.height <= 0 {
			return 0, false
		}
		if img.channels == 3 || img.channels == 1 {
			xobj_id = pdf_reserve_obj(pdf)
			cs := img.channels == 1 ? "/DeviceGray" : "/DeviceRGB"
			extra := fmt.aprintf(
				"/Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace %s /BitsPerComponent 8 /Filter /DCTDecode",
				img.width, img.height, cs,
				allocator = allocator,
			)
			defer delete(extra, allocator)
			pdf_write_stream_obj(pdf, xobj_id, pic.bytes, extra, compress = false)
			return xobj_id, true
		}
	}

	img, err := image.load_from_bytes(pic.bytes, {.alpha_add_if_missing})
	defer image.destroy(img)
	if err != nil || img == nil || img.width <= 0 || img.height <= 0 || img.channels != 4 {
		return 0, false
	}
	pixel_count := img.width * img.height
	rgb := make([]u8, pixel_count * 3, allocator)
	defer delete(rgb, allocator)
	alpha := make([]u8, pixel_count, allocator)
	defer delete(alpha, allocator)
	has_alpha := false

	if img.depth == 16 {
		rgba16, conv_ok := image.to_rgba16(img)
		if !conv_ok {
			return 0, false
		}
		for px, i in rgba16 {
			rgb[3 * i + 0] = u8(px[0] >> 8)
			rgb[3 * i + 1] = u8(px[1] >> 8)
			rgb[3 * i + 2] = u8(px[2] >> 8)
			a := u8(px[3] >> 8)
			alpha[i] = a
			if a < 255 {
				has_alpha = true
			}
		}
	} else if img.depth == 8 {
		src := img.pixels[:]
		if len(src) < pixel_count * 4 {
			return 0, false
		}
		for i in 0 ..< pixel_count {
			rgb[3 * i + 0] = src[4 * i + 0]
			rgb[3 * i + 1] = src[4 * i + 1]
			rgb[3 * i + 2] = src[4 * i + 2]
			a := src[4 * i + 3]
			alpha[i] = a
			if a < 255 {
				has_alpha = true
			}
		}
	} else {
		return 0, false
	}

	smask_id := 0
	if has_alpha {
		smask_id = pdf_reserve_obj(pdf)
		smask_extra := fmt.aprintf(
			"/Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace /DeviceGray /BitsPerComponent 8",
			img.width, img.height,
			allocator = allocator,
		)
		defer delete(smask_extra, allocator)
		pdf_write_stream_obj(pdf, smask_id, alpha, smask_extra)
	}

	xobj_id = pdf_reserve_obj(pdf)
	extra: string
	if smask_id != 0 {
		extra = fmt.aprintf(
			"/Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace /DeviceRGB /BitsPerComponent 8 /SMask %d 0 R",
			img.width, img.height, smask_id,
			allocator = allocator,
		)
	} else {
		extra = fmt.aprintf(
			"/Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace /DeviceRGB /BitsPerComponent 8",
			img.width, img.height,
			allocator = allocator,
		)
	}
	defer delete(extra, allocator)
	pdf_write_stream_obj(pdf, xobj_id, rgb, extra)
	return xobj_id, true
}

@(private = "file")
emit_pdf_rounded_rect_path :: proc(cb: ^strings.Builder, x, y, w, h, r: f32) {
	if r <= 0.01 {
		fmt.sbprintf(cb, "%.2f %.2f %.2f %.2f re\n", x, y, w, h)
		return
	}
	rad := min(r, min(w, h) * 0.5)
	c := rad * PDF_BEZIER_KAPPA
	fmt.sbprintf(cb, "%.2f %.2f m\n", x + rad, y)
	fmt.sbprintf(cb, "%.2f %.2f l\n", x + w - rad, y)
	fmt.sbprintf(cb, "%.2f %.2f %.2f %.2f %.2f %.2f c\n", x + w - rad + c, y, x + w, y + rad - c, x + w, y + rad)
	fmt.sbprintf(cb, "%.2f %.2f l\n", x + w, y + h - rad)
	fmt.sbprintf(cb, "%.2f %.2f %.2f %.2f %.2f %.2f c\n", x + w, y + h - rad + c, x + w - rad + c, y + h, x + w - rad, y + h)
	fmt.sbprintf(cb, "%.2f %.2f l\n", x + rad, y + h)
	fmt.sbprintf(cb, "%.2f %.2f %.2f %.2f %.2f %.2f c\n", x + rad - c, y + h, x, y + h - rad + c, x, y + h - rad)
	fmt.sbprintf(cb, "%.2f %.2f l\n", x, y + rad)
	fmt.sbprintf(cb, "%.2f %.2f %.2f %.2f %.2f %.2f c h\n", x, y + rad - c, x + rad - c, y, x + rad, y)
}

// A preset's outline (#53) as one closed polygon; y runs up the page.
@(private = "file")
emit_pdf_outline_path :: proc(cb: ^strings.Builder, sh: deck.Shape, x, top_y: f32) {
	pts: [deck.MAX_OUTLINE_POINTS]deck.Shape_Point
	n := deck.shape_outline(sh, pts[:])
	for p, i in pts[:n] {
		fmt.sbprintf(cb, "%.2f %.2f %s\n", x + f32(p.x) / PDF_EMU_PER_PT, top_y - f32(p.y) / PDF_EMU_PER_PT, i == 0 ? "m" : "l")
	}
	if n > 0 { strings.write_string(cb, "h\n") }
}

@(private = "file")
emit_pdf_ellipse_path :: proc(cb: ^strings.Builder, x, y, w, h: f32) {
	rx := w * 0.5
	ry := h * 0.5
	cx := x + rx
	cy := y + ry
	kx := rx * PDF_BEZIER_KAPPA
	ky := ry * PDF_BEZIER_KAPPA
	fmt.sbprintf(cb, "%.2f %.2f m\n", cx + rx, cy)
	fmt.sbprintf(cb, "%.2f %.2f %.2f %.2f %.2f %.2f c\n", cx + rx, cy + ky, cx + kx, cy + ry, cx, cy + ry)
	fmt.sbprintf(cb, "%.2f %.2f %.2f %.2f %.2f %.2f c\n", cx - kx, cy + ry, cx - rx, cy + ky, cx - rx, cy)
	fmt.sbprintf(cb, "%.2f %.2f %.2f %.2f %.2f %.2f c\n", cx - rx, cy - ky, cx - kx, cy - ry, cx, cy - ry)
	fmt.sbprintf(cb, "%.2f %.2f %.2f %.2f %.2f %.2f c h\n", cx + kx, cy - ry, cx + rx, cy - ky, cx + rx, cy)
}

// pdf_transform_begin turns and mirrors what follows about the centre of r,
// as the object's transform draws it, in a q … Q of its own that
// pdf_transform_end closes. For text it only turns: text is never
// mirrored, and a vertical flip turns it upside down (deck.text_rotation).
@(private = "file")
pdf_transform_begin :: proc(cb: ^strings.Builder, d: ^deck.Deck, r: deck.Box_Rect, t: deck.Object_Transform, text := false) -> bool {
	deg := text ? deck.text_rotation(t) : deck.rotation_degrees(t)
	fx, fy := f64(1), f64(1)
	if !text && t.flip_h { fx = -1 }
	if !text && t.flip_v { fy = -1 }
	if deg == 0 && fx == 1 && fy == 1 { return false }
	// Clockwise on the slide is clockwise on the page, whose y runs up.
	rad := deg * math.PI / 180
	cs, sn := math.cos(rad), math.sin(rad)
	a, b, c, dd := cs * fx, -sn * fx, sn * fy, cs * fy
	cx := (f64(r.x) + f64(r.width) / 2) / f64(PDF_EMU_PER_PT)
	cy := f64(pdf_page_height(d)) - (f64(r.y) + f64(r.height) / 2) / f64(PDF_EMU_PER_PT)
	fmt.sbprintf(cb, "q %.5f %.5f %.5f %.5f %.3f %.3f cm\n", a, b, c, dd, cx - (a * cx + c * cy), cy - (b * cx + dd * cy))
	return true
}

// pdf_transform_end closes what pdf_transform_begin opened.
@(private = "file")
pdf_transform_end :: proc(cb: ^strings.Builder, opened: bool) {
	if opened { strings.write_string(cb, "Q\n") }
}

@(private = "file")
emit_pdf_shapes :: proc(
	d: ^deck.Deck,
	slide: ^deck.Slide,
	cb: ^strings.Builder,
	shapes: []deck.Shape,
	pdf_images: []PDF_Image,
	alpha_states: []PDF_Alpha_State,
) {
	for sh in shapes {
		x := f32(sh.rect.x) / PDF_EMU_PER_PT
		w := f32(sh.rect.width) / PDF_EMU_PER_PT
		h := f32(sh.rect.height) / PDF_EMU_PER_PT
		top_y := pdf_page_height(d) - f32(sh.rect.y) / PDF_EMU_PER_PT
		y := top_y - h
		if !(w > 0 && h > 0) {
			continue
		}
		turned := pdf_transform_begin(cb, d, sh.rect, sh.transform)
		defer pdf_transform_end(cb, turned)

		switch sh.kind {
		case .Picture:
			if name, ok := find_pdf_image(pdf_images, sh.image); ok {
				// The whole image at its place, clipped to the frame of a
				// cropped picture and to the page.
				sw, sh_h := deck.slide_dimensions(d)
				full, visible := deck.picture_draw_rects(sh, sw, sh_h)
				if visible.width <= 0 || visible.height <= 0 { continue }
				pdf_picture_alt_begin(cb, sh)
				strings.write_string(cb, "q ")
				if sh.crop != {} {
					fmt.sbprintf(cb, "%.2f %.2f %.2f %.2f re W n ",
						f32(visible.x) / PDF_EMU_PER_PT, pdf_page_height(d) - f32(i64(visible.y) + i64(visible.height)) / PDF_EMU_PER_PT,
						f32(visible.width) / PDF_EMU_PER_PT, f32(visible.height) / PDF_EMU_PER_PT)
				} else if visible != sh.rect {
					fmt.sbprintf(cb, "0 0 %.2f %.2f re W n ", f32(pdf_page_width(d)), f32(pdf_page_height(d)))
				}
				fw := f32(full.width) / PDF_EMU_PER_PT
				fh := f32(full.height) / PDF_EMU_PER_PT
				fx := f32(full.x) / PDF_EMU_PER_PT
				fy := pdf_page_height(d) - f32(full.y) / PDF_EMU_PER_PT - fh
				fmt.sbprintf(cb, "%.2f 0 0 %.2f %.2f %.2f cm %s Do Q\n", fw, fh, fx, fy, name)
				pdf_picture_alt_end(cb, sh)
			}
		case .Line:
			stroke_w := f32(sh.outline_width) / PDF_EMU_PER_PT
			outline := deck.resolve_color(d, slide, sh.outline)
			if outline.a == 0 || !(stroke_w > 0) {
				continue
			}
			sx := (sh.line_ends & 1) != 0 ? x + w : x
			sy := ((sh.line_ends >> 1) & 1) != 0 ? y : top_y
			ex := ((sh.line_ends >> 2) & 1) != 0 ? x + w : x
			ey := ((sh.line_ends >> 3) & 1) != 0 ? y : top_y
			strings.write_string(cb, "q ")
			if outline.a < 255 {
				if gs, ok := find_pdf_alpha(alpha_states, 255, outline.a); ok {
					fmt.sbprintf(cb, "%s gs ", gs)
				}
			}
			fmt.sbprintf(
				cb,
				"%.4f %.4f %.4f RG %.2f w 2 J %.2f %.2f m %.2f %.2f l S Q\n",
				f32(outline.r) / 255.0, f32(outline.g) / 255.0, f32(outline.b) / 255.0,
				stroke_w, sx, sy, ex, ey,
			)
		case .Rectangle, .Ellipse:
			fill := deck.resolve_color(d, slide, sh.fill)
			outline := deck.resolve_color(d, slide, sh.outline)
			has_fill := fill.a > 0
			stroke_w := f32(sh.outline_width) / PDF_EMU_PER_PT
			has_stroke := outline.a > 0 && stroke_w > 0
			if !has_fill && !has_stroke {
				continue
			}
			strings.write_string(cb, "q\n")
			fa := has_fill ? fill.a : u8(255)
			sa := has_stroke ? outline.a : u8(255)
			if fa < 255 || sa < 255 {
				if gs, ok := find_pdf_alpha(alpha_states, fa, sa); ok {
					fmt.sbprintf(cb, "%s gs\n", gs)
				}
			}
			if has_fill {
				fmt.sbprintf(cb, "%.4f %.4f %.4f rg\n", f32(fill.r) / 255.0, f32(fill.g) / 255.0, f32(fill.b) / 255.0)
			}
			if has_stroke {
				fmt.sbprintf(cb, "%.4f %.4f %.4f RG %.2f w\n", f32(outline.r) / 255.0, f32(outline.g) / 255.0, f32(outline.b) / 255.0, stroke_w)
			}
			if deck.is_preset(sh) {
				emit_pdf_outline_path(cb, sh, x, top_y)
			} else if sh.kind == .Rectangle {
				emit_pdf_rounded_rect_path(cb, x, y, w, h, f32(sh.corner_radius) / PDF_EMU_PER_PT)
			} else {
				emit_pdf_ellipse_path(cb, x, y, w, h)
			}
			if has_fill && has_stroke {
				strings.write_string(cb, "B\n")
			} else if has_fill {
				strings.write_string(cb, "f\n")
			} else {
				strings.write_string(cb, "S\n")
			}
			strings.write_string(cb, "Q\n")
		}
	}
}

// Text inside a rectangle or ellipse, wrapped in its text area (the shape, or
// for an ellipse its largest inner rectangle, less the insets), clipped to it,
// and placed at the top, middle or bottom.
@(private = "file")
emit_pdf_shape_text :: proc(d: ^deck.Deck, slide: ^deck.Slide, cb: ^strings.Builder, fonts: []Loaded_Font, active_fonts: []Active_Font, ascent: f32, sh: ^deck.Shape) {
	if !sh.has_text || len(sh.text.text) == 0 { return }
	field := deck.shape_text_field(sh)
	if field == nil { return }
	page := dagda.Rect{width = pdf_page_width(d), height = pdf_page_height(d)}
	r := deck.slide_bounds(deck.shape_text_rect(d, slide, sh, sh.rect), page, deck.slide_size_of(d))
	if !(r.width > 0 && r.height > 0) { return }
	turned := pdf_transform_begin(cb, d, sh.rect, sh.transform, text = true)
	defer pdf_transform_end(cb, turned)
	size := f32(deck.shape_text_points(sh))
	color := deck.shape_text_color(d, slide, sh)
	lines: [dynamic]string
	defer delete(lines)
	wrap_text(fonts, string(field.text), size, r.width, &lines, field)
	block: f32
	for line in lines { block += line_points(field, line, size) * 1.2 }
	top := pdf_page_height(d) - r.y
	switch deck.shape_text_body(d, slide, sh).valign {
	case .Top, .Inherit:
	case .Middle: top -= max(0, (r.height - block) * 0.5)
	case .Bottom: top -= max(0, r.height - block)
	}
	fmt.sbprintf(cb, "q %.2f %.2f %.2f %.2f re W n\n", r.x, pdf_page_height(d)-r.y-r.height, r.width, r.height)
	write_pdf_color(cb, color)
	for line in lines {
		height := line_points(field, line, size)
		y := top - height * ascent
		if y < pdf_page_height(d) - r.y - r.height { break }
		emit_field_line(cb, fonts, active_fonts, field, line, r.x, y, size, r.width, color)
		top -= height * 1.2
	}
	strings.write_string(cb, "Q\n")
}

// emit_pdf_art_text draws the text of the master's and layout's art, over
// all of that art: text boxes at their size and colour, and the text of
// rectangles and ellipses as on a slide.
@(private = "file")
emit_pdf_art_text :: proc(d: ^deck.Deck, slide: ^deck.Slide, cb: ^strings.Builder, fonts: []Loaded_Font, active_fonts: []Active_Font, ascent: f32) {
	page := dagda.Rect{width = pdf_page_width(d), height = pdf_page_height(d)}
	art := deck.resolve_art(d, slide)
	for objects in ([2][]deck.Art_Object{art.master_art, art.layout_art}) {
		for &obj in objects {
			if obj.kind == .Shape {
				if deck.shape_takes_text(obj.shape.kind) { emit_pdf_shape_text(d, slide, cb, fonts, active_fonts, ascent, &obj.shape) }
				continue
			}
			box := &obj.box
			if len(box.field.text) == 0 { continue }
			r := deck.slide_bounds(box.field.rect, page, deck.slide_size_of(d))
			if !(r.width > 0 && r.height > 0) { continue }
			rc := deck.resolve_character(d, slide, 0, {}, default_size = box.default_size)
			size := f32(rc.size) / 100
			turned := pdf_transform_begin(cb, d, box.field.rect, box.transform, text = true)
			fmt.sbprintf(cb, "q %.2f %.2f %.2f %.2f re W n\n", r.x, pdf_page_height(d)-r.y-r.height, r.width, r.height)
			write_pdf_color(cb, rc.color)
			lines: [dynamic]string
			wrap_text(fonts, string(box.field.text), size, r.width, &lines, &box.field)
			top := pdf_page_height(d) - r.y
			for line in lines {
				height := line_points(&box.field, line, size)
				y := top - height * ascent
				if y < pdf_page_height(d) - r.y - r.height { break }
				emit_field_line(cb, fonts, active_fonts, &box.field, line, r.x, y, size, r.width, rc.color)
				top -= height * 1.2
			}
			delete(lines)
			strings.write_string(cb, "Q\n")
			pdf_transform_end(cb, turned)
		}
	}
}

// pdf_valign_offset is how far below its box's top a text block of the
// given height starts, for the object's vertical alignment.
@(private = "file")
pdf_valign_offset :: proc(d: ^deck.Deck, slide: ^deck.Slide, id: dagda.Object_Id, box_height, block: f32) -> f32 {
	valign, _ := deck.text_valign(d, slide, id)
	#partial switch valign {
	case .Middle: return max(0, (box_height - block) * 0.5)
	case .Bottom: return max(0, box_height - block)
	}
	return 0
}

// pdf_block_height is how tall lines of field's text stand, from the top of
// the first to the foot of the last line's text, each line taking line_pt
// for a size of base points: what a vertical anchor places.
@(private = "file")
pdf_block_height :: proc(field: ^deck.Field, lines: []string, base, line_pt: f32) -> f32 {
	block: f32
	for line, k in lines {
		points := line_points(field, line, base)
		block += k < len(lines) - 1 ? line_pt * points / base : points
	}
	return block
}

@(private = "file")
write_pdf_color :: proc(cb: ^strings.Builder, color: dagda.Color) {
	fmt.sbprintf(cb, "%.5f %.5f %.5f rg\n", f32(color.r)/255, f32(color.g)/255, f32(color.b)/255)
}

// emit_pdf_header_footer draws the slide's date, footer and slide number,
// each on one line in its placeholder's rectangle, centred vertically and
// aligned as the placeholder says, above the backdrop and below the
// slide's own content.
@(private = "file")
emit_pdf_header_footer :: proc(d: ^deck.Deck, slide: ^deck.Slide, cb: ^strings.Builder, fonts: []Loaded_Font, active_fonts: []Active_Font, ascent: f32, today: deck.Calendar_Date) {
	if !deck.slide_has_header_footer(d, slide) { return }
	items: deck.Header_Footer_Items
	deck.header_footer_items(d, slide, today, &items)
	page := dagda.Rect{width = pdf_page_width(d), height = pdf_page_height(d)}
	for item in items.items[:items.count] {
		r := deck.slide_bounds(item.rect, page, deck.slide_size_of(d))
		if !(r.width > 0 && r.height > 0) { continue }
		size := f32(item.size) / 100
		inset := f32(7.2)
		width := measure_text_pt(fonts, item.text, size, item.family_index)
		x := r.x + inset
		#partial switch item.align {
		case .Center: x = r.x + (r.width - width) / 2
		case .Right:  x = r.x + r.width - inset - width
		}
		baseline := pdf_page_height(d) - r.y - (r.height - size) / 2 - size * ascent
		fmt.sbprintf(cb, "q %.2f %.2f %.2f %.2f re W n\n", r.x, pdf_page_height(d) - r.y - r.height, r.width, r.height)
		write_pdf_color(cb, item.color)
		emit_text_line(cb, fonts, active_fonts, item.text, x, baseline, size, family = item.family_index)
		strings.write_string(cb, "Q\n")
	}
}

@(private = "file")
emit_slide_stream :: proc(
	d: ^deck.Deck,
	colors: deck.Palette,
	cb: ^strings.Builder,
	fonts: []Loaded_Font,
	active_fonts: []Active_Font,
	primary_ascent_ratio: f32,
	title: deck.Field_Snapshot,
	body: deck.Field_Snapshot,
	slide: ^deck.Slide,
	shapes: []deck.Shape,
	pdf_images: []PDF_Image,
	alpha_states: []PDF_Alpha_State,
	title_lines: ^[dynamic]string,
	body_lines: ^[dynamic]Body_Line,
	today: deck.Calendar_Date,
) {
	page := dagda.Rect{width = pdf_page_width(d), height = pdf_page_height(d)}
	// The master's title and body styles scale the stock sizes and set the
	// colours; an unedited master leaves both as they were.
	title_look, body_look := deck.slide_title_look(d, slide), deck.slide_body_look(d, slide)
	title_pt, title_line_pt := TITLE_FONT_PT * title_look.scale, TITLE_LINE_PT * title_look.scale
	body_pt, body_line_pt := BODY_FONT_PT * body_look.scale, BODY_LINE_PT * body_look.scale
	// The title and body sit in their stored boxes, their text starting
	// where the editor starts it (deck.editor_text_area).
	title_box := deck.editor_text_area(title.rect, page, deck.slide_size_of(d))
	body_box := deck.editor_text_area(body.rect, page, deck.slide_size_of(d))
	title_rect := deck.slide_bounds(title.rect, page, deck.slide_size_of(d))
	body_rect := deck.slide_bounds(body.rect, page, deck.slide_size_of(d))
	clear(title_lines)
	wrap_text(fonts, title.text, title_pt, title_box.width, title_lines,deck.title_field(slide))
	clear(body_lines)
	layout_body_lines(fonts, body.text, body_pt, body_box.width, body_lines,deck.body_field(slide))

	// Slide sheet background: the resolved colour, then a picture
	// background and the master's and layout's art.
	write_pdf_color(cb, deck.resolve_background(d, slide).color)
	fmt.sbprintf(cb, "0 0 %.2f %.2f re f\n", pdf_page_width(d), pdf_page_height(d))
	backdrop: [dynamic]deck.Shape
	backdrop.allocator = context.temp_allocator
	deck.backdrop_shapes(d, slide, &backdrop)
	emit_pdf_shapes(d, slide, cb, backdrop[:], pdf_images, alpha_states)
	emit_pdf_header_footer(d, slide, cb, fonts, active_fonts, primary_ascent_ratio, today)
	emit_pdf_art_text(d, slide, cb, fonts, active_fonts, primary_ascent_ratio)

	// Shapes and embedded pictures in slide order, behind and around text.
	for i in 0..<deck.layer_count(slide) {
		id := deck.layer_id(slide, i)
		if !deck.layer_shown(slide, id) { continue }
		switch id {
		case deck.title_field(slide).info.id:

		// Title text. Lines may run into the box's bottom inset, as in
		// the editor, but stop at its edge.
			field := deck.title_field(slide)
			top := pdf_page_height(d) - title_box.y - pdf_valign_offset(d, slide, id, title_box.height, pdf_block_height(field, title_lines[:], title_pt, title_line_pt))
			floor := pdf_page_height(d) - (title_rect.y + title_rect.height)
			write_pdf_color(cb, title_look.color)
			for line in title_lines^ {
				points := line_points(field, line, title_pt)
				baseline := top - points * primary_ascent_ratio
				if baseline < floor {
					break
				}
				emit_field_line(cb, fonts, active_fonts, field, line, title_box.x, baseline, title_pt, title_box.width, title_look.color, base = deck.look_bits(title_look))
				top -= title_line_pt * points / title_pt
			}

			// Subtle horizontal rule separating title and body.
			rule_y := max(top - title_pt * primary_ascent_ratio + 18, MARGIN_BOTTOM + 24)
			fmt.sbprintf(cb, "0.80 0.84 0.90 RG 1.25 w %.2f %.2f m %.2f %.2f l S\n",
				title_box.x, rule_y, title_box.x + title_box.width, rule_y)

		case deck.body_field(slide).info.id:
			// Body text.
			field := deck.body_field(slide)
			texts := make([]string, len(body_lines), context.temp_allocator)
			for line, k in body_lines^ { texts[k] = line.text }
			top := pdf_page_height(d) - body_box.y - pdf_valign_offset(d, slide, id, body_box.height, pdf_block_height(field, texts, body_pt, body_line_pt))
			floor := pdf_page_height(d) - (body_rect.y + body_rect.height)
			write_pdf_color(cb, body_look.color)
			for line in body_lines^ {
				points := line_points(field, line.text, body_pt)
				baseline := top - points * primary_ascent_ratio
				if baseline < floor {
					break
				}
				if line.is_bullet {
					emit_field_line(cb, fonts, active_fonts, field, line.text, body_box.x+(line.x-MARGIN_X), baseline, body_pt, body_box.width-(line.x-MARGIN_X), body_look.color, prefix = line.marker, base = deck.look_bits(body_look))
				} else if len(line.text) > 0 {
					emit_field_line(cb, fonts, active_fonts, field, line.text, body_box.x+(line.x-MARGIN_X), baseline, body_pt, body_box.width-(line.x-MARGIN_X), body_look.color, base = deck.look_bits(body_look))
				}
				top -= body_line_pt * points / body_pt
			}
		case:
			if t, is_text := deck.free_text(d, slide, id); is_text {
				r := deck.slide_bounds(t.field.rect, page, deck.slide_size_of(d))
				look := deck.Placeholder_Look{color = colors.body, scale = 1}
				if t.placeholder != nil { look = deck.placeholder_look(d, slide, t.placeholder.kind, t.placeholder.index) }
				size := f32(t.default_size) / 100.0 * (t.placeholder != nil ? 1 : look.scale)
				turned := false
				if box := deck.text_box(slide, id); box != nil { turned = pdf_transform_begin(cb, d, box.field.rect, box.transform, text = true) }
				fmt.sbprintf(cb, "q %.2f %.2f %.2f %.2f re W n\n", r.x, pdf_page_height(d)-r.y-r.height, r.width, r.height)
				write_pdf_color(cb, look.color)
				lines: [dynamic]string
				wrap_text(fonts, string(t.field.text), size, r.width, &lines,t.field)
				block: f32
				for line in lines { block += line_points(t.field, line, size) * 1.2 }
				top := pdf_page_height(d)-r.y-pdf_valign_offset(d, slide, id, r.height, block)
				for line in lines {
					height:=line_points(t.field,line,size)
					y:=top-height*primary_ascent_ratio
					if y<pdf_page_height(d)-r.y-r.height { break }
					emit_field_line(cb, fonts, active_fonts, t.field, line, r.x, y, size, r.width, look.color, base = deck.look_bits(look))
					top -= height*1.2
				}
				delete(lines)
				strings.write_string(cb, "Q\n")
				pdf_transform_end(cb, turned)
			} else {
				for sh, j in shapes {
					if sh.id == id {
						emit_pdf_shapes(d, slide, cb, shapes[j: j+1], pdf_images, alpha_states)
						emit_pdf_shape_text(d, slide, cb, fonts, active_fonts, primary_ascent_ratio, &shapes[j])
						break
					}
				}
			}
		}
	}
}

@(private = "file")
export_pdf_bytes_internal :: proc(d: ^deck.Deck, opts: Options, include_notes: bool, allocator := context.allocator) -> (data: []u8, err: Error) {
	if d == nil || deck.slide_count(d) == 0 {
		return nil, .Empty_Deck
	}
	order, count := export_slide_order(d, opts.include_hidden)
	if count == 0 {
		return nil, .Empty_Deck
	}
	fonts, font_err := resolve_fonts(opts, allocator, &d.fonts)
	if font_err != .None {
		return nil, font_err
	}
	defer {
		for lf in fonts {
			delete(lf.bytes, allocator)
			delete(lf.path, allocator)
		}
		delete(fonts)
	}

	// 1. Collect all runes used across every slide's title, body (and notes when requested), bucketed by font.
	per_font_runes := make([dynamic][dynamic]rune, len(fonts), len(fonts) + 4, allocator)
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

	collect_text :: proc(fonts: []Loaded_Font, per_font: [][dynamic]rune, unmapped: ^[dynamic]rune, text: string, field: ^deck.Field = nil) {
		for ch, offset in text {
			if ch == '\n' || ch == '\r' {
				continue
			}
			fi, gid := font_for_rune(fonts, ch, pdf_character_at(field,text,offset).family)
			if gid != 0 {
				append(&per_font[fi], ch)
			} else {
				append(unmapped, ch)
			}
		}
	}

	collect_body :: proc(fonts: []Loaded_Font, per_font: [][dynamic]rune, unmapped: ^[dynamic]rune, field: ^deck.Field) {
		text := string(field.text)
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
				collect_text(fonts, per_font, unmapped, line[at:],field)
			} else {
				collect_text(fonts, per_font, unmapped, line,field)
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

	today := today_or_local(opts.today)
	for slide_id in order[:count] {
		slide := deck.slide_by_id(d, slide_id)
		if deck.slide_has_header_footer(d, slide) {
			items: deck.Header_Footer_Items
			deck.header_footer_items(d, slide, today, &items)
			for item in items.items[:items.count] {
				for ch in item.text {
					fi, gid := font_for_rune(fonts[:], ch, item.family_index)
					if gid != 0 { append(&per_font_runes[fi], ch) } else { append(&unmapped_runes, ch) }
				}
			}
		}
		collect_text(fonts[:], per_font_runes[:], &unmapped_runes, string(deck.title_field(slide).text), deck.title_field(slide))
		collect_body(fonts[:], per_font_runes[:], &unmapped_runes, deck.body_field(slide))
		it := 0
		for t in deck.next_free_text(d, slide, &it) {
			collect_text(fonts[:], per_font_runes[:], &unmapped_runes, string(t.field.text), t.field)
		}
		for &sh in slide.shapes {
			if sh.has_text && deck.shape_takes_text(sh.kind) {
				collect_text(fonts[:], per_font_runes[:], &unmapped_runes, string(sh.text.text), deck.shape_text_field(&sh))
			}
		}
		if include_notes {
			collect_text(fonts[:], per_font_runes[:], &unmapped_runes, string(slide.notes.text), &slide.notes)
		}
	}

	// Ask fontconfig for TrueType fallbacks covering any symbols absent from
	// the deck font and default fallback list.
	if len(unmapped_runes) > 0 && len(opts.fallback_font_paths) == 0 {
		remaining := make([dynamic]rune, 0, len(unmapped_runes), allocator)
		// Each lookup starts fc-match; a font it finds then covers the rest of
		// its script through font_for_rune, so few lookups are normally needed.
		lookups := 0
		for ch in unmapped_runes {
			fi, gid := font_for_rune(fonts[:], ch)
			if gid != 0 {
				append(&per_font_runes[fi], ch)
				continue
			}
			if lookups >= MAX_FONTCONFIG_LOOKUPS {
				append(&remaining, ch)
				continue
			}
			lookups += 1
			path := fallback_truetype_for_rune(ch, allocator)
			resolved := false
			if path != "" {
				defer delete(path, allocator)
				already := false
				for existing in fonts {
					if existing.path == path {
						already = true
						break
					}
				}
				if !already {
					if lf, ok := load_ttf_file(path, allocator); ok {
						if ttf_lookup_glyph(&lf.ttf, ch) != 0 {
							slot := len(fonts)
							append(&fonts, lf)
							rlist := make([dynamic]rune, 0, 16, allocator)
							append(&rlist, ch)
							append(&per_font_runes, rlist)
							_ = slot
							resolved = true
						} else {
							delete(lf.bytes, allocator)
							delete(lf.path, allocator)
						}
					}
				}
			}
			if !resolved {
				append(&remaining, ch)
			}
		}
		delete(unmapped_runes)
		unmapped_runes = remaining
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

	// Build shared font, image XObject, and alpha ExtGState resources.
	pdf_images := make([dynamic]PDF_Image, 0, 8, allocator)
	defer {
		for im in pdf_images {
			delete(im.pdf_name, allocator)
		}
		delete(pdf_images)
	}
	alpha_states := make([dynamic]PDF_Alpha_State, 0, 8, allocator)
	defer {
		for st in alpha_states {
			delete(st.pdf_name, allocator)
		}
		delete(alpha_states)
	}
	backdrop := make([dynamic]deck.Shape, 0, 8, allocator)
	defer delete(backdrop)
	for slide_id in order[:count] {
		slide := deck.slide_by_id(d, slide_id)
		if slide == nil {
			continue
		}
		clear(&backdrop)
		deck.backdrop_shapes(d, slide, &backdrop)
		for i in 0 ..< len(backdrop) + len(slide.shapes) {
			sh := i < len(backdrop) ? backdrop[i] : slide.shapes[i - len(backdrop)]
			if sh.kind == .Picture {
				if _, seen := find_pdf_image(pdf_images[:], sh.image); !seen {
					pic := deck.picture_by_hash(d, sh.image)
					if pic != nil && !deck.verify_picture(pic) { return nil, .Invalid_Picture }
					if xobj_id, ok := emit_pdf_image_xobject(&pdf, pic, allocator); ok {
						name := fmt.aprintf("/Im%d", len(pdf_images) + 1, allocator = allocator)
						append(&pdf_images, PDF_Image{hash = sh.image, pdf_name = name, xobj_id = xobj_id})
					}
				}
			} else if sh.kind == .Line {
				outline := deck.resolve_color(d, slide, sh.outline)
				if outline.a > 0 && outline.a < 255 && sh.outline_width > 0 {
					if _, seen := find_pdf_alpha(alpha_states[:], 255, outline.a); !seen {
						obj_id := pdf_reserve_obj(&pdf)
						name := fmt.aprintf("/GS%d", len(alpha_states) + 1, allocator = allocator)
						gs_str := fmt.aprintf("<< /Type /ExtGState /ca 1.0000 /CA %.4f >>\n", f32(outline.a) / 255.0, allocator = allocator)
						defer delete(gs_str, allocator)
						pdf_begin_obj(&pdf, obj_id)
						pdf_write_str(&pdf, gs_str)
						pdf_end_obj(&pdf)
						append(&alpha_states, PDF_Alpha_State{fill_a = 255, stroke_a = outline.a, pdf_name = name, obj_id = obj_id})
					}
				}
			} else {
				fill := deck.resolve_color(d, slide, sh.fill)
				outline := deck.resolve_color(d, slide, sh.outline)
				fa := fill.a > 0 ? fill.a : u8(255)
				sa := (outline.a > 0 && sh.outline_width > 0) ? outline.a : u8(255)
				if fa < 255 || sa < 255 {
					if _, seen := find_pdf_alpha(alpha_states[:], fa, sa); !seen {
						obj_id := pdf_reserve_obj(&pdf)
						name := fmt.aprintf("/GS%d", len(alpha_states) + 1, allocator = allocator)
						gs_str := fmt.aprintf("<< /Type /ExtGState /ca %.4f /CA %.4f >>\n", f32(fa) / 255.0, f32(sa) / 255.0, allocator = allocator)
						defer delete(gs_str, allocator)
						pdf_begin_obj(&pdf, obj_id)
						pdf_write_str(&pdf, gs_str)
						pdf_end_obj(&pdf)
						append(&alpha_states, PDF_Alpha_State{fill_a = fa, stroke_a = sa, pdf_name = name, obj_id = obj_id})
					}
				}
			}
		}
	}

	res_b := strings.builder_make(0, 256, allocator)
	defer strings.builder_destroy(&res_b)
	strings.write_string(&res_b, "<< /Font << ")
	for af in active_fonts {
		fmt.sbprintf(&res_b, "%s %d 0 R ", af.pdf_name, af.font_obj)
	}
	strings.write_string(&res_b, ">>")
	if len(pdf_images) > 0 {
		strings.write_string(&res_b, " /XObject << ")
		for im in pdf_images {
			fmt.sbprintf(&res_b, "%s %d 0 R ", im.pdf_name, im.xobj_id)
		}
		strings.write_string(&res_b, ">>")
	}
	if len(alpha_states) > 0 {
		strings.write_string(&res_b, " /ExtGState << ")
		for st in alpha_states {
			fmt.sbprintf(&res_b, "%s %d 0 R ", st.pdf_name, st.obj_id)
		}
		strings.write_string(&res_b, ">>")
	}
	strings.write_string(&res_b, " >>")
	page_res := strings.to_string(res_b)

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

	page_w := include_notes ? NOTES_PAGE_WIDTH : pdf_page_width(d)
	page_h := include_notes ? NOTES_PAGE_HEIGHT : pdf_page_height(d)

	links := PDF_Links{rects = make([dynamic]PDF_Link_Rect, 0, 8, allocator)}
	defer delete(links.rects)
	for slide_id in order[:count] {
		title, _ := deck.find_title(d, slide_id, deck.ROLE_TITLE)
		body, _ := deck.find_body(d, slide_id)
		slide := deck.slide_by_id(d, slide_id)
		shapes := slide != nil ? slide.shapes[:] : nil

		cb := strings.builder_make(0, 1024, allocator)
		defer strings.builder_destroy(&cb)

		pdf_links_begin(&links, deck.link_color(d, slide), !include_notes)
		if !include_notes {
			emit_slide_stream(d, deck.palette(d.theme), &cb, fonts[:], active_fonts[:], primary_ascent_ratio, title, body, slide, shapes, pdf_images[:], alpha_states[:], &title_lines, &body_lines, today)
		} else {
			// Portrait notes page: white sheet, scaled 16:9 slide preview in
			// the upper half with a light frame, speaker notes below.
			fmt.sbprintf(&cb, "1 1 1 rg 0 0 %.2f %.2f re f\n", NOTES_PAGE_WIDTH, NOTES_PAGE_HEIGHT)
			preview_w := NOTES_PAGE_WIDTH - 2 * NOTES_MARGIN_X
			preview_scale := preview_w / pdf_page_width(d)
			preview_h := pdf_page_height(d) * preview_scale
			preview_x := NOTES_MARGIN_X
			preview_y := NOTES_PAGE_HEIGHT - NOTES_MARGIN_TOP - preview_h

			fmt.sbprintf(&cb, "q %.6f 0 0 %.6f %.2f %.2f cm\n", preview_scale, preview_scale, preview_x, preview_y)
			emit_slide_stream(d, deck.palette(d.theme), &cb, fonts[:], active_fonts[:], primary_ascent_ratio, title, body, slide, shapes, pdf_images[:], alpha_states[:], &title_lines, &body_lines, today)
			strings.write_string(&cb, "Q\n")
			fmt.sbprintf(&cb, "0.76 0.80 0.86 RG 0.75 w %.2f %.2f %.2f %.2f re S\n", preview_x, preview_y, preview_w, preview_h)

			notes, nerr := deck.find_notes(d, slide_id)
			if nerr == .None && len(notes.text) > 0 {
				clear(&notes_lines)
				wrap_text(fonts[:], notes.text, NOTES_FONT_PT, preview_w, &notes_lines,&slide.notes)
				ny := preview_y - NOTES_SLIDE_GAP - NOTES_FONT_PT * primary_ascent_ratio
				strings.write_string(&cb, "0.14 0.16 0.21 rg\n")
				for line in notes_lines {
					if ny < NOTES_MARGIN_BOTTOM {
						break
					}
					if len(line) > 0 {
						emit_field_line(&cb,fonts[:],active_fonts[:],&slide.notes,line,NOTES_MARGIN_X,ny,NOTES_FONT_PT,preview_w,{36,41,54,255})
					}
					ny -= NOTES_LINE_PT
				}
			}
		}

		pdf_links_end()
		contents_id := pdf_reserve_obj(&pdf)
		page_id := pdf_reserve_obj(&pdf)
		append(&page_ids, page_id)

		pdf_write_stream_obj(&pdf, contents_id, transmute([]u8)strings.to_string(cb))
		annots := pdf_write_link_annots(&pdf, &links, allocator)
		defer delete(annots, allocator)

		page_str := fmt.aprintf(
			"<< /Type /Page /Parent %d 0 R /MediaBox [0 0 %.2f %.2f] /Resources %s /Contents %d 0 R%s >>\n",
			pages_id,
			page_w,
			page_h,
			page_res,
			contents_id,
			annots,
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

// --- Stack text measure (#86) ---

@(private = "file")
stack_fonts: [dynamic]Loaded_Font

// install_stack_measure loads the PDF layout's fonts once and has the deck
// measure hugging text in stacks with them (deck.stack_text_measure), so
// a stack sizes its text as the PDF and PNG exports lay it out. It reports
// false, leaving the deck's estimate in place, when no font is found.
install_stack_measure :: proc(opts: Options = {}) -> bool {
	if deck.stack_text_measure == stack_measure { return true }
	fonts, err := resolve_fonts(opts, context.allocator)
	if err != .None || len(fonts) == 0 {
		delete(fonts)
		return false
	}
	stack_fonts = fonts
	deck.stack_text_measure = stack_measure
	return true
}

// uninstall_stack_measure puts the deck's estimate back and frees the
// fonts install_stack_measure loaded.
uninstall_stack_measure :: proc() {
	if deck.stack_text_measure == stack_measure { deck.stack_text_measure = nil }
	for lf in stack_fonts {
		delete(lf.bytes)
		delete(lf.path)
	}
	delete(stack_fonts)
	stack_fonts = nil
}

// stack_measure is deck.Stack_Text_Measure on the PDF layout: wrap_text's
// lines, each as tall as its largest run, and the widest paragraph.
stack_measure :: proc(field: ^deck.Field, points: f32, wrap_pt: f32) -> (lines_pt: f32, longest_pt: f32) {
	text := string(field.text)
	lines := make([dynamic]string, 0, 8, context.temp_allocator)
	wrap_text(stack_fonts[:], text, points, wrap_pt, &lines, field)
	for line in lines { lines_pt += line_points(field, line, points) }
	if len(lines) == 0 { lines_pt = points }
	start := 0
	for i := 0; i <= len(text); i += 1 {
		if i < len(text) && text[i] != '\n' { continue }
		width: f32
		for r, at in text[start:i] {
			style := pdf_character_at(field, text, start + at)
			width += measure_rune_pt(stack_fonts[:], r, style.size == 0 ? points : f32(style.size) / 100, style.family)
		}
		longest_pt = max(longest_pt, width)
		start = i + 1
	}
	return
}

// pdf_write_link_annots writes one /Link annotation object per recorded
// area and returns the page's /Annots entry ("" when there are none),
// allocated with allocator.
@(private = "file")
pdf_write_link_annots :: proc(pdf: ^PDF_Builder, links: ^PDF_Links, allocator := context.allocator) -> string {
	if len(links.rects) == 0 { return "" }
	refs := strings.builder_make(0, 64, allocator)
	strings.write_string(&refs, " /Annots [")
	b := strings.builder_make(0, 256, context.temp_allocator)
	for r in links.rects {
		id := pdf_reserve_obj(pdf)
		strings.builder_reset(&b)
		fmt.sbprintf(&b, "<< /Type /Annot /Subtype /Link /Rect [%.2f %.2f %.2f %.2f] /Border [0 0 0] /A << /Type /Action /S /URI /URI ", r.x, r.y, r.x + r.w, r.y + r.h)
		pdf_write_uri(&b, r.url)
		strings.write_string(&b, " >> >>\n")
		pdf_begin_obj(pdf, id)
		pdf_write_str(pdf, strings.to_string(b))
		pdf_end_obj(pdf)
		fmt.sbprintf(&refs, " %d 0 R", id)
	}
	strings.write_string(&refs, " ]")
	return strings.to_string(refs)
}
