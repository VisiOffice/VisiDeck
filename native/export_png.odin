// Export the current slide as a PNG image.
//
// Renders the slide through Dagda's offscreen software renderer using the
// same Present layout (theme background, shapes, pictures, title, body with
// bullets, independent text boxes and layer order) with no editor chrome or
// Present corner controls, and writes the PNG through atomic_write.
package main

import "core:c"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import aw "../atomic_write"
import deck "../deck"
import exporter "../export"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import sdl "vendor:sdl3"

EXPORT_MENU_LABEL :: "Export"
EXPORT_PNG_LABEL :: "Current Slide as PNG…"
EXPORT_PNG_PALETTE_LABEL :: "Export Current Slide as PNG…"
EXPORTED_PNG_MESSAGE :: "Exported PNG"

ROLE_EXPORT_MENU :: "file.export"
ROLE_EXPORT_PNG :: "deck.export_png"
ROLE_EXPORT_PNG_PANEL :: "export_png.panel"
ROLE_EXPORT_PNG_TITLE :: "export_png.title"
ROLE_EXPORT_PNG_HINT :: "export_png.hint"
ROLE_EXPORT_PNG_720 :: "export_png.size_720"
ROLE_EXPORT_PNG_1080 :: "export_png.size_1080"
ROLE_EXPORT_PNG_2160 :: "export_png.size_2160"
ROLE_EXPORT_PNG_CONFIRM :: "export_png.confirm"
ROLE_EXPORT_PNG_CANCEL :: "export_png.cancel"

PNG_MIN_DIM :: 16
PNG_MAX_DIM :: 8192

PNG_Size :: struct {
	width:  int,
	height: int,
}

PNG_Size_Preset :: enum {
	HD_720,
	HD_1080,
	UHD_2160,
}

PNG_DEFAULT_PRESET :: PNG_Size_Preset.HD_1080

PNG_PRESET_WIDTHS :: [PNG_Size_Preset]int {
	.HD_720   = 1280,
	.HD_1080  = 1920,
	.UHD_2160 = 3840,
}

PNG_PRESET_ROLES :: [PNG_Size_Preset]string {
	.HD_720   = ROLE_EXPORT_PNG_720,
	.HD_1080  = ROLE_EXPORT_PNG_1080,
	.UHD_2160 = ROLE_EXPORT_PNG_2160,
}

PNG_EXPORT_ID_PANEL :: 0
PNG_EXPORT_ID_TITLE :: 1
PNG_EXPORT_ID_HINT :: 2
PNG_EXPORT_ID_720 :: 3
PNG_EXPORT_ID_1080 :: 4
PNG_EXPORT_ID_2160 :: 5
PNG_EXPORT_ID_CONFIRM :: 6
PNG_EXPORT_ID_CANCEL :: 7
PNG_EXPORT_VIEW_ID_COUNT :: 8

PNG_Export_State :: struct {
	view_ids: [PNG_EXPORT_VIEW_ID_COUNT]dagda.Object_Id,
	open:     bool,
	preset:   PNG_Size_Preset,
}

// Export_PNG_Proc renders one slide at size and writes it atomically to path.
Export_PNG_Proc :: #type proc(doc: ^deck.Deck, slide: deck.Slide_Id, path: string, size: PNG_Size) -> exporter.Error

png_export_id :: proc(w: ^Window, slot: int) -> dagda.Object_Id {
	return w.png_export.view_ids[slot]
}

// Compute the aspect-preserving pixel size for a requested width.
png_size_for_width :: proc(
	width: int,
	aspect_w: int = int(deck.SLIDE_WIDTH_EMU),
	aspect_h: int = int(deck.SLIDE_HEIGHT_EMU),
) -> (size: PNG_Size, ok: bool) {
	if width < PNG_MIN_DIM || width > PNG_MAX_DIM || aspect_w <= 0 || aspect_h <= 0 {
		return {}, false
	}
	height := max(1, int(math.round(f64(width) * f64(aspect_h) / f64(aspect_w))))
	if height < PNG_MIN_DIM || height > PNG_MAX_DIM {
		return {}, false
	}
	return {width = width, height = height}, true
}

