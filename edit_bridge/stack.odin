package edit_bridge

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:strings"
import "dagda:dagda"
import deck "../deck"

// Stacks (#86). Every group advertises four more edits, each one undo step
// for the agent, with the group's revision as its target revision:
//
//   set_stack        {"direction":"row"|"column"|"none", "gap":pt,
//                    "padding":pt, "align":"start"|"center"|"end",
//                    "hug_width":bool, "hug_height":bool}
//                    Keys left out keep the stack's value; a group that is
//                    not yet a stack starts with no gap or padding, start
//                    alignment, and hugging both ways. "none" ends the stack.
//   set_stack_child  {"object":"name or id", "width":s, "height":s} with s
//                    "auto", "fixed", "hug" or "fill"; left out keeps it.
//   stack_move       {"object":"name or id", "to":n}: the child's place
//                    among the stack's shown children, 0 first.
//   add_to_group     {"objects":["name or id", …], "at":n}: moves objects
//                    or groups on the slide into the group, at its end, or
//                    at place n among its shown children (one step each).
//
// Give IDs as strings: JSON numbers cannot hold every ID exactly.
// A stack lays its children out itself: an agent adding a fourth card to a
// row of three adds it to the group and the row spaces it like the others.
// stack_settings reads a group's settings and its children's rectangles.
EDIT_SET_STACK :: "set_stack"
EDIT_SET_STACK_CHILD :: "set_stack_child"
EDIT_STACK_MOVE :: "stack_move"
EDIT_ADD_TO_GROUP :: "add_to_group"

is_stack_edit :: proc(edit: string) -> bool {
	return edit == EDIT_SET_STACK || edit == EDIT_SET_STACK_CHILD || edit == EDIT_STACK_MOVE || edit == EDIT_ADD_TO_GROUP
}

@(private = "file")
size_named :: proc(v: json.Value) -> (deck.Stack_Size, bool) {
	text, ok := v.(json.String)
	if !ok { return .Auto, false }
	switch text {
	case "auto":  return .Auto, true
	case "fixed": return .Fixed, true
	case "hug":   return .Hug, true
	case "fill":  return .Fill, true
	}
	return .Auto, false
}

@(private = "file")
points_value :: proc(v: json.Value) -> (i32, bool) {
	pt: f64
	#partial switch x in v {
	case json.Integer: pt = f64(x)
	case json.Float:   pt = x
	case: return 0, false
	}
	if !(pt >= 0 && pt <= f64(deck.MAX_STACK_SPACING) / deck.EMU_PER_POINT) { return 0, false }
	return i32(math.round(pt * deck.EMU_PER_POINT)), true
}

// whole_value reads a whole number, which the JSON parser gives as a float.
@(private = "file")
whole_value :: proc(v: json.Value) -> (int, bool) {
	#partial switch x in v {
	case json.Integer: return int(x), x >= 0
	case json.Float:
		if x >= 0 && x <= 1e9 && x == math.floor(x) { return int(x), true }
	}
	return 0, false
}

@(private = "file")
object_named :: proc(s: ^deck.Slide, v: json.Value) -> dagda.Object_Id {
	if text, ok := v.(json.String); ok { return deck.find_named(s, text) }
	if n, ok := whole_value(v); ok { return deck.find_named(s, fmt.tprint(n)) }
	return 0
}

// parse_stack reads set_stack's argument over the settings st has now.
parse_stack :: proc(arg: string, current: deck.Stack_Layout) -> (st: deck.Stack_Layout, ok: bool) {
	parsed, err := json.parse_string(arg, allocator = context.temp_allocator)
	if err != .None { return }
	obj, is_obj := parsed.(json.Object)
	if !is_obj { return }
	st = current
	if st.direction == .None { st = {hug_width = true, hug_height = true} }
	for key, v in obj {
		switch key {
		case "direction":
			text, _ := v.(json.String)
			switch text {
			case "row":    st.direction = .Row
			case "column": st.direction = .Column
			case "none":   return {}, true
			case: return
			}
		case "align":
			text, _ := v.(json.String)
			switch text {
			case "start":  st.align = .Start
			case "center", "centre": st.align = .Center
			case "end":    st.align = .End
			case: return
			}
		case "gap":     st.gap = points_value(v) or_return
		case "padding": st.padding = points_value(v) or_return
		case "hug_width":
			b, is_bool := v.(json.Boolean)
			if !is_bool { return }
			st.hug_width = b
		case "hug_height":
			b, is_bool := v.(json.Boolean)
			if !is_bool { return }
			st.hug_height = b
		case: return
		}
	}
	if st.direction == .None { return }
	return st, true
}

