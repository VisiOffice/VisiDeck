// Present mode: the deck shown one slide at a time filling a 16:9 canvas,
// with the editor's menus, toolbar and outline put away, plus multi-window
// Presenter View (audience window + presenter window with current slide,
// next slide, speaker notes, elapsed timer and wall clock).
//
// A presentation starts on the first or selected slide and keeps its own place,
// a slide ID, apart from the editor's selection. Forward past the last slide
// shows an "End of slide show" screen; one more forward press, or Escape,
// exits back to the editor on the slide it ended on. Nothing here edits the
// deck: entering, moving through and leaving a presentation leave the deck's
// revision and undo history as they were.
//
// Hidden slides are skipped by Next, Previous, Home and End, and Present from
// First Slide starts on the first shown slide (or straight on the end screen
// when every slide is hidden). Presenting from a hidden slide, or typing its
// number and Enter, still shows it. The position reads the slide's number in
// the whole deck.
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

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"
import sdl "vendor:sdl3"

PRESENT_LABEL :: "Present"
PRESENT_FIRST_LABEL :: "Present from First Slide"
USE_PRESENTER_VIEW_LABEL :: "Use Presenter View"
PREVIOUS_LABEL :: "Previous"
NEXT_LABEL :: "Next"
EXIT_LABEL :: "Exit"
END_OF_SHOW_LABEL :: "End of slide show"
END_OF_PRESENTATION_LABEL :: "End of presentation"
END_POSITION_LABEL :: "End"

ROLE_USE_PRESENTER_VIEW :: "view.use_presenter_view"
ROLE_PRESENT_SWAP_VIEW :: "present.swap_view"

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
TOOLBAR_PRESENT :: 4

// How long the fullscreen control bar stays visible after pointer motion stops.
// Overridable at compile time for acceptance tests; production defaults to 2s.
PRESENT_CONTROLS_TIMEOUT_MS :: #config(VISIDECK_PRESENT_CONTROLS_TIMEOUT_MS, 2000)

// The canvas itself is the 16:9 slide so the host scales it to fill the
// display, with thin bands only when the screen aspect differs from 16:9.
PRESENT_CANVAS_SIZE :: dagda.Size{width = 920, height = 517.5}
PRESENT_SHEET :: dagda.Rect{x = 0, y = 0, width = 920, height = 517.5}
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

PRESENTER_NOTES_MIN_PX :: f32(12)
PRESENTER_NOTES_MAX_PX :: f32(40)
PRESENTER_NOTES_DEFAULT_PX :: f32(18)
PRESENTER_NOTES_STEP_PX :: f32(2)

Present_Control :: enum {
	Previous,
	Next,
	Exit,
}

Present_View :: enum {
	Audience,
	Presenter,
}

Presenter_Control :: enum {
	Previous,
	Next,
	Black,
	End_Show,
	Timer_Pause,
	Timer_Reset,
	Notes_Smaller,
	Notes_Larger,
	Swap_View,
}

// Fixed view IDs for Presenter View elements when hosted inside the editor
// window (single-display swap). In a dedicated presenter window, the window
// uses its own clean ID namespace.
PRES_ID_BG :: 0
PRES_ID_TOPBAR :: 1
PRES_ID_ELAPSED :: 2
PRES_ID_CLOCK :: 3
PRES_ID_POSITION :: 4
PRES_ID_CURRENT_LABEL :: 5
PRES_ID_CURRENT_BORDER :: 6
PRES_ID_CURRENT_SHEET :: 7
PRES_ID_CURRENT_TITLE :: 8
PRES_ID_CURRENT_BODY :: 9
PRES_ID_NEXT_LABEL :: 10
PRES_ID_NEXT_BORDER :: 11
PRES_ID_NEXT_SHEET :: 12
PRES_ID_NEXT_TITLE :: 13
PRES_ID_NEXT_BODY :: 14
PRES_ID_NOTES_CARD :: 15
PRES_ID_NOTES_LABEL :: 16
PRES_ID_NOTES_SCROLL :: 17
PRES_ID_NOTES_TEXT :: 18
PRES_ID_AUDIENCE_DISPLAY :: 19
PRES_ID_CONTROLS_BASE :: 20
PRESENTER_VIEW_ID_COUNT :: PRES_ID_CONTROLS_BASE + len(Presenter_Control)

// The sheet, the title, the body, the position and the three controls.
PRESENT_ELEMENT_COUNT :: 4 + len(Present_Control)

Blank_Screen :: enum {None, Black, White}

Presentation :: struct {
	blank:              Blank_Screen,
	number:             int,
	// The slide on screen. It is a slide ID, so it stays with its slide if
	// the order changes while the deck is presented.
	slide:              deck.Slide_Id,
	// True after stepping forward past the last slide ("End of slide show").
	at_end:             bool,
	// True while the show runs in its own windows (audience and presenter,
	// or the presenter window left when the audience display goes) rather
	// than in the editor window.
	show_windows:       bool,
	// True when both dedicated audience and presenter windows are open.
	two_window:         bool,
	// Active view for single-window mode (or after audience display disconnect).
	view:               Present_View,
	// User preference for "Use Presenter View": nil means auto (enabled when
	// two or more displays are connected).
	use_presenter_pref: Maybe(bool),
	// The displays Dagda reports and the audience display; see
	// present_displays.odin.
	displays:           Present_Displays,
	// Speaker notes text size in Presenter View (clamped 12..40 pt).
	notes_font_px:      f32,
	// Elapsed show timer state.
	timer_running:      bool,
	timer_paused:       bool,
	timer_start_ms:     i64,
	timer_accum_ms:     i64,
	tick_timer:         sdlhost.Timer_Id,
	last_shown_sec:     i64,
	last_shown_min:     int,
	// Dedicated multi-window show handles & state (nil when not in use).
	closing_audience_id: sdlhost.Window_Id,
	closing_presenter_id: sdlhost.Window_Id,
	audience_id:        sdlhost.Window_Id,
	presenter_id:       sdlhost.Window_Id,
	audience:           ^Audience_Window_State,
	presenter:          ^Presenter_Window_State,
	// The presentation's elements, given IDs with the window's other view
	// elements; see view_ids.
	sheet_id:           dagda.Object_Id,
	title_id:           dagda.Object_Id,
	position_id:        dagda.Object_Id,
	control_ids:        [Present_Control]dagda.Object_Id,
	body_id:            dagda.Object_Id,
	presenter_ids:      [PRESENTER_VIEW_ID_COUNT]dagda.Object_Id,
	position_buf:       [32]u8,
	elapsed_buf:        [32]u8,
	clock_buf:          [16]u8,
	notes_scroll_child: [1]dagda.Object_Id,
	bullets:            Bullet_Layout,
	next_bullets:       Bullet_Layout,
	// The window's actual fullscreen state, from App.on_fullscreen.
	fullscreen:         bool,
	// Fullscreen auto-hide control bar state.
	controls_shown:     bool,
	controls_hide_at:   i64,
	hide_timer:         sdlhost.Timer_Id,
	// Optional monotonic millisecond clock for deterministic unit tests;
	// nil uses the host clock.
	clock:              proc() -> i64,
	// Optional local wall clock provider for tests; nil queries SDL time.
	wall_clock_fn:      proc() -> (hour, minute: int, ok: bool),
	// Per-ID styles borrowed by sdlhost.App.label_styles; refreshed in
	// present_canvas on every Present rebuild.
	label_styles:       [2]dagda.Label_Style_Entry,
}

present_destroy :: proc(w: ^Window) {
	present_free_show_windows(w)
	bullet_layout_destroy(&w.present.bullets)
	bullet_layout_destroy(&w.present.next_bullets)
}