// Fit requested dimensions to the deck's aspect ratio without distortion or
// letterboxing. Exact matching ratios keep their exact pixel dimensions.
png_fit_size :: proc(
	requested: PNG_Size,
	aspect_w: int = int(deck.SLIDE_WIDTH_EMU),
	aspect_h: int = int(deck.SLIDE_HEIGHT_EMU),
) -> (size: PNG_Size, ok: bool) {
	if requested.width < PNG_MIN_DIM || requested.height < PNG_MIN_DIM ||
	   requested.width > PNG_MAX_DIM || requested.height > PNG_MAX_DIM ||
	   aspect_w <= 0 || aspect_h <= 0 {
		return {}, false
	}
	if i64(requested.width) * i64(aspect_h) <= i64(requested.height) * i64(aspect_w) {
		return png_size_for_width(requested.width, aspect_w, aspect_h)
	}
	width := max(1, int(math.round(f64(requested.height) * f64(aspect_w) / f64(aspect_h))))
	if width < PNG_MIN_DIM || width > PNG_MAX_DIM {
		return {}, false
	}
	return {width = width, height = requested.height}, true
}

png_preset_size :: proc(
	preset: PNG_Size_Preset,
	aspect_w: int = int(deck.SLIDE_WIDTH_EMU),
	aspect_h: int = int(deck.SLIDE_HEIGHT_EMU),
) -> PNG_Size {
	widths := PNG_PRESET_WIDTHS
	size, ok := png_size_for_width(widths[preset], aspect_w, aspect_h)
	if !ok {
		return {width = 1920, height = 1080}
	}
	return size
}

png_preset_label :: proc(
	preset: PNG_Size_Preset,
	buf: []u8,
	aspect_w: int = int(deck.SLIDE_WIDTH_EMU),
	aspect_h: int = int(deck.SLIDE_HEIGHT_EMU),
) -> string {
	sz := png_preset_size(preset, aspect_w, aspect_h)
	return fmt.bprintf(buf, "%d×%d", sz.width, sz.height)
}

// Match Dagda's host font policy: honor DAGDA_FONT_SYSTEM if set, stay
// deterministic on dummy/offscreen video drivers, and load installed system
// fonts on desktop displays or headless CLI runs.
@(private = "file")
png_use_system_fonts :: proc() -> bool {
	if v, ok := os.lookup_env("DAGDA_FONT_SYSTEM", context.allocator); ok {
		defer delete(v)
		if v == "1" || strings.equal_fold(v, "true") || strings.equal_fold(v, "yes") {
			return true
		}
		if v == "0" || strings.equal_fold(v, "false") || strings.equal_fold(v, "no") {
			return false
		}
	}
	if drv := sdl.GetCurrentVideoDriver(); drv != nil {
		name := string(drv)
		if name == "dummy" || name == "offscreen" {
			return false
		}
	}
	return true
}

@(private = "file")
PNG_Render_Context :: struct {
	doc:           ^deck.Deck,
	slide:         ^deck.Slide,
	out_size:      PNG_Size,
	bg_id:         dagda.Object_Id,
	elements:      [deck.MAX_LAYERS + 4]dagda.Canvas_Element,
	graphics:      [deck.MAX_SLIDE_SHAPES + 1]sdlhost.Graphic,
	images:        [deck.MAX_SLIDE_SHAPES]sdlhost.Image_Source,
	label_styles:  [2 + deck.MAX_SLIDE_SHAPES]dagda.Label_Style_Entry,
	styled_texts:  [2 + deck.MAX_SLIDE_SHAPES]dagda.Styled_Text_Entry,
	text_families: [2 + deck.MAX_SLIDE_SHAPES]sdlhost.Text_Family_Entry,
	spans:         [2 + deck.MAX_SLIDE_SHAPES][dynamic]dagda.Text_Style_Span,
	bullets:       Bullet_Layout,
	picture_views: Picture_Views,
}

@(private = "file")
png_render_context_destroy :: proc(ctx: ^PNG_Render_Context) {
	for &sp in ctx.spans {
		delete(sp)
	}
	bullet_layout_destroy(&ctx.bullets)
	release_picture_views(&ctx.picture_views)
}

