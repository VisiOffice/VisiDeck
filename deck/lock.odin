package deck

import "dagda:dagda"

// A locked object cannot be moved, resized, restacked or deleted until it
// is unlocked. Its text and formatting can still change. The lock is stored
// per object (format v10) and is never shared by pasted copies.

// lock_flag finds the stored lock of a slide object: the title, the body,
// an independent text box or a shape. Speaker notes and slides have none.
lock_flag :: proc(d: ^Deck, id: dagda.Object_Id) -> (s: ^Slide, flag: ^bool) {
	if d == nil || id == 0 { return nil, nil }
	for &slide in d.slides {
		if slide.id == 0 { continue }
		if flag := slide_lock_flag(&slide, id); flag != nil { return &slide, flag }
	}
	return nil, nil
}

// slide_lock_flag is lock_flag limited to one slide's objects.
slide_lock_flag :: proc(s: ^Slide, id: dagda.Object_Id) -> ^bool {
	if s == nil || id == 0 { return nil }
	if ph := placeholder_by_id(s, id); ph != nil { return &ph.locked }
	for &sh in s.shapes { if sh.id == id { return &sh.locked } }
	for &b in s.boxes { if b.live && b.field.info.id == id { return &b.locked } }
	return nil
}

slide_object_locked :: proc(s: ^Slide, id: dagda.Object_Id) -> bool {
	flag := slide_lock_flag(s, id)
	return flag != nil && flag^
}

// object_locked reports whether an object is locked. Unknown objects are not.
object_locked :: proc(d: ^Deck, id: dagda.Object_Id) -> bool {
	if s, g := group_slide(d, id); g != nil { return group_any_locked(s, id) }
	_, flag := lock_flag(d, id)
	return flag != nil && flag^
}

// set_locked locks or unlocks the given objects on one slide as a single
// undo step. Objects already in the requested state are left out; when none
// change, nothing is recorded. Every ID must be a layer of that slide.
set_locked :: proc(d: ^Deck, slide: Slide_Id, ids_in: []dagda.Object_Id, locked: bool, actor: Actor) -> Commit_Result {
	s := slide_by_id(d, slide)
	if s == nil { return {err = .Unknown_Slide} }
	if len(ids_in) == 0 { return {err = .Unknown_Object} }
	// Locking a group locks every object in it.
	ids := ids_in
	expanded: [MAX_LAYERS]dagda.Object_Id
	if len(s.groups) > 0 { ids = expanded[:expand_groups(s, ids_in, expanded[:])] }
	g := Object_Group{slide = slide}
	g.items.allocator = d.allocator
	for id in ids {
		owner, flag := lock_flag(d, id)
		if flag == nil || owner.id != slide || layer_index(s, id) < 0 { free_group(d, g); return {err = .Unknown_Object} }
		if flag^ == locked { continue }
		if _, e := append(&g.items, Object_Edit{id = id, kind = .Lock, locked = locked}); e != nil {
			free_group(d, g)
			return {err = .Alloc_Failed}
		}
	}
	return commit_group(d, g, actor)
}

// set_object_locked is the single-object form for a target taken from a
// snapshot; a stale revision is refused like any other edit.
set_object_locked :: proc(d: ^Deck, target: dagda.Action_Target, locked: bool, actor: Actor) -> Commit_Result {
	s, revision := object_revision(d, target.id)
	if s == nil { return {err = .Unknown_Object} }
	if group_by_id(s, target.id) != nil && !is_group(s, target.id) { return {err = .Unknown_Object} }
	if revision != target.base_revision { return {revision = revision, err = .Stale_Revision} }
	result := set_locked(d, s.id, []dagda.Object_Id{target.id}, locked, actor)
	if result.err == .None && !result.changed { result.revision = revision }
	return result
}
