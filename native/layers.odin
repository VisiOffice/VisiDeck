package main

import "dagda:dagda"
import "dagda:dagda/sdlhost"
import sdl "vendor:sdl3"
import deck "../deck"

LAYER_STYLES :: THUMB_STYLES_START+2*OUTLINE_PAGE_SIZE+(1+OUTLINE_PAGE_SIZE)*(deck.MAX_SLIDE_SHAPES+deck.MAX_PLACEHOLDERS)+FOOTER_STYLES
Layer_View :: enum { Editor, Thumbnail }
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
		slide_w, slide_h := deck.slide_dimensions(w.doc)
		sx, sy := f32(slide_w)/sheet.width, f32(slide_h)/sheet.height
		rect := deck.Box_Rect{i32(min(x0, x1)*sx), i32(min(y0, y1)*sy), max(i32(BOX_MIN_EMU), i32(abs(x1-x0)*sx)), max(i32(BOX_MIN_EMU), i32(abs(y1-y0)*sy))}
		if abs(x1-x0)<3 && abs(y1-y0)<3 { rect.width, rect.height = 3_810_000, 762_000 }
		id, err := deck.insert_text_box(w.doc, w.selected, rect, PERSON)
		if err == .None { select_frame(w, id); w.thumbs.navigating = false }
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
	group := window_is_group(w, id)
	if i<0 && !group { return false }
	multi := w.box.multi.count > 1 && object_selected(w, id)
	#partial switch c {
	case .Distribute_Horizontal, .Distribute_Vertical:
		if w.box.multi.count < 3 { return false }
		buf: [deck.MAX_LAYERS]dagda.Object_Id
		return len(unlocked_objects(w, selected_objects(w), buf[:])) >= 3
	case .Align_Left_Edge, .Align_Right_Edge, .Align_Top, .Align_Bottom, .Center_On_Slide, .Middle_On_Slide:
		return multi ? selection_has_unlocked(w) : !object_locked(w, id)
	case .Duplicate_Box: return deck.text_box(s, id) != nil && deck.layer_count(s)<deck.MAX_LAYERS
	}
	// A locked object cannot be restacked, refilled or deleted.
	if object_locked(w, id) { return false }
	// On a slide with groups an object or group restacks among its siblings (#85).
	if len(s.groups) > 0 {
		#partial switch c {
		case .Forward, .Front, .Backward, .Back:
			kids: [deck.MAX_LAYERS + deck.MAX_SLIDE_GROUPS]dagda.Object_Id
			n := deck.group_children(s, deck.group_of(s, id), kids[:])
			at := -1
			for k, j in kids[:n] { if k == id { at = j } }
			return at >= 0 && (c == .Forward || c == .Front ? at + 1 < n : at > 0)
		case .Shape_Delete: if group { return true }
		case .Fill_Slide: if group { return false }
		}
	}
	#partial switch c {
	case .Fill_Slide:
		_, sh, _ := deck.find_shape(w.doc, id)
		return sh != nil && sh.kind == .Picture
	case .Forward, .Front: return i+1<deck.layer_count(s)
	case .Backward, .Back: return i>0
	case .Shape_Delete: return deck.placeholder_by_id(s, id) == nil
	}
	return false
}

run_layer_command :: proc(w: ^Window, id: dagda.Object_Id, c: Command, actor: deck.Actor) -> bool {
	if !layer_command_available(w, id, c) { return false }
	s, revision := deck.object_revision(w.doc, id)
	target := dagda.Action_Target{id = id, base_revision = revision}
	i := deck.layer_index(s, id)
	#partial switch c {
	case .Align_Left_Edge, .Align_Right_Edge, .Align_Top, .Align_Bottom, .Center_On_Slide, .Middle_On_Slide, .Distribute_Horizontal, .Distribute_Vertical:
		if actor == PERSON && w.box.multi.count > 1 { return arrange_selection(w, selected_objects(w), c, actor) }
		return arrange_selection(w, []dagda.Object_Id{id}, c, actor)
	case .Fill_Slide:
		result := deck.fill_slide(w.doc, target, actor)
		if result.err == .Invalid_Position {
			file_set_message(w, "This picture is too wide or tall to fill the slide at its original proportions.")
			return true
		}
		return result.changed
	}
	if len(s.groups) > 0 {
		#partial switch c {
		case .Front, .Back, .Forward, .Backward:
			ops := #partial [Command]deck.Restack_Op{.Front = .Front, .Back = .Back, .Forward = .Forward, .Backward = .Backward}
			return deck.group_restack(w.doc, s.id, id, ops[c], actor).changed
		case .Shape_Delete:
			if window_is_group(w, id) { return deck.group_delete(w.doc, s.id, []dagda.Object_Id{id}, actor).changed }
		}
	}
	#partial switch c {
	case .Front: i = deck.layer_count(s)-1
	case .Back: i = 0
	case .Forward: i += 1
	case .Backward: i -= 1
	case .Shape_Delete:
		if deck.text_box(s, id) == nil { return deck.delete_shape(w.doc, target, actor).changed }
		i = -1
	case .Duplicate_Box:
		b := deck.text_box(s, id)
		copy, err := deck.insert_text_box(w.doc, s.id, box_offset(b.field.rect, .Border, 95250, 95250, deck.slide_size_of(w.doc)), actor, b)
		if err == .None { select_frame(w, copy) }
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
	it := 0
	for t in deck.next_free_text(w.doc, s, &it) {
		f := t.field
		id := f.info.id~mask
		rect := preview_rect(w, f.info.id, f.rect)
		bounds := deck.slide_bounds(rect, sheet, deck.slide_size_of(w.doc))
		role := t.box != nil ? deck.ROLE_TEXT_BOX : deck.ROLE_PLACEHOLDER
		if view == .Thumbnail { bounds = thumbnail_clip(bounds, sheet); role = t.box != nil ? "thumbnail.text_box" : "thumbnail.placeholder" }
		out[n] = {info = {id = id, role = role}, kind = .Label, text = string(f.text), bounds = bounds}
		n += 1
		at := THUMB_STYLES_START+2*OUTLINE_PAGE_SIZE+w.box_styles_used
		w.box_styles_used += 1
		look := deck.Placeholder_Look{color = colors.body, scale = 1}
		if t.placeholder != nil { look = deck.placeholder_look(w.doc, s, t.placeholder.kind, t.placeholder.index) }
		// A placeholder's default size is already the size its master and
		// layout give it.
		box_pt := f32(t.default_size) / 100.0 * (t.placeholder != nil ? 1 : look.scale)
		w.label_styles[at] = {id = id, style = {box = .None, color = look.color, font_size = max(4, box_pt*sheet_point_scale(w.doc, sheet)), valign = .Top, align = .Left}}
		if view == .Thumbnail {
			// The editor's own fields are editable and lay out from the
			// top; a thumbnail is a label and can sit where the text does.
			out[n-1].bounds, w.label_styles[at].style.valign = place_text(w, w.doc, s, f.info.id, out[n-1].bounds, string(f.text), max(4, box_pt*sheet_point_scale(w.doc, sheet)), .Top)
		}
		// A turned text box turns, except while its text is being edited:
		// Dagda places the caret and selection in upright bounds.
		if t.box != nil && deck.transformed(t.box.transform) && !(view == .Editor && w.format.selection.active && w.format.selection.id == id) {
			whole := deck.slide_bounds(rect, sheet, deck.slide_size_of(w.doc))
			out[n-1].bounds = turn_text(&w.shape_paths, id, t.box.transform, whole, view == .Thumbnail ? out[n-1].bounds : whole)
		}
		// Read-only labels already use the box default from their label style.
		default_size := view == .Editor ? (w.label_styles[at].style.font_size.? or_else 0) : 0
		set_styled(w, at, id, f.format, sheet_point_scale(w.doc, sheet), default_size, len(f.text), &look)
		if view == .Editor {
			w.placeholders[2+j] = {id = id, text = "Click to add text"}
			if w.painter.mode == .Off {
				w.shapes.zones[len(s.shapes)+2+j] = {id = id, band = editor_edge_band(w), handle_size = editor_handle_size(w)}
			}
			w.field_colors[3+j] = {id = id, text = sdl.Color{look.color.r, look.color.g, look.color.b, 255}, background = sdl.Color{}, border = sdl.Color{0, 0, 0, 0}}
			// The object's own name when it has one; the host keeps the
			// name past this frame, so it is a constant or window storage.
			chrome_add_a11y(w, {id = id, role = .Text_Field, name = object_a11y_name(w, s, f.info.id, t.box != nil ? "Text box" : placeholder_a11y_name(t.placeholder.kind))})
		}
		j += 1
	}
	ordered: [3 * deck.MAX_LAYERS]dagda.Canvas_Element
	k := 0
	labels := w.shape_text.emitted
	w.shape_text.emitted = 0
	for i in 0..<deck.layer_count(s) {
		id := deck.layer_id(s, i)
		// A hidden object is not drawn, so a click on its place hits what is behind.
		// Layers (layers_view.odin) draws a hidden card's objects under a veil.
		if !deck.layer_shown(s, id) && !(view == .Editor && layers_shows_hidden(w, s, id)) { continue }
		view_id := id
		if id == deck.title_field(s).info.id { view_id = title } else if id == deck.body_field(s).info.id { view_id = body }
		else if view == .Thumbnail { view_id = id~mask }
		// A preset's outline goes right under its shape (#53).
		if view == .Editor && w.shape_paths.mask != 0 {
			outline := id ~ w.shape_paths.mask
			for e in out[:n] {
				if e.info.id == outline && e.kind == .Path { ordered[k] = e; k += 1; break }
			}
		}
		for e in out[:n] {
			if e.info.id == view_id { ordered[k] = e; k += 1; break }
		}
		// A shape's text label goes right above the shape.
		if labels > 0 && view_id != title && view_id != body && !deck.is_free_text(s, id) {
			text_id := view_id ~ w.shape_text.mask
			for e in out[:n] {
				if e.info.id == text_id && e.kind == .Label { ordered[k] = e; k += 1; labels -= 1; break }
			}
		}
	}
	out_n := 0
	border_zone_idx := 0
	emit_borders := view == .Editor && w.painter.mode == .Off
	band := emit_borders ? editor_edge_band(w) : 0
	for el in ordered[:k] {
		out[out_n] = el
		out_n += 1
		if !emit_borders { continue }
		doc_id := el.info.id == title ? deck.title_field(s).info.id : el.info.id
		slot := object_menu_slot_for(w, doc_id)
		if slot == nil || slot.kind != .Text { continue }
		r := el.bounds
		// A turned box is moved by the edges of the upright box around it.
		if b := deck.text_box(s, doc_id); b != nil && b.transform.rotation != 0 {
			r = deck.slide_bounds(deck.transformed_bounds(b.transform, b.field.rect), sheet, deck.slide_size_of(w.doc))
		}
		if r.width <= 0 || r.height <= 0 { continue }
		bw := min(band, r.width * 0.5)
		bh := min(band, r.height * 0.5)
		strips := [4]dagda.Rect{
			{r.x, r.y, r.width, bh},
			{r.x, r.y + r.height - bh, r.width, bh},
			{r.x, r.y + bh, bw, max(0, r.height - 2 * bh)},
			{r.x + r.width - bw, r.y + bh, bw, max(0, r.height - 2 * bh)},
		}
		for rect, side in strips {
			bid := slot.border_ids[side]
			if bid == 0 || rect.width <= 0 || rect.height <= 0 { continue }
			out[out_n] = {info = {id = bid}, kind = .Rectangle, bounds = rect}
			out_n += 1
			if deck.MAX_LAYERS + border_zone_idx < len(w.shapes.zones) {
				w.shapes.zones[deck.MAX_LAYERS + border_zone_idx] = {id = bid, band = max(band, 1)}
				border_zone_idx += 1
			}
		}
	}
	return out_n
}

