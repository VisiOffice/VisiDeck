package main

// Slide Master view (View > Slide Master): the deck's master and its
// layouts, edited in place. A rail on the left lists the master and,
// indented under it, each layout with the slides that use it; the canvas
// shows the one selected, with its background, art and placeholders.
// Placeholders and art are selected, moved and resized like objects on a
// slide; Insert adds shapes, pictures, text boxes and placeholders to it;
// the Format commands and Design themes edit the master's text styles and
// theme. Every change is one undo step (deck/master_edit.odin) and shows
// at once on every slide that uses the master or layout.
//
// Close Master View, or Escape with nothing selected, returns to Normal
// View on the slide that was selected. Present closes Slide Master view
// first and presents from that slide.

import "core:fmt"
import "core:strings"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

MASTER_ROWS :: 1 + deck.MAX_MASTER_LAYOUTS
MASTER_RAIL_WIDTH :: f32(260)

ROLE_MASTER_ROW :: "master.row"
ROLE_MASTER_CLOSE :: "master.close"
ROLE_MASTER_SHEET :: "master.sheet"
ROLE_MASTER_BACKGROUND :: "master.background_picture"
ROLE_MASTER_PLACEHOLDER :: "master.placeholder"
ROLE_MASTER_PLACEHOLDER_FRAME :: "master.placeholder_frame"
ROLE_MASTER_ART :: "master.art"
ROLE_MASTER_TEXT_BOX :: "master.text_box"
ROLE_MASTER_ART_TEXT :: "master.art_text"
ROLE_MASTER_INHERITED :: "master.inherited_art"
ROLE_MASTER_RENAME :: "master.rename"

Master_Row_Command :: enum {
	Add_Layout,
	Duplicate_Layout,
	Rename_Layout,
	Delete_Layout,
}

MASTER_ROW_LABELS :: [Master_Row_Command]string{
	.Add_Layout = "Add Layout",
	.Duplicate_Layout = "Duplicate Layout",
	.Rename_Layout = "Rename Layout",
	.Delete_Layout = "Delete Layout",
}

MASTER_ROW_ROLES :: [Master_Row_Command]string{
	.Add_Layout = "master.add_layout",
	.Duplicate_Layout = "master.duplicate_layout",
	.Rename_Layout = "master.rename_layout",
	.Delete_Layout = "master.delete_layout",
}

// Insert > Placeholder, in its order.
PLACEHOLDER_CHOICES :: [?]deck.Placeholder_Type{.Title, .Object, .Body, .Picture, .Date, .Footer, .Slide_Number}
PLACEHOLDER_CHOICE_LABELS :: [len(PLACEHOLDER_CHOICES)]string{"Title", "Content", "Text", "Picture", "Date", "Footer", "Slide Number"}
PLACEHOLDER_CHOICE_ROLES :: [len(PLACEHOLDER_CHOICES)]string{
	"insert.placeholder_title", "insert.placeholder_content", "insert.placeholder_text", "insert.placeholder_picture",
	"insert.placeholder_date", "insert.placeholder_footer", "insert.placeholder_slide_number",
}
ROLE_INSERT_PLACEHOLDER :: "insert.placeholder"

Master_Drag :: struct {
	id:       dagda.Object_Id,
	edge:     sdlhost.Edge_Region,
	press:    dagda.Point,
	revision: dagda.Revision,
	moving:   bool,
	original, preview: deck.Box_Rect,
}

Master_View :: struct {
	active:   bool,
	owner:    u64,             // the master or layout on the canvas
	selected: dagda.Object_Id, // one of its placeholders or art, or 0
	drag:     Master_Drag,
	renaming: deck.Layout_Id,
	// View IDs.
	command, placeholder_command, close, sheet, background, rename: dagda.Object_Id,
	placeholder_items: [len(PLACEHOLDER_CHOICES)]dagda.Object_Id,
	frames:            [deck.MAX_PLACEHOLDERS]dagda.Object_Id,
	inherited:         [deck.MAX_ART_OBJECTS]dagda.Object_Id,
	inherited_text:    [deck.MAX_ART_OBJECTS]dagda.Object_Id,
	art_text:          [deck.MAX_ART_OBJECTS]dagda.Object_Id,
	row_items:         [MASTER_ROWS][Master_Row_Command]dagda.Object_Id,
	// What the host borrows, and this frame's layout.
	placeholder_menu: [len(PLACEHOLDER_CHOICES)]sdlhost.Menu_Item,
	row_menus:        [MASTER_ROWS][len(Master_Row_Command)]sdlhost.Menu_Item,
	row_text:         [MASTER_ROWS][160]u8,
	rows:             [MASTER_ROWS]u64,
	row_count:        int,
	sheet_rect:       dagda.Rect,
}

// master_view_ids lists every view ID Slide Master view keeps.
master_view_ids :: proc(w: ^Window, out: ^[dynamic]^dagda.Object_Id) {
	v := &w.master_view
	for id in ([?]^dagda.Object_Id{&v.command, &v.placeholder_command, &v.close, &v.sheet, &v.background, &v.rename}) { append(out, id) }
	for &id in v.placeholder_items { append(out, &id) }
	for &id in v.frames { append(out, &id) }
	for &id in v.inherited { append(out, &id) }
	for &id in v.inherited_text { append(out, &id) }
	for &id in v.art_text { append(out, &id) }
	for &row in v.row_items { for &id in row { append(out, &id) } }
}

// master_view_keep_ids keeps the view IDs no document ID has claimed.
master_view_keep_ids :: proc(w: ^Window, used: ^map[dagda.Object_Id]bool) {
	ids := make([dynamic]^dagda.Object_Id, context.temp_allocator)
	master_view_ids(w, &ids)
	for id in ids {
		if used^[id^] { id^ = 0 } else if id^ != 0 { used^[id^] = true }
	}
}

