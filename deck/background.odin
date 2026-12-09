package deck

import "core:image"
import "dagda:dagda"

// A slide's own background (#38, #49) and its Hide Background Graphics flag
// (show_master_shapes = false) change together, in one per-author undo step
// for one slide or, for Apply to All, for every slide at once. Reset Slide
// (layout.odin) leaves the background alone, as decision 4 of
// docs/format-v10.md says; Reset Background is set_slide_background with
// .Inherit.

// Background_Entry is one slide's background and Hide Background Graphics
// state before and after a change.
Background_Entry :: struct {
	slide:                    Slide_Id,
	before, after:            Background,
	before_show, after_show:  bool,
}

// Background_Change owns its entries; free_background_change releases them.
Background_Change :: struct {
	entries: [dynamic]Background_Entry,
}

free_background_change :: proc(c: Background_Change) {
	delete(c.entries)
}

// collect_background_pictures marks every picture a background change
// refers to, so undo and redo can still draw it.
collect_background_pictures :: proc(c: Background_Change, used: ^map[Image_Hash]bool) {
	for e in c.entries {
		if e.before.kind == .Picture { used^[e.before.image] = true }
		if e.after.kind == .Picture { used^[e.after.image] = true }
	}
}

// slide_background is a slide's own background (.Inherit when it follows its
// layout) and whether it shows its master's and layout's graphics.
slide_background :: proc(d: ^Deck, id: Slide_Id) -> (bg: Background, show_master_shapes: bool, err: Error) {
	s := slide_by_id(d, id)
	if s == nil {
		return {}, false, .Unknown_Slide
	}
	return s.background, s.show_master_shapes, .None
}

// solid_background is a solid background of the given colour.
solid_background :: proc(color: Color_Value) -> Background {
	return {kind = .Solid, color = color}
}

// picture_background is a picture background showing image, filling the
// slide or fitted inside it over the theme's background colour.
picture_background :: proc(hash: Image_Hash, fit := Background_Fit.Fill) -> Background {
	return {kind = .Picture, fit = fit, image = hash, color = color_scheme(.Bg1)}
}

// set_slide_background gives a slide its own background, or with .Inherit
// returns it to its layout's (Reset Background), in one undo step. A picture
// background names an asset the deck already holds by bg.image, or brings
// its PNG or JPEG bytes in picture, which the deck keeps. With apply false it
// only checks the change. Setting the background the slide already has
// changes nothing.
set_slide_background :: proc(d: ^Deck, id: Slide_Id, bg: Background, actor: Actor, picture: []u8 = nil, apply := true) -> Commit_Result {
	s := slide_by_id(d, id)
	if s == nil {
		return {err = .Unknown_Slide}
	}
	next := bg
	if next.kind == .Picture && len(picture) > 0 {
		if len(picture) > MAX_PICTURE_BYTES {
			return {err = .Picture_Too_Large, revision = s.layer_revision}
		}
		if _, _, ok := picture_dimensions(picture); !ok {
			return {err = .Invalid_Position, revision = s.layer_revision}
		}
		next.image = picture_hash(picture)
	} else if next.kind == .Picture {
		pic := picture_by_hash(d, next.image)
		if pic == nil || !verify_picture(pic) {
			return {err = .Unknown_Object, revision = s.layer_revision}
		}
	}
	if !valid_background(next) {
		return {err = .Invalid_Position, revision = s.layer_revision}
	}
	if !apply || s.background == next {
		return {revision = s.layer_revision}
	}
	entry := Background_Entry{slide = id, before = s.background, after = next, before_show = s.show_master_shapes, after_show = s.show_master_shapes}
	return commit_background(d, {entry}, actor, next.kind == .Picture ? picture : nil)
}

// set_hide_background_graphics hides (or shows again) the master's and
// layout's graphics on one slide, in one undo step.
set_hide_background_graphics :: proc(d: ^Deck, id: Slide_Id, hide: bool, actor: Actor, apply := true) -> Commit_Result {
	s := slide_by_id(d, id)
	if s == nil {
		return {err = .Unknown_Slide}
	}
	if !apply || s.show_master_shapes == !hide {
		return {revision = s.layer_revision}
	}
	entry := Background_Entry{slide = id, before = s.background, after = s.background, before_show = s.show_master_shapes, after_show = !hide}
	return commit_background(d, {entry}, actor, nil)
}

