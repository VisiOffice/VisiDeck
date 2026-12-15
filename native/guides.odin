// The grid and guides drawn over the slide while editing.
//
// Guide positions and the grid spacing are the deck's (deck/guides.odin):
// adding, moving or removing a guide and choosing a spacing are edits, one
// undo step each. Whether the grid and guides are shown is this window's
// session state and never marks the document changed. Guides show whenever
// the deck has some, until Show Guides is turned off.
//
// Both are drawn above the slide's objects and below selection frames, as
// pass-through frames so that clicks reach the objects beneath. Each shown
// guide also has an invisible strip a few pixels wide that can be dragged;
// dragging it off the slide removes the guide. Present, thumbnails and
// exports never draw either.
package main

import "core:fmt"
import "core:math"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

ROLE_GRID_GUIDES_MENU :: "view.grid_guides"
ROLE_GRID_SPACING_MENU :: "view.grid_spacing"
ROLE_GRID_LINE :: "slide.grid_line"
ROLE_GUIDE :: "slide.guide"
ROLE_GUIDE_HANDLE :: "slide.guide_handle"
ROLE_GUIDE_POSITION :: "slide.guide_position"

// Enough lines to cover the slide at any spacing; a finer grid than this,
// or one closer than GRID_MIN_GAP_PX on screen, draws every other line (or
// every third, and so on).
GRID_LINE_CAP :: 160
GRID_MIN_GAP_PX :: f32(4)
// How far either side of a guide a press grabs it, in logical pixels.
GUIDE_GRAB_PX :: f32(4)
EMU_PER_INCH :: 914_400

Grid_Spacing_Choice :: struct {
	label, role: string,
	emu: i32,
}

GRID_SPACINGS :: [?]Grid_Spacing_Choice{
	{"0.25 in", "view.grid_spacing.quarter_inch", 228_600},
	{"0.5 in", "view.grid_spacing.half_inch", 457_200},
	{"1 in", "view.grid_spacing.inch", 914_400},
	{"0.5 cm", "view.grid_spacing.half_cm", 180_000},
	{"1 cm", "view.grid_spacing.cm", 360_000},
	{"2 cm", "view.grid_spacing.two_cm", 720_000},
}

GUIDE_COMMANDS :: 1 + int(Command.Add_Horizontal_Guide) - int(Command.Grid_Guides)
GUIDE_CHECK_COUNT :: 2 + len(GRID_SPACINGS)

// Slots in Guides_View.ids.
GUIDE_ID_GRID :: 0
GUIDE_ID_LINE :: GUIDE_ID_GRID + GRID_LINE_CAP
GUIDE_ID_HANDLE :: GUIDE_ID_LINE + deck.MAX_GUIDES
GUIDE_ID_READOUT :: GUIDE_ID_HANDLE + deck.MAX_GUIDES
GUIDE_ID_COMMANDS :: GUIDE_ID_READOUT + 1
GUIDE_ID_SPACING :: GUIDE_ID_COMMANDS + GUIDE_COMMANDS
GUIDE_VIEW_ID_COUNT :: GUIDE_ID_SPACING + len(GRID_SPACINGS)
// Canvas elements guides_elements can add in one frame.
GUIDE_ELEMENT_COUNT :: GRID_LINE_CAP + 2 * deck.MAX_GUIDES + 1
GUIDE_GRAPHIC_COUNT :: GRID_LINE_CAP + deck.MAX_GUIDES

Guide_Drag :: struct {
	active:   bool,
	index:    int,
	guide:    deck.Guide, // the guide as it was pressed
	point:    dagda.Point,
	position: i32, // where it would go, in EMU
	off:      bool, // released here, the guide is removed
}

Guides_View :: struct {
	show_grid:     bool,
	guides_hidden: bool,
	drag:          Guide_Drag,
	ids:           [GUIDE_VIEW_ID_COUNT]dagda.Object_Id,
	spacing_items: [len(GRID_SPACINGS)]sdlhost.Menu_Item,
	readout:       [48]u8,
}

guides_shown :: proc(w: ^Window) -> bool {
	return !w.guides.guides_hidden && len(w.doc.guides) > 0
}

// guides_reset forgets a drag in progress and shows the next document's
// guides. Whether the grid is shown carries over.
guides_reset :: proc(w: ^Window) {
	w.guides.drag = {}
	w.guides.guides_hidden = false
	snap_reset(w)
}

