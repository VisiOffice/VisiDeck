package main

import "core:os"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

Shape_View :: struct {
	graphics: []sdlhost.Graphic,
	picture_views: ^Picture_Views,
	images: []sdlhost.Image_Source,
	zones: [deck.MAX_SLIDE_SHAPES+2]sdlhost.Edge_Zone,
	commands: [Command]dagda.Object_Id,
	picture_slide: deck.Slide_Id,
	picture_too_large: bool,
	picture_error_revision: dagda.Revision,
	picture_actor: deck.Actor,
}

default_shape :: proc(kind: deck.Shape_Kind, theme: deck.Theme = .Office_Light) -> deck.Shape {
	colors := deck.palette(theme)
	return {kind = kind, rect = {4_572_000, 2_286_000, 3_048_000, 1_714_500},
	        fill = colors.accent, outline = kind == .Line ? colors.line : colors.outline, outline_width = 28_575,
	        corner_radius = kind == .Rectangle ? 114_300 : 0, line_ends = 12}
}

shape_insert :: proc(w: ^Window, slide: deck.Slide_Id, shape: deck.Shape, actor: deck.Actor, bytes: []u8 = nil) -> bool {
	id, err := deck.insert_shape(w.doc, slide, shape, actor, bytes, shape.kind == .Picture)
	if err != .None {
		return false
	}
	if slide == w.selected {
		w.thumbs.navigating = false
		w.box.selected = id
	}
	return true
}

shape_picture_chosen :: proc(w: ^Window, path: string) {
	f, err := os.open(path)
	if err != nil {
		file_set_message(w, "Could not read the picture.")
		return
	}
	defer os.close(f)
	size, size_err := os.file_size(f)
	if size_err != nil || size < 0 {
		file_set_message(w, "Could not read the picture.")
		return
	}
	if size > deck.MAX_PICTURE_BYTES {
		w.shapes.picture_too_large = true
		w.shapes.picture_error_revision = w.doc.revision
		return
	}
	bytes := make([]u8, int(size))
	defer delete(bytes)
	if n, read_err := os.read_at(f, bytes, 0); n != len(bytes) || read_err != nil {
		file_set_message(w, "Could not read the picture.")
		return
	}
	if !deck.picture_format_ok(bytes) {
		file_set_message(w, "Choose a PNG or JPEG picture.")
		return
	}
	sh := default_shape(.Picture, w.doc.theme)
	if !shape_insert(w, w.shapes.picture_slide, sh, w.shapes.picture_actor, bytes) {
		file_set_message(w, "Could not insert the picture on its slide.")
	} else {
		file_set_message(w, "")
	}
}

shape_command :: proc(w: ^Window, command: Command, actor: deck.Actor) -> bool {
	#partial switch command {
	case .Rectangle: return shape_insert(w, w.selected, default_shape(.Rectangle, w.doc.theme), actor)
	case .Ellipse: return shape_insert(w, w.selected, default_shape(.Ellipse, w.doc.theme), actor)
	case .Line: return shape_insert(w, w.selected, default_shape(.Line, w.doc.theme), actor)
	case .Picture:
		w.shapes.picture_slide, w.shapes.picture_actor = w.selected, actor
		return window_choose_file(w, .Picture)
	}
	if command == .Text_Box { w.placement.active = true; w.placement.down = false; return true }
	id := active_box(w)
	if command == .Smaller_Text || command == .Larger_Text {
		b := deck.text_box(deck.slide_by_id(w.doc, w.selected), id)
		if b == nil { return false }
		points := clamp(int(b.default_points)+(command == .Smaller_Text ? -2 : 2), 1, 400)
		return deck.set_box_size(w.doc, {id, b.field.revision}, points, actor).changed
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
	scale := sheet.width / deck.SLIDE_WIDTH_EMU
	for sh, i in s.shapes {
		rect := sh.rect
		if (editor || thumbnail) && sh.id == w.box.drag.target.id {
			rect = w.box.drag.preview
		}
		id, role := sh.id, roles[sh.kind]
		bounds := deck.slide_bounds(rect, sheet)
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
		g := sdlhost.Graphic{id=id, fill = sh.fill, stroke = sh.outline, stroke_width = f32(sh.outline_width)*scale,
			corner_radius = f32(sh.corner_radius)*scale, start = {f32(sh.line_ends&1), f32((sh.line_ends>>1)&1)},
			end = {f32((sh.line_ends>>2)&1), f32((sh.line_ends>>3)&1)}}
		if preview:=w.appearance.preview; preview.id==sh.id {
			if preview.property==.Fill { g.fill=preview.color }
			if preview.property==.Outline { g.stroke=preview.color }
		}
		if sh.kind == .Picture {
			pic := deck.picture_by_hash(w.doc, sh.image)
			visible := deck.visible_picture_rect(rect)
			bounds = deck.slide_bounds(visible, sheet)
			out[i].bounds = bounds
			source := picture_view(w.shapes.picture_views, pic, rect, visible, bounds)
			w.shapes.images[at] = source
			g.image_id = source.id
		}
		w.shapes.graphics[at] = g
		if editor {
			w.shapes.zones[i+2] = {id = sh.id, band = 3, handle_size = BOX_HANDLE_SIZE}
		}
	}
	return len(s.shapes)
}
