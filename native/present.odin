// Present mode: the deck shown one slide at a time filling a 16:9 canvas,
// with the editor's menus, toolbar and outline put away.
//
// A presentation starts on the first or selected slide and keeps its own place,
// a slide ID, apart from the editor's selection. Forward past the last slide
// shows an "End of slide show" screen; one more forward press, or Escape,
// exits back to the editor on the slide it ended on. Nothing here edits the
// deck: entering, moving through and leaving a presentation leave the deck's
// revision and undo history as they were.
//
// In borderless full screen the corner control bar and system pointer start
// hidden, appear on pointer motion (App.on_hover / App.pointer_shape) and hide
// again PRESENT_CONTROLS_TIMEOUT_MS after motion stops. If the compositor
// declines or exits full screen, the bar and pointer stay visible in the
// window. Keys navigate regardless of bar visibility.
//
// Slide titles, slide bodies and the "End of slide show" text use Dagda's
// App.label_styles with box = .None so slide text renders without widget boxes
// or borders, sized relative to the 16:9 canvas. Slide shapes and pictures
// render in back-to-front slide order behind and around the text. The end
// screen fills the canvas pure black using a full-screen .Rectangle behind
// centred grey text.
package main

import "base:runtime"
import "core:fmt"
import "core:sync"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"
import sdl "vendor:sdl3"

PRESENT_LABEL :: "Present"
PRESENT_FIRST_LABEL :: "Present from First Slide"
PREVIOUS_LABEL :: "Previous"
NEXT_LABEL :: "Next"
EXIT_LABEL :: "Exit"
END_OF_SHOW_LABEL :: "End of slide show"
END_POSITION_LABEL :: "End"

ROLE_PRESENT_SLIDE :: "present.slide"
ROLE_PRESENT_TITLE :: "present.title"
ROLE_PRESENT_BODY :: "present.body"
ROLE_PRESENT_END_BG :: "present.end_bg"
ROLE_PRESENT_END :: "present.end"
ROLE_PRESENT_POSITION :: "present.position"
ROLE_PRESENT_PREVIOUS :: "present.previous"
ROLE_PRESENT_NEXT :: "present.next"
ROLE_PRESENT_EXIT :: "present.exit"

// The Present button's place among the toolbar's.
TOOLBAR_PRESENT :: 3

// How long the fullscreen control bar stays visible after pointer motion stops.
// Overridable at compile time for acceptance tests; production defaults to 2s.
PRESENT_CONTROLS_TIMEOUT_MS :: #config(VISIDECK_PRESENT_CONTROLS_TIMEOUT_MS, 2000)

// The canvas itself is the 16:9 slide so the host scales it to fill the
// display, with thin bands only when the screen aspect differs from 16:9.
PRESENT_CANVAS_SIZE :: dagda.Size{width = 920, height = 517.5}
PRESENT_SHEET :: dagda.Rect{x = 0, y = 0, width = 920, height = 517.5}
PRESENT_TITLE :: dagda.Rect{x = 48, y = 40, width = 824, height = 88}
PRESENT_BODY :: dagda.Rect{x = 48, y = 152, width = 824, height = 320}
PRESENT_END :: dagda.Rect{x = 48, y = 214, width = 824, height = 88}

// One compact bar tucked into the bottom-right margin below the body.
// All four elements share .Button so Dagda renders them in one text size.
PRESENT_PREVIOUS :: dagda.Rect{x = 534, y = 478, width = 104, height = 30}
PRESENT_POSITION :: dagda.Rect{x = 644, y = 478, width = 108, height = 30}
PRESENT_NEXT :: dagda.Rect{x = 758, y = 478, width = 72, height = 30}
PRESENT_EXIT :: dagda.Rect{x = 836, y = 478, width = 68, height = 30}

// Slide typography in canvas units (scales with the fitted 16:9 canvas).
// Body stays at 24 so bullet wrapping in native/bullets.odin matches.
PRESENT_TITLE_FONT_SIZE :: f32(40)
PRESENT_BODY_FONT_SIZE :: f32(24)
PRESENT_END_FONT_SIZE :: f32(28)

