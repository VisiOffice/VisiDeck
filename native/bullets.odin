package main

import "core:math"
import "core:strings"
import "core:unicode/utf8"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import exporter "../export"
import deck "../deck"

// A bullet is plain paragraph syntax. Each pair of initial ASCII spaces
// adds one level. All offsets refer to bytes in the original document.
bullet_prefix :: proc(line: string) -> (level, content_at: int, ok: bool) {
	return exporter.bullet_prefix(line)
}

Bullet_Layout :: struct {
	font: sdlhost.Font,
	text: strings.Builder,
	format: deck.Formatting,
	transformed: bool,
}

bullet_layout_destroy :: proc(layout: ^Bullet_Layout) {
	deck.free_format(layout.format)
	sdlhost.font_destroy(&layout.font)
	strings.builder_destroy(&layout.text)
}

// Use the same font and 24-point logical size as Dagda's multiline label.
// Prefer the last space that fits. A long word breaks at a grapheme boundary.
bullet_wrap_at :: proc(font: ^sdlhost.Font, text: string, width: f32) -> int {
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
		advance += sdlhost.font_measure_width(font, cluster, 24)
		if advance > width {
			if last_space > 0 {
				return last_space
			}
			return end > 0 ? end : len(cluster)
		}
		end += len(cluster)
	}
}

write_bullet_spaces :: proc(b: ^strings.Builder, count: int) {
	for _ in 0 ..< count {
		strings.write_byte(b, ' ')
	}
}

// Map a copied source range to its displayed bytes. Added markers and
// hanging indents have no source range.
bullet_copy :: proc(layout: ^Bullet_Layout, text: string, offset: int, format: deck.Formatting) {
	at := strings.builder_len(layout.text)
	for run in format.runs {
		if run.start >= offset+len(text) { break }
		lo, hi := max(offset,run.start), min(offset+len(text),run.end)
		if hi>lo { deck.add_character(&layout.format,at+lo-offset,at+hi-offset,run.style) }
	}
	strings.write_string(&layout.text,text)
}

bullet_align :: proc(layout: ^Bullet_Layout, paragraph: int, align: dagda.Label_H_Align) {
	deck.add_alignment(&layout.format, paragraph, align)
}

// A numbered item draws its number where a bullet would go, and its later
// lines hang under the text after the number, however wide it is.
write_bullet :: proc(layout: ^Bullet_Layout, text: string, level: int, width: f32, offset: int, format: deck.Formatting, paragraph: ^int, align: dagda.Label_H_Align, marker_text := "• ") {
	font, b := &layout.font, &layout.text
	space := max(f32(1), sdlhost.font_measure_width(font, " ", 24))
	marker := sdlhost.font_measure_width(font, marker_text, 24)
	hanging := max(1, int(math.round(marker / space)))
	indent := min(2 * level, max(0, int((width - marker - 24) / space)))
	available := width - f32(indent) * space
	write_bullet_spaces(b, indent)
	marker_at := strings.builder_len(b^)
	strings.write_string(b, marker_text)
	if marker_text != "• " {
		// The number keeps the style of the text it was typed in.
		deck.add_character(&layout.format, marker_at, strings.builder_len(b^), deck.character_at(format, max(0, offset - 1)))
	}
	remaining := text
	line_width := available - marker
	for len(remaining) > 0 {
		end := bullet_wrap_at(font, remaining, line_width)
		bullet_copy(layout,remaining[:end],offset+len(text)-len(remaining),format)
		remaining = strings.trim_left(remaining[end:], " ")
		if len(remaining) > 0 {
			strings.write_byte(b, '\n')
			paragraph^ += 1
			bullet_align(layout,paragraph^,align)
			write_bullet_spaces(b, indent + hanging)
			line_width = available - f32(hanging) * space
		}
	}
}

