package edit_bridge

import "core:encoding/json"
import "core:fmt"
import "dagda:dagda"
import deck "../deck"

// Alt text (#28). Pictures advertise set_alt_text and set_decorative; each
// is one undo step. picture_alt reads a picture's alt text for an agent.
//
//   set_alt_text    the description ("" removes it); a decorative picture
//                   becomes described.
//   set_decorative  "true" marks the picture decorative, clearing its
//                   description; "false" unmarks it.
EDIT_SET_ALT_TEXT :: "set_alt_text"
EDIT_SET_DECORATIVE :: "set_decorative"

is_alt_edit :: proc(edit: string) -> bool {
	return edit == EDIT_SET_ALT_TEXT || edit == EDIT_SET_DECORATIVE
}

alt_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, edit, arg: string, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	_, sh, _ := deck.find_shape(d, target.id)
	if sh == nil || sh.kind != .Picture { return {err = .Unknown_Object} }
	if sh.revision != target.base_revision { return {err = .Stale_Revision, revision = sh.revision} }
	text, decorative := string(sh.alt_text), sh.decorative
	if edit == EDIT_SET_ALT_TEXT {
		if !deck.valid_alt_text(arg) { return {err = .Invalid_Text, revision = sh.revision} }
		text, decorative = arg, false
	} else {
		switch arg {
		case "true", "1":  text, decorative = "", true
		case "false", "0": decorative = false
		case: return {err = .Invalid_Position, revision = sh.revision}
		}
	}
	if !apply { return {revision = sh.revision} }
	return deck.set_picture_alt(d, target, text, decorative, actor)
}

// picture_alt writes a picture's alt text as JSON:
// {"alt_text":"…","decorative":false}. The caller frees the string.
picture_alt :: proc(d: ^deck.Deck, id: dagda.Object_Id, allocator := context.allocator) -> (text: string, ok: bool) {
	_, sh, _ := deck.find_shape(d, id)
	if sh == nil || sh.kind != .Picture { return "", false }
	quoted, err := json.marshal(string(sh.alt_text), allocator = context.temp_allocator)
	if err != nil { return "", false }
	return fmt.aprintf(`{{"alt_text":%s,"decorative":%v}}`, string(quoted), sh.decorative, allocator = allocator), true
}