@(private = "file")
png_pick_bg_id :: proc(s: ^deck.Slide) -> dagda.Object_Id {
	candidate := dagda.Object_Id(1)
	for {
		collision := candidate == s.title.info.id || candidate == s.body.info.id
		if !collision {
			for sh in s.shapes {
				if sh.id == candidate {
					collision = true
					break
				}
			}
		}
		if !collision {
			for &box in s.boxes {
				if box.live && box.field.info.id == candidate {
					collision = true
					break
				}
			}
		}
		if !collision {
			return candidate
		}
		candidate += 1
	}
}

@(private = "file")
png_set_styled :: proc(ctx: ^PNG_Render_Context, slot: int, id: dagda.Object_Id, f: deck.Formatting, scale: f32) {
	spans := &ctx.spans[slot]
	clear(spans)
	for run in f.runs {
		append(spans, dagda.Text_Style_Span{run.start, run.end, canvas_character(run.style, scale, &ctx.doc.fonts)})
	}
	ctx.text_families[slot] = {id = id, family = deck.font_name(&ctx.doc.fonts, ctx.doc.fonts.default_family)}
	ctx.styled_texts[slot] = {id = id, spans = spans[:], paragraph_aligns = f.aligns[:]}
}

// Build a clean Present canvas for the slide: theme background, shapes,
// pictures, title, body (with Present bullet wrapping), and independent text
// boxes in document layer order, with no editor chrome or Present controls.
@(private = "file")
png_render_canvas :: proc(user_data: rawptr) -> dagda.Canvas {
	ctx := (^PNG_Render_Context)(user_data)
	doc := ctx.doc
	s := ctx.slide
	sheet := PRESENT_SHEET
	colors := deck.palette(doc.theme)
	px_scale := f32(ctx.out_size.width) / PRESENT_CANVAS_SIZE.width
	emu_scale := sheet.width / deck.SLIDE_WIDTH_EMU
	text_scale := sheet.width / 960

	// Element 0 is the slide sheet background.
	n := 0
	ctx.graphics[deck.MAX_SLIDE_SHAPES] = {id = ctx.bg_id, fill = colors.background}
	ctx.elements[n] = {info = {id = ctx.bg_id, role = ROLE_PRESENT_SLIDE}, kind = .Rectangle, bounds = sheet}
	n += 1

	first_layer := n
	roles := deck.SHAPE_ROLES
	kinds := [deck.Shape_Kind]dagda.Element_Kind{.Rectangle = .Rectangle, .Ellipse = .Ellipse, .Line = .Line, .Picture = .Image}
	for sh, i in s.shapes {
		bounds := deck.slide_bounds(sh.rect, sheet)
		ctx.elements[n] = {info = {id = sh.id, role = roles[sh.kind]}, kind = kinds[sh.kind], bounds = bounds}
		g := sdlhost.Graphic{
			id            = sh.id,
			fill          = sh.fill,
			stroke        = sh.outline,
			stroke_width  = f32(sh.outline_width) * emu_scale,
			corner_radius = f32(sh.corner_radius) * emu_scale,
			start         = {f32(sh.line_ends & 1), f32((sh.line_ends >> 1) & 1)},
			end           = {f32((sh.line_ends >> 2) & 1), f32((sh.line_ends >> 3) & 1)},
		}
		if sh.kind == .Picture {
			pic := deck.picture_by_hash(doc, sh.image)
			visible := deck.visible_picture_rect(sh.rect)
			bounds = deck.slide_bounds(visible, sheet)
			ctx.elements[n].bounds = bounds
			sample_bounds := dagda.Rect{
				x      = bounds.x * px_scale,
				y      = bounds.y * px_scale,
				width  = bounds.width * px_scale,
				height = bounds.height * px_scale,
			}
			source := picture_view(&ctx.picture_views, pic, sh.rect, visible, sample_bounds)
			ctx.images[i] = source
			g.image_id = source.id
		}
		ctx.graphics[i] = g
		n += 1
	}

	style_slot := 0
	// Title placeholder (empty draws nothing, matching Present).
	ctx.label_styles[style_slot] = {
		id = s.title.info.id,
		style = {
			box       = .None,
			color     = colors.title,
			font_size = PRESENT_TITLE_FONT_SIZE,
			align     = .Left,
			valign    = .Middle,
		},
	}
	png_set_styled(ctx, style_slot, s.title.info.id, s.title.format, text_scale)
	style_slot += 1
	title_bounds := deck.project_box(s.title.rect, deck.DEFAULT_TITLE_RECT, sheet, PRESENT_TITLE)
	ctx.elements[n] = {info = {id = s.title.info.id, role = ROLE_PRESENT_TITLE}, kind = .Label, text = string(s.title.text), bounds = title_bounds}
	n += 1

	// Body placeholder with Present bullet wrapping (empty draws nothing).
	body_bounds := deck.project_box(s.body.rect, deck.DEFAULT_BODY_RECT, sheet, PRESENT_BODY)
	body_label := bullet_label(&ctx.bullets, string(s.body.text), body_bounds.width, s.body.format)
	body_format := ctx.bullets.transformed ? ctx.bullets.format : s.body.format
	ctx.label_styles[style_slot] = {
		id = s.body.info.id,
		style = {
			box       = .None,
			color     = colors.body,
			font_size = PRESENT_BODY_FONT_SIZE,
			align     = .Left,
			valign    = .Top,
		},
	}
	png_set_styled(ctx, style_slot, s.body.info.id, body_format, text_scale)
	style_slot += 1
	ctx.elements[n] = {info = {id = s.body.info.id, role = ROLE_PRESENT_BODY}, kind = .Label, text = body_label, bounds = body_bounds}
	n += 1

	// Independent text boxes.
	for &box in s.boxes {
		if !box.live {
			continue
		}
		f := &box.field
		bounds := deck.slide_bounds(f.rect, sheet)
		ctx.label_styles[style_slot] = {
			id = f.info.id,
			style = {
				box       = .None,
				color     = colors.body,
				font_size = max(4, f32(box.default_points) * text_scale),
				valign    = .Top,
				align     = .Left,
			},
		}
		png_set_styled(ctx, style_slot, f.info.id, f.format, text_scale)
		style_slot += 1
		ctx.elements[n] = {info = {id = f.info.id, role = "present.text_box"}, kind = .Label, text = string(f.text), bounds = bounds}
		n += 1
	}

	// Arrange objects in the slide's back-to-front layer order, skipping hidden
	// placeholders (e.g., Blank / Section Header layouts).
	ordered: [deck.MAX_LAYERS]dagda.Canvas_Element
	k := 0
	for i in 0 ..< deck.layer_count(s) {
		id := deck.layer_id(s, i)
		if !deck.layer_visible(s, id) {
			continue
		}
		for e in ctx.elements[first_layer:n] {
			if e.info.id == id {
				ordered[k] = e
				k += 1
				break
			}
		}
	}
	copy(ctx.elements[first_layer:], ordered[:k])
	n = first_layer + k
	return {size = PRESENT_CANVAS_SIZE, elements = ctx.elements[:n]}
}

