package main

import "core:math"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

Object_Selection :: struct {
	ids: [deck.MAX_LAYERS]dagda.Object_Id,
	count: int,
	marquee: bool,
	start, end: dagda.Point,
	targets: [deck.MAX_LAYERS]dagda.Action_Target,
	original: [deck.MAX_LAYERS]deck.Box_Rect,
	dx, dy: i64,
	moving: bool,
	move_count: int, // unlocked members captured by group_begin_move
}

selected_objects :: proc(w: ^Window) -> []dagda.Object_Id {
	m := &w.box.multi
	if w.box.selected == 0 { return nil }
	if m.count == 0 || m.ids[0] != w.box.selected { m.ids[0] = w.box.selected; m.count = 1 }
	return m.ids[: m.count]
}

object_selected :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	for member in selected_objects(w) { if member == id { return true } }
	return false
}

toggle_object_selection :: proc(w: ^Window, id: dagda.Object_Id, leave_text := false) {
	if id == 0 { return }
	m := &w.box.multi
	w.box.drag = {}
	m.moving = false
	if w.box.selected == 0 { m.count = 0 }
	ids := selected_objects(w)
	found := -1
	for existing, i in ids {
		if existing == id {
			found = i
			break
		}
	}
	if found >= 0 {
		for i := found; i + 1 < m.count; i += 1 {
			m.ids[i] = m.ids[i + 1]
		}
		m.count -= 1
		w.box.selected = m.count > 0 ? m.ids[0] : 0
	} else if m.count < len(m.ids) {
		m.ids[m.count] = id
		m.count += 1
		w.box.selected = m.ids[0]
	}
	w.thumbs.navigating = false
	w.keyboard.canvas_active = true
	if leave_text && w.format.selection.active {
		w.box.ending_edit = w.format.selection.id
	}
}

select_objects :: proc(w: ^Window, area: Maybe(dagda.Rect)) {
	s := deck.slide_by_id(w.doc, w.selected)
	m := &w.box.multi
	select_frame(w, 0, true)
	w.box.entered = 0
	for i in 0..<deck.layer_count(s) {
		id := deck.layer_id(s, i)
		// Select All and the marquee skip hidden objects; the Selection Pane can still select them.
		if !deck.layer_shown(s, id) { continue }
		// Objects in a group are selected as the group.
		if len(s.groups) > 0 {
			top := deck.outermost_group(s, id)
			if top != id {
				seen := false
				for have in m.ids[:m.count] { if have == top { seen = true } }
				if seen { continue }
				id = top
			}
		}
		if r, limited := area.?; limited {
			field, ok := box_snapshot(w, id)
			if !ok { continue }
			b := deck.slide_bounds(field.rect, editor_slide_bounds(w), deck.slide_size_of(w.doc))
			if b.x < r.x || b.y < r.y || b.x + b.width > r.x + r.width || b.y + b.height > r.y + r.height { continue }
		}
		m.ids[m.count] = id
		m.count += 1
	}
	if m.count > 0 {
		w.box.selected = m.ids[0]
		w.keyboard.canvas_active = true
	}
	w.thumbs.navigating = false
}

marquee_bounds :: proc(m: ^Object_Selection) -> dagda.Rect {
	return {min(m.start.x, m.end.x), min(m.start.y, m.end.y), abs(m.end.x - m.start.x), abs(m.end.y - m.start.y)}
}

// Only unlocked members move. Reports false when every member is locked.
group_begin_move :: proc(w: ^Window) -> bool {
	m := &w.box.multi
	m.move_count = 0
	for id in selected_objects(w) {
		if object_locked(w, id) { continue }
		f, _ := box_snapshot(w, id)
		m.targets[m.move_count], m.original[m.move_count] = deck.target_of(f), f.rect
		m.move_count += 1
	}
	m.dx, m.dy = 0, 0
	m.moving = m.move_count > 0
	return m.moving
}

group_delta :: proc(w: ^Window, dx, dy: i64) {
	m := &w.box.multi
	m.dx, m.dy = dx, dy
	sw, sh_h := deck.slide_dimensions(w.doc)
	for r in m.original[: m.move_count] {
		m.dx = clamp(m.dx, 1 - i64(r.width) - i64(r.x), i64(sw) - 1 - i64(r.x))
		m.dy = clamp(m.dy, 1 - i64(r.height) - i64(r.y), i64(sh_h) - 1 - i64(r.y))
	}
}