// Only the rendered label receives soft breaks and markers. Borrow plain
// bodies directly, and keep formatted text alive until the next frame.
bullet_label :: proc(layout: ^Bullet_Layout, source: string, bounds_width: f32, format: deck.Formatting = {}) -> string {
	strings.builder_reset(&layout.text)
	layout.transformed = false
	clear(&layout.format.runs)
	clear(&layout.format.paragraphs)
	clear(&layout.format.aligns)
	source_paragraph, display_paragraph := 0, 0
	start := 0
	for start < len(source) {
		end := start
		for end < len(source) && source[end] != '\n' && source[end] != '\r' {
			end += 1
		}
		line := source[start:end]
		level, at, marker, bullet := deck.paragraph_list_item(format, source_paragraph, line)
		if bullet {
			if !layout.transformed {
				if !layout.font.loaded && !sdlhost.font_init(&layout.font) {
					return source
				}
				bullet_copy(layout,source[:start],0,format)
				for p in format.paragraphs {
					if p.paragraph >= source_paragraph { break }
					deck.add_paragraph_style(&layout.format, p.paragraph, p.style)
				}
				layout.transformed = true
			}
			align := deck.alignment_at(format,source_paragraph)
			bullet_align(layout,display_paragraph,align)
			write_bullet(layout,line[at:],level,bounds_width-32,start+at,format,&display_paragraph,align,marker)
		} else if layout.transformed {
			bullet_align(layout,display_paragraph,deck.alignment_at(format,source_paragraph))
			bullet_copy(layout,line,start,format)
		}
		start = end
		if start < len(source) {
			start += 1
			if source[end] == '\r' && start < len(source) && source[start] == '\n' {
				start += 1
			}
			display_paragraph += 1
			source_paragraph += 1
			if layout.transformed {
				bullet_copy(layout,source[end:start],end,format)
			}
		}
	}
	if !layout.transformed {
		return source
	}
	// Dagda centres labels with no hard break. A final empty display line
	// also top-aligns a one-item list, without changing its document text.
	if !strings.contains_any(strings.to_string(layout.text), "\r\n") {
		strings.write_byte(&layout.text, '\n')
	}
	return strings.to_string(layout.text)
}

// The host copies a replacement before calling window_commit. Keeping text
// and selection in this one proposal gives the deck a single undo entry.
// In a field holding a numbered list, an edit that changes the numbers is
// replaced by the renumbered text, and window_commit publishes it with the
// formatting worked out here.
body_before_commit :: proc(user_data: rawptr, p: sdlhost.Text_Edit_Proposal) -> sdlhost.Text_Edit_Decision {
	w := (^Window)(user_data)
	w.list_proposal = 0
	list_pending_clear(w)
	if p.source != .Return && p.source != .Tab && p.source != .Shift_Tab {
		return renumber_proposal(w, p, p.proposed_text, p.proposed_caret, p.proposed_caret, false, proposed_splice(w, p))
	}
	f := proposal_field(w, p.field_id)
	if p.field_id != w.multiline[0] {
		if f == nil || f.info.role != deck.ROLE_PLACEHOLDER || !field_takes_bullets(w, f) {
			return renumber_proposal(w, p, p.proposed_text, p.proposed_caret, p.proposed_caret, false, proposed_splice(w, p))
		}
	}
	format := f != nil ? f.format : deck.Formatting{}

	text := p.current_text
	start := dagda.line_start_offset(text, p.range_start)
	out := &w.bullet_edit_text
	strings.builder_reset(out)
	if p.source == .Return {
		end := dagda.line_end_offset(text, p.range_start)
		_, prefix, _, bullet := deck.paragraph_list_item(format, deck.paragraph_at(text, start), text[start:end])
		if !bullet {
			return renumber_proposal(w, p, p.proposed_text, p.proposed_caret, p.proposed_caret, false, proposed_splice(w, p))
		}
		if p.range_start == p.range_end && end == start + prefix {
			strings.write_string(out, text[:start])
			strings.write_string(out, text[end:])
			return renumber_proposal(w, p, strings.to_string(out^), start, start, false, deck.Text_Splice{start = start, end = end})
		}
		if p.range_start < start + prefix {
			return renumber_proposal(w, p, p.proposed_text, p.proposed_caret, p.proposed_caret, false, proposed_splice(w, p))
		}
		strings.write_string(out, text[:p.range_start])
		strings.write_byte(out, '\n')
		strings.write_string(out, text[start:start + prefix])
		caret := strings.builder_len(out^)
		strings.write_string(out, text[p.range_end:])
		return renumber_proposal(w, p, strings.to_string(out^), caret, caret, false, deck.Text_Splice{start = p.range_start, end = p.range_end})
	}

	command := p.source == .Tab ? Command.Increase_Indent : Command.Decrease_Indent
	anchor, caret := list_replacement(out, text, p.anchor, p.caret, command)
	if strings.to_string(out^) == text { return {kind = .Refuse} }
	w.list_proposal = p.field_id
	if f != nil && deck.field_has_numbering(f.format) {
		// An indented item counts at its new level; the deck works out
		// the numbers and they are what the host shows.
		result, numbered, err := deck.list_result(w.doc, f, strings.to_string(out^), offsets = {&anchor, &caret})
		if err == .None {
			list_pending_set(w, result, numbered)
			return {kind = .Replace, text = strings.to_string(w.list_text), anchor = anchor, caret = caret, has_selection = anchor != caret}
		}
	}
	return {kind = .Replace, text = strings.to_string(out^), anchor = anchor, caret = caret, has_selection = anchor != caret}
}

