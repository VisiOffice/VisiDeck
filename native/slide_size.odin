package main

import "core:math"
import "dagda:dagda"
import deck "../deck"

// Slide size (#23). Every surface that draws a slide (editor sheet,
// thumbnails, sorter, Slide Master view, Present, Presenter View and PNG
// export) takes its shape from the deck: 16:9, 4:3, or the size an imported
// file kept. The formulas below reduce to the old 16:9 ones exactly for a
// 16:9 deck, so nothing about one moves by a pixel.

// slide_ratio is the slide's width to height as two numbers aspect
// arithmetic multiplies and divides by: 16 and 9 for 16:9, 4 and 3 for 4:3.
slide_ratio :: proc(d: ^deck.Deck) -> (across, down: f32) {
	switch deck.slide_size_preset(d) {
	case .Wide: return 16, 9
	case .Standard: return 4, 3
	case .Custom:
	}
	w, h := deck.slide_dimensions(d)
	return f32(w), f32(h)
}

// fit_slide_ratio centres the largest rectangle of the deck's shape inside
// container.
fit_slide_ratio :: proc(d: ^deck.Deck, container: dagda.Rect) -> dagda.Rect {
	if container.width <= 0 || container.height <= 0 { return {} }
	across, down := slide_ratio(d)
	w := container.width
	h := w * down / across
	if h > container.height {
		h = container.height
		w = h * across / down
	}
	return {
		x      = container.x + (container.width - w) * 0.5,
		y      = container.y + (container.height - h) * 0.5,
		width  = w,
		height = h,
	}
}

// slide_points_wide is the slide's width in points: 960 for 16:9, 720 for
// 4:3. A sheet's width over it is the size of a point on that sheet.
slide_points_wide :: proc(d: ^deck.Deck) -> f32 {
	w, _ := deck.slide_dimensions(d)
	return f32(w) / 12700
}

// sheet_point_scale is how many pixels one point of slide text takes on a
// sheet showing the whole slide.
sheet_point_scale :: proc(d: ^deck.Deck, sheet: dagda.Rect) -> f32 {
	return sheet.width / slide_points_wide(d)
}

// sheet_wide_width is the width a 16:9 sheet as tall as this one would
// have: the sheet's own width for a 16:9 deck.
sheet_wide_width :: proc(d: ^deck.Deck, sheet: dagda.Rect) -> f32 {
	if deck.slide_size_preset(d) == .Wide { return sheet.width }
	return sheet_point_scale(d, sheet) * 960
}

// sheet_emu_scale is how many pixels one EMU takes on the sheet.
sheet_emu_scale :: proc(d: ^deck.Deck, sheet: dagda.Rect) -> f32 {
	w, _ := deck.slide_dimensions(d)
	return sheet.width / f32(w)
}

// sheet_to_emu turns a distance on the sheet (pixels) into EMU, each axis
// by the slide's own extent.
sheet_to_emu :: proc(d: ^deck.Deck, sheet: dagda.Rect, dx, dy: f64) -> (ex, ey: i64) {
	w, h := deck.slide_dimensions(d)
	return i64(math.round(dx * f64(w) / f64(sheet.width))), i64(math.round(dy * f64(h) / f64(sheet.height)))
}

// present_canvas_size is the Present canvas for the deck: PRESENT_CANVAS_SIZE
// for 16:9, as tall and as wide as the slide's shape for any other, so the
// host scales the slide itself to fill the display.
present_canvas_size :: proc(d: ^deck.Deck) -> dagda.Size {
	if deck.slide_size_preset(d) == .Wide { return PRESENT_CANVAS_SIZE }
	across, down := slide_ratio(d)
	return {width = PRESENT_CANVAS_SIZE.height * across / down, height = PRESENT_CANVAS_SIZE.height}
}

present_sheet_for :: proc(d: ^deck.Deck) -> dagda.Rect {
	size := present_canvas_size(d)
	return {0, 0, size.width, size.height}
}

// present_shift moves a rectangle laid out on the 16:9 Present canvas,
// anchored to its right edge, onto the deck's canvas.
present_shift :: proc(d: ^deck.Deck, r: dagda.Rect) -> dagda.Rect {
	out := r
	out.x += present_canvas_size(d).width - PRESENT_CANVAS_SIZE.width
	return out
}

// zoom_slide_base is the slide's size in points: 960 × 540 for 16:9,
// 720 × 540 for 4:3.
zoom_slide_base :: proc(w: ^Window) -> (width, height: f32) {
	if deck.slide_size_preset(w.doc) == .Wide { return ZOOM_SLIDE_BASE_WIDTH, ZOOM_SLIDE_BASE_HEIGHT }
	_, h := deck.slide_dimensions(w.doc)
	return slide_points_wide(w.doc), f32(h) / 12700
}

// Design > Slide Size (#23): Widescreen (16:9) or Standard (4:3), each the
// deck's own size and one undo step, or Custom Size… (slide_size_dialog.odin).
ROLE_SLIDE_SIZE_MENU :: "design.slide_size"

slide_size_command_preset :: proc(command: Command) -> deck.Slide_Size_Preset {
	return command == .Slide_Size_Standard ? .Standard : .Wide
}

slide_size_command_available :: proc(w: ^Window, command: Command) -> bool {
	return w.file.prompt == .None && w.choosing == .None && !w.presenting && !w.master_view.active
}

slide_size_command_text :: proc(command: Command) -> string {
	#partial switch command {
	case .Slide_Size_Menu: return "Slide Size"
	case .Slide_Size_Standard: return "Standard (4:3)"
	case .Slide_Size_Custom: return "Custom Size…"
	}
	return "Widescreen (16:9)"
}

slide_size_command_run :: proc(w: ^Window, command: Command, actor: deck.Actor) -> bool {
	preset := slide_size_command_preset(command)
	if deck.slide_size_preset(w.doc) == preset { return false }
	return deck.set_slide_size_preset(w.doc, preset, actor).changed
}

// slide_size_menu_sync checks the deck's size and gives Slide Size its
// submenu.
slide_size_menu_sync :: proc(w: ^Window, checks: []dagda.Menu_Check) {
	current := deck.slide_size_preset(w.doc)
	checks[0] = {id = command_id(w, .Slide_Size_Wide)^, checked = current == .Wide}
	checks[1] = {id = command_id(w, .Slide_Size_Standard)^, checked = current == .Standard}
	if objs := w.menus.objects; objs != nil {
		items := w.menus.bar_items[:]
		objs.submenus[SLIDE_SIZE_SUBMENU_INDEX] = {item_id = command_id(w, .Slide_Size_Menu)^, items = items[int(Command.Slide_Size_Wide):int(Command.Slide_Size_Custom) + 1]}
	}
}
