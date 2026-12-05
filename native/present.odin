// Present mode: the deck shown one slide at a time in the window's
// content area, with the editor's toolbar and outline put away.
//
// A presentation starts on the first or selected slide and keeps its own place,
// a slide ID, apart from the editor's selection. Previous and Next move
// that place and stop at the first and last slides; Exit ends the
// presentation and the editor is as it was, on the slide that was
// selected. Nothing here edits the deck: entering, moving through and
// leaving a presentation leave the deck's revision and undo history as
// they were.
//
// What is shown is the committed text, read from the deck for every
// frame: the slide's title, and its body as one read-only label. A composition
// that was open in a field when the presentation started is not text yet
// and is not shown.
package main

import "core:fmt"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

PRESENT_LABEL :: "Present"
PRESENT_FIRST_LABEL :: "Present from First Slide"
PREVIOUS_LABEL :: "Previous"
NEXT_LABEL :: "Next"
EXIT_LABEL :: "Exit"

ROLE_PRESENT_SLIDE :: "present.slide"
ROLE_PRESENT_TITLE :: "present.title"
ROLE_PRESENT_BODY :: "present.body"
ROLE_PRESENT_POSITION :: "present.position"
ROLE_PRESENT_PREVIOUS :: "present.previous"
ROLE_PRESENT_NEXT :: "present.next"
ROLE_PRESENT_EXIT :: "present.exit"

// The Present button's place among the toolbar's.
TOOLBAR_PRESENT :: 3

// The 16:9 slide sits above the navigation controls.
PRESENT_SHEET :: dagda.Rect{x = 130, y = 40, width = 920, height = 517.5}
PRESENT_TITLE :: dagda.Rect{x = 178, y = 80, width = 824, height = 88}
PRESENT_BODY :: dagda.Rect{x = 178, y = 192, width = 824, height = 320}
PRESENT_PREVIOUS :: dagda.Rect{x = 130, y = 568, width = 128, height = 36}
PRESENT_NEXT :: dagda.Rect{x = 266, y = 568, width = 128, height = 36}
PRESENT_POSITION :: dagda.Rect{x = 402, y = 568, width = 160, height = 36}
PRESENT_EXIT :: dagda.Rect{x = 922, y = 568, width = 128, height = 36}

Present_Control :: enum {
	Previous,
	Next,
	Exit,
}

// The sheet, the title, the body, the position and the three controls.
PRESENT_ELEMENT_COUNT :: 4 + len(Present_Control)

Presentation :: struct {
	// The slide on screen. It is a slide ID, so it stays with its slide if
	// the order changes while the deck is presented.
	slide:        deck.Slide_Id,
	// The presentation's elements, given IDs with the window's other view
	// elements; see view_ids.
	sheet_id:     dagda.Object_Id,
	title_id:     dagda.Object_Id,
	position_id:  dagda.Object_Id,
	control_ids:  [Present_Control]dagda.Object_Id,
	body_id:      dagda.Object_Id,
	position_buf: [32]u8,
	bullets:      Bullet_Layout,
	// The window's actual fullscreen state, from App.on_fullscreen.
	fullscreen:   bool,
}

present_enter :: proc(w: ^Window, slide: deck.Slide_Id) -> bool {
	if w.presenting {
		return false
	}
	if _, _, found := slide_position(w, slide); !found {
		return false
	}
	w.presenting = true
	w.present.slide = slide
	present_request_fullscreen(w, true)
	return true
}

// present_exit ends the presentation on the slide it was showing: that
// slide becomes the editor's selection, as in other presentation apps.
// Selection is view state, so the deck's revision and history stay as
// they were.
present_exit :: proc(w: ^Window) -> bool {
	if !w.presenting {
		return false
	}
	if _, _, found := slide_position(w, w.present.slide); found {
		w.selected = w.present.slide
	}
	w.presenting = false
	w.present.slide = 0
	present_request_fullscreen(w, false)
	return true
}

// Present asks for borderless fullscreen on the window's current display
// and gives it back on exit. The request is only a request: SDL or the
// compositor may decline it, and a window with no host yet (the unit
// tests) has no handle. The presentation works either way.
present_request_fullscreen :: proc(w: ^Window, on: bool) {
	if w.file.handle.id != 0 {
		_ = sdlhost.request_fullscreen(w.file.handle, on)
	}
}

// present_fullscreen is App.on_fullscreen: the window's actual state.
// If the compositor takes fullscreen away while presenting (a window
// manager key, say), the presentation carries on in the window; Escape
// still ends it.
present_fullscreen :: proc(user_data: rawptr, fullscreen: bool) -> bool {
	w := (^Window)(user_data)
	w.present.fullscreen = fullscreen
	return true
}