// master_view_assign_ids gives every view ID still 0 a free one.
master_view_assign_ids :: proc(w: ^Window, next: ^dagda.Object_Id, used: ^map[dagda.Object_Id]bool) {
	ids := make([dynamic]^dagda.Object_Id, context.temp_allocator)
	master_view_ids(w, &ids)
	for id in ids {
		if id^ != 0 { continue }
		for used^[next^] { next^ += 1 }
		id^ = next^
		used^[id^] = true
		next^ += 1
	}
}

// master_view_open switches to Slide Master view on the selected slide's
// layout.
master_view_open :: proc(w: ^Window) -> bool {
	if w.master_view.active || len(w.doc.masters) == 0 { return false }
	if w.sorter.active { sorter_toggle(w) }
	painter_cancel(w)
	find_reset(w)
	w.master_view.active = true
	w.master_view.owner = u64(w.doc.masters[0].id)
	if s := deck.slide_by_id(w.doc, w.selected); s != nil {
		if _, l := deck.find_layout(w.doc, s.layout_id); l != nil { w.master_view.owner = u64(l.id) }
	}
	w.master_view.selected, w.master_view.drag, w.master_view.renaming = 0, {}, 0
	w.box.selected, w.box.drag = 0, {}
	w.box.multi.count, w.box.multi.moving = 0, false
	w.thumbs.navigating = false
	w.keyboard.canvas_active = false
	w.format.selection, w.format.typing = {}, nil
	w.appearance.panel = nil
	w.chrome.layout_menu_open = false
	return true
}

// master_view_close returns to Normal View on the slide that was selected.
master_view_close :: proc(w: ^Window) -> bool {
	if !w.master_view.active { return false }
	w.master_view.active = false
	w.master_view.selected, w.master_view.drag, w.master_view.renaming = 0, {}, 0
	w.appearance.panel = nil
	w.keyboard.canvas_active = false
	return true
}

master_view_toggle :: proc(w: ^Window) -> bool {
	return w.master_view.active ? master_view_close(w) : master_view_open(w)
}

// master_view_settle keeps the owner and selection pointing at what the
// document holds after an undo, an agent's edit or an open.
master_view_settle :: proc(w: ^Window) {
	v := &w.master_view
	if len(w.doc.masters) == 0 { v.active = false; return }
	obj := deck.locate_master_object(w.doc, v.owner)
	if obj.kind != .Master && obj.kind != .Layout {
		v.owner = u64(w.doc.masters[0].id)
		v.selected, v.drag = 0, {}
	}
	if v.selected != 0 && master_object_owner(w.doc, v.selected) != v.owner { v.selected = 0 }
	if v.drag.id != 0 && (v.drag.revision != w.doc.revision || v.drag.id != v.selected) { v.drag = {} }
	if v.renaming != 0 {
		if _, l := deck.find_layout(w.doc, v.renaming); l == nil { v.renaming = 0 }
	}
	// The rail's rows: the master, then its layouts.
	m, _ := deck.owner_master_layout(w.doc, v.owner)
	v.rows[0], v.row_count = u64(m.id), 1
	for &l in m.layouts {
		if v.row_count >= MASTER_ROWS { break }
		v.rows[v.row_count] = u64(l.id)
		v.row_count += 1
	}
}

// master_object_owner is the master or layout a placeholder or art object
// belongs to, or 0.
master_object_owner :: proc(d: ^deck.Deck, id: dagda.Object_Id) -> u64 {
	obj := deck.locate_master_object(d, u64(id))
	if obj.kind != .Placeholder && obj.kind != .Art { return 0 }
	m := &d.masters[obj.master]
	return obj.layout < 0 ? u64(m.id) : u64(m.layouts[obj.layout].id)
}

// master_object_rect is where a placeholder or art object of a master or
// layout is, in EMU.
master_object_rect :: proc(d: ^deck.Deck, id: dagda.Object_Id) -> (deck.Box_Rect, bool) {
	obj := deck.locate_master_object(d, u64(id))
	if obj.kind == .None || obj.kind == .Master || obj.kind == .Layout { return {}, false }
	m := &d.masters[obj.master]
	if obj.kind == .Art {
		_, art := deck.art_object(d, id)
		return art.kind == .Shape ? art.shape.rect : art.box.field.rect, true
	}
	if obj.layout < 0 { return m.placeholders[obj.index].rect, true }
	l := &m.layouts[obj.layout]
	ph := l.placeholders[obj.index]
	return deck.layout_placeholder_rect(m, l, ph.kind, ph.index), true
}

master_view_row_label :: proc(w: ^Window, row: int, id: u64) -> string {
	buf := w.master_view.row_text[row][:]
	m, l := deck.owner_master_layout(w.doc, id)
	if l == nil {
		return fmt.bprintf(buf, "%s Master", deck.name_string(&m.name))
	}
	order, count := deck.slide_order(w.doc)
	b := strings.builder_from_bytes(buf)
	fmt.sbprintf(&b, "%s", deck.name_string(&l.name))
	used := 0
	for sid, i in order[:count] {
		s := deck.slide_by_id(w.doc, sid)
		if s == nil || s.layout_id != l.id { continue }
		if used == 0 { fmt.sbprintf(&b, " · slide %d", i + 1) } else if used < 6 { fmt.sbprintf(&b, ", %d", i + 1) } else if used == 6 { fmt.sbprintf(&b, ", …") }
		used += 1
	}
	if used == 0 { fmt.sbprintf(&b, " · unused") }
	return strings.to_string(b)
}

// placeholder_prompt is the text a placeholder shows in Slide Master view.
placeholder_prompt :: proc(kind: deck.Placeholder_Type) -> string {
	switch kind {
	case .Title: return "Click to edit title style"
	case .Body, .Object, .Subtitle: return "Click to edit text styles"
	case .Picture: return "Picture"
	case .Date: return "Date"
	case .Footer: return "Footer"
	case .Slide_Number: return "Slide number"
	}
	return ""
}

master_view_sheet :: proc(area: dagda.Rect, d: ^deck.Deck) -> dagda.Rect {
	across, down := slide_ratio(d)
	width := min(area.width, area.height * across / down)
	height := width * down / across
	return {area.x + (area.width - width) * 0.5, area.y + (area.height - height) * 0.5, width, height}
}

