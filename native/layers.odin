package main

import "dagda:dagda"
import "dagda:dagda/sdlhost"
import sdl "vendor:sdl3"
import deck "../deck"

LAYER_STYLES :: THUMB_STYLES_START+2*OUTLINE_PAGE_SIZE+(1+OUTLINE_PAGE_SIZE)*deck.MAX_SLIDE_SHAPES
Layer_View :: enum { Editor, Thumbnail, Present }
Placement :: struct { id: dagda.Object_Id, active, down: bool, press: dagda.Point }

place_pointer :: proc(w: ^Window, ev: sdlhost.Pointer_Event) -> bool {
	p := &w.placement
	switch ev.phase {
	case .Press:
		if ev.target_id != p.id { p.active = false; return true }
		p.press, p.down = ev.point, true
	case .Move: return p.down
	case .Cancel: p.active, p.down = false, false
	case .Release:
		if !p.down { return false }
		p.active, p.down = false, false
		sheet := editor_slide_bounds(w)
		x0 := clamp(p.press.x-sheet.x, 0, sheet.width-1)
		y0 := clamp(p.press.y-sheet.y, 0, sheet.height-1)
		x1 := clamp(ev.point.x-sheet.x, 0, sheet.width)
		y1 := clamp(ev.point.y-sheet.y, 0, sheet.height)
		sx, sy := f32(deck.SLIDE_WIDTH_EMU)/sheet.width, f32(deck.SLIDE_HEIGHT_EMU)/sheet.height
		rect := deck.Box_Rect{i32(min(x0, x1)*sx), i32(min(y0, y1)*sy), max(i32(BOX_MIN_EMU), i32(abs(x1-x0)*sx)), max(i32(BOX_MIN_EMU), i32(abs(y1-y0)*sy))}
		if abs(x1-x0)<3 && abs(y1-y0)<3 { rect.width, rect.height = 3_810_000, 762_000 }
		id, err := deck.insert_text_box(w.doc, w.selected, rect, PERSON)
		if err == .None { w.box.selected = id; w.thumbs.navigating = false }
	}
	return true
}

active_box :: proc(w: ^Window) -> dagda.Object_Id {
	if w.box.selected != 0 { return w.box.selected }
	if f, _, _ := format_selection(w); f != nil && f.info.role != deck.ROLE_NOTES { return f.info.id }
	return 0
}

layer_command_available :: proc(w: ^Window, id: dagda.Object_Id, c: Command) -> bool {
	if w.file.prompt != .None || w.sorter.active || w.presenting { return false }
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil { return false }
	i := deck.layer_index(s, id)
	if i<0 { return false }
	#partial switch c {
	case .Center_On_Slide, .Middle_On_Slide: return true
	case .Fill_Slide:
		_, sh, _ := deck.find_shape(w.doc, id)
		return sh != nil && sh.kind == .Picture
	case .Forward, .Front: return i+1<deck.layer_count(s)
	case .Backward, .Back: return i>0
	case .Duplicate_Box: return deck.text_box(s, id) != nil && deck.layer_count(s)<deck.MAX_LAYERS
	case .Shape_Delete: return id != s.title.info.id && id != s.body.info.id
	}
	return false
}

run_layer_command :: proc(w: ^Window, id: dagda.Object_Id, c: Command, actor: deck.Actor) -> bool {
	if !layer_command_available(w, id, c) { return false }
	s, revision := deck.object_revision(w.doc, id)
	target := dagda.Action_Target{id = id, base_revision = revision}
	i := deck.layer_index(s, id)
	#partial switch c {
	case .Center_On_Slide, .Middle_On_Slide:
		rect: deck.Box_Rect
		if _, shape, _ := deck.find_shape(w.doc, id); shape != nil {
			rect = shape.rect
		} else {
			_, field := deck.field_by_id(w.doc, id)
			if field == nil { return false }
			rect = field.rect
		}
		if c == .Center_On_Slide {
			rect.x = (deck.SLIDE_WIDTH_EMU - rect.width) / 2
		} else {
			rect.y = (deck.SLIDE_HEIGHT_EMU - rect.height) / 2
		}
		return deck.set_box_rect(w.doc, target, rect, actor).changed
	case .Fill_Slide:
		result := deck.fill_slide(w.doc, target, actor)
		if result.err == .Invalid_Position {
			file_set_message(w, "This picture is too wide or tall to fill the slide at its original proportions.")
			return true
		}
		return result.changed
	case .Front: i = deck.layer_count(s)-1
	case .Back: i = 0
	case .Forward: i += 1
	case .Backward: i -= 1
	case .Shape_Delete:
		if deck.text_box(s, id) == nil { return deck.delete_shape(w.doc, target, actor).changed }
		i = -1
	case .Duplicate_Box:
		b := deck.text_box(s, id)
		copy, err := deck.insert_text_box(w.doc, s.id, box_offset(b.field.rect, .Border, 95250, 95250), actor, b)
		if err == .None { w.box.selected = copy }
		return err == .None
	}
	return deck.change_layer(w.doc, target, i, actor).changed
}

