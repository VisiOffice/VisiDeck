package main

import "dagda:dagda"
import deck "../deck"

Layout_View :: struct {
	slide: deck.Slide_Id,
	open_id, reset_id: dagda.Object_Id,
	choices: [4]dagda.Object_Id,
	hints: [2]dagda.Object_Id,
}

layout_action :: proc(w: ^Window, id: dagda.Object_Id, actor: deck.Actor) -> bool {
	if w.slide_layout.slide == 0 || w.presenting || w.file.prompt != .None {
		return false
	}
	presets := [?]deck.Slide_Layout{.Title_Slide, .Title_and_Content, .Section_Header}
	for choice, i in w.slide_layout.choices {
		if choice == id {
			if i < len(presets) && w.slide_layout.slide == w.selected {
				deck.apply_layout(w.doc, w.selected, presets[i], actor)
			}
			w.slide_layout.slide = 0
			return true
		}
	}
	return false
}

layout_choices :: proc(w: ^Window, out: []dagda.Canvas_Element) -> int {
	if w.slide_layout.slide == 0 { return 0 }
	if w.slide_layout.slide != w.selected || w.file.prompt != .None {
		w.slide_layout.slide = 0
		return 0
	}
	labels := [4]string{"Title Slide", "Title and Content", "Section Header", "Cancel"}
	roles := [4]string{"layout.title_slide", "layout.title_content", "layout.section_header", "layout.cancel"}
	for id, i in w.slide_layout.choices {
		out[i] = {info = {id = id, role = roles[i]}, kind = .Button, text = labels[i],
		          bounds = {x = 518, y = 108 + 40*f32(i), width = 230, height = 36}}
	}
	return len(labels)
}

layout_hints :: proc(w: ^Window, title, body: deck.Title_Snapshot, out: []dagda.Canvas_Element) -> (n: int) {
	for field, i in ([2]deck.Title_Snapshot{title, body}) {
		w.label_styles[3+i] = {}
		if field.text != "" { continue }
		id := w.slide_layout.hints[i]
		bounds := box_bounds(w, field)
		bounds.y -= 15
		bounds.height = 14
		w.label_styles[3+i] = {id = id, style = {box = .None, color = NOTES_PLACEHOLDER_COLOR,
			font_size = 13, align = .Left, valign = .Middle}}
		out[n] = {info = {id = id, role = i == 0 ? "title.placeholder" : "body.placeholder"}, kind = .Label,
			text = i == 0 ? "Click to add title" : "Click to add text", bounds = bounds}
		n += 1
	}
	return
}