preview_rect :: proc(w: ^Window, id: dagda.Object_Id, r: deck.Box_Rect) -> deck.Box_Rect {
	if moved, inside := group_preview_rect(w, id, r); inside { return moved }
	m := &w.box.multi
	if m.moving {
		for t, i in m.targets[: m.move_count] {
			if t.id == id { return box_offset(m.original[i], .Border, m.dx, m.dy, deck.slide_size_of(w.doc)) }
		}
	}
	return w.box.drag.target.id == id ? w.box.drag.preview : r
}

group_finish_move :: proc(w: ^Window) -> bool {
	m := &w.box.multi
	defer m.moving = false
	rects: [deck.MAX_LAYERS]deck.Box_Rect
	for r, i in m.original[: m.move_count] { rects[i] = box_offset(r, .Border, m.dx, m.dy, deck.slide_size_of(w.doc)) }
	return deck.group_geometry(w.doc, w.selected, m.targets[: m.move_count], rects[: m.move_count], PERSON).changed
}

group_pointer_move :: proc(w: ^Window, at: dagda.Point, mods: sdlhost.Key_Mods = {}) {
	sheet := editor_slide_bounds(w)
	p := w.box.drag.press
	ex, ey := sheet_to_emu(w.doc, sheet, f64(at.x - p.x), f64(at.y - p.y))
	dx, dy := snap_group_move(w, ex, ey, mods)
	group_delta(w, dx, dy)
	snap_group_settle(w)
}

// Use EMU throughout. The two outside objects anchor distribution, including
// when the available space requires a negative gap between adjacent objects.
// Locked objects never move: they anchor an alignment like any other member
// and are left out of a distribution.
arrange_selection :: proc(w: ^Window, selection: []dagda.Object_Id, command: Command, actor: deck.Actor) -> bool {
	vertical := command == .Align_Top || command == .Middle_On_Slide || command == .Align_Bottom || command == .Distribute_Vertical
	distribute := command == .Distribute_Horizontal || command == .Distribute_Vertical
	unlocked_buf: [deck.MAX_LAYERS]dagda.Object_Id
	ids := distribute ? unlocked_objects(w, selection, unlocked_buf[:]) : selection
	n := len(ids)
	if n == 0 { return false }
	if distribute && n < 3 { return false }
	targets: [deck.MAX_LAYERS]dagda.Action_Target
	rects: [deck.MAX_LAYERS]deck.Box_Rect
	start, size: [deck.MAX_LAYERS]i64
	order: [deck.MAX_LAYERS]int
	low, high, total := max(i64), min(i64), i64(0)
	for id, i in ids {
		f, ok := box_snapshot(w, id)
		if !ok { return false }
		targets[i], rects[i] = deck.target_of(f), f.rect
		start[i] = i64(vertical ? f.rect.y : f.rect.x)
		size[i] = i64(vertical ? f.rect.height : f.rect.width)
		low, high = min(low, start[i]), max(high, start[i] + size[i])
		total += size[i]
		j := i
		for distribute && j > 0 && start[order[j - 1]] > start[i] { order[j] = order[j - 1]; j -= 1 }
		order[j] = i
	}
	if n == 1 {
		sw, sh_h := deck.slide_dimensions(w.doc)
		low, high = 0, i64(vertical ? sh_h : sw)
	}
	occupied := i64(0)
	for i, j in order[: n] {
		at := low
		if distribute {
			at = low + occupied + (high - low - total) * i64(j) / i64(n - 1)
			occupied += size[i]
		} else if command == .Middle_On_Slide || command == .Center_On_Slide { at = low + (high - low - size[i]) / 2 }
		else if command == .Align_Right_Edge || command == .Align_Bottom { at = high - size[i] }
		if at < i64(min(i32)) || at > i64(max(i32)) { return false }
		if vertical { rects[i].y = i32(at) } else { rects[i].x = i32(at) }
	}
	if n == 1 { return deck.set_box_rect(w.doc, targets[0], rects[0], actor).changed }
	moving := 0
	for i in 0..<n {
		if object_locked(w, targets[i].id) { continue }
		targets[moving], rects[moving] = targets[i], rects[i]
		moving += 1
	}
	if moving == 0 { return false }
	return deck.group_geometry(w.doc, w.selected, targets[: moving], rects[: moving], actor).changed
}