// Render slide_id offscreen at size (aspect-preserving) and return PNG bytes
// owned by allocator. Never touches any open window.
export_slide_png_bytes :: proc(
	doc: ^deck.Deck,
	slide_id: deck.Slide_Id,
	size: PNG_Size,
	allocator := context.allocator,
) -> (png: []u8, err: exporter.Error) {
	if doc == nil || deck.slide_count(doc) == 0 {
		return nil, .Empty_Deck
	}
	s := deck.slide_by_id(doc, slide_id)
	if s == nil {
		return nil, .Empty_Deck
	}
	resolved, size_ok := png_fit_size(size)
	if !size_ok {
		return nil, .Write_Failed
	}

	// Verify every picture referenced by this slide before allocating or writing.
	for sh in s.shapes {
		if sh.kind != .Picture {
			continue
		}
		pic := deck.picture_by_hash(doc, sh.image)
		if pic == nil || !deck.verify_picture(pic) {
			return nil, .Invalid_Picture
		}
	}

	surface := sdl.CreateSurface(c.int(resolved.width), c.int(resolved.height), .RGBA32)
	if surface == nil {
		return nil, .Alloc_Failed
	}
	defer sdl.DestroySurface(surface)

	renderer := sdl.CreateSoftwareRenderer(surface)
	if renderer == nil {
		return nil, .Alloc_Failed
	}

	ctx, ctx_err := new(PNG_Render_Context)
	if ctx_err != nil {
		sdl.DestroyRenderer(renderer)
		return nil, .Alloc_Failed
	}
	defer {
		png_render_context_destroy(ctx)
		free(ctx)
	}
	ctx.doc = doc
	ctx.slide = s
	ctx.out_size = resolved
	ctx.bg_id = png_pick_bg_id(s)

	h, h_err := new(sdlhost.Host)
	if h_err != nil {
		sdl.DestroyRenderer(renderer)
		return nil, .Alloc_Failed
	}
	defer free(h)

	h.app = sdlhost.App{
		width         = i32(resolved.width),
		height        = i32(resolved.height),
		user_data     = ctx,
		canvas        = png_render_canvas,
		graphics      = ctx.graphics[:],
		images        = ctx.images[:],
		label_styles  = ctx.label_styles[:],
		styled_texts  = ctx.styled_texts[:],
		text_families = ctx.text_families[:],
	}
	h.viewport = {width = f32(resolved.width), height = f32(resolved.height)}
	h.renderer = renderer
	h.menu.highlighted = -1

	if !sdlhost.font_init_ex(&h.font, png_use_system_fonts()) {
		sdl.DestroyRenderer(renderer)
		return nil, .No_Font
	}
	defer {
		// Release renderer-owned textures before destroying the software renderer.
		sdlhost.font_destroy_textures(&h.font)
		sdlhost.destroy_image_cache(h)
		sdl.DestroyRenderer(renderer)
		sdlhost.font_destroy(&h.font)
		sdlhost.text_edit_destroy(&h.text_edit)
		sdlhost.hover_destroy(&h.hover)
		sdlhost.palette_destroy(h)
		delete(h.label_styles)
		delete(h.button_styles)
		delete(h.toggle_buttons)
		delete(h.styled_texts)
		delete(h.styled_text_spans)
		delete(h.styled_text_aligns)
		delete(h.paragraph_indents)
		delete(h.paragraph_tabs)
		delete(h.tab_stops)
		delete(h.text_families)
		delete(h.rotations)
		delete(h.gradients)
		delete(h.gradient_stops)
		delete(h.focus_scopes)
		delete(h.tooltips)
		delete(h.dropdown_entries)
		delete(h.dropdown_options)
		delete(h.color_entries)
		delete(h.color_swatches)
		dagda.frame_destroy(&h.driver_frame)
		dagda.frame_destroy(&h.frame)
	}

	if !sdlhost.host_rebuild_frame(h) {
		return nil, .Write_Failed
	}
	data, captured := sdlhost.host_capture_png(h, {width = resolved.width, height = resolved.height}, allocator)
	if !captured {
		return nil, .Write_Failed
	}
	return data, .None
}