OBJECT_SUBMENU_COUNT :: 5 // Bring to Front, Send to Back, Align, Fill, Outline
OBJECT_COLOR_CHOICES :: 9
OBJECT_TOP_CAP :: 16
OBJECT_CONTROLS_MAX :: 16
// A menu slot for each object, then one for each group (#85).
OBJECT_MENU_SLOTS :: deck.MAX_LAYERS + deck.MAX_SLIDE_GROUPS
SLIDE_MENU_ITEMS :: 11
TEXT_SUBMENU_COUNT :: 3 // Font, Size, Text Color
TEXT_TOP_CAP :: 17
TEXT_FONT_CHOICES :: OPTION_CAP
TEXT_SIZE_CHOICES :: 1 + len(SIZES)
TEXT_COLOR_CHOICES :: 8
TEXT_CONTROLS_MAX :: 11
TEXT_MENU_CHECKS_CAP :: 4 + TEXT_FONT_CHOICES + TEXT_SIZE_CHOICES + TEXT_COLOR_CHOICES

SLIDE_MENU_ROW :: 2*OUTLINE_PAGE_SIZE
TEXT_MENU_ROW_START :: SLIDE_MENU_ROW + 1
TEXT_MENU_ROW_CAP :: deck.MAX_LAYERS + 1
OBJECT_MENU_ROW_START :: TEXT_MENU_ROW_START + TEXT_MENU_ROW_CAP
OBJECT_MENU_ROW_CAP :: 4 * deck.MAX_LAYERS + deck.MAX_SLIDE_GROUPS
SELECT_SUBMENU_INDEX :: 2
EXPORT_SUBMENU_INDEX :: 3
GRID_SUBMENU_INDEX :: 4        // View > Grid and Guides
GRID_CANVAS_SUBMENU_INDEX :: 5 // the slide menu's Grid and Guides, same items
GRID_SPACING_SUBMENU_INDEX :: 6
AUDIENCE_SUBMENU_INDEX :: 7     // View > Audience Display
APPEARANCE_SUBMENU_INDEX :: 8   // View > Appearance
TOOLBAR_LAYOUT_SUBMENU_INDEX :: 9 // View > Toolbar Layout
MASTER_PLACEHOLDER_SUBMENU_INDEX :: 10 // Insert > Placeholder (master_view.odin)
CHANGE_CASE_SUBMENU_INDEX :: 11 // Format > Change Case
TEXT_VALIGN_SUBMENU_INDEX :: 12 // Format > Vertical Alignment
LIST_SUBMENU_INDEX :: 13 // Format > Bullets and Numbering
SNAP_SUBMENU_INDEX :: 14 // View > Snap While Dragging
CROP_SUBMENU_INDEX :: 15 // Arrange > Crop and Fit
SLIDE_SIZE_SUBMENU_INDEX :: 16 // Design > Slide Size (slide_size.odin)
SHAPES_SUBMENU_INDEX :: 17 // Insert > Shapes (shapes.odin)
ROTATE_SUBMENU_INDEX :: 18 // Arrange > Rotate (transform.odin)
TEXT_SUBMENU_BASE :: 19
ROW_SUBMENU_BASE :: TEXT_SUBMENU_BASE + TEXT_SUBMENU_COUNT
OBJECT_SUBMENU_BASE :: ROW_SUBMENU_BASE + 2*OUTLINE_PAGE_SIZE

Text_Menu_Action :: enum {
	None,
	Cut,
	Copy,
	Paste,
	Paste_Plain,
	Select_All,
	Bold,
	Italic,
	Underline,
	Bullets,
	Increase_Indent,
	Decrease_Indent,
	Font_Menu,
	Size_Menu,
	Color_Menu,
	Link,
	Open_Link,
	Remove_Link,
}

Slide_Menu_Action :: enum {
	Paste,
	Select_All,
	New_Slide,
	Duplicate_Slide,
	Delete_Slide,
	Layout_Menu,
	Reset_Slide,
	Hide_Slide,
	Format_Background,
	Grid_Guides_Menu,
	Present,
}

Object_Menu_Kind :: enum {
	Text,    // title, body, independent text box
	Shape,   // rectangle, ellipse, line
	Picture, // picture
	Group,   // a group of objects (#85)
}

Object_Menu_Action :: enum {
	None,
	Cut,
	Copy,
	Paste,
	Edit_Text,
	Change_Picture,
	Save_As_Picture,
	Front_Menu,
	Front,
	Forward,
	Back_Menu,
	Back,
	Backward,
	Align_Menu,
	Center_On_Slide,
	Middle_On_Slide,
	Fill_Menu,
	Fill_Choice,
	Outline_Menu,
	Outline_Choice,
	Delete,
	Fill_Slide,
	Lock,
	Group,
	Ungroup,
	Crop,          // picture crop mode (#82)
	Size_Position, // the Size and Position dialog (#82)
	Alt_Text,      // a picture's Alt Text dialog (#28)
}

