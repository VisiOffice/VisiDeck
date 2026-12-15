package edit_bridge

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "dagda:dagda"
import deck "../deck"

// Groups (#85). A slide advertises group_objects; each live group
// advertises set_rect, set_object_name, set_object_hidden, ungroup,
// bring_forward, send_backward and delete_group, and the stack edits
// (stack.odin). object_tree and
// find_object read a slide's tree for an agent.
EDIT_GROUP_OBJECTS :: "group_objects"
EDIT_UNGROUP :: "ungroup"
EDIT_DELETE_GROUP :: "delete_group"
GROUP_EDITS :: [?]Shape_Edit{
	{EDIT_SET_RECT, .Rect}, {EDIT_SET_OBJECT_NAME, .Text}, {EDIT_SET_OBJECT_HIDDEN, .Text},
	{EDIT_UNGROUP, .None}, {"bring_forward", .None}, {"send_backward", .None}, {EDIT_DELETE_GROUP, .None},
	{EDIT_SET_STACK, .Text}, {EDIT_SET_STACK_CHILD, .Text}, {EDIT_STACK_MOVE, .Text}, {EDIT_ADD_TO_GROUP, .Text},
	{EDIT_SET_SIZE, .Text},
}

is_group_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, edit: string) -> bool {
	if edit == EDIT_GROUP_OBJECTS { return true }
	if edit == EDIT_SET_OBJECT_NAME || edit == EDIT_SET_OBJECT_HIDDEN || edit == EDIT_SET_RECT || edit == EDIT_SET_SIZE { return false }
	s, _ := deck.group_slide(d, target.id)
	return s != nil
}

// Group_Spec is group_objects' argument: {"name": "…", "objects": ["…", …]}.
// Each object is a decimal ID or a name (find_object's rules); name may be
// left out or empty for the next "Group N".
parse_group_spec :: proc(s: ^deck.Slide, arg: string, ids: []dagda.Object_Id) -> (name: string, n: int, ok: bool) {
	parsed, err := json.parse_string(arg, allocator = context.temp_allocator)
	if err != .None { return }
	obj, is_obj := parsed.(json.Object)
	if !is_obj { return }
	list, has_list := obj["objects"].(json.Array)
	if !has_list { return }
	if v, has := obj["name"]; has {
		text, is_text := v.(json.String)
		if !is_text { return }
		name = text
	}
	for v in list {
		key: string
		#partial switch x in v {
		case json.String: key = x
		case json.Integer: key = fmt.tprint(x)
		case: return
		}
		id := deck.find_named(s, key)
		if id == 0 || n >= len(ids) { return }
		ids[n] = id
		n += 1
	}
	return name, n, true
}

group_edit :: proc(d: ^deck.Deck, target: dagda.Action_Target, edit, arg: string, actor: deck.Actor, apply: bool) -> deck.Commit_Result {
	if edit == EDIT_GROUP_OBJECTS {
		s := deck.slide_by_id(d, deck.Slide_Id(target.id))
		if s == nil { return {err = .Unknown_Object} }
		if s.layer_revision != target.base_revision { return {err = .Stale_Revision, revision = s.layer_revision} }
		ids: [deck.MAX_LAYERS]dagda.Object_Id
		name, n, ok := parse_group_spec(s, arg, ids[:])
		if !ok { return {err = .Invalid_Position, revision = s.layer_revision} }
		_, res := deck.group_objects(d, s.id, ids[:n], actor, name, apply)
		return res
	}
	if is_stack_edit(edit) { return stack_edit(d, target, edit, arg, actor, apply) }
	s, g := deck.group_slide(d, target.id)
	if s == nil || !deck.is_group(s, target.id) { return {err = .Unknown_Object} }
	if g.revision != target.base_revision { return {err = .Stale_Revision, revision = g.revision} }
	if !apply {
		if edit != EDIT_UNGROUP && deck.group_any_locked(s, target.id) { return {err = .Object_Locked, revision = g.revision} }
		return {revision = g.revision}
	}
	ids := [1]dagda.Object_Id{target.id}
	switch edit {
	case EDIT_UNGROUP:        return deck.ungroup(d, s.id, ids[:], actor)
	case EDIT_DELETE_GROUP:   return deck.group_delete(d, s.id, ids[:], actor)
	case "bring_forward":     return deck.group_restack(d, s.id, target.id, .Forward, actor)
	case "send_backward":     return deck.group_restack(d, s.id, target.id, .Backward, actor)
	}
	return {err = .Unknown_Role, revision = g.revision}
}

// find_object returns the object or group on a slide with this name
// (ignoring case) or decimal ID; 0 when there is none.
find_object :: proc(d: ^deck.Deck, slide: deck.Slide_Id, name: string) -> dagda.Object_Id {
	return deck.find_named(deck.slide_by_id(d, slide), name)
}

// object_tree writes a slide's objects and groups front to back as JSON:
// [{"id":…,"parent":…,"depth":…,"group":bool,"kind":"…","name":"…",
// "hidden":bool,"locked":bool}, …]; parent is 0 on the slide. The caller
// frees the string.
object_tree :: proc(d: ^deck.Deck, slide: deck.Slide_Id, allocator := context.allocator) -> (text: string, ok: bool) {
	s := deck.slide_by_id(d, slide)
	if s == nil { return "", false }
	rows: [deck.MAX_LAYERS + deck.MAX_SLIDE_GROUPS]deck.Tree_Row
	n := deck.slide_tree(s, rows[:])
	b := strings.builder_make(allocator)
	strings.write_byte(&b, '[')
	for row, i in rows[:n] {
		if i > 0 { strings.write_byte(&b, ',') }
		name := row.is_group ? deck.group_name(s, row.id) : deck.object_name(s, row.id)
		locked := row.is_group ? deck.group_locked(s, row.id) : deck.slide_object_locked(s, row.id)
		fmt.sbprintf(&b, `{"id":%d,"parent":%d,"depth":%d,"group":%v,"kind":"%s","name":`, u64(row.id), u64(row.parent), row.depth, row.is_group, object_kind(d, s, row.id, row.is_group))
		json_string(&b, name)
		fmt.sbprintf(&b, `,"hidden":%v,"locked":%v}`, deck.object_hidden(s, row.id), locked)
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b), true
}

@(private = "file")
object_kind :: proc(d: ^deck.Deck, s: ^deck.Slide, id: dagda.Object_Id, group: bool) -> string {
	if group { return "group" }
	if id == deck.title_field(s).info.id { return "title" }
	if id == deck.body_field(s).info.id { return "body" }
	if deck.text_box(s, id) != nil { return "text_box" }
	if deck.placeholder_by_id(s, id) != nil { return "placeholder" }
	if _, sh, _ := deck.find_shape(d, id); sh != nil {
		switch sh.kind {
		case .Rectangle: return "rectangle"
		case .Ellipse:   return "ellipse"
		case .Line:      return "line"
		case .Picture:   return "picture"
		}
	}
	return "object"
}

@(private = "file")
json_string :: proc(b: ^strings.Builder, text: string) {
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
