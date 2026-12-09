package deck

import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import "dagda:dagda"

// Change Case rewrites the letters of a range and keeps each grapheme's
// character style, so bold or coloured words stay bold or coloured even
// when a letter's encoding changes length. Paragraph styles are kept, and
// so are list markers: "a." stays the number of a lettered item, and the
// item's text starts a sentence.
Text_Case :: enum u8 {
	Sentence,   // "First word of each sentence."
	Lower,      // "every letter small"
	Upper,      // "EVERY LETTER CAPITAL"
	Capitalize, // "First Letter Of Each Word"
}

// case_text writes text[lo:hi] in the given case. The text in front of lo
// decides whether the range starts a sentence or is inside a word.
case_text :: proc(b: ^strings.Builder, text: string, lo, hi: int, mode: Text_Case) {
	// A sentence starts at the beginning of a paragraph or after ".", "!"
	// or "?" and a space. A word starts after anything but a letter, a
	// digit or an apostrophe.
	sentence_start := true
	for i := lo - 1; i >= 0; i -= 1 {
		c := text[i]
		if c == ' ' || c == '\t' { continue }
		sentence_start = c == '\n' || ((c == '.' || c == '!' || c == '?') && i < lo - 1)
		break
	}
	word_start := true
	if lo > 0 {
		r, _ := utf8.decode_last_rune_in_string(text[:lo])
		word_start = !unicode.is_letter(r) && !unicode.is_digit(r) && r != '\''
	}
	for r in text[lo:hi] {
		out := r
		letter := unicode.is_letter(r)
		switch mode {
		case .Lower: out = unicode.to_lower(r)
		case .Upper: out = unicode.to_upper(r)
		case .Sentence:
			out = letter && sentence_start ? unicode.to_upper(r) : unicode.to_lower(r)
		case .Capitalize:
			out = letter && word_start ? unicode.to_upper(r) : unicode.to_lower(r)
		}
		strings.write_rune(b, out)
		// After a full stop the next letter starts a sentence; "e.g" and
		// "3.5" are rare enough in slides not to special-case.
		if letter || unicode.is_digit(r) {
			sentence_start, word_start = false, false
		} else if r == '.' || r == '!' || r == '?' || r == '\n' {
			sentence_start, word_start = true, true
		} else if r != '\'' {
			word_start = true
		}
	}
}

// change_case rewrites [start, end) of a text field in one undo step.
// Nothing is recorded when the letters are already in that case.
change_case :: proc(d: ^Deck, target: dagda.Action_Target, start, end: int, mode: Text_Case, actor: Actor) -> Commit_Result {
	field, err := resolve(d, target)
	if err != .None { return {err = err, revision = field != nil ? field.revision : 0} }
	text := string(field.text)
	if start < 0 || end < start || end > len(text) || dagda.clamp_grapheme_boundary(text, start) != start ||
	   dagda.clamp_grapheme_boundary(text, end) != end || u8(mode) > u8(Text_Case.Capitalize) {
		return {err = .Invalid_Position, revision = field.revision}
	}
	b := strings.builder_make(d.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, text[:start])
	f: Formatting
	f.runs.allocator, f.aligns.allocator, f.paragraphs.allocator = d.allocator, d.allocator, d.allocator
	ok := true
	for at := 0; at < start && ok; {
		style, next := character_segment(field.format, at, start)
		ok = add_character(&f, at, next, style)
		at = next
	}
	it := utf8.decode_grapheme_iterator_make(text[start:end])
	line, content := -1, 0
	for ok {
		cluster, g, more := utf8.decode_grapheme_iterate(&it)
		if !more { break }
		from := strings.builder_len(b)
		at := start + g.byte_index
		if l := dagda.line_start_offset(text, at); l != line {
			line, content = l, l
			_, at_text, _, item := paragraph_list_item(field.format, paragraph_at(text, l), text[l:dagda.line_end_offset(text, l)])
			if item { content = l + at_text }
		}
		if at < content {
			strings.write_string(&b, cluster)
		} else {
			case_text(&b, text[content:], at - content, at - content + len(cluster), mode)
		}
		ok = add_character(&f, from, strings.builder_len(b), character_at(field.format, at))
	}
	shift := strings.builder_len(b) - end
	strings.write_string(&b, text[end:])
	for at := end; at < len(text) && ok; {
		style, next := character_segment(field.format, at, len(text))
		ok = add_character(&f, at + shift, next + shift, style)
		at = next
	}
	if ok { _, e := append(&f.paragraphs, ..field.format.paragraphs[:]); ok = e == nil }
	if ok { ok = sync_aligns_from_paragraphs(&f) }
	if !ok { free_format(f); return {err = .Alloc_Failed, revision = field.revision} }
	next := strings.to_string(b)
	if next == text { free_format(f); return {revision = field.revision} }
	storage, e := clone_text(next, d.allocator)
	if e != .None { free_format(f); return {err = e, revision = field.revision} }
	return commit_field(d, field, storage, field.rect, false, actor, f)
}