Object_Menu_Slot :: struct {
	owner_id:    dagda.Object_Id,
	kind:        Object_Menu_Kind,
	border_ids:  [4]dagda.Object_Id, // top, bottom, left, right border hit-strips for .Text objects
	top_count:   int,
	top:         [OBJECT_TOP_CAP]sdlhost.Menu_Item,
	top_ops:     [OBJECT_TOP_CAP]Object_Menu_Action,
	front_sub:   [2]sdlhost.Menu_Item,
	back_sub:    [2]sdlhost.Menu_Item,
	align_sub:   [2]sdlhost.Menu_Item,
	fill_sub:    [OBJECT_COLOR_CHOICES]sdlhost.Menu_Item,
	outline_sub: [OBJECT_COLOR_CHOICES]sdlhost.Menu_Item,
}

Object_Menus :: struct {
	rows:              [OBJECT_MENU_ROW_START+OBJECT_MENU_ROW_CAP]sdlhost.Context_Menu,
	row_items:         [2*OUTLINE_PAGE_SIZE][len(Slide_Command)]sdlhost.Menu_Item,
	row_layout_items:  [2*OUTLINE_PAGE_SIZE][MAX_LAYOUT_CHOICES]sdlhost.Menu_Item,
	// Entry 0 holds Slide > Layout, entry 1 binds the slide context menu's Layout
	// item to that same items slice, TEXT_SUBMENU_BASE.. hold the text menu's
	// Font/Size/Text Color submenus, ROW_SUBMENU_BASE.. the per-row
	// rail/sorter Layout submenus, and OBJECT_SUBMENU_BASE.. packed per-object submenus.
	submenus:          [OBJECT_SUBMENU_BASE+OBJECT_MENU_SLOTS*OBJECT_SUBMENU_COUNT]sdlhost.Submenu,
	slots:             [OBJECT_MENU_SLOTS]Object_Menu_Slot,
	slide_items:       [SLIDE_MENU_ITEMS]sdlhost.Menu_Item,
	text_target:       dagda.Object_Id,
	text_field_id:     dagda.Object_Id,
	text_body_count:   int,
	text_top_body:     [TEXT_TOP_CAP]sdlhost.Menu_Item,
	text_top_body_ops: [TEXT_TOP_CAP]Text_Menu_Action,
	text_plain_count:  int,
	text_top_plain:    [TEXT_TOP_CAP]sdlhost.Menu_Item,
	text_item_ids:     [Text_Menu_Action]dagda.Object_Id,
	text_font_sub:     [TEXT_FONT_CHOICES]sdlhost.Menu_Item,
	text_font_count:   int,
	text_size_sub:     [TEXT_SIZE_CHOICES]sdlhost.Menu_Item,
	text_color_sub:    [TEXT_COLOR_CHOICES]sdlhost.Menu_Item,
}

object_menu_slot_for :: proc(w: ^Window, owner_id: dagda.Object_Id) -> ^Object_Menu_Slot {
	if w == nil || owner_id == 0 || w.menus.objects == nil { return nil }
	for &slot in w.menus.objects.slots {
		if slot.owner_id == owner_id { return &slot }
	}
	return nil
}

object_menu_target_id :: proc(w: ^Window, id: dagda.Object_Id) -> dagda.Object_Id {
	if slot := object_menu_slot_for(w, id); slot != nil {
		if slot.kind == .Text { return slot.border_ids[0] }
		return id
	}
	return 0
}

border_owner :: proc(w: ^Window, id: dagda.Object_Id) -> (doc_id: dagda.Object_Id, view_id: dagda.Object_Id, ok: bool) {
	if w == nil || id == 0 || w.menus.objects == nil { return 0, 0, false }
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil { return 0, 0, false }
	for &slot in w.menus.objects.slots {
		if slot.owner_id == 0 || slot.kind != .Text { continue }
		for bid in slot.border_ids {
			if bid == id {
				vid := slot.owner_id == deck.title_field(s).info.id ? headline_id(w, slot.owner_id) : slot.owner_id
				return slot.owner_id, vid, true
			}
		}
	}
	return 0, 0, false
}

border_region :: proc(w: ^Window, doc_id: dagda.Object_Id, pt: dagda.Point) -> sdlhost.Edge_Region {
	field, ok := box_snapshot(w, doc_id)
	if !ok { return .Border }
	r := box_bounds(w, field)
	hsize := editor_handle_size(w)
	for region in ([?]sdlhost.Edge_Region{.NW, .NE, .SE, .SW, .N, .E, .S, .W}) {
		if dagda.contains(sdlhost.edge_handle_bounds(r, hsize, region), pt) {
			return region
		}
	}
	return .Border
}

slide_has_visible_objects :: proc(s: ^deck.Slide) -> bool {
	if s == nil { return false }
	for i in 0 ..< deck.layer_count(s) {
		if deck.layer_shown(s, deck.layer_id(s, i)) { return true }
	}
	return false
}

slide_menu_available :: proc(w: ^Window, op: Slide_Menu_Action) -> bool {
	if w.file.prompt != .None || w.sorter.active || w.presenting { return false }
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil { return false }
	switch op {
	case .Paste:           return (object_clipboard_has_data(w) || clipboard_picture_type(w, true) != "") && deck.layer_count(s) < deck.MAX_LAYERS
	case .Select_All:      return slide_has_visible_objects(s)
	case .New_Slide:       return command_available(w, .Add_Slide)
	case .Duplicate_Slide: return command_available(w, .Duplicate)
	case .Delete_Slide:    return command_available(w, .Delete)
	case .Layout_Menu:     return command_available(w, .Layout)
	case .Reset_Slide:     return command_available(w, .Reset)
	case .Hide_Slide:      return command_available(w, .Hide_Slide)
	case .Format_Background: return command_available(w, .Format_Background)
	case .Grid_Guides_Menu: return command_available(w, .Grid_Guides)
	case .Present:         return command_available(w, .Present)
	}
	return false
}

slide_menu_sync :: proc(w: ^Window) {
	objs := w.menus.objects
	if w.sorter.active || w.presenting || w.slide_id == 0 || deck.slide_by_id(w.doc, w.selected) == nil {
		return
	}
	object_menu_set_item(&objs.slide_items[int(Slide_Menu_Action.Paste)], "canvas.paste", "Paste", slide_menu_available(w, .Paste))
	object_menu_set_item(&objs.slide_items[int(Slide_Menu_Action.Select_All)], "canvas.select_all", "Select All", slide_menu_available(w, .Select_All))
	object_menu_set_item(&objs.slide_items[int(Slide_Menu_Action.New_Slide)], "canvas.new_slide", "New Slide", slide_menu_available(w, .New_Slide))
	object_menu_set_item(&objs.slide_items[int(Slide_Menu_Action.Duplicate_Slide)], "canvas.duplicate_slide", "Duplicate Slide", slide_menu_available(w, .Duplicate_Slide))
	object_menu_set_item(&objs.slide_items[int(Slide_Menu_Action.Delete_Slide)], "canvas.delete_slide", "Delete Slide", slide_menu_available(w, .Delete_Slide))
	object_menu_set_item(&objs.slide_items[int(Slide_Menu_Action.Layout_Menu)], "canvas.layout_menu", "Layout", slide_menu_available(w, .Layout_Menu))
	object_menu_set_item(&objs.slide_items[int(Slide_Menu_Action.Reset_Slide)], "canvas.reset_slide", "Reset Slide", slide_menu_available(w, .Reset_Slide))
	object_menu_set_item(&objs.slide_items[int(Slide_Menu_Action.Hide_Slide)], "canvas.hide_slide", HIDE_SLIDE_LABEL, slide_menu_available(w, .Hide_Slide))
	w.menus.checks[HIDE_CHECK + 1] = {id = objs.slide_items[int(Slide_Menu_Action.Hide_Slide)].info.id, checked = slide_is_hidden(w, w.selected)}
	object_menu_set_item(&objs.slide_items[int(Slide_Menu_Action.Format_Background)], "canvas.format_background", FORMAT_BACKGROUND_LABEL, slide_menu_available(w, .Format_Background))
	object_menu_set_item(&objs.slide_items[int(Slide_Menu_Action.Grid_Guides_Menu)], "canvas.grid_guides_menu", "Grid and Guides", slide_menu_available(w, .Grid_Guides_Menu))
	object_menu_set_item(&objs.slide_items[int(Slide_Menu_Action.Present)], "canvas.present", "Present from This Slide", slide_menu_available(w, .Present))
	objs.submenus[1] = {
		item_id = objs.slide_items[int(Slide_Menu_Action.Layout_Menu)].info.id,
		items   = w.slide_layout.submenus[0].items,
	}
	w.menus.rows[SLIDE_MENU_ROW] = {target_id = w.slide_id, items = objs.slide_items[:]}
}

