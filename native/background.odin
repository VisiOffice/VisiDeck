package main

import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// A slide's backdrop is what the master, layout and slide put behind its
// content (format v10 §1.5): the resolved background colour, then a
// background picture, then the master's art and the layout's art. The
// colour is the sheet's own fill; everything else is drawn by
// backdrop_elements into a run of BACKDROP_IDS graphic and image slots
// with view IDs from w.backdrop_base. Each canvas that shows a slide takes
// its own run: slot 0 is the editor's slide (or Present's), slots 1 to
// OUTLINE_PAGE_SIZE the rail's or Slide Sorter's thumbnails, and Presenter
// View's next slide uses slot 1 in its own window.
//
// A deck with no picture background and no art draws no backdrop
// elements, so its canvases are what they were before backdrops.
BACKDROP_ART_CAP :: 2 * deck.MAX_ART_OBJECTS
BACKDROP_SLOTS :: 1 + BACKDROP_ART_CAP
// After the graphic slots, one ID fills the editor's sheet when a backdrop
// covers it (the slide's own ID then becomes a clear hit surface above
// it); the next FOOTER_IDS are the slide's date, footer and slide number
// (header_footer.odin); then one label ID for the text of each piece of
// art.
BACKDROP_TEXT_START :: BACKDROP_SLOTS + 1 + FOOTER_IDS
BACKDROP_IDS :: BACKDROP_TEXT_START + BACKDROP_ART_CAP
// The label styles of a run's art text, per canvas slot.
BACKDROP_LABELS :: BACKDROP_CANVAS_SLOTS * BACKDROP_ART_CAP
BACKDROP_CANVAS_SLOTS :: 1 + OUTLINE_PAGE_SIZE
BACKDROP_GRAPHIC_START :: THUMB_GRAPHIC_START + THUMB_GRAPHICS
BACKDROP_GRAPHICS :: BACKDROP_CANVAS_SLOTS * BACKDROP_IDS

ROLE_BACKGROUND_PICTURE :: "slide.background_picture"
ROLE_BACKGROUND_ART :: "slide.background_art"
ROLE_BACKGROUND_TEXT :: "slide.background_text"
ROLE_SLIDE_SHEET :: "slide.sheet"

Backdrop_Target :: struct {
	// BACKDROP_IDS each; a nil slice draws no backdrop.
	graphics:  []sdlhost.Graphic,
	images:    []sdlhost.Image_Source,
	base:      dagda.Object_Id,
	views:     ^Picture_Views,
	// Output pixels per canvas pixel, for sampling a filled picture's crop.
	pic_scale: f32,
	// Thumbnails decode on the worker, like their pictures.
	thumbnail: bool,
	clip:      bool,
	picture_role, art_role: string,
	// BACKDROP_ART_CAP label styles for art text; nil draws no art text.
	// labels_used, when set, receives how many were written.
	labels:      []dagda.Label_Style_Entry,
	labels_used: ^int,
	text_role:   string,
}

// backdrop_color is the sheet's fill: the resolved solid background, or
// the colour a picture background lies on.
backdrop_color :: proc(d: ^deck.Deck, s: ^deck.Slide) -> dagda.Color {
	return deck.resolve_background(d, s).color
}

// backdrop_slot gives one canvas slot's run of a window's tables and IDs.
backdrop_slot :: proc(w: ^Window, slot: int) -> (graphics: []sdlhost.Graphic, images: []sdlhost.Image_Source, base: dagda.Object_Id) {
	if w.backdrop_base == 0 || slot < 0 || slot >= BACKDROP_CANVAS_SLOTS { return }
	if labels := backdrop_labels(w, slot); labels != nil {
		for &l in labels { l = {} }
	}
	at := BACKDROP_GRAPHIC_START + slot * BACKDROP_IDS
	if at + BACKDROP_IDS > len(w.shapes.graphics) || at + BACKDROP_IDS > len(w.shapes.images) { return }
	w.backdrop_drawn[slot] = true
	return w.shapes.graphics[at:][:BACKDROP_IDS], w.shapes.images[at:][:BACKDROP_IDS], w.backdrop_base + dagda.Object_Id(slot * BACKDROP_IDS)
}

