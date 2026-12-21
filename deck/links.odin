package deck

import "core:hash"
import "core:mem"
import "core:strings"
import "core:unicode/utf8"
import "dagda:dagda"

// Hyperlinks on text (#24). A link is a character property: each run's
// Character.link is the URL its characters open, or "" for none. Because
// it travels with the run, a link stays on the same characters through
// typing, deletion, paste, find and replace, list renumbering and undo,
// exactly as bold or a colour does.
//
// The URL strings belong to the deck's Link_Pool: interned once, never
// changed or freed until the deck is destroyed, so any copy of a run (in
// the history, the redo list or a caller's snapshot) stays valid.
//
// A deck stores any URL with a scheme, so a .pptx link survives a round
// trip, but only link_opens schemes (http, https, mailto) are ever handed
// to the system or written as PDF link annotations.

// The longest URL a link can hold, in bytes.
MAX_LINK_URL_BYTES :: 2048
// How many different URLs one deck's pool holds. Links to further URLs
// are refused (set_link) or dropped (import).
MAX_LINK_URLS :: 4096

// The schemes a link may open.
LINK_OPEN_SCHEMES :: []string{"https", "http", "mailto"}

Link_Pool :: struct {
	urls: [dynamic]string,
}

// Link_Span is one link in a field: the maximal range [start, end) whose
// characters all open url.
Link_Span :: struct {
	start, end: int,
	url:        string,
}

// Non-critical Ext_Block sub-tag on a Slide_Placeholder, a Shape with text
// or a Text_Box: the links in its text. Payload: text_crc: u32 (CRC-32 of
// the record's text), then one or more entries, sorted and disjoint, each
// start: u32, end: u32, url_len: u16, url[url_len].
EXT_SUBTAG_TEXT_LINKS :: u8(0x09)

// link_scheme returns the scheme of url (the part before its first ':')
// when it is an RFC 3986 scheme: a letter, then letters, digits, '+', '-'
// or '.'.
link_scheme :: proc(url: string) -> (string, bool) {
	colon := strings.index_byte(url, ':')
	if colon <= 0 { return "", false }
	for i in 0 ..< colon {
		c := url[i]
		alpha := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
		if i == 0 && !alpha { return "", false }
		if !alpha && !(c >= '0' && c <= '9') && c != '+' && c != '-' && c != '.' { return "", false }
	}
	return url[:colon], true
}

// valid_link_url says whether url can be stored as a link: 1 to
// MAX_LINK_URL_BYTES bytes of UTF-8 with no spaces or control characters,
// a scheme and something after it.
valid_link_url :: proc(url: string) -> bool {
	if len(url) == 0 || len(url) > MAX_LINK_URL_BYTES || !utf8.valid_string(url) { return false }
	for c in url {
		if c <= 0x20 || c == 0x7F || c == 0xFFFE || c == 0xFFFF || (c >= 0x80 && c < 0xA0) { return false }
	}
	scheme, ok := link_scheme(url)
	return ok && len(url) > len(scheme) + 1
}

// link_opens says whether url is a link that may be opened: a valid URL
// whose scheme is http, https or mailto, compared without regard to case.
// Everything else (file:, javascript:, a program's own scheme) is kept in
// the deck but never opened and never exported as a PDF link.
link_opens :: proc(url: string) -> bool {
	if !valid_link_url(url) { return false }
	scheme, _ := link_scheme(url)
	for s in LINK_OPEN_SCHEMES {
		if strings.equal_fold(s, scheme) { return true }
	}
	return false
}

