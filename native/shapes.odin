package main

import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

Shape_View :: struct {
	graphics: []sdlhost.Graphic,
	picture_views: ^Picture_Views,
	images: []sdlhost.Image_Source,
	zones: []sdlhost.Edge_Zone,
	commands: [Command]dagda.Object_Id,
	picture_slide: deck.Slide_Id,
	picture_target: dagda.Object_Id,
	picture_too_large: bool,
	picture_error_revision: dagda.Revision,
	picture_actor: deck.Actor,
}

// size is the slide's; the shape lands in the middle across it.
default_shape :: proc(kind: deck.Shape_Kind, theme: deck.Theme = .Office_Light, size := [2]i32{deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU}) -> deck.Shape {
	colors := deck.palette(theme)
	return {kind = kind, rect = {(size.x - 3_048_000) / 2, 2_286_000, 3_048_000, 1_714_500},
	        fill = deck.color_from_rgba(colors.accent), outline = deck.color_from_rgba(kind == .Line ? colors.line : colors.outline), outline_width = 28_575,
	        corner_radius = kind == .Rectangle ? 114_300 : 0, line_ends = kind == .Line ? 12 : 0}
}

shape_insert :: proc(w: ^Window, slide: deck.Slide_Id, shape: deck.Shape, actor: deck.Actor, bytes: []u8 = nil) -> bool {
	id, err := deck.insert_shape(w.doc, slide, shape, actor, bytes, shape.kind == .Picture)
	if err != .None {
		return false
	}
	if slide == w.selected && (actor == PERSON || w.box.multi.count <= 1) {
		w.thumbs.navigating = false
		select_frame(w, id)
	}
	return true
}

shape_picture_chosen :: proc(w: ^Window, path: string) {
	if w.master_view.active { master_view_picture_chosen(w, path); return }
	_, _ = insert_picture_file(w, w.shapes.picture_slide, path, true, 0, 0, w.shapes.picture_actor)
}

shape_picture_extension :: proc(w: ^Window, target_id: dagda.Object_Id) -> string {
	_, sh, _ := deck.find_shape(w.doc, target_id)
	if sh == nil || sh.kind != .Picture { return "" }
	pic := deck.picture_by_hash(w.doc, sh.image)
	if pic == nil || len(pic.bytes) == 0 { return "" }
	return deck.picture_extension(pic.bytes)
}

shape_change_picture_chosen :: proc(w: ^Window, path: string) {
	_, _ = replace_picture_file(w, w.shapes.picture_target, path, w.shapes.picture_actor)
}

shape_save_picture_chosen :: proc(w: ^Window, path: string) {
	_ = save_picture_file(w, w.shapes.picture_target, path)
}

shape_command :: proc(w: ^Window, command: Command, actor: deck.Actor) -> bool {
	#partial switch command {
	case .Rectangle: return shape_insert(w, w.selected, default_shape(.Rectangle, w.doc.theme, deck.slide_size_of(w.doc)), actor)
	case .Ellipse: return shape_insert(w, w.selected, default_shape(.Ellipse, w.doc.theme, deck.slide_size_of(w.doc)), actor)
	case .Line: return shape_insert(w, w.selected, default_shape(.Line, w.doc.theme, deck.slide_size_of(w.doc)), actor)
	case .Picture:
		w.shapes.picture_slide, w.shapes.picture_actor = w.selected, actor
		return window_choose_file(w, .Picture)
	}
	if command == .Text_Box { painter_cancel(w); w.placement.active = true; w.placement.down = false; return true }
	if command == .Shape_Delete && actor == PERSON && len(selected_objects(w)) > 1 {
		// Locked members stay on the slide and stay selected.
		buf: [deck.MAX_LAYERS]dagda.Object_Id
		unlocked := unlocked_objects(w, selected_objects(w), buf[:])
		if len(unlocked) == 0 { return false }
		changed := deck.group_delete(w.doc, w.selected, unlocked, actor).changed
		if changed {
			kept: [deck.MAX_LAYERS]dagda.Object_Id
			k := 0
			for id in selected_objects(w) { if object_locked(w, id) { kept[k] = id; k += 1 } }
			select_frame(w, 0)
			for id in kept[:k] { toggle_object_selection(w, id) }
		}
		return changed
	}
	id := active_box(w)
	if command == .Smaller_Text || command == .Larger_Text {
		return step_font_size(w, command == .Larger_Text, actor)
	}
	return run_layer_command(w, id, command, actor)
}