// backdrop_frame_reset empties the runs the last frame drew, so no picture
// stays in the host's image table once no slide shows it.
// backdrop_labels is one canvas slot's run of the window's art text styles.
backdrop_labels :: proc(w: ^Window, slot: int) -> []dagda.Label_Style_Entry {
	at := BACKDROP_LABELS_START + slot * BACKDROP_ART_CAP
	if slot < 0 || slot >= BACKDROP_CANVAS_SLOTS || at + BACKDROP_ART_CAP > len(w.label_styles) { return nil }
	return w.label_styles[at:][:BACKDROP_ART_CAP]
}

backdrop_frame_reset :: proc(w: ^Window) {
	for &drawn, slot in w.backdrop_drawn {
		if !drawn { continue }
		drawn = false
		at := BACKDROP_GRAPHIC_START + slot * BACKDROP_IDS
		if at + BACKDROP_IDS > len(w.shapes.graphics) || at + BACKDROP_IDS > len(w.shapes.images) { continue }
		for &g in w.shapes.graphics[at:][:BACKDROP_IDS] { g = {} }
		for &im in w.shapes.images[at:][:BACKDROP_IDS] { im = {} }
	}
}

backdrop_sheet_id :: proc(base: dagda.Object_Id) -> dagda.Object_Id {
	return base + BACKDROP_SLOTS
}

// backdrop_elements writes the picture background and the art of slide s
// on sheet, bottom first, and reports whether a picture proved corrupt.
backdrop_elements :: proc(d: ^deck.Deck, s: ^deck.Slide, sheet: dagda.Rect, t: Backdrop_Target, out: []dagda.Canvas_Element) -> (n: int, corrupt: bool) {
	if len(t.graphics) < BACKDROP_SLOTS || len(t.images) < BACKDROP_SLOTS || t.base == 0 {
		return
	}
	for &g in t.graphics[:BACKDROP_SLOTS] { g = {} }
	for &im in t.images[:BACKDROP_SLOTS] { im = {} }
	if s == nil { return }
	pic_scale := t.pic_scale > 0 ? t.pic_scale : 1
	place :: proc(t: Backdrop_Target, pic: ^deck.Picture, full: deck.Box_Rect, bounds: dagda.Rect, pic_scale: f32) -> (sdlhost.Image_Source, bool) {
		if pic == nil || pic.validation == .Invalid { return {}, false }
		visible := deck.visible_picture_rect(full)
		was_pending := pic.validation == .Pending
		source: sdlhost.Image_Source
		if t.thumbnail {
			source = thumbnail_view(t.views, pic, full, visible, bounds)
		} else {
			sample := dagda.Rect{bounds.x * pic_scale, bounds.y * pic_scale, bounds.width * pic_scale, bounds.height * pic_scale}
			source = picture_view(t.views, pic, full, visible, sample)
		}
		return source, was_pending && pic.validation == .Invalid
	}

	if pic, rect, ok := deck.resolved_background_picture(d, s); ok && t.views != nil {
		bounds := deck.slide_bounds(deck.visible_picture_rect(rect), sheet)
		if t.clip { bounds = thumbnail_clip(bounds, sheet) }
		source, bad := place(t, pic, rect, bounds, pic_scale)
		corrupt ||= bad
		// A picture still decoding for a thumbnail leaves the colour showing.
		if len(source.bytes) > 0 {
			t.images[0] = source
			t.graphics[0] = {id = t.base, image_id = source.id, image_fit = .Stretch}
			out[n] = {info = {id = t.base, role = t.picture_role}, kind = .Image, bounds = bounds}
			n += 1
		}
	}

	art := deck.resolve_art(d, s)
	slot := 1
	text_at := 0
	if t.labels_used != nil { t.labels_used^ = 0 }
	kinds := [deck.Shape_Kind]dagda.Element_Kind{.Rectangle = .Rectangle, .Ellipse = .Ellipse, .Line = .Line, .Picture = .Image}
	scale := sheet.width / deck.SLIDE_WIDTH_EMU
	for objects in ([2][]deck.Art_Object{art.master_art, art.layout_art}) {
		for &obj in objects {
			if slot >= BACKDROP_SLOTS || n >= len(out) { return }
			if obj.kind == .Text_Box {
				// A text box is only its text.
				box := &obj.box
				if len(box.field.text) == 0 { continue }
				rc := deck.resolve_character(d, s, 0, {}, default_size = box.default_size)
				px := max(f32(4), f32(rc.size) / 100 * sheet.width / 960)
				bounds := deck.slide_bounds(box.field.rect, sheet)
				if t.clip { bounds = thumbnail_clip(bounds, sheet) }
				n += backdrop_text(t, &text_at, string(box.field.text), bounds, {box = .None, color = rc.color, font_size = px, align = .Left, valign = .Top}, out[n:])
				continue
			}
			sh := &obj.shape
			id := t.base + dagda.Object_Id(slot)
			bounds := deck.slide_bounds(sh.rect, sheet)
			g := sdlhost.Graphic{
				id            = id,
				fill          = deck.resolve_color(d, s, sh.fill),
				stroke        = deck.resolve_color(d, s, sh.outline),
				stroke_width  = f32(sh.outline_width) * scale,
				corner_radius = f32(sh.corner_radius) * scale,
				start         = {f32(sh.line_ends & 1), f32((sh.line_ends >> 1) & 1)},
				end           = {f32((sh.line_ends >> 2) & 1), f32((sh.line_ends >> 3) & 1)},
			}
			kind := kinds[sh.kind]
			if sh.kind == .Picture {
				bounds = deck.slide_bounds(deck.visible_picture_rect(sh.rect), sheet)
				if t.views == nil { continue }
				if t.clip { bounds = thumbnail_clip(bounds, sheet) }
				source, bad := place(t, deck.picture_by_hash(d, sh.image), sh.rect, bounds, pic_scale)
				corrupt ||= bad
				if len(source.bytes) == 0 { continue }
				t.images[slot] = source
				g.image_id = source.id
			} else if t.clip {
				bounds = thumbnail_clip(bounds, sheet)
			}
			t.graphics[slot] = g
			out[n] = {info = {id = id, role = t.art_role}, kind = kind, bounds = bounds}
			n += 1
			slot += 1
			if deck.shape_takes_text(sh.kind) && sh.has_text && len(sh.text.text) > 0 && n < len(out) {
				px := max(f32(4), f32(deck.shape_text_points(sh)) * sheet.width / 960)
				area := deck.slide_bounds(deck.shape_text_rect(d, s, sh, sh.rect), sheet)
				if t.clip { area = thumbnail_clip(area, sheet) }
				valign: dagda.Label_V_Align = deck.shape_text_body(d, s, sh).valign == .Top ? .Top : .Middle
				n += backdrop_text(t, &text_at, string(sh.text.text), area, {box = .None, color = deck.shape_text_color(d, s, sh), font_size = px, align = .Center, valign = valign, inset = 0}, out[n:])
			}
		}
	}
	return
}

