package main

import "core:fmt"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

ROLE_POSITION :: "status.position"
ROLE_STATUS_PRESENT :: "status.present"
STATUS_BOUNDS :: dagda.Rect{x = 16, y = 568, width = 160, height = 36}
SAVE_STATUS_BOUNDS :: dagda.Rect{x = 200, y = 568, width = 640, height = 36}
STATUS_NOTES_BOUNDS :: dagda.Rect{x = 960, y = 570, width = 92, height = 32}
STATUS_PRESENT_BOUNDS :: dagda.Rect{x = 1060, y = 570, width = 104, height = 32}

// Show the most recent operation while its message applies. A failed
// operation keeps its reason even if the author continues editing.
save_status :: proc(w: ^Window) -> string {
	if w.shapes.picture_too_large && w.shapes.picture_error_revision == w.doc.revision {
		return "Picture exceeds the 25 MB limit."
	}
	if w.status_is_export {
		if w.export_tried && (w.export_error != .None || w.exported_revision == w.doc.revision) {
			return export_error_message(w.export_kind, w.export_error)
		}
	} else if w.save_tried && (w.save_error != .None || !window_is_dirty(w)) {
		return save_error_message(w.save_error)
	}
	if w.recovery != nil && w.recovery.restored {
		return "Recovered, not saved yet"
	}
	if window_is_dirty(w) {
		return "Unsaved changes"
	}
	return ""
}

status_bar_elements :: proc(w: ^Window, out: []dagda.Canvas_Element, position, count: int) -> int {
	out[0] = {
		info = {id = w.status_id, role = ROLE_POSITION}, kind = .Label,
		text = fmt.bprintf(w.position_buf[:], "Slide %d of %d", position, count), bounds = STATUS_BOUNDS,
	}
	out[1] = {
		info = {id = w.save_status_id, role = ROLE_SAVE_STATUS}, kind = .Label,
		text = save_status(w), bounds = SAVE_STATUS_BOUNDS,
	}
	w.notes_toggle[0] = {id = w.status_notes_id, state = w.notes_shown ? dagda.Toggle_State.On : dagda.Toggle_State.Off}
	out[2] = {
		info = {id = w.status_notes_id, role = ROLE_STATUS_NOTES},
		kind = command_available(w, .Toggle_Notes) ? .Button : .Label,
		text = command_label(w, .Toggle_Notes), bounds = STATUS_NOTES_BOUNDS,
	}
	out[3] = {
		info = {id = w.status_present_id, role = ROLE_STATUS_PRESENT},
		kind = command_available(w, .Present) ? .Button : .Label,
		text = command_label(w, .Present), bounds = STATUS_PRESENT_BOUNDS,
	}
	when TEST_ADD_SLIDE {
		out[4] = {
			info = {id = w.debug_status_id, role = "deck.status"}, kind = .Label,
			text = fmt.bprintf(w.debug_status_buf[:], "revision %d, undo depth %d", u64(w.doc.revision), deck.history_len(w.doc)),
			bounds = {x = -1024, y = STATUS_BOUNDS.y, width = 256, height = 32},
		}
		return 5
	} else {
		return 4
	}
}

status_keep_focus :: proc(user_data: rawptr, hit: sdlhost.Hover_Event) -> bool {
	w := (^Window)(user_data)
	if w.presenting {
		return false
	}
	if hit.has_target {
		for id in w.appearance.ids[:7] { if hit.target_id==id { return true } }
		for id in w.toolbar_ids[4:] { if hit.target_id == id { return true } }
		return hit.target_id == w.status_id || hit.target_id == w.save_status_id
	}
	return hit.point.x >= 0 && hit.point.x < WINDOW_SIZE.width &&
	       hit.point.y >= STATUS_BOUNDS.y && hit.point.y < WINDOW_SIZE.height
}