present_now_ms :: proc(w: ^Window) -> i64 {
	if w.present.clock != nil { return w.present.clock() }
	return i64(sdlhost.host_now_ms())
}

// present_use_presenter_view reports the effective "Use Presenter View" setting.
// Defaults to true when two or more displays are connected, false on one display,
// unless the person toggled View > Use Presenter View. It reads the display
// list from the last refresh, so menus can ask every frame.
present_use_presenter_view :: proc(w: ^Window) -> bool {
	if pref, explicit := w.present.use_presenter_pref.?; explicit {
		return pref
	}
	return present_display_count(w) >= 2
}

present_toggle_use_presenter_view :: proc(w: ^Window) -> bool {
	w.present.use_presenter_pref = !present_use_presenter_view(w)
	return true
}

present_wall_clock :: proc(w: ^Window) -> (hour, minute: int, ok: bool) {
	if w.present.wall_clock_fn != nil {
		return w.present.wall_clock_fn()
	}
	ticks: sdl.Time
	if !sdl.GetCurrentTime(&ticks) {
		return 0, 0, false
	}
	dt: sdl.DateTime
	if !sdl.TimeToDateTime(ticks, &dt, true) {
		return 0, 0, false
	}
	return int(dt.hour), int(dt.minute), true
}

// --- Show elapsed timer (driven by Dagda's host clock / set_interval) ---

present_timer_start :: proc(w: ^Window) {
	w.present.timer_accum_ms = 0
	w.present.timer_start_ms = present_now_ms(w)
	w.present.timer_paused = false
	w.present.timer_running = true
	w.present.last_shown_sec = -1
	w.present.last_shown_min = -1
}

present_elapsed_ms :: proc(w: ^Window) -> i64 {
	if !w.presenting {
		return 0
	}
	total := w.present.timer_accum_ms
	if w.present.timer_running && !w.present.timer_paused {
		now := present_now_ms(w)
		if now > w.present.timer_start_ms {
			total += now - w.present.timer_start_ms
		}
	}
	return max(i64(0), total)
}

present_timer_toggle_pause :: proc(w: ^Window) -> bool {
	if !w.presenting {
		return false
	}
	if !w.present.timer_paused {
		w.present.timer_accum_ms = present_elapsed_ms(w)
		w.present.timer_paused = true
		w.present.timer_running = false
	} else {
		w.present.timer_start_ms = present_now_ms(w)
		w.present.timer_paused = false
		w.present.timer_running = true
	}
	present_notify_siblings(w)
	return true
}

present_timer_reset :: proc(w: ^Window) -> bool {
	if !w.presenting {
		return false
	}
	w.present.timer_accum_ms = 0
	w.present.timer_start_ms = present_now_ms(w)
	w.present.last_shown_sec = -1
	present_notify_siblings(w)
	return true
}

present_format_elapsed :: proc(ms: i64, buf: []u8) -> string {
	total_sec := max(i64(0), ms / 1000)
	hours := total_sec / 3600
	mins := (total_sec % 3600) / 60
	secs := total_sec % 60
	return fmt.bprintf(buf, "%02d:%02d:%02d", hours, mins, secs)
}

present_format_clock :: proc(hour, minute: int, ok: bool, buf: []u8) -> string {
	if !ok {
		return "--:--"
	}
	return fmt.bprintf(buf, "%02d:%02d", clamp(hour, 0, 23), clamp(minute, 0, 59))
}

present_notes_font_px :: proc(w: ^Window) -> f32 {
	if w.present.notes_font_px < PRESENTER_NOTES_MIN_PX {
		w.present.notes_font_px = PRESENTER_NOTES_DEFAULT_PX
	}
	return clamp(w.present.notes_font_px, PRESENTER_NOTES_MIN_PX, PRESENTER_NOTES_MAX_PX)
}

present_notes_smaller :: proc(w: ^Window) -> bool {
	if !w.presenting { return false }
	cur := present_notes_font_px(w)
	next := max(PRESENTER_NOTES_MIN_PX, cur - PRESENTER_NOTES_STEP_PX)
	if next == cur { return false }
	w.present.notes_font_px = next
	return true
}

present_notes_larger :: proc(w: ^Window) -> bool {
	if !w.presenting { return false }
	cur := present_notes_font_px(w)
	next := min(PRESENTER_NOTES_MAX_PX, cur + PRESENTER_NOTES_STEP_PX)
	if next == cur { return false }
	w.present.notes_font_px = next
	return true
}

// present_tick_check reports whether the presenter display should redraw on
// this 1-second timer tick (at most once a second when elapsed seconds or
// local clock minute changes).
present_tick_check :: proc(w: ^Window) -> bool {
	if !w.presenting {
		return false
	}
	sec := present_elapsed_ms(w) / 1000
	h, m, ok := present_wall_clock(w)
	min_key := ok ? (h * 60 + m) : -2
	changed := sec != w.present.last_shown_sec || min_key != w.present.last_shown_min
	if changed {
		w.present.last_shown_sec = sec
		w.present.last_shown_min = min_key
	}
	return changed
}

present_single_tick_fired :: proc(data: rawptr, id: sdlhost.Timer_Id) -> bool {
	w := (^Window)(data)
	if w.present.tick_timer != id {
		return false
	}
	if !w.presenting || w.present.show_windows || w.present.view != .Presenter {
		sdlhost.cancel_timer(id)
		w.present.tick_timer = 0
		return false
	}
	return present_tick_check(w)
}

present_single_tick_start :: proc(w: ^Window) {
	if w.present.clock != nil || w.present.tick_timer != 0 {
		return
	}
	w.present.tick_timer = sdlhost.set_interval(1000, present_single_tick_fired, w)
}

present_single_tick_stop :: proc(w: ^Window) {
	if w.present.tick_timer != 0 {
		sdlhost.cancel_timer(w.present.tick_timer)
		w.present.tick_timer = 0
	}
}

present_timer_fired :: proc(data: rawptr, id: sdlhost.Timer_Id) -> bool {
	w := (^Window)(data)
	if w.present.hide_timer != id { return false }
	w.present.hide_timer = 0
	w.present.controls_shown = false
	return true
}

present_timer_cancel :: proc(w: ^Window) {
	if w.present.hide_timer != 0 {
		sdlhost.cancel_timer(w.present.hide_timer)
		w.present.hide_timer = 0
	}
}

present_show_controls :: proc(w: ^Window) {
	was_shown := w.present.controls_shown
	w.present.controls_shown = true
	w.present.controls_hide_at = present_now_ms(w) + i64(PRESENT_CONTROLS_TIMEOUT_MS)
	present_timer_cancel(w)
	if w.present.clock == nil {
		w.present.hide_timer = sdlhost.set_timer(PRESENT_CONTROLS_TIMEOUT_MS, present_timer_fired, w)
	}
	if !was_shown && w.file.handle.id != 0 {
		_ = sdlhost.request_rebuild(w.file.handle)
	}
}

