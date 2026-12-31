package main

import "core:fmt"
import "core:math"
import "core:strings"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

THUMB_STYLES_START :: 3 // Present labels and the speaker-notes hint precede the previews.
THUMB_PARTS :: 8 // outer card border, number, sheet, two text labels, the hidden veil and strike, and the hit surface
THUMB_GRAPHICS :: OUTLINE_PAGE_SIZE * (deck.MAX_SLIDE_SHAPES + 1)
THUMB_GRAPHIC_START :: deck.MAX_SLIDE_SHAPES + 1
CHROME_GRAPHICS_START :: BACKDROP_GRAPHIC_START + BACKDROP_GRAPHICS
BACKDROP_LABELS_START :: LAYER_STYLES
CHROME_LABELS_START :: BACKDROP_LABELS_START + BACKDROP_LABELS

// The host borrows stable slices. One allocation covers the largest visible
// page; neither changing page nor dragging resizes these buffers.
Canvas_Storage :: struct {
	objects:       Object_Menus,
	controls:      [KEYBOARD_CONTROLS_CAP]sdlhost.Action_Control,
	palette:        Palette_Storage,
	selection_pane: Selection_Pane_Storage,
	symbol:         Symbol_Storage,
	find:           Find_Storage,
	layers:         Layers_Storage,
	dialog_members: [SYMBOL_DIALOG_ELEMENTS]dagda.Object_Id,
	picture_views:  Picture_Views,
	box_spans:     [LAYER_STYLES][dynamic]dagda.Text_Style_Span,
	shape_aligns:  [LAYER_STYLES][dynamic]dagda.Text_Paragraph_Align,
	paste_runs:    [dynamic]deck.Run,
	paste_buf:     strings.Builder,
	labels:        [CHROME_LABELS_START + CHROME_LABELS_CAP + CHROME_FACES_CAP]dagda.Label_Style_Entry,
	button_styles: [CHROME_BUTTONS_CAP]dagda.Button_Style_Entry,
	a11y_nodes:    [CHROME_A11Y_CAP]sdlhost.Accessibility_Node,
	styled:        [LAYER_STYLES]dagda.Styled_Text_Entry,
	wraps:         [LAYER_STYLES]dagda.Object_Id,
	// The slide's text (format.families), then the chrome's labels.
	// The slide's, then chrome labels' and art text's (chrome_add_slide_family).
	families:      [LAYER_STYLES + CHROME_LABELS_CAP + BACKDROP_LABELS + BACKDROP_ART_CAP]sdlhost.Text_Family_Entry,
	elements:        [ELEMENT_COUNT]dagda.Canvas_Element,
	combined:        [ELEMENT_COUNT + SYMBOL_DIALOG_ELEMENTS + IMPORT_NOTICE_VIEW_ID_COUNT]dagda.Canvas_Element,
	zoom_chrome_ids: [ELEMENT_COUNT + SYMBOL_DIALOG_ELEMENTS + CHROME_FACE_PARTS * CHROME_FACES_CAP]dagda.Object_Id,
	// The frame with its chrome text centred (chrome_text.odin).
	faced:           [ELEMENT_COUNT + SYMBOL_DIALOG_ELEMENTS + IMPORT_NOTICE_VIEW_ID_COUNT + CHROME_FACE_PARTS * CHROME_FACES_CAP]dagda.Canvas_Element,
	graphics:        [CHROME_GRAPHICS_START + CHROME_GRAPHICS_CAP]sdlhost.Graphic,
	images:        [BACKDROP_GRAPHIC_START + BACKDROP_GRAPHICS + RIBBON_IMAGES]sdlhost.Image_Source,
	// Decoded ribbon icons, kept across frames.
	ribbon_icons:  Ribbon_Icon_Store,
	// Shapes, text, text border strips, then selected groups (#85).
	zones:         [6 * deck.MAX_LAYERS]sdlhost.Edge_Zone,
	// Preset shape outlines (#53, shape_paths.odin).
	shape_paths:   Shape_Path_Storage(WINDOW_SHAPE_PATHS),
}

// Outlines the window draws in a frame: the editor's and its thumbnails'
// preset shapes, and master and layout art. Past this they draw as
// rectangles.
WINDOW_SHAPE_PATHS :: 1024

Thumbnails :: struct {
	mask:          dagda.Object_Id,
	numbers:       [OUTLINE_PAGE_SIZE][4]u8,
	graphics_used: int,
	navigating:    bool,
}

// XOR preserves object identity through reordering, restacking and pagination.
// Choose a namespace disjoint from every live, undoable, future and view ID.
// Usually the first mask works, including for decks with arbitrary 64-bit IDs.
thumbnail_namespace :: proc(w: ^Window, occupied: map[dagda.Object_Id]bool) {
	mask := w.thumbs.mask
	for {
		if mask != 0 {
			free := true
			for id in occupied {
				if occupied[id ~ mask] {
					free = false
					break
				}
			}
			if free { break }
		}
		mask += 0x9e37_79b9_7f4a_7c15
	}
	w.thumbs.mask = mask
}

