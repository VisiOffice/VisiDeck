package edit_bridge

import "core:encoding/json"
import "core:strconv"
import "core:strings"
import "dagda:dagda"
import deck "../deck"

// Text hyperlinks (#24). Titles, bodies, further placeholders, text boxes
// and the text of rectangles and ellipses advertise set_link; each edit
// is one undo step. text_links reads a field's links for an agent.
//
//   set_link  "start,end,url": a UTF-8 byte range of the text, then the
//             URL to link it to, taken as written (it must have a
//             scheme). An empty URL removes every link in the range. At a
//             caret (start == end) it acts on the link around it: a URL
//             retargets that link and "" removes it.
//
// Any scheme is stored, as .pptx files carry them, but only http, https
// and mailto links are ever opened (deck.link_opens).
EDIT_SET_LINK :: "set_link"

link_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, argument: string, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	f, e := deck.resolve(d, target)
	if e != .None { return {err = e, revision = f != nil ? f.revision : 0} }
	bad := deck.Commit_Result{err = .Invalid_Position, revision = f.revision}
	arg := argument
	bounds: [2]int
	for &dst in bounds {
		token, sep, tail := strings.partition(arg, ",")
		n: int
		v, ok := strconv.parse_int(token, 10, &n)
		if sep == "" || !ok || n != len(token) { return bad }
		dst = v
		arg = tail
	}
	return deck.set_link(d, target, bounds[0], bounds[1], arg, actor, apply)
}

// text_links writes a text field's links as JSON, in order:
// [{"start":0,"end":4,"url":"https://…","opens":true}], byte offsets into
// its text. "opens" says whether VisiDeck would open the link. The caller
// frees the string.
text_links :: proc(d: ^deck.Deck, id: dagda.Object_Id, allocator := context.allocator) -> (text: string, ok: bool) {
	_, f := deck.text_field_by_id(d, id)
	if f == nil { return "", false }
	spans := make([dynamic]deck.Link_Span, context.temp_allocator)
	deck.text_links(f.format, &spans)
	b := strings.builder_make(allocator)
	strings.write_byte(&b, '[')
	for span, i in spans {
		if i > 0 { strings.write_byte(&b, ',') }
		quoted, err := json.marshal(span.url, allocator = context.temp_allocator)
		if err != nil { strings.builder_destroy(&b); return "", false }
		strings.write_string(&b, `{"start":`)
		strings.write_int(&b, span.start)
		strings.write_string(&b, `,"end":`)
		strings.write_int(&b, span.end)
		strings.write_string(&b, `,"url":`)
		strings.write_string(&b, string(quoted))
		strings.write_string(&b, deck.link_opens(span.url) ? `,"opens":true}` : `,"opens":false}`)
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b), true
}
