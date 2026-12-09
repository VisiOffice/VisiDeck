package deck

import "core:strings"
import "core:unicode/utf8"
import "dagda:dagda"

// List controls edit several paragraph prefixes as a single history entry.
// Each line keeps the styles of the text it shares with its old self at
// either end, so the text between two edited markers keeps its own
// character runs; a changed marker takes the style of what it replaced.
// numbering turns numbering on or off for paragraphs first..last. Numbered
// items are then counted again.
commit_list :: proc(d: ^Deck, target: dagda.Action_Target, next: string, actor: Actor, numbering := List_Numbering.Keep, first := 0, last := -1) -> Commit_Result {
	field, check := resolve(d, target)
	if check != .None { return {err=check} }
	if string(field.text) == next && numbering == .Keep { return {revision=field.revision} }
	text, format, err := list_result(d, field, next, numbering, first, last)
	if err != .None { return {err=err} }
	return commit_text_format(d, field, text, format, actor)
}

// commit_text_format publishes text with formatting built for it, taking
// ownership of format. Nothing is recorded when neither changes.
commit_text_format :: proc(d: ^Deck, field: ^Field, text: string, format: Formatting, actor: Actor) -> Commit_Result {
	if text == string(field.text) && format_equal(format, field.format) { free_format(format); return {revision=field.revision} }
	storage, err := clone_text(text, d.allocator)
	if err != .None { free_format(format); return {err=err} }
	return commit_field(d, field, storage, field.rect, false, actor, format)
}

// list_result is what commit_list publishes for next, without publishing
// it: the text (in the temp allocator, or next itself) and its formatting,
// which the caller owns. offsets in next move with the renumbered text.
list_result :: proc(d: ^Deck, field: ^Field, next: string, numbering := List_Numbering.Keep, first := 0, last := -1, offsets: []^int = nil) -> (result: string, format: Formatting, err: Error) {
	old := string(field.text)
	if !utf8.valid_string(next) { return "", {}, .Invalid_Text }
	if strings.count(old, "\n") != strings.count(next, "\n") { return "", {}, .Invalid_Text }
	format.runs.allocator, format.aligns.allocator, format.paragraphs.allocator = d.allocator, d.allocator, d.allocator
	transferred := false
	defer { if !transferred { free_format(format); format = {} } }
	if _, e := append(&format.paragraphs, ..field.format.paragraphs[:]); e != nil { return "", {}, .Alloc_Failed }
	if !list_numbering_styles(&format, old, next, numbering, first, last < 0 ? max(int) : last) { return "", {}, .Alloc_Failed }
	i, j := 0, 0
	for {
		a, b := dagda.line_end_offset(old, i), dagda.line_end_offset(next, j)
		before, after := old[i:a], next[j:b]
		same := 0
		for same < min(len(before), len(after)) && before[same] == after[same] { same += 1 }
		same = min(dagda.clamp_grapheme_boundary(before, same), dagda.clamp_grapheme_boundary(after, same))
		tail := 0
		for tail < min(len(before), len(after)) - same && before[len(before)-1-tail] == after[len(after)-1-tail] { tail += 1 }
		for tail > 0 && (dagda.clamp_grapheme_boundary(before, len(before)-tail) != len(before)-tail || dagda.clamp_grapheme_boundary(after, len(after)-tail) != len(after)-tail) { tail -= 1 }
		if b < len(next) { b += 1; a += 1 }
		it := utf8.decode_grapheme_iterator_make(next[j:b])
		for {
			cluster, g, ok := utf8.decode_grapheme_iterate(&it)
			if !ok { break }
			at := g.byte_index
			source := i + at
			if at >= len(after) - tail { source = i + at - len(after) + len(before) }
			else if at >= same { source = i + min(same, max(len(before) - 1, 0)) }
			if !add_character(&format, j+at, j+at+len(cluster), character_at(field.format, source)) { return "", {}, .Alloc_Failed }
		}
		i, j = a, b
		if j == len(next) && i == len(old) { break }
	}
	result = next
	if field_has_numbering(format) {
		b := strings.builder_make(context.temp_allocator)
		numbered: Formatting
		numbered.runs.allocator, numbered.aligns.allocator, numbered.paragraphs.allocator = d.allocator, d.allocator, d.allocator
		changed, ok := renumber_list(&b, next, {runs = format.runs, paragraphs = format.paragraphs}, &numbered, offsets)
		if !ok { free_format(numbered); return "", {}, .Alloc_Failed }
		if changed {
			free_format(format)
			format = numbered
			result = strings.to_string(b)
		} else {
			free_format(numbered)
		}
	}
	transferred = true
	return result, format, .None
}

