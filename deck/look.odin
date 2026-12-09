package deck

import "dagda:dagda"

// Placeholder_Look is how a slide placeholder's text looks as its master
// and layout style it: the colour, the font (empty for the deck's default
// font), the size as a multiple of the size each surface uses for that
// kind of placeholder when the master is unedited, and the base bold,
// italic and underline. The slide's own runs are drawn over it.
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
}

// placeholder_look resolves level 1 of the slide placeholder of kind and
// index through its layout and master.
placeholder_look :: proc(d: ^Deck, s: ^Slide, kind: Placeholder_Type, index: u32 = 0) -> Placeholder_Look {
	rc := resolve_character(d, s, 0, {}, is_placeholder = true, ph_kind = kind, ph_index = index)
	base: f32 = kind == .Title ? 3600 : 2200
	look := Placeholder_Look{color = rc.color, scale = f32(rc.size) / base, bold = rc.bold, italic = rc.italic, underline = rc.underline}
	// The theme fonts are the deck's default font: only a font picked for
	// the master or layout changes it.
	m, _ := slide_master_layout(d, s)
	if m == nil || (rc.family_index != m.major_font && rc.family_index != m.minor_font && rc.family_index != d.fonts.default_family) {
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
