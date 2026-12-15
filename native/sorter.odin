package main

import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

Sorter :: struct {
	active: bool,
	command, open, marker: dagda.Object_Id,
	drag: Sorter_Drag,
}

Sorter_Drag :: struct {
	slide: deck.Slide_Id,
	revision: dagda.Revision,
	press: dagda.Point,
	clicks: u8,
	moving: bool,
	page: int,
	gap: int, // insertion index before removing the source, -1 outside the grid
	marker: dagda.Rect,
}

sorter_toggle :: proc(w: ^Window) -> bool {
	w.sorter.active = !w.sorter.active
	painter_cancel(w)
	if w.sorter.active { find_reset(w) }
	w.sorter.drag = {}
	w.box.selected, w.box.drag = 0, {}
	w.thumbs.navigating = false
	w.keyboard.canvas_active = false
	w.format.selection, w.format.typing = {}, nil
	return true
}

// Dagda resolves this logical canvas to the window. All positions and hits
// use the same grid, including the incomplete last page.
SORTER_MIN_CELL_WIDTH :: 260

sorter_columns :: proc(w: ^Window) -> int {
	vp_w := w.viewport.width > 0 ? w.viewport.width : DEFAULT_WINDOW_SIZE.width
	return clamp(int(vp_w - 24) / SORTER_MIN_CELL_WIDTH, 1, OUTLINE_PAGE_SIZE)
}

sorter_tile :: proc(w: ^Window, slot: int) -> dagda.Rect {
	cols := sorter_columns(w)
	vp_w := w.viewport.width > 0 ? w.viewport.width : DEFAULT_WINDOW_SIZE.width
	cell_width := (vp_w - 24) / f32(cols)
	top := w.chrome.toolbar_rect.y + w.chrome.toolbar_rect.height + 12
	bottom := w.chrome.status_rect.y - w.chrome.button_h - 16
	rows := (OUTLINE_PAGE_SIZE + cols - 1) / cols
	cell_height := max(48, (bottom - top) / f32(rows))
	across, down := slide_ratio(w.doc)
	width := max(48, min(cell_width - 54, (cell_height - 12) * across / down))
	return {12 + cell_width * f32(slot % cols) + 44,
	        top + cell_height * f32(slot / cols), width, width * down / across}
}

sorter_canvas :: proc(w: ^Window) -> dagda.Canvas {
	if w.sorter.drag.slide != 0 && (w.sorter.drag.revision != w.doc.revision || w.file.prompt != .None) {
		w.sorter.drag = {}
	}
	selected, first, end := outline_page(w)
	order, count := deck.slide_order(w.doc)
	bar_h := toolbar_required_height(w)
	st_h := status_bar_height(w, selected + 1, count)
	chrome_compute_layout(w, bar_h, st_h)
	// A keyboard-focusable command opens the selected slide with Enter.
	open_w := f32(124)
	open_h := w.chrome.button_h
	w.elements[0] = {info = {id = w.sorter.open, role = "sorter.open"}, kind = .Button,
	                 text = "Open Slide", bounds = {w.viewport.width - open_w - 16, w.chrome.status_rect.y - open_h - 8, open_w, open_h}}
	chrome_add_button_style(w, w.sorter.open, chrome_ghost_button_style(w))
	n := 1
	for id, slot in order[first:end] {
		n += thumbnail_elements(w, deck.slide_by_id(w.doc, id), first + slot, slot, sorter_tile(w, slot), w.elements[n:])
	}
	if d := w.sorter.drag; d.moving && d.gap >= 0 {
		w.shapes.graphics[0] = {id = w.sorter.marker, fill = {60, 152, 255, 255}}
		w.elements[n] = {info = {id = w.sorter.marker, role = "sorter.insertion"}, kind = .Rectangle, bounds = d.marker}
		n += 1
	}
	n += page_elements(w, first, end, count, w.elements[n:])
	n += toolbar_elements(w, w.elements[n:])
	n += status_bar_elements(w, w.elements[n:], selected + 1, count)
	return {size = w.viewport, elements = w.elements[:n]}
}

