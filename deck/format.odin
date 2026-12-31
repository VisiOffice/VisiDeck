package deck

import "core:mem"
import "core:strings"
import "core:unicode/utf8"
import "dagda:dagda"

// Only non-default ranges are stored. Runs are sorted, disjoint, and end
// on UTF-8 grapheme boundaries. Paragraph indices count LF separators.
// paragraphs is the single authoritative paragraph-style table; aligns is a
// derived cache kept in sync with paragraphs for zero-copy Dagda rendering.
Formatting :: struct {
	runs:       [dynamic]Run,
	aligns:     [dynamic]dagda.Text_Paragraph_Align,
	paragraphs: [dynamic]Paragraph_Entry,
}

// Size is in hundredths of a point. Zero values inherit the field, layout, master, or deck default.
Character :: struct {
	bits:         u8,
	bits_mask:    u8,
	family:       u8,
	size:         u16,
	ink:          u32,
	highlight:    u32,
	char_spacing: i16,
	// The URL these characters open (links.odin), "" for none. Pooled in
	// the deck's Link_Pool; the Formatting record does not store it.
	link:         string,
}
Run :: struct { start, end: int, style: Character }
INK_PRESENT :: u32(1<<24)
ink_color :: proc(ink: u32, fallback: dagda.Color) -> dagda.Color {
	if ink == 0 || ink>>24 != 1 { return fallback }
	return {u8(ink>>16), u8(ink>>8), u8(ink), 255}
}
ink_value :: proc(c: dagda.Color) -> u32 { return INK_PRESENT | u32(c.r)<<16 | u32(c.g)<<8 | u32(c.b) }

normalize_character :: proc(s: Character) -> Character {
	out := s
	out.bits_mask |= out.bits
	return out
}

valid_character :: proc(s: Character, families: u8, require_mask := true) -> bool {
	if s.bits & ~CHAR_BITS_ALL != 0 || s.bits_mask & ~CHAR_BITS_ALL != 0 { return false }
	if require_mask && (s.bits & ~s.bits_mask) != 0 { return false }
	if s.family > families && s.family != FONT_SCHEME_MAJOR && s.family != FONT_SCHEME_MINOR { return false }
	if s.size > 40000 { return false }
	if !valid_ink(s.ink) || !valid_ink(s.highlight) { return false }
	if s.char_spacing < MIN_CHAR_SPACING || s.char_spacing > MAX_CHAR_SPACING { return false }
	return true
}

BOLD :: u8(1)
ITALIC :: u8(2)
UNDERLINE :: u8(4)

run_style :: proc(bits: u8) -> (s: dagda.Text_Style) {
	if bits & BOLD != 0 { s.bold = true }
	if bits & ITALIC != 0 { s.italic = true }
	if bits & UNDERLINE != 0 { s.underline = true }
	if bits & STRIKETHROUGH != 0 { s.strikethrough = true }
	return
}

label_to_para_align :: proc(a: dagda.Label_H_Align) -> Paragraph_Align {
	switch a {
	case .Left:   return .Left
	case .Center: return .Center
	case .Right:  return .Right
	case .Justify: return .Justify
	}
	return .Left
}

para_to_label_align :: proc(a: Paragraph_Align) -> (dagda.Label_H_Align, bool) {
	#partial switch a {
	case .Center:  return .Center, true
	case .Right:   return .Right, true
	case .Justify: return .Justify, true
	}
	return .Left, false
}

sync_aligns_from_paragraphs :: proc(f: ^Formatting) -> bool {
	clear(&f.aligns)
	for entry in f.paragraphs {
		if entry.style.mask & PARA_ALIGN != 0 {
			if la, ok := para_to_label_align(entry.style.align); ok {
				if _, err := append(&f.aligns, dagda.Text_Paragraph_Align{entry.paragraph, la}); err != nil {
					return false
				}
			}
		}
	}
	return true
}

add_paragraph_style :: proc(f: ^Formatting, paragraph: int, style: Paragraph_Style) -> bool {
	if style.mask == 0 { return true }
	if _, err := append(&f.paragraphs, Paragraph_Entry{paragraph = paragraph, style = style}); err != nil {
		return false
	}
	if style.mask & PARA_ALIGN != 0 {
		if la, ok := para_to_label_align(style.align); ok {
			if _, err := append(&f.aligns, dagda.Text_Paragraph_Align{paragraph, la}); err != nil {
				pop(&f.paragraphs)
				return false
			}
		}
	}
	return true
}

add_alignment :: proc(f: ^Formatting, paragraph: int, align: dagda.Label_H_Align) -> bool {
	if align == .Left { return true }
	return add_paragraph_style(f, paragraph, {mask = PARA_ALIGN, align = label_to_para_align(align)})
}

