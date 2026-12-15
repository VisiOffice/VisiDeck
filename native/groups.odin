package main

import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Groups (#85) on the canvas. A click on an object in a group selects the
// outermost group; a double-click on a group enters it and selects the
// child under the pointer, and later clicks inside it select its children
// until a click lands outside it. Escape steps out to the group that holds
// the selection. A selected group is one object: it moves, resizes (its
// objects scale with it, text keeps its size), restacks, aligns, copies,
// deletes, locks and hides as a whole.

GROUP_LABEL :: "Group"
UNGROUP_LABEL :: "Ungroup"

selected_slide :: proc(w: ^Window) -> ^deck.Slide {
	return deck.slide_by_id(w.doc, w.selected)
}

// pane_object_ok: id is a row the Selection Pane can act on.
pane_object_ok :: proc(s: ^deck.Slide, id: dagda.Object_Id) -> bool {
	return deck.layer_index(s, id) >= 0 && deck.layer_visible(s, id) || len(s.groups) > 0 && deck.is_group(s, id)
}

window_is_group :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	s := selected_slide(w)
	return s != nil && len(s.groups) > 0 && deck.is_group(s, id)
}

// group_snapshot is box_snapshot for a group: its bounds and revision.
group_snapshot :: proc(w: ^Window, id: dagda.Object_Id) -> (deck.Field_Snapshot, bool) {
	s := selected_slide(w)
	if s == nil || len(s.groups) == 0 || !deck.is_group(s, id) { return {}, false }
	g := deck.group_by_id(s, id)
	r, ok := deck.group_bounds(w.doc, s, id)
	if !ok { return {}, false }
	return {slide = s.id, object = {id = id, role = deck.ROLE_GROUP}, revision = g.revision, rect = r}, true
}

// click_target is what a press on object id selects: a child of the
// entered group when id is inside it, else the outermost group holding id
// (or id itself). A press outside the entered group leaves it.
click_target :: proc(w: ^Window, id: dagda.Object_Id) -> dagda.Object_Id {
	s := selected_slide(w)
	if s == nil || len(s.groups) == 0 || id == 0 { return id }
	if e := w.box.entered; e != 0 {
		if deck.is_group(s, e) {
			if child := deck.child_toward(s, e, id); child != 0 { return child }
		}
		w.box.entered = 0
	}
	return deck.outermost_group(s, id)
}

// group_object_at is the frontmost shown object of group under p.
group_object_at :: proc(w: ^Window, group: dagda.Object_Id, p: dagda.Point) -> dagda.Object_Id {
	s := selected_slide(w)
	if s == nil { return 0 }
	leaves: [deck.MAX_LAYERS]dagda.Object_Id
	n := deck.group_leaves(s, group, leaves[:])
	sheet := editor_slide_bounds(w)
	for i := n - 1; i >= 0; i -= 1 {
		if !deck.layer_shown(s, leaves[i]) { continue }
		f, ok := box_snapshot(w, leaves[i])
		if ok && dagda.contains(deck.slide_bounds(f.rect, sheet, deck.slide_size_of(w.doc)), p) { return leaves[i] }
	}
	return 0
}

// group_enter enters a group and selects its child under p (or its
// frontmost child).
group_enter :: proc(w: ^Window, group: dagda.Object_Id, p: dagda.Point) -> bool {
	s := selected_slide(w)
	if s == nil || !deck.is_group(s, group) { return false }
	leaf := group_object_at(w, group, p)
	if leaf == 0 {
		leaves: [deck.MAX_LAYERS]dagda.Object_Id
		n := deck.group_leaves(s, group, leaves[:])
		if n == 0 { return false }
		leaf = leaves[n - 1]
	}
	child := deck.child_toward(s, group, leaf)
	if child == 0 { return false }
	w.box.drag = {}
	select_frame(w, child)
	w.box.entered = group
	return true
}

// group_escape steps the selection out to the group holding it.
group_escape :: proc(w: ^Window) -> bool {
	s := selected_slide(w)
	if s == nil || len(s.groups) == 0 || w.box.multi.count > 1 || w.box.selected == 0 { return false }
	parent := deck.group_of(s, w.box.selected)
	if parent == 0 || !deck.is_group(s, parent) { w.box.entered = 0; return false }
	select_frame(w, parent)
	w.box.entered = deck.group_of(s, parent)
	return true
}

// select_in_tree selects an object or group as the Selection Pane does,
// entering the groups around it.
select_in_tree :: proc(w: ^Window, id: dagda.Object_Id) {
	s := selected_slide(w)
	w.box.entered = s != nil && len(s.groups) > 0 ? deck.group_of(s, id) : 0
}