// normalize_link_input turns what a person typed into a URL: surrounding
// spaces go, an address like name@example.com becomes a mailto: link and
// one with no scheme, like example.com/page, gets https://. It returns ""
// when nothing is left. The result is allocated with allocator unless it
// is a slice of text.
normalize_link_input :: proc(text: string, allocator := context.temp_allocator) -> string {
	t := strings.trim_space(text)
	if t == "" { return "" }
	if scheme, ok := link_scheme(t); ok {
		// A scheme is kept as typed, unless what looks like one is a host:
		// "example.com:8080" has a dot in it, "localhost:8080" a port after it.
		rest := t[len(scheme) + 1:]
		if strings.has_prefix(rest, "//") || (strings.index_byte(scheme, '.') < 0 && !all_digits(rest)) {
			return t
		}
	}
	at := strings.index_byte(t, '@')
	if at > 0 && strings.index_byte(t, '/') < 0 && strings.index_byte(t[at + 1:], '.') > 0 {
		return strings.concatenate({"mailto:", t}, allocator)
	}
	return strings.concatenate({"https://", t}, allocator)
}

@(private = "file")
all_digits :: proc(s: string) -> bool {
	n := 0
	for c in s {
		if c == '/' || c == '?' || c == '#' { break }
		if c < '0' || c > '9' { return false }
		n += 1
	}
	return n > 0
}

// intern_link returns the pool's copy of url, adding it when new. It fails
// when url is not valid_link_url, the pool is full or memory runs out.
intern_link :: proc(pool: ^Link_Pool, url: string, allocator: mem.Allocator) -> (string, bool) {
	if url == "" { return "", true }
	if !valid_link_url(url) { return "", false }
	for u in pool.urls {
		if u == url { return u, true }
	}
	if len(pool.urls) >= MAX_LINK_URLS { return "", false }
	if pool.urls.allocator.procedure == nil { pool.urls.allocator = allocator }
	copy, err := strings.clone(url, pool.urls.allocator)
	if err != nil { return "", false }
	if _, e := append(&pool.urls, copy); e != nil {
		delete(copy, pool.urls.allocator)
		return "", false
	}
	return copy, true
}

free_link_pool :: proc(pool: ^Link_Pool) {
	for u in pool.urls { delete(u, pool.urls.allocator) }
	delete(pool.urls)
	pool^ = {}
}

// deck_link_allocator is where a deck's pool keeps its URLs.
@(private = "file")
deck_link_allocator :: proc(d: ^Deck) -> mem.Allocator {
	if d.links.urls.allocator.procedure != nil { return d.links.urls.allocator }
	if d.allocator.procedure != nil { return d.allocator }
	return context.allocator
}

// intern_deck_link is intern_link on d's own pool.
intern_deck_link :: proc(d: ^Deck, url: string) -> (string, bool) {
	return intern_link(&d.links, url, deck_link_allocator(d))
}

// remap_format_links moves f's links into d's pool, for runs that came
// from another deck (a pasted slide or object). A link the pool cannot
// take is dropped and its text kept.
remap_format_links :: proc(d: ^Deck, f: ^Formatting) {
	for &run in f.runs {
		if run.style.link == "" { continue }
		url, ok := intern_deck_link(d, run.style.link)
		run.style.link = ok ? url : ""
	}
	merge_equal_runs(f)
}

// merge_equal_runs joins neighbouring runs that touch and have the same
// style, and drops runs left with no style, so f stays canonical.
merge_equal_runs :: proc(f: ^Formatting) {
	n := 0
	for run in f.runs {
		if run.style == {} || run.start >= run.end { continue }
		if n > 0 && f.runs[n - 1].end == run.start && f.runs[n - 1].style == run.style {
			f.runs[n - 1].end = run.end
			continue
		}
		f.runs[n] = run
		n += 1
	}
	resize(&f.runs, n)
}

// text_links lists f's links in order. Neighbouring runs with the same
// URL make one span even when their other styles differ.
text_links :: proc(f: Formatting, out: ^[dynamic]Link_Span) {
	for run in f.runs {
		if run.style.link == "" { continue }
		if n := len(out); n > 0 && out[n - 1].end == run.start && out[n - 1].url == run.style.link {
			out[n - 1].end = run.end
			continue
		}
		append(out, Link_Span{run.start, run.end, run.style.link})
	}
}

