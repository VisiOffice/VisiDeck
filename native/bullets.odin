package main

import "core:math"
import "core:strings"
import "core:unicode/utf8"
import "dagda:dagda/sdlhost"

// A bullet is plain paragraph syntax. Each pair of initial ASCII spaces
// adds one level. All offsets refer to bytes in the original document.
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

Bullet_Layout :: struct {
	font: sdlhost.Font,
	text: strings.Builder,
}

bullet_layout_destroy :: proc(layout: ^Bullet_Layout) {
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

write_bullet :: proc(layout: ^Bullet_Layout, text: string, level: int, width: f32) {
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
		strings.write_string(b, remaining[:end])
		remaining = strings.trim_left(remaining[end:], " ")
		if len(remaining) > 0 {
			strings.write_byte(b, '\n')
			write_bullet_spaces(b, indent + hanging)
			line_width = available - f32(hanging) * space
		}
	}
}

// Only the rendered label receives soft breaks and markers. Borrow plain
// bodies directly, and keep formatted text alive until the next frame.
bullet_label :: proc(layout: ^Bullet_Layout, source: string, bounds_width: f32) -> string {
	strings.builder_reset(&layout.text)
	formatted := false
	start := 0
	for start < len(source) {
		end := start
		for end < len(source) && source[end] != '\n' && source[end] != '\r' {
			end += 1
		}
		line := source[start:end]
		level, at, bullet := bullet_prefix(line)
		if bullet {
			if !formatted {
				if !layout.font.loaded && !sdlhost.font_init(&layout.font) {
					return source
				}
				strings.write_string(&layout.text, source[:start])
				formatted = true
			}
			write_bullet(layout, line[at:], level, bounds_width - 32)
		} else if formatted {
			strings.write_string(&layout.text, line)
		}
		start = end
		if start < len(source) {
			start += 1
			if source[end] == '\r' && start < len(source) && source[start] == '\n' {
				start += 1
			}
			if formatted {
				strings.write_string(&layout.text, source[end:start])
			}
		}
	}
	if !formatted {
		return source
	}
	// Dagda centres labels with no hard break. A final empty display line
	// also top-aligns a one-item list, without changing its document text.
	if !strings.contains_any(strings.to_string(layout.text), "\r\n") {
		strings.write_byte(&layout.text, '\n')
	}
	return strings.to_string(layout.text)
}