// present_jump moves the presentation to the first (to_end = false) or
// last slide.
present_jump :: proc(w: ^Window, to_end: bool) -> bool {
	index, count := present_place(w)
	to := to_end ? count - 1 : 0
	if !w.presenting || count == 0 || to == index {
		return false
	}
	order, _ := deck.slide_order(w.doc)
	w.present.slide = order[to]
	return true
}

// present_place is where the presentation is in the deck now. A slide
// that is gone (the deck was replaced) leaves it on the first slide.
present_place :: proc(w: ^Window) -> (index: int, count: int) {
	found: bool
	index, count, found = slide_position(w, w.present.slide)
	if !found && count > 0 {
		order, _ := deck.slide_order(w.doc)
		w.present.slide = order[0]
		index = 0
	}
	return
}

present_control_available :: proc(w: ^Window, control: Present_Control) -> bool {
	if !w.presenting {
		return false
	}
	index, count := present_place(w)
	switch control {
	case .Previous:
		return index > 0
	case .Next:
		return index < count - 1
	case .Exit:
		return true
	}
	return false
}

// present_step moves the presentation one slide back (-1) or on (+1).
// At the first slide there is no back and at the last no on.
present_step :: proc(w: ^Window, step: int) -> bool {
	index, count := present_place(w)
	to := index + step
	if !w.presenting || to < 0 || to >= count {
		return false
	}
	order, _ := deck.slide_order(w.doc)
	w.present.slide = order[to]
	return true
}

// Dagda offers these keys after its menu, text and IME handlers.
present_key :: proc(user_data: rawptr, key: sdlhost.Key, mods: sdlhost.Key_Mods, repeat: bool) -> bool {
	w := (^Window)(user_data)
	if !w.presenting || mods != {} || repeat {
		return false
	}
	// Dagda offers Space only when no button or field has it, so a focused
	// Previous or Next still activates on Space as any button does.
	switch key {
	case .Left, .PageUp:            return present_step(w, -1)
	case .Right, .PageDown, .Space: return present_step(w, 1)
	case .Home:                     return present_jump(w, false)
	case .End:                      return present_jump(w, true)
	case .Escape:                   return present_exit(w)
	}
	return false
}

// present_action handles Previous, Next and Exit. Like the toolbar, the
// presentation is the person's view: a driver's activation changes
// nothing. handled is false for any other ID.
present_action :: proc(w: ^Window, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	for control in Present_Control {
		if id != w.present.control_ids[control] {
			continue
		}
		if origin == .Driver || !present_control_available(w, control) {
			return false, true
		}
		switch control {
		case .Previous:
			return present_step(w, -1), true
		case .Next:
			return present_step(w, +1), true
		case .Exit:
			return present_exit(w), true
		}
	}
	return false, false
}

// present_canvas describes the presentation: the slide on screen with its
// committed title and body, and the controls under it. The text is
// borrowed from the deck, as the editor's is.
present_canvas :: proc(w: ^Window) -> dagda.Canvas {
	index, count := present_place(w)
	n := 0
	w.elements[n] = {info = {id = w.present.sheet_id, role = ROLE_PRESENT_SLIDE}, kind = .Label, bounds = PRESENT_SHEET}
	n += 1
	title, _ := deck.find_title(w.doc, w.present.slide, deck.ROLE_TITLE)
	w.elements[n] = {info = {id = w.present.title_id, role = ROLE_PRESENT_TITLE}, kind = .Label, text = title.text, bounds = PRESENT_TITLE}
	n += 1
	body, _ := deck.find_body(w.doc, w.present.slide)
	w.elements[n] = {info = {id = w.present.body_id, role = ROLE_PRESENT_BODY}, kind = .Label, text = bullet_label(&w.present.bullets, body.text, PRESENT_BODY.width), bounds = PRESENT_BODY}
	n += 1
	position := fmt.bprintf(w.present.position_buf[:], "%d of %d", index + 1, count)
	w.elements[n] = {info = {id = w.present.position_id, role = ROLE_PRESENT_POSITION}, kind = .Label, text = position, bounds = PRESENT_POSITION}
	n += 1
	labels := [Present_Control]string {
		.Previous = PREVIOUS_LABEL,
		.Next     = NEXT_LABEL,
		.Exit     = EXIT_LABEL,
	}
	roles := [Present_Control]string {
		.Previous = ROLE_PRESENT_PREVIOUS,
		.Next     = ROLE_PRESENT_NEXT,
		.Exit     = ROLE_PRESENT_EXIT,
	}
	bounds := [Present_Control]dagda.Rect {
		.Previous = PRESENT_PREVIOUS,
		.Next     = PRESENT_NEXT,
		.Exit     = PRESENT_EXIT,
	}
	for control in Present_Control {
		w.elements[n] = {
			info   = {id = w.present.control_ids[control], role = roles[control]},
			kind   = present_control_available(w, control) ? .Button : .Label,
			text   = labels[control],
			bounds = bounds[control],
		}
		n += 1
	}
	return {size = WINDOW_SIZE, elements = w.elements[:n]}
}