// apply_background_to_all gives every slide the background and Hide
// Background Graphics setting of slide from, in one undo step. Slides that
// already match are left out of the step; when every slide matches it
// changes nothing.
apply_background_to_all :: proc(d: ^Deck, from: Slide_Id, actor: Actor, apply := true) -> Commit_Result {
	src := slide_by_id(d, from)
	if src == nil {
		return {err = .Unknown_Slide}
	}
	if !apply {
		return {revision = src.layer_revision}
	}
	entries: [MAX_SLIDES]Background_Entry
	n := 0
	for id in d.order[:d.count] {
		s := slide_by_id(d, id)
		if s.background == src.background && s.show_master_shapes == src.show_master_shapes {
			continue
		}
		entries[n] = {slide = id, before = s.background, after = src.background, before_show = s.show_master_shapes, after_show = src.show_master_shapes}
		n += 1
	}
	if n == 0 {
		return {revision = src.layer_revision}
	}
	return commit_background(d, entries[:n], actor, nil)
}

@(private = "file")
commit_background :: proc(d: ^Deck, entries: []Background_Entry, actor: Actor, picture: []u8) -> Commit_Result {
	if reserve(&d.history, len(d.history) + 1) != nil || !reserve_undo_entry(d) {
		return {err = .Alloc_Failed}
	}
	change: Background_Change
	change.entries.allocator = d.allocator
	if reserve(&change.entries, len(entries)) != nil {
		return {err = .Alloc_Failed}
	}
	append(&change.entries, ..entries)
	// Dropping redo can release pictures; the new one is not referenced yet.
	clear_redo(d, actor.author)
	if len(picture) > 0 {
		hash := picture_hash(picture)
		if existing := picture_by_hash(d, hash); existing != nil {
			if existing.validation == .Pending { existing.validation = .Verified }
		} else {
			d.pictures.allocator = d.allocator
			data, e := make([]u8, len(picture), d.allocator)
			if e != nil || reserve(&d.pictures, len(d.pictures) + 1) != nil {
				delete(data, d.allocator)
				free_background_change(change)
				return {err = .Alloc_Failed}
			}
			copy(data, picture)
			append(&d.pictures, Picture{hash = hash, bytes = data})
		}
	}
	record_background(d, change, actor, .Commit)
	return {revision = d.revision, changed = true}
}

@(private = "file")
record_background :: proc(d: ^Deck, change: Background_Change, actor: Actor, kind: Change_Kind) {
	undoing := kind == .Undo
	d.revision += 1
	for e in change.entries {
		s := slide_by_id(d, e.slide)
		s.background = undoing ? e.before : e.after
		s.show_master_shapes = undoing ? e.before_show : e.after_show
		s.layer_revision = d.revision
	}
	first := change.entries[0].slide
	if undoing {
		append(&d.redo, Redo_Entry{kind = .Background, actor = actor, object = dagda.Object_Id(first), background = change})
	} else {
		append(&d.history, Change{
			kind            = .Background,
			actor           = actor,
			object          = dagda.Object_Id(first),
			background      = change,
			before_revision = d.revision - 1,
			after_revision  = d.revision,
		})
	}
	notify(d, {kind = kind, actor = actor, slide = first, deck_revision = d.revision})
}

// replay_background undoes or redoes a background change. It is refused
// when any of its slides is gone or no longer as the change left it.
replay_background :: proc(d: ^Deck, index: int, actor: Actor, undoing: bool) -> Undo_Result {
	change := undoing ? d.history[index].background : d.redo[index].background
	id := undoing ? d.history[index].object : d.redo[index].object
	for e in change.entries {
		s := slide_by_id(d, e.slide)
		want, want_show := e.after, e.after_show
		if !undoing { want, want_show = e.before, e.before_show }
		if s == nil || s.background != want || s.show_master_shapes != want_show {
			return {err = undoing ? .Undo_Conflict : .Redo_Conflict, object = id, revision = d.revision}
		}
	}
	if undoing {
		ordered_remove(&d.history, index)
	} else {
		if reserve(&d.history, len(d.history) + 1) != nil {
			return {err = .Alloc_Failed}
		}
		ordered_remove(&d.redo, index)
	}
	record_background(d, change, actor, undoing ? .Undo : .Redo)
	return {object = id, revision = d.revision}
}