// link_at returns the link around byte offset at: the one covering the
// character at at, else the one ending there (a caret just after a link).
link_at :: proc(f: Formatting, at: int) -> (span: Link_Span, ok: bool) {
	pick := -1
	for run, i in f.runs {
		if run.style.link == "" { continue }
		if run.start <= at && at < run.end { pick = i; break }
		if run.end == at { pick = i }
	}
	if pick < 0 { return {}, false }
	url := f.runs[pick].style.link
	lo, hi := pick, pick
	for lo > 0 && f.runs[lo - 1].end == f.runs[lo].start && f.runs[lo - 1].style.link == url { lo -= 1 }
	for hi + 1 < len(f.runs) && f.runs[hi].end == f.runs[hi + 1].start && f.runs[hi + 1].style.link == url { hi += 1 }
	return {f.runs[lo].start, f.runs[hi].end, url}, true
}

// link_in_range returns the first link overlapping [lo, hi), or at a
// caret (lo == hi) the link around it.
link_in_range :: proc(f: Formatting, lo, hi: int) -> (span: Link_Span, ok: bool) {
	if lo == hi { return link_at(f, lo) }
	for run in f.runs {
		if run.start >= hi { break }
		if run.style.link != "" && run.end > lo { return link_at(f, max(lo, run.start)) }
	}
	return {}, false
}

// with_link copies f with [lo, hi) linked to url ("" unlinks it). The copy
// uses allocator.
with_link :: proc(f: Formatting, text: string, lo, hi: int, url: string, allocator: mem.Allocator) -> (out: Formatting, err: Error) {
	out.runs.allocator, out.aligns.allocator, out.paragraphs.allocator = allocator, allocator, allocator
	for at := 0; at < len(text); {
		style, end := character_segment(f, at, len(text))
		if at < lo { end = min(end, lo) } else if at < hi {
			end = min(end, hi)
			style.link = url
		}
		if !add_character(&out, at, end, style) { free_format(out); return {}, .Alloc_Failed }
		at = end
	}
	if _, e := append(&out.paragraphs, ..f.paragraphs[:]); e != nil { free_format(out); return {}, .Alloc_Failed }
	if !sync_aligns_from_paragraphs(&out) { free_format(out); return {}, .Alloc_Failed }
	return out, .None
}

// set_link links the text in [lo, hi) of a slide's title, body, extra
// placeholder, text box or shape to url, in one undo step. url "" removes
// every link in the range. At a caret (lo == hi) it acts on the link around
// the caret: a URL changes where that link goes and "" removes it. url
// must be valid_link_url; callers turn typed text into one with
// normalize_link_input. Speaker notes take no links.
set_link :: proc(d: ^Deck, target: dagda.Action_Target, lo, hi: int, url: string, actor: Actor, apply := true) -> Commit_Result {
	field, err := resolve(d, target)
	if err != .None { return {err = err, revision = field != nil ? field.revision : 0} }
	text := string(field.text)
	if field.info.role == ROLE_NOTES || lo < 0 || hi < lo || hi > len(text) ||
	   dagda.clamp_grapheme_boundary(text, lo) != lo || dagda.clamp_grapheme_boundary(text, hi) != hi {
		return {err = .Invalid_Position, revision = field.revision}
	}
	if url != "" && !valid_link_url(url) { return {err = .Invalid_Text, revision = field.revision} }
	a, b := lo, hi
	if a == b {
		span, ok := link_at(field.format, a)
		if !ok {
			if url == "" { return {revision = field.revision} }
			return {err = .Invalid_Position, revision = field.revision}
		}
		a, b = span.start, span.end
	}
	if !apply { return {revision = field.revision} }
	pooled := ""
	if url != "" {
		ok: bool
		pooled, ok = intern_deck_link(d, url)
		if !ok { return {err = .Invalid_Text, revision = field.revision} }
	}
	f, ferr := with_link(field.format, text, a, b, pooled, d.allocator)
	if ferr != .None { return {err = ferr, revision = field.revision} }
	if format_equal(f, field.format) { free_format(f); return {revision = field.revision} }
	if text_links_payload_size(f) > TEXT_LINKS_MAX_PAYLOAD {
		free_format(f)
		return {err = .Invalid_Text, revision = field.revision}
	}
	storage, e := clone_text(text, d.allocator)
	if e != .None { free_format(f); return {err = e} }
	return commit_field(d, field, storage, field.rect, false, actor, f)
}