// Render slide_id as a PNG and write it to path atomically (same inspect +
// temp file + fsync + rename flow as PDF and PPTX export).
export_slide_png_file :: proc(doc: ^deck.Deck, slide_id: deck.Slide_Id, path: string, size: PNG_Size) -> exporter.Error {
	exists, perm, inspect_err := aw.inspect(path)
	if inspect_err != .None {
		return .Write_Failed
	}
	data, err := export_slide_png_bytes(doc, slide_id, size)
	if err != .None {
		return err
	}
	defer delete(data)
	if aw.write_bytes(path, data, exists, perm) != .None {
		return .Write_Failed
	}
	return .None
}

// --- Size chooser modal dialog ---

png_export_open :: proc(w: ^Window) -> bool {
	if !window_can_export_png(w) {
		return false
	}
	w.png_export.open = true
	w.png_export.preset = PNG_DEFAULT_PRESET
	return true
}

png_export_clear_toggles :: proc(w: ^Window) {
	w.notes_toggle[9] = {}
	w.notes_toggle[10] = {}
	w.notes_toggle[11] = {}
}

png_export_close :: proc(w: ^Window) -> bool {
	if !w.png_export.open {
		return false
	}
	w.png_export.open = false
	png_export_clear_toggles(w)
	return true
}

