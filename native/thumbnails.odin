package main

import "core:fmt"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

THUMB_ROWS :: 6
THUMB_COLUMN_WIDTH :: 172
THUMB_STYLES_START :: 5 // Present labels and editor placeholders precede the previews.
THUMB_PARTS :: 5 // number, sheet, two text labels and the hit surface
THUMB_GRAPHICS :: OUTLINE_PAGE_SIZE * (deck.MAX_SLIDE_SHAPES + 1)
THUMB_GRAPHIC_START :: deck.MAX_SLIDE_SHAPES + 1

// The host borrows stable slices. One allocation covers the largest visible
// page; neither changing page nor dragging resizes these buffers.
Canvas_Storage :: struct {
	elements: [ELEMENT_COUNT]dagda.Canvas_Element,
	graphics: [THUMB_GRAPHIC_START+THUMB_GRAPHICS]sdlhost.Graphic,
	images: [THUMB_GRAPHIC_START+THUMB_GRAPHICS]sdlhost.Image_Source,
}

Thumbnails :: struct {
	mask: dagda.Object_Id,
	numbers: [OUTLINE_PAGE_SIZE][4]u8,
	graphics_used: int,
	navigating: bool,
}

// XOR preserves object identity through reordering, restacking and pagination.
// Choose a namespace disjoint from every live, undoable, future and view ID.
// Usually the first mask works, including for decks with arbitrary 64-bit IDs.
thumbnail_namespace :: proc(w: ^Window, ids: ^deck.Ids, occupied: ^map[dagda.Object_Id]bool) {
	occupied^[0] = true
	for id in ids.structural[:ids.n] { occupied^[dagda.Object_Id(id)] = true }
	for id in ids.notes[:ids.note_count] { occupied^[dagda.Object_Id(id)] = true }
	for id in ids.bodies[:ids.body_count] { occupied^[dagda.Object_Id(id)] = true }
	for id in ids.shapes { occupied^[dagda.Object_Id(id)] = true }
	for &removed in ids.deleted {
		s := &removed.slide
		occupied^[dagda.Object_Id(s.id)] = true
		occupied^[s.title.info.id] = true
		occupied^[s.body.info.id] = true
		occupied^[s.notes.info.id] = true
	}
	mask := w.thumbs.mask
	for {
		if mask != 0 {
			free := true
			for id in occupied^ {
				if occupied^[id ~ mask] {
					free = false
					break
				}
			}
			if free { break }
		}
		mask += 0x9e37_79b9_7f4a_7c15
	}
	w.thumbs.mask = mask
}

thumbnail_bounds :: proc(slot, count: int) -> dagda.Rect {
	rows := min(THUMB_ROWS, count)
	height := min(f32(128), (432 - f32(rows-1)*6) / f32(rows))
	width := height * 16/9
	col := slot / THUMB_ROWS
	return {50 + f32(col)*THUMB_COLUMN_WIDTH, OUTLINE_TOP + f32(slot%THUMB_ROWS)*(height+6), width, height}
}

thumbnail_clip :: proc(rect, sheet: dagda.Rect) -> dagda.Rect {
	x, y := max(rect.x, sheet.x), max(rect.y, sheet.y)
	return {x, y, max(0, min(rect.x+rect.width, sheet.x+sheet.width)-x),
		max(0, min(rect.y+rect.height, sheet.y+sheet.height)-y)}
}

thumbnail_elements :: proc(w: ^Window, s: ^deck.Slide, index, slot, count: int, out: []dagda.Canvas_Element) -> (n: int) {
	mask := w.thumbs.mask
	sheet := thumbnail_bounds(slot, count)
	colors := deck.palette(w.doc.theme)
	number := fmt.bprintf(w.thumbs.numbers[slot][:], "%d", index+1)
	out[n] = {info = {id = s.notes.info.id ~ mask, role = "thumbnail.number"}, kind = .Button, text = number,
		bounds = {sheet.x-48, sheet.y, 46, 28}}
	n += 1
	bg := dagda.Object_Id(s.id) ~ mask
	out[n] = {info = {id = bg, role = "thumbnail.background"}, kind = .Rectangle, bounds = sheet}
	w.shapes.graphics[THUMB_GRAPHIC_START+w.thumbs.graphics_used] = {id=bg, fill=colors.background}
	w.thumbs.graphics_used += 1
	n += 1

	for field, i in ([2]^deck.Field{&s.title, &s.body}) {
		id := field.info.id ~ mask
		rect := field.rect
		if field.info.id == w.box.drag.target.id { rect = w.box.drag.preview }
		bounds := thumbnail_clip(deck.slide_bounds(rect, sheet), sheet)
		role := i == 0 ? "thumbnail.title" : "thumbnail.body"
		out[n] = {info = {id=id, role=role}, kind=.Label, text=string(field.text), bounds=bounds}
		w.label_styles[THUMB_STYLES_START+2*slot+i] = {
			id = id,
			style = {
				box = .None, align = .Left, valign = i == 0 ? .Middle : .Top,
				color = i == 0 ? colors.title : colors.body,
				font_size = max(5, sheet.width * (i == 0 ? 0.051 : 0.035)),
			},
		}
		n += 1
	}
	n += shape_elements(w, s.id, sheet, out[n:], false, thumbnail=true)
	// One transparent hit surface keeps right-click, driver edits and selection
	// attached to the document title, wherever the pointer lands in the picture.
	out[n] = {info=s.title.info, kind=.Rectangle, text=string(s.title.text), bounds=sheet}
	n += 1
	if w.selected == s.id {
		out[n] = {info={id=w.mark_id, role=ROLE_SELECTED}, kind=.Frame, bounds=sheet}
		n += 1
	}
	return
}

thumbnail_key :: proc(w: ^Window, key: sdlhost.Key) -> bool {
	index := deck.slide_index(w.doc, w.selected)
	count := deck.slide_count(w.doc)
	switch key {
	case .Left: index -= 1
	case .Right: index += 1
	case .Home: index = 0
	case .End: index = count-1
	case .PageUp: index -= OUTLINE_PAGE_SIZE
	case .PageDown: index += OUTLINE_PAGE_SIZE
	case .Escape, .Space: return false
	}
	order, _ := deck.slide_order(w.doc)
	w.selected = order[clamp(index, 0, count-1)]
	return true
}
