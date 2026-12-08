package deck

import "core:mem"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import "dagda:dagda"

Find_Options :: struct {
	match_case: bool,
	whole_word: bool,
}

Find_Match :: struct {
	slide:    Slide_Id,
	field:    dagda.Object_Id,
	start:    int,
	end:      int,
	is_notes: bool,
}

@(private = "file")
Grapheme_Span :: struct {
	start, end: int,
}

@(private = "file")
segment_graphemes :: proc(s: string, out: ^[dynamic]Grapheme_Span) {
	clear(out)
	it := utf8.decode_grapheme_iterator_make(s)
	for {
		cluster, g, ok := utf8.decode_grapheme_iterate(&it)
		if !ok { break }
		append(out, Grapheme_Span{g.byte_index, g.byte_index + len(cluster)})
	}
}

@(private = "file")
is_word_cluster :: proc(cluster: string) -> bool {
	if len(cluster) == 0 { return false }
	r, _ := utf8.decode_rune_in_string(cluster)
	return unicode.is_letter(r) || unicode.is_number(r) || r == '_'
}

@(private = "file")
clusters_equal :: proc(a, b: string, match_case: bool) -> bool {
	if match_case {
		return a == b
	}
	if a == b {
		return true
	}
	// Fast path when both clusters are pure ASCII of the same length.
	if len(a) == len(b) {
		ascii := true
		for i in 0 ..< len(a) {
			if a[i] >= 0x80 || b[i] >= 0x80 {
				ascii = false
				break
			}
		}
		if ascii {
			for i in 0 ..< len(a) {
				ca := (a[i] >= 'A' && a[i] <= 'Z') ? a[i] + 32 : a[i]
				cb := (b[i] >= 'A' && b[i] <= 'Z') ? b[i] + 32 : b[i]
				if ca != cb { return false }
			}
			return true
		}
	}
	ia, ib := 0, 0
	for ia < len(a) && ib < len(b) {
		ra, wa := utf8.decode_rune_in_string(a[ia:])
		rb, wb := utf8.decode_rune_in_string(b[ib:])
		if wa <= 0 || wb <= 0 { return false }
		if unicode.to_lower(ra) != unicode.to_lower(rb) { return false }
		ia += wa
		ib += wb
	}
	return ia == len(a) && ib == len(b)
}

// find_in_text appends all non-overlapping grapheme-aligned matches of query
// in text to out and returns the number of matches found.
find_in_text :: proc(
	text, query: string,
	opts: Find_Options,
	slide: Slide_Id,
	field_id: dagda.Object_Id,
	is_notes: bool,
	out: ^[dynamic]Find_Match,
) -> int {
	if len(text) == 0 || len(query) == 0 || !utf8.valid_string(text) || !utf8.valid_string(query) {
		return 0
	}
	q_clusters := make([dynamic]Grapheme_Span, 0, len(query), context.temp_allocator)
	segment_graphemes(query, &q_clusters)
	t_clusters := make([dynamic]Grapheme_Span, 0, len(text), context.temp_allocator)
	return find_in_field_segmented(text, query, q_clusters[:], opts, slide, field_id, is_notes, out, &t_clusters)
}

