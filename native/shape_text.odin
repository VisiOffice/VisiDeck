package main

// Text inside rectangles and ellipses (#63).
//
// A shape's text is drawn as a Label above the shape's graphic, inside the
// shape less its inset (for an ellipse, the largest rectangle it contains).
// The label has a view ID of its own, the shape's ID XOR a mask chosen clear
// of every document and view ID, because the graphic keeps the shape's ID for
// selection, handles and menus.
//
// The label is an editable text target only while the person edits that
// shape's text (F2, Enter, double-click or Edit Text). Otherwise a press on it
// is a press on the shape, so a click selects and drags the shape. A shape
// without text emits no label and costs nothing per frame or keystroke.

import "core:math"
import "core:strings"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import sdl "vendor:sdl3"
import deck "../deck"

// Shape text labels: up to one per object on the editor slide and on each
// visible thumbnail.
SHAPE_TEXT_LABELS :: (OUTLINE_PAGE_SIZE + 1) * deck.MAX_SLIDE_SHAPES

Shape_Text_State :: struct {
	mask:    dagda.Object_Id,
	// The shape whose text is open for editing, and whether its label has
	// yet to receive the focus asked for it.
	editing: dagda.Object_Id,
	pending: bool,
	// Whether the frame builder has asked the host for the label's focus.
	// Pointer callbacks cannot ask for it, so a double-click relies on this.
	asked:   bool,
	// Labels shape_elements emitted for the view finish_layers is ordering.
	emitted: int,
	aligns:  ^[LAYER_STYLES][dynamic]dagda.Text_Paragraph_Align,
}

shape_text_view_id :: proc(w: ^Window, shape: dagda.Object_Id) -> dagda.Object_Id {
	return shape ~ w.shape_text.mask
}

// shape_text_view_owner maps an editor label ID back to its shape.
shape_text_view_owner :: proc(w: ^Window, view_id: dagda.Object_Id) -> (^deck.Slide, ^deck.Shape) {
	if w.shape_text.mask == 0 || view_id == 0 { return nil, nil }
	s, sh, _ := deck.find_shape(w.doc, view_id ~ w.shape_text.mask)
	if sh == nil || !deck.shape_takes_text(sh.kind) { return nil, nil }
	return s, sh
}

// A press on a label that is not being edited belongs to its shape.
shape_text_hit :: proc(w: ^Window, target: dagda.Object_Id) -> dagda.Object_Id {
	_, sh := shape_text_view_owner(w, target)
	if sh == nil || sh.id == w.shape_text.editing { return 0 }
	return sh.id
}

shape_text_shown :: proc(w: ^Window, sh: ^deck.Shape, editor: bool) -> bool {
	if !deck.shape_takes_text(sh.kind) { return false }
	return (sh.has_text && len(sh.text.text) > 0) || (editor && sh.id == w.shape_text.editing)
}

// Choose a mask clear of every live, reserved and view ID, and of their
// thumbnail XOR images. Only shapes that draw a label are checked.
shape_text_namespace :: proc(w: ^Window, used: map[dagda.Object_Id]bool) {
	mask := w.shape_text.mask
	for {
		if mask != 0 && mask != w.thumbs.mask {
			free := true
			cross := mask ~ w.thumbs.mask
			check: for &s in w.doc.slides {
				for &sh in s.shapes {
					if !deck.shape_takes_text(sh.kind) || !(sh.has_text || sh.id == w.shape_text.editing) { continue }
					if used[sh.id ~ mask] || used[sh.id ~ cross] {
						free = false
						break check
					}
				}
			}
			if free { break }
		}
		mask += 0x2545_f491_4f6c_dd1d
	}
	w.shape_text.mask = mask
}

// Estimated height of wrapped text, for placing text that Dagda's labels
// cannot align themselves: bottom-aligned text, and text being edited (an
// editable field always starts at its top). ok is false outside a frame
// builder, where nothing can be measured.
shape_text_block_height :: proc(w: ^Window, text: string, px, width: f32) -> (height: f32, ok: bool) {
	if w == nil || width <= 0 || px <= 0 || chrome_measure_text(w, "M", px) <= 0 { return 0, false }
	lines := 0
	start := 0
	for i := 0; i <= len(text); i += 1 {
		if i < len(text) && text[i] != '\n' { continue }
		// Greedy word wrap of one paragraph, as the label wraps it.
		lines += 1
		line_w: f32 = 0
		words := text[start:i]
		for len(words) > 0 {
			word, sep, after := strings.partition(words, " ")
			if line_w > 0 && line_w + chrome_measure_text(w, word, px) > width {
				lines += 1
				line_w = 0
			}
			line_w += chrome_measure_text(w, sep != "" ? words[:len(word) + 1] : word, px)
			words = after
		}
		start = i + 1
	}
	return f32(max(lines, 1) - 1) * math.ceil(px * 1.35) + px, true
}

