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
	if i<0 { return false }
	#partial switch c {
	case .Distribute_Horizontal, .Distribute_Vertical: return w.box.multi.count >= 3
	case .Align_Left_Edge, .Align_Right_Edge, .Align_Top, .Align_Bottom, .Center_On_Slide, .Middle_On_Slide: return true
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
	for &box in s.boxes {
		if !box.live { continue }
		f := &box.field
		id := f.info.id~mask
		rect := f.rect
		if view != .Present { rect = preview_rect(w, f.info.id, rect) }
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

OBJECT_SUBMENU_COUNT :: 5 // Bring to Front, Send to Back, Align, Fill, Outline
OBJECT_COLOR_CHOICES :: 9
OBJECT_TOP_CAP :: 13
OBJECT_CONTROLS_MAX :: 13
SLIDE_MENU_ITEMS :: 8

Slide_Menu_Action :: enum {
	Paste,
	Select_All,
	New_Slide,
	Duplicate_Slide,
	Delete_Slide,
	Layout_Menu,
	Reset_Slide,
	Present,
}

Object_Menu_Kind :: enum {
	Text,    // title, body, independent text box
	Shape,   // rectangle, ellipse, line
	Picture, // picture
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
}

Object_Menu_Slot :: struct {
	owner_id:    dagda.Object_Id,
	kind:        Object_Menu_Kind,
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
	rows:        [2*OUTLINE_PAGE_SIZE+1+deck.MAX_LAYERS]sdlhost.Context_Menu,
	// Entry 0 holds Slide > Layout, entry 1 binds the slide context menu's Layout
	// item to that same items slice, and entries 2.. hold packed per-object submenus.
	submenus:    [2+deck.MAX_LAYERS*OBJECT_SUBMENU_COUNT]sdlhost.Submenu,
	slots:       [deck.MAX_LAYERS]Object_Menu_Slot,
	slide_items: [SLIDE_MENU_ITEMS]sdlhost.Menu_Item,
}

slide_has_visible_objects :: proc(s: ^deck.Slide) -> bool {
	if s == nil { return false }
	for i in 0 ..< deck.layer_count(s) {
		if deck.layer_visible(s, deck.layer_id(s, i)) { return true }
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
	object_menu_set_item(&objs.slide_items[int(Slide_Menu_Action.Present)], "canvas.present", "Present from This Slide", slide_menu_available(w, .Present))
	objs.submenus[1] = {
		item_id = objs.slide_items[int(Slide_Menu_Action.Layout_Menu)].info.id,
		items   = w.slide_layout.submenus[0].items,
	}
	w.menus.rows[2*OUTLINE_PAGE_SIZE] = {target_id = w.slide_id, items = objs.slide_items[:]}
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
	case .Layout_Menu:
		return false
	case .Reset_Slide:
		select_frame(w, 0, true)
		return command_run(w, .Reset, origin)
	case .Present:
		select_frame(w, 0, true)
		return command_run(w, .Present, origin)
	}
	return false
}

slide_menu_action :: proc(w: ^Window, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	if id == 0 || w.menus.objects == nil { return false, false }
	if w.menus.rows[2*OUTLINE_PAGE_SIZE].target_id == 0 { return false, false }
	for item, i in w.menus.objects.slide_items {
		if i == int(Slide_Menu_Action.Layout_Menu) { continue }
		if item.info.id == id {
			return slide_menu_run(w, Slide_Menu_Action(i), origin), true
		}
	}
	return false, false
}

// Shift+F10 / Menu key resolution when keyboard focus has no context menu of its own:
// on the slide canvas, open the single selected object's menu (border-selected, no caret),
// otherwise clear any selection and open the empty-slide menu. Opt out in the sorter,
// in Present, and whenever focus is not on the slide canvas (toolbar, outline, notes).
window_context_menu_target :: proc(data: rawptr, focused_id: dagda.Object_Id, has_focus: bool) -> (dagda.Object_Id, bool) {
	w := (^Window)(data)
	_ = focused_id
	if w == nil || w.presenting || w.sorter.active || dialog_open(w) || w.choosing != .None ||
	   w.appearance.panel != nil || w.chrome.layout_menu_open {
		return 0, false
	}
	if has_focus || w.format.selection.active || w.thumbs.navigating {
		return 0, false
	}
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil || w.slide_id == 0 {
		return 0, false
	}
	sel := selected_objects(w)
	if len(sel) == 1 {
		id := sel[0]
		if deck.layer_index(s, id) >= 0 && deck.layer_visible(s, id) {
			target := id == s.title.info.id ? headline_id(w, id) : id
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
	if _, sh, _ := deck.find_shape(w.doc, id); sh != nil {
		return sh.kind == .Picture ? .Picture : .Shape
	}
	return .Text
}

object_text_focus_id :: proc(w: ^Window, s: ^deck.Slide, id: dagda.Object_Id) -> dagda.Object_Id {
	if s == nil || id == 0 || !deck.layer_visible(s, id) { return 0 }
	if id == s.title.info.id { return headline_id(w, id) }
	if id == s.body.info.id { return id }
	if b := deck.text_box(s, id); b != nil && b.live { return id }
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
	w.thumbs.navigating = false
	w.keyboard.canvas_active = false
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
	if s == nil || deck.layer_index(s, id) < 0 { return false }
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
	for &sub in objs.submenus[1:] { sub = {} }
	if w.sorter.active || w.presenting {
		for &slot in objs.slots { slot.owner_id, slot.top_count = 0, 0 }
		return
	}
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil {
		for &slot in objs.slots { slot.owner_id, slot.top_count = 0, 0 }
		return
	}
	slide_menu_sync(w)
	// Release slots whose owner is no longer a visible layer on this slide,
	// keeping every surviving object in its existing slot so item IDs stay stable.
	for &slot in objs.slots {
		if slot.owner_id != 0 && (deck.layer_index(s, slot.owner_id) < 0 || !deck.layer_visible(s, slot.owner_id)) {
			slot.owner_id = 0
			slot.top_count = 0
		}
	}
	_, fill_names, _ := appearance_swatch_palette(w.doc.theme, .Fill)
	_, outline_names, _ := appearance_swatch_palette(w.doc.theme, .Outline)
	row_idx, block := 0, 0
	for layer in 0..<deck.layer_count(s) {
		id := deck.layer_id(s, layer)
		if !deck.layer_visible(s, id) { continue }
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
		add_top(slot, &n, .Paste, "object.paste", "Paste", object_menu_available(w, id, .Paste))
		if kind == .Text {
			add_top(slot, &n, .Edit_Text, "object.edit_text", "Edit Text", object_menu_available(w, id, .Edit_Text))
		} else if kind == .Picture {
			add_top(slot, &n, .Change_Picture, "object.change_picture", "Change Picture…", object_menu_available(w, id, .Change_Picture))
			add_top(slot, &n, .Save_As_Picture, "object.save_as_picture", "Save as Picture…", object_menu_available(w, id, .Save_As_Picture))
		}
		front_id := add_top(slot, &n, .Front_Menu, "object.bring_to_front_menu", "Bring to Front", object_menu_available(w, id, .Front_Menu))
		back_id := add_top(slot, &n, .Back_Menu, "object.send_to_back_menu", "Send to Back", object_menu_available(w, id, .Back_Menu))
		align_id := add_top(slot, &n, .Align_Menu, "object.align_menu", "Align", object_menu_available(w, id, .Align_Menu))
		fill_id, outline_id: dagda.Object_Id
		if kind == .Picture {
			add_top(slot, &n, .Fill_Slide, "object.fill_slide", "Fill Slide", object_menu_available(w, id, .Fill_Slide))
		} else {
			fill_id = add_top(slot, &n, .Fill_Menu, "object.fill_menu", "Fill", object_menu_available(w, id, .Fill_Menu))
			outline_id = add_top(slot, &n, .Outline_Menu, "object.outline_menu", "Outline", object_menu_available(w, id, .Outline_Menu))
		}
		add_top(slot, &n, .Delete, "object.delete", "Delete", object_menu_available(w, id, .Delete))
		slot.top_count = n

		object_menu_set_item(&slot.front_sub[0], "object.bring_to_front", "Bring to Front", object_menu_available(w, id, .Front))
		object_menu_set_item(&slot.front_sub[1], "object.bring_forward", "Bring Forward", object_menu_available(w, id, .Forward))
		object_menu_set_item(&slot.back_sub[0], "object.send_to_back", "Send to Back", object_menu_available(w, id, .Back))
		object_menu_set_item(&slot.back_sub[1], "object.send_backward", "Send Backward", object_menu_available(w, id, .Backward))
		object_menu_set_item(&slot.align_sub[0], "object.center_on_slide", "Center on Slide", object_menu_available(w, id, .Center_On_Slide))
		object_menu_set_item(&slot.align_sub[1], "object.middle_on_slide", "Middle on Slide", object_menu_available(w, id, .Middle_On_Slide))

		target := id == s.title.info.id ? headline_id(w, id) : id
		w.menus.rows[2*OUTLINE_PAGE_SIZE+1+row_idx] = {target_id = target, items = slot.top[:slot.top_count]}
		row_idx += 1

		base := 2 + block * OBJECT_SUBMENU_COUNT
		block += 1
		objs.submenus[base + 0] = {item_id = front_id, items = slot.front_sub[:]}
		objs.submenus[base + 1] = {item_id = back_id, items = slot.back_sub[:]}
		objs.submenus[base + 2] = {item_id = align_id, items = slot.align_sub[:]}
		if kind != .Picture {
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
		if slot.kind == .Picture { continue }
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
	for &slot in w.menus.objects.slots {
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
	for &slot in w.menus.objects.slots {
		for &item in slot.top { assign(&item.info.id, next, used) }
		for &item in slot.front_sub { assign(&item.info.id, next, used) }
		for &item in slot.back_sub { assign(&item.info.id, next, used) }
		for &item in slot.align_sub { assign(&item.info.id, next, used) }
		for &item in slot.fill_sub { assign(&item.info.id, next, used) }
		for &item in slot.outline_sub { assign(&item.info.id, next, used) }
	}
}