proposed_splice :: proc(w: ^Window, p: sdlhost.Text_Edit_Proposal) -> deck.Text_Splice {
	return {start = p.range_start, end = p.range_end, style = w.format.typing}
}

proposal_field :: proc(w: ^Window, id: dagda.Object_Id) -> ^deck.Field {
	snap, ok := field_snapshot(w, id)
	if !ok { return nil }
	_, f := deck.text_field_by_id(w.doc, snap.object.id)
	return f
}

// renumber_proposal accepts text as the edit's result (replacing the
// host's proposal when it differs), counting a numbered list in it again.
// splice is the edit that turns the field's text into text, so new
// paragraphs take the style of the one they were split from.
renumber_proposal :: proc(w: ^Window, p: sdlhost.Text_Edit_Proposal, text: string, anchor, caret: int, has_selection: bool, splice: deck.Text_Splice) -> sdlhost.Text_Edit_Decision {
	anchor, caret := anchor, caret
	if f := proposal_field(w, p.field_id); f != nil && deck.field_has_numbering(f.format) {
		result, format, changed, err := deck.renumbered_edit(w.doc, f, text, splice, {&anchor, &caret})
		if err == .None && changed {
			list_pending_set(w, result, format)
			w.list_proposal = p.field_id
			return {kind = .Replace, text = strings.to_string(w.list_text), anchor = anchor, caret = caret, has_selection = has_selection}
		}
	}
	if text == p.proposed_text { return {kind = .Accept} }
	return {kind = .Replace, text = text, anchor = anchor, caret = caret, has_selection = has_selection}
}

// list_pending_set keeps renumbered text and its formatting for the commit
// the replacement leads to.
list_pending_set :: proc(w: ^Window, text: string, format: deck.Formatting) {
	list_pending_clear(w)
	strings.builder_reset(&w.list_text)
	strings.write_string(&w.list_text, text)
	w.list_format = format
}

list_pending_clear :: proc(w: ^Window) {
	if format, ok := w.list_format.?; ok { deck.free_format(format) }
	w.list_format = nil
}

// field_takes_bullets reports whether a field edits as a list: the body,
// or a further body, subtitle or content placeholder on the selected slide.
field_takes_bullets :: proc(w: ^Window, f: ^deck.Field) -> bool {
	if f == nil { return false }
	if f.info.role == deck.ROLE_BODY { return true }
	if f.info.role != deck.ROLE_PLACEHOLDER { return false }
	ph := deck.placeholder_of_field(deck.slide_by_id(w.doc, w.selected), f)
	return ph != nil && deck.is_primary_body_kind(ph.kind)
}

list_selection :: proc(w: ^Window) -> (field: ^deck.Field, lo, hi: int) {
	field, lo, hi = appearance_selection(w)
	if !field_takes_bullets(w, field) || w.file.prompt != .None || w.sorter.active {
		return nil, 0, 0
	}
	return
}