PRESENT_END_COLOR :: dagda.Color{164, 170, 182, 255}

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
	slide:            deck.Slide_Id,
	// True after stepping forward past the last slide ("End of slide show").
	at_end:           bool,
	// The presentation's elements, given IDs with the window's other view
	// elements; see view_ids.
	sheet_id:         dagda.Object_Id,
	title_id:         dagda.Object_Id,
	position_id:      dagda.Object_Id,
	control_ids:      [Present_Control]dagda.Object_Id,
	body_id:          dagda.Object_Id,
	position_buf:     [32]u8,
	bullets:          Bullet_Layout,
	// The window's actual fullscreen state, from App.on_fullscreen.
	fullscreen:       bool,
	// Fullscreen auto-hide control bar state.
	controls_shown:   bool,
	controls_hide_at: i64,
	// Optional monotonic millisecond clock for deterministic unit tests;
	// nil uses sdl.GetTicks().
	clock:            proc() -> i64,
	// Per-ID styles borrowed by sdlhost.App.label_styles; refreshed in
	// present_canvas on every Present rebuild.
	label_styles:     [2]dagda.Label_Style_Entry,
}

// One-shot SDL timer that wakes the host thread when the fullscreen control
// bar timeout expires. Holds only the rebuild handle (never ^Window), and
// never calls SDL_RemoveTimer while holding mu.
Present_Timer :: struct {
	mu:     sync.Mutex,
	handle: sdlhost.Rebuild_Handle,
	id:     sdl.TimerID,
}

present_timer: Present_Timer

present_now_ms :: proc(w: ^Window) -> i64 {
	if w.present.clock != nil {
		return w.present.clock()
	}
	return i64(sdl.GetTicks())
}

present_timer_fired :: proc "c" (_: rawptr, id: sdl.TimerID, _: u32) -> u32 {
	context = runtime.default_context()
	sync.lock(&present_timer.mu)
	handle := present_timer.handle
	if present_timer.id == id {
		present_timer.id = 0
	}
	sync.unlock(&present_timer.mu)
	if handle.id != 0 {
		_ = sdlhost.request_rebuild(handle)
	}
	return 0
}

present_timer_cancel :: proc() {
	sync.lock(&present_timer.mu)
	old := present_timer.id
	present_timer.id = 0
	sync.unlock(&present_timer.mu)
	if old != 0 {
		_ = sdl.RemoveTimer(old)
	}
}

present_timer_arm :: proc(w: ^Window, delay_ms: i64) {
	handle := w.file.handle
	if handle.id == 0 || w.present.clock != nil {
		return
	}
	present_timer_cancel()
	sync.lock(&present_timer.mu)
	present_timer.handle = handle
	sync.unlock(&present_timer.mu)
	wait := u32(max(delay_ms, i64(1)))
	id := sdl.AddTimer(wait, present_timer_fired, nil)
	sync.lock(&present_timer.mu)
	present_timer.id = id
	sync.unlock(&present_timer.mu)
}

present_timer_active :: proc() -> bool {
	sync.lock(&present_timer.mu)
	active := present_timer.id != 0
	sync.unlock(&present_timer.mu)
	return active
}

present_show_controls :: proc(w: ^Window) {
	was_shown := w.present.controls_shown
	w.present.controls_shown = true
	w.present.controls_hide_at = present_now_ms(w) + i64(PRESENT_CONTROLS_TIMEOUT_MS)
	present_timer_arm(w, i64(PRESENT_CONTROLS_TIMEOUT_MS))
	if !was_shown && w.file.handle.id != 0 {
		_ = sdlhost.request_rebuild(w.file.handle)
	}
}

present_controls_visible :: proc(w: ^Window) -> bool {
	if !w.presenting {
		return false
	}
	if !w.present.fullscreen {
		return true
	}
	if !w.present.controls_shown {
		return false
	}
	remaining := w.present.controls_hide_at - present_now_ms(w)
	if remaining <= 0 {
		w.present.controls_shown = false
		return false
	}
	if !present_timer_active() {
		present_timer_arm(w, remaining)
	}
	return true
}

// present_hover is App.on_hover: passive pointer motion in fullscreen reveals
// the corner control bar and resets its auto-hide deadline. Window leave
// reports no target and zero point, so it does not wake the bar.
present_hover :: proc(user_data: rawptr, ev: sdlhost.Hover_Event) {
	w := (^Window)(user_data)
	if !w.presenting || !w.present.fullscreen {
		return
	}
	if !ev.has_target && ev.point == {} {
		return
	}
	present_show_controls(w)
}