// picture_size_from_header reads a PNG's or JPEG's pixel size from its
// header without decoding the image, so a renderer can place a background
// picture every frame for nothing.
picture_size_from_header :: proc(bytes: []u8) -> (width, height: int, ok: bool) {
	#partial switch image.which_bytes(bytes) {
	case .PNG:
		// Signature (8), IHDR length and type (8), then width and height.
		if len(bytes) < 24 { return }
		be :: proc(b: []u8) -> int { return int(b[0]) << 24 | int(b[1]) << 16 | int(b[2]) << 8 | int(b[3]) }
		width, height = be(bytes[16:20]), be(bytes[20:24])
		return width, height, width > 0 && height > 0
	case .JPEG:
		p := 2
		for p + 4 <= len(bytes) {
			if bytes[p] != 0xFF { return }
			marker := bytes[p + 1]
			if marker == 0xFF { p += 1; continue }
			if marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) { p += 2; continue }
			length := int(bytes[p + 2]) << 8 | int(bytes[p + 3])
			if length < 2 { return }
			// Start of frame: baseline, extended, progressive or lossless,
			// not DHT (C4), JPG (C8) or DAC (CC).
			if marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC {
				if p + 9 > len(bytes) { return }
				height = int(bytes[p + 5]) << 8 | int(bytes[p + 6])
				width = int(bytes[p + 7]) << 8 | int(bytes[p + 8])
				return width, height, width > 0 && height > 0
			}
			p += 2 + length
		}
	}
	return
}

// background_picture_rect is where a picture background of width x height
// pixels lies on a slide of slide_w x slide_h EMU: Fill covers the slide,
// cropping what falls outside it; Fit shows the whole picture centred in
// the slide, the background colour around it.
background_picture_rect :: proc(fit: Background_Fit, width, height: int, slide_w: i32 = SLIDE_WIDTH_EMU, slide_h: i32 = SLIDE_HEIGHT_EMU) -> (rect: Box_Rect, ok: bool) {
	if width <= 0 || height <= 0 {
		return {}, false
	}
	if fit == .Fit {
		return fit_picture_in_frame({0, 0, slide_w, slide_h}, width, height), true
	}
	return cover_rect(width, height, slide_w, slide_h)
}

// resolved_background_picture is the picture a slide's resolved background
// draws and where, or ok false for a solid background or a picture the deck
// cannot place.
resolved_background_picture :: proc(d: ^Deck, s: ^Slide) -> (pic: ^Picture, rect: Box_Rect, ok: bool) {
	bg := resolve_background(d, s)
	if bg.kind != .Picture {
		return nil, {}, false
	}
	pic = picture_by_hash(d, bg.image)
	if pic == nil || pic.validation == .Invalid {
		return nil, {}, false
	}
	w, h, sized := picture_size_from_header(pic.bytes)
	if !sized {
		return nil, {}, false
	}
	sw, sh := slide_dimensions(d)
	rect, ok = background_picture_rect(bg.fit, w, h, sw, sh)
	return pic, rect, ok
}

// slide_has_backdrop reports whether a slide draws more than a solid colour
// behind its content: a picture background, or master or layout art.
slide_has_backdrop :: proc(d: ^Deck, s: ^Slide) -> bool {
	if resolve_background(d, s).kind == .Picture {
		return true
	}
	art := resolve_art(d, s)
	return len(art.master_art) > 0 || len(art.layout_art) > 0
}

// backdrop_shapes appends what slide s draws between its background colour
// and its content, bottom first: a picture background as a picture shape
// placed by its fill or fit, then the master's art and the layout's art.
// Text boxes, and the text of the art, are drawn by each renderer itself.
backdrop_shapes :: proc(d: ^Deck, s: ^Slide, out: ^[dynamic]Shape) {
	if bg := resolve_background(d, s); bg.kind == .Picture {
		if _, rect, ok := resolved_background_picture(d, s); ok {
			append(out, Shape{kind = .Picture, rect = rect, image = bg.image})
		}
	}
	art := resolve_art(d, s)
	for objects in ([2][]Art_Object{art.master_art, art.layout_art}) {
		for obj in objects {
			if obj.kind == .Shape { append(out, obj.shape) }
		}
	}
}