@(private = "file")
find_in_field_segmented :: proc(
	text, query: string,
	q_clusters: []Grapheme_Span,
	opts: Find_Options,
	slide: Slide_Id,
	field_id: dagda.Object_Id,
	is_notes: bool,
	out: ^[dynamic]Find_Match,
	t_clusters: ^[dynamic]Grapheme_Span,
) -> int {
	q_count := len(q_clusters)
	if len(text) == 0 || q_count == 0 {
		return 0
	}
	segment_graphemes(text, t_clusters)
	t_count := len(t_clusters)
	if t_count < q_count {
		return 0
	}
	q_first_word := opts.whole_word && is_word_cluster(query[q_clusters[0].start:q_clusters[0].end])
	q_last_word := opts.whole_word && is_word_cluster(query[q_clusters[q_count - 1].start:q_clusters[q_count - 1].end])

	found := 0
	for i := 0; i + q_count <= t_count; {
		if opts.whole_word {
			if q_first_word && i > 0 {
				prev := text[t_clusters[i - 1].start:t_clusters[i - 1].end]
				if is_word_cluster(prev) {
					i += 1
					continue
				}
			}
			if q_last_word && i + q_count < t_count {
				next := text[t_clusters[i + q_count].start:t_clusters[i + q_count].end]
				if is_word_cluster(next) {
					i += 1
					continue
				}
			}
		}
		matched := true
		for j in 0 ..< q_count {
			tc := text[t_clusters[i + j].start:t_clusters[i + j].end]
			qc := query[q_clusters[j].start:q_clusters[j].end]
			if !clusters_equal(tc, qc, opts.match_case) {
				matched = false
				break
			}
		}
		if matched {
			append(out, Find_Match{
				slide    = slide,
				field    = field_id,
				start    = t_clusters[i].start,
				end      = t_clusters[i + q_count - 1].end,
				is_notes = is_notes,
			})
			found += 1
			i += q_count
		} else {
			i += 1
		}
	}
	return found
}

// find_matches searches every slide in presentation order: visible text layers
// (title, body, text boxes, text in shapes) in layer order, followed by speaker notes.
find_matches :: proc(d: ^Deck, query: string, opts: Find_Options, out: ^[dynamic]Find_Match) -> int {
	clear(out)
	if d == nil || len(query) == 0 || !utf8.valid_string(query) {
		return 0
	}
	q_clusters := make([dynamic]Grapheme_Span, 0, len(query), context.temp_allocator)
	segment_graphemes(query, &q_clusters)
	if len(q_clusters) == 0 {
		return 0
	}
	t_clusters := make([dynamic]Grapheme_Span, 0, 64, context.temp_allocator)

	total := 0
	for slide_id in d.order[:d.count] {
		s := slide_by_id(d, slide_id)
		if s == nil { continue }
		n_layers := layer_count(s)
		for li in 0 ..< n_layers {
			id := layer_id(s, li)
			if !layer_visible(s, id) { continue }
			f: ^Field
			if id == s.title.info.id {
				f = &s.title
			} else if id == s.body.info.id {
				f = &s.body
			} else if b := text_box(s, id); b != nil && b.live {
				f = &b.field
			} else {
				for &sh in s.shapes {
					if sh.id == id {
						if sh.has_text && len(sh.text.text) > 0 { f = shape_text_field(&sh) }
						break
					}
				}
			}
			if f == nil || len(f.text) == 0 { continue }
			total += find_in_field_segmented(string(f.text), query, q_clusters[:], opts, slide_id, f.info.id, false, out, &t_clusters)
		}
		if len(s.notes.text) > 0 {
			total += find_in_field_segmented(string(s.notes.text), query, q_clusters[:], opts, slide_id, s.notes.info.id, true, out, &t_clusters)
		}
	}
	return total
}

// replace_match replaces one grapheme-aligned match in its field, preserving
// surrounding formatting (the replacement takes the style of the first
// replaced character) in one undo step.
replace_match :: proc(d: ^Deck, match: Find_Match, replacement: string, actor: Actor) -> Commit_Result {
	if d == nil || !utf8.valid_string(replacement) {
		return {err = .Invalid_Text}
	}
	_, f := text_field_by_id(d, match.field)
	if f == nil {
		return {err = .Unknown_Object}
	}
	old := string(f.text)
	if match.start < 0 || match.end <= match.start || match.end > len(old) ||
	   dagda.clamp_grapheme_boundary(old, match.start) != match.start ||
	   dagda.clamp_grapheme_boundary(old, match.end) != match.end {
		return {err = .Invalid_Position, revision = f.revision}
	}
	new_len := len(old) - (match.end - match.start) + len(replacement)
	buf, alloc_err := make([]u8, new_len, context.temp_allocator)
	if alloc_err != nil {
		return {err = .Alloc_Failed, revision = f.revision}
	}
	n := copy(buf, old[:match.start])
	n += copy(buf[n:], replacement)
	copy(buf[n:], old[match.end:])
	target := dagda.Action_Target{id = f.info.id, base_revision = f.revision}
	return commit(d, target, string(buf), actor, Text_Splice{start = match.start, end = match.end})
}