slide_menu_run :: proc(w: ^Window, op: Slide_Menu_Action, origin: sdlhost.Action_Origin) -> bool {
	if !slide_menu_available(w, op) { return false }
	actor := action_actor(origin)
	switch op {
	case .Paste:
		select_frame(w, 0, true)
		if object_clipboard_has_data(w) { return paste_selection(w, actor) }
		return paste_clipboard_picture(w, actor, true)
	case .Select_All:
		select_objects(w, nil)
		if w.box.selected != 0 { w.keyboard.canvas_active = true }
		return true
	case .New_Slide:
		select_frame(w, 0, true)
		added, err := deck.add_slide(w.doc, NEW_SLIDE_TITLE, actor, .Title_and_Content, w.selected)
		if err != .None { return false }
		if origin == .Local {
			w.selected = added.slide
		}
		return true
	case .Duplicate_Slide:
		select_frame(w, 0, true)
		return slide_command_run(w, w.selected, .Duplicate, origin)
	case .Delete_Slide:
		select_frame(w, 0, true)
		return slide_command_run(w, w.selected, .Delete, origin)
	case .Layout_Menu, .Grid_Guides_Menu:
		return false
	case .Reset_Slide:
		select_frame(w, 0, true)
		return command_run(w, .Reset, origin)
	case .Hide_Slide:
		select_frame(w, 0, true)
		return command_run(w, .Hide_Slide, origin)
	case .Format_Background:
		select_frame(w, 0, true)
		return command_run(w, .Format_Background, origin)
	case .Present:
		select_frame(w, 0, true)
		return command_run(w, .Present, origin)
	}
	return false
}

slide_menu_action :: proc(w: ^Window, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	if id == 0 || w.menus.objects == nil { return false, false }
	if w.menus.rows[SLIDE_MENU_ROW].target_id == 0 { return false, false }
	for item, i in w.menus.objects.slide_items {
		if i == int(Slide_Menu_Action.Layout_Menu) || i == int(Slide_Menu_Action.Grid_Guides_Menu) { continue }
		if item.info.id == id {
			return slide_menu_run(w, Slide_Menu_Action(i), origin), true
		}
	}
	return false, false
}

text_menu_available :: proc(w: ^Window, op: Text_Menu_Action) -> bool {
	if w.file.prompt != .None || w.sorter.active || w.presenting { return false }
	objs := w.menus.objects
	if objs == nil || objs.text_target == 0 { return false }
	f, _, _ := format_selection(w)
	if f == nil || f.info.id != objs.text_field_id { return false }
	switch op {
	case .None:
		return false
	case .Cut, .Copy, .Paste, .Paste_Plain, .Select_All:
		state := sdlhost.current_text_command_state()
		if !state.has_field || state.field_id != objs.text_target || state.composing {
			return false
		}
		#partial switch op {
		case .Cut, .Copy:          return state.has_selection
		case .Paste, .Paste_Plain: return state.has_clipboard
		case .Select_All:          return state.has_text
		}
		return false
	case .Bold, .Italic, .Underline, .Font_Menu, .Size_Menu, .Color_Menu:
		return true
	case .Link:
		return link_available(w)
	case .Open_Link:
		return link_under_caret(w) != ""
	case .Remove_Link:
		return remove_link_available(w)
	case .Bullets, .Increase_Indent:
		lf, _, _ := list_selection(w)
		return lf != nil
	case .Decrease_Indent:
		lf, lo, hi := list_selection(w)
		if lf == nil { return false }
		_, indented := list_state(string(lf.text), lo, hi)
		return indented
	}
	return false
}

