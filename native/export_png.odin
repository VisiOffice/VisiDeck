// Export the current slide as a PNG image.
//
// Renders the slide offscreen via Dagda's sdlhost.render_png through the same
// Present slide-building code (present_slide_elements in present.odin) with no
// editor chrome, blank/end screens, or Present corner controls, and writes the
// PNG through atomic_write.
package main

import "core:fmt"
import "core:math"
import aw "../atomic_write"
import deck "../deck"
import exporter "../export"
import "dagda:dagda"
import "dagda:dagda/sdlhost"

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

// png_aspect is the slide's shape as png_size_for_width takes it (#23).
png_aspect :: proc(d: ^deck.Deck) -> (w, h: int) {
	sw, sh := deck.slide_dimensions(d)
	return int(sw), int(sh)
}

// The preset labels of a deck that is not 16:9, valid until the next frame.
@(private = "file")
png_label_bufs: [PNG_Size_Preset][32]u8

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
	// A size png_size_for_width made is already fitted; fitting its rounded
	// height again could take a pixel off the width that was asked for.
	if for_width, ok := png_size_for_width(requested.width, aspect_w, aspect_h); ok && for_width == requested {
		return requested, true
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

@(private = "file")
PNG_Render_Context :: struct {
	target:        Present_Slide_Target,
	elements:      [deck.MAX_LAYERS + deck.MAX_SLIDE_SHAPES + 4 + BACKDROP_SLOTS + FOOTER_IDS + BACKDROP_ART_CAP]dagda.Canvas_Element,
	footer_texts:  Footer_Texts,
	// The slide's shapes and sheet, then its backdrop's run.
	graphics:      [SHOW_SLIDE_GRAPHICS]sdlhost.Graphic,
	images:        [SHOW_SLIDE_GRAPHICS]sdlhost.Image_Source,
	label_styles:  [2 + deck.MAX_SLIDE_SHAPES + deck.MAX_PLACEHOLDERS + FOOTER_IDS + BACKDROP_ART_CAP]dagda.Label_Style_Entry,
	styled_texts:  [2 + deck.MAX_SLIDE_SHAPES + deck.MAX_PLACEHOLDERS + FOOTER_IDS + BACKDROP_ART_CAP]dagda.Styled_Text_Entry,
	wraps:         [2 + deck.MAX_SLIDE_SHAPES + deck.MAX_PLACEHOLDERS + FOOTER_IDS + BACKDROP_ART_CAP]dagda.Object_Id,
	text_families: [2 + deck.MAX_SLIDE_SHAPES + deck.MAX_PLACEHOLDERS + FOOTER_IDS + BACKDROP_ART_CAP]dagda.Text_Family_Entry,
	spans:         [2 + deck.MAX_SLIDE_SHAPES + deck.MAX_PLACEHOLDERS + FOOTER_IDS + BACKDROP_ART_CAP][dynamic]dagda.Text_Style_Span,
	aligns:        [2 + deck.MAX_SLIDE_SHAPES + deck.MAX_PLACEHOLDERS + FOOTER_IDS + BACKDROP_ART_CAP][dynamic]dagda.Text_Paragraph_Align,
	bullets:       Bullet_Layout,
	picture_views: Picture_Views,
	shape_paths:   Shape_Path_Storage(deck.MAX_SLIDE_SHAPES + BACKDROP_ART_CAP),
	paths:         Shape_Paths,
}

@(private = "file")
png_render_context_destroy :: proc(ctx: ^PNG_Render_Context) {
	for &sp in ctx.spans {
		delete(sp)
	}
	for &a in ctx.aligns {
		delete(a)
	}
	bullet_layout_destroy(&ctx.bullets)
	release_picture_views(&ctx.picture_views)
}

// An XOR mask that keeps shape text labels clear of the slide's other IDs.
@(private = "file")
png_pick_text_mask :: proc(s: ^deck.Slide, bg: dagda.Object_Id) -> dagda.Object_Id {
	taken :: proc(s: ^deck.Slide, bg, id: dagda.Object_Id) -> bool {
		if id == 0 || id == bg || deck.placeholder_by_id(s, id) != nil { return true }
		for sh in s.shapes { if sh.id == id { return true } }
		for &box in s.boxes { if box.live && box.field.info.id == id { return true } }
		return false
	}
	mask := dagda.Object_Id(0x2545_f491_4f6c_dd1d)
	for {
		free := true
		for sh in s.shapes {
			if sh.has_text && taken(s, bg, sh.id ~ mask) { free = false; break }
		}
		if free { return mask }
		mask += 0x9e37_79b9_7f4a_7c15
	}
}

// A run of BACKDROP_IDS view IDs, and the art text's after it, clear of the slide's own and its text's.
@(private = "file")
png_pick_backdrop_base :: proc(s: ^deck.Slide, bg_id, text_mask: dagda.Object_Id) -> dagda.Object_Id {
	inside :: proc(id, base: dagda.Object_Id) -> bool { return id >= base && id - base < BACKDROP_IDS + BACKDROP_ART_CAP }
	base := dagda.Object_Id(0x5bd1_e995_0000_0000)
	for {
		clash := inside(bg_id, base) || inside(deck.title_field(s).info.id, base) || inside(deck.body_field(s).info.id, base)
		for sh in s.shapes {
			if inside(sh.id, base) || inside(sh.id ~ text_mask, base) { clash = true }
		}
		for &box in s.boxes {
			if box.live && inside(box.field.info.id, base) { clash = true }
		}
		if !clash { return base }
		base += 0x9e37_79b9_7f4a_7c15
	}
}

@(private = "file")
png_pick_bg_id :: proc(s: ^deck.Slide) -> dagda.Object_Id {
	candidate := dagda.Object_Id(1)
	for {
		collision := deck.placeholder_by_id(s, candidate) != nil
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

// Build a clean Present canvas for the slide through Present's own
// present_slide_elements, with no Present corner controls, blank/end screens,
// or editor chrome.
@(private = "file")
png_render_canvas :: proc(user_data: rawptr) -> dagda.Canvas {
	ctx := (^PNG_Render_Context)(user_data)
	shape_paths_reset(&ctx.paths)
	n, _ := present_slide_elements(&ctx.target)
	sync_wrap_targets(ctx.styled_texts[:], ctx.wraps[:])
	return {size = present_canvas_size(ctx.target.doc), elements = ctx.elements[:n]}
}

// Render slide_id offscreen at size (aspect-preserving) through
// sdlhost.render_png and return PNG bytes owned by allocator. Never touches
// any open window, its focus, caret, selection, or IME state.
export_slide_png_bytes :: proc(
	doc: ^deck.Deck,
	slide_id: deck.Slide_Id,
	size: PNG_Size,
	allocator := context.allocator,
	// The date an auto-updating header or footer date shows; zero means today.
	today := deck.Calendar_Date{},
) -> (png: []u8, err: exporter.Error) {
	if doc == nil || deck.slide_count(doc) == 0 {
		return nil, .Empty_Deck
	}
	s := deck.slide_by_id(doc, slide_id)
	if s == nil {
		return nil, .Empty_Deck
	}
	aw, ah := png_aspect(doc)
	resolved, size_ok := png_fit_size(size, aw, ah)
	if !size_ok {
		return nil, .Write_Failed
	}

	// Verify every picture referenced by this slide before rendering or writing.
	for sh in s.shapes {
		if sh.kind != .Picture {
			continue
		}
		pic := deck.picture_by_hash(doc, sh.image)
		if pic == nil || !deck.verify_picture(pic) {
			return nil, .Invalid_Picture
		}
	}
	if bg := deck.resolve_background(doc, s); bg.kind == .Picture {
		pic := deck.picture_by_hash(doc, bg.image)
		if pic == nil || !deck.verify_picture(pic) {
			return nil, .Invalid_Picture
		}
	}
	art := deck.resolve_art(doc, s)
	for objects in ([2][]deck.Art_Object{art.master_art, art.layout_art}) {
		for obj in objects {
			if obj.kind != .Shape || obj.shape.kind != .Picture { continue }
			pic := deck.picture_by_hash(doc, obj.shape.image)
			if pic == nil || !deck.verify_picture(pic) {
				return nil, .Invalid_Picture
			}
		}
	}

	ctx, ctx_err := new(PNG_Render_Context)
	if ctx_err != nil {
		return nil, .Alloc_Failed
	}
	defer {
		png_render_context_destroy(ctx)
		free(ctx)
	}
	bg_id := png_pick_bg_id(s)
	ctx.target = {
		text_mask       = png_pick_text_mask(s, bg_id),
		doc             = doc,
		slide           = slide_id,
		sheet_id        = bg_id,
		title_id        = deck.title_field(s).info.id,
		body_id         = deck.body_field(s).info.id,
		box_mask        = 0,
		align_storage   = ctx.aligns[:],
		picture_scale   = f32(resolved.width) / present_canvas_size(doc).width,
		render_scale    = f32(resolved.width) / present_canvas_size(doc).width,
		box_style_start = 2,
		elements        = ctx.elements[:],
		graphics        = ctx.graphics[:],
		images          = ctx.images[:],
		label_styles    = ctx.label_styles[:],
		styled_texts    = ctx.styled_texts[:],
		text_families   = ctx.text_families[:],
		span_storage    = ctx.spans[:],
		bullets         = &ctx.bullets,
		picture_views   = &ctx.picture_views,
		paths           = &ctx.paths,
		backdrop_graphics = ctx.graphics[deck.MAX_SLIDE_SHAPES + 1:],
		backdrop_images   = ctx.images[deck.MAX_SLIDE_SHAPES + 1:],
		footer_texts      = &ctx.footer_texts,
		today             = today,
	}
	shape_paths_bind(&ctx.paths, &ctx.shape_paths)
	ctx.target.backdrop_base = png_pick_backdrop_base(s, bg_id, ctx.target.text_mask)
	ctx.target.backdrop_text_base = ctx.target.backdrop_base + BACKDROP_IDS

	tables := sdlhost.Render_Png_Tables{
		graphics      = ctx.graphics[:],
		paths         = ctx.paths.entries,
		rotations     = ctx.paths.rotations,
		images        = ctx.images[:],
		label_styles  = ctx.label_styles[:],
		styled_texts  = ctx.styled_texts[:],
		text_families = ctx.text_families[:],
		wrap_text_targets = ctx.wraps[:],
	}
	data, ok := sdlhost.render_png(
		png_render_canvas,
		ctx,
		{width = f32(resolved.width), height = f32(resolved.height)},
		tables,
		allocator = allocator,
	)
	if !ok {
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
	hint := "Image size:"
	switch deck.slide_size_preset(w.doc) {
	case .Wide: hint = "Image size (16:9):"
	case .Standard: hint = "Image size (4:3):"
	case .Custom:
	}
	dialog_element(out, &n, hint_id, ROLE_EXPORT_PNG_HINT, .Label, hint, {x, y + 36, width, 24})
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
	if deck.slide_size_preset(w.doc) != .Wide {
		// The same widths at the deck's shape (#23).
		aw, ah := png_aspect(w.doc)
		for p in PNG_Size_Preset { labels[p] = png_preset_label(p, png_label_bufs[p][:], aw, ah) }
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
