package main

import "core:c"
import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import sdl "vendor:sdl3"

// Title_Layout is what one view shows for one title: the committed
// text, split around any IME preedit when that view is being edited,
// with the caret and selection positions. Painting and the IME
// candidate position both come from it. All strings are borrowed from
// the deck or the text session and all positions are in window
// coordinates.
Title_Layout :: struct {
	box:       dagda.Rect,
	text_x:    f32,
	text_y:    f32,
	px:        f32,
	editing:   bool,
	before:    string,
	preedit:   string,
	after:     string,
	preedit_x: f32,
	after_x:   f32,
	caret_x:   f32,
	has_sel:   bool,
	sel_x:     f32,
	sel_w:     f32,
}

rune_offset :: proc(s: string, rune_index: int) -> int {
	seen := 0
	for _, offset in s {
		if seen == rune_index {
			return offset
		}
		seen += 1
	}
	return len(s)
}

// title_layout resolves how a view shows the title with the given ID.
// It reports false when that view does not currently show the title.
title_layout :: proc(app: ^App, view: View_Id, id: dagda.Object_Id) -> (Title_Layout, bool) {
	element, found := view_element(app, view, id)
	if !found {
		return {}, false
	}
	px := OUTLINE_TEXT_PX
	inset := OUTLINE_TEXT_INSET
	if view == .Canvas {
		scale := app.canvas.frame.transform.scale
		px = max(HEADLINE_TEXT_PX * scale, 8)
		inset = HEADLINE_TEXT_INSET * scale
	}
	layout := Title_Layout {
		box    = element.bounds,
		text_x = element.bounds.x + inset,
		text_y = element.bounds.y + (element.bounds.height - px) * 0.5,
		px     = px,
		before = element.text,
	}
	layout.preedit_x = layout.text_x + sdlhost.font_measure_width(&app.font, element.text, px)
	layout.after_x = layout.preedit_x
	layout.caret_x = layout.preedit_x

	layout.editing = app.focus == view && id == selected_title(app).object.id
	if !layout.editing {
		return layout, true
	}
	committed := element.text
	sel_start, sel_end := dagda.selection_bounds(&app.session)
	sel_start = clamp(sel_start, 0, len(committed))
	sel_end = clamp(sel_end, sel_start, len(committed))

	if !dagda.is_composing(&app.session) {
		caret := clamp(app.session.caret, 0, len(committed))
		layout.caret_x = layout.text_x + sdlhost.font_measure_width(&app.font, committed[:caret], px)
		if sel_start < sel_end {
			layout.has_sel = true
			layout.sel_x = layout.text_x + sdlhost.font_measure_width(&app.font, committed[:sel_start], px)
			layout.sel_w = sdlhost.font_measure_width(&app.font, committed[sel_start:sel_end], px)
		}
		return layout, true
	}

	// The preedit stands in for the selection until it is committed.
	layout.before = committed[:sel_start]
	layout.preedit = app.session.preedit
	layout.after = committed[sel_end:]
	layout.preedit_x = layout.text_x + sdlhost.font_measure_width(&app.font, layout.before, px)
	layout.after_x = layout.preedit_x + sdlhost.font_measure_width(&app.font, layout.preedit, px)
	runes := utf8.rune_count_in_string(layout.preedit)
	caret_rune := runes
	if app.session.preedit_start >= 0 {
		caret_rune = clamp(app.session.preedit_start + max(app.session.preedit_length, 0), 0, runes)
	}
	layout.caret_x =
		layout.preedit_x +
		sdlhost.font_measure_width(&app.font, layout.preedit[:rune_offset(layout.preedit, caret_rune)], px)
	return layout, true
}

fill :: proc(r: ^sdl.Renderer, rect: dagda.Rect, color: sdl.Color) {
	frect := sdl.FRect{x = rect.x, y = rect.y, w = rect.width, h = rect.height}
	sdl.SetRenderDrawColor(r, color.r, color.g, color.b, color.a)
	sdl.RenderFillRect(r, &frect)
}

outline_rect :: proc(r: ^sdl.Renderer, rect: dagda.Rect, color: sdl.Color) {
	frect := sdl.FRect{x = rect.x, y = rect.y, w = rect.width, h = rect.height}
	sdl.SetRenderDrawColor(r, color.r, color.g, color.b, color.a)
	sdl.RenderRect(r, &frect)
}