// Label bounds for shape text in a sheet. Middle-aligned read-only text is
// centred by the label; editing and bottom alignment place the block here.
shape_text_bounds :: proc(w: ^Window, area: dagda.Rect, valign: deck.Text_V_Align, text: string, px: f32, editing: bool) -> (dagda.Rect, dagda.Label_V_Align) {
	if valign == .Top || (valign == .Middle && !editing) {
		return area, valign == .Top ? .Top : .Middle
	}
	h, ok := shape_text_block_height(w, text, px, area.width)
	if !ok { return area, valign == .Top ? .Top : .Middle }
	// A Top label starts below its own top padding.
	pad := min(f32(8), max((area.height - math.ceil(px * 1.35)) * 0.5, 0))
	block := h + pad
	top := area.y
	if valign == .Middle { top = area.y + max(0, (area.height - block) * 0.5) }
	if valign == .Bottom { top = area.y + max(0, area.height - block - pad * 0.5) }
	return {area.x, top, area.width, area.y + area.height - top}, .Top
}

// place_text moves a read-only label to where its object's text sits, when
// the object, its layout or its master places it; otherwise the label keeps
// the view's default alignment.
place_text :: proc(w: ^Window, doc: ^deck.Deck, s: ^deck.Slide, id: dagda.Object_Id, bounds: dagda.Rect, text: string, px: f32, default_valign: dagda.Label_V_Align) -> (dagda.Rect, dagda.Label_V_Align) {
	valign, ok := deck.explicit_text_valign(doc, s, id)
	if !ok { return bounds, default_valign }
	return shape_text_bounds(w, bounds, valign, text, px, false)
}

shape_text_valign :: proc(doc: ^deck.Deck, s: ^deck.Slide, sh: ^deck.Shape) -> deck.Text_V_Align {
	return deck.shape_text_body(doc, s, sh).valign
}

// Every paragraph gets an explicit alignment so the editable field, whose
// default is left, shows the same centred text as the label.
shape_text_aligns :: proc(f: deck.Formatting, text: string, out: ^[dynamic]dagda.Text_Paragraph_Align) -> []dagda.Text_Paragraph_Align {
	clear(out)
	paragraphs := strings.count(text, "\n") + 1
	for p in 0 ..< paragraphs {
		append(out, dagda.Text_Paragraph_Align{p, deck.shape_paragraph_align(f, p)})
	}
	return out[:]
}

// shape_text_element appends the label for one shape's text in the editor or
// a thumbnail. at is the label style slot.
shape_text_element :: proc(w: ^Window, s: ^deck.Slide, sh: ^deck.Shape, rect: deck.Box_Rect, sheet: dagda.Rect, id: dagda.Object_Id, editor, thumbnail: bool) -> dagda.Canvas_Element {
	at := THUMB_STYLES_START + 2 * OUTLINE_PAGE_SIZE + w.box_styles_used
	w.box_styles_used += 1
	editing := editor && sh.id == w.shape_text.editing
	scale := sheet_point_scale(w.doc, sheet)
	px := max(4, f32(deck.shape_text_points(sh)) * scale)
	area := deck.slide_bounds(deck.shape_text_rect(w.doc, s, sh, rect), sheet, deck.slide_size_of(w.doc))
	text := string(sh.text.text)
	bounds, valign := shape_text_bounds(w, area, shape_text_valign(w.doc, s, sh), text, px, editing)
	if deck.transformed(sh.transform) {
		// Text being edited stays upright: Dagda places the caret and
		// selection in upright bounds.
		if !editing { bounds = turn_text(&w.shape_paths, id, sh.transform, deck.slide_bounds(rect, sheet, deck.slide_size_of(w.doc)), bounds) }
	} else if thumbnail {
		bounds = thumbnail_clip(bounds, sheet)
	}
	color := deck.shape_text_color(w.doc, s, sh)
	w.label_styles[at] = {id = id, style = {box = .None, color = color, font_size = px, valign = valign, align = .Center, inset = 0}}
	set_styled(w, at, id, sh.text.format, scale, editing ? px : 0, len(text))
	if w.shape_text.aligns != nil {
		w.format.styled[at].paragraph_aligns = shape_text_aligns(sh.text.format, text, &w.shape_text.aligns[at])
	}
	if editing {
		boxes := deck.live_box_count(s)
		w.field_colors[3 + boxes] = {id = id, text = sdl.Color{color.r, color.g, color.b, 255}, background = sdl.Color{}, border = sdl.Color{0, 0, 0, 0}}
		chrome_add_a11y(w, {id = id, role = .Text_Field, name = "Shape text"})
		if w.shape_text.pending && !w.shape_text.asked {
			w.shape_text.asked = true
			_ = sdlhost.request_text_focus(id)
		}
	}
	role := thumbnail ? "thumbnail.shape_text" : deck.ROLE_SHAPE_TEXT
	return {info = {id = id, role = role}, kind = .Label, text = text, bounds = bounds}
}