// master_drag_rect is the rectangle a drag from original by (dx, dy) EMU
// on edge gives.
master_drag_rect :: proc(original: deck.Box_Rect, edge: sdlhost.Edge_Region, dx, dy: i32) -> deck.Box_Rect {
	r := original
	MIN :: i32(91_440)
	#partial switch edge {
	case .Interior, .Border:
		r.x += dx
		r.y += dy
		return r
	}
	left := edge == .NW || edge == .W || edge == .SW
	right := edge == .NE || edge == .E || edge == .SE
	top := edge == .NW || edge == .N || edge == .NE
	bottom := edge == .SW || edge == .S || edge == .SE
	if left { d := min(dx, r.width - MIN); r.x += d; r.width -= d }
	if right { r.width = max(MIN, r.width + dx) }
	if top { d := min(dy, r.height - MIN); r.y += d; r.height -= d }
	if bottom { r.height = max(MIN, r.height + dy) }
	return r
}

master_view_canvas :: proc(w: ^Window) -> dagda.Canvas {
	v := &w.master_view
	master_view_settle(w)
	d := w.doc
	order, count := deck.slide_order(d)
	index := max(0, deck.slide_index(d, w.selected))
	bar_h := toolbar_required_height(w)
	st_h := status_bar_height(w, index + 1, count)
	chrome_compute_layout(w, bar_h, st_h)
	t := w.chrome.tokens
	top := w.chrome.toolbar_rect.y + w.chrome.toolbar_rect.height + 8
	bottom := w.chrome.status_rect.y - 8
	n := 0

	// The rail: the master, then its layouts indented under it.
	row_h := clamp((bottom - top) / f32(v.row_count), 26, 40)
	visible := max(1, int((bottom - top) / row_h))
	selected_row := 0
	for id, i in v.rows[:v.row_count] { if id == v.owner { selected_row = i } }
	first := clamp(selected_row - visible / 2, 0, max(0, v.row_count - visible))
	for row in first ..< min(v.row_count, first + visible) {
		id := v.rows[row]
		indent := row == 0 ? f32(0) : f32(18)
		bounds := dagda.Rect{8 + indent, top + f32(row - first) * row_h, MASTER_RAIL_WIDTH - indent, row_h - 4}
		if v.renaming != 0 && u64(v.renaming) == id {
			_, l := deck.find_layout(d, v.renaming)
			w.elements[n] = {info = {id = v.rename, role = ROLE_MASTER_RENAME}, kind = .Label, text = deck.name_string(&l.name), bounds = bounds}
			chrome_add_label_style(w, v.rename, {box = .None, color = t.text, font_size = w.chrome.control_px, align = .Left, valign = .Middle, inset = 8})
			chrome_add_a11y(w, {id = v.rename, role = .Text_Field, name = "Layout name"})
			n += 1
			continue
		}
		w.elements[n] = {info = {id = dagda.Object_Id(id), role = ROLE_MASTER_ROW}, kind = .Button, text = master_view_row_label(w, row, id), bounds = bounds}
		style := chrome_ghost_button_style(w, id == v.owner)
		style.align, style.inset = .Left, 8
		chrome_add_button_style(w, dagda.Object_Id(id), style)
		n += 1
	}

	// Close Master View, above the canvas.
	close_w := f32(170)
	area_x := 8 + MASTER_RAIL_WIDTH + 16
	w.elements[n] = {info = {id = v.close, role = ROLE_MASTER_CLOSE}, kind = .Button, text = "Close Master View",
		bounds = {w.viewport.width - close_w - 16, top, close_w, w.chrome.button_h}}
	chrome_add_button_style(w, v.close, chrome_ghost_button_style(w))
	n += 1

	area := dagda.Rect{area_x, top + w.chrome.button_h + 8, max(80, w.viewport.width - area_x - 16), max(45, bottom - top - w.chrome.button_h - 8)}
	sheet := master_view_sheet(area, w.doc)
	v.sheet_rect = sheet
	n += master_view_sheet_elements(w, sheet, w.elements[n:])

	n += toolbar_elements(w, w.elements[n:])
	n += status_bar_elements(w, w.elements[n:], index + 1, count)
	_ = order
	return {size = w.viewport, elements = w.elements[:n]}
}