// list_state reports whether the selected paragraphs are bulleted, or with
// numbered set, numbered. A numbered item is not a bulleted one.
list_state :: proc(text: string, lo, hi: int, format: deck.Formatting = {}, numbered := false) -> (state: dagda.Toggle_State, indented: bool) {
	start := dagda.line_start_offset(text, lo)
	last := dagda.line_start_offset(text, max(lo, hi-1))
	marked, plain := false, false
	p := deck.paragraph_at(text, start)
	for {
		end := dagda.line_end_offset(text, start)
		is_numbered := deck.is_numbered(deck.paragraph_style_at(format, p))
		_, _, _, item := deck.list_item(text[start:end], is_numbered)
		hit := item && is_numbered == numbered
		marked ||= hit
		plain ||= !hit
		indented ||= start < end && text[start] == ' '
		if start == last { break }
		start = end+1
		p += 1
	}
	return marked ? (plain ? .Mixed : .On) : .Off, indented
}

// field_list_state is list_state for a field's own paragraphs.
field_list_state :: proc(f: ^deck.Field, lo, hi: int, numbered := false) -> (state: dagda.Toggle_State, indented: bool) {
	return list_state(string(f.text), lo, hi, f.format, numbered)
}

// Apply prefix edits in source order and translate both selection endpoints.
// Bullets and Numbering turn their kind of list on for every selected
// paragraph (replacing the other kind's marker), or off when all already
// have it; numbering then writes the numbers.
list_replacement :: proc(out: ^strings.Builder, text: string, anchor, caret: int, command: Command, format: deck.Formatting = {}) -> (int, int) {
	lo, hi := min(anchor, caret), max(anchor, caret)
	start := dagda.line_start_offset(text, lo)
	last := dagda.line_start_offset(text, max(lo, hi-1))
	state, _ := list_state(text, lo, hi, format, command == .Numbering)
	p := deck.paragraph_at(text, start)
	a, c := anchor, caret
	strings.builder_reset(out)
	strings.write_string(out, text[:start])
	for {
		end := dagda.line_end_offset(text, start)
		at, removed, insert := start, 0, ""
		if command == .Increase_Indent { insert = "  " }
		if command == .Decrease_Indent {
			for removed < min(2,end-start) && text[start+removed] == ' ' { removed += 1 }
		}
		if command == .Bullets || command == .Numbering {
			for at < end && text[at] == ' ' { at += 1 }
			is_numbered := deck.is_numbered(deck.paragraph_style_at(format, p))
			_, prefix, _, item := deck.list_item(text[start:end], is_numbered)
			if state == .On {
				removed = start+prefix-at
			} else if !item {
				insert = "- "
			} else if is_numbered != (command == .Numbering) {
				// The other kind of list: its marker becomes a bullet,
				// which numbering then numbers.
				removed, insert = start+prefix-at, "- "
			}
		}
		strings.write_string(out, text[start:at])
		strings.write_string(out, insert)
		if anchor >= at { a += len(insert)-min(removed,anchor-at) }
		if caret >= at { c += len(insert)-min(removed,caret-at) }
		if start == last {
			strings.write_string(out, text[at+removed:])
			break
		}
		strings.write_string(out, text[at+removed:end+1])
		start = end+1
		p += 1
	}
	return a,c
}

list_command :: proc(w: ^Window, command: Command, actor: deck.Actor) -> bool {
	field, lo, hi := list_selection(w)
	if field == nil { return false }
	text := string(field.text)
	numbering := deck.List_Numbering.Keep
	if command == .Numbering || command == .Bullets {
		state, _ := field_list_state(field, lo, hi, command == .Numbering)
		numbering = command == .Numbering && state != .On ? .Number : .Unnumber
	}
	list_replacement(&w.bullet_edit_text, text, lo, hi, command, field.format)
	first := deck.paragraph_at(text, lo)
	last := deck.paragraph_at(text, max(lo, hi-1))
	return deck.commit_list(w.doc, {id=field.info.id, base_revision=field.revision},
	                        strings.to_string(w.bullet_edit_text), actor, numbering, first, last).changed
}
