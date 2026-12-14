package deck

import "core:strings"
import "dagda:dagda"

// Object names and hide/show (#55). Every slide placeholder, shape and text
// box can carry a name of up to MAX_NAME_BYTES and a hidden flag, saved in
// format v10's OBJECT_NAME and OBJECT_HIDDEN sub-tags. An object with no
// name shows a default derived from its kind (see the Selection Pane). A
// hidden object keeps its place in the layer order and in the Selection
// Pane, but is not drawn, hit-tested or exported as visible content.

// object_meta finds the stored name and hidden flag of one of a slide's
// objects: a placeholder (the title and body included), a shape or a live
// text box. Speaker notes and slides have neither.
object_meta :: proc(s: ^Slide, id: dagda.Object_Id) -> (name: ^Name_Text, hidden: ^bool) {
	if s == nil || id == 0 { return nil, nil }
	if ph := placeholder_by_id(s, id); ph != nil { return &ph.name, &ph.hidden }
	for &sh in s.shapes { if sh.id == id { return &sh.name, &sh.hidden } }
	for &b in s.boxes { if b.live && b.field.info.id == id { return &b.name, &b.hidden } }
	return nil, nil
}

// object_hidden reports whether an object is hidden. Unknown objects are not.
object_hidden :: proc(s: ^Slide, id: dagda.Object_Id) -> bool {
	if group_by_id(s, id) != nil { return group_hidden(s, id) }
	_, hidden := object_meta(s, id)
	return hidden != nil && hidden^
}

// layer_shown is layer_visible for drawing, hit-testing and keyboard
// traversal: an object the person hid is left out too. The Selection Pane
// lists layer_visible objects, so hidden ones stay there.
layer_shown :: proc(s: ^Slide, id: dagda.Object_Id) -> bool {
	return layer_visible(s, id) && !object_hidden(s, id)
}

// object_name is an object's stored name, or "" when it has none. The
// string borrows the deck's storage until the next edit.
object_name :: proc(s: ^Slide, id: dagda.Object_Id) -> string {
	if g := group_by_id(s, id); g != nil { return name_string(&g.name) }
	name, _ := object_meta(s, id)
	if name == nil { return "" }
	return name_string(name)
}

// object_slide finds the slide holding an object with a name and flag.
object_slide :: proc(d: ^Deck, id: dagda.Object_Id) -> ^Slide {
	if d == nil || id == 0 { return nil }
	for &slide in d.slides {
		if slide.id == 0 { continue }
		if name, _ := object_meta(&slide, id); name != nil { return &slide }
	}
	return nil
}

// clean_object_name trims surrounding white space. An empty result clears
// the stored name, so the object shows its default again. Names longer than
// MAX_NAME_BYTES, or holding control characters, are refused.
clean_object_name :: proc(text: string) -> (name: Name_Text, ok: bool) {
	trimmed := strings.trim_space(text)
	if len(trimmed) == 0 { return {}, true }
	return name_from_string(trimmed)
}

// set_object_name renames one object as a single undo step. The target
// revision is the object's own, as for any other object edit.
set_object_name :: proc(d: ^Deck, target: dagda.Action_Target, text: string, actor: Actor, apply := true) -> Commit_Result {
	if _, g := group_slide(d, target.id); g != nil { return set_group_name(d, target, text, actor, apply) }
	s, revision := object_revision(d, target.id)
	if s == nil || object_slide(d, target.id) != s || layer_index(s, target.id) < 0 { return {err = .Unknown_Object} }
	if revision != target.base_revision { return {revision = revision, err = .Stale_Revision} }
	name, ok := clean_object_name(text)
	if !ok { return {revision = revision, err = .Invalid_Text} }
	current, _ := object_meta(s, target.id)
	if name_equal(current^, name) || !apply { return {revision = revision} }
	g := Object_Group{slide = s.id}
	g.items.allocator = d.allocator
	if _, e := append(&g.items, Object_Edit{id = target.id, kind = .Name, name = name}); e != nil {
		free_group(d, g)
		return {err = .Alloc_Failed}
	}
	return commit_group(d, g, actor)
}

// set_hidden hides or shows the given objects on one slide as a single
// undo step. Objects already in the requested state are left out; when
// none change, nothing is recorded. Every ID must be a layer of that slide.
set_hidden :: proc(d: ^Deck, slide: Slide_Id, ids_in: []dagda.Object_Id, hidden: bool, actor: Actor) -> Commit_Result {
	s := slide_by_id(d, slide)
	if s == nil { return {err = .Unknown_Slide} }
	if len(ids_in) == 0 { return {err = .Unknown_Object} }
	// Hiding a group hides every object in it.
	ids := ids_in
	expanded: [MAX_LAYERS]dagda.Object_Id
	if len(s.groups) > 0 { ids = expanded[:expand_groups(s, ids_in, expanded[:])] }
	g := Object_Group{slide = slide}
	g.items.allocator = d.allocator
	for id in ids {
		_, flag := object_meta(s, id)
		if flag == nil || layer_index(s, id) < 0 { free_group(d, g); return {err = .Unknown_Object} }
		if flag^ == hidden { continue }
		if _, e := append(&g.items, Object_Edit{id = id, kind = .Hidden, hidden = hidden}); e != nil {
			free_group(d, g)
			return {err = .Alloc_Failed}
		}
	}
	return commit_group(d, g, actor)
}

// set_object_hidden is the single-object form for a target taken from a
// snapshot; a stale revision is refused like any other edit.
set_object_hidden :: proc(d: ^Deck, target: dagda.Action_Target, hidden: bool, actor: Actor, apply := true) -> Commit_Result {
	s, revision := object_revision(d, target.id)
	grouped := s != nil && is_group(s, target.id)
	if s == nil || (!grouped && (object_slide(d, target.id) != s || layer_index(s, target.id) < 0)) { return {err = .Unknown_Object} }
	if revision != target.base_revision { return {revision = revision, err = .Stale_Revision} }
	if !apply { return {revision = revision} }
	result := set_hidden(d, s.id, []dagda.Object_Id{target.id}, hidden, actor)
	if result.err == .None && !result.changed { result.revision = revision }
	return result
}

// set_all_hidden is Show All / Hide All: every object the slide lists
// (layer_visible) takes the same state in one undo step.
set_all_hidden :: proc(d: ^Deck, slide: Slide_Id, hidden: bool, actor: Actor) -> Commit_Result {
	s := slide_by_id(d, slide)
	if s == nil { return {err = .Unknown_Slide} }
	ids: [MAX_LAYERS]dagda.Object_Id
	n := 0
	for i in 0..<layer_count(s) {
		id := layer_id(s, i)
		if !layer_visible(s, id) || object_hidden(s, id) == hidden { continue }
		ids[n] = id
		n += 1
	}
	if n == 0 { return {revision = d.revision} }
	return set_hidden(d, slide, ids[:n], hidden, actor)
}