// master_view_sheet_elements draws the owner on sheet: background, the
// master's art under a layout's, the owner's own art, its placeholders and
// the selection.
@(private = "file")
master_view_sheet_elements :: proc(w: ^Window, sheet: dagda.Rect, out: []dagda.Canvas_Element) -> int {
	v := &w.master_view
	d := w.doc
	m, l := deck.owner_master_layout(d, v.owner)
	if m == nil { return 0 }
	// The editor's and the first thumbnail's backdrop runs (no thumbnail is
	// drawn here): the sheet, background, both art lists and the frames.
	graphics, images := master_view_tables(w)
	labels, _ := backdrop_labels(w)
	if len(graphics) < 2 + 2 * deck.MAX_ART_OBJECTS + deck.MAX_PLACEHOLDERS || len(labels) < 2 * deck.MAX_ART_OBJECTS { return 0 }
	gi, li, n := 0, 0, 0
	defer w.backdrop_text_used += li
	emu := sheet_emu_scale(d, sheet)
	text_scale := sheet_point_scale(d, sheet)

	bg := deck.owner_background(d, v.owner)
	graphics[gi] = {id = v.sheet, fill = bg.color}
	gi += 1
	out[n] = {info = {id = v.sheet, role = ROLE_MASTER_SHEET}, kind = .Rectangle, bounds = sheet}
	n += 1
	if pic, rect, ok := deck.owner_background_picture(d, v.owner); ok && w.shapes.picture_views != nil {
		size := deck.slide_size_of(w.doc)
		bounds := thumbnail_clip(deck.slide_bounds(deck.visible_picture_rect(rect, size.x, size.y), sheet, size), sheet)
		source := picture_view(w.shapes.picture_views, pic, rect, deck.visible_picture_rect(rect, size.x, size.y), bounds)
		if len(source.bytes) > 0 {
			images[gi] = source
			graphics[gi] = {id = v.background, image_id = source.id, image_fit = .Stretch}
			gi += 1
			out[n] = {info = {id = v.background, role = ROLE_MASTER_BACKGROUND}, kind = .Image, bounds = bounds}
			n += 1
		}
	}

	kinds := [deck.Shape_Kind]dagda.Element_Kind{.Rectangle = .Rectangle, .Ellipse = .Ellipse, .Line = .Line, .Picture = .Image}
	inherited, own := deck.owner_art(d, v.owner)
	for list, pass in ([2][]deck.Art_Object{inherited, own}) {
		text_ids := pass == 0 ? v.inherited_text[:] : v.art_text[:]
		for &obj, i in list {
			if i >= deck.MAX_ART_OBJECTS || n + 2 > len(out) { break }
			id := pass == 0 ? v.inherited[i] : deck.art_object_id(&obj)
			rect := obj.kind == .Shape ? obj.shape.rect : obj.box.field.rect
			if pass == 1 && v.drag.moving && v.drag.id == id { rect = v.drag.preview }
			bounds := deck.slide_bounds(rect, sheet, deck.slide_size_of(w.doc))
			text_owner := pass == 0 ? l : nil
			if pass == 1 { text_owner = l }
			if obj.kind == .Text_Box {
				rc := deck.resolve_character_in(d, m, text_owner, 0, {}, default_size = obj.box.default_size)
				labels[li] = {id = id, style = {box = .None, color = rc.color, font_size = max(4, f32(rc.size) / 100 * text_scale), align = .Left, valign = .Top}}
				li += 1
				chrome_add_slide_family(w, id)
				role := pass == 0 ? ROLE_MASTER_INHERITED : ROLE_MASTER_TEXT_BOX
				out[n] = {info = {id = id, role = role}, kind = .Label, text = string(obj.box.field.text), bounds = turn_text(&w.shape_paths, id, obj.box.transform, bounds, bounds)}
				n += 1
				continue
			}
			sh := &obj.shape
			whole := bounds
			g := sdlhost.Graphic{
				id            = id,
				fill          = deck.resolve_color_in(m, l, sh.fill),
				stroke        = deck.resolve_color_in(m, l, sh.outline),
				stroke_width  = f32(sh.outline_width) * emu,
				corner_radius = f32(sh.corner_radius) * emu,
				start         = {f32(sh.line_ends & 1), f32((sh.line_ends >> 1) & 1)},
				end           = {f32((sh.line_ends >> 2) & 1), f32((sh.line_ends >> 3) & 1)},
			}
			if sh.kind == .Line {
				bounds = line_bounds(bounds, g.stroke_width)
			} else if sh.kind == .Picture {
				pic := deck.picture_by_hash(d, sh.image)
				if pic == nil || w.shapes.picture_views == nil { continue }
				shown := sh^
				shown.rect = rect
				size := deck.slide_size_of(w.doc)
				full, visible := deck.picture_draw_rects(shown, size.x, size.y)
				bounds = deck.slide_bounds(visible, sheet, size)
				source := picture_view(w.shapes.picture_views, pic, full, visible, bounds, picture_flip(sh^))
				if len(source.bytes) == 0 { continue }
				images[gi] = source
				g.image_id = source.id
				g.image_fit = .Stretch
			}
			kind := kinds[sh.kind]
			if deck.is_preset(sh^) {
				moved := sh^
				moved.rect = rect
				if pb, ok := shape_path(&w.shape_paths, id, moved, bounds, g.stroke_width, sheet); ok {
					kind, bounds, g.corner_radius = .Path, pb, 0
				}
			}
			if gi < len(graphics) { graphics[gi] = g; gi += 1 }
			out[n] = {info = {id = id, role = pass == 0 ? ROLE_MASTER_INHERITED : ROLE_MASTER_ART}, kind = kind, bounds = turn_shape(&w.shape_paths, id, sh^, whole, bounds, kind)}
			n += 1
			if deck.shape_takes_text(sh.kind) && sh.has_text && len(sh.text.text) > 0 && li < len(labels) {
				tid := text_ids[i]
				rc := deck.resolve_character_in(d, m, l, 0, {}, is_shape = true, shape_fill = sh.fill)
				px := max(f32(4), f32(deck.shape_text_points(sh)) * text_scale)
				moved := sh^
				moved.rect = rect
				area := deck.slide_bounds(deck.resolve_shape_text_rect(moved, deck.resolve_body_props(d, nil, sh.text.body_props, is_shape = true)), sheet, deck.slide_size_of(w.doc))
				labels[li] = {id = tid, style = {box = .None, color = rc.color, font_size = px, align = .Center, valign = .Middle, inset = 0}}
				li += 1
				chrome_add_slide_family(w, tid)
				out[n] = {info = {id = tid, role = ROLE_MASTER_ART_TEXT}, kind = .Label, text = string(sh.text.text), bounds = turn_text(&w.shape_paths, tid, sh.transform, whole, area)}
				n += 1
			}
		}
	}

	// Placeholders: a frame and the prompt in the style the slides get.
	Ph :: struct { id: dagda.Object_Id, kind: deck.Placeholder_Type, index: u32, rect: deck.Box_Rect }
	phs: [deck.MAX_PLACEHOLDERS]Ph
	count := 0
	if l == nil {
		for ph in m.placeholders { if count < len(phs) { phs[count] = {ph.id, ph.kind, ph.index, ph.rect}; count += 1 } }
	} else {
		for ph in l.placeholders { if count < len(phs) { phs[count] = {ph.id, ph.kind, ph.index, deck.layout_placeholder_rect(m, l, ph.kind, ph.index)}; count += 1 } }
	}
	frame_color := dagda.Color{150, 156, 168, 255}
	for ph, i in phs[:count] {
		if n + 2 > len(out) { break }
		rect := ph.rect
		if v.drag.moving && v.drag.id == ph.id { rect = v.drag.preview }
		bounds := deck.slide_bounds(rect, sheet, deck.slide_size_of(w.doc))
		graphics[gi] = {id = v.frames[i], stroke = frame_color, stroke_width = 1}
		gi += 1
		out[n] = {info = {id = v.frames[i], role = ROLE_MASTER_PLACEHOLDER_FRAME}, kind = .Rectangle, bounds = bounds}
		n += 1
		look := deck.placeholder_look_in(d, m, l, ph.kind, ph.index)
		base: f32 = ph.kind == .Title ? PRESENT_TITLE_FONT_SIZE : PRESENT_BODY_FONT_SIZE
		px := max(4, base * text_scale * look.scale)
		slot := THUMB_STYLES_START + i
		text := placeholder_prompt(ph.kind)
		w.label_styles[slot] = {id = ph.id, style = {box = .None, color = look.color, font_size = px, align = .Left, valign = ph.kind == .Title ? .Middle : .Top, inset = 6}}
		set_styled(w, slot, ph.id, {}, text_scale, px, len(text), &look)
		out[n] = {info = {id = ph.id, role = ROLE_MASTER_PLACEHOLDER}, kind = .Label, text = text, bounds = bounds}
		chrome_add_a11y(w, {id = ph.id, role = .Text_Field, name = placeholder_a11y_name(ph.kind)})
		n += 1
	}

	// The selection's frame and handles, and the zones that make its edges
	// move and resize it.
	if v.selected != 0 && n + BOX_DECORATIONS <= len(out) {
		rect, ok := master_object_rect(d, v.selected)
		if ok {
			if v.drag.moving && v.drag.id == v.selected { rect = v.drag.preview }
			r := deck.slide_bounds(rect, sheet, deck.slide_size_of(w.doc))
			ids: [BOX_DECORATIONS]dagda.Object_Id
			for color, i in w.box.decorations[:BOX_DECORATIONS] { ids[i] = color.id }
			chrome_add_graphic(w, {id = ids[0], stroke = t_accent(w), stroke_width = 2})
			out[n] = {info = {id = ids[0], role = "master.frame"}, kind = .Frame, bounds = r}
			n += 1
			for edge, i in BOX_HANDLES {
				out[n] = {info = {id = ids[i + 1], role = "master.handle"}, kind = .Handle, bounds = sdlhost.edge_handle_bounds(r, 8, edge)}
				n += 1
			}
			w.shapes.zones[0] = {id = v.selected, band = 6, handle_size = 8}
		}
	}
	return n
}

