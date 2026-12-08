package deck

import "core:strings"
import "core:unicode/utf8"
import "dagda:dagda"

// Locate the single prefix insertion or deletion on this line.
list_change :: proc(before, after: string) -> (at, removed, added: int, ok: bool) {
	if before == after { return 0,0,0,true }
	short, long := before, after
	if len(before)>len(after) { short, long = after, before }
	diff := len(long)-len(short)
	if diff == 0 { return }
	if diff <= 2 && strings.trim(long[:diff], " ") == "" && long[diff:] == short {
		at = 0
	} else {
		for at < len(short) && short[at]==' ' && long[at]==' ' { at += 1 }
		if at+diff > len(long) || long[at+diff:] != short[at:] { return }
		marker := long[at:at+diff]
		if marker != "- " && marker != "• " { return }
	}
	if len(before)>len(after) { removed=diff } else { added=diff }
	ok=true
	return
}

// List controls edit several paragraph prefixes as a single history entry.
// Map unchanged suffixes separately for each paragraph so the text between
// two edited markers keeps its own character runs.
commit_list :: proc(d: ^Deck, target: dagda.Action_Target, next: string, actor: Actor) -> Commit_Result {
	field, check := resolve(d, target)
	if check != .None { return {err=check} }
	old := string(field.text)
	if old == next { return {revision=field.revision} }
	if !utf8.valid_string(next) { return {err=.Invalid_Text} }
	format: Formatting
	format.runs.allocator, format.aligns.allocator, format.paragraphs.allocator = d.allocator, d.allocator, d.allocator
	transferred := false
	defer { if !transferred { free_format(format) } }
	if _, err := append(&format.aligns, ..field.format.aligns[:]); err != nil { return {err=.Alloc_Failed} }
	if _, err := append(&format.paragraphs, ..field.format.paragraphs[:]); err != nil { return {err=.Alloc_Failed} }
	i, j := 0, 0
	for {
		a, b := dagda.line_end_offset(old, i), dagda.line_end_offset(next, j)
		before, after := old[i:a], next[j:b]
		at, removed, added, ok := list_change(before, after)
		if !ok || (a==len(old)) != (b==len(next)) { return {err=.Invalid_Text} }
		if b < len(next) { b += 1; a += 1 }
		it := utf8.decode_grapheme_iterator_make(next[j:b])
		for {
			cluster, g, ok := utf8.decode_grapheme_iterate(&it)
			if !ok { break }
			dest := j+g.byte_index
			source := i+g.byte_index
			if g.byte_index >= at { source = i+at+max(0,g.byte_index-at-added)+removed }
			if !add_character(&format, dest, dest+len(cluster), character_at(field.format, source)) { return {err=.Alloc_Failed} }
		}
		i, j = a, b
		if j == len(next) && i == len(old) { break }
	}
	storage, err := clone_text(next, d.allocator)
	if err != .None { return {err=err} }
	transferred = true
	return commit_field(d, field, storage, field.rect, false, actor, format)
}