guides_command_available :: proc(w: ^Window, command: Command) -> bool {
	if w.sorter.active || w.file.prompt != .None { return false }
	#partial switch command {
	case .Add_Vertical_Guide, .Add_Horizontal_Guide:
		return w.choosing == .None && len(w.doc.guides) < deck.MAX_GUIDES
	case .Grid_Spacing:
		return w.choosing == .None
	}
	return true
}

guides_command_run :: proc(w: ^Window, command: Command, origin: sdlhost.Action_Origin) -> bool {
	#partial switch command {
	case .Show_Grid:
		// What the person's view shows is theirs to change.
		if origin == .Driver { return false }
		w.guides.show_grid = !w.guides.show_grid
		return true
	case .Show_Guides:
		if origin == .Driver { return false }
		w.guides.guides_hidden = !w.guides.guides_hidden
		if w.guides.guides_hidden { w.guides.drag = {} }
		return true
	case .Add_Vertical_Guide, .Add_Horizontal_Guide:
		o := command == .Add_Vertical_Guide ? deck.Guide_Orientation.Vertical : .Horizontal
		_, res := deck.add_guide(w.doc, o, deck.guide_extent(w.doc, o) / 2, action_actor(origin))
		if res.changed && origin == .Local { w.guides.guides_hidden = false }
		return res.changed
	}
	return false // Grid and Guides and Grid Spacing open submenus.
}

// guides_action runs a Grid Spacing choice. handled is false for any other ID.
guides_action :: proc(w: ^Window, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	if id == 0 { return false, false }
	choices := GRID_SPACINGS
	for choice, i in choices {
		if id != w.guides.ids[GUIDE_ID_SPACING + i] { continue }
		if !command_available(w, .Grid_Spacing) { return false, true }
		changed = deck.set_grid_spacing(w.doc, choice.emu, action_actor(origin)).changed
		// Choosing a spacing shows the grid it applies to.
		if origin == .Local && !w.guides.show_grid {
			w.guides.show_grid = true
			changed = true
		}
		return changed, true
	}
	return false, false
}

guides_menu_checks :: proc(w: ^Window, checks: []dagda.Menu_Check) {
	checks[0] = {id = command_id(w, .Show_Grid)^, checked = w.guides.show_grid}
	checks[1] = {id = command_id(w, .Show_Guides)^, checked = !w.guides.guides_hidden}
	spacing := deck.grid_spacing_of(w.doc)
	choices := GRID_SPACINGS
	for choice, i in choices {
		checks[2 + i] = {id = w.guides.ids[GUIDE_ID_SPACING + i], checked = choice.emu == spacing}
	}
}

// View > Grid and Guides and the slide menu's Grid and Guides list the same
// items; Grid Spacing opens the spacing choices from either.
guides_menu_sync :: proc(w: ^Window) {
	objs := w.menus.objects
	if objs == nil { return }
	items := w.menus.bar_items[int(Command.Show_Grid):int(Command.Add_Horizontal_Guide) + 1]
	objs.submenus[GRID_SUBMENU_INDEX] = {item_id = command_id(w, .Grid_Guides)^, items = items}
	objs.submenus[GRID_CANVAS_SUBMENU_INDEX] = {
		item_id = objs.slide_items[int(Slide_Menu_Action.Grid_Guides_Menu)].info.id,
		items   = items,
	}
	enabled := command_available(w, .Grid_Spacing)
	choices := GRID_SPACINGS
	for choice, i in choices {
		w.guides.spacing_items[i] = {
			info    = {id = w.guides.ids[GUIDE_ID_SPACING + i], role = choice.role},
			text    = choice.label,
			enabled = enabled,
		}
	}
	objs.submenus[GRID_SPACING_SUBMENU_INDEX] = {item_id = command_id(w, .Grid_Spacing)^, items = w.guides.spacing_items[:]}
}

// guide_at_handle is the guide whose drag strip id is.
guide_at_handle :: proc(w: ^Window, id: dagda.Object_Id) -> (int, bool) {
	if id == 0 || !guides_shown(w) { return -1, false }
	for i in 0 ..< min(len(w.doc.guides), deck.MAX_GUIDES) {
		if w.guides.ids[GUIDE_ID_HANDLE + i] == id { return i, true }
	}
	return -1, false
}