paragraph_style_at :: proc(f: Formatting, paragraph: int) -> Paragraph_Style {
	lo, hi := 0, len(f.paragraphs)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if f.paragraphs[mid].paragraph < paragraph { lo = mid + 1 } else { hi = mid }
	}
	if lo < len(f.paragraphs) && f.paragraphs[lo].paragraph == paragraph {
		return f.paragraphs[lo].style
	}
	return {}
}

format_is_empty :: proc(f: Formatting) -> bool {
	return len(f.runs) == 0 && len(f.paragraphs) == 0
}

free_format :: proc(f: Formatting) { delete(f.runs); delete(f.aligns); delete(f.paragraphs) }

format_equal :: proc(a, b: Formatting) -> bool {
	if len(a.runs) != len(b.runs) || len(a.paragraphs) != len(b.paragraphs) { return false }
	for run, i in a.runs {
		other := b.runs[i]
		if run.start != other.start || run.end != other.end || run.style != other.style { return false }
	}
	for para, i in a.paragraphs {
		if para != b.paragraphs[i] { return false }
	}
	return true
}

clone_format :: proc(f: Formatting, alloc: mem.Allocator) -> (out: Formatting, err: Error) {
	out.runs.allocator, out.aligns.allocator, out.paragraphs.allocator = alloc, alloc, alloc
	if _, e := append(&out.runs, ..f.runs[:]); e != nil { return {}, .Alloc_Failed }
	if _, e := append(&out.paragraphs, ..f.paragraphs[:]); e != nil { free_format(out); return {}, .Alloc_Failed }
	if !sync_aligns_from_paragraphs(&out) { free_format(out); return {}, .Alloc_Failed }
	return
}

// Get the style and next boundary in a slice of the field. Gaps are plain.
character_segment :: proc(f: Formatting, at, limit: int) -> (style: Character, end: int) {
	lo, hi := 0, len(f.runs)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if f.runs[mid].end <= at { lo = mid + 1 } else { hi = mid }
	}
	if lo == len(f.runs) { return {}, limit }
	run := f.runs[lo]
	if at < run.start { return {}, min(limit, run.start) }
	return run.style, min(limit, run.end)
}

character_at :: proc(f: Formatting, at: int) -> Character {
	s, _ := character_segment(f, at, max(int))
	return s
}

style_segment :: proc(f: Formatting, at, limit: int) -> (u8, int) {
	s, end := character_segment(f, at, limit)
	return s.bits, end
}

style_at :: proc(f: Formatting, at: int) -> u8 {
	bits, _ := style_segment(f, at, max(int))
	return bits
}

alignment_at :: proc(f: Formatting, paragraph: int) -> dagda.Label_H_Align {
	ps := paragraph_style_at(f, paragraph)
	if ps.mask & PARA_ALIGN != 0 {
		if la, ok := para_to_label_align(ps.align); ok {
			return la
		}
	}
	return .Left
}

paragraph_at :: proc(text: string, at: int) -> int { return strings.count(text[:at], "\n") }

range_state :: proc(f: Formatting, lo, hi: int, bit: u8) -> dagda.Toggle_State {
	if lo == hi { return style_at(f, max(0, lo - 1)) & bit != 0 ? .On : .Off }
	marked := 0
	for r in f.runs {
		if r.start >= hi { break }
		if r.style.bits & bit != 0 { marked += max(0, min(hi, r.end) - max(lo, r.start)) }
	}
	return marked == 0 ? .Off : marked == hi - lo ? .On : .Mixed
}

// highlight_state reports whether [lo, hi) is highlighted, and the colour
// of its first highlighted character. At a caret it reads the character
// before it.
highlight_state :: proc(f: Formatting, lo, hi: int) -> (state: dagda.Toggle_State, highlight: u32) {
	if lo == hi {
		c := character_at(f, max(0, lo - 1))
		return c.highlight != 0 ? .On : .Off, c.highlight
	}
	marked := 0
	for r in f.runs {
		if r.start >= hi { break }
		if r.style.highlight == 0 || r.end <= lo { continue }
		if highlight == 0 { highlight = r.style.highlight }
		marked += max(0, min(hi, r.end) - max(lo, r.start))
	}
	state = marked == 0 ? .Off : marked == hi - lo ? .On : .Mixed
	return
}

add_run :: proc(f: ^Formatting, start, end: int, bits: u8) -> bool {
	return add_character(f, start, end, {bits = bits, bits_mask = bits})
}

add_character :: proc(f: ^Formatting, start, end: int, style: Character) -> bool {
	s := normalize_character(style)
	if s == {} || start == end { return true }
	if len(f.runs) > 0 {
		last := &f.runs[len(f.runs) - 1]
		if last.end == start && last.style == s { last.end = end; return true }
	}
	_, err := append(&f.runs, Run{start, end, s})
	return err == nil
}

