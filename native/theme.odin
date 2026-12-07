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

slide_background :: proc(w: ^Window, id: dagda.Object_Id, role: string, bounds: dagda.Rect) -> dagda.Canvas_Element {
	w.shapes.graphics[deck.MAX_SLIDE_SHAPES] = {id = id, fill = deck.palette(w.doc.theme).background}
	return {info = {id = id, role = role}, kind = .Rectangle, bounds = bounds}
}


// Dagda borrows this table for the window lifetime and reads it on every draw.
theme_editor_fields :: proc(w: ^Window, headline, body, notes: dagda.Object_Id) {
	p := deck.palette(w.doc.theme)
	as_sdl :: proc(c: dagda.Color) -> sdl.Color { return {c.r, c.g, c.b, c.a} }
	bg := as_sdl(p.background)
	no_border := sdl.Color{0, 0, 0, 0}
	w.field_colors = {
		0 = {id = headline, text = as_sdl(p.title), background = bg, border = no_border},
		1 = {id = body, text = as_sdl(p.body), background = bg, border = no_border},
		2 = {id = notes, text = as_sdl(p.body), background = bg},
	}
}