@(private = "file")
append_gap_runs :: proc(f: ^Field, out: ^Formatting, old_start, old_end, out_base: int) -> bool {
	for at := old_start; at < old_end; {
		style, seg_end := character_segment(f.format, at, old_end)
		if !add_character(out, out_base + (at - old_start), out_base + (seg_end - old_start), style) {
			return false
		}
		at = seg_end
	}
	return true
}

@(private = "file")
sanitize_runs_to_graphemes :: proc(text: string, f: ^Formatting, alloc: mem.Allocator) -> bool {
	if len(f.runs) == 0 { return true }
	aligned := true
	for r in f.runs {
		if dagda.clamp_grapheme_boundary(text, r.start) != r.start ||
		   dagda.clamp_grapheme_boundary(text, r.end) != r.end {
			aligned = false
			break
		}
	}
	if aligned { return true }
	rebuilt: Formatting
	rebuilt.runs.allocator = alloc
	it := utf8.decode_grapheme_iterator_make(text)
	for {
		cluster, g, ok := utf8.decode_grapheme_iterate(&it)
		if !ok { break }
		at := g.byte_index
		style := character_at(f^, at)
		if !add_character(&rebuilt, at, at + len(cluster), style) {
			delete(rebuilt.runs)
			return false
		}
	}
	delete(f.runs)
	f.runs = rebuilt.runs
	return true
}

@(private = "file")
build_field_replace_all :: proc(
	f: ^Field,
	matches: []Find_Match,
	replacement: string,
	alloc: mem.Allocator,
) -> (new_text: []u8, new_format: Formatting, changed: bool, err: Error) {
	old := string(f.text)
	new_len := len(old)
	for m in matches {
		new_len = new_len - (m.end - m.start) + len(replacement)
	}
	buf, alloc_err := make([]u8, new_len, alloc)
	if alloc_err != nil {
		return nil, {}, false, .Alloc_Failed
	}
	fmt_out: Formatting
	fmt_out.runs.allocator, fmt_out.aligns.allocator, fmt_out.paragraphs.allocator = alloc, alloc, alloc

	fail :: proc(buf: []u8, f: Formatting, alloc: mem.Allocator) -> ([]u8, Formatting, bool, Error) {
		delete(buf, alloc)
		free_format(f)
		return nil, {}, false, .Alloc_Failed
	}

	has_paras := len(f.format.paragraphs) > 0
	old_para, new_para := 0, 0
	if has_paras {
		if ps := paragraph_style_at(f.format, 0); ps.mask != 0 {
			if !add_paragraph_style(&fmt_out, 0, ps) {
				return fail(buf, fmt_out, alloc)
			}
		}
	}

	prev_end := 0
	out_pos := 0
	for m in matches {
		if m.start > prev_end {
			gap := old[prev_end:m.start]
			copy(buf[out_pos:], gap)
			if !append_gap_runs(f, &fmt_out, prev_end, m.start, out_pos) {
				return fail(buf, fmt_out, alloc)
			}
			if has_paras {
				for i in 0 ..< len(gap) {
					if gap[i] == '\n' {
						old_para += 1
						new_para += 1
						if ps := paragraph_style_at(f.format, old_para); ps.mask != 0 {
							if !add_paragraph_style(&fmt_out, new_para, ps) {
								return fail(buf, fmt_out, alloc)
							}
						}
					}
				}
			}
			out_pos += len(gap)
		}
		first_style := character_at(f.format, m.start)
		if len(replacement) > 0 {
			copy(buf[out_pos:], replacement)
			if !add_character(&fmt_out, out_pos, out_pos + len(replacement), first_style) {
				return fail(buf, fmt_out, alloc)
			}
			if has_paras {
				ps := paragraph_style_at(f.format, old_para)
				for i in 0 ..< len(replacement) {
					if replacement[i] == '\n' {
						new_para += 1
						if ps.mask != 0 {
							if !add_paragraph_style(&fmt_out, new_para, ps) {
								return fail(buf, fmt_out, alloc)
							}
						}
					}
				}
			}
			out_pos += len(replacement)
		}
		if has_paras {
			old_para += strings.count(old[m.start:m.end], "\n")
		}
		prev_end = m.end
	}
	if prev_end < len(old) {
		tail := old[prev_end:]
		copy(buf[out_pos:], tail)
		if !append_gap_runs(f, &fmt_out, prev_end, len(old), out_pos) {
			return fail(buf, fmt_out, alloc)
		}
		if has_paras {
			for i in 0 ..< len(tail) {
				if tail[i] == '\n' {
					old_para += 1
					new_para += 1
					if ps := paragraph_style_at(f.format, old_para); ps.mask != 0 {
						if !add_paragraph_style(&fmt_out, new_para, ps) {
							return fail(buf, fmt_out, alloc)
						}
					}
				}
			}
		}
	}

	next_str := string(buf)
	if !sanitize_runs_to_graphemes(next_str, &fmt_out, alloc) {
		return fail(buf, fmt_out, alloc)
	}
	if next_str == old && format_equal(f.format, fmt_out) {
		delete(buf, alloc)
		free_format(fmt_out)
		return nil, {}, false, .None
	}
	return buf, fmt_out, true, .None
}

