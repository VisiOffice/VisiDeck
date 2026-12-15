package deck

import "core:unicode/utf8"
import "dagda:dagda"

// Alt text for pictures (#28). A picture can carry a description for
// people who cannot see it, or be marked decorative so screen readers and
// tagged exports pass over it. The two are exclusive: a decorative picture
// has no description. The description is plain UTF-8; line breaks and
// tabs are kept, other control characters are refused.
MAX_ALT_TEXT_BYTES :: 4000

// Non-critical Ext_Block sub-tag of a picture Shape for its alt text (#28).
// Payload: flags: u8 (bit 0 decorative, other bits zero), then the
// description's UTF-8 bytes to the end of the payload.
EXT_SUBTAG_PICTURE_ALT :: u8(0x08)
PICTURE_ALT_DECORATIVE :: u8(0x01)

// valid_alt_text says whether text can be a picture's description.
valid_alt_text :: proc(text: string) -> bool {
	if len(text) > MAX_ALT_TEXT_BYTES || !utf8.valid_string(text) { return false }
	for c in text {
		if (c < 0x20 && c != '\n' && c != '\t') || c == 0x7F || c == 0xFFFE || c == 0xFFFF { return false }
	}
	return true
}

// valid_picture_alt checks a shape's alt text fields: only pictures carry
// them, and a decorative picture has no description.
valid_picture_alt :: proc(s: Shape) -> bool {
	if len(s.alt_text) == 0 && !s.decorative { return true }
	if s.kind != .Picture { return false }
	if s.decorative && len(s.alt_text) > 0 { return false }
	return valid_alt_text(string(s.alt_text))
}

// picture_alt_ext_size is the bytes the PICTURE_ALT entry adds to a
// shape's Ext_Block, 0 when the picture has no alt text and is not
// decorative (so such decks save as before).
picture_alt_ext_size :: proc(s: ^Shape) -> u64 {
	if len(s.alt_text) == 0 && !s.decorative { return 0 }
	return 3 + 1 + u64(len(s.alt_text))
}

// write_picture_alt_ext writes the PICTURE_ALT entry at p.
write_picture_alt_ext :: proc(dst: []u8, p: int, s: ^Shape) -> int {
	if len(s.alt_text) == 0 && !s.decorative { return p }
	at := p
	dst[at] = EXT_SUBTAG_PICTURE_ALT
	at = put_u16(dst, at + 1, u16(1 + len(s.alt_text)))
	dst[at] = s.decorative ? PICTURE_ALT_DECORATIVE : 0
	at += 1
	return at + copy(dst[at:], s.alt_text)
}

// Picture_Alt_Read is a PICTURE_ALT payload as read, its text borrowed
// from the file's bytes.
Picture_Alt_Read :: struct {
	seen:       bool,
	decorative: bool,
	text:       []u8,
}

// read_picture_alt_payload checks a PICTURE_ALT payload.
read_picture_alt_payload :: proc(out: ^Picture_Alt_Read, payload: []u8) -> Codec_Error {
	if out.seen || len(payload) == 0 { return .Corrupt }
	flags := payload[0]
	if flags & ~PICTURE_ALT_DECORATIVE != 0 { return .Corrupt }
	text := payload[1:]
	decorative := flags & PICTURE_ALT_DECORATIVE != 0
	// Written only when there is something to say; a decorative picture
	// has no description.
	if (!decorative && len(text) == 0) || (decorative && len(text) > 0) { return .Corrupt }
	if !utf8.valid_string(string(text)) { return .Invalid_Text }
	if !valid_alt_text(string(text)) { return .Corrupt }
	out^ = {seen = true, decorative = decorative, text = text}
	return .None
}

// set_picture_alt gives a picture a description, or marks it decorative
// (clearing any description), in one undo step. An empty description that
// is not decorative removes the alt text. Locked pictures accept alt text:
// a lock keeps an object where it is, not what it says.
set_picture_alt :: proc(d: ^Deck, target: dagda.Action_Target, text: string, decorative: bool, actor: Actor) -> Commit_Result {
	_, sh, index := find_shape(d, target.id)
	if sh == nil || sh.kind != .Picture { return {err = .Unknown_Object} }
	if sh.revision != target.base_revision { return {err = .Stale_Revision, revision = sh.revision} }
	t := decorative ? "" : text
	if !valid_alt_text(t) { return {err = .Invalid_Text, revision = sh.revision} }
	if sh.decorative == decorative && string(sh.alt_text) == t { return {revision = sh.revision} }
	next := sh^
	next.alt_text = transmute([]u8)t
	next.decorative = decorative
	return modify_shape(d, target, next, index, actor)
}

// picture_alt_text is a picture's description, "" when it has none or is
// decorative.
picture_alt_text :: proc(sh: Shape) -> string {
	if sh.kind != .Picture || sh.decorative { return "" }
	return string(sh.alt_text)
}
