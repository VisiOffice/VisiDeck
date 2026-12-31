package edit_bridge

import "core:strconv"
import "core:strings"
import "dagda:dagda"
import deck "../deck"

CHAR_STYLE :: "set_character_style"
PARA_ALIGN :: "set_paragraph_alignment"

FAMILY :: "set_font_family"
SIZE :: "set_character_size"
INK :: "set_text_color"
FORMAT_EDITS :: [?]string{CHAR_STYLE,PARA_ALIGN,FAMILY,SIZE,INK}
is_format_edit :: proc(name:string) -> bool {
	for candidate in FORMAT_EDITS { if name==candidate { return true } }
	return false
}

// UTF-8 byte range followed by bold|italic|underline|strikethrough,on|off or
// left|center|right|justify.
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
		case "strikethrough": op.bit = deck.STRIKETHROUGH
		case:             return bad
		}
		if state != "on" && state != "off" { return bad }
		op.enabled = state == "on"
	} else if edit==FAMILY {
		return deck.edit_family(d,target,op.start,op.end,arg,actor,apply)
	} else if edit==SIZE {
		op.property = .Size
		if arg!="inherit" {
			size,ok := deck.parse_points(arg)
			if !ok { return bad }
			op.value.size = size
		}
	} else if edit==INK {
		op.property = .Ink
		if arg!="inherit" {
			if len(arg)!=7 || arg[0]!='#' { return bad }
			read:int
			value,ok := strconv.parse_uint(arg[1:],16,&read)
			if !ok || read!=6 { return bad }
			op.value.ink = deck.INK_PRESENT | u32(value)
		}
	} else {
		switch arg {
		case "left":   op.align = .Left
		case "center": op.align = .Center
		case "right":  op.align = .Right
		case "justify": op.align = .Justify
		case:          return bad
		}
	}
	return deck.edit_format(d, target, op, actor, apply)
}