ROLE_THUMBNAIL_HIDDEN :: "thumbnail.hidden"
HIDDEN_SLIDE_TEXT :: "Hidden slide"

// The veil over a hidden slide's picture: the rail's surface at a little under half strength,
// so the slide still reads but plainly sits apart from the shown ones.
thumbnail_veil_color :: proc(surface: dagda.Color) -> dagda.Color {
	return {surface.r, surface.g, surface.b, 120}
}

thumbnail_number_width :: proc(w: ^Window) -> f32 {
	return max(f32(20), math.ceil(chrome_measure_text(w, "99", w.chrome.small_px)) + 8)
}

thumbnail_bounds :: proc(w: ^Window, slot, page_count, total_count: int) -> dagda.Rect {
	rail := w.chrome.rail_rect
	pad := RAIL_PAD
	num_w := thumbnail_number_width(w)
	page_h := total_count > OUTLINE_PAGE_SIZE ? (w.chrome.button_h + 12) : 0
	avail_h := max(f32(36), rail.height - 2 * pad - page_h)
	full_w := max(f32(48), rail.width - 2 * pad - num_w - 8)
	across, down := slide_ratio(w.doc)
	full_h := full_w * down / across
	gap := THUMB_GAP
	card_w, card_h := full_w, full_h
	n := max(1, page_count)
	if f32(n) * card_h + f32(n - 1) * gap > avail_h {
		gap = n > 8 ? 6 : 8
		max_h := max(f32(20), (avail_h - f32(n - 1) * gap) / f32(n))
		card_w = min(full_w, max_h * across / down)
		card_h = card_w * down / across
	}
	x := rail.x + pad + num_w + 8
	y := rail.y + pad + f32(slot) * (card_h + gap)
	return {x, y, card_w, card_h}
}

thumbnail_clip :: proc(rect, sheet: dagda.Rect) -> dagda.Rect {
	x, y := max(rect.x, sheet.x), max(rect.y, sheet.y)
	return {x, y, max(0, min(rect.x + rect.width, sheet.x + sheet.width) - x),
		max(0, min(rect.y + rect.height, sheet.y + sheet.height) - y)}
}

