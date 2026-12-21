// Clipboard paste rules: Paste as Plain Text (Ctrl+Shift+V / Edit > Paste as
// Plain Text) and ordinary Paste (Ctrl+V / Edit > Paste) with text/html
// sanitization when external rich text is present alongside text/plain.
package main

import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

MIME_TEXT_HTML :: "text/html"

field_is_multiline :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	if id == 0 { return false }
	for m in w.multiline {
		if m == id { return true }
	}
	return false
}

// paste_plain_text runs Paste as Plain Text on the focused text field.
// Both Ctrl+Shift+V and Edit > Paste as Plain Text enter here, so keyboard
// and menu paths are identical.
paste_plain_text :: proc(w: ^Window) -> bool {
	state := sdlhost.current_text_command_state()
	if !state.has_field || state.composing || !state.has_clipboard {
		return false
	}
	w.format.paste_plain = true
	defer w.format.paste_plain = false
	before_rev := w.doc.revision
	ok := sdlhost.invoke_text_command(.Paste)
	if w.doc.revision != before_rev {
		w.format.typing = nil
		w.appearance.pending_family = nil
	}
	return ok
}

// paste_before_commit intercepts Dagda's .Paste proposal for both ordinary
// Paste and Paste as Plain Text.
paste_before_commit :: proc(w: ^Window, p: sdlhost.Text_Edit_Proposal) -> sdlhost.Text_Edit_Decision {
	if w.format.paste_plain {
		return paste_before_commit_with_html(w, p, "", false)
	}
	if sdlhost.has_clipboard_data(MIME_TEXT_HTML) {
		if html_bytes, ok := sdlhost.clipboard_data(MIME_TEXT_HTML); ok {
			defer delete(html_bytes)
			return paste_before_commit_with_html(w, p, string(html_bytes), true)
		}
	}
	return paste_before_commit_with_html(w, p, "", false)
}

paste_before_commit_with_html :: proc(w: ^Window, p: sdlhost.Text_Edit_Proposal, html: string, has_html: bool) -> sdlhost.Text_Edit_Decision {
	if w.format.paste_plain {
		// Strip all character formatting: ignore external text/html and do not
		// inherit surrounding or pending typing styles at the insertion point.
		w.format.pending_family = nil
		w.format.pending = {start = p.range_start, end = p.range_end, style = deck.Character{}}
		return {kind = .Accept}
	}
	if has_html && w.format.paste_buf != nil && w.format.pending_runs != nil {
		multiline := field_is_multiline(w, p.field_id)
		if parse_html_paste(html, multiline, w.format.paste_buf, w.format.pending_runs) {
			inserted := strings.to_string(w.format.paste_buf^)
			out := &w.bullet_edit_text
			strings.builder_reset(out)
			strings.write_string(out, p.current_text[:p.range_start])
			strings.write_string(out, inserted)
			caret := strings.builder_len(out^)
			strings.write_string(out, p.current_text[p.range_end:])
			w.format.pending_family = nil
			w.format.pending = {
				start = p.range_start,
				end   = p.range_end,
				style = deck.Character{},
				runs  = w.format.pending_runs^[:],
			}
			return {kind = .Replace, text = strings.to_string(out^), caret = caret}
		}
		clear(w.format.pending_runs)
	}
	return {kind = .Accept}
}

@(private = "file")
Html_Frame :: struct {
	tag:       [16]u8,
	tag_len:   u8,
	prev_bits: u8,
	in_pre:    bool,
	in_ul:     bool,
}

@(private = "file")
html_ascii_lower :: proc(c: u8) -> u8 {
	return (c >= 'A' && c <= 'Z') ? (c + ('a' - 'A')) : c
}

@(private = "file")
html_is_space :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f'
}

@(private = "file")
html_eq_ci :: proc(a, b: string) -> bool {
	if len(a) != len(b) { return false }
	for i in 0 ..< len(a) {
		if html_ascii_lower(a[i]) != html_ascii_lower(b[i]) { return false }
	}
	return true
}

@(private = "file")
html_is_skip_tag :: proc(name: string) -> bool {
	switch name {
	case "head", "style", "script", "title", "noscript", "template", "svg":
		return true
	}
	return false
}

