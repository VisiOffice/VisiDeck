package deck

// The hosted editor binds an @mention to the person it names by writing
// their grant ID straight after the address, as "@ana@example.com[gr_…]"
// with 22 ID characters. The text stays plain, so the binding survives
// saving, editing and undo; comment_display_text leaves the ID out when
// the message is shown, giving "@ana@example.com".

MENTION_GRANT_ID_BYTES :: 22

// mention_grant_suffix reports how long the grant ID suffix at text[i] is,
// or 0 when there is none there.
mention_grant_suffix :: proc(text: string, i: int) -> int {
	n := len("[gr_") + MENTION_GRANT_ID_BYTES + 1
	if i + n > len(text) || text[i:i + 4] != "[gr_" || text[i + n - 1] != ']' { return 0 }
	for c in transmute([]u8)text[i + 4:i + n - 1] {
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-'
		if !ok { return 0 }
	}
	return n
}

// comment_display_text copies text into buf without the grant IDs that
// follow @mentions, and returns the copy, or text itself when it has none.
// An ID counts only straight after an address that follows an '@'.
comment_display_text :: proc(text: string, buf: []u8) -> string {
	out := 0
	copied := false
	at := -1 // where the current word's '@' is, or -1
	for i := 0; i < len(text); {
		c := text[i]
		if c == '@' && at < 0 { at = i }
		if c == ' ' || c == '\n' || c == '\t' { at = -1 }
		if c == '[' && at >= 0 && i > at + 1 {
			if n := mention_grant_suffix(text, i); n > 0 {
				if !copied {
					if i > len(buf) { return text }
					copy(buf, text[:i])
					out, copied = i, true
				}
				i += n
				at = -1
				continue
			}
		}
		if copied {
			if out >= len(buf) { return string(buf[:out]) }
			buf[out] = c
			out += 1
		}
		i += 1
	}
	return copied ? string(buf[:out]) : text
}
