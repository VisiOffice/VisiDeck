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
// The next ID of a run fills the editor's sheet when a backdrop covers
// it; the slide's own ID then becomes a clear hit surface above it. The
// last FOOTER_IDS are the slide's date, footer and slide number
// (header_footer.odin).
BACKDROP_IDS :: BACKDROP_SLOTS + 1 + FOOTER_IDS
BACKDROP_CANVAS_SLOTS :: 1 + OUTLINE_PAGE_SIZE
BACKDROP_GRAPHIC_START :: THUMB_GRAPHIC_START + THUMB_GRAPHICS
BACKDROP_GRAPHICS :: BACKDROP_CANVAS_SLOTS * BACKDROP_IDS

ROLE_BACKGROUND_PICTURE :: "slide.background_picture"
ROLE_BACKGROUND_ART :: "slide.background_art"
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
}

// backdrop_color is the sheet's fill: the resolved solid background, or
// the colour a picture background lies on.
backdrop_color :: proc(d: ^deck.Deck, s: ^deck.Slide) -> dagda.Color {
	return deck.resolve_background(d, s).color
}

// backdrop_slot gives one canvas slot's run of a window's tables and IDs.
backdrop_slot :: proc(w: ^Window, slot: int) -> (graphics: []sdlhost.Graphic, images: []sdlhost.Image_Source, base: dagda.Object_Id) {
	if w.backdrop_base == 0 || slot < 0 || slot >= BACKDROP_CANVAS_SLOTS { return }
	at := BACKDROP_GRAPHIC_START + slot * BACKDROP_IDS
	if at + BACKDROP_IDS > len(w.shapes.graphics) || at + BACKDROP_IDS > len(w.shapes.images) { return }
	w.backdrop_drawn[slot] = true
	return w.shapes.graphics[at:][:BACKDROP_IDS], w.shapes.images[at:][:BACKDROP_IDS], w.backdrop_base + dagda.Object_Id(slot * BACKDROP_IDS)
}

// backdrop_frame_reset empties the runs the last frame drew, so no picture
// stays in the host's image table once no slide shows it.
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
	kinds := [deck.Shape_Kind]dagda.Element_Kind{.Rectangle = .Rectangle, .Ellipse = .Ellipse, .Line = .Line, .Picture = .Image}
	scale := sheet.width / deck.SLIDE_WIDTH_EMU
	for objects in ([2][]deck.Art_Object{art.master_art, art.layout_art}) {
		for &obj in objects {
			if slot >= BACKDROP_SLOTS || n >= len(out) { return }
			// Text in master and layout art is not drawn yet.
			if obj.kind != .Shape { continue }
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
		}
	}
	return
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
