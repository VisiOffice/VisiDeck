package main

import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Arrange > Lock / Unlock and the object menus' Lock item. A locked object
// stays selectable and editable, but drags, handles, nudges, restacking,
// alignment, Fill Slide and Delete leave it where it is. In a multi-selection
// those commands act on the unlocked members only.

LOCK_LABEL :: "Lock"
UNLOCK_LABEL :: "Unlock"

// Objects the editor acts on are on the selected slide, so only it is searched.
object_locked :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	s := deck.slide_by_id(w.doc, w.selected)
	// A group with a locked object in it stays where it is (#85).
	if window_is_group(w, id) { return deck.group_any_locked(s, id) }
	return deck.slide_object_locked(s, id)
}

// The objects a lock command acts on: the person's whole selection, or the
// active object for a driver and for text being edited.
lock_targets :: proc(w: ^Window, actor: deck.Actor) -> []dagda.Object_Id {
	if actor == PERSON && w.box.multi.count > 1 { return selected_objects(w) }
	id := active_box(w)
	if id == 0 { return nil }
	w.lock_single[0] = id
	return w.lock_single[:]
}

// Unlocked members of ids, in order, copied into out.
unlocked_objects :: proc(w: ^Window, ids: []dagda.Object_Id, out: []dagda.Object_Id) -> []dagda.Object_Id {
	n := 0
	for id in ids {
		if n < len(out) && !object_locked(w, id) { out[n] = id; n += 1 }
	}
	return out[:n]
}

// Lock when any target is unlocked; otherwise every target is locked and
// the command unlocks them.
lock_wants_lock :: proc(w: ^Window, ids: []dagda.Object_Id) -> bool {
	s := deck.slide_by_id(w.doc, w.selected)
	for id in ids {
		// A group is locked when every object in it is.
		locked := window_is_group(w, id) ? deck.group_locked(s, id) : object_locked(w, id)
		if !locked { return true }
	}
	return false
}

lock_available_for :: proc(w: ^Window, ids: []dagda.Object_Id) -> bool {
	if w.file.prompt != .None || w.sorter.active || w.presenting || len(ids) == 0 { return false }
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil { return false }
	for id in ids {
		if !pane_object_ok(s, id) { return false }
	}
	return true
}

lock_label :: proc(w: ^Window, ids: []dagda.Object_Id) -> string {
	return len(ids) == 0 || lock_wants_lock(w, ids) ? LOCK_LABEL : UNLOCK_LABEL
}

lock_run :: proc(w: ^Window, ids: []dagda.Object_Id, actor: deck.Actor) -> bool {
	if !lock_available_for(w, ids) { return false }
	return deck.set_locked(w.doc, w.selected, ids, lock_wants_lock(w, ids), actor).changed
}

// The lock indicator: a dashed frame with a small padlock above its top
// right corner, in place of the resize handles. Present, thumbnails and
// exports never draw it.
lock_decorations :: proc(w: ^Window, r: dagda.Rect, ids: []dagda.Object_Id, out: []dagda.Canvas_Element) -> int {
	sx, sy := chrome_device_scale(w)
	z := zoom_canvas_scale(w)
	stroke := chrome_snap_stroke_width(2, (sx + sy) * 0.5 * z) / z
	accent := w.chrome.tokens.accent
	hsize := editor_handle_size(w)
	chrome_add_graphic(w, {id = ids[0], stroke = accent, stroke_width = stroke, dash_length = 3 * hsize / 4, dash_gap = hsize / 2})
	out[0] = {info = {id = ids[0], role = "box.frame"}, kind = .Frame, bounds = chrome_snap_rect_device(r, sx * z, sy * z)}
	body_w, body_h := 2 * hsize, 1.6 * hsize
	shackle_w := 1.3 * hsize
	bx := r.x + r.width - body_w
	by := r.y - body_h - hsize / 2
	shackle := dagda.Rect{bx + (body_w - shackle_w) / 2, by - hsize, shackle_w, 1.6 * hsize}
	body := dagda.Rect{bx, by, body_w, body_h}
	chrome_add_graphic(w, {id = ids[1], stroke = accent, stroke_width = stroke, corner_radius = shackle_w / 2})
	chrome_add_graphic(w, {id = ids[2], fill = accent, stroke = accent, stroke_width = stroke, corner_radius = hsize / 4})
	out[1] = {info = {id = ids[1], role = "box.lock_shackle"}, kind = .Frame, bounds = shackle}
	out[2] = {info = {id = ids[2], role = "box.lock"}, kind = .Frame, bounds = body}
	return 3
}

// A locked object shows the default pointer rather than a move or resize one.
lock_pointer_shape :: proc(w: ^Window, id: dagda.Object_Id) -> (sdlhost.Pointer_Shape, bool) {
	if id != 0 && object_locked(w, id) { return .Auto, true }
	return .Auto, false
}

selection_has_unlocked :: proc(w: ^Window) -> bool {
	for id in selected_objects(w) { if !object_locked(w, id) { return true } }
	return false
}