guide_pointer_shape :: proc(w: ^Window, id: dagda.Object_Id) -> (sdlhost.Pointer_Shape, bool) {
	if w.guides.drag.active {
		return w.guides.drag.guide.orientation == .Vertical ? .Resize_EW : .Resize_NS, true
	}
	i, ok := guide_at_handle(w, id)
	if !ok { return .Auto, false }
	return w.doc.guides[i].orientation == .Vertical ? .Resize_EW : .Resize_NS, true
}

// guide_drag_current reports whether the dragged guide is still the one
// pressed: an undo or another author may have moved or removed it.
guide_drag_current :: proc(w: ^Window) -> bool {
	d := &w.guides.drag
	return d.active && !w.guides.guides_hidden && d.index < len(w.doc.guides) && w.doc.guides[d.index] == d.guide
}

// guides_pointer drags a guide. The release moves it, or removes it if the
// pointer has left the slide across the guide's axis; either is one undo step.
guides_pointer :: proc(w: ^Window, ev: sdlhost.Pointer_Event) -> (changed: bool, handled: bool) {
	d := &w.guides.drag
	switch ev.phase {
	case .Press:
		i, ok := guide_at_handle(w, ev.target_id)
		if !ok || !ev.has_target { return false, false }
		g := w.doc.guides[i]
		d^ = {active = true, index = i, guide = g, point = ev.point, position = g.position}
		return true, true
	case .Move, .Release:
		if !d.active { return false, false }
		if !guide_drag_current(w) {
			d^ = {}
			return true, true
		}
		sheet := editor_slide_bounds(w)
		extent := deck.guide_extent(w.doc, d.guide.orientation)
		along, start, size := ev.point.x, sheet.x, sheet.width
		if d.guide.orientation == .Horizontal { along, start, size = ev.point.y, sheet.y, sheet.height }
		d.point = ev.point
		d.off = along < start || along > start + size
		if size > 0 {
			emu := math.round(f64(along - start) * f64(extent) / f64(size))
			d.position = i32(clamp(emu, 0, f64(extent)))
		}
		if ev.phase == .Release {
			index, off, position := d.index, d.off, d.position
			d^ = {}
			if off { deck.remove_guide(w.doc, index, PERSON) }
			else if position != w.doc.guides[index].position { deck.move_guide(w.doc, index, position, PERSON) }
		}
		return true, true
	case .Cancel:
		if !d.active { return false, false }
		d^ = {}
		return true, true
	}
	return false, false
}

// guide_readout says where a guide is, measured from the slide's left edge
// (vertical) or top edge (horizontal).
guide_readout :: proc(w: ^Window, position: i32, off: bool) -> string {
	if off { return "Remove guide" }
	return fmt.bprintf(w.guides.readout[:], "%.2f in", f64(position) / EMU_PER_INCH)
}