present_controls_visible :: proc(w: ^Window) -> bool {
	if !w.presenting || w.present.show_windows || w.present.view != .Audience {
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
	return true
}

// present_hover is App.on_hover: passive pointer motion in fullscreen reveals
// the corner control bar and resets its auto-hide deadline. Window leave
// reports no target and zero point, so it does not wake the bar.
present_hover :: proc(user_data: rawptr, ev: sdlhost.Hover_Event) {
	w := (^Window)(user_data)
	if !w.presenting || w.present.show_windows || w.present.view != .Audience || !w.present.fullscreen {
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
	if w.presenting && !w.present.show_windows && w.present.view == .Audience && w.present.fullscreen && !present_controls_visible(w) {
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
	w.present.blank, w.present.number = .None, 0
	painter_cancel(w)
	find_reset(w)
	format_background_close(w)
	header_footer_close(w)
	stack_dialog_close(w)
	comments_close(w)
	w.presenting = true
	w.keyboard.canvas_active = false
	w.present.slide = slide
	w.present.at_end = false
	w.present.controls_shown = false
	w.present.controls_hide_at = 0
	w.present.label_styles = {}
	if w.present.notes_font_px < PRESENTER_NOTES_MIN_PX {
		w.present.notes_font_px = PRESENTER_NOTES_DEFAULT_PX
	}
	for &style in w.label_styles { style = {} }
	present_timer_cancel(w)
	present_single_tick_stop(w)
	present_timer_start(w)

	present_refresh_displays(w)
	displays := present_display_count(w)
	want_presenter := present_use_presenter_view(w)
	if displays >= 2 && want_presenter {
		if sess := sdlhost.current_window_session(); sess != nil {
			w.present.show_windows = true
			w.present.two_window = true
			w.present.view = .Presenter
			if present_open_two_windows(w, sess) {
				return true
			}
			// Fallback to single-window if opening windows failed.
		} else {
			// Headless unit test without a Window_Session: still record
			// two-window show state so unit tests can exercise it directly.
			w.present.show_windows = true
			w.present.two_window = true
			w.present.view = .Presenter
			return true
		}
	}

	// Single-display mode (or "Use Presenter View" turned off).
	w.present.show_windows = false
	w.present.two_window = false
	if displays < 2 && want_presenter {
		w.present.view = .Presenter
		present_single_tick_start(w)
	} else {
		w.present.view = .Audience
	}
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
	was_in_editor := !w.present.show_windows
	if _, _, found := slide_position(w, w.present.slide); found {
		w.selected = w.present.slide
	}
	w.presenting = false
	w.present.show_windows = false
	w.present.two_window = false
	w.present.view = .Audience
	w.present.slide = 0
	w.present.at_end = false
	w.present.blank = .None
	w.present.number = 0
	w.present.timer_running = false
	w.present.timer_paused = false
	w.present.controls_shown = false
	w.present.controls_hide_at = 0
	w.present.label_styles = {}
	for &style in w.label_styles { style = {} }
	present_timer_cancel(w)
	present_single_tick_stop(w)
	if was_in_editor {
		present_request_fullscreen(w, false)
	} else {
		sess := sdlhost.current_window_session()
		present_close_show_windows(w, sess)
		if sess != nil && w.editor_window_id != 0 {
			_ = sdlhost.focus_window(sess, w.editor_window_id)
		}
		if w.file.handle.id != 0 {
			_ = sdlhost.request_rebuild(w.file.handle)
		}
	}
	return true
}

// present_swap_view switches a single-display show between Audience View and
// Presenter View. No-op when not presenting or while two windows are open.
present_swap_view :: proc(w: ^Window) -> bool {
	if !w.presenting || w.present.two_window {
		return false
	}
	if w.present.view == .Audience {
		w.present.view = .Presenter
		if !w.present.show_windows {
			present_timer_cancel(w)
			present_single_tick_start(w)
		}
	} else {
		w.present.view = .Audience
		if !w.present.show_windows {
			present_single_tick_stop(w)
		}
	}
	w.present.last_shown_sec = -1
	w.present.last_shown_min = -1
	return true
}

// present_handle_display_removed transitions a running two-window show cleanly
// into a single-display show on the remaining window without losing slide
// position, elapsed time, or blank state.
present_handle_display_removed :: proc(w: ^Window) -> bool {
	if !w.presenting || !w.present.two_window {
		return false
	}
	w.present.two_window = false
	w.present.view = .Presenter
	sess := sdlhost.current_window_session()
	if sess != nil && w.present.audience_id != 0 {
		aud_id := w.present.audience_id
		w.present.audience_id = 0
		w.present.closing_audience_id = aud_id
		_ = sdlhost.close_window(sess, aud_id, force = true)
	} else {
		w.present.audience_id = 0
		if w.present.audience != nil {
			audience_window_destroy(w.present.audience)
			w.present.audience = nil
		}
	}
	if sess != nil && w.present.presenter_id != 0 {
		_ = sdlhost.focus_window(sess, w.present.presenter_id)
		if w.present.presenter != nil && w.present.presenter.rebuild_handle.id != 0 {
			_ = sdlhost.request_rebuild(w.present.presenter.rebuild_handle)
		}
	}
	return true
}

present_handle_audience_closed :: proc(w: ^Window, session: ^sdlhost.Window_Session) {
	w.present.audience_id = 0
	if w.present.audience != nil {
		audience_window_destroy(w.present.audience)
		w.present.audience = nil
	}
	if !w.presenting {
		return
	}
	w.present.two_window = false
	w.present.view = .Presenter
	if session != nil && w.present.presenter_id != 0 {
		_ = sdlhost.focus_window(session, w.present.presenter_id)
		if w.present.presenter != nil && w.present.presenter.rebuild_handle.id != 0 {
			_ = sdlhost.request_rebuild(w.present.presenter.rebuild_handle)
		}
	}
}

present_on_window_closed :: proc(w: ^Window, session: ^sdlhost.Window_Session, wid: sdlhost.Window_Id, remaining: int) {
	_ = remaining
	if wid == w.editor_window_id {
		w.editor_window_id = 0
		if w.presenting && w.present.show_windows {
			w.presenting = false
			w.present.two_window = false
			w.present.show_windows = false
			present_close_show_windows(w, session)
		}
		return
	}
	if wid != 0 && wid == w.present.closing_audience_id {
		w.present.closing_audience_id = 0
		if w.present.audience != nil {
			audience_window_destroy(w.present.audience)
			w.present.audience = nil
		}
		return
	}
	if wid != 0 && wid == w.present.closing_presenter_id {
		w.present.closing_presenter_id = 0
		if w.present.presenter != nil {
			presenter_window_destroy(w.present.presenter)
			w.present.presenter = nil
		}
		return
	}
	if wid == w.present.audience_id {
		present_handle_audience_closed(w, session)
		return
	}
	if wid == w.present.presenter_id {
		w.present.presenter_id = 0
		if w.present.presenter != nil {
			presenter_window_destroy(w.present.presenter)
			w.present.presenter = nil
		}
		if w.presenting {
			_ = present_exit(w)
		}
	}
}

present_notify_siblings :: proc(w: ^Window) {
	if !w.presenting || !w.present.show_windows {
		return
	}
	cur := sdlhost.current_window_id()
	if w.present.audience != nil && w.present.audience_id != 0 && w.present.audience_id != cur {
		if w.present.audience.rebuild_handle.id != 0 {
			_ = sdlhost.request_rebuild(w.present.audience.rebuild_handle)
		}
	}
	if w.present.presenter != nil && w.present.presenter_id != 0 && w.present.presenter_id != cur {
		if w.present.presenter.rebuild_handle.id != 0 {
			_ = sdlhost.request_rebuild(w.present.presenter.rebuild_handle)
		}
	}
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
	present_timer_cancel(w)
	return true
}

// present_shown finds the nearest slide a show does not skip, starting at
// index from and moving by step (+1 or -1). found is false past either end.
present_shown :: proc(doc: ^deck.Deck, from, step: int) -> (index: int, found: bool) {
	order, count := deck.slide_order(doc)
	for i := from; i >= 0 && i < count; i += step {
		if s := deck.slide_by_id(doc, order[i]); s != nil && !s.hidden {
			return i, true
		}
	}
	return 0, false
}

// present_first_shown is where Present from First Slide starts: the first
// slide that is not hidden. ok is false when every slide is hidden.
present_first_shown :: proc(doc: ^deck.Deck) -> (slide: deck.Slide_Id, ok: bool) {
	order, _ := deck.slide_order(doc)
	at, found := present_shown(doc, 0, 1)
	if !found {
		return order[0], false
	}
	return order[at], true
}

present_toggle_blank :: proc(w: ^Window, blank: Blank_Screen) -> bool {
	if !w.presenting {
		return false
	}
	w.present.blank = w.present.blank == blank ? .None : blank
	w.present.number = 0
	present_notify_siblings(w)
	return true
}

present_push_digit :: proc(w: ^Window, arg: string) -> bool {
	if !w.presenting {
		return false
	}
	digit, ok := strconv.parse_int(arg)
	if !ok || len(arg) != 1 || digit < 0 || digit > 9 {
		return false
	}
	w.present.number = min(deck.MAX_SLIDES + 1, 10 * w.present.number + digit)
	present_notify_siblings(w)
	return true
}

present_commit_number :: proc(w: ^Window) -> bool {
	if !w.presenting {
		return false
	}
	number := w.present.number
	w.present.number = 0
	if number > 0 && number <= w.doc.count {
		w.present.slide = w.doc.order[number - 1]
		w.present.at_end, w.present.blank = false, .None
	}
	if number != 0 {
		present_notify_siblings(w)
		return true
	}
	return false
}

// present_jump moves the presentation to the first (to_end = false) or
// last shown slide.
present_jump :: proc(w: ^Window, to_end: bool) -> bool {
	index, count := present_place(w)
	if !w.presenting || count == 0 {
		return false
	}
	to, found := present_shown(w.doc, to_end ? count - 1 : 0, to_end ? -1 : 1)
	if !found {
		return false
	}
	if !w.present.at_end && to == index {
		return false
	}
	order, _ := deck.slide_order(w.doc)
	w.present.slide = order[to]
	w.present.at_end = false
	present_notify_siblings(w)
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

// present_next_slide returns the slide Next shows after the current one:
// the next slide that is not hidden. has_next is false when Next ends the
// show.
present_next_slide :: proc(w: ^Window) -> (slide: deck.Slide_Id, has_next: bool) {
	if !w.presenting || w.present.at_end {
		return 0, false
	}
	index, count := present_place(w)
	if count == 0 {
		return 0, false
	}
	to, found := present_shown(w.doc, index + 1, 1)
	if !found {
		return 0, false
	}
	order, _ := deck.slide_order(w.doc)
	return order[to], true
}

present_control_available :: proc(w: ^Window, control: Present_Control) -> bool {
	if !w.presenting {
		return false
	}
	index, count := present_place(w)
	switch control {
	case .Previous:
		_, found := present_shown(w.doc, w.present.at_end ? count - 1 : index - 1, -1)
		return found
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
			last, found := present_shown(w.doc, count - 1, -1)
			if !found {
				return false
			}
			w.present.at_end = false
			w.present.slide = order[last]
			present_notify_siblings(w)
			return true
		}
		return false
	}
	if step == 0 {
		return false
	}
	to, found := present_shown(w.doc, index + step, step > 0 ? 1 : -1)
	if !found {
		if step < 0 {
			return false
		}
		w.present.at_end = true
		present_notify_siblings(w)
		return true
	}
	w.present.slide = order[to]
	present_notify_siblings(w)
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
	for bind in PRESENT_KEY_BINDINGS {
		if bind.key != key {
			continue
		}
		switch bind.action {
		case .Prev:  return present_step(w, -1)
		case .Next:  return present_step(w, 1)
		case .First: return present_jump(w, false)
		case .Last:  return present_jump(w, true)
		case .Exit:  return present_exit(w)
		}
	}
	return false
}

// present_handle_action is the shared show action dispatcher used by the
// editor window (single-display Present), the dedicated audience window, and
// the dedicated presenter window so every show shortcut acts once on both.
present_handle_action :: proc(w: ^Window, inv: sdlhost.Action_Invocation) -> bool {
	if !w.presenting || inv.origin == .Driver {
		return false
	}
	switch inv.name {
	case "navigate.left":
		return !inv.repeat && present_step(w, -1)
	case "navigate.right":
		return !inv.repeat && present_step(w, +1)
	case "navigate.page_up":
		return !inv.repeat && present_step(w, -1)
	case "navigate.page_down":
		return !inv.repeat && present_step(w, +1)
	case "navigate.advance":
		return !inv.repeat && present_step(w, +1)
	case "navigate.first":
		return !inv.repeat && present_jump(w, false)
	case "navigate.last":
		return !inv.repeat && present_jump(w, true)
	case "navigate.cancel":
		return !inv.repeat && present_exit(w)
	case "navigate.confirm":
		return !inv.repeat && present_commit_number(w)
	case "present.black":
		return !inv.repeat && present_toggle_blank(w, .Black)
	case "present.white":
		return !inv.repeat && present_toggle_blank(w, .White)
	case "present.digit":
		return !inv.repeat && present_push_digit(w, inv.arg)
	case "present.jump":
		return present_commit_number(w)
	case ROLE_PRESENT_SWAP_VIEW:
		return !inv.repeat && present_swap_view(w)
	}
	return false
}

// present_action handles Previous, Next and Exit (audience bar) and Presenter
// View controls when hosted in the editor window. Like the toolbar, the
// presentation is the person's view: a driver's activation changes nothing.
// handled is false for any other ID.
present_action :: proc(w: ^Window, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	if w.presenting {
		if l_changed, l_handled := present_link_action(w, &w.links.present, id, origin); l_handled { return l_changed, true }
	}
	if w.presenting && !w.present.show_windows && w.present.view == .Presenter {
		if p_changed, p_handled := presenter_control_action(w, id, w.present.presenter_ids[:], origin); p_handled {
			return p_changed, true
		}
	}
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

// Present_Slide_Target holds the borrowed per-frame buffers filled by
// present_slide_elements. Both Present mode (backed by Window's buffers) and
// PNG export (backed by its own offscreen buffers) draw through the same
// slide-building path without duplicating layout or style logic.
Present_Slide_Target :: struct {
	doc:             ^deck.Deck,
	slide:           deck.Slide_Id,
	sheet_id:        dagda.Object_Id,
	title_id:        dagda.Object_Id,
	body_id:         dagda.Object_Id,
	box_mask:        dagda.Object_Id,
	// Output pixel scale relative to PRESENT_CANVAS_SIZE for sampling cropped
	// pictures (1 for the live Present canvas; out_width/920 for PNG export).
	picture_scale:   f32,
	// Style table slot where independent text boxes begin (THUMB_STYLES_START +
	// 2*OUTLINE_PAGE_SIZE in Window; 2 in standalone export).
	box_style_start: int,
	elements:        []dagda.Canvas_Element,
	graphics:        []sdlhost.Graphic,
	images:          []sdlhost.Image_Source,
	label_styles:    []dagda.Label_Style_Entry,
	styled_texts:    []dagda.Styled_Text_Entry,
	text_families:   []dagda.Text_Family_Entry,
	span_storage:    [][dynamic]dagda.Text_Style_Span,
	// Shape text labels use the shape's ID XOR text_mask, and per-slot
	// paragraph alignments from align_storage. window, when there is one,
	// measures bottom-aligned text.
	text_mask:       dagda.Object_Id,
	align_storage:   [][dynamic]dagda.Text_Paragraph_Align,
	window:          ^Window,
	bullets:         ^Bullet_Layout,
	picture_views:   ^Picture_Views,
	// Preset shape outlines (#53); without a table they draw as rectangles.
	paths:           ^Shape_Paths,
	// Where the slide is drawn; zero means PRESENT_SHEET. Presenter View
	// draws its current and next slides on smaller sheets: fonts and the
	// default placeholder boxes scale with the sheet, and clip keeps every
	// element inside it.
	sheet:           dagda.Rect,
	clip:            bool,
	// Output pixels per canvas unit where the canvas is drawn; zero means
	// one. Title and body labels take Dagda's text insets, which depend on
	// it, back out (present_text_bounds).
	render_scale:    f32,
	// Roles for the slide's own elements; an empty role keeps Present's.
	roles:           Present_Slide_Roles,
	// Set by present_slide_elements: one past the last label style and
	// styled text slot it wrote.
	styles_used:     int,
	// BACKDROP_IDS graphic and image slots, and their first view ID, for
	// the slide's picture background and master and layout art. Without
	// them only the background colour is drawn.
	backdrop_graphics: []sdlhost.Graphic,
	backdrop_images:   []sdlhost.Image_Source,
	backdrop_base:     dagda.Object_Id,
	// The view ID of the slide's first art text label.
	backdrop_text_base: dagda.Object_Id,
	// Where the slide's date and slide number text live for the frame;
	// without it no date, footer or number is drawn. Their view IDs are
	// the last of the backdrop run's.
	footer_texts:      ^Footer_Texts,
	// The date an auto-updating date shows; zero means today.
	today:             deck.Calendar_Date,
	// Where the slide's clickable links go (#24); without it links are
	// drawn but do not open.
	links:             ^Present_Links,
}

Present_Slide_Roles :: struct {
	sheet, title, body, text_box, shape_text, placeholder: string,
}

// present_scale_rect maps a rectangle laid out on PRESENT_SHEET onto sheet.
present_scale_rect :: proc(src: dagda.Rect, sheet: dagda.Rect) -> dagda.Rect {
	sx := sheet.width / PRESENT_SHEET.width
	sy := sheet.height / PRESENT_SHEET.height
	return {
		x      = sheet.x + (src.x - PRESENT_SHEET.x) * sx,
		y      = sheet.y + (src.y - PRESENT_SHEET.y) * sy,
		width  = src.width * sx,
		height = src.height * sy,
	}
}

@(private = "file")
present_set_styled :: proc(target: ^Present_Slide_Target, slot: int, id: dagda.Object_Id, f: deck.Formatting, scale: f32, look: ^deck.Placeholder_Look = nil, length := 0) {
	spans := &target.span_storage[slot]
	clear(spans)
	append_look_span(spans, look, length)
	ink := format_link_color(target.doc, f, target.slide)
	for run in f.runs {
		append(spans, dagda.Text_Style_Span{run.start, run.end, canvas_character(run.style, scale, &target.doc.fonts, ink)})
	}
	present_links_add(target.window, target.links, id, f)
	target.text_families[slot] = {id = id, family = look_family(target.doc, look)}
	target.styled_texts[slot] = {id = id, spans = spans[:], paragraph_aligns = f.aligns[:]}
}

// dagda_label_insets is how far in from its bounds Dagda starts a rich
// label's text, in canvas units, when one canvas unit is render_scale
// output pixels: 16 and 12 output pixels at a scale up to 2, as an editable
// field (text_edit_multiline_layout), and no more beyond.
dagda_label_insets :: proc(render_scale: f32) -> (x, y: f32) {
	s := render_scale > 0 ? render_scale : 1
	text_scale := clamp(s, 0.4, 2)
	return max(16 * text_scale, 10) / s, max(12 * text_scale, 8) / s
}

// last_paragraph_px is the largest text size in the last paragraph of text,
// px where no span sets one.
last_paragraph_px :: proc(text: string, px: f32, spans: []dagda.Text_Style_Span) -> f32 {
	start := strings.last_index_byte(text, '\n') + 1
	largest: f32 = 0
	whole := false
	for span in spans {
		size, ok := dagda.text_style_font_size(span.style)
		if !ok || span.end <= start || span.start >= len(text) { continue }
		largest = max(largest, size)
		if span.start <= start && span.end >= len(text) { whole = true }
	}
	return whole ? largest : max(largest, px)
}

// present_text_bounds places a title's or body's label so its text sits
// where the desktop editor draws it. area is where the editor lays the text
// out (deck.editor_text_area). Text starts at its top left, as an editable
// field does, unless the object, its layout or its master anchors it in the
// middle or at the bottom. The bounds grow by the insets Dagda adds back
// inside a label at target's render scale, so they cancel out.
present_text_bounds :: proc(target: ^Present_Slide_Target, doc: ^deck.Deck, s: ^deck.Slide, id: dagda.Object_Id, area: dagda.Rect, text: string, px: f32, styled: dagda.Styled_Text_Entry, family: string) -> (dagda.Rect, dagda.Label_V_Align) {
	dx, dy := dagda_label_insets(target.render_scale)
	top := area.y
	valign, _ := deck.explicit_text_valign(doc, s, id)
	#partial switch valign {
	case .Middle:
		// Dagda centres the block in the bounds, which share area's centre.
		return {area.x - dx, area.y - dy, area.width + 2 * dx, area.height + 2 * dy}, .Middle
	case .Bottom:
		// From the top of the first line to the foot of the last line's text.
		if m, ok := sdlhost.measure_styled_text(text, px, styled, max_width = area.width, font_family = family); ok && m.line_count > 0 {
			// A line stands 1.35 times its largest text; the last line's
			// is taken from its paragraph's.
			last := last_paragraph_px(text, px, styled.spans)
			block := m.size.height - (math.ceil(last * 1.35) - last)
			top = area.y + max(0, area.height - block)
		} else if block, ok := shape_text_block_height(target.window, text, px, area.width); ok {
			// Outside a frame builder only the window can measure.
			top = area.y + max(0, area.height - block)
		}
	}
	// Dagda pulls a label's text up when the bounds are shorter than a
	// line and its insets; keep them at least that tall.
	height := max(area.y + area.height - top, px * 1.4) + 2 * dy
	return {area.x - dx, top - dy, area.width + 2 * dx, height}, .Top
}

// present_slide_elements builds the 16:9 Present slide into target: theme
// background, shapes, pictures, title, body (with Present bullet wrapping),
// and independent text boxes in document layer order. Empty placeholders emit
// box = .None labels with empty text so they draw nothing, and no Present
// corner controls, blank/end screens, or editor chrome are added.
present_slide_elements :: proc(target: ^Present_Slide_Target) -> (count: int, corrupt_picture: bool) {
	doc := target.doc
	present_links_reset(target.links)
	s := deck.slide_by_id(doc, target.slide)
	if s == nil {
		return 0, false
	}
	sheet := target.sheet.width > 0 ? target.sheet : present_sheet_for(doc)
	// Type keeps its size against the slide's height whatever its shape.
	scale := sheet_wide_width(doc, sheet) / PRESENT_SHEET.width
	clip := target.clip
	slide_roles := Present_Slide_Roles{ROLE_PRESENT_SLIDE, ROLE_PRESENT_TITLE, ROLE_PRESENT_BODY, "present.text_box", "present.shape_text", "present.placeholder"}
	if target.roles.sheet != "" { slide_roles.sheet = target.roles.sheet }
	if target.roles.title != "" { slide_roles.title = target.roles.title }
	if target.roles.body != "" { slide_roles.body = target.roles.body }
	if target.roles.text_box != "" { slide_roles.text_box = target.roles.text_box }
	if target.roles.shape_text != "" { slide_roles.shape_text = target.roles.shape_text }
	if target.roles.placeholder != "" { slide_roles.placeholder = target.roles.placeholder }
	colors := deck.palette(doc.theme)
	emu_scale := sheet_emu_scale(doc, sheet)
	text_scale := sheet_point_scale(doc, sheet)
	pic_scale := target.picture_scale > 0 ? target.picture_scale : f32(1)

	n := 0
	target.graphics[deck.MAX_SLIDE_SHAPES] = {id = target.sheet_id, fill = backdrop_color(doc, s)}
	target.elements[n] = {info = {id = target.sheet_id, role = slide_roles.sheet}, kind = .Rectangle, bounds = sheet}
	n += 1
	// Art text takes the first box styles.
	art_labels := 0
	if deck.slide_has_backdrop(doc, s) {
		labels: []dagda.Label_Style_Entry
		if target.box_style_start < len(target.label_styles) { labels = target.label_styles[target.box_style_start:] }
		drawn, bad := backdrop_elements(doc, s, sheet, {
			graphics = target.backdrop_graphics, images = target.backdrop_images, base = target.backdrop_base,
			views = target.picture_views, pic_scale = pic_scale, clip = clip, paths = target.paths,
			picture_role = "present.background_picture", art_role = "present.background_art",
			labels = labels, labels_used = &art_labels, text_base = target.backdrop_text_base, text_role = "present.background_text",
		}, target.elements[n:])
		n += drawn
		corrupt_picture ||= bad
		// Those slots hold no styled text this frame.
		// Art text names the slide face (content_font.odin), or nothing.
		art_family := content_family("")
		for i in target.box_style_start ..< target.box_style_start + art_labels {
			if i < len(target.styled_texts) { target.styled_texts[i] = {} }
			if i >= len(target.text_families) { continue }
			target.text_families[i] = {}
			if art_family != "" { target.text_families[i] = {id = target.backdrop_text_base + dagda.Object_Id(i - target.box_style_start), family = art_family} }
		}
	}
	// The date, footer and slide number take the next box style slots.
	footers := 0
	footer_at := target.box_style_start + art_labels
	if target.backdrop_base != 0 && footer_at + FOOTER_IDS <= len(target.label_styles) {
		footers = footer_elements(doc, s, sheet, {
			styles = target.label_styles[footer_at:][:FOOTER_IDS],
			families = target.text_families[footer_at:][:FOOTER_IDS],
			base = backdrop_footer_base(target.backdrop_base), clip = clip,
			roles = PRESENT_FOOTER_ROLES, today = target.today, texts = target.footer_texts,
		}, target.elements[n:])
		n += footers
	}

	first_layer := n
	roles := deck.SHAPE_ROLES
	kinds := [deck.Shape_Kind]dagda.Element_Kind{.Rectangle = .Rectangle, .Ellipse = .Ellipse, .Line = .Line, .Picture = .Image}
	for sh, i in s.shapes {
		bounds := deck.slide_bounds(sh.rect, sheet, deck.slide_size_of(doc))
		whole := bounds
		// A turned object is placed whole, not cut to the sheet.
		turned := deck.transformed(sh.transform)
		if clip && !turned { bounds = thumbnail_clip(bounds, sheet) }
		target.elements[n] = {info = {id = sh.id, role = roles[sh.kind]}, kind = kinds[sh.kind], bounds = bounds}
		if !clip { target.elements[n].text = deck.picture_alt_text(sh) } // alt text names it (#28)
		g := sdlhost.Graphic{
			id            = sh.id,
			fill          = deck.resolve_color(doc, s, sh.fill),
			stroke        = deck.resolve_color(doc, s, sh.outline),
			stroke_width  = f32(sh.outline_width) * emu_scale,
			corner_radius = f32(sh.corner_radius) * emu_scale,
			start         = {f32(sh.line_ends & 1), f32((sh.line_ends >> 1) & 1)},
			end           = {f32((sh.line_ends >> 2) & 1), f32((sh.line_ends >> 3) & 1)},
		}
		if deck.is_preset(sh) {
			whole := deck.slide_bounds(sh.rect, sheet, deck.slide_size_of(doc))
			if pb, ok := shape_path(target.paths, sh.id, sh, whole, g.stroke_width, clip ? Maybe(dagda.Rect)(sheet) : nil); ok {
				target.elements[n].kind, target.elements[n].bounds = .Path, pb
				g.corner_radius = 0
			}
		} else if sh.kind == .Line {
			target.elements[n].bounds = line_bounds(bounds, g.stroke_width)
		} else if sh.kind == .Picture {
			pic := deck.picture_by_hash(doc, sh.image)
			size := deck.slide_size_of(doc)
			full, visible := deck.picture_draw_rects(sh, size.x, size.y)
			bounds = deck.slide_bounds(visible, sheet, size)
			if clip && !turned { bounds = thumbnail_clip(bounds, sheet) }
			target.elements[n].bounds = bounds
			source: sdlhost.Image_Source
			was_pending := pic != nil && pic.validation == .Pending
			if pic != nil && pic.validation != .Invalid {
				sample_bounds := dagda.Rect{
					x      = bounds.x * pic_scale,
					y      = bounds.y * pic_scale,
					width  = bounds.width * pic_scale,
					height = bounds.height * pic_scale,
				}
				source = picture_view(target.picture_views, pic, full, visible, sample_bounds, picture_flip(sh))
			}
			if was_pending && pic.validation == .Invalid {
				corrupt_picture = true
			}
			if len(source.bytes) == 0 {
				target.elements[n].kind = .Rectangle
				g.fill = colors.outline
			}
			target.images[i] = source
			g.image_id = source.id
		}
		if turned { target.elements[n].bounds = turn_shape(target.paths, sh.id, sh, whole, target.elements[n].bounds, target.elements[n].kind) }
		target.graphics[i] = g
		n += 1
	}

	// Text inside rectangles and ellipses, ordered above each shape below.
	labels := 0
	box_idx := art_labels + footers
	if target.text_mask != 0 {
		for &sh in s.shapes {
			if !deck.shape_takes_text(sh.kind) || !sh.has_text || len(sh.text.text) == 0 { continue }
			id := sh.id ~ target.text_mask
			at := target.box_style_start + box_idx
			box_idx += 1
			px := max(4, f32(deck.shape_text_points(&sh)) * text_scale)
			area := deck.slide_bounds(deck.shape_text_rect(doc, s, &sh, sh.rect), sheet, deck.slide_size_of(doc))
			if clip { area = thumbnail_clip(area, sheet) }
			text := string(sh.text.text)
			bounds, valign := shape_text_bounds(target.window, area, shape_text_valign(doc, s, &sh), text, px, false)
			if deck.transformed(sh.transform) { bounds = turn_text(target.paths, id, sh.transform, deck.slide_bounds(sh.rect, sheet, deck.slide_size_of(doc)), bounds) }
			target.label_styles[at] = {id = id, style = {box = .None, color = deck.shape_text_color(doc, s, &sh), font_size = px, valign = valign, align = .Center, inset = 0}}
			present_set_styled(target, at, id, sh.text.format, text_scale)
			if at < len(target.align_storage) {
				target.styled_texts[at].paragraph_aligns = shape_text_aligns(sh.text.format, text, &target.align_storage[at])
			}
			target.elements[n] = {info = {id = id, role = slide_roles.shape_text}, kind = .Label, text = text, bounds = bounds}
			n += 1
			labels += 1
		}
	}

	title_look := deck.slide_title_look(doc, s)
	body_look := deck.slide_body_look(doc, s)
	target.label_styles[0] = {
		id = target.title_id,
		style = {
			box       = .None,
			color     = title_look.color,
			font_size = PRESENT_TITLE_FONT_SIZE * scale * title_look.scale,
			align     = .Left,
			valign    = .Top,
		},
	}
	present_set_styled(target, 0, target.title_id, deck.title_field(s).format, text_scale, &title_look, len(deck.title_field(s).text))
	title_area := deck.editor_text_area(deck.title_field(s).rect, sheet, deck.slide_size_of(doc))
	title_bounds: dagda.Rect
	title_bounds, target.label_styles[0].style.valign = present_text_bounds(target, doc, s, deck.title_field(s).info.id, title_area, string(deck.title_field(s).text), target.label_styles[0].style.font_size.? or_else 0, target.styled_texts[0], look_family(doc, &title_look))
	if clip { title_bounds = thumbnail_clip(title_bounds, sheet) }
	target.elements[n] = {info = {id = target.title_id, role = slide_roles.title}, kind = .Label, text = string(deck.title_field(s).text), bounds = title_bounds}
	n += 1

	body_area := deck.editor_text_area(deck.body_field(s).rect, sheet, deck.slide_size_of(doc))
	// Bullets wrap as they do at full size; the label scales with the sheet.
	// bullet_label takes the width of a label with Dagda's 16-unit insets.
	body_label := bullet_label(target.bullets, string(deck.body_field(s).text), body_area.width / scale + 32, deck.body_field(s).format)
	body_format := target.bullets.transformed ? target.bullets.format : deck.body_field(s).format
	target.label_styles[1] = {
		id = target.body_id,
		style = {
			box       = .None,
			color     = body_look.color,
			font_size = PRESENT_BODY_FONT_SIZE * scale * body_look.scale,
			align     = .Left,
			valign    = .Top,
		},
	}
	present_set_styled(target, 1, target.body_id, body_format, text_scale, &body_look, len(body_label))
	body_bounds: dagda.Rect
	body_bounds, target.label_styles[1].style.valign = present_text_bounds(target, doc, s, deck.body_field(s).info.id, body_area, body_label, target.label_styles[1].style.font_size.? or_else 0, target.styled_texts[1], look_family(doc, &body_look))
	if clip { body_bounds = thumbnail_clip(body_bounds, sheet) }
	target.elements[n] = {info = {id = target.body_id, role = slide_roles.body}, kind = .Label, text = body_label, bounds = body_bounds}
	n += 1

	it := 0
	for t in deck.next_free_text(doc, s, &it) {
		f := t.field
		id := f.info.id ~ target.box_mask
		bounds := deck.slide_bounds(f.rect, sheet, deck.slide_size_of(doc))
		if clip { bounds = thumbnail_clip(bounds, sheet) }
		at := target.box_style_start + box_idx
		box_idx += 1
		look := deck.Placeholder_Look{color = colors.body, scale = 1}
		if t.placeholder != nil { look = deck.placeholder_look(doc, s, t.placeholder.kind, t.placeholder.index) }
		target.label_styles[at] = {
			id = id,
			style = {
				box       = .None,
				color     = look.color,
				font_size = max(4, (f32(t.default_size) / 100.0) * text_scale * (t.placeholder != nil ? 1 : look.scale)),
				valign    = .Top,
				align     = .Left,
			},
		}
		bounds, target.label_styles[at].style.valign = place_text(target.window, doc, s, f.info.id, bounds, string(f.text), target.label_styles[at].style.font_size.? or_else 0, .Top)
		if t.box != nil && deck.transformed(t.box.transform) { bounds = turn_text(target.paths, id, t.box.transform, deck.slide_bounds(f.rect, sheet, deck.slide_size_of(doc)), bounds) }
		present_set_styled(target, at, id, f.format, text_scale, &look, len(f.text))
		target.elements[n] = {info = {id = id, role = t.box != nil ? slide_roles.text_box : slide_roles.placeholder}, kind = .Label, text = string(f.text), bounds = bounds}
		n += 1
	}

	ordered: [deck.MAX_LAYERS + deck.MAX_SLIDE_SHAPES]dagda.Canvas_Element
	k := 0
	for i in 0 ..< deck.layer_count(s) {
		id := deck.layer_id(s, i)
		if !deck.layer_shown(s, id) {
			continue
		}
		view_id := id
		if id == deck.title_field(s).info.id {
			view_id = target.title_id
		} else if id == deck.body_field(s).info.id {
			view_id = target.body_id
		} else if target.box_mask != 0 && deck.is_free_text(s, id) {
			view_id = id ~ target.box_mask
		}
		for e in target.elements[first_layer:n] {
			if e.info.id == view_id {
				ordered[k] = e
				k += 1
				break
			}
		}
		if labels > 0 && view_id == id && id != deck.title_field(s).info.id && id != deck.body_field(s).info.id && !deck.is_free_text(s, id) {
			for e in target.elements[first_layer:n] {
				if e.info.id == id ~ target.text_mask && e.kind == .Label {
					ordered[k] = e
					k += 1
					labels -= 1
					break
				}
			}
		}
	}
	copy(target.elements[first_layer:], ordered[:k])
	target.styles_used = target.box_style_start + box_idx
	return first_layer + k, corrupt_picture
}


// build_audience_canvas describes what the audience sees into target's
// buffers: a 16:9 canvas filled by the slide (or the blank or "End of slide
// show" screen), plus the compact corner control bar when show_controls.
// target names the buffers, element IDs and masks; its slide is the show's.
// Present in the editor window and the dedicated audience window both draw
// through it, so they show the same thing.
build_audience_canvas :: proc(
	w: ^Window,
	target: ^Present_Slide_Target,
	position_id: dagda.Object_Id,
	control_ids: [Present_Control]dagda.Object_Id,
	position_buf: []u8,
	show_controls: bool,
) -> dagda.Canvas {
	index, count := present_place(w)
	if w.present.blank != .None {
		color: dagda.Color = w.present.blank == .White ? {255,255,255,255} : {0,0,0,255}
		target.graphics[0] = {id=target.sheet_id, fill=color}
		target.elements[0] = {info={id=target.sheet_id, role="present.blank"}, kind=.Rectangle, bounds=present_sheet_for(w.doc)}
		return {size=present_canvas_size(w.doc), elements=target.elements[:1]}
	}
	n := 0
	if w.present.at_end {
		target.label_styles[0] = {
			id = target.title_id,
			style = {
				box       = .None,
				color     = PRESENT_END_COLOR,
				font_size = PRESENT_END_FONT_SIZE,
				align     = .Center,
				valign    = .Middle,
			},
		}
		target.label_styles[1] = {}
		target.graphics[0] = {id = target.sheet_id, fill = {0, 0, 0, 255}}
		target.elements[n] = {
			info   = {id = target.sheet_id, role = ROLE_PRESENT_END_BG},
			kind   = .Rectangle,
			bounds = present_sheet_for(w.doc),
		}
		n += 1
		target.elements[n] = {
			info   = {id = target.title_id, role = ROLE_PRESENT_END},
			kind   = .Label,
			text   = END_OF_SHOW_LABEL,
			bounds = present_scale_rect(PRESENT_END, present_sheet_for(w.doc)),
		}
		n += 1
	} else {
		target.doc = w.doc
		target.slide = w.present.slide
		// The host fits this canvas to the window it draws in.
		if vp, ok := sdlhost.current_viewport(); ok && target.render_scale == 0 {
			target.render_scale = dagda.canvas_transform(present_canvas_size(w.doc), vp).scale
		}
		corrupt: bool
		n, corrupt = present_slide_elements(target)
		if corrupt {
			file_set_message(w, CORRUPT_PICTURE_MESSAGE)
		}
	}
	if show_controls && w.present.number == 0 {
		position := w.present.at_end ? END_POSITION_LABEL : fmt.bprintf(position_buf, "%d of %d", index + 1, count)
		target.elements[n] = {
			info   = {id = control_ids[.Previous], role = ROLE_PRESENT_PREVIOUS},
			kind   = .Button,
			text   = PREVIOUS_LABEL,
			bounds = present_shift(w.doc, PRESENT_PREVIOUS),
		}
		n += 1
		target.elements[n] = {
			info   = {id = position_id, role = ROLE_PRESENT_POSITION},
			kind   = .Button,
			text   = position,
			bounds = present_shift(w.doc, PRESENT_POSITION),
		}
		n += 1
		target.elements[n] = {
			info   = {id = control_ids[.Next], role = ROLE_PRESENT_NEXT},
			kind   = .Button,
			text   = NEXT_LABEL,
			bounds = present_shift(w.doc, PRESENT_NEXT),
		}
		n += 1
		target.elements[n] = {
			info   = {id = control_ids[.Exit], role = ROLE_PRESENT_EXIT},
			kind   = .Button,
			text   = EXIT_LABEL,
			bounds = present_shift(w.doc, PRESENT_EXIT),
		}
		n += 1
	}
	return {size = present_canvas_size(w.doc), elements = target.elements[:n]}
}

// present_canvas describes the presentation inside the editor window: the
// audience view (the default on one display) or Presenter View after P.
present_canvas :: proc(w: ^Window) -> dagda.Canvas {
	if w.present.view == .Presenter {
		return presenter_canvas_in_editor(w)
	}
	target := Present_Slide_Target{
		sheet_id        = w.present.sheet_id,
		title_id        = w.present.title_id,
		body_id         = w.present.body_id,
		box_mask        = w.thumbs.mask,
		text_mask       = w.shape_text.mask,
		align_storage   = w.shape_text.aligns[:],
		window          = w,
		picture_scale   = 1,
		box_style_start = THUMB_STYLES_START + 2 * OUTLINE_PAGE_SIZE,
		elements        = w.elements,
		graphics        = w.shapes.graphics,
		images          = w.shapes.images,
		label_styles    = w.label_styles,
		styled_texts    = w.format.styled,
		text_families   = w.format.families,
		span_storage    = w.span_storage[:],
		bullets         = &w.present.bullets,
		picture_views   = w.shapes.picture_views,
		paths           = &w.shape_paths,
		links           = &w.links.present,
	}
	target.backdrop_graphics, target.backdrop_images, target.backdrop_base = backdrop_slot(w, 0)
	if target.backdrop_base != 0 { target.backdrop_text_base = w.backdrop_base + BACKDROP_TEXT_OFFSET }
	target.footer_texts = &w.footer_texts[0]
	canvas := build_audience_canvas(w, &target, w.present.position_id, w.present.control_ids, w.present.position_buf[:], present_controls_visible(w))
	if w.present.blank == .None {
		w.present.label_styles[0] = w.label_styles[0]
		w.present.label_styles[1] = w.label_styles[1]
		w.label_styles[2] = {}
	}
	return canvas
}

// Show_Canvas_Target is a set of per-window buffers that Presenter View
// fills from the front: its own chrome and two slides drawn by
// present_slide_elements, each slide in its own run of slots.
Show_Canvas_Target :: struct {
	window:        ^Window,
	elements:      []dagda.Canvas_Element,
	graphics:      []sdlhost.Graphic,
	images:        []sdlhost.Image_Source,
	label_styles:  []dagda.Label_Style_Entry,
	styled:        []dagda.Styled_Text_Entry,
	families:      []sdlhost.Text_Family_Entry,
	span_storage:  [][dynamic]dagda.Text_Style_Span,
	aligns:        [][dynamic]dagda.Text_Paragraph_Align,
	picture_views: ^Picture_Views,
	paths:         ^Shape_Paths,
	bullets:       ^Bullet_Layout,
	box_mask:      dagda.Object_Id,
	text_mask:     dagda.Object_Id,
	elem_used:     int,
	gfx_used:      int,
	// Slides drawn so far, each with its own run of backdrop view IDs
	// and its own footer_texts.
	slides_used:   int,
	footer_texts:  []Footer_Texts,
	style_used:    int,
	styled_used:   int,
}

// show_render_slide draws slide onto sheet through present_slide_elements,
// clipped to the sheet, in the next free slots of t. It draws nothing when
// t has no room for a whole slide.
show_render_slide :: proc(
	t: ^Show_Canvas_Target,
	slide: deck.Slide_Id,
	sheet: dagda.Rect,
	sheet_id, title_id, body_id: dagda.Object_Id,
	roles: Present_Slide_Roles,
	bullets: ^Bullet_Layout,
) {
	w := t.window
	s := deck.slide_by_id(w.doc, slide)
	if s == nil {
		return
	}
	// The slots one slide can take: its layers (and each shape's text) as
	// elements and styles, and one graphic per shape plus the sheet.
	need_elements := SHOW_SLIDE_ELEMENTS
	need_styles := SHOW_SLIDE_STYLES
	need_graphics := SHOW_SLIDE_GRAPHICS
	if t.elem_used + need_elements > len(t.elements) ||
	   t.gfx_used + need_graphics > len(t.graphics) ||
	   t.gfx_used + need_graphics > len(t.images) ||
	   t.style_used + need_styles > len(t.label_styles) ||
	   t.styled_used + need_styles > len(t.styled) ||
	   t.styled_used + need_styles > len(t.families) ||
	   t.styled_used + need_styles > len(t.span_storage) {
		return
	}
	aligns: [][dynamic]dagda.Text_Paragraph_Align
	if t.styled_used < len(t.aligns) {
		aligns = t.aligns[t.styled_used:]
	}
	target := Present_Slide_Target{
		doc             = w.doc,
		slide           = slide,
		sheet_id        = sheet_id,
		title_id        = title_id,
		body_id         = body_id,
		box_mask        = t.box_mask,
		text_mask       = t.text_mask,
		align_storage   = aligns,
		window          = w,
		picture_scale   = 1,
		box_style_start = 2,
		elements        = t.elements[t.elem_used:],
		graphics        = t.graphics[t.gfx_used:t.gfx_used + deck.MAX_SLIDE_SHAPES + 1],
		images          = t.images[t.gfx_used:t.gfx_used + deck.MAX_SLIDE_SHAPES],
		backdrop_graphics = t.graphics[t.gfx_used + deck.MAX_SLIDE_SHAPES + 1:][:BACKDROP_IDS],
		backdrop_images   = t.images[t.gfx_used + deck.MAX_SLIDE_SHAPES + 1:][:BACKDROP_IDS],
		backdrop_base     = w.backdrop_base + dagda.Object_Id(t.slides_used * BACKDROP_IDS),
		backdrop_text_base = w.backdrop_base + BACKDROP_TEXT_OFFSET + dagda.Object_Id(min(t.slides_used, 2) * BACKDROP_ART_CAP),
		footer_texts      = t.slides_used < len(t.footer_texts) ? &t.footer_texts[t.slides_used] : nil,
		label_styles    = t.label_styles[t.style_used:],
		styled_texts    = t.styled[t.styled_used:],
		text_families   = t.families[t.styled_used:],
		span_storage    = t.span_storage[t.styled_used:],
		bullets         = bullets,
		picture_views   = t.picture_views,
		paths           = t.paths,
		sheet           = sheet,
		clip            = true,
		roles           = roles,
	}
	n, corrupt := present_slide_elements(&target)
	if corrupt {
		file_set_message(w, CORRUPT_PICTURE_MESSAGE)
	}
	t.elem_used += n
	t.gfx_used += need_graphics
	t.slides_used += 1
	t.style_used += target.styles_used
	t.styled_used += target.styles_used
}