Format_Edit :: struct {
	start, end: int,
	bit: u8, // zero sets the alignment of the selected paragraphs
	enabled: bool,
	align: dagda.Label_H_Align,
	// Highlight sets value.highlight. Clear returns the characters to the
	// field's defaults and drops the paragraphs' own alignment and spacing;
	// list markers and levels stay. Clear also works at a caret, on its
	// paragraph.
	property: enum {None, Family, Size, Ink, Highlight, Clear},
	value: Character,
}

// Paragraph properties Clear Formatting removes.
PARA_CLEARED :: PARA_ALIGN | PARA_LINE_SPACING | PARA_SPACE

edit_format :: proc(d: ^Deck, target: dagda.Action_Target, op: Format_Edit, actor: Actor, apply := true) -> Commit_Result {
	field, err := resolve(d, target)
	if err != .None { return {err = err, revision = field != nil ? field.revision : 0} }
	text := string(field.text)
	lo, hi := op.start, op.end
	if lo < 0 || hi < lo || hi > len(text) || dagda.clamp_grapheme_boundary(text, lo) != lo ||
	   dagda.clamp_grapheme_boundary(text, hi) != hi || (op.bit != 0 && op.bit != BOLD && op.bit != ITALIC && op.bit != UNDERLINE && op.bit != STRIKETHROUGH) ||
	   !dagda.label_h_align_valid(op.align) { return {err = .Invalid_Position, revision = field.revision} }
	if !valid_character(op.value, d.fonts.count, require_mask = false) {
		return {err=.Invalid_Position, revision=field.revision}
	}
	if !apply || (lo == hi && op.property != .None && op.property != .Clear) { return {revision = field.revision} }
	f, changed, format_err := updated_format(d, field, op)
	if format_err != .None || !changed { return {err = format_err, revision = field.revision} }
	storage, e := clone_text(text, d.allocator)
	if e != .None { free_format(f); return {err = e} }
	return commit_field(d, field, storage, field.rect, false, actor, f)
}

// Build the replacement without publishing it; grouped formatting stages all fields first.
updated_format :: proc(d: ^Deck, field: ^Field, op: Format_Edit) -> (Formatting, bool, Error) {
	text := string(field.text)
	lo, hi := op.start, op.end
	f: Formatting
	f.runs.allocator, f.aligns.allocator, f.paragraphs.allocator = d.allocator, d.allocator, d.allocator
	changed := false
	if op.bit != 0 {
		state := range_state(field.format, lo, hi, op.bit)
		if lo == hi || (op.enabled && state == .On) || (!op.enabled && state == .Off) { return {}, false, .None }
		changed = true
	}
	for at := 0; at < len(text); {
		style, end := character_segment(field.format, at, len(text))
		if at < lo { end = min(end, lo) } else if at < hi {
			end = min(end, hi)
			before := style
			switch op.property {
			case .None:
				if op.enabled {
					style.bits |= op.bit
					style.bits_mask |= op.bit
				} else {
					style.bits &~= op.bit
					style.bits_mask &~= op.bit
				}
			case .Family: style.family = op.value.family
			case .Size: style.size = op.value.size
			case .Ink: style.ink = op.value.ink
			case .Highlight: style.highlight = op.value.highlight
			case .Clear: style = {link = style.link} // links are not formatting
			}
			changed = changed || before != style
		}
		if !add_character(&f, at, end, style) { free_format(f); return {}, false, .Alloc_Failed }
		at = end
	}
	first := paragraph_at(text, lo)
	last := paragraph_at(text, max(lo, hi - 1))
	for i in 0 ..= paragraph_at(text, len(text)) {
		ps := paragraph_style_at(field.format, i)
		before_ps := ps
		if op.bit == 0 && op.property == .None && first <= i && i <= last {
			if op.align == (is_shape_text(field) ? dagda.Label_H_Align.Center : dagda.Label_H_Align.Left) {
				ps.mask &~= PARA_ALIGN
				ps.align = .Inherit
			} else {
				ps.mask |= PARA_ALIGN
				ps.align = label_to_para_align(op.align)
			}
			changed = changed || ps != before_ps
		} else if op.property == .Clear && first <= i && i <= last {
			ps.mask &~= PARA_CLEARED
			if ps.mask & PARA_ALIGN == 0 { ps.align = .Inherit }
			if ps.mask & PARA_LINE_SPACING == 0 { ps.line_spacing = 0 }
			if ps.mask & PARA_SPACE == 0 { ps.space_before, ps.space_after = 0, 0 }
			changed = changed || ps != before_ps
		}
		if !add_paragraph_style(&f, i, ps) { free_format(f); return {}, false, .Alloc_Failed }
	}
	if !changed { free_format(f); return {}, false, .None }
	return f, true, .None
}