@(private = "file")
master_view_tables :: proc(w: ^Window) -> ([]sdlhost.Graphic, []sdlhost.Image_Source) {
	if w.backdrop_base == 0 || BACKDROP_GRAPHIC_START + 2 * BACKDROP_IDS > min(len(w.shapes.graphics), len(w.shapes.images)) { return nil, nil }
	w.backdrop_drawn[0], w.backdrop_drawn[1] = true, true
	return w.shapes.graphics[BACKDROP_GRAPHIC_START:][:2 * BACKDROP_IDS], w.shapes.images[BACKDROP_GRAPHIC_START:][:2 * BACKDROP_IDS]
}

@(private = "file")
t_accent :: proc(w: ^Window) -> dagda.Color { return w.chrome.tokens.accent }

// master_view_hit maps a pressed element to the placeholder or art object
// of the owner it shows, or 0 for the sheet and inherited art.
master_view_hit :: proc(w: ^Window, id: dagda.Object_Id) -> dagda.Object_Id {
	v := &w.master_view
	if master_object_owner(w.doc, id) == v.owner { return id }
	_, own := deck.owner_art(w.doc, v.owner)
	for tid, i in v.art_text {
		if tid == id && i < len(own) { return deck.art_object_id(&own[i]) }
	}
	return 0
}

master_view_is_canvas :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	v := &w.master_view
	if id == v.sheet || id == v.background { return true }
	for f in v.frames { if f == id { return true } }
	for f in v.inherited { if f == id { return true } }
	for f in v.inherited_text { if f == id { return true } }
	return master_view_hit(w, id) != 0
}

master_view_pointer :: proc(w: ^Window, ev: sdlhost.Pointer_Event) -> bool {
	v := &w.master_view
	drag := &v.drag
	switch ev.phase {
	case .Press:
		if !ev.has_target || !master_view_is_canvas(w, ev.target_id) { return false }
		hit := master_view_hit(w, ev.target_id)
		if hit == 0 {
			changed := v.selected != 0
			v.selected, drag^ = 0, {}
			w.keyboard.canvas_active = true
			return changed || true
		}
		// A press inside a selected text box places the caret.
		if hit == v.selected && ev.region == .Interior {
			if _, art := deck.art_object(w.doc, hit); art != nil && art.kind == .Text_Box { return false }
		}
		v.selected = hit
		w.keyboard.canvas_active = true
		rect, _ := master_object_rect(w.doc, hit)
		edge := ev.target_id == hit ? ev.region : sdlhost.Edge_Region.Interior
		drag^ = {id = hit, edge = edge, press = ev.point, revision = w.doc.revision, original = rect, preview = rect}
		return true
	case .Cancel:
		if drag.id == 0 { return false }
		drag^ = {}
		return true
	case .Move, .Release:
		if drag.id == 0 { return false }
		if drag.revision != w.doc.revision { drag^ = {}; return true }
		sheet := v.sheet_rect
		if sheet.width <= 0 { return false }
		dx, dy := ev.point.x - drag.press.x, ev.point.y - drag.press.y
		drag.moving = drag.moving || dx * dx + dy * dy >= 9
		if drag.moving {
			slide_w, slide_h := deck.slide_dimensions(w.doc)
			ex := i32(f64(dx) * f64(slide_w) / f64(sheet.width))
			ey := i32(f64(dy) * f64(slide_h) / f64(sheet.height))
			drag.preview = master_drag_rect(drag.original, drag.edge, ex, ey)
		}
		if ev.phase == .Move { return drag.moving }
		done := drag^
		drag^ = {}
		if done.moving && done.preview != done.original {
			deck.set_master_object_rect(w.doc, done.id, done.preview, PERSON)
		}
		return true
	}
	return false
}