// renumbered_edit is an ordinary edit of a field holding a numbered list,
// counted again: the text (temp allocator) and the formatting the edit
// gives it, owned by the caller. changed is false when the numbers were
// already right, so the edit can go ahead as it is.
renumbered_edit :: proc(d: ^Deck, field: ^Field, next: string, hint: Maybe(Text_Splice), offsets: []^int = nil) -> (result: string, format: Formatting, changed: bool, err: Error) {
	if !field_has_numbering(field.format) { return next, {}, false, .None }
	spliced, e := splice_format(field, next, hint, d.allocator)
	if e != .None { return next, {}, false, e }
	defer free_format(spliced)
	if !field_has_numbering(spliced) { return next, {}, false, .None }
	b := strings.builder_make(context.temp_allocator)
	format.runs.allocator, format.aligns.allocator, format.paragraphs.allocator = d.allocator, d.allocator, d.allocator
	ok: bool
	changed, ok = renumber_list(&b, next, spliced, &format, offsets)
	if !ok || !changed { free_format(format); return next, {}, false, ok ? .None : .Alloc_Failed }
	return strings.to_string(b), format, true, .None
}

// Numbered lists keep their numbers in the text, like bullets keep "- ",
// so every view shows and edits the same characters. A paragraph's style
// marks it numbered (PARA_BULLET with a numbered Bullet_Kind); only then is
// a leading "3. ", "c. " or "iii. " list syntax rather than ordinary text.

is_numbered :: proc(ps: Paragraph_Style) -> bool {
	return ps.mask & PARA_BULLET != 0 && ps.bullet_kind >= .Arabic && ps.bullet_kind <= .Roman_Upper
}

// level_numbering is the numbering Format > Numbering gives a level:
// 1. at the first, a. at the second, i. at the third, then again.
level_numbering :: proc(level: int) -> Bullet_Kind {
	kinds := [3]Bullet_Kind{.Arabic, .Alpha_Lower, .Roman_Lower}
	return kinds[max(level, 0) % 3]
}

// write_list_number writes item n (from 1) of a numbered list and its
// full stop: "3.", "c.", "C.", "iii." or "III.". Letters past z double up
// as PowerPoint does ("aa.").
write_list_number :: proc(b: ^strings.Builder, kind: Bullet_Kind, n: int) {
	n := max(n, 1)
	#partial switch kind {
	case .Alpha_Lower, .Alpha_Upper:
		base := kind == .Alpha_Lower ? 'a' : 'A'
		for _ in 0 ..= (n - 1) / 26 { strings.write_rune(b, base + rune((n - 1) % 26)) }
	case .Roman_Lower, .Roman_Upper:
		values := [13]int{1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1}
		upper := [13]string{"M", "CM", "D", "CD", "C", "XC", "L", "XL", "X", "IX", "V", "IV", "I"}
		lower := [13]string{"m", "cm", "d", "cd", "c", "xc", "l", "xl", "x", "ix", "v", "iv", "i"}
		left := min(n, 3999)
		for v, i in values {
			for left >= v {
				strings.write_string(b, kind == .Roman_Lower ? lower[i] : upper[i])
				left -= v
			}
		}
	case:
		strings.write_int(b, n)
	}
	strings.write_byte(b, '.')
}

// list_item reads a list paragraph's syntax: each pair of leading ASCII
// spaces adds a level, then "- " or "• ", or when numbered, a number and
// ". ". marker is what a view draws in front of the item: a bullet, or the
// number as written.
list_item :: proc(line: string, numbered: bool) -> (level, content_at: int, marker: string, ok: bool) {
	spaces := 0
	for spaces < len(line) && line[spaces] == ' ' { spaces += 1 }
	rest := line[spaces:]
	for m in ([2]string{"- ", "• "}) {
		if strings.has_prefix(rest, m) { return spaces / 2, spaces + len(m), "• ", true }
	}
	if !numbered { return }
	n := 0
	for n < len(rest) && n < 12 {
		c := rest[n]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') { break }
		n += 1
	}
	if n == 0 || !strings.has_prefix(rest[n:], ". ") { return }
	return spaces / 2, spaces + n + 2, rest[:n + 2], true
}

// paragraph_list_item is list_item for paragraph p of a field's text.
paragraph_list_item :: proc(f: Formatting, p: int, line: string) -> (level, content_at: int, marker: string, ok: bool) {
	return list_item(line, is_numbered(paragraph_style_at(f, p)))
}

// field_has_numbering reports whether any paragraph of f is numbered, so
// fields without numbered lists skip renumbering entirely.
field_has_numbering :: proc(f: Formatting) -> bool {
	for p in f.paragraphs { if is_numbered(p.style) { return true } }
	return false
}

