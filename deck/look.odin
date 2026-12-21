package deck

import "dagda:dagda"

// Placeholder_Look is how a slide placeholder's text looks as its master
// and layout style it: the colour, the font (empty for the deck's default
// font), the size as a multiple of the size each surface uses for that
// kind of placeholder when the master is unedited, and the base bold,
// italic, underline and strikethrough. The slide's own runs are drawn over
// it.
//
// An unedited master gives the theme's title or body colour, no font,
// scale 1 and no emphasis, so decks that never edit their master draw as
// they always have.
Placeholder_Look :: struct {
	color:     dagda.Color,
	family:    string,
	scale:     f32,
	bold:      bool,
	italic:    bool,
	underline: bool,
	strikethrough: bool,
}

// look_bits is a look's emphasis as Character style bits.
look_bits :: proc(look: Placeholder_Look) -> (bits: u8) {
	if look.bold { bits |= BOLD }
	if look.italic { bits |= ITALIC }
	if look.underline { bits |= UNDERLINE }
	if look.strikethrough { bits |= STRIKETHROUGH }
	return
}

// placeholder_look resolves level 1 of the slide placeholder of kind and
// index through its layout and master.
placeholder_look :: proc(d: ^Deck, s: ^Slide, kind: Placeholder_Type, index: u32 = 0) -> Placeholder_Look {
	m, l := slide_master_layout(d, s)
	return placeholder_look_in(d, m, l, kind, index)
}

// placeholder_look_in is placeholder_look on layout l (nil for the master
// itself) of master m: what Slide Master view shows.
placeholder_look_in :: proc(d: ^Deck, m: ^Master, l: ^Layout, kind: Placeholder_Type, index: u32 = 0) -> Placeholder_Look {
	rc := resolve_character_in(d, m, l, 0, {}, is_placeholder = true, ph_kind = kind, ph_index = index)
	base: f32 = kind == .Title ? 3600 : 2200
	look := Placeholder_Look{color = rc.color, scale = f32(rc.size) / base, bold = rc.bold, italic = rc.italic, underline = rc.underline, strikethrough = rc.strikethrough}
	// A built-in theme's fonts are the deck's default font: only a font
	// picked for the master or layout changes it. A theme of its own (one
	// imported from PowerPoint) shows its heading and body fonts.
	theme_font := m != nil && m.theme_hint != THEME_HINT_CUSTOM && (rc.family_index == m.major_font || rc.family_index == m.minor_font)
	if m == nil || (!theme_font && rc.family_index != d.fonts.default_family) {
		look.family = rc.family
	}
	return look
}

// slide_title_look and slide_body_look are placeholder_look for the
// slide's primary title and body.
slide_title_look :: proc(d: ^Deck, s: ^Slide) -> Placeholder_Look {
	ph := title_ph(s)
	return placeholder_look(d, s, .Title, ph.index)
}

slide_body_look :: proc(d: ^Deck, s: ^Slide) -> Placeholder_Look {
	ph := body_ph(s)
	kind := ph.kind
	if kind == .Title { kind = .Body }
	return placeholder_look(d, s, kind, ph.index)
}

// owner_master_layout is the master and, for a layout, the layout of a
// master or layout ID; nil, nil for any other ID.
owner_master_layout :: proc(d: ^Deck, owner: u64) -> (m: ^Master, l: ^Layout) {
	obj := locate_master_object(d, owner)
	#partial switch obj.kind {
	case .Master: return &d.masters[obj.master], nil
	case .Layout: return &d.masters[obj.master], &d.masters[obj.master].layouts[obj.layout]
	}
	return nil, nil
}

// owner_background is the background a master or layout shows.
owner_background :: proc(d: ^Deck, owner: u64) -> Resolved_Background {
	m, l := owner_master_layout(d, owner)
	return resolve_background_in(m, l, {kind = .Inherit})
}

// owner_background_picture is the picture a master or layout shows as its
// background, and where.
owner_background_picture :: proc(d: ^Deck, owner: u64) -> (pic: ^Picture, rect: Box_Rect, ok: bool) {
	bg := owner_background(d, owner)
	if bg.kind != .Picture { return nil, {}, false }
	pic = picture_by_hash(d, bg.image)
	if pic == nil || pic.validation == .Invalid { return nil, {}, false }
	w, h, sized := picture_size_from_header(pic.bytes)
	if !sized { return nil, {}, false }
	sw, sh := slide_dimensions(d)
	rect, ok = background_picture_rect(bg.fit, w, h, sw, sh)
	return pic, rect, ok
}

// owner_art is the art a master or layout shows: the master's own, or a
// layout's over the master's when the layout shows master shapes. Only
// the second list belongs to a layout.
owner_art :: proc(d: ^Deck, owner: u64) -> (inherited, own: []Art_Object) {
	m, l := owner_master_layout(d, owner)
	if m == nil { return }
	if l == nil { return nil, m.art[:] }
	if l.show_master_shapes { inherited = m.art[:] }
	return inherited, l.art[:]
}