master_view_key :: proc(w: ^Window, key: sdlhost.Key, mods: sdlhost.Key_Mods) -> bool {
	v := &w.master_view
	master_view_settle(w)
	if key == .Escape && mods == {} {
		if v.renaming != 0 { v.renaming = 0; return true }
		if v.drag.id != 0 { v.drag = {}; return true }
		if v.selected != 0 { v.selected = 0; return true }
		return master_view_close(w)
	}
	if mods - {.Shift} != {} { return false }
	if v.selected != 0 {
		step := mods == {.Shift} ? i32(10 * BOX_NUDGE_EMU) : i32(BOX_NUDGE_EMU)
		dx, dy: i32
		#partial switch key {
		case .Delete:
			if mods != {} { return false }
			id := v.selected
			if deck.delete_master_object(w.doc, id, PERSON).changed { v.selected = 0; return true }
			return false
		case .Left: dx = -step
		case .Right: dx = step
		case .Up: dy = -step
		case .Down: dy = step
		case: return false
		}
		rect, ok := master_object_rect(w.doc, v.selected)
		if !ok { return false }
		rect.x += dx
		rect.y += dy
		return deck.set_master_object_rect(w.doc, v.selected, rect, PERSON).changed
	}
	if mods != {} { return false }
	at := 0
	for id, i in v.rows[:v.row_count] { if id == v.owner { at = i } }
	#partial switch key {
	case .Up: at -= 1
	case .Down: at += 1
	case .Home: at = 0
	case .End: at = v.row_count - 1
	case: return false
	}
	at = clamp(at, 0, max(0, v.row_count - 1))
	if v.row_count == 0 || v.rows[at] == v.owner { return false }
	v.owner, v.selected = v.rows[at], 0
	return true
}

// master_view_action handles the rail, Close Master View, Insert >
// Placeholder and the rail's context menu.
master_view_action :: proc(w: ^Window, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	v := &w.master_view
	if id == 0 { return false, false }
	actor := action_actor(origin)
	choices := PLACEHOLDER_CHOICES
	for item, i in v.placeholder_items {
		if item != id { continue }
		if !master_view_placeholder_available(w, choices[i]) { return false, true }
		new_id, res := deck.insert_placeholder(w.doc, v.owner, choices[i], {}, actor)
		if res.err != .None { return false, true }
		if origin == .Local { v.selected = new_id }
		return true, true
	}
	if !v.active { return false, false }
	master_view_settle(w)
	if id == v.close { return master_view_close(w), true }
	for row in 0 ..< v.row_count {
		if dagda.Object_Id(v.rows[row]) == id {
			if v.owner == v.rows[row] { return false, true }
			v.owner, v.selected, v.drag = v.rows[row], 0, {}
			return true, true
		}
		for cmd in Master_Row_Command {
			if v.row_items[row][cmd] == id { return master_row_run(w, v.rows[row], cmd, origin), true }
		}
	}
	return false, false
}

master_row_available :: proc(w: ^Window, owner: u64, cmd: Master_Row_Command) -> bool {
	m, l := deck.owner_master_layout(w.doc, owner)
	if m == nil { return false }
	switch cmd {
	case .Add_Layout, .Duplicate_Layout:
		if len(m.layouts) >= deck.MAX_MASTER_LAYOUTS { return false }
		return cmd == .Add_Layout || l != nil
	case .Rename_Layout: return l != nil
	case .Delete_Layout: return l != nil && len(m.layouts) > 1
	}
	return false
}

master_row_run :: proc(w: ^Window, owner: u64, cmd: Master_Row_Command, origin: sdlhost.Action_Origin) -> bool {
	v := &w.master_view
	if !master_row_available(w, owner, cmd) { return false }
	actor := action_actor(origin)
	_, l := deck.owner_master_layout(w.doc, owner)
	switch cmd {
	case .Add_Layout:
		after := l != nil ? l.id : 0
		id, res := deck.add_layout(w.doc, owner, "Custom Layout", actor, after)
		if res.err != .None { return false }
		if origin == .Local { v.owner, v.selected = u64(id), 0 }
		return true
	case .Duplicate_Layout:
		id, res := deck.duplicate_layout(w.doc, l.id, actor)
		if res.err != .None { return false }
		if origin == .Local { v.owner, v.selected = u64(id), 0 }
		return true
	case .Rename_Layout:
		// Renaming is typing into the row: a person's action.
		if origin == .Driver { return false }
		v.owner, v.selected, v.renaming = owner, 0, l.id
		return true
	case .Delete_Layout:
		id := l.id
		res := deck.delete_layout(w.doc, id, actor)
		if res.err != .None { return false }
		if v.owner == u64(id) { v.owner, v.selected = u64(w.doc.masters[0].id), 0 }
		return true
	}
	return false
}

// master_view_commit takes typed text for an art text box or the layout
// name being renamed.
master_view_commit :: proc(w: ^Window, field: dagda.Object_Id, text: string) -> (ok: bool, handled: bool) {
	v := &w.master_view
	if field == v.rename && v.renaming != 0 {
		id := v.renaming
		v.renaming = 0
		name := strings.trim_space(text)
		if name == "" { return false, true }
		return deck.rename_layout(w.doc, id, name, PERSON).err == .None, true
	}
	if _, art := deck.art_object(w.doc, field); art != nil && art.kind == .Text_Box {
		return deck.set_art_text(w.doc, field, text, PERSON).changed, true
	}
	return false, false
}

// master_view_sync_editable makes the selected art text box, and the
// layout name being renamed, editable.
master_view_sync_editable :: proc(w: ^Window, editable, multiline: []dagda.Object_Id) {
	v := &w.master_view
	if v.selected != 0 && len(editable) > 0 && len(multiline) > 0 {
		if _, art := deck.art_object(w.doc, v.selected); art != nil && art.kind == .Text_Box {
			editable[0], multiline[0] = v.selected, v.selected
		}
	}
	if v.renaming != 0 && len(editable) > 1 { editable[1] = v.rename }
}