// backdrop_text writes one label for art text, styled by style, when the
// target takes art text and has room. It returns how many elements it wrote.
@(private = "file")
backdrop_text :: proc(t: Backdrop_Target, at: ^int, text: string, bounds: dagda.Rect, style: dagda.Label_Style, out: []dagda.Canvas_Element) -> int {
	if t.labels == nil || at^ >= len(t.labels) || at^ >= BACKDROP_ART_CAP || len(out) == 0 { return 0 }
	id := t.base + dagda.Object_Id(BACKDROP_TEXT_START + at^)
	t.labels[at^] = {id = id, style = style}
	at^ += 1
	if t.labels_used != nil { t.labels_used^ = at^ }
	role := t.text_role != "" ? t.text_role : ROLE_BACKGROUND_TEXT
	out[0] = {info = {id = id, role = role}, kind = .Label, text = text, bounds = bounds}
	return 1
}

// backdrop_namespace reserves the backdrop's run of view IDs: a block
// free of every document and view ID, kept while it stays free.
backdrop_namespace :: proc(w: ^Window, used: ^map[dagda.Object_Id]bool) {
	free :: proc(base: dagda.Object_Id, used: ^map[dagda.Object_Id]bool) -> bool {
		if base == 0 || base + BACKDROP_GRAPHICS < base { return false }
		for i in 0 ..< BACKDROP_GRAPHICS {
			if used^[base + dagda.Object_Id(i)] { return false }
		}
		return true
	}
	base := w.backdrop_base
	if base == 0 { base = 0x5bd1_e995_0000_0000 }
	for !free(base, used) {
		base += 0x9e37_79b9_7f4a_7c15
	}
	w.backdrop_base = base
	for i in 0 ..< BACKDROP_GRAPHICS {
		used^[base + dagda.Object_Id(i)] = true
	}
}
