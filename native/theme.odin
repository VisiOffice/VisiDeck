package main

import "dagda:dagda"
import deck "../deck"

command_theme :: proc(command: Command) -> deck.Theme {
	return deck.Theme(int(command) - int(Command.Office_Light))
}

theme_label :: proc(w: ^Window, theme: deck.Theme) -> string {
	names := [deck.Theme]string{.Office_Light = "Office Light", .Office_Dark = "Office Dark", .Slate = "Slate", .Ocean = "Ocean", .Sand = "Sand"}
	selected := [deck.Theme]string{.Office_Light = "Office Light (current)", .Office_Dark = "Office Dark (current)", .Slate = "Slate (current)", .Ocean = "Ocean (current)", .Sand = "Sand (current)"}
	return w.doc.theme == theme ? selected[theme] : names[theme]
}

slide_background :: proc(w: ^Window, id: dagda.Object_Id, role: string, bounds: dagda.Rect) -> dagda.Canvas_Element {
	w.shapes.graphics[deck.MAX_SLIDE_SHAPES] = {id = id, fill = deck.palette(w.doc.theme).background}
	return {info = {id = id, role = role}, kind = .Rectangle, bounds = bounds}
}