// --- Codec (format v10 Ext_Block sub-tag 0x09) ---

// The most a sub-tag payload can hold.
TEXT_LINKS_MAX_PAYLOAD :: 65535

// text_links_payload_size is the TEXT_LINKS payload for f's links, 0 when
// it has none. A field whose links would not fit in one sub-tag keeps
// only the first ones that do (text_links_ext_size); set_link refuses to
// go past it.
text_links_payload_size :: proc(f: Formatting) -> int {
	n := 0
	for run, i in f.runs {
		if run.style.link == "" { continue }
		if i > 0 && f.runs[i - 1].end == run.start && f.runs[i - 1].style.link == run.style.link { continue }
		if n == 0 { n = 4 }
		n += 10 + len(run.style.link)
	}
	return n
}

// text_links_written counts the spans a save writes and their payload,
// stopping before the span that would overflow the sub-tag.
@(private = "file")
text_links_written :: proc(f: Formatting) -> (count, payload: int) {
	payload = 4
	for run, i in f.runs {
		if run.style.link == "" { continue }
		if i > 0 && f.runs[i - 1].end == run.start && f.runs[i - 1].style.link == run.style.link { continue }
		if payload + 10 + len(run.style.link) > TEXT_LINKS_MAX_PAYLOAD { break }
		payload += 10 + len(run.style.link)
		count += 1
	}
	if count == 0 { return 0, 0 }
	return
}

// text_links_ext_size is the bytes the TEXT_LINKS entry adds to a
// record's Ext_Block: 0 for text without links, so such decks save as
// before.
text_links_ext_size :: proc(f: ^Formatting) -> u64 {
	if f == nil { return 0 }
	_, payload := text_links_written(f^)
	if payload == 0 { return 0 }
	return 3 + u64(payload)
}

// write_text_links_ext writes the TEXT_LINKS entry at p.
write_text_links_ext :: proc(dst: []u8, p: int, text: []u8, f: ^Formatting) -> int {
	if f == nil { return p }
	count, payload := text_links_written(f^)
	if count == 0 { return p }
	at := p
	dst[at] = EXT_SUBTAG_TEXT_LINKS
	at = put_u16(dst, at + 1, u16(payload))
	at = put_u32(dst, at, hash.crc32(text))
	spans := make([dynamic]Link_Span, 0, count, context.temp_allocator)
	text_links(f^, &spans)
	for span in spans[:min(count, len(spans))] {
		at = put_u32(dst, at, u32(span.start))
		at = put_u32(dst, at, u32(span.end))
		at = put_u16(dst, at, u16(len(span.url)))
		at += copy(dst[at:], span.url)
	}
	return at
}