png_export_key :: proc(w: ^Window, key: sdlhost.Key, mods: sdlhost.Key_Mods) -> bool {
	if !w.png_export.open {
		return false
	}
	if key == .Escape && mods == {} {
		return png_export_close(w)
	}
	return false
}

png_export_action :: proc(w: ^Window, id: dagda.Object_Id) -> (changed: bool, handled: bool) {
	if !w.png_export.open {
		return false, false
	}
	switch id {
	case png_export_id(w, PNG_EXPORT_ID_720):
		w.png_export.preset = .HD_720
		return true, true
	case png_export_id(w, PNG_EXPORT_ID_1080):
		w.png_export.preset = .HD_1080
		return true, true
	case png_export_id(w, PNG_EXPORT_ID_2160):
		w.png_export.preset = .UHD_2160
		return true, true
	case png_export_id(w, PNG_EXPORT_ID_CONFIRM):
		w.png_export.open = false
		png_export_clear_toggles(w)
		_ = window_choose_file(w, .Export_PNG)
		return true, true
	case png_export_id(w, PNG_EXPORT_ID_CANCEL):
		w.png_export.open = false
		png_export_clear_toggles(w)
		return true, true
	}
	return false, false
}

// Emit the PNG export size dialog when open. Does zero work when closed.
png_export_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	if !w.png_export.open || w.presenting {
		w.notes_toggle[9] = {}
		w.notes_toggle[10] = {}
		w.notes_toggle[11] = {}
		return 0
	}
	panel_id := png_export_id(w, PNG_EXPORT_ID_PANEL)
	panel := dialog_bounds(w, 480, 212)
	dialog_surface(w, out, {id = panel_id, role = ROLE_EXPORT_PNG_PANEL}, panel)
	n = 2
	x, y := panel.x + 20, panel.y + 20
	width := panel.width - 40

	title_id := png_export_id(w, PNG_EXPORT_ID_TITLE)
	dialog_element(out, &n, title_id, ROLE_EXPORT_PNG_TITLE, .Label, "Export Current Slide as PNG", {x, y, width, 32})
	dialog_label(w, out[n - 1], w.chrome.control_px * 1.25)

	hint_id := png_export_id(w, PNG_EXPORT_ID_HINT)
	dialog_element(out, &n, hint_id, ROLE_EXPORT_PNG_HINT, .Label, "Image size (16:9):", {x, y + 36, width, 24})
	dialog_label(w, out[n - 1], w.chrome.small_px, muted = true)

	// Three aspect-ratio-preserving size options (1920x1080 selected by default).
	bh := max(f32(34), w.chrome.button_h)
	gap := f32(8)
	opt_w := (width - 2 * gap) / 3
	opt_y := y + 68
	labels := [PNG_Size_Preset]string{
		.HD_720   = "1280×720",
		.HD_1080  = "1920×1080",
		.UHD_2160 = "3840×2160",
	}
	roles := PNG_PRESET_ROLES
	for preset in PNG_Size_Preset {
		i := int(preset)
		id := png_export_id(w, PNG_EXPORT_ID_720 + i)
		selected := w.png_export.preset == preset
		dialog_element(out, &n, id, roles[preset], .Button, labels[preset], {x + f32(i) * (opt_w + gap), opt_y, opt_w, bh})
		dialog_button(w, out[n - 1], selected)
		w.notes_toggle[9 + i] = {id = id, state = selected ? .On : .Off}
	}

	// Cancel and Export… buttons at bottom right.
	bw := min(f32(124), (width - gap) / 2)
	btn_y := panel.y + panel.height - 20 - bh
	cancel_id := png_export_id(w, PNG_EXPORT_ID_CANCEL)
	dialog_element(out, &n, cancel_id, ROLE_EXPORT_PNG_CANCEL, .Button, "Cancel", {x + width - 2 * bw - gap, btn_y, bw, bh})
	dialog_button(w, out[n - 1], false)

	confirm_id := png_export_id(w, PNG_EXPORT_ID_CONFIRM)
	dialog_element(out, &n, confirm_id, ROLE_EXPORT_PNG_CONFIRM, .Button, "Export…", {x + width - bw, btn_y, bw, bh})
	dialog_button(w, out[n - 1], true)

	dialog_scope(w, out[:n], confirm_id)
	return n
}