// The objects Group would put together: the selection, at least two, all
// in the same group (or none).
group_candidates :: proc(w: ^Window) -> []dagda.Object_Id {
	if w.file.prompt != .None || w.sorter.active || w.presenting || w.master_view.active { return nil }
	s := selected_slide(w)
	ids := selected_objects(w)
	if s == nil || len(ids) < 2 { return nil }
	parent := deck.group_of(s, ids[0])
	for id in ids {
		if deck.group_of(s, id) != parent { return nil }
		if !deck.is_group(s, id) && !deck.layer_visible(s, id) { return nil }
	}
	return ids
}

// The selected groups Ungroup would take apart.
ungroup_candidates :: proc(w: ^Window, out: []dagda.Object_Id) -> []dagda.Object_Id {
	if w.file.prompt != .None || w.sorter.active || w.presenting || w.master_view.active { return nil }
	s := selected_slide(w)
	if s == nil || len(s.groups) == 0 { return nil }
	n := 0
	for id in selected_objects(w) {
		if n < len(out) && deck.is_group(s, id) { out[n] = id; n += 1 }
	}
	return out[:n]
}

group_command_available :: proc(w: ^Window, command: Command) -> bool {
	if command == .Group { return len(group_candidates(w)) >= 2 }
	buf: [deck.MAX_LAYERS]dagda.Object_Id
	return len(ungroup_candidates(w, buf[:])) > 0
}

// group_command groups the selection and selects the new group, or takes
// the selected groups apart and selects what was in them. Each is one undo
// step.
group_command :: proc(w: ^Window, command: Command, actor: deck.Actor) -> bool {
	s := selected_slide(w)
	if s == nil || !group_command_available(w, command) { return false }
	if command == .Group {
		id, res := deck.group_objects(w.doc, s.id, group_candidates(w), actor)
		if res.err == .Object_Locked {
			file_set_message(w, "A locked object would change places in the stacking order. Unlock it to group these objects.")
			return true
		}
		if res.err != .None { return false }
		select_frame(w, id)
		select_in_tree(w, id)
		return true
	}
	buf: [deck.MAX_LAYERS]dagda.Object_Id
	groups := ungroup_candidates(w, buf[:])
	kids: [deck.MAX_LAYERS + deck.MAX_SLIDE_GROUPS]dagda.Object_Id
	k := 0
	for g in groups { k += deck.group_children(s, g, kids[k:]) }
	parent := deck.group_of(s, groups[0])
	if !deck.ungroup(w.doc, s.id, groups, actor).changed { return false }
	select_frame(w, 0)
	for id in kids[:k] { toggle_object_selection(w, id) }
	w.box.entered = parent
	return true
}

// group_overlays adds, for each selected group, an element over its bounds
// that takes presses on the group: inside it moves the group, at its edges
// and handles it resizes it.
group_overlays :: proc(w: ^Window, out: []dagda.Canvas_Element, zone_at: int) -> int {
	s := selected_slide(w)
	if s == nil || len(s.groups) == 0 { return 0 }
	n := 0
	for id in selected_objects(w) {
		if n >= len(out) || !deck.is_group(s, id) { continue }
		field, ok := group_snapshot(w, id)
		if !ok { continue }
		out[n] = {info = {id = id, role = deck.ROLE_GROUP}, kind = .Rectangle, bounds = box_bounds(w, field)}
		chrome_add_a11y(w, {id = id, role = .Button, name = object_a11y_name(w, s, id, deck.group_name(s, id))})
		if w.painter.mode == .Off && zone_at + n < len(w.shapes.zones) {
			w.shapes.zones[zone_at + n] = {id = id, band = editor_edge_band(w), handle_size = editor_handle_size(w)}
		}
		n += 1
	}
	return n
}

// group_preview_rect is where an object in a group being dragged is drawn.
group_preview_rect :: proc(w: ^Window, id: dagda.Object_Id, r: deck.Box_Rect) -> (deck.Box_Rect, bool) {
	s := selected_slide(w)
	if s == nil || len(s.groups) == 0 { return r, false }
	m := &w.box.multi
	if m.moving {
		for t, i in m.targets[: m.move_count] {
			if t.id != id && deck.group_contains(s, t.id, id) { return box_offset(r, .Border, m.dx, m.dy, deck.slide_size_of(w.doc)), true }
		}
		return r, false
	}
	d := &w.box.drag
	if d.target.id != 0 && d.target.id != id && deck.group_contains(s, d.target.id, id) {
		return deck.scaled_rect(r, d.original, d.preview), true
	}
	return r, false
}

// Present for a driver as a pointer press: the window's own double-click.
group_double_click :: proc(w: ^Window, ev: sdlhost.Pointer_Event) -> bool {
	s := selected_slide(w)
	if s == nil || len(s.groups) == 0 { return false }
	target := ev.target_id
	if doc_id, _, ok := border_owner(w, target); ok { target = doc_id }
	group := deck.is_group(s, target) ? target : click_target(w, target)
	if !deck.is_group(s, group) { return false }
	return group_enter(w, group, ev.point)
}