draw_title :: proc(app: ^App, layout: Title_Layout, color: sdl.Color) {
	r := app.renderer
	clip := sdl.Rect {
		x = c.int(layout.box.x),
		y = c.int(layout.box.y),
		w = c.int(layout.box.width),
		h = c.int(layout.box.height),
	}
	sdl.SetRenderClipRect(r, &clip)
	defer sdl.SetRenderClipRect(r, nil)

	band_y := layout.text_y - layout.px * 0.1
	band_h := layout.px * 1.3
	if layout.has_sel {
		fill(r, {x = layout.sel_x, y = band_y, width = max(layout.sel_w, 2), height = band_h}, {52, 92, 152, 255})
	}
	sdlhost.font_draw_text(&app.font, r, layout.before, layout.text_x, layout.text_y, layout.px, color)
	if len(layout.preedit) > 0 {
		preedit_w := layout.after_x - layout.preedit_x
		fill(r, {x = layout.preedit_x, y = band_y, width = preedit_w, height = band_h}, {76, 54, 24, 255})
		sdlhost.font_draw_text(&app.font, r, layout.preedit, layout.preedit_x, layout.text_y, layout.px, {255, 214, 122, 255})
		fill(r, {x = layout.preedit_x, y = band_y + band_h - 2, width = preedit_w, height = 2}, {245, 180, 72, 255})
	}
	sdlhost.font_draw_text(&app.font, r, layout.after, layout.after_x, layout.text_y, layout.px, color)
	if layout.editing {
		fill(r, {x = layout.caret_x, y = band_y, width = 2, height = band_h}, {118, 185, 255, 255})
	}
}

app_draw :: proc(app: ^App) {
	r := app.renderer
	sdl.SetRenderDrawColor(r, 14, 16, 22, 255)
	sdl.RenderClear(r)

	// Outline.
	fill(r, {x = app.outline.origin.x, y = app.outline.origin.y, width = app.outline.size.width, height = app.outline.size.height}, {22, 25, 32, 255})
	selected_id := selected_title(app).object.id
	for element, i in app.outline.frame.elements {
		layout, _ := title_layout(app, .Outline, element.info.id)
		is_selected := element.info.id == selected_id
		fill(r, layout.box, is_selected ? sdl.Color{38, 52, 78, 255} : sdl.Color{28, 32, 42, 255})
		if layout.editing {
			outline_rect(r, layout.box, {86, 156, 246, 255})
		}
		number := fmt.tprintf("%d", i + 1)
		sdlhost.font_draw_text(&app.font, r, number, layout.box.x + 12, layout.text_y, layout.px, {120, 132, 154, 255})
		draw_title(app, layout, {232, 237, 245, 255})
	}
	sdlhost.font_draw_text(&app.font, r, app.status, 16, app.outline.size.height - 30, 13, {136, 152, 178, 255})

	// Canvas: the slide sheet, fitted and centred in its pane.
	t := app.canvas.frame.transform
	sheet := dagda.Rect {
		x      = app.canvas.origin.x + t.offset.x,
		y      = app.canvas.origin.y + t.offset.y,
		width  = t.canvas.width * t.scale,
		height = t.canvas.height * t.scale,
	}
	fill(r, sheet, {246, 247, 250, 255})
	if layout, ok := title_layout(app, .Canvas, selected_id); ok {
		if layout.editing {
			outline_rect(r, layout.box, {86, 156, 246, 255})
		}
		draw_title(app, layout, {24, 28, 38, 255})
	}
}

app_save_screenshot :: proc(app: ^App, path: string) -> bool {
	surface := sdl.RenderReadPixels(app.renderer, nil)
	if surface == nil {
		fmt.eprintf("SDL_RenderReadPixels failed: %s\n", sdl.GetError())
		return false
	}
	defer sdl.DestroySurface(surface)
	cpath := strings.clone_to_cstring(path)
	defer delete(cpath)
	if !sdl.SavePNG(surface, cpath) {
		fmt.eprintf("SDL_SavePNG(%q) failed: %s\n", path, sdl.GetError())
		return false
	}
	return true
}

// app_render paints the window and, when a path is given, saves the
// painted frame as a PNG before presenting it.
app_render :: proc(app: ^App, screenshot_path := "") -> bool {
	app_draw(app)
	ok := true
	if len(screenshot_path) > 0 {
		ok = app_save_screenshot(app, screenshot_path)
	}
	sdl.RenderPresent(app.renderer)
	app.needs_redraw = false
	free_all(context.temp_allocator)
	return ok
}