shape_elements :: proc(w: ^Window, slide: deck.Slide_Id, sheet: dagda.Rect, out: []dagda.Canvas_Element, editor: bool, thumbnail := false) -> int {
	s := deck.slide_by_id(w.doc, slide)
	if s == nil {
		return 0
	}
	roles := deck.SHAPE_ROLES
	kinds := [deck.Shape_Kind]dagda.Element_Kind{.Rectangle = .Rectangle, .Ellipse = .Ellipse, .Line = .Line, .Picture = .Image}
	scale := sheet_emu_scale(w.doc, sheet)
	for sh, i in s.shapes {
		rect := sh.rect
		if editor || thumbnail {
			rect = preview_rect(w, sh.id, rect)
		}
		id, role := sh.id, roles[sh.kind]
		bounds := deck.slide_bounds(rect, sheet, deck.slide_size_of(w.doc))
		at := i
		if thumbnail {
			id = id ~ w.thumbs.mask
			names := [deck.Shape_Kind]string{.Rectangle="thumbnail.rectangle", .Ellipse="thumbnail.ellipse", .Picture="thumbnail.picture", .Line="thumbnail.line"}
			role = names[sh.kind]
			bounds = thumbnail_clip(bounds, sheet)
			at = THUMB_GRAPHIC_START + w.thumbs.graphics_used
			w.thumbs.graphics_used += 1
		}
		out[i] = {info={id=id, role=role}, kind=kinds[sh.kind], bounds=bounds}
		if !thumbnail {
			// A picture's alt text is its element's text (#28): what
			// drivers read and what names it for assistive technology.
			out[i].text = deck.picture_alt_text(sh)
		}
		if editor && !thumbnail && !sh.hidden && (sh.name.length > 0 || deck.picture_alt_text(sh) != "") {
			// A name given in the Selection Pane is its accessible name; a
			// picture's alt text comes first (#28).
			_ = chrome_add_optional_a11y(w, {id = id, role = .Auto, name = picture_a11y_name(w, s, sh)})
		}
		g := sdlhost.Graphic{id=id, fill = deck.resolve_color(w.doc, s, sh.fill), stroke = deck.resolve_color(w.doc, s, sh.outline), stroke_width = f32(sh.outline_width)*scale,
			corner_radius = f32(sh.corner_radius)*scale, start = {f32(sh.line_ends&1), f32((sh.line_ends>>1)&1)},
			end = {f32((sh.line_ends>>2)&1), f32((sh.line_ends>>3)&1)}}
		if preview:=w.appearance.preview; preview.id==sh.id {
			if preview.property==.Fill { g.fill=preview.color }
			if preview.property==.Outline { g.stroke=preview.color }
		}
		if sh.kind == .Line {
			out[i].bounds = line_bounds(bounds, g.stroke_width)
		} else if sh.kind == .Picture {
			pic := deck.picture_by_hash(w.doc, sh.image)
			full, visible := picture_shown_rects(w, sh, rect, editor && !thumbnail)
			bounds = deck.slide_bounds(visible, sheet, deck.slide_size_of(w.doc))
			out[i].bounds = bounds
			source: sdlhost.Image_Source
			was_pending := pic.validation == .Pending
			if pic.validation != .Invalid {
				if thumbnail && (slide != w.selected || w.sorter.active) {
					source = thumbnail_view(w.shapes.picture_views, pic, full, visible, bounds)
				} else {
					source = picture_view(w.shapes.picture_views, pic, full, visible, bounds)
				}
			}
			if was_pending && pic.validation == .Invalid { file_set_message(w, CORRUPT_PICTURE_MESSAGE) }
			if len(source.bytes) == 0 {
				out[i].kind = .Rectangle
				g.fill = deck.palette(w.doc.theme).outline
			}
			w.shapes.images[at] = source
			g.image_id = source.id
		}
		w.shapes.graphics[at] = g
		if editor && w.painter.mode == .Off {
			w.shapes.zones[i+2] = {id = sh.id, band = editor_edge_band(w), handle_size = editor_handle_size(w)}
		}
	}
	// Text labels follow the graphics; finish_layers puts each above its shape.
	n := len(s.shapes)
	w.shape_text.emitted = 0
	if editor || thumbnail {
		for &sh in s.shapes {
			if !shape_text_shown(w, &sh, editor) { continue }
			id := shape_text_view_id(w, sh.id)
			if thumbnail { id ~= w.thumbs.mask }
			out[n] = shape_text_element(w, s, &sh, preview_rect(w, sh.id, sh.rect), sheet, id, editor, thumbnail)
			n += 1
			w.shape_text.emitted += 1
		}
	}
	return n
}