text_menu_sync :: proc(w: ^Window) {
	objs := w.menus.objects
	objs.text_target = 0
	objs.text_field_id = 0
	objs.text_body_count = 0
	objs.text_plain_count = 0
	objs.text_font_count = 0
	for &op in objs.text_top_body_ops { op = .None }
	for &chk in w.menus.checks[TEXT_CHECKS_START:ROW_CHECK_BASE] { chk = {} }
	if w.sorter.active || w.presenting || w.file.prompt != .None {
		return
	}
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil {
		return
	}

	// Determine the focused text field, if any. Availability is evaluated
	// once per frame (never per field) and shared across every visible text
	// field so right-clicking an unfocused field immediately opens the text
	// menu (merged with spelling rows on a misspelled word) as Dagda moves
	// text focus and the caret there.
	f, _, _ := format_selection(w)
	focused_target: dagda.Object_Id
	focused_field_id: dagda.Object_Id
	if f != nil {
		if f.info.role == deck.ROLE_NOTES {
			if w.notes_shown {
				focused_target = f.info.id
				focused_field_id = f.info.id
			}
		} else if deck.layer_index(s, f.info.id) >= 0 && deck.layer_visible(s, f.info.id) {
			focused_target = w.format.selection.id
			focused_field_id = f.info.id
		}
	}
	objs.text_target = focused_target
	objs.text_field_id = focused_field_id

	has_focused := focused_target != 0
	cut_ok, copy_ok, paste_ok, paste_plain_ok, select_all_ok := false, false, false, false, false
	if has_focused {
		state := sdlhost.current_text_command_state()
		if state.has_field && state.field_id == focused_target && !state.composing {
			cut_ok = state.has_selection
			copy_ok = state.has_selection
			paste_ok = state.has_clipboard
			paste_plain_ok = state.has_clipboard
			select_all_ok = state.has_text
		}
	}
	fmt_ok := has_focused
	bullets_ok, inc_indent_ok, dec_indent_ok := false, false, false
	bullets_checked := false
	is_body_focused := has_focused && field_takes_bullets(w, f)
	if is_body_focused {
		if lf, lo, hi := list_selection(w); lf != nil {
			bullets_ok = true
			inc_indent_ok = true
			bstate, indented := list_state(string(lf.text), lo, hi)
			dec_indent_ok = indented
			bullets_checked = bstate == .On
		}
	}

	n := 0
	add_body :: proc(objs: ^Object_Menus, n: ^int, op: Text_Menu_Action, role, text: string, enabled: bool) -> dagda.Object_Id {
		id := objs.text_item_ids[op]
		objs.text_top_body[n^] = {info = {id = id, role = role}, text = text, enabled = enabled}
		objs.text_top_body_ops[n^] = op
		n^ += 1
		return id
	}

	add_body(objs, &n, .Cut, "text.cut", "Cut", cut_ok)
	add_body(objs, &n, .Copy, "text.copy", "Copy", copy_ok)
	add_body(objs, &n, .Paste, "text.paste", "Paste", paste_ok)
	add_body(objs, &n, .Paste_Plain, "text.paste_plain", "Paste as Plain Text", paste_plain_ok)
	add_body(objs, &n, .Select_All, "text.select_all", "Select All", select_all_ok)
	bold_id := add_body(objs, &n, .Bold, "text.bold", "Bold", fmt_ok)
	italic_id := add_body(objs, &n, .Italic, "text.italic", "Italic", fmt_ok)
	underline_id := add_body(objs, &n, .Underline, "text.underline", "Underline", fmt_ok)
	bullets_id := add_body(objs, &n, .Bullets, "text.bullets", "Bullets", bullets_ok)
	add_body(objs, &n, .Increase_Indent, "text.increase_indent", "Increase Indent", inc_indent_ok)
	add_body(objs, &n, .Decrease_Indent, "text.decrease_indent", "Decrease Indent", dec_indent_ok)
	font_id := add_body(objs, &n, .Font_Menu, "text.font_menu", "Font", fmt_ok)
	size_id := add_body(objs, &n, .Size_Menu, "text.size_menu", "Size", fmt_ok)
	color_id := add_body(objs, &n, .Color_Menu, "text.color_menu", "Text Color", fmt_ok)
	add_body(objs, &n, .Link, "text.link", LINK_MENU_LABEL, has_focused && link_available(w))
	add_body(objs, &n, .Open_Link, "text.open_link", "Open Link", has_focused && link_under_caret(w) != "")
	add_body(objs, &n, .Remove_Link, "text.remove_link", REMOVE_LINK_MENU_LABEL, has_focused && remove_link_available(w))
	objs.text_body_count = n

	// Single-line titles, independent text boxes and speaker notes omit Bullets and Indent,
	// sharing the same item IDs and submenus.
	pn := 0
	for i in 0 ..< 8 {
		objs.text_top_plain[pn] = objs.text_top_body[i]
		pn += 1
	}
	for i in 11 ..< 17 {
		objs.text_top_plain[pn] = objs.text_top_body[i]
		pn += 1
	}
	objs.text_plain_count = pn

	chk_idx := TEXT_CHECKS_START
	set_check :: proc(w: ^Window, idx: ^int, id: dagda.Object_Id, checked: bool) {
		if id == 0 || idx^ >= ROW_CHECK_BASE { return }
		w.menus.checks[idx^] = {id = id, checked = checked}
		idx^ += 1
	}
	if has_focused {
		set_check(w, &chk_idx, bold_id, format_button_state(w, deck.BOLD) == .On)
		set_check(w, &chk_idx, italic_id, format_button_state(w, deck.ITALIC) == .On)
		set_check(w, &chk_idx, underline_id, format_button_state(w, deck.UNDERLINE) == .On)
		if is_body_focused {
			set_check(w, &chk_idx, bullets_id, bullets_checked)
		}
	}

	// Font submenu: matches Format > Font Family choices.
	font_names: [TEXT_FONT_CHOICES]string
	font_count := appearance_font_names(w, font_names[:])
	cur_family: string
	family_mixed := true
	if has_focused {
		cur_family, family_mixed = appearance_current_text_family(w)
	}
	for i in 0 ..< font_count {
		object_menu_set_item(&objs.text_font_sub[i], "text.font", font_names[i], fmt_ok)
		if has_focused {
			set_check(w, &chk_idx, objs.text_font_sub[i].info.id, !family_mixed && font_names[i] == cur_family)
		}
	}
	objs.text_font_count = font_count

	// Size submenu: matches Format > Point Size choices.
	size_buf: [32]u8
	cur_size: string
	size_mixed := true
	if has_focused {
		cur_size, size_mixed = appearance_current_text_size(w, size_buf[:])
	}
	object_menu_set_item(&objs.text_size_sub[0], "text.size", "Default", fmt_ok)
	if has_focused {
		set_check(w, &chk_idx, objs.text_size_sub[0].info.id, !size_mixed && cur_size == "Default")
	}
	for sz, i in SIZES {
		object_menu_set_item(&objs.text_size_sub[1 + i], "text.size", sz, fmt_ok)
		if has_focused {
			set_check(w, &chk_idx, objs.text_size_sub[1 + i].info.id, !size_mixed && cur_size == sz)
		}
	}

	// Text Color submenu: matches Format > Text Colour swatches.
	colors, color_names, color_count := appearance_swatch_palette(w.doc.theme, .Text)
	cur_color: dagda.Color
	color_mixed := true
	if has_focused {
		cur_color, color_mixed = appearance_current_text_color(w)
	}
	matched_color := false
	for i in 0 ..< min(color_count, TEXT_COLOR_CHOICES) {
		object_menu_set_item(&objs.text_color_sub[i], "text.color", color_names[i], fmt_ok)
		if has_focused {
			is_cur := !color_mixed && !matched_color && colors[i] == cur_color
			if is_cur { matched_color = true }
			set_check(w, &chk_idx, objs.text_color_sub[i].info.id, is_cur)
		}
	}

	objs.submenus[TEXT_SUBMENU_BASE + 0] = {item_id = font_id, items = objs.text_font_sub[:font_count]}
	objs.submenus[TEXT_SUBMENU_BASE + 1] = {item_id = size_id, items = objs.text_size_sub[:]}
	objs.submenus[TEXT_SUBMENU_BASE + 2] = {item_id = color_id, items = objs.text_color_sub[:min(color_count, TEXT_COLOR_CHOICES)]}

	// Bind the text menu to every visible text field on the current slide (and
	// speaker notes when shown).
	row_idx := 0
	if deck.layer_visible(s, deck.title_field(s).info.id) {
		if hl := headline_id(w, deck.title_field(s).info.id); hl != 0 {
			w.menus.rows[TEXT_MENU_ROW_START + row_idx] = {target_id = hl, items = objs.text_top_plain[:objs.text_plain_count]}
			row_idx += 1
		}
	}
	if deck.layer_visible(s, deck.body_field(s).info.id) {
		w.menus.rows[TEXT_MENU_ROW_START + row_idx] = {target_id = deck.body_field(s).info.id, items = objs.text_top_body[:objs.text_body_count]}
		row_idx += 1
	}
	// Further body, subtitle and content placeholders get the body's menu.
	it := 0
	for t in deck.next_free_text(w.doc, s, &it) {
		if deck.layer_visible(s, t.field.info.id) && row_idx < TEXT_MENU_ROW_CAP - 1 {
			list := t.placeholder != nil && deck.is_primary_body_kind(t.placeholder.kind)
			items := list ? objs.text_top_body[:objs.text_body_count] : objs.text_top_plain[:objs.text_plain_count]
			w.menus.rows[TEXT_MENU_ROW_START + row_idx] = {target_id = t.field.info.id, items = items}
			row_idx += 1
		}
	}
	if w.shape_text.editing != 0 && row_idx < TEXT_MENU_ROW_CAP - 1 {
		w.menus.rows[TEXT_MENU_ROW_START + row_idx] = {target_id = shape_text_view_id(w, w.shape_text.editing), items = objs.text_top_plain[:objs.text_plain_count]}
		row_idx += 1
	}
	if w.notes_shown && s.notes.info.id != 0 {
		w.menus.rows[TEXT_MENU_ROW_START + row_idx] = {target_id = s.notes.info.id, items = objs.text_top_plain[:objs.text_plain_count]}
		row_idx += 1
	}
}

text_menu_run :: proc(w: ^Window, op: Text_Menu_Action, origin: sdlhost.Action_Origin) -> bool {
	if !text_menu_available(w, op) { return false }
	switch op {
	case .None, .Font_Menu, .Size_Menu, .Color_Menu:
		return false
	case .Cut:             return sdlhost.invoke_text_command(.Cut)
	case .Copy:            return sdlhost.invoke_text_command(.Copy)
	case .Paste:           return sdlhost.invoke_text_command(.Paste)
	case .Paste_Plain:     return paste_plain_text(w)
	case .Select_All:      return sdlhost.invoke_text_command(.Select_All)
	case .Bold:            return command_run(w, .Bold, origin)
	case .Italic:          return command_run(w, .Italic, origin)
	case .Underline:       return command_run(w, .Underline, origin)
	case .Bullets:         return command_run(w, .Bullets, origin)
	case .Increase_Indent: return command_run(w, .Increase_Indent, origin)
	case .Decrease_Indent: return command_run(w, .Decrease_Indent, origin)
	case .Link:            return link_open_dialog(w)
	case .Open_Link:       return link_open_under_caret(w)
	case .Remove_Link:     return link_remove_command(w, origin)
	}
	return false
}

text_menu_action :: proc(w: ^Window, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	if id == 0 || w.menus.objects == nil { return false, false }
	objs := w.menus.objects
	if objs.text_body_count == 0 { return false, false }
	for item, i in objs.text_top_body[:objs.text_body_count] {
		if item.info.id == id {
			return text_menu_run(w, objs.text_top_body_ops[i], origin), true
		}
	}
	actor := action_actor(origin)
	for item in objs.text_font_sub[:objs.text_font_count] {
		if item.info.id == id {
			if !text_menu_available(w, .Font_Menu) { return false, true }
			name := item.text == "Default" ? "" : item.text
			return appearance_apply_text_family(w, name, actor), true
		}
	}
	for item in objs.text_size_sub {
		if item.info.id == id {
			if !text_menu_available(w, .Size_Menu) { return false, true }
			name := item.text == "Default" ? "" : item.text
			return appearance_apply_text_size(w, name, actor), true
		}
	}
	colors, _, color_count := appearance_swatch_palette(w.doc.theme, .Text)
	for item, i in objs.text_color_sub[:min(color_count, TEXT_COLOR_CHOICES)] {
		if item.info.id == id {
			if !text_menu_available(w, .Color_Menu) { return false, true }
			return appearance_apply_text_color(w, colors[i], actor), true
		}
	}
	return false, false
}

