package main

import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

Layout_View :: struct {
	open_id, reset_id: dagda.Object_Id,
	choices: [4]dagda.Object_Id,
	items: [4]sdlhost.Menu_Item,
	submenus: [1]sdlhost.Submenu,
}

LAYOUT_PRESETS :: [?]deck.Slide_Layout{.Title_Slide, .Title_and_Content, .Section_Header, .Blank}

layout_action :: proc(w: ^Window, id: dagda.Object_Id, actor: deck.Actor) -> bool {
	if !command_available(w, .Layout) { return false }
	presets := LAYOUT_PRESETS
	for choice, i in w.slide_layout.choices {
		if choice == id {
			if actor == PERSON { select_frame(w, 0, true) }
			return deck.apply_layout(w.doc, w.selected, presets[i], actor).changed
		}
	}
	return false
}

layout_menu_sync :: proc(w: ^Window, checks: []dagda.Menu_Check) {
	labels := [?]string{"Title Slide", "Title and Content", "Section Header", "Blank"}
	roles := [?]string{"layout.title_slide", "layout.title_content", "layout.section_header", "layout.blank"}
	s := deck.slide_by_id(w.doc, w.selected)
	presets := LAYOUT_PRESETS
	for id, i in w.slide_layout.choices {
		w.slide_layout.items[i] = {info={id=id, role=roles[i]}, text=labels[i], enabled=command_available(w,.Layout)}
		checks[i] = {id=id, checked=s != nil && s.layout == presets[i]}
	}
	w.slide_layout.submenus[0] = {item_id=w.slide_layout.open_id, items=w.slide_layout.items[:]}
}