@(private = "file")
html_is_void_tag :: proc(name: string) -> bool {
	switch name {
	case "br", "hr", "img", "meta", "link", "input", "wbr", "area", "base", "col", "embed", "param", "source", "track":
		return true
	}
	return false
}

@(private = "file")
html_is_block_tag :: proc(name: string) -> bool {
	switch name {
	case "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "tr", "blockquote", "pre", "section", "article", "header", "footer", "hr", "ul", "ol", "table":
		return true
	}
	return false
}

@(private = "file")
html_trim_ascii :: proc(s: string) -> string {
	lo, hi := 0, len(s)
	for lo < hi && html_is_space(s[lo]) { lo += 1 }
	for hi > lo && html_is_space(s[hi - 1]) { hi -= 1 }
	return s[lo:hi]
}

// Parse inline CSS style="" declarations for bold, italic, underline and
// strikethrough only.
// Font family, size, colour, background and layout declarations are dropped.
@(private = "file")
html_apply_inline_style :: proc(style_attr: string, bits: ^u8) {
	rest := style_attr
	for len(rest) > 0 {
		decl := rest
		if semi := strings.index_byte(rest, ';'); semi >= 0 {
			decl = rest[:semi]
			rest = rest[semi + 1:]
		} else {
			rest = ""
		}
		colon := strings.index_byte(decl, ':')
		if colon <= 0 { continue }
		prop := html_trim_ascii(decl[:colon])
		val := html_trim_ascii(decl[colon + 1:])
		if bang := strings.index(val, "!important"); bang >= 0 {
			val = html_trim_ascii(val[:bang])
		}
		if html_eq_ci(prop, "font-weight") {
			if html_eq_ci(val, "bold") || html_eq_ci(val, "bolder") {
				bits^ |= deck.BOLD
			} else if html_eq_ci(val, "normal") || html_eq_ci(val, "lighter") {
				bits^ &~= deck.BOLD
			} else if n, ok := strconv.parse_int(val); ok {
				if n >= 600 { bits^ |= deck.BOLD } else { bits^ &~= deck.BOLD }
			}
		} else if html_eq_ci(prop, "font-style") {
			if html_eq_ci(val, "italic") || html_eq_ci(val, "oblique") {
				bits^ |= deck.ITALIC
			} else if html_eq_ci(val, "normal") {
				bits^ &~= deck.ITALIC
			}
		} else if html_eq_ci(prop, "text-decoration") || html_eq_ci(prop, "text-decoration-line") {
			saw_underline, saw_strike, saw_none := false, false, false
			rem := val
			for len(rem) > 0 {
				i := 0
				for i < len(rem) && !html_is_space(rem[i]) { i += 1 }
				tok := rem[:i]
				if html_eq_ci(tok, "underline") { saw_underline = true }
				if html_eq_ci(tok, "line-through") { saw_strike = true }
				if html_eq_ci(tok, "none") { saw_none = true }
				for i < len(rem) && html_is_space(rem[i]) { i += 1 }
				rem = rem[i:]
			}
			if saw_underline || saw_strike {
				if saw_underline { bits^ |= deck.UNDERLINE }
				if saw_strike { bits^ |= deck.STRIKETHROUGH }
			} else if saw_none {
				bits^ &~= deck.UNDERLINE | deck.STRIKETHROUGH
			}
		}
	}
}

@(private = "file")
html_extract_style_attr :: proc(attrs: string) -> string {
	i := 0
	for i < len(attrs) {
		for i < len(attrs) && (html_is_space(attrs[i]) || attrs[i] == '/') { i += 1 }
		name_start := i
		for i < len(attrs) && !html_is_space(attrs[i]) && attrs[i] != '=' && attrs[i] != '/' { i += 1 }
		name := attrs[name_start:i]
		for i < len(attrs) && html_is_space(attrs[i]) { i += 1 }
		val := ""
		if i < len(attrs) && attrs[i] == '=' {
			i += 1
			for i < len(attrs) && html_is_space(attrs[i]) { i += 1 }
			if i < len(attrs) && (attrs[i] == '"' || attrs[i] == '\'') {
				q := attrs[i]
				i += 1
				val_start := i
				for i < len(attrs) && attrs[i] != q { i += 1 }
				val = attrs[val_start:i]
				if i < len(attrs) { i += 1 }
			} else {
				val_start := i
				for i < len(attrs) && !html_is_space(attrs[i]) { i += 1 }
				val = attrs[val_start:i]
			}
		}
		if html_eq_ci(name, "style") {
			return val
		}
	}
	return ""
}

