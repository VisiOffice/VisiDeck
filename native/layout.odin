package main

import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// The Layout menu lists the deck's own layouts, in master order, up to
// MAX_LAYOUT_CHOICES. Its first four item IDs are the ones the menu has
// always had; the rest follow.
MAX_LAYOUT_CHOICES :: 12

Layout_View :: struct {
	open_id, reset_id, hide_id: dagda.Object_Id,
	choices: [MAX_LAYOUT_CHOICES]dagda.Object_Id,
	items: [MAX_LAYOUT_CHOICES]sdlhost.Menu_Item,
	layouts: [MAX_LAYOUT_CHOICES]deck.Layout_Id,
	count: int,
	submenus: [1]sdlhost.Submenu,
}

// The rail menus, the New Slide picker and the toolbar's layout dropdown
// offer these four built-in layouts.
LAYOUT_PRESETS :: [?]deck.Slide_Layout{.Title_Slide, .Title_and_Content, .Section_Header, .Blank}
LAYOUT_PRESET_ROLES :: [len(LAYOUT_PRESETS)]string{"layout.title_slide", "layout.title_content", "layout.section_header", "layout.blank"}

// Driver and palette names for each kind of layout; the first layout of a
// kind takes it, and any other layout a numbered name.
layout_kind_role :: proc(kind: deck.Layout_Kind) -> string {
	switch kind {
	case .Title_and_Content:    return "layout.title_content"
	case .Title_Slide:          return "layout.title_slide"
	case .Section_Header:       return "layout.section_header"
	case .Blank:                return "layout.blank"
	case .Two_Content:          return "layout.two_content"
	case .Comparison:           return "layout.comparison"
	case .Title_Only:           return "layout.title_only"
	case .Picture_With_Caption: return "layout.picture_caption"
	case .Custom:
	}
	return ""
}

layout_kind_key :: proc(kind: deck.Layout_Kind) -> rune {
	switch kind {
	case .Title_and_Content:    return 'c'
	case .Title_Slide:          return 't'
	case .Section_Header:       return 's'
	case .Blank:                return 'b'
	case .Two_Content:          return 'w'
	case .Comparison:           return 'm'
	case .Title_Only:           return 'o'
	case .Picture_With_Caption: return 'p'
	case .Custom:
	}
	return 0
}

LAYOUT_CHOICE_ROLES :: [MAX_LAYOUT_CHOICES]string{
	"layout.choice_1", "layout.choice_2", "layout.choice_3", "layout.choice_4", "layout.choice_5", "layout.choice_6",
	"layout.choice_7", "layout.choice_8", "layout.choice_9", "layout.choice_10", "layout.choice_11", "layout.choice_12",
}

// layout_choices_sync lists the deck's layouts in the Layout menu.
layout_choices_sync :: proc(w: ^Window) {
	v := &w.slide_layout
	v.count = 0
	choice_roles := LAYOUT_CHOICE_ROLES
	seen: [256]bool
	for &m in w.doc.masters {
		for &l in m.layouts {
			if v.count == MAX_LAYOUT_CHOICES { return }
			i := v.count
			role := layout_kind_role(l.kind)
			if role == "" || seen[u8(l.kind)] { role = choice_roles[i] }
			seen[u8(l.kind)] = true
			label := deck.name_string(&l.name)
			if label == "" { label = "Untitled Layout" }
			v.layouts[i] = l.id
			v.items[i] = {info = {id = v.choices[i], role = role}, text = label, enabled = command_available(w, .Layout)}
			v.count += 1
		}
	}
}

layout_choice_key :: proc(w: ^Window, i: int) -> rune {
	_, l := deck.find_layout(w.doc, w.slide_layout.layouts[i])
	if l == nil { return 0 }
	for j in 0 ..< i {
		if _, other := deck.find_layout(w.doc, w.slide_layout.layouts[j]); other != nil && other.kind == l.kind { return 0 }
	}
	return layout_kind_key(l.kind)
}

layout_action :: proc(w: ^Window, id: dagda.Object_Id, actor: deck.Actor) -> bool {
	if !command_available(w, .Layout) { return false }
	for choice, i in w.slide_layout.choices[:w.slide_layout.count] {
		if choice == id {
			if actor == PERSON { select_frame(w, 0, true) }
			return deck.apply_layout_id(w.doc, w.selected, w.slide_layout.layouts[i], actor).changed
		}
	}
	return false
}

layout_menu_sync :: proc(w: ^Window, checks: []dagda.Menu_Check) {
	layout_choices_sync(w)
	s := deck.slide_by_id(w.doc, w.selected)
	for &c in checks { c = {} }
	for i in 0 ..< w.slide_layout.count {
		checks[i] = {id = w.slide_layout.choices[i], checked = s != nil && s.layout_id == w.slide_layout.layouts[i]}
	}
	w.slide_layout.submenus[0] = {item_id = w.slide_layout.open_id, items = w.slide_layout.items[:w.slide_layout.count]}
}

HIDE_SLIDE_LABEL :: "Hide Slide"
ROLE_HIDE_SLIDE :: "slide.hide"

slide_is_hidden :: proc(w: ^Window, slide: deck.Slide_Id) -> bool {
	s := deck.slide_by_id(w.doc, slide)
	return s != nil && s.hidden
}

// slide_toggle_hidden hides a shown slide or shows a hidden one, in one
// undo step. A hidden slide stays in the deck, the rail and the sorter;
// Present skips it and PDF export leaves it out.
slide_toggle_hidden :: proc(w: ^Window, slide: deck.Slide_Id, actor: deck.Actor) -> bool {
	s := deck.slide_by_id(w.doc, slide)
	if s == nil { return false }
	return deck.set_slide_hidden(w.doc, slide, !s.hidden, actor).changed
}