// Replace a known range. The exact edit range matters when identical letters
// on either side of the caret have different formatting. Optional runs carry
// character styles relative to the inserted bytes [0, inserted).
Text_Splice :: struct { start, end: int, style: Maybe(Character), runs: []Run }

slice_character_at :: proc(runs: []Run, at: int, fallback: Character) -> Character {
	lo, hi := 0, len(runs)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if runs[mid].end <= at { lo = mid + 1 } else { hi = mid }
	}
	if lo < len(runs) && at >= runs[lo].start {
		return runs[lo].style
	}
	return fallback
}

splice_format :: proc(field: ^Field, next: string, hint: Maybe(Text_Splice), alloc: mem.Allocator) -> (out: Formatting, err: Error) {
	old := string(field.text)
	h, exact := hint.?
	if len(field.format.runs) == 0 && len(field.format.paragraphs) == 0 && (h.style.? or_else Character{}) == {} && len(h.runs) == 0 { return }
	lo, hi := h.start, h.end
	inserted := len(next) - (len(old) - (hi - lo))
	if !exact || lo < 0 || hi < lo || hi > len(old) || inserted < 0 || lo + inserted > len(next) || old[:lo] != next[:lo] || old[hi:] != next[lo + inserted:] {
		lo = 0
		for lo < min(len(old), len(next)) && old[lo] == next[lo] { lo += 1 }
		lo = min(dagda.clamp_grapheme_boundary(old, lo), dagda.clamp_grapheme_boundary(next, lo))
		suffix := 0
		for suffix < min(len(old), len(next)) - lo && old[len(old) - 1 - suffix] == next[len(next) - 1 - suffix] { suffix += 1 }
		hi, inserted = len(old) - suffix, len(next) - lo - suffix
		h.runs = nil
	}
	typing := normalize_character(h.style.? or_else character_at(field.format, hi > lo ? lo : max(0, lo - 1)))
	// Typing just after a link does not extend it (links.odin); typing
	// inside one, or over linked text, does.
	if lo == hi && typing.link != "" && character_at(field.format, lo).link != typing.link && (lo == 0 || character_at(field.format, lo - 1).link == typing.link) {
		typing.link = ""
	}
	out.runs.allocator, out.aligns.allocator, out.paragraphs.allocator = alloc, alloc, alloc
	source_offset :: proc(at, lo, hi, inserted:int) ->int {
		if at <= lo { return at }
		if at < lo + inserted { return lo }
		return at - inserted + hi - lo
	}
	if len(field.format.paragraphs) > 0 {
		p, prior, source_paragraph := 0, 0, 0
		for at in 0 ..= len(next) {
			if at != 0 && next[at - 1] != '\n' { continue }
			offset := source_offset(at, lo, hi, inserted)
			source_paragraph += strings.count(old[prior:offset], "\n")
			prior = offset
			ps := paragraph_style_at(field.format, source_paragraph)
			if !add_paragraph_style(&out, p, ps) { free_format(out); return {}, .Alloc_Failed }
			p += 1
		}
	}
	it := utf8.decode_grapheme_iterator_make(next)
	for {
		cluster, g, ok := utf8.decode_grapheme_iterate(&it)
		if !ok { break }
		at := g.byte_index
		bits := typing
		if at < lo {
			bits = character_at(field.format, at)
		} else if at >= lo + inserted {
			bits = character_at(field.format, at - inserted + hi - lo)
		} else if len(h.runs) > 0 {
			bits = slice_character_at(h.runs, at - lo, typing)
		}
		if !add_character(&out, at, at + len(cluster), bits) { free_format(out); return {}, .Alloc_Failed }
	}
	return
}

field_hash :: proc(f: ^Field) -> u64 {
	h := text_hash(f.text)
	for r in f.format.runs {
		for v in ([6]u64{
			u64(r.start),
			u64(r.end),
			u64(r.style.bits) | u64(r.style.bits_mask)<<8 | u64(r.style.family)<<16 | u64(r.style.size)<<24,
			u64(r.style.ink),
			u64(r.style.highlight),
			u64(u16(r.style.char_spacing)),
		}) { h = (h ~ v) * 1099511628211 }
		if r.style.link != "" { h = (h ~ text_hash(transmute([]u8)r.style.link)) * 1099511628211 }
	}
	for p in f.format.paragraphs {
		for v in ([8]u64{
			u64(p.paragraph),
			u64(p.style.mask) | u64(p.style.align)<<8 | u64(p.style.bullet_kind)<<16 | u64(p.style.level)<<24,
			u64(u32(p.style.bullet_char)),
			u64(u32(p.style.margin_left)),
			u64(u32(p.style.indent)),
			u64(p.style.line_spacing),
			u64(p.style.space_before),
			u64(p.style.space_after),
		}) { h = (h ~ v) * 1099511628211 }
	}
	return h
}