// present_pointer_shape is App.pointer_shape: in full-screen Present, hide the
// pointer whenever the corner controls bar is hidden, and restore it on motion
// or after leaving Present (or full screen).
present_pointer_shape :: proc(user_data: rawptr, _: sdlhost.Hover_Event) -> sdlhost.Pointer_Shape {
	w := (^Window)(user_data)
	if w.presenting && w.present.fullscreen && !present_controls_visible(w) {
		return .Hidden
	}
	return .Auto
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
	w.present.at_end = false
	w.present.controls_shown = false
	w.present.controls_hide_at = 0
	w.present.label_styles = {}
	for &style in w.label_styles { style = {} }
	present_timer_cancel()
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
	w.present.at_end = false
	w.present.controls_shown = false
	w.present.controls_hide_at = 0
	w.present.label_styles = {}
	for &style in w.label_styles { style = {} }
	present_timer_cancel()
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
// Entering full screen hides the corner bar until pointer motion; if the
// compositor takes full screen away, the bar stays visible in the window.
present_fullscreen :: proc(user_data: rawptr, fullscreen: bool) -> bool {
	w := (^Window)(user_data)
	w.present.fullscreen = fullscreen
	w.present.controls_shown = false
	w.present.controls_hide_at = 0
	w.present.label_styles = {}
	for &style in w.label_styles { style = {} }
	present_timer_cancel()
	return true
}

// present_jump moves the presentation to the first (to_end = false) or
// last slide.
present_jump :: proc(w: ^Window, to_end: bool) -> bool {
	index, count := present_place(w)
	to := to_end ? count - 1 : 0
	if !w.presenting || count == 0 {
		return false
	}
	if !w.present.at_end && to == index {
		return false
	}
	order, _ := deck.slide_order(w.doc)
	w.present.slide = order[to]
	w.present.at_end = false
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
		return w.present.at_end ? count > 0 : index > 0
	case .Next:
		return count > 0
	case .Exit:
		return true
	}
	return false
}

// present_step moves the presentation one slide back (-1) or forward (+1).
// Forward from the last slide shows the "End of slide show" screen; one more
// forward press exits. Back from the end screen returns to the last slide.
present_step :: proc(w: ^Window, step: int) -> bool {
	if !w.presenting {
		return false
	}
	index, count := present_place(w)
	if count == 0 {
		return false
	}
	order, _ := deck.slide_order(w.doc)
	if w.present.at_end {
		if step > 0 {
			return present_exit(w)
		}
		if step < 0 {
			w.present.at_end = false
			w.present.slide = order[count - 1]
			return true
		}
		return false
	}
	to := index + step
	if to < 0 {
		return false
	}
	if to >= count {
		w.present.at_end = true
		return true
	}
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
	case .Up, .Down, .Delete, .Enter: return false
	}
	return false
}