// read_text_links checks a TEXT_LINKS payload against the record's text
// and, when pool is not nil, puts its links on f's runs. A payload whose
// CRC does not match the text was left behind by a reader from before
// links that changed the text: its ranges no longer name the right
// characters, so the links are dropped and the text kept.
read_text_links :: proc(payload: []u8, text: string, f: ^Formatting, pool: ^Link_Pool, alloc: mem.Allocator) -> Codec_Error {
	r := V10_Reader{data = payload}
	crc := r_u32(&r) or_return
	if r_rem(&r) == 0 { return .Corrupt }
	matches := crc == hash.crc32(transmute([]u8)text)
	spans := make([dynamic]Link_Span, 0, 8, context.temp_allocator)
	previous_end := -1
	previous_url := ""
	it := utf8.decode_grapheme_iterator_make(text)
	boundary := 0
	for r_rem(&r) > 0 {
		start := int(r_u32(&r) or_return)
		end := int(r_u32(&r) or_return)
		n := r_u16(&r) or_return
		raw := r_bytes(&r, u64(n)) or_return
		url := string(raw)
		if !utf8.valid_string(url) { return .Invalid_Text }
		if !valid_link_url(url) || start >= end || start < previous_end || (start == previous_end && url == previous_url) {
			return .Corrupt
		}
		previous_end, previous_url = end, url
		if !matches { continue }
		if end > len(text) { return .Corrupt }
		for edge in ([2]int{start, end}) {
			for boundary < edge {
				cluster, _, ok := utf8.decode_grapheme_iterate(&it)
				if !ok { return .Corrupt }
				boundary += len(cluster)
			}
			if boundary != edge { return .Corrupt }
		}
		append(&spans, Link_Span{start, end, url})
	}
	if !matches || pool == nil || f == nil { return .None }
	out: Formatting
	out.runs.allocator, out.aligns.allocator, out.paragraphs.allocator = alloc, alloc, alloc
	k := 0
	for at := 0; at < len(text); {
		style, end := character_segment(f^, at, len(text))
		for k < len(spans) && spans[k].end <= at { k += 1 }
		style.link = ""
		if k < len(spans) {
			if at < spans[k].start {
				end = min(end, spans[k].start)
			} else {
				end = min(end, spans[k].end)
				url, ok := intern_link(pool, spans[k].url, alloc)
				if !ok { free_format(out); return .Alloc_Failed }
				style.link = url
			}
		}
		if !add_character(&out, at, end, style) { free_format(out); return .Alloc_Failed }
		at = end
	}
	out.paragraphs, f.paragraphs = f.paragraphs, out.paragraphs
	out.aligns, f.aligns = f.aligns, out.aligns
	out.runs, f.runs = f.runs, out.runs
	free_format(out)
	return .None
}

// wire_style is a run's style as the Formatting record stores it: links
// live in their own sub-tag.
wire_style :: proc(s: Character) -> Character {
	out := s
	out.link = ""
	return out
}

// wire_run_count is how many runs the Formatting record holds for f once
// links are taken out: runs that only carried a link go, and neighbours
// left with the same style join.
wire_run_count :: proc(f: Formatting) -> int {
	n := 0
	last_end := -1
	last: Character
	for run in f.runs {
		s := wire_style(run.style)
		if s == {} { continue }
		if n > 0 && last_end == run.start && last == s { last_end = run.end; continue }
		n += 1
		last, last_end = s, run.end
	}
	return n
}

// shape_links is the formatting whose links a shape's record saves: its
// text's, or nil for a shape without text.
shape_links :: proc(sh: ^Shape) -> ^Formatting {
	return sh.has_text ? &sh.text.format : nil
}

// link_color is the colour linked text takes when its run sets none: the
// theme's hyperlink colour for slide s (the first master's when s is nil).
// Links are also underlined, in the editor, Present, PNG and PDF alike.
link_color :: proc(d: ^Deck, s: ^Slide) -> dagda.Color {
	if s != nil {
		m, l := slide_master_layout(d, s)
		return resolve_scheme_color(m, l, .Hlink)
	}
	return resolve_scheme_color(len(d.masters) > 0 ? &d.masters[0] : nil, nil, .Hlink)
}

// keep_link is style on characters that had target's style: a link stays
// with its characters when other formatting is painted over them, and a
// painted style never brings a link of its own.
keep_link :: proc(style, target: Character) -> Character {
	out := style
	out.link = target.link
	return out
}
