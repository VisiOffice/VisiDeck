package main

import "core:fmt"
import "core:math"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Stacks (#86) on the desktop. Arrange > Stack Layout… (also on the ribbon
// beside Group) opens a small dialog for the selected group, or for the
// stack holding the selected object: its direction (none, row or column),
// alignment across it, gap and padding in points, and whether it fits its
// contents' width and height. Apply sets them as one undo step; Cancel or
// Escape closes it changing nothing.
//
// Dragging a child of a stack (after entering the group) moves it to the
// place in the stack nearest where it is dropped, as one undo step; it does
// not stay where it was dropped. Resizing a child sets its size, and the
// stack then sizes it again along any axis it hugs or fills.

STACK_LAYOUT_LABEL :: "Stack Layout…"
ROLE_STACK_DIALOG :: "stack.panel"
STACK_STEP_PT :: 4
STACK_MAX_PT :: 200

STACK_ID_PANEL :: 0
STACK_ID_TITLE :: 1
STACK_ID_LABEL :: 2 // Direction, Align, Gap, Padding, Size
STACK_ID_DIRECTION :: STACK_ID_LABEL + 5 // None, Row, Column
STACK_ID_ALIGN :: STACK_ID_DIRECTION + 3 // Start, Center, End
STACK_ID_GAP :: STACK_ID_ALIGN + 3 // minus, value, plus
STACK_ID_PADDING :: STACK_ID_GAP + 3 // minus, value, plus
STACK_ID_HUG :: STACK_ID_PADDING + 3 // width, height
STACK_ID_APPLY :: STACK_ID_HUG + 2
STACK_ID_CANCEL :: STACK_ID_APPLY + 1
STACK_VIEW_ID_COUNT :: STACK_ID_CANCEL + 1

Stack_Dialog :: struct {
	view_ids: [STACK_VIEW_ID_COUNT]dagda.Object_Id,
	open:     bool,
	slide:    deck.Slide_Id,
	group:    dagda.Object_Id,
	settings: deck.Stack_Layout,
	texts:    [2][24]u8,
}

stack_id :: proc(w: ^Window, slot: int) -> dagda.Object_Id { return w.stack.view_ids[slot] }

// stack_dialog_target is the group Stack Layout… sets: the selected group,
// or the stack holding the selected object.
stack_dialog_target :: proc(w: ^Window) -> dagda.Object_Id {
	if w.file.prompt != .None || w.sorter.active || w.presenting || w.master_view.active { return 0 }
	s := selected_slide(w)
	if s == nil || len(s.groups) == 0 || w.box.multi.count > 1 || w.box.selected == 0 { return 0 }
	id := w.box.selected
	if deck.is_group(s, id) { return id }
	return deck.stack_holding(s, id)
}

stack_dialog_available :: proc(w: ^Window) -> bool { return stack_dialog_target(w) != 0 }

stack_dialog_open :: proc(w: ^Window) -> bool {
	group := stack_dialog_target(w)
	if group == 0 { return false }
	s := selected_slide(w)
	d := &w.stack
	d.open, d.slide, d.group = true, s.id, group
	d.settings = deck.group_by_id(s, group).stack
	if d.settings.direction == .None { d.settings = {direction = .None, hug_width = true, hug_height = true, gap = 12 * deck.EMU_PER_POINT} }
	return true
}

stack_dialog_close :: proc(w: ^Window) -> bool {
	if !w.stack.open { return false }
	w.stack.open = false
	w.stack.group = 0
	return true
}

stack_dialog_key :: proc(w: ^Window, key: sdlhost.Key, mods: sdlhost.Key_Mods) -> bool {
	if !w.stack.open { return false }
	if key == .Escape && mods == {} { return stack_dialog_close(w) }
	return false
}

@(private = "file")
step :: proc(v: ^i32, by: i32) {
	pt := clamp(i32(math.round(f64(v^) / deck.EMU_PER_POINT)) + by, 0, STACK_MAX_PT)
	v^ = pt * deck.EMU_PER_POINT
}

stack_dialog_action :: proc(w: ^Window, id: dagda.Object_Id) -> (changed: bool, handled: bool) {
	d := &w.stack
	if !d.open || id == 0 { return false, false }
	s := deck.slide_by_id(w.doc, d.slide)
	if s == nil || !deck.is_group(s, d.group) {
		if id == stack_id(w, STACK_ID_CANCEL) { return stack_dialog_close(w), true }
		return false, false
	}
	st := &d.settings
	for dir, i in ([3]deck.Stack_Direction{.None, .Row, .Column}) {
		if id == stack_id(w, STACK_ID_DIRECTION + i) { st.direction = dir; return true, true }
	}
	for align, i in ([3]deck.Stack_Align{.Start, .Center, .End}) {
		if id == stack_id(w, STACK_ID_ALIGN + i) { st.align = align; return true, true }
	}
	switch id {
	case stack_id(w, STACK_ID_GAP):         step(&st.gap, -STACK_STEP_PT); return true, true
	case stack_id(w, STACK_ID_GAP + 2):     step(&st.gap, STACK_STEP_PT); return true, true
	case stack_id(w, STACK_ID_PADDING):     step(&st.padding, -STACK_STEP_PT); return true, true
	case stack_id(w, STACK_ID_PADDING + 2): step(&st.padding, STACK_STEP_PT); return true, true
	case stack_id(w, STACK_ID_HUG):         st.hug_width = !st.hug_width; return true, true
	case stack_id(w, STACK_ID_HUG + 1):     st.hug_height = !st.hug_height; return true, true
	case stack_id(w, STACK_ID_APPLY):
		g := deck.group_by_id(s, d.group)
		res := deck.set_stack(w.doc, {id = d.group, base_revision = g.revision}, st^, action_actor(sdlhost.current_action_origin()))
		if res.err == .Object_Locked {
			file_set_message(w, "The group holds a locked object. Unlock it to change its stack layout.")
			return false, true
		}
		if res.err != .None {
			file_set_message(w, "Could not set the stack layout.")
			return false, true
		}
		stack_dialog_close(w)
		return true, true
	case stack_id(w, STACK_ID_CANCEL):
		return stack_dialog_close(w), true
	}
	return false, false
}

// stack_dialog_elements emits the dialog when it is open.
stack_dialog_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	d := &w.stack
	if !d.open { return 0 }
	s := deck.slide_by_id(w.doc, d.slide)
	if w.presenting || s == nil || !deck.is_group(s, d.group) {
		stack_dialog_close(w)
		return 0
	}
	bh := max(f32(28), w.chrome.button_h)
	title_h := max(f32(32), chrome_line_h(w, w.chrome.control_px * 1.25) + 8)
	gap, pad := f32(8), f32(20)
	label_w := f32(120)
	panel := dialog_bounds(w, 460, 2 * pad + title_h + 12 + 5 * (bh + gap) + 12 + bh)
	dialog_surface(w, out, {id = stack_id(w, STACK_ID_PANEL), role = ROLE_STACK_DIALOG}, panel)
	n = 2
	x, y := panel.x + pad, panel.y + pad
	width := panel.width - 2 * pad
	dialog_element(out, &n, stack_id(w, STACK_ID_TITLE), "stack.title", .Label, "Stack Layout", {x, y, width, title_h})
	dialog_label(w, out[n - 1], w.chrome.control_px * 1.25)

	option :: proc(w: ^Window, out: []dagda.Canvas_Element, n: ^int, slot: int, role, text: string, on: bool, bounds: dagda.Rect) {
		id := stack_id(w, slot)
		dialog_element(out, n, id, role, .Button, text, bounds)
		dialog_button(w, out[n^ - 1], false)
		// A chosen option is pressed in, with an accent edge.
		if c := &w.chrome; on && c.button_styles_used > 0 && c.button_styles[c.button_styles_used - 1].id == id {
			t := c.tokens
			entry := &c.button_styles[c.button_styles_used - 1]
			if c.omarchy_look {
				entry.style.fill, entry.style.border, entry.style.hover, entry.style.text = t.selection, t.accent, t.selection, t.selection_text
			} else {
				entry.style.fill, entry.style.border, entry.style.hover = t.control_pressed, t.accent, t.control_pressed
			}
		}
		// Without a toggle bar, the accessible name says which is chosen.
		chrome_add_a11y(w, {id = id, role = .Button, name = on ? fmt.tprintf("%s, chosen", text) : text})
	}
	st := d.settings
	labels := [5]string{"Direction", "Align", "Gap", "Padding", "Fit to contents"}
	row := y + title_h + 12
	ow := (width - label_w - 2 * gap) / 3
	for text, i in labels {
		dialog_element(out, &n, stack_id(w, STACK_ID_LABEL + i), "stack.label", .Label, text, {x, row + f32(i) * (bh + gap), label_w, bh})
		dialog_label(w, out[n - 1], w.chrome.control_px)
	}
	ox := x + label_w
	dirs := [3]string{"None", "Row", "Column"}
	dir_roles := [3]string{"stack.direction.none", "stack.direction.row", "stack.direction.column"}
	for text, i in dirs {
		option(w, out, &n, STACK_ID_DIRECTION + i, dir_roles[i], text, int(st.direction) == i, {ox + f32(i) * (ow + gap), row, ow, bh})
	}
	row += bh + gap
	aligns := [3]string{"Start", "Center", "End"}
	align_roles := [3]string{"stack.align.start", "stack.align.center", "stack.align.end"}
	for text, i in aligns {
		option(w, out, &n, STACK_ID_ALIGN + i, align_roles[i], text, int(st.align) == i, {ox + f32(i) * (ow + gap), row, ow, bh})
	}
	row += bh + gap
	stepper :: proc(w: ^Window, out: []dagda.Canvas_Element, n: ^int, slot: int, role: string, buf: []u8, emu: i32, x, y, ow, bh, gap: f32) {
		sw := f32(44)
		dialog_element(out, n, stack_id(w, slot), fmt.tprintf("%s.smaller", role), .Button, "-", {x, y, sw, bh})
		dialog_button(w, out[n^ - 1], false)
		text := fmt.bprintf(buf, "%d pt", int(math.round(f64(emu) / deck.EMU_PER_POINT)))
		dialog_element(out, n, stack_id(w, slot + 1), fmt.tprintf("%s.value", role), .Label, text, {x + sw + gap, y, 2 * ow + gap - 2 * (sw + gap), bh})
		dialog_label(w, out[n^ - 1], w.chrome.control_px)
		dialog_element(out, n, stack_id(w, slot + 2), fmt.tprintf("%s.larger", role), .Button, "+", {x + 2 * ow + gap - sw, y, sw, bh})
		dialog_button(w, out[n^ - 1], false)
	}
	stepper(w, out, &n, STACK_ID_GAP, "stack.gap", d.texts[0][:], st.gap, ox, row, ow, bh, gap)
	row += bh + gap
	stepper(w, out, &n, STACK_ID_PADDING, "stack.padding", d.texts[1][:], st.padding, ox, row, ow, bh, gap)
	row += bh + gap
	hw := (width - label_w - gap) / 2
	option(w, out, &n, STACK_ID_HUG, "stack.hug_width", "Width", st.hug_width, {ox, row, hw, bh})
	option(w, out, &n, STACK_ID_HUG + 1, "stack.hug_height", "Height", st.hug_height, {ox + hw + gap, row, hw, bh})

	btn_y := panel.y + panel.height - pad - bh
	bw := f32(100)
	dialog_element(out, &n, stack_id(w, STACK_ID_APPLY), "stack.apply", .Button, "Apply", {x + width - 2 * bw - gap, btn_y, bw, bh})
	dialog_button(w, out[n - 1], true)
	dialog_element(out, &n, stack_id(w, STACK_ID_CANCEL), "stack.cancel", .Button, "Cancel", {x + width - bw, btn_y, bw, bh})
	dialog_button(w, out[n - 1], false)
	dialog_scope(w, out[:n], stack_id(w, STACK_ID_DIRECTION + int(st.direction)))
	return n
}

// stack_drop moves a dragged child of a stack to the place in the stack
// nearest its drop point, instead of where it was dropped. It reports
// false for anything else, which then moves as usual.
stack_drop :: proc(w: ^Window, d: Box_Drag) -> bool {
	if d.edge != .Border { return false }
	s := selected_slide(w)
	if s == nil || len(s.groups) == 0 { return false }
	parent := deck.stack_holding(s, d.target.id)
	if parent == 0 { return false }
	at := [2]i32{d.preview.x + d.preview.width / 2, d.preview.y + d.preview.height / 2}
	slot := deck.stack_slot(w.doc, s, parent, d.target.id, at)
	res := deck.stack_move(w.doc, s.id, d.target.id, slot, PERSON)
	if res.err == .Object_Locked {
		file_set_message(w, "A locked object would change places in the stacking order. Unlock it to reorder this stack.")
	}
	return true
}
