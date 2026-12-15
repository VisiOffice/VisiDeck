package main

import "dagda:dagda"
import sdl "vendor:sdl3"
import deck "../deck"

command_theme :: proc(command: Command) -> deck.Theme {
	return deck.Theme(int(command) - int(Command.Office_Light))
}

theme_label :: proc(theme: deck.Theme) -> string {
	names := [deck.Theme]string{.Office_Light = "Office Light", .Office_Dark = "Office Dark", .Slate = "Slate", .Ocean = "Ocean", .Sand = "Sand"}
	return names[theme]
}

// slide_background writes the editor's slide: its sheet in the resolved
// background colour and, when the master, layout or slide put a picture or
// art behind the content or the slide shows a date, footer or slide
// number, those with a clear surface over them holding the slide's own ID
// and role, so a click on them still lands on the slide.
slide_background :: proc(w: ^Window, s: ^deck.Slide, id: dagda.Object_Id, role: string, bounds: dagda.Rect, out: []dagda.Canvas_Element) -> int {
	fill := backdrop_color(w.doc, s)
	if s == nil || !slide_has_underlay(w.doc, s) {
		w.shapes.graphics[deck.MAX_SLIDE_SHAPES] = {id = id, fill = fill}
		out[0] = {info = {id = id, role = role}, kind = .Rectangle, bounds = bounds}
		return 1
	}
	graphics, images, base := backdrop_slot(w, 0)
	sheet := backdrop_sheet_id(base)
	w.shapes.graphics[deck.MAX_SLIDE_SHAPES] = {id = sheet, fill = fill}
	out[0] = {info = {id = sheet, role = ROLE_SLIDE_SHEET}, kind = .Rectangle, bounds = bounds}
	labels, text_base := backdrop_labels(w)
	texts := 0
	n, corrupt := backdrop_elements(w.doc, s, bounds, {
		graphics = graphics, images = images, base = base, views = w.shapes.picture_views,
		picture_role = ROLE_BACKGROUND_PICTURE, art_role = ROLE_BACKGROUND_ART,
		labels = labels, labels_used = &texts, text_base = text_base, text_role = ROLE_BACKGROUND_TEXT,
		master_end = w.layers.open ? &w.layers.master_end : nil, paths = &w.shape_paths,
	}, out[1:len(out) - 1])
	for k in 0 ..< texts { chrome_add_slide_family(w, text_base + dagda.Object_Id(k)) }
	w.backdrop_text_used += texts
	if corrupt { file_set_message(w, CORRUPT_PICTURE_MESSAGE) }
	n += footer_elements(w.doc, s, bounds, window_footer_target(w, 0, EDITOR_FOOTER_ROLES), out[1 + n:len(out) - 1])
	out[1 + n] = {info = {id = id, role = role}, kind = .Rectangle, bounds = bounds}
	return n + 2
}

// slide_field_background is what the title and body fields are filled
// with in the editor: the slide's colour, or clear over a backdrop.
slide_field_background :: proc(w: ^Window, s: ^deck.Slide) -> dagda.Color {
	if s != nil && slide_has_underlay(w.doc, s) { return {} }
	return backdrop_color(w.doc, s)
}


// Dagda borrows this table for the window lifetime and reads it on every draw.
theme_editor_fields :: proc(w: ^Window, headline, body, notes: dagda.Object_Id) {
	p := deck.palette(w.doc.theme)
	as_sdl :: proc(c: dagda.Color) -> sdl.Color { return {c.r, c.g, c.b, c.a} }
	s := deck.slide_by_id(w.doc, w.selected)
	bg := as_sdl(slide_field_background(w, s))
	no_border := sdl.Color{0, 0, 0, 0}
	title, text := p.title, p.body
	if s != nil {
		title, text = deck.slide_title_look(w.doc, s).color, deck.slide_body_look(w.doc, s).color
	}
	w.field_colors = {
		0 = {id = headline, text = as_sdl(title), background = bg, border = no_border},
		1 = {id = body, text = as_sdl(text), background = bg, border = no_border},
		2 = {id = notes, text = as_sdl(p.body), background = bg},
	}
}