stack_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, edit, arg: string, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	s, g := deck.group_slide(d, target.id)
	if s == nil || !deck.is_group(s, target.id) { return {err = .Unknown_Object} }
	if g.revision != target.base_revision { return {err = .Stale_Revision, revision = g.revision} }
	bad := deck.Commit_Result{err = .Invalid_Position, revision = g.revision}
	if edit == EDIT_SET_STACK {
		st, ok := parse_stack(arg, g.stack)
		if !ok { return bad }
		return deck.set_stack(d, target, st, actor, apply)
	}
	parsed, err := json.parse_string(arg, allocator = context.temp_allocator)
	if err != .None { return bad }
	obj, is_obj := parsed.(json.Object)
	if !is_obj { return bad }
	switch edit {
	case EDIT_SET_STACK_CHILD:
		id := object_named(s, obj["object"])
		if id == 0 || deck.group_of(s, id) != g.id { return bad }
		size := deck.stack_child_size(s, id)
		if v, has := obj["width"]; has {
			w, named := size_named(v)
			if !named { return bad }
			size.width = w
		}
		if v, has := obj["height"]; has {
			h, named := size_named(v)
			if !named { return bad }
			size.height = h
		}
		res := deck.set_stack_child(d, s.id, id, size, actor, apply)
		if res.err == .None { res.revision = deck.group_by_id(s, target.id).revision }
		return res
	case EDIT_STACK_MOVE:
		id := object_named(s, obj["object"])
		to, is_int := whole_value(obj["to"])
		if id == 0 || deck.group_of(s, id) != g.id || !is_int { return bad }
		res := deck.stack_move(d, s.id, id, int(to), actor, apply)
		if res.err == .None { res.revision = deck.group_by_id(s, target.id).revision }
		return res
	case EDIT_ADD_TO_GROUP:
		list, has := obj["objects"].(json.Array)
		if !has || len(list) == 0 { return bad }
		at := -1
		if v, given := obj["at"]; given {
			n, is_int := whole_value(v)
			if !is_int { return bad }
			at = n
		}
		ids: [deck.MAX_LAYERS]dagda.Object_Id
		n := 0
		for v in list {
			id := object_named(s, v)
			if id == 0 || id == g.id || deck.group_contains(s, id, g.id) || n >= len(ids) { return bad }
			ids[n] = id
			n += 1
		}
		res := deck.Commit_Result{revision = g.revision}
		group := g.id
		for id, i in ids[:n] {
			place := 1 << 20 // at the end
			if at >= 0 { place = deck.stack_place(s, group, id, at + i) }
			res = deck.group_move(d, s.id, id, group, place, actor, apply)
			if res.err != .None { return res }
		}
		if gg := deck.group_by_id(s, group); gg != nil { res.revision = gg.revision }
		return res
	}
	return {err = .Unknown_Role, revision = g.revision}
}

// stack_settings writes a group's stack as JSON: {"direction":…,
// "align":…, "gap":pt, "padding":pt, "hug_width":…, "hug_height":…,
// "frame":[x,y,w,h], "children":[{"id":…,"name":…,"width":…,"height":…,
// "rect":[x,y,w,h]}, …]} with rectangles in EMU; direction is "none" for a
// group that is not a stack. The caller frees the string.
stack_settings :: proc(d: ^deck.Deck, group: dagda.Object_Id, allocator := context.allocator) -> (text: string, ok: bool) {
	s, g := deck.group_slide(d, group)
	if g == nil { return "", false }
	DIRS := [deck.Stack_Direction]string{.None = "none", .Row = "row", .Column = "column"}
	ALIGNS := [deck.Stack_Align]string{.Start = "start", .Center = "center", .End = "end"}
	SIZES := [deck.Stack_Size]string{.Auto = "auto", .Fixed = "fixed", .Hug = "hug", .Fill = "fill"}
	b := strings.builder_make(allocator)
	st := g.stack
	f, _ := deck.object_rect(d, s, group)
	fmt.sbprintf(&b, `{{"direction":"%s","align":"%s","gap":%v,"padding":%v,"hug_width":%v,"hug_height":%v,"frame":[%d,%d,%d,%d],"children":[`,
		DIRS[st.direction], ALIGNS[st.align], f64(st.gap) / deck.EMU_PER_POINT, f64(st.padding) / deck.EMU_PER_POINT,
		st.hug_width, st.hug_height, f.x, f.y, f.width, f.height)
	kids: [deck.MAX_LAYERS + deck.MAX_SLIDE_GROUPS]dagda.Object_Id
	n := deck.group_children(s, group, kids[:])
	for k, i in kids[:n] {
		if i > 0 { strings.write_byte(&b, ',') }
		size := deck.stack_child_size(s, k)
		r, _ := deck.object_rect(d, s, k)
		name := deck.group_by_id(s, k) != nil ? deck.group_name(s, k) : deck.object_name(s, k)
		fmt.sbprintf(&b, `{{"id":%d,"name":`, u64(k))
		json_quote(&b, name)
		fmt.sbprintf(&b, `,"width":"%s","height":"%s","hidden":%v,"rect":[%d,%d,%d,%d]}}`, SIZES[size.width], SIZES[size.height], deck.object_hidden(s, k), r.x, r.y, r.width, r.height)
	}
	strings.write_string(&b, "]}")
	return strings.to_string(b), true
}

@(private = "file")
json_quote :: proc(b: ^strings.Builder, text: string) {
	strings.write_byte(b, '"')
	for r in text {
		switch r {
		case '"':  strings.write_string(b, `\"`)
		case '\\': strings.write_string(b, `\\`)
		case:
			if r < 0x20 { fmt.sbprintf(b, `\u%04x`, int(r)) } else { strings.write_rune(b, r) }
		}
	}
	strings.write_byte(b, '"')
}