master_view_placeholder_available :: proc(w: ^Window, kind: deck.Placeholder_Type) -> bool {
	v := &w.master_view
	if !v.active || w.file.prompt != .None { return false }
	m, l := deck.owner_master_layout(w.doc, v.owner)
	if m == nil { return false }
	if l != nil { return len(l.placeholders) < deck.MAX_PLACEHOLDERS }
	if len(m.placeholders) >= deck.MAX_PLACEHOLDERS { return false }
	// A master holds one placeholder of each kind.
	for ph in m.placeholders { if ph.kind == kind { return false } }
	return true
}

// master_view_menu_sync declares Insert > Placeholder and, in Slide Master
// view, the rail's context menus in place of the slide rows'.
master_view_menu_sync :: proc(w: ^Window) {
	v := &w.master_view
	labels := PLACEHOLDER_CHOICE_LABELS
	roles := PLACEHOLDER_CHOICE_ROLES
	for kind, i in PLACEHOLDER_CHOICES {
		v.placeholder_menu[i] = {info = {id = v.placeholder_items[i], role = roles[i]}, text = labels[i], enabled = master_view_placeholder_available(w, kind)}
	}
	if w.menus.objects != nil {
		w.menus.objects.submenus[MASTER_PLACEHOLDER_SUBMENU_INDEX] = {item_id = v.placeholder_command, items = v.placeholder_menu[:]}
	}
	if !v.active { return }
	master_view_settle(w)
	for &row in w.menus.rows { row = {} }
	row_labels := MASTER_ROW_LABELS
	row_roles := MASTER_ROW_ROLES
	// The rows before the slide menu's; a master has room for 23 layouts'
	// menus, and Slide Master view shows no slide, text or object menu.
	for row in 0 ..< min(v.row_count, SLIDE_MENU_ROW) {
		for cmd in Master_Row_Command {
			v.row_menus[row][int(cmd)] = {info = {id = v.row_items[row][cmd], role = row_roles[cmd]}, text = row_labels[cmd], enabled = master_row_available(w, v.rows[row], cmd)}
		}
		w.menus.rows[row] = {target_id = dagda.Object_Id(v.rows[row]), items = v.row_menus[row][:]}
	}
}

// master_view_command_available is a command's availability in Slide
// Master view; handled is false for those that work as in Normal View.
master_view_command_available :: proc(w: ^Window, command: Command) -> (available: bool, handled: bool) {
	v := &w.master_view
	m, l := deck.owner_master_layout(w.doc, v.owner)
	if m == nil { return false, true }
	art_count := l != nil ? len(l.art) : len(m.art)
	selected_kind := deck.locate_master_object(w.doc, u64(v.selected)).kind
	_, art := deck.art_object(w.doc, v.selected)
	#partial switch command {
	case .Undo, .Redo, .Save, .Save_As, .New, .Open, .Export, .Export_PDF, .Export_PPTX, .Export_PNG,
	     .Toggle_Toolbar, .Use_Presenter_View, .Audience_Display, .Getting_Started, .Keyboard_Shortcuts, .Report_Problem, .About,
	     .Present, .Present_First, .Appearance_Menu, .Appearance_System, .Appearance_Light, .Appearance_Dark:
		return false, false
	case .Slide_Master: return true, true
	case .Insert_Placeholder:
		for kind in PLACEHOLDER_CHOICES { if master_view_placeholder_available(w, kind) { return true, true } }
		return false, true
	case .Rectangle, .Ellipse, .Line, .Text_Box:
		return w.file.prompt == .None && art_count < deck.MAX_ART_OBJECTS, true
	case .Picture:
		return w.file.prompt == .None && w.choosing == .None && w.choose != nil && art_count < deck.MAX_ART_OBJECTS, true
	case .Shape_Delete:
		return selected_kind == .Placeholder || selected_kind == .Art, true
	case .Office_Light, .Office_Dark, .Slate, .Ocean, .Sand:
		return w.file.prompt == .None && w.choosing == .None, true
	case .Bold, .Italic, .Underline, .Strikethrough, .Smaller_Text, .Larger_Text, .Font_Family, .Point_Size, .Text_Color:
		return selected_kind == .Placeholder, true
	case .Shape_Fill, .Shape_Outline:
		return art != nil && art.kind == .Shape && art.shape.kind != .Picture && (command == .Shape_Outline || art.shape.kind != .Line), true
	}
	return false, true
}