sorter_key :: proc(w: ^Window, key: sdlhost.Key) -> bool {
	d := &w.sorter.drag
	if d.slide != 0 {
		#partial switch key {
		case .Escape: d^ = {}; return true
		case .PageUp, .PageDown:
			last := (w.doc.count-1)/OUTLINE_PAGE_SIZE * OUTLINE_PAGE_SIZE
			d.page = clamp(d.page + (key == .PageUp ? -OUTLINE_PAGE_SIZE : OUTLINE_PAGE_SIZE), 0, last)
			d.gap = -1
			return true
		case: return false
		}
	}
	at := deck.slide_index(w.doc, w.selected)
	for bind in SORTER_KEY_BINDINGS {
		if bind.key != key {
			continue
		}
		cols := sorter_columns(w)
		switch bind.action {
		case .Left:      at -= 1
		case .Right:     at += 1
		case .Up:        if at >= cols { at -= cols }
		case .Down:      if (at/cols+1)*cols < w.doc.count { at = min(w.doc.count-1, at+cols) }
		case .First:     at = 0
		case .Last:      at = w.doc.count-1
		case .Page_Up:   at -= OUTLINE_PAGE_SIZE
		case .Page_Down: at += OUTLINE_PAGE_SIZE
		case .Delete:    return command_run(w, .Delete, .Local)
		case .Close:     return sorter_toggle(w)
		}
		w.selected = w.doc.order[clamp(at, 0, w.doc.count-1)]
		return true
	}
	return false
}

sorter_drop :: proc(w: ^Window, p: dagda.Point) -> (gap: int, marker: dagda.Rect) {
	_, first, end := outline_page(w)
	for slot in 0..<OUTLINE_PAGE_SIZE {
		r := sorter_tile(w, slot)
		if p.x < r.x-44 || p.x > r.x+r.width+8 || p.y < r.y-3 || p.y > r.y+r.height+6 { continue }
		// Empty cells on the last page append after its final slide.
		if first+slot >= end {
			last := sorter_tile(w, end-first-1)
			return end, {last.x+last.width+2, last.y, 4, last.height}
		}
		after := p.x >= r.x+r.width/2
		x := after ? r.x+r.width+2 : r.x-6
		return first+slot+int(after), {x, r.y, 4, r.height}
	}
	return -1, {}
}

sorter_pointer :: proc(w: ^Window, ev: sdlhost.Pointer_Event) -> bool {
	d := &w.sorter.drag
	switch ev.phase {
	case .Press:
		if !ev.has_target { return false }
		s, f := deck.field_by_id(w.doc, ev.target_id)
		if f == nil || f != deck.title_field(s) {
			s, f = deck.field_by_id(w.doc, ev.target_id ~ w.thumbs.mask)
			if f == nil || f != &s.notes { return false }
		}
		w.selected = s.id
		_, first, _ := outline_page(w)
		d^ = {slide=s.id, revision=w.doc.revision, press=ev.point, clicks=sdlhost.current_pointer_clicks(), gap=-1, page=first}
		return true
	case .Cancel:
		if d.slide == 0 { return false }
		d^ = {}
		return true
	case .Move, .Release:
		if d.slide == 0 { return false }
		previous := d^
		dx, dy := ev.point.x-d.press.x, ev.point.y-d.press.y
		d.moving = d.moving || dx*dx+dy*dy >= 16
		if d.moving { d.gap, d.marker = sorter_drop(w,ev.point) }
		if ev.phase == .Move {
			return d.moving != previous.moving || d.gap != previous.gap || d.marker != previous.marker
		}
		drag := d^
		d^ = {}
		if drag.moving && drag.gap >= 0 && drag.revision == w.doc.revision {
			from := deck.slide_index(w.doc, drag.slide)
			to := drag.gap - int(from < drag.gap)
			deck.move_slide(w.doc, drag.slide, to, PERSON, undoable=true)
		} else if !drag.moving && drag.clicks == 2 && drag.revision == w.doc.revision {
			w.selected = drag.slide
			sorter_toggle(w)
		}
		return true
	}
	return false
}