// Shift+F10 / Menu key resolution when keyboard focus has no context menu of its own:
// - in Slide Sorter (with no drag in progress), open the selected tile's menu;
// - in the slide rail (after clicking or navigating thumbnails), open the selected thumbnail's menu;
// - on the slide canvas, open the single selected object's menu (border-selected, no caret),
//   otherwise clear any selection and open the empty-slide menu.
// Opt out in Present, in dialogs/popovers, and whenever another control or text field has focus.
window_context_menu_target :: proc(data: rawptr, focused_id: dagda.Object_Id, has_focus: bool) -> (dagda.Object_Id, bool) {
	w := (^Window)(data)
	_ = focused_id
	if w == nil || w.presenting || dialog_open(w) || w.choosing != .None ||
	   w.appearance.panel != nil || w.chrome.layout_menu_open || ribbon_popover_open(w) {
		return 0, false
	}
	if has_focus || w.format.selection.active {
		return 0, false
	}
	if w.master_view.active { return dagda.Object_Id(w.master_view.owner), true }
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil {
		return 0, false
	}
	if w.sorter.active {
		if w.sorter.drag.slide != 0 { return 0, false }
		return deck.title_field(s).info.id, true
	}
	if w.thumbs.navigating {
		if !w.chrome.rail_shown { return 0, false }
		return deck.title_field(s).info.id, true
	}
	if w.slide_id == 0 {
		return 0, false
	}
	sel := selected_objects(w)
	if len(sel) == 1 {
		id := sel[0]
		if deck.layer_index(s, id) >= 0 && deck.layer_visible(s, id) || window_is_group(w, id) {
			target := object_menu_target_id(w, id)
			if target != 0 {
				return target, true
			}
		}
	}
	if w.box.selected != 0 || w.box.multi.count > 0 {
		select_frame(w, 0, true)
		w.keyboard.canvas_active = true
		if w.file.handle.id != 0 {
			_ = sdlhost.request_rebuild(w.file.handle)
		}
	}
	return w.slide_id, true
}

object_menu_kind :: proc(w: ^Window, id: dagda.Object_Id) -> Object_Menu_Kind {
	if window_is_group(w, id) { return .Group }
	if _, sh, _ := deck.find_shape(w.doc, id); sh != nil {
		return sh.kind == .Picture ? .Picture : .Shape
	}
	return .Text
}

object_text_focus_id :: proc(w: ^Window, s: ^deck.Slide, id: dagda.Object_Id) -> dagda.Object_Id {
	if s == nil || id == 0 || !deck.layer_shown(s, id) { return 0 }
	if id == deck.title_field(s).info.id { return headline_id(w, id) }
	if id == deck.body_field(s).info.id { return id }
	if deck.is_free_text(s, id) { return id }
	if _, sh, _ := deck.find_shape(w.doc, id); sh != nil && deck.shape_takes_text(sh.kind) { return shape_text_view_id(w, id) }
	return 0
}

object_can_edit_text :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	if w.file.prompt != .None || w.sorter.active || w.presenting { return false }
	s := deck.slide_by_id(w.doc, w.selected)
	return object_text_focus_id(w, s, id) != 0
}

edit_text_object :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	if w.file.prompt != .None || w.sorter.active || w.presenting { return false }
	s := deck.slide_by_id(w.doc, w.selected)
	focus_id := object_text_focus_id(w, s, id)
	if focus_id == 0 { return false }
	w.box.multi.count, w.box.multi.moving = 0, false
	w.box.selected = id
	w.box.ending_edit = 0
	w.box.drag = {}
	w.thumbs.navigating = false
	w.keyboard.canvas_active = false
	if _, sh, _ := deck.find_shape(w.doc, id); sh != nil {
		focus_id = shape_text_begin(w, id)
	}
	_ = sdlhost.request_text_focus(focus_id)
	return true
}

object_can_change_picture :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	if w.file.prompt != .None || w.sorter.active || w.presenting || w.choosing != .None || w.choose == nil { return false }
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil || deck.layer_index(s, id) < 0 { return false }
	_, sh, _ := deck.find_shape(w.doc, id)
	return sh != nil && sh.kind == .Picture
}

object_can_save_picture :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	if !object_can_change_picture(w, id) { return false }
	return shape_picture_extension(w, id) != ""
}

change_picture_object :: proc(w: ^Window, id: dagda.Object_Id, actor: deck.Actor) -> bool {
	if !object_can_change_picture(w, id) { return false }
	select_frame(w, id)
	w.shapes.picture_slide = w.selected
	w.shapes.picture_target = id
	w.shapes.picture_actor = actor
	return window_choose_file(w, .Change_Picture)
}

save_picture_object :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	if !object_can_save_picture(w, id) { return false }
	select_frame(w, id)
	w.shapes.picture_target = id
	return window_choose_file(w, .Save_Picture)
}

object_menu_available :: proc(w: ^Window, id: dagda.Object_Id, op: Object_Menu_Action) -> bool {
	if w.file.prompt != .None || w.sorter.active || w.presenting { return false }
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil || deck.layer_index(s, id) < 0 && !window_is_group(w, id) { return false }
	switch op {
	case .None:            return false
	case .Cut, .Delete:    return layer_command_available(w, id, .Shape_Delete)
	case .Copy:            return true
	case .Paste:           return object_clipboard_has_data(w) && deck.layer_count(s) < deck.MAX_LAYERS
	case .Edit_Text:       return object_can_edit_text(w, id)
	case .Change_Picture:  return object_can_change_picture(w, id)
	case .Save_As_Picture: return object_can_save_picture(w, id)
	case .Front_Menu, .Front:     return layer_command_available(w, id, .Front)
	case .Forward:                return layer_command_available(w, id, .Forward)
	case .Back_Menu, .Back:       return layer_command_available(w, id, .Back)
	case .Backward:               return layer_command_available(w, id, .Backward)
	case .Align_Menu, .Center_On_Slide: return layer_command_available(w, id, .Center_On_Slide)
	case .Middle_On_Slide:              return layer_command_available(w, id, .Middle_On_Slide)
	case .Fill_Menu, .Fill_Choice:       return appearance_available_for(w, id, .Fill)
	case .Outline_Menu, .Outline_Choice: return appearance_available_for(w, id, .Outline)
	case .Fill_Slide:                    return layer_command_available(w, id, .Fill_Slide)
	case .Lock:                          return lock_available_for(w, []dagda.Object_Id{id})
	// Group puts the selection together, so it needs the object to be in
	// it; Ungroup takes a right-clicked group apart, or the selected groups
	// when the object is selected with them.
	case .Group:                         return object_selected(w, id) && group_command_available(w, .Group)
	case .Ungroup:
		if window_is_group(w, id) { return !w.master_view.active }
		return object_selected(w, id) && group_command_available(w, .Ungroup)
	case .Crop:
		_, sh, _ := deck.find_shape(w.doc, id)
		return sh != nil && sh.kind == .Picture && !object_locked(w, id) && !w.master_view.active
	case .Size_Position:
		return !object_locked(w, id) && !w.master_view.active
	case .Alt_Text:
		_, sh, _ := deck.find_shape(w.doc, id)
		return sh != nil && sh.kind == .Picture && !w.master_view.active
	}
	return false
}

object_menu_set_item :: proc(item: ^sdlhost.Menu_Item, role, text: string, enabled: bool) {
	item.info.role = role
	item.text = text
	item.enabled = enabled
}

