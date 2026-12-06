package edit_bridge

import "core:strconv"
import "core:strings"
import "dagda:dagda"
import deck "../deck"

CHAR_STYLE :: "set_character_style"
PARA_ALIGN :: "set_paragraph_alignment"

// UTF-8 byte range followed by bold|italic|underline,on|off or left|center|right.
format_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, edit, argument: string, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	f, e := deck.resolve(d, target)
	if e != .None { return {err = e, revision = f != nil ? f.revision : 0} }
	bad := deck.Commit_Result{err = .Invalid_Position, revision = f.revision}
	arg := argument
	op: deck.Format_Edit
	for dst in ([2]^int{&op.start, &op.end}) {
		token, sep, tail := strings.partition(arg, ",")
		n: int
		v, ok := strconv.parse_int(token, 10, &n)
		if sep == "" || !ok || n != len(token) { return bad }
		dst^ = v
		arg = tail
	}
	if edit == CHAR_STYLE {
		name, _, state := strings.partition(arg, ",")
		switch name {
		case "bold":      op.bit = deck.BOLD
		case "italic":    op.bit = deck.ITALIC
		case "underline": op.bit = deck.UNDERLINE
		case:             return bad
		}
		if state != "on" && state != "off" { return bad }
		op.enabled = state == "on"
	} else {
		switch arg {
		case "left":   op.align = .Left
		case "center": op.align = .Center
		case "right":  op.align = .Right
		case:          return bad
		}
	}
	return deck.edit_format(d, target, op, actor, apply)
}