// replace_all replaces every match of query across the whole deck in one
// atomic undo step, preserving surrounding formatting (each replacement takes
// the style of the first replaced character). When apply is false, validates
// and counts matches without mutating the deck.
replace_all :: proc(
	d: ^Deck,
	query, replacement: string,
	opts: Find_Options,
	actor: Actor,
	apply := true,
) -> (replaced: int, res: Commit_Result) {
	if d == nil {
		return 0, {err = .Unknown_Slide}
	}
	if len(query) == 0 || !utf8.valid_string(query) || !utf8.valid_string(replacement) {
		return 0, {err = .Invalid_Text, revision = d.revision}
	}
	matches := make([dynamic]Find_Match, 0, 16, context.temp_allocator)
	find_matches(d, query, opts, &matches)
	if len(matches) == 0 {
		return 0, {revision = d.revision}
	}
	if !apply {
		return len(matches), {revision = d.revision}
	}

	g := Object_Group{slide = 0}
	g.items.allocator = d.allocator

	i := 0
	for i < len(matches) {
		field_id := matches[i].field
		j := i + 1
		for j < len(matches) && matches[j].field == field_id {
			j += 1
		}
		_, f := text_field_by_id(d, field_id)
		if f != nil {
			new_text, new_format, changed, err := build_field_replace_all(f, matches[i:j], replacement, d.allocator)
			if err != .None {
				free_group(d, g)
				return 0, {err = err, revision = d.revision}
			}
			if changed {
				item := Object_Edit{
					id     = field_id,
					kind   = .Paint,
					hash   = field_hash(f),
					text   = new_text,
					format = new_format,
				}
				if _, e := append(&g.items, item); e != nil {
					delete(new_text, d.allocator)
					free_format(new_format)
					free_group(d, g)
					return 0, {err = .Alloc_Failed, revision = d.revision}
				}
				replaced += j - i
			}
		}
		i = j
	}
	if len(g.items) == 0 {
		free_group(d, g)
		return 0, {revision = d.revision}
	}
	res = commit_group(d, g, actor)
	if !res.changed {
		return 0, res
	}
	return replaced, res
}