@(private = "file")
html_decode_entity :: proc(s: string, out: ^[4]u8) -> (n: int, consumed: int) {
	// s starts at '&'
	semi := -1
	limit := min(len(s), 16)
	for i in 1 ..< limit {
		if s[i] == ';' { semi = i; break }
		if s[i] == '&' || s[i] == '<' || html_is_space(s[i]) { break }
	}
	if semi <= 1 { return 0, 0 }
	ent := s[1:semi]
	r: rune = -1
	if ent[0] == '#' {
		code: int
		ok: bool
		if len(ent) >= 2 && (ent[1] == 'x' || ent[1] == 'X') {
			code, ok = strconv.parse_int(ent[2:], 16)
		} else {
			code, ok = strconv.parse_int(ent[1:], 10)
		}
		if ok && code > 0 && code <= 0x10FFFF && !(code >= 0xD800 && code <= 0xDFFF) {
			r = rune(code)
		}
	} else {
		switch ent {
		case "amp":    r = '&'
		case "lt":     r = '<'
		case "gt":     r = '>'
		case "quot":   r = '"'
		case "apos":   r = '\''
		case "nbsp":   r = ' '
		case "ndash":  r = '\u2013'
		case "mdash":  r = '\u2014'
		case "hellip": r = '\u2026'
		case "lsquo":  r = '\u2018'
		case "rsquo":  r = '\u2019'
		case "ldquo":  r = '\u201C'
		case "rdquo":  r = '\u201D'
		case "bull":   r = '\u2022'
		}
	}
	if r < 0 { return 0, 0 }
	if r == '\u00A0' { r = ' ' }
	buf, width := utf8.encode_rune(r)
	out^ = buf
	return width, semi + 1
}

@(private = "file")
html_append_run :: proc(runs: ^[dynamic]deck.Run, start, end: int, bits: u8) {
	if bits == 0 || end <= start { return }
	style := deck.Character{bits = bits, bits_mask = bits}
	if len(runs) > 0 {
		last := &runs[len(runs) - 1]
		if last.end == start && last.style == style {
			last.end = end
			return
		}
	}
	append(runs, deck.Run{start = start, end = end, style = style})
}