// Open a shape's text for editing: its label becomes an editable target and
// takes the text focus on the next frame.
shape_text_begin :: proc(w: ^Window, id: dagda.Object_Id) -> dagda.Object_Id {
	_, sh, _ := deck.find_shape(w.doc, id)
	if sh == nil || !deck.shape_takes_text(sh.kind) { return 0 }
	if w.shape_text.editing != id {
		w.shape_text.editing = id
		// The label's view ID must be checked against the document's.
		w.ids_revision = 0
		window_sync(w)
	}
	w.shape_text.pending, w.shape_text.asked = true, false
	return shape_text_view_id(w, id)
}

// Keep editing while the label has the text focus, or is about to get it.
shape_text_selection :: proc(w: ^Window, selection: sdlhost.Text_Selection) {
	if w.shape_text.editing == 0 { return }
	view := shape_text_view_id(w, w.shape_text.editing)
	if selection.active && selection.id == view {
		w.shape_text.pending = false
		return
	}
	if !w.shape_text.pending {
		w.shape_text.editing = 0
	}
}

// Drop editing state for a shape that is gone, on another slide, or when
// the editor is not showing.
shape_text_sync :: proc(w: ^Window) {
	if w.shape_text.editing == 0 { return }
	s, sh, _ := deck.find_shape(w.doc, w.shape_text.editing)
	if sh == nil || s.id != w.selected || w.presenting || w.sorter.active {
		w.shape_text.editing, w.shape_text.pending = 0, false
	}
}

// The rectangle or ellipse whose text the Format menu's vertical alignment
// applies to: the one being edited, else the selected one.
shape_text_target :: proc(w: ^Window) -> ^deck.Shape {
	id := w.shape_text.editing
	if id == 0 && w.box.multi.count <= 1 { id = w.box.selected }
	if id == 0 { return nil }
	s, sh, _ := deck.find_shape(w.doc, id)
	if sh == nil || s.id != w.selected || !deck.shape_takes_text(sh.kind) { return nil }
	return sh
}

shape_text_valign_command :: proc(w: ^Window, command: Command, actor: deck.Actor) -> bool {
	ids := text_valign_targets(w)
	if len(ids) == 0 { return false }
	valign: deck.Text_V_Align = command == .Text_Top ? .Top : command == .Text_Bottom ? .Bottom : .Middle
	return deck.set_text_valign(w.doc, w.selected, ids, valign, actor).changed
}

// shape_text_valign_state is On when the text of every target sits where
// the command puts it, Mixed when only some does.
shape_text_valign_state :: proc(w: ^Window, command: Command) -> dagda.Toggle_State {
	ids := text_valign_targets(w)
	if len(ids) == 0 { return .Off }
	s := deck.slide_by_id(w.doc, w.selected)
	want: deck.Text_V_Align = command == .Text_Top ? .Top : command == .Text_Bottom ? .Bottom : .Middle
	matches := 0
	for id in ids {
		if v, ok := deck.text_valign(w.doc, s, id); ok && v == want { matches += 1 }
	}
	return matches == 0 ? .Off : matches == len(ids) ? .On : .Mixed
}

// text_valign_targets are the objects Format > Vertical Alignment places
// the text of: the shape or field being edited, else every selected
// placeholder, text box, rectangle and ellipse. Speaker notes have none.
text_valign_targets :: proc(w: ^Window) -> []dagda.Object_Id {
	@(static) out: [deck.MAX_LAYERS]dagda.Object_Id
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil || w.presenting { return nil }
	n := 0
	add :: proc(s: ^deck.Slide, out: []dagda.Object_Id, n: ^int, id: dagda.Object_Id) {
		if stored, _ := deck.stored_text_valign(s, id); stored != nil && n^ < len(out) {
			out[n^] = id
			n^ += 1
		}
	}
	if sh := shape_text_target(w); sh != nil && w.box.multi.count <= 1 {
		add(s, out[:], &n, sh.id)
		return out[:n]
	}
	if f, _, _ := format_selection(w); f != nil && (w.box.selected == 0 || w.box.selected == f.info.id) {
		add(s, out[:], &n, f.info.id)
		return out[:n]
	}
	for id in selected_objects(w) { add(s, out[:], &n, id) }
	return out[:n]
}