// Arrange the existing graphic and placeholder elements and the independent
// fields in document order. The final element is also Dagda's first hit target.
finish_layers :: proc(w: ^Window, s: ^deck.Slide, sheet: dagda.Rect, out: []dagda.Canvas_Element, count: int, title, body: dagda.Object_Id, view: Layer_View) -> int {
	n := count
	mask := view == .Editor ? dagda.Object_Id(0) : w.thumbs.mask
	colors := deck.palette(w.doc.theme)
	j := 0
	for &box in s.boxes {
		if !box.live { continue }
		f := &box.field
		id := f.info.id~mask
		rect := f.rect
		if view != .Present && w.box.drag.target.id == f.info.id { rect = w.box.drag.preview }
		bounds := deck.slide_bounds(rect, sheet)
		role := deck.ROLE_TEXT_BOX
		if view == .Thumbnail { bounds = thumbnail_clip(bounds, sheet); role = "thumbnail.text_box" }
		if view == .Present { role = "present.text_box" }
		out[n] = {info = {id = id, role = role}, kind = .Label, text = string(f.text), bounds = bounds}
		n += 1
		at := THUMB_STYLES_START+2*OUTLINE_PAGE_SIZE+w.box_styles_used
		w.box_styles_used += 1
		w.label_styles[at] = {id = id, style = {box = .None, color = colors.body, font_size = max(4, f32(box.default_points)*sheet.width/960), valign = .Top, align = .Left}}
		// Read-only labels already use the box default from their label style.
		default_size := view == .Editor ? (w.label_styles[at].style.font_size.? or_else 0) : 0
		set_styled(w, at, id, f.format, sheet.width / 960, default_size, len(f.text))
		if view == .Editor {
			w.placeholders[2+j] = {id = id, text = "Click to add text"}
			w.shapes.zones[len(s.shapes)+2+j] = {id = id, band = 3, handle_size = BOX_HANDLE_SIZE}
			w.field_colors[3+j] = {id = id, text = sdl.Color{colors.body.r, colors.body.g, colors.body.b, 255}, background = sdl.Color{}, border = sdl.Color{0, 0, 0, 0}}
			chrome_add_a11y(w, {id = id, role = .Text_Field, name = "Text box"})
		}
		j += 1
	}
	ordered: [deck.MAX_LAYERS]dagda.Canvas_Element
	k := 0
	for i in 0..<deck.layer_count(s) {
		id := deck.layer_id(s, i)
		if !deck.layer_visible(s, id) { continue }
		view_id := id
		if id == s.title.info.id { view_id = title } else if id == s.body.info.id { view_id = body }
		else if view == .Thumbnail || (view == .Present && deck.text_box(s, id) != nil) { view_id = id~mask }
		for e in out[:n] {
			if e.info.id == view_id { ordered[k] = e; k += 1; break }
		}
	}
	copy(out, ordered[:k])
	return k
}

ARRANGE_COMMANDS :: [?]Command{.Front, .Back, .Forward, .Backward, .Fill_Slide}
Object_Menus :: struct {
	rows: [2*OUTLINE_PAGE_SIZE+deck.MAX_LAYERS]sdlhost.Context_Menu,
	items: [deck.MAX_LAYERS][len(ARRANGE_COMMANDS)]sdlhost.Menu_Item,
}

object_menu_sync :: proc(w: ^Window) {
	if w.sorter.active || w.presenting { return }
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil { return }
	for slot in 0..<deck.layer_count(s) {
		id := deck.layer_id(s, slot)
		if !deck.layer_visible(s, id) { continue }
		items := &w.menus.objects.items[slot]
		for c, i in ARRANGE_COMMANDS {
			roles := [?]string{"object.bring_to_front","object.send_to_back","object.bring_forward","object.send_backward","object.fill_slide"}
			items[i].info.role = roles[i]
			items[i].text = command_label(w, c)
			items[i].enabled = layer_command_available(w, id, c)
		}
		_, shape, _ := deck.find_shape(w.doc, id)
		n := len(items)
		if shape == nil || shape.kind != .Picture { n -= 1 }
		target := id == s.title.info.id ? headline_id(w, id) : id
		w.menus.rows[2*OUTLINE_PAGE_SIZE+slot] = {target_id = target, items = items[:n]}
	}
}