// master_view_command_run does a command in Slide Master view; handled is
// false for those that work as in Normal View.
master_view_command_run :: proc(w: ^Window, command: Command, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	v := &w.master_view
	actor := action_actor(origin)
	#partial switch command {
	case .Slide_Master: return master_view_close(w), true
	case .Present, .Present_First:
		// A show is of the slides: leave Slide Master view first.
		if origin == .Driver { return false, true }
		master_view_close(w)
		return command_run(w, command, origin), true
	case .Insert_Placeholder: return false, true // The host opens the submenu.
	case .Rectangle, .Ellipse, .Line:
		kind := command == .Rectangle ? deck.Shape_Kind.Rectangle : command == .Ellipse ? deck.Shape_Kind.Ellipse : deck.Shape_Kind.Line
		sh := default_shape(kind, w.doc.theme, deck.slide_size_of(w.doc))
		sh.fill, sh.outline = deck.color_scheme(.Accent1), deck.color_scheme(kind == .Line ? .Accent3 : .Accent2)
		if kind == .Line { sh.fill = deck.color_transparent() }
		id, res := deck.insert_art(w.doc, v.owner, {kind = .Shape, shape = sh}, actor)
		if res.err != .None { return false, true }
		if origin == .Local { v.selected = id }
		return true, true
	case .Text_Box:
		art := deck.Art_Object{kind = .Text_Box, box = {field = {rect = {3_048_000, 2_971_800, 3_048_000, 914_400}}, default_size = 1800}}
		id, res := deck.insert_art(w.doc, v.owner, art, actor)
		if res.err != .None { return false, true }
		if origin == .Local { v.selected = id }
		return true, true
	case .Picture:
		w.shapes.picture_actor = actor
		return window_choose_file(w, .Picture), true
	case .Shape_Delete:
		id := v.selected
		if !deck.delete_master_object(w.doc, id, actor).changed { return false, true }
		v.selected = 0
		return true, true
	case .Office_Light, .Office_Dark, .Slate, .Ocean, .Sand:
		m, _ := deck.owner_master_layout(w.doc, v.owner)
		return deck.apply_master_theme(w.doc, u64(m.id), command_theme(command), actor).changed, true
	case .Bold, .Italic, .Underline, .Strikethrough:
		look := master_view_selected_look(w)
		edit: deck.Text_Style_Edit
		if command == .Bold { edit.bold = !look.bold }
		if command == .Italic { edit.italic = !look.italic }
		if command == .Underline { edit.underline = !look.underline }
		if command == .Strikethrough { edit.strikethrough = !look.strikethrough }
		return deck.set_text_style(w.doc, v.selected, 0, edit, actor).changed, true
	case .Smaller_Text, .Larger_Text:
		size := master_view_selected_size(w)
		step := command == .Larger_Text ? 200 : -200
		return deck.set_text_style(w.doc, v.selected, 0, {size = u16(clamp(int(size) + step, 100, 40000))}, actor).changed, true
	case .Font_Family, .Point_Size, .Text_Color, .Shape_Fill, .Shape_Outline:
		w.appearance.panel = appearance_kind(command)
		return true, true
	}
	return false, false
}

master_view_selected_look :: proc(w: ^Window) -> deck.Placeholder_Look {
	obj := deck.locate_master_object(w.doc, u64(w.master_view.selected))
	if obj.kind != .Placeholder { return {} }
	m := &w.doc.masters[obj.master]
	if obj.layout < 0 {
		ph := m.placeholders[obj.index]
		return deck.placeholder_look_in(w.doc, m, nil, ph.kind, ph.index)
	}
	l := &m.layouts[obj.layout]
	ph := l.placeholders[obj.index]
	return deck.placeholder_look_in(w.doc, m, l, ph.kind, ph.index)
}

master_view_selected_size :: proc(w: ^Window) -> u16 {
	obj := deck.locate_master_object(w.doc, u64(w.master_view.selected))
	if obj.kind != .Placeholder { return 0 }
	m := &w.doc.masters[obj.master]
	kind: deck.Placeholder_Type
	index: u32
	l: ^deck.Layout
	if obj.layout < 0 { kind, index = m.placeholders[obj.index].kind, m.placeholders[obj.index].index }
	else { l = &m.layouts[obj.layout]; kind, index = l.placeholders[obj.index].kind, l.placeholders[obj.index].index }
	return deck.resolve_character_in(w.doc, m, l, 0, {}, is_placeholder = true, ph_kind = kind, ph_index = index).size
}

// master_view_apply_family, _size and _color are the Format pickers in
// Slide Master view: the selected placeholder's style, or the selected
// art shape's fill and outline.
master_view_apply_family :: proc(w: ^Window, name: string, actor: deck.Actor) -> bool {
	return deck.set_text_style(w.doc, w.master_view.selected, 0, {family = name}, actor).err == .None
}

master_view_apply_size :: proc(w: ^Window, name: string, actor: deck.Actor) -> bool {
	size, _ := deck.parse_points(name)
	return deck.set_text_style(w.doc, w.master_view.selected, 0, {size = size}, actor).err == .None
}

master_view_apply_color :: proc(w: ^Window, k: Appearance, color: dagda.Color, actor: deck.Actor) -> bool {
	id := w.master_view.selected
	switch k {
	case .Text: return deck.set_text_style(w.doc, id, 0, {ink = deck.ink_value(color)}, actor).err == .None
	case .Fill: return deck.set_art_colors(w.doc, id, deck.color_from_rgba(color), deck.color_inherit(), actor).err == .None
	case .Outline: return deck.set_art_colors(w.doc, id, deck.color_inherit(), deck.color_from_rgba(color), actor).err == .None
	case .Family, .Size, .Default:
	}
	return false
}

master_view_appearance_available :: proc(w: ^Window, k: Appearance) -> bool {
	switch k {
	case .Default: return false
	case .Family: available, _ := master_view_command_available(w, .Font_Family); return available
	case .Size: available, _ := master_view_command_available(w, .Point_Size); return available
	case .Text: available, _ := master_view_command_available(w, .Text_Color); return available
	case .Fill: available, _ := master_view_command_available(w, .Shape_Fill); return available
	case .Outline: available, _ := master_view_command_available(w, .Shape_Outline); return available
	}
	return false
}

// master_view_picture_chosen inserts a chosen picture as art, a quarter of
// the slide wide and centred.
master_view_picture_chosen :: proc(w: ^Window, path: string) {
	bytes, ok := read_picture_file(w, path)
	if !ok { return }
	defer delete(bytes)
	if len(bytes) > deck.MAX_PICTURE_BYTES {
		w.shapes.picture_too_large = true
		w.shapes.picture_error_revision = w.doc.revision
		file_set_message(w, "")
		return
	}
	pw, ph, sized := deck.picture_dimensions(bytes)
	if !sized || pw <= 0 || ph <= 0 {
		file_set_message(w, "Choose a PNG or JPEG picture.")
		return
	}
	sw, sh_h := deck.slide_dimensions(w.doc)
	width := i32(sw / 4)
	height := i32(i64(width) * i64(ph) / i64(pw))
	rect := deck.Box_Rect{(sw - width) / 2, (sh_h - height) / 2, width, max(1, height)}
	art := deck.Art_Object{kind = .Shape, shape = {kind = .Picture, rect = rect}}
	id, res := deck.insert_art(w.doc, w.master_view.owner, art, w.shapes.picture_actor, bytes)
	if res.err == .None && w.shapes.picture_actor == PERSON { w.master_view.selected = id }
}
