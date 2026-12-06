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
		if hi>lo { deck.add_run(&layout.format,at+lo-offset,at+hi-offset,deck.style_bits(run.style)) }
	}
	strings.write_string(&layout.text,text)
}

bullet_align :: proc(layout: ^Bullet_Layout, paragraph: int, align: dagda.Label_H_Align) {
	if align != .Left { append(&layout.format.aligns,dagda.Text_Paragraph_Align{paragraph,align}) }
}

write_bullet :: proc(layout: ^Bullet_Layout, text: string, level: int, width: f32, offset: int, format: deck.Formatting, paragraph: ^int, align: dagda.Label_H_Align) {
	font, b := &layout.font, &layout.text
	space := max(f32(1), sdlhost.font_measure_width(font, " ", 24))
	marker := sdlhost.font_measure_width(font, "• ", 24)
	hanging := max(1, int(math.round(marker / space)))
	indent := min(2 * level, max(0, int((width - marker - 24) / space)))
	available := width - f32(indent) * space
	write_bullet_spaces(b, indent)
	strings.write_string(b, "• ")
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
	clear(&layout.format.aligns)
	source_paragraph, display_paragraph := 0, 0
	start := 0
	for start < len(source) {
		end := start
		for end < len(source) && source[end] != '\n' && source[end] != '\r' {
			end += 1
		}
		line := source[start:end]
		level, at, bullet := bullet_prefix(line)
		if bullet {
			if !layout.transformed {
				if !layout.font.loaded && !sdlhost.font_init(&layout.font) {
					return source
				}
				bullet_copy(layout,source[:start],0,format)
				for a in format.aligns {
					if a.paragraph>=source_paragraph { break }
					append(&layout.format.aligns,a)
				}
				layout.transformed = true
			}
			align := deck.alignment_at(format,source_paragraph)
			bullet_align(layout,display_paragraph,align)
			write_bullet(layout,line[at:],level,bounds_width-32,start+at,format,&display_paragraph,align)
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
body_before_commit :: proc(user_data: rawptr, p: sdlhost.Text_Edit_Proposal) -> sdlhost.Text_Edit_Decision {
	w := (^Window)(user_data)
	if p.field_id != w.multiline[0] || (p.source != .Return && p.source != .Tab && p.source != .Shift_Tab) {
		return {kind = .Accept}
	}

	text := p.current_text
	start := dagda.line_start_offset(text, p.range_start)
	out := &w.bullet_edit_text
	strings.builder_reset(out)
	if p.source == .Return {
		end := dagda.line_end_offset(text, p.range_start)
		_, prefix, bullet := bullet_prefix(text[start:end])
		if !bullet {
			return {kind = .Accept}
		}
		if p.range_start == p.range_end && end == start + prefix {
			strings.write_string(out, text[:start])
			strings.write_string(out, text[end:])
			return {kind = .Replace, text = strings.to_string(out^), caret = start}
		}
		if p.range_start < start + prefix {
			return {kind = .Accept}
		}
		strings.write_string(out, text[:p.range_start])
		strings.write_byte(out, '\n')
		strings.write_string(out, text[start:start + prefix])
		caret := strings.builder_len(out^)
		strings.write_string(out, text[p.range_end:])
		return {kind = .Replace, text = strings.to_string(out^), caret = caret}
	}

	// Preserve both ends of a directional selection in source byte offsets.
	last := dagda.line_start_offset(text, p.range_end)
	anchor, caret := p.anchor, p.caret
	strings.write_string(out, text[:start])
	for {
		end := dagda.line_end_offset(text, start)
		removed := 0
		if p.source == .Tab {
			strings.write_string(out, "  ")
			if p.anchor >= start { anchor += 2 }
			if p.caret >= start { caret += 2 }
		} else {
			for removed < 2 && start + removed < end && text[start + removed] == ' ' {
				removed += 1
			}
			anchor -= clamp(p.anchor - start, 0, removed)
			caret -= clamp(p.caret - start, 0, removed)
		}
		if start == last {
			strings.write_string(out, text[start + removed:])
			break
		}
		strings.write_string(out, text[start + removed:end + 1])
		start = end + 1
	}
	if p.source == .Shift_Tab && strings.builder_len(out^) == len(text) {
		return {kind = .Refuse}
	}
	return {kind = .Replace, text = strings.to_string(out^), anchor = anchor, caret = caret, has_selection = anchor != caret}
}