object_menu_sync :: proc(w: ^Window) {
	objs := w.menus.objects
	objs.submenus[0] = w.slide_layout.submenus[0]
	objs.submenus[1] = {}
	objs.submenus[SELECT_SUBMENU_INDEX] = {}
	objs.submenus[EXPORT_SUBMENU_INDEX] = {
		item_id = w.export_menu_id,
		items   = w.menus.bar_items[int(Command.Export_PDF):int(Command.Export_PNG) + 1],
	}
	for &sub in objs.submenus[TEXT_SUBMENU_BASE:ROW_SUBMENU_BASE] { sub = {} }
	for &sub in objs.submenus[OBJECT_SUBMENU_BASE:] { sub = {} }
	if w.sorter.active || w.presenting {
		objs.text_target, objs.text_field_id, objs.text_body_count, objs.text_plain_count, objs.text_font_count = 0, 0, 0, 0, 0
		for &chk in w.menus.checks[TEXT_CHECKS_START:ROW_CHECK_BASE] { chk = {} }
		for &slot in objs.slots { slot.owner_id, slot.top_count = 0, 0 }
		return
	}
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil {
		objs.text_target, objs.text_field_id, objs.text_body_count, objs.text_plain_count, objs.text_font_count = 0, 0, 0, 0, 0
		for &chk in w.menus.checks[TEXT_CHECKS_START:ROW_CHECK_BASE] { chk = {} }
		for &slot in objs.slots { slot.owner_id, slot.top_count = 0, 0 }
		return
	}
	slide_menu_sync(w)
	text_menu_sync(w)
	// Release slots whose owner is no longer a visible layer on this slide,
	// keeping every surviving object in its existing slot so item IDs stay stable.
	for &slot in objs.slots {
		if slot.owner_id != 0 && (deck.layer_index(s, slot.owner_id) < 0 || !deck.layer_visible(s, slot.owner_id)) && !window_is_group(w, slot.owner_id) {
			slot.owner_id = 0
			slot.top_count = 0
		}
	}
	_, fill_names, _ := appearance_swatch_palette(w.doc.theme, .Fill)
	_, outline_names, _ := appearance_swatch_palette(w.doc.theme, .Outline)
	can_paste_obj := w.file.prompt == .None && object_clipboard_has_data(w) && deck.layer_count(s) < deck.MAX_LAYERS
	row_idx, block := 0, 0
	for layer in 0..<deck.layer_count(s) + len(s.groups) {
		// Each object, then each group.
		id: dagda.Object_Id
		if layer < deck.layer_count(s) {
			id = deck.layer_id(s, layer)
			if !deck.layer_visible(s, id) { continue }
		} else {
			id = s.groups[layer - deck.layer_count(s)].id
			if !window_is_group(w, id) { continue }
		}
		si := -1
		for &slot, i in objs.slots {
			if slot.owner_id == id { si = i; break }
		}
		if si < 0 {
			for &slot, i in objs.slots {
				if slot.owner_id == 0 { si = i; slot.owner_id = id; break }
			}
		}
		if si < 0 { continue }
		slot := &objs.slots[si]
		kind := object_menu_kind(w, id)
		slot.kind = kind
		for &op in slot.top_ops { op = .None }

		n := 0
		add_top :: proc(slot: ^Object_Menu_Slot, n: ^int, op: Object_Menu_Action, role, text: string, enabled: bool) -> dagda.Object_Id {
			object_menu_set_item(&slot.top[n^], role, text, enabled)
			slot.top_ops[n^] = op
			id := slot.top[n^].info.id
			n^ += 1
			return id
		}
		add_top(slot, &n, .Cut, "object.cut", "Cut", object_menu_available(w, id, .Cut))
		add_top(slot, &n, .Copy, "object.copy", "Copy", object_menu_available(w, id, .Copy))
		add_top(slot, &n, .Paste, "object.paste", "Paste", can_paste_obj)
		if kind == .Text || object_text_focus_id(w, s, id) != 0 {
			add_top(slot, &n, .Edit_Text, "object.edit_text", "Edit Text", object_menu_available(w, id, .Edit_Text))
		} else if kind == .Picture {
			add_top(slot, &n, .Change_Picture, "object.change_picture", "Change Picture…", object_menu_available(w, id, .Change_Picture))
			add_top(slot, &n, .Save_As_Picture, "object.save_as_picture", "Save as Picture…", object_menu_available(w, id, .Save_As_Picture))
		}
		front_id := add_top(slot, &n, .Front_Menu, "object.bring_to_front_menu", "Bring to Front", object_menu_available(w, id, .Front_Menu))
		back_id := add_top(slot, &n, .Back_Menu, "object.send_to_back_menu", "Send to Back", object_menu_available(w, id, .Back_Menu))
		align_id := add_top(slot, &n, .Align_Menu, "object.align_menu", "Align", object_menu_available(w, id, .Align_Menu))
		add_top(slot, &n, .Group, "object.group", GROUP_LABEL, object_menu_available(w, id, .Group))
		add_top(slot, &n, .Ungroup, "object.ungroup", UNGROUP_LABEL, object_menu_available(w, id, .Ungroup))
		fill_id, outline_id: dagda.Object_Id
		if kind == .Group {
			// A group has no fill or outline of its own.
		} else if kind == .Picture {
			add_top(slot, &n, .Crop, "object.crop", "Crop", object_menu_available(w, id, .Crop))
			add_top(slot, &n, .Fill_Slide, "object.fill_slide", "Fill Slide", object_menu_available(w, id, .Fill_Slide))
		} else {
			fill_id = add_top(slot, &n, .Fill_Menu, "object.fill_menu", "Fill", object_menu_available(w, id, .Fill_Menu))
			outline_id = add_top(slot, &n, .Outline_Menu, "object.outline_menu", "Outline", object_menu_available(w, id, .Outline_Menu))
		}
		add_top(slot, &n, .Size_Position, "object.size_position", SIZE_DIALOG_MENU_LABEL, object_menu_available(w, id, .Size_Position))
		if kind == .Picture {
			add_top(slot, &n, .Alt_Text, "object.alt_text", ALT_TEXT_MENU_LABEL, object_menu_available(w, id, .Alt_Text))
		}
		add_top(slot, &n, .Lock, "object.lock", lock_label(w, []dagda.Object_Id{id}), object_menu_available(w, id, .Lock))
		add_top(slot, &n, .Delete, "object.delete", "Delete", object_menu_available(w, id, .Delete))
		slot.top_count = n

		object_menu_set_item(&slot.front_sub[0], "object.bring_to_front", "Bring to Front", object_menu_available(w, id, .Front))
		object_menu_set_item(&slot.front_sub[1], "object.bring_forward", "Bring Forward", object_menu_available(w, id, .Forward))
		object_menu_set_item(&slot.back_sub[0], "object.send_to_back", "Send to Back", object_menu_available(w, id, .Back))
		object_menu_set_item(&slot.back_sub[1], "object.send_backward", "Send Backward", object_menu_available(w, id, .Backward))
		object_menu_set_item(&slot.align_sub[0], "object.center_on_slide", "Center on Slide", object_menu_available(w, id, .Center_On_Slide))
		object_menu_set_item(&slot.align_sub[1], "object.middle_on_slide", "Middle on Slide", object_menu_available(w, id, .Middle_On_Slide))

		if kind == .Text {
			// Text objects bind their text menu to the field ID and their object
			// menu to the four border hit-strips, so right-clicking the text
			// enters text editing while right-clicking the border (or pressing
			// Shift+F10 while border-selected) opens the object menu.
			for bid in slot.border_ids {
				if bid != 0 && row_idx < OBJECT_MENU_ROW_CAP {
					w.menus.rows[OBJECT_MENU_ROW_START + row_idx] = {target_id = bid, items = slot.top[:slot.top_count]}
					row_idx += 1
				}
			}
		} else if row_idx < OBJECT_MENU_ROW_CAP {
			w.menus.rows[OBJECT_MENU_ROW_START + row_idx] = {target_id = id, items = slot.top[:slot.top_count]}
			row_idx += 1
			// Right-clicking a shape's text, when it is not being edited, is
			// right-clicking the shape.
			if _, sh, _ := deck.find_shape(w.doc, id); sh != nil && sh.id != w.shape_text.editing && shape_text_shown(w, sh, true) && row_idx < OBJECT_MENU_ROW_CAP {
				w.menus.rows[OBJECT_MENU_ROW_START + row_idx] = {target_id = shape_text_view_id(w, id), items = slot.top[:slot.top_count]}
				row_idx += 1
			}
		}

		base := OBJECT_SUBMENU_BASE + block * OBJECT_SUBMENU_COUNT
		block += 1
		objs.submenus[base + 0] = {item_id = front_id, items = slot.front_sub[:]}
		objs.submenus[base + 1] = {item_id = back_id, items = slot.back_sub[:]}
		objs.submenus[base + 2] = {item_id = align_id, items = slot.align_sub[:]}
		if kind != .Picture && kind != .Group {
			fill_ok := object_menu_available(w, id, .Fill_Choice)
			for i in 0..<OBJECT_COLOR_CHOICES {
				object_menu_set_item(&slot.fill_sub[i], "object.fill", fill_names[i], fill_ok)
			}
			outline_ok := object_menu_available(w, id, .Outline_Choice)
			for i in 0..<OBJECT_COLOR_CHOICES {
				object_menu_set_item(&slot.outline_sub[i], "object.outline", outline_names[i], outline_ok)
			}
			objs.submenus[base + 3] = {item_id = fill_id, items = slot.fill_sub[:]}
			objs.submenus[base + 4] = {item_id = outline_id, items = slot.outline_sub[:]}
		}
	}
}