// present_action handles Previous, Next and Exit. Like the toolbar, the
// presentation is the person's view: a driver's activation changes
// nothing. handled is false for any other ID.
present_action :: proc(w: ^Window, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	if id == w.present.position_id {
		if origin == .Local && w.present.fullscreen && w.present.controls_shown {
			present_show_controls(w)
		}
		return false, true
	}
	for control in Present_Control {
		if id != w.present.control_ids[control] {
			continue
		}
		if origin == .Driver {
			return false, true
		}
		if origin == .Local && w.present.fullscreen && w.present.controls_shown && control != .Exit {
			present_show_controls(w)
		}
		if !present_control_available(w, control) {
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

// present_canvas describes the presentation: a 16:9 canvas filled by the
// slide (or the "End of slide show" screen), plus the compact corner control
// bar when windowed or while pointer motion keeps it visible in full screen.
present_canvas :: proc(w: ^Window) -> dagda.Canvas {
	index, count := present_place(w)
	n := 0
	if w.present.at_end {
		w.present.label_styles = {
			{
				id = w.present.title_id,
				style = {
					box       = .None,
					color     = PRESENT_END_COLOR,
					font_size = PRESENT_END_FONT_SIZE,
					align     = .Center,
					valign    = .Middle,
				},
			},
			{},
		}
		w.shapes.graphics[0] = {id = w.present.sheet_id, fill = {0, 0, 0, 255}}
		w.elements[n] = {
			info   = {id = w.present.sheet_id, role = ROLE_PRESENT_END_BG},
			kind   = .Rectangle,
			bounds = PRESENT_SHEET,
		}
		n += 1
		w.elements[n] = {
			info   = {id = w.present.title_id, role = ROLE_PRESENT_END},
			kind   = .Label,
			text   = END_OF_SHOW_LABEL,
			bounds = PRESENT_END,
		}
		n += 1
	} else {
		w.present.label_styles = {
			{
				id = w.present.title_id,
				style = {
					box       = .None,
					color     = deck.palette(w.doc.theme).title,
					font_size = PRESENT_TITLE_FONT_SIZE,
					align     = .Left,
					valign    = .Middle,
				},
			},
			{
				id = w.present.body_id,
				style = {
					box       = .None,
					color     = deck.palette(w.doc.theme).body,
					font_size = PRESENT_BODY_FONT_SIZE,
					align     = .Left,
					valign    = .Top,
				},
			},
		}
		w.elements[n] = slide_background(w, w.present.sheet_id, ROLE_PRESENT_SLIDE, PRESENT_SHEET)
		n += 1
		first_layer := n
		n += shape_elements(w, w.present.slide, PRESENT_SHEET, w.elements[n:], false)
		s := deck.slide_by_id(w.doc,w.present.slide)
		set_styled(w,0,w.present.title_id,s.title.format,PRESENT_SHEET.width/960)
		title, _ := deck.find_title(w.doc, w.present.slide, deck.ROLE_TITLE)
		w.elements[n] = {info = {id = w.present.title_id, role = ROLE_PRESENT_TITLE}, kind = .Label, text = title.text, bounds = deck.project_box(title.rect, deck.DEFAULT_TITLE_RECT, PRESENT_SHEET, PRESENT_TITLE)}
		n += 1
		body, _ := deck.find_body(w.doc, w.present.slide)
		bounds := deck.project_box(body.rect, deck.DEFAULT_BODY_RECT, PRESENT_SHEET, PRESENT_BODY)
		label := bullet_label(&w.present.bullets, body.text, bounds.width, s.body.format)
		body_format := w.present.bullets.transformed ? w.present.bullets.format : s.body.format
		set_styled(w,1,w.present.body_id, body_format,PRESENT_SHEET.width/960)
		w.elements[n] = {info = {id = w.present.body_id, role = ROLE_PRESENT_BODY}, kind = .Label, text = label, bounds = bounds}
		n += 1
		n = first_layer+finish_layers(w, s, PRESENT_SHEET, w.elements[first_layer:], n-first_layer, w.present.title_id, w.present.body_id, .Present)
	}
	w.label_styles[0] = w.present.label_styles[0]
	w.label_styles[1] = w.present.label_styles[1]
	w.label_styles[2] = {}
	if present_controls_visible(w) {
		position := w.present.at_end ? END_POSITION_LABEL : fmt.bprintf(w.present.position_buf[:], "%d of %d", index + 1, count)
		w.elements[n] = {
			info   = {id = w.present.control_ids[.Previous], role = ROLE_PRESENT_PREVIOUS},
			kind   = .Button,
			text   = PREVIOUS_LABEL,
			bounds = PRESENT_PREVIOUS,
		}
		n += 1
		w.elements[n] = {
			info   = {id = w.present.position_id, role = ROLE_PRESENT_POSITION},
			kind   = .Button,
			text   = position,
			bounds = PRESENT_POSITION,
		}
		n += 1
		w.elements[n] = {
			info   = {id = w.present.control_ids[.Next], role = ROLE_PRESENT_NEXT},
			kind   = .Button,
			text   = NEXT_LABEL,
			bounds = PRESENT_NEXT,
		}
		n += 1
		w.elements[n] = {
			info   = {id = w.present.control_ids[.Exit], role = ROLE_PRESENT_EXIT},
			kind   = .Button,
			text   = EXIT_LABEL,
			bounds = PRESENT_EXIT,
		}
		n += 1
	}
	return {size = PRESENT_CANVAS_SIZE, elements = w.elements[:n]}
}