// parse_html_paste converts an HTML clipboard fragment into sanitized text
// and bold/italic/underline/strikethrough runs. Keeps bold, italic,
// underline, strikethrough, line breaks (in multiline fields), and
// unordered list markers ("- "). Drops font families, sizes, colours,
// links, images, styles, scripts and layout markup.
// Tabs become two spaces. Returns false if html is invalid UTF-8 or empty.
parse_html_paste :: proc(html: string, multiline: bool, out_text: ^strings.Builder, out_runs: ^[dynamic]deck.Run) -> bool {
	strings.builder_reset(out_text)
	clear(out_runs)
	if len(html) == 0 || !utf8.valid_string(html) {
		return false
	}
	src := html
	if len(src) >= 3 && src[0] == 0xEF && src[1] == 0xBB && src[2] == 0xBF {
		src = src[3:]
	}
	// Honour Chromium/Windows CF_HTML fragment markers when both are present.
	START_FRAG :: "<!--StartFragment-->"
	END_FRAG :: "<!--EndFragment-->"
	if s := strings.index(src, START_FRAG); s >= 0 {
		rest := src[s + len(START_FRAG):]
		if e := strings.index(rest, END_FRAG); e >= 0 {
			src = rest[:e]
		}
	}

	stack: [64]Html_Frame
	depth := 0
	skip_depth := 0
	bits: u8 = 0
	in_pre := false
	in_ul := false

	at_line_start := true
	pending_space := false
	pending_space_bits: u8 = 0
	pending_break := false
	pending_bullet := false

	emit_bytes :: proc(
		out_text: ^strings.Builder,
		out_runs: ^[dynamic]deck.Run,
		data: string,
		style_bits: u8,
		multiline: bool,
		at_line_start: ^bool,
		pending_space: ^bool,
		pending_space_bits: ^u8,
		pending_break: ^bool,
		pending_bullet: ^bool,
	) {
		if len(data) == 0 { return }
		if pending_break^ && strings.builder_len(out_text^) > 0 {
			if multiline {
				strings.write_byte(out_text, '\n')
				at_line_start^ = true
				pending_space^ = false
			} else if !at_line_start^ {
				pending_space^ = true
				pending_space_bits^ = 0
			}
		}
		pending_break^ = false
		if pending_bullet^ {
			if multiline {
				strings.write_string(out_text, "- ")
				at_line_start^ = false
				pending_space^ = false
			}
			pending_bullet^ = false
		} else if pending_space^ && !at_line_start^ {
			s0 := strings.builder_len(out_text^)
			strings.write_byte(out_text, ' ')
			html_append_run(out_runs, s0, s0 + 1, pending_space_bits^)
			pending_space^ = false
		}
		start := strings.builder_len(out_text^)
		strings.write_string(out_text, data)
		html_append_run(out_runs, start, strings.builder_len(out_text^), style_bits)
		at_line_start^ = false
	}

	i := 0
	for i < len(src) {
		if src[i] == '<' {
			// Comment, DOCTYPE, or processing instruction.
			if i + 4 <= len(src) && src[i:i + 4] == "<!--" {
				if end := strings.index(src[i + 4:], "-->"); end >= 0 {
					i = i + 4 + end + 3
				} else {
					break
				}
				continue
			}
			if i + 2 <= len(src) && (src[i + 1] == '!' || src[i + 1] == '?') {
				if end := strings.index_byte(src[i + 2:], '>'); end >= 0 {
					i = i + 2 + end + 1
				} else {
					break
				}
				continue
			}
			// Scan tag end respecting single/double quoted attribute values.
			j := i + 1
			quote: u8 = 0
			for j < len(src) {
				c := src[j]
				if quote != 0 {
					if c == quote { quote = 0 }
				} else if c == '"' || c == '\'' {
					quote = c
				} else if c == '>' {
					break
				}
				j += 1
			}
			if j >= len(src) { break }
			raw := html_trim_ascii(src[i + 1:j])
			i = j + 1
			if len(raw) == 0 { continue }

			closing := raw[0] == '/'
			if closing { raw = html_trim_ascii(raw[1:]) }
			self_closing := !closing && len(raw) > 0 && raw[len(raw) - 1] == '/'
			if self_closing { raw = html_trim_ascii(raw[:len(raw) - 1]) }

			k := 0
			for k < len(raw) && !html_is_space(raw[k]) && raw[k] != '/' { k += 1 }
			name_buf: [16]u8
			name_len := min(k, len(name_buf))
			for idx in 0 ..< name_len {
				name_buf[idx] = html_ascii_lower(raw[idx])
			}
			name := string(name_buf[:name_len])
			attrs := k < len(raw) ? raw[k:] : ""

			if html_is_skip_tag(name) {
				if closing {
					if skip_depth > 0 { skip_depth -= 1 }
				} else if !self_closing {
					skip_depth += 1
				}
				continue
			}
			if skip_depth > 0 { continue }

			if closing {
				if html_is_block_tag(name) && strings.builder_len(out_text^) > 0 {
					pending_break = true
					pending_space = false
				}
				// Unwind stack down to matching open tag when present.
				match := -1
				for s := depth - 1; s >= 0; s -= 1 {
					if string(stack[s].tag[:stack[s].tag_len]) == name {
						match = s
						break
					}
				}
				if match >= 0 {
					bits = stack[match].prev_bits
					in_pre = stack[match].in_pre
					in_ul = stack[match].in_ul
					depth = match
				}
				continue
			}

			// Opening tag.
			if name == "br" {
				if multiline {
					if pending_break && strings.builder_len(out_text^) > 0 {
						strings.write_byte(out_text, '\n')
						pending_break = false
					}
					if strings.builder_len(out_text^) > 0 {
						strings.write_byte(out_text, '\n')
						at_line_start = true
					}
					pending_space = false
				} else if !at_line_start {
					pending_space = true
					pending_space_bits = 0
				}
				continue
			}
			if html_is_block_tag(name) {
				if strings.builder_len(out_text^) > 0 {
					pending_break = true
					pending_space = false
				}
				if name == "li" && in_ul && multiline {
					pending_bullet = true
				}
			} else if (name == "td" || name == "th") && !at_line_start && !pending_break {
				pending_space = true
				pending_space_bits = 0
			}

			if self_closing || html_is_void_tag(name) {
				continue
			}

			prev_bits, prev_pre, prev_ul := bits, in_pre, in_ul
			switch name {
			case "b", "strong": bits |= deck.BOLD
			case "i", "em":     bits |= deck.ITALIC
			case "u", "ins":    bits |= deck.UNDERLINE
			case "s", "strike", "del": bits |= deck.STRIKETHROUGH
			case "pre":         in_pre = true
			case "ul":          in_ul = true
			case "ol":          in_ul = false
			}
			if style_attr := html_extract_style_attr(attrs); len(style_attr) > 0 {
				html_apply_inline_style(style_attr, &bits)
			}
			if depth < len(stack) {
				frame := &stack[depth]
				frame.tag = name_buf
				frame.tag_len = u8(name_len)
				frame.prev_bits = prev_bits
				frame.in_pre = prev_pre
				frame.in_ul = prev_ul
				depth += 1
			}
			continue
		}

		if skip_depth > 0 {
			i += 1
			continue
		}

		if src[i] == '&' {
			ent_buf: [4]u8
			if n, consumed := html_decode_entity(src[i:], &ent_buf); consumed > 0 {
				i += consumed
				chunk := string(ent_buf[:n])
				if n == 1 && html_is_space(ent_buf[0]) && !in_pre {
					if !at_line_start && !pending_break && !pending_space {
						pending_space = true
						pending_space_bits = bits
					}
				} else if n == 1 && ent_buf[0] == '\t' {
					emit_bytes(out_text, out_runs, "  ", bits, multiline, &at_line_start, &pending_space, &pending_space_bits, &pending_break, &pending_bullet)
				} else if n == 1 && (ent_buf[0] == '\n' || ent_buf[0] == '\r') {
					if multiline {
						if strings.builder_len(out_text^) > 0 {
							strings.write_byte(out_text, '\n')
							at_line_start = true
						}
					} else if !at_line_start {
						pending_space = true
						pending_space_bits = 0
					}
				} else {
					emit_bytes(out_text, out_runs, chunk, bits, multiline, &at_line_start, &pending_space, &pending_space_bits, &pending_break, &pending_bullet)
				}
				continue
			}
		}

		if in_pre {
			if src[i] == '\r' {
				if i + 1 < len(src) && src[i + 1] == '\n' { i += 1 }
				i += 1
				if multiline {
					strings.write_byte(out_text, '\n')
					at_line_start = true
				} else if !at_line_start {
					pending_space = true
					pending_space_bits = 0
				}
				continue
			}
			if src[i] == '\n' {
				i += 1
				if multiline {
					strings.write_byte(out_text, '\n')
					at_line_start = true
				} else if !at_line_start {
					pending_space = true
					pending_space_bits = 0
				}
				continue
			}
			if src[i] == '\t' {
				i += 1
				emit_bytes(out_text, out_runs, "  ", bits, multiline, &at_line_start, &pending_space, &pending_space_bits, &pending_break, &pending_bullet)
				continue
			}
			start := i
			for i < len(src) && src[i] != '<' && src[i] != '&' && src[i] != '\r' && src[i] != '\n' && src[i] != '\t' {
				i += 1
			}
			emit_bytes(out_text, out_runs, src[start:i], bits, multiline, &at_line_start, &pending_space, &pending_space_bits, &pending_break, &pending_bullet)
			continue
		}

		if html_is_space(src[i]) {
			for i < len(src) && html_is_space(src[i]) { i += 1 }
			if !at_line_start && !pending_break && !pending_space {
				pending_space = true
				pending_space_bits = bits
			}
			continue
		}

		start := i
		for i < len(src) && src[i] != '<' && src[i] != '&' && !html_is_space(src[i]) {
			i += 1
		}
		if i == start {
			// Standalone '&' that was not a recognized entity.
			i += 1
		}
		emit_bytes(out_text, out_runs, src[start:i], bits, multiline, &at_line_start, &pending_space, &pending_space_bits, &pending_break, &pending_bullet)
	}

	return strings.builder_len(out_text^) > 0
}