// guides_elements draws the grid and guides over the slide. With neither
// shown it does nothing.
guides_elements :: proc(w: ^Window, sheet: dagda.Rect, out: []dagda.Canvas_Element) -> (n: int) {
	gv := &w.guides
	show_guides := guides_shown(w)
	if !gv.show_grid && !show_guides { return 0 }
	if sheet.width <= 0 || sheet.height <= 0 || len(out) < GUIDE_ELEMENT_COUNT { return 0 }
	sx, sy := chrome_device_scale(w)
	z := zoom_canvas_scale(w)
	dx, dy := max(sx * z, 1e-3), max(sy * z, 1e-3)
	// One device pixel wide, on a device pixel boundary.
	column :: proc(x, y, h, dx: f32) -> dagda.Rect { return {math.floor(x * dx) / dx, y, 1 / dx, h} }
	row :: proc(x, y, wd, dy: f32) -> dagda.Rect { return {x, math.floor(y * dy) / dy, wd, 1 / dy} }
	slide_w, slide_h := f64(deck.guide_extent(w.doc, .Vertical)), f64(deck.guide_extent(w.doc, .Horizontal))

	if gv.show_grid {
		bg := backdrop_color(w.doc, deck.slide_by_id(w.doc, w.selected))
		dark := int(bg.r) + int(bg.g) + int(bg.b) < 380
		color := dark ? dagda.Color{255, 255, 255, 56} : dagda.Color{0, 0, 0, 44}
		spacing := f64(deck.grid_spacing_of(w.doc))
		px_per_emu := f64(sheet.width) / slide_w
		step := spacing
		for step * px_per_emu * f64(z) < f64(GRID_MIN_GAP_PX) || slide_w / step + slide_h / step > GRID_LINE_CAP {
			step += spacing
		}
		used := 0
		for k := step; k < slide_w && used < GRID_LINE_CAP; k += step {
			id := gv.ids[GUIDE_ID_GRID + used]
			chrome_add_graphic(w, {id = id, fill = color, stroke = color, stroke_width = 1 / dx})
			out[n] = {info = {id = id, role = ROLE_GRID_LINE}, kind = .Frame, bounds = column(sheet.x + f32(k * px_per_emu), sheet.y, sheet.height, dx)}
			n += 1
			used += 1
		}
		for k := step; k < slide_h && used < GRID_LINE_CAP; k += step {
			id := gv.ids[GUIDE_ID_GRID + used]
			chrome_add_graphic(w, {id = id, fill = color, stroke = color, stroke_width = 1 / dy})
			out[n] = {info = {id = id, role = ROLE_GRID_LINE}, kind = .Frame, bounds = row(sheet.x, sheet.y + f32(k * px_per_emu), sheet.width, dy)}
			n += 1
			used += 1
		}
	}

	if !show_guides { return }
	if gv.drag.active && !guide_drag_current(w) { gv.drag = {} }
	color := dagda.Color{224, 128, 0, 235}
	grab := GUIDE_GRAB_PX / max(z, 1e-3)
	for g, i in w.doc.guides {
		if i >= deck.MAX_GUIDES { break }
		position := g.position
		dragging := gv.drag.active && gv.drag.index == i
		if dragging { position = gv.drag.position }
		line_id, handle_id := gv.ids[GUIDE_ID_LINE + i], gv.ids[GUIDE_ID_HANDLE + i]
		line, handle: dagda.Rect
		if g.orientation == .Vertical {
			x := sheet.x + f32(f64(position) * f64(sheet.width) / slide_w)
			if dragging { x = clamp(gv.drag.point.x, sheet.x - 2 * grab, sheet.x + sheet.width + 2 * grab) }
			line = column(x, sheet.y, sheet.height, dx)
			handle = {x - grab, sheet.y, 2 * grab, sheet.height}
		} else {
			y := sheet.y + f32(f64(position) * f64(sheet.height) / slide_h)
			if dragging { y = clamp(gv.drag.point.y, sheet.y - 2 * grab, sheet.y + sheet.height + 2 * grab) }
			line = row(sheet.x, y, sheet.width, dy)
			handle = {sheet.x, y - grab, sheet.width, 2 * grab}
		}
		col := color
		if dragging && gv.drag.off { col.a = 110 }
		chrome_add_graphic(w, {id = line_id, fill = col, stroke = col, stroke_width = g.orientation == .Vertical ? 1 / dx : 1 / dy})
		out[n] = {info = {id = line_id, role = ROLE_GUIDE}, kind = .Frame, bounds = line}
		n += 1
		// No graphic: the strip is invisible, but it takes the press.
		out[n] = {info = {id = handle_id, role = ROLE_GUIDE_HANDLE}, kind = .Rectangle, bounds = handle}
		n += 1
	}
	if gv.drag.active {
		text := guide_readout(w, gv.drag.position, gv.drag.off)
		px := w.chrome.small_px / max(z, 1e-3)
		width := f32(math.ceil(chrome_measure_text(w, text, w.chrome.small_px))) + 14
		height := math.ceil(w.chrome.small_px) + 10
		width, height = width / max(z, 1e-3), height / max(z, 1e-3)
		offset := 10 / max(z, 1e-3)
		id := gv.ids[GUIDE_ID_READOUT]
		out[n] = {info = {id = id, role = ROLE_GUIDE_POSITION}, kind = .Label, text = text,
		          bounds = {gv.drag.point.x + offset, gv.drag.point.y + offset, width, height}}
		chrome_add_label_style(w, id, {box = .Box, font_size = px, align = .Center, valign = .Middle})
		n += 1
	}
	return
}