// renumber_list counts every numbered item of text again and writes the
// result to b, with f's runs carried to out (paragraphs are copied). Items
// count on within a level and carry on past deeper items; plain text, or a
// bullet at the same or a shallower level, starts the count again. offsets
// are byte positions in text moved to the matching place in the result.
// changed is false when every number was already right.
renumber_list :: proc(b: ^strings.Builder, text: string, f: Formatting, out: ^Formatting, offsets: []^int = nil) -> (changed: bool, ok: bool) {
	strings.builder_reset(b)
	counts: [MAX_TEXT_LEVELS]int
	moved: [8]int
	for o, i in offsets[:min(len(offsets), len(moved))] { moved[i] = o^ }
	carry :: proc(out: ^Formatting, f: Formatting, from, to, shift: int) -> bool {
		for at := from; at < to; {
			style, next := character_segment(f, at, to)
			if !add_character(out, at + shift, next + shift, style) { return false }
			at = next
		}
		return true
	}
	shift := 0
	start, p := 0, 0
	for {
		end := dagda.line_end_offset(text, start)
		line := text[start:end]
		ps := paragraph_style_at(f, p)
		level, at, _, item := list_item(line, is_numbered(ps))
		lvl := min(level, MAX_TEXT_LEVELS - 1)
		if !item {
			counts = {}
		} else if is_numbered(ps) {
			counts[lvl] += 1
			for i in lvl + 1 ..< MAX_TEXT_LEVELS { counts[i] = 0 }
			spaces := 0
			for line[spaces] == ' ' { spaces += 1 }
			token_from, token_to := start + spaces, start + at
			if !carry(out, f, start, token_from, shift) { return false, false }
			strings.write_string(b, text[start:token_from])
			written := strings.builder_len(b^)
			write_list_number(b, ps.bullet_kind, counts[lvl])
			strings.write_byte(b, ' ')
			grown := strings.builder_len(b^) - written - (token_to - token_from)
			changed ||= grown != 0 || string(b.buf[written:]) != text[token_from:token_to]
			if !add_character(out, written, strings.builder_len(b^), character_at(f, token_from)) { return false, false }
			for o, i in offsets[:min(len(offsets), len(moved))] {
				v := moved[i]
				if v > token_from && v < token_to { o^ = written + min(v - token_from, strings.builder_len(b^) - written) }
				else if v >= token_to { o^ = v + shift + grown }
			}
			shift += grown
			start = token_to
		} else {
			for i in lvl ..< MAX_TEXT_LEVELS { counts[i] = 0 }
		}
		stop := end < len(text) ? end + 1 : end
		if !carry(out, f, start, stop, shift) { return false, false }
		strings.write_string(b, text[start:stop])
		if end >= len(text) { break }
		start = end + 1
		p += 1
	}
	if _, e := append(&out.paragraphs, ..f.paragraphs[:]); e != nil { return false, false }
	if !sync_aligns_from_paragraphs(out) { return false, false }
	return changed, true
}

List_Numbering :: enum u8 {Keep, Number, Unnumber}

// list_numbering_styles turns numbering on or off for paragraphs
// first..last of text, giving each its level's numbering, and keeps a
// numbered paragraph's numbering in step with its level when an indent
// moves it. before is the text the levels were read from.
@(private = "file")
list_numbering_styles :: proc(f: ^Formatting, before, text: string, numbering: List_Numbering, first, last: int) -> bool {
	paragraphs := strings.count(text, "\n") + 1
	styles := make([]Paragraph_Style, paragraphs, context.temp_allocator)
	for i in 0 ..< paragraphs { styles[i] = paragraph_style_at(f^, i) }
	start, old_start := 0, 0
	for i in 0 ..< paragraphs {
		end, old_end := dagda.line_end_offset(text, start), dagda.line_end_offset(before, old_start)
		ps := &styles[i]
		level, _, _, item := list_item(text[start:end], true)
		if first <= i && i <= last && numbering == .Number && item {
			ps.mask |= PARA_BULLET
			ps.bullet_kind, ps.bullet_char = level_numbering(level), 0
		} else if first <= i && i <= last && numbering == .Unnumber && is_numbered(ps^) {
			ps.mask &~= PARA_BULLET
			ps.bullet_kind, ps.bullet_char = .Inherit, 0
		} else if is_numbered(ps^) && item {
			old_level, _, _, _ := list_item(before[old_start:old_end], true)
			if old_level != level && ps.bullet_kind == level_numbering(old_level) { ps.bullet_kind = level_numbering(level) }
		}
		start, old_start = end + 1, old_end + 1
	}
	clear(&f.paragraphs)
	clear(&f.aligns)
	for ps, i in styles { if !add_paragraph_style(f, i, ps) { return false } }
	return true
}