thumbnail_elements :: proc(w: ^Window, s: ^deck.Slide, index, slot: int, sheet: dagda.Rect, out: []dagda.Canvas_Element) -> (n: int) {
	mask := w.thumbs.mask
	colors := deck.palette(w.doc.theme)
	t := w.chrome.tokens
	selected := w.selected == s.id
	hovered := !selected && w.chrome.hovered_thumb == s.id

	// Outer card outline: 2px accent when selected, subtle outline on hover,
	// and a crisp 1px border on idle cards so white slides read in Light mode.
	frame_id := w.chrome.thumb_frame_ids[slot]
	if selected {
		chrome_add_graphic(w, {id = frame_id, fill = dagda.Color{}, stroke = t.accent, stroke_width = 2, corner_radius = 4})
		out[n] = {info = {id = frame_id}, kind = .Rectangle, bounds = {sheet.x - 2, sheet.y - 2, sheet.width + 4, sheet.height + 4}}
	} else if hovered {
		chrome_add_graphic(w, {id = frame_id, fill = dagda.Color{}, stroke = t.border_strong, stroke_width = 1.5, corner_radius = 3})
		out[n] = {info = {id = frame_id}, kind = .Rectangle, bounds = {sheet.x - 1.5, sheet.y - 1.5, sheet.width + 3, sheet.height + 3}}
	} else {
		chrome_add_graphic(w, {id = frame_id, fill = dagda.Color{}, stroke = t.border, stroke_width = 1, corner_radius = 2})
		out[n] = {info = {id = frame_id}, kind = .Rectangle, bounds = {sheet.x - 1, sheet.y - 1, sheet.width + 2, sheet.height + 2}}
	}
	n += 1

	// Slide number to the left of the card in small muted text, never a filled blue tab.
	number := fmt.bprintf(w.thumbs.numbers[slot][:], "%d", index + 1)
	num_w := thumbnail_number_width(w)
	num_h := max(f32(20), math.ceil(w.chrome.small_px) + 6)
	num_id := s.notes.info.id ~ mask
	num_x := max(f32(4), sheet.x - num_w - 8)
	out[n] = {
		info   = {id = num_id, role = "thumbnail.number"},
		kind   = .Button,
		text   = number,
		bounds = {num_x, sheet.y, num_w, num_h},
	}
	chrome_add_button_style(w, num_id, {
		fill          = dagda.Color{},
		hover         = t.hover,
		pressed       = t.control_pressed,
		border        = dagda.Color{},
		text          = selected ? t.accent : t.text_muted,
		corner_radius = 4,
		font_size     = w.chrome.small_px,
		align         = .Right,
		inset         = 4,
	})
	n += 1

	bg := dagda.Object_Id(s.id) ~ mask
	out[n] = {info = {id = bg, role = "thumbnail.background"}, kind = .Rectangle, bounds = sheet}
	w.shapes.graphics[THUMB_GRAPHIC_START + w.thumbs.graphics_used] = {id = bg, fill = backdrop_color(w.doc, s)}
	w.thumbs.graphics_used += 1
	n += 1
	if deck.slide_has_backdrop(w.doc, s) {
		graphics, images, base := backdrop_slot(w, 1 + slot)
		labels, text_base := backdrop_labels(w)
		texts := 0
		// The editor's own slide is decoded already; others decode on the worker.
		drawn, _ := backdrop_elements(w.doc, s, sheet, {
			graphics = graphics, images = images, base = base, views = w.shapes.picture_views,
			thumbnail = s.id != w.selected || w.sorter.active, clip = true, paths = &w.shape_paths,
			picture_role = "thumbnail.background_picture", art_role = "thumbnail.background_art",
			labels = labels, labels_used = &texts, text_base = text_base, text_role = "thumbnail.background_text",
		}, out[n:])
		for k in 0 ..< texts { chrome_add_slide_family(w, text_base + dagda.Object_Id(k)) }
		w.backdrop_text_used += texts
		n += drawn
	}
	n += footer_elements(w.doc, s, sheet, window_footer_target(w, 1 + slot, THUMBNAIL_FOOTER_ROLES, clip = true), out[n:])

	layers_start := n
	looks := [2]deck.Placeholder_Look{deck.slide_title_look(w.doc, s), deck.slide_body_look(w.doc, s)}
	for field, i in ([2]^deck.Field{deck.title_field(s), deck.body_field(s)}) {
		id := field.info.id ~ mask
		set_styled(w, 3 + 2 * slot + i, id, field.format, sheet_point_scale(w.doc, sheet), length = len(field.text), look = &looks[i])
		rect := field.rect
		rect = preview_rect(w, field.info.id, rect)
		bounds := thumbnail_clip(deck.slide_bounds(rect, sheet, deck.slide_size_of(w.doc)), sheet)
		role := i == 0 ? "thumbnail.title" : "thumbnail.body"
		out[n] = {info = {id = id, role = role}, kind = .Label, text = string(field.text), bounds = bounds}
		w.label_styles[THUMB_STYLES_START + 2 * slot + i] = {
			id = id,
			style = {
				box       = .None,
				align     = .Left,
				valign    = i == 0 ? .Middle : .Top,
				color     = looks[i].color,
				font_size = max(5, sheet.width * (i == 0 ? 0.051 : 0.035) * looks[i].scale),
				// The text wraps at its box on the card as on the slide;
				// an editor-sized inset would take most of a card's width.
				inset     = 0,
			},
		}
		style := &w.label_styles[THUMB_STYLES_START + 2 * slot + i].style
		out[n].bounds, style.valign = place_text(w, w.doc, s, field.info.id, bounds, string(field.text), style.font_size.? or_else 0, style.valign.? or_else .Top)
		n += 1
	}
	n += shape_elements(w, s.id, sheet, out[n:], false, thumbnail = true)
	n = layers_start + finish_layers(w, s, sheet, out[layers_start:], n - layers_start, deck.title_field(s).info.id ~ mask, deck.body_field(s).info.id ~ mask, .Thumbnail)
	if s.hidden {
		// A hidden slide stays in place, dimmed, with its number struck
		// through. The veil names the state for a driver or screen reader.
		veil := w.chrome.thumb_hidden_ids[slot]
		chrome_add_graphic(w, {id = veil, fill = thumbnail_veil_color(t.surface)})
		out[n] = {info = {id = veil, role = ROLE_THUMBNAIL_HIDDEN}, kind = .Rectangle, text = HIDDEN_SLIDE_TEXT, bounds = sheet}
		n += 1
		strike := w.chrome.thumb_strike_ids[slot]
		chrome_add_graphic(w, {id = strike, stroke = selected ? t.accent : t.text_muted, stroke_width = 1.5, start = {0, 1}, end = {1, 0}})
		text_w := math.ceil(chrome_measure_text(w, number, w.chrome.small_px))
		out[n] = {info = {id = strike}, kind = .Line, bounds = {num_x + num_w - 4 - text_w - 2, sheet.y + num_h * 0.5 - 4, text_w + 4, 8}}
		n += 1
	}
	// One transparent hit surface keeps right-click, driver edits and selection
	// attached to the document title, wherever the pointer lands in the picture.
	out[n] = {info = deck.title_field(s).info, kind = .Rectangle, text = string(deck.title_field(s).text), bounds = sheet}
	n += 1
	if selected {
		out[n] = {info = {id = w.mark_id, role = ROLE_SELECTED}, kind = .Frame, bounds = sheet}
		n += 1
	}
	return
}

thumbnail_key :: proc(w: ^Window, key: sdlhost.Key) -> bool {
	index := deck.slide_index(w.doc, w.selected)
	count := deck.slide_count(w.doc)
	switch key {
	case .Left, .Up: index -= 1
	case .Right, .Down: index += 1
	case .Home: index = 0
	case .End: index = count - 1
	case .PageUp: index -= OUTLINE_PAGE_SIZE
	case .PageDown: index += OUTLINE_PAGE_SIZE
	case .Escape, .Space, .Delete, .Enter: return false
	}
	order, _ := deck.slide_order(w.doc)
	w.selected = order[clamp(index, 0, count - 1)]
	return true
}