object_menu_run :: proc(w: ^Window, target: dagda.Object_Id, op: Object_Menu_Action, swatch_idx: int, origin: sdlhost.Action_Origin) -> bool {
	if !object_menu_available(w, target, op) { return false }
	actor := action_actor(origin)
	sel_changed := w.box.selected != target || w.box.multi.count > 1
	switch op {
	case .None, .Front_Menu, .Back_Menu, .Align_Menu, .Fill_Menu, .Outline_Menu:
		return false
	case .Cut:
		select_frame(w, target, true)
		if !copy_object_ids(w, []dagda.Object_Id{target}) { return false }
		changed := run_layer_command(w, target, .Shape_Delete, actor)
		if changed { select_frame(w, 0, true) }
		return changed
	case .Copy:
		select_frame(w, target, true)
		return copy_object_ids(w, []dagda.Object_Id{target})
	case .Paste:
		select_frame(w, target, true)
		return paste_selection(w, actor)
	case .Edit_Text:
		return edit_text_object(w, target)
	case .Change_Picture:
		return change_picture_object(w, target, actor) || sel_changed
	case .Save_As_Picture:
		return save_picture_object(w, target) || sel_changed
	case .Front:
		select_frame(w, target)
		return run_layer_command(w, target, .Front, actor) || sel_changed
	case .Forward:
		select_frame(w, target)
		return run_layer_command(w, target, .Forward, actor) || sel_changed
	case .Back:
		select_frame(w, target)
		return run_layer_command(w, target, .Back, actor) || sel_changed
	case .Backward:
		select_frame(w, target)
		return run_layer_command(w, target, .Backward, actor) || sel_changed
	case .Center_On_Slide:
		select_frame(w, target)
		return run_layer_command(w, target, .Center_On_Slide, actor) || sel_changed
	case .Middle_On_Slide:
		select_frame(w, target)
		return run_layer_command(w, target, .Middle_On_Slide, actor) || sel_changed
	case .Fill_Slide:
		select_frame(w, target)
		return run_layer_command(w, target, .Fill_Slide, actor) || sel_changed
	case .Crop:
		select_frame(w, target)
		return crop_command(w, .Crop, actor) || sel_changed
	case .Size_Position:
		// The dialog sizes the selection the right-clicked object is in.
		if !object_selected(w, target) { select_frame(w, target) }
		return size_dialog_open(w) || sel_changed
	case .Alt_Text:
		select_frame(w, target)
		return alt_text_open(w) || sel_changed
	case .Fill_Choice:
		if swatch_idx < 0 || swatch_idx >= OBJECT_COLOR_CHOICES { return false }
		select_frame(w, target)
		colors, _, _ := appearance_swatch_palette(w.doc.theme, .Fill)
		changed, _ := appearance_apply_shape_color(w, target, .Fill, colors[swatch_idx], actor)
		return changed || sel_changed
	case .Outline_Choice:
		if swatch_idx < 0 || swatch_idx >= OBJECT_COLOR_CHOICES { return false }
		select_frame(w, target)
		colors, _, _ := appearance_swatch_palette(w.doc.theme, .Outline)
		changed, _ := appearance_apply_shape_color(w, target, .Outline, colors[swatch_idx], actor)
		return changed || sel_changed
	case .Delete:
		select_frame(w, target, true)
		changed := run_layer_command(w, target, .Shape_Delete, actor)
		if changed { select_frame(w, 0, true) }
		return changed
	case .Lock:
		select_frame(w, target)
		return lock_run(w, []dagda.Object_Id{target}, actor) || sel_changed
	case .Group:
		// The right-clicked object is in the selection: group the selection.
		return group_command(w, .Group, actor)
	case .Ungroup:
		if !object_selected(w, target) {
			select_frame(w, target)
			select_in_tree(w, target)
		}
		return group_command(w, .Ungroup, actor) || sel_changed
	}
	return false
}

object_menu_action :: proc(w: ^Window, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	if id == 0 || w.menus.objects == nil { return false, false }
	for &slot in w.menus.objects.slots {
		if slot.owner_id == 0 { continue }
		for item, i in slot.top[:slot.top_count] {
			if item.info.id == id {
				return object_menu_run(w, slot.owner_id, slot.top_ops[i], -1, origin), true
			}
		}
		for item, i in slot.front_sub {
			if item.info.id == id {
				return object_menu_run(w, slot.owner_id, i == 0 ? .Front : .Forward, -1, origin), true
			}
		}
		for item, i in slot.back_sub {
			if item.info.id == id {
				return object_menu_run(w, slot.owner_id, i == 0 ? .Back : .Backward, -1, origin), true
			}
		}
		for item, i in slot.align_sub {
			if item.info.id == id {
				return object_menu_run(w, slot.owner_id, i == 0 ? .Center_On_Slide : .Middle_On_Slide, -1, origin), true
			}
		}
		if slot.kind == .Picture || slot.kind == .Group { continue }
		for item, i in slot.fill_sub {
			if item.info.id == id {
				return object_menu_run(w, slot.owner_id, .Fill_Choice, i, origin), true
			}
		}
		for item, i in slot.outline_sub {
			if item.info.id == id {
				return object_menu_run(w, slot.owner_id, .Outline_Choice, i, origin), true
			}
		}
	}
	return false, false
}

object_menus_sync_ids :: proc(w: ^Window, next: ^dagda.Object_Id, used: ^map[dagda.Object_Id]bool) {
	keep :: proc(id: ^dagda.Object_Id, used: ^map[dagda.Object_Id]bool) {
		if used^[id^] {
			id^ = 0
		} else if id^ != 0 {
			used^[id^] = true
		}
	}
	assign :: proc(id, next: ^dagda.Object_Id, used: ^map[dagda.Object_Id]bool) {
		if id^ != 0 { return }
		for used^[next^] { next^ += 1 }
		id^ = next^
		used^[id^] = true
		next^ += 1
	}
	for &item in w.menus.objects.slide_items {
		keep(&item.info.id, used)
	}
	for op in Text_Menu_Action {
		if op == .None { continue }
		keep(&w.menus.objects.text_item_ids[op], used)
	}
	for &item in w.menus.objects.text_font_sub { keep(&item.info.id, used) }
	for &item in w.menus.objects.text_size_sub { keep(&item.info.id, used) }
	for &item in w.menus.objects.text_color_sub { keep(&item.info.id, used) }
	for &slot in w.menus.objects.slots {
		for &bid in slot.border_ids { keep(&bid, used) }
		for &item in slot.top { keep(&item.info.id, used) }
		for &item in slot.front_sub { keep(&item.info.id, used) }
		for &item in slot.back_sub { keep(&item.info.id, used) }
		for &item in slot.align_sub { keep(&item.info.id, used) }
		for &item in slot.fill_sub { keep(&item.info.id, used) }
		for &item in slot.outline_sub { keep(&item.info.id, used) }
	}
	for &item in w.menus.objects.slide_items {
		assign(&item.info.id, next, used)
	}
	for op in Text_Menu_Action {
		if op == .None { continue }
		assign(&w.menus.objects.text_item_ids[op], next, used)
	}
	for &item in w.menus.objects.text_font_sub { assign(&item.info.id, next, used) }
	for &item in w.menus.objects.text_size_sub { assign(&item.info.id, next, used) }
	for &item in w.menus.objects.text_color_sub { assign(&item.info.id, next, used) }
	for &slot in w.menus.objects.slots {
		for &bid in slot.border_ids { assign(&bid, next, used) }
		for &item in slot.top { assign(&item.info.id, next, used) }
		for &item in slot.front_sub { assign(&item.info.id, next, used) }
		for &item in slot.back_sub { assign(&item.info.id, next, used) }
		for &item in slot.align_sub { assign(&item.info.id, next, used) }
		for &item in slot.fill_sub { assign(&item.info.id, next, used) }
		for &item in slot.outline_sub { assign(&item.info.id, next, used) }
	}
}

placeholder_a11y_name :: proc(kind: deck.Placeholder_Type) -> string {
	switch kind {
	case .Title:        return "Title placeholder"
	case .Body:         return "Text placeholder"
	case .Subtitle:     return "Subtitle placeholder"
	case .Object:       return "Content placeholder"
	case .Picture:      return "Picture placeholder"
	case .Date:         return "Date placeholder"
	case .Footer:       return "Footer placeholder"
	case .Slide_Number: return "Slide number placeholder"
	}
	return "Placeholder"
}
