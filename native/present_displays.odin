// Displays for Present (#26): the list Dagda reports, which one the audience
// window uses, and what a show does when a display comes or goes.
//
// The list is Dagda's (sdlhost.displays), refreshed when the host starts, on
// every display event and when Present starts, never per frame. Under the
// driver's display simulation ({"op":"display-sim"}) it is the simulated
// list, so tests add and unplug displays without touching real ones.
//
// View > Audience Display chooses the display the audience window opens on:
// Automatic (the first display other than the presenter's, preferring one
// that is not primary) or one of the displays listed. The choice lasts for
// the session; when that display is gone, Automatic applies. The presenter
// window opens on the editor's display, or on another display when the
// audience was given that one.
//
// Where a window actually opened is read back from Dagda (window_display):
// a compositor may refuse placement or full screen, and Presenter View shows
// the audience display that was observed, not the one asked for.
//
// When a display is removed during a two-window show and fewer than two
// remain, the audience window closes and the show carries on, on the same
// slide, in the presenter window, which can switch views with P. With two
// or more left, an audience window that lost its display moves to the next
// automatic display. When a display is added to a show that fell back to
// one window, the audience window opens again on it.
package main

import "core:fmt"
import "dagda:dagda"
import "dagda:dagda/sdlhost"

PRESENT_MAX_DISPLAYS :: 8

ROLE_AUDIENCE_DISPLAY_MENU :: "view.audience_display"
ROLE_AUDIENCE_DISPLAY_AUTO :: "view.audience_display.automatic"
ROLE_AUDIENCE_DISPLAY_ITEM :: "view.audience_display.display"
ROLE_PRESENTER_AUDIENCE_DISPLAY :: "presenter.audience_display"
AUDIENCE_DISPLAY_LABEL :: "Audience Display"
AUDIENCE_DISPLAY_AUTO_LABEL :: "Automatic"

// Menu items, checks and view IDs: Automatic, then one per display.
AUDIENCE_DISPLAY_ITEMS :: 1 + PRESENT_MAX_DISPLAYS

Present_Display :: struct {
	id:       sdlhost.Display_Id,
	primary:  bool,
	name_buf: [64]u8,
	name_len: int,
}

Present_Displays :: struct {
	list:        [PRESENT_MAX_DISPLAYS]Present_Display,
	count:       int,
	// Set by present_set_displays (unit tests): keep that list.
	fixed:       bool,
	// View > Audience Display; 0 is Automatic.
	chosen:      sdlhost.Display_Id,
	// Where Dagda observed each show window, 0 when unknown or closed.
	audience_on: sdlhost.Display_Id,
	presenter_on: sdlhost.Display_Id,
	// The display the audience window was asked to use.
	audience_target: sdlhost.Display_Id,
	item_ids:    [AUDIENCE_DISPLAY_ITEMS]dagda.Object_Id,
	items:       [AUDIENCE_DISPLAY_ITEMS]sdlhost.Menu_Item,
	labels:      [PRESENT_MAX_DISPLAYS][96]u8,
	status_buf:  [96]u8,
}

present_display_name :: proc(d: ^Present_Display) -> string {
	return string(d.name_buf[:d.name_len])
}

@(private = "file")
present_displays_fill :: proc(w: ^Window, list: []sdlhost.Display_Info) {
	ds := &w.present.displays
	ds.count = 0
	for info in list {
		if ds.count == PRESENT_MAX_DISPLAYS { break }
		d := &ds.list[ds.count]
		d^ = {id = info.id, primary = info.primary}
		d.name_len = copy(d.name_buf[:], info.name)
		ds.count += 1
	}
}

// present_refresh_displays reads the display list from Dagda.
present_refresh_displays :: proc(w: ^Window) {
	if w.present.displays.fixed {
		return
	}
	list := sdlhost.displays()
	defer sdlhost.displays_destroy(list)
	present_displays_fill(w, list)
}

// present_set_displays replaces the display list for unit tests, which run
// without a host. Later refreshes keep it.
present_set_displays :: proc(w: ^Window, list: []sdlhost.Display_Info) {
	present_displays_fill(w, list)
	w.present.displays.fixed = true
}

// present_display_count is how many displays the last refresh found; with
// none reported (no host yet) it counts the one the editor is on.
present_display_count :: proc(w: ^Window) -> int {
	return max(1, w.present.displays.count)
}

present_display_known :: proc(w: ^Window, id: sdlhost.Display_Id) -> bool {
	if id == 0 { return false }
	ds := &w.present.displays
	for &d in ds.list[:ds.count] {
		if d.id == id { return true }
	}
	return false
}

present_display_label :: proc(w: ^Window, id: sdlhost.Display_Id) -> string {
	ds := &w.present.displays
	for &d in ds.list[:ds.count] {
		if d.id == id { return present_display_name(&d) }
	}
	return ""
}

// present_show_displays chooses the displays for a two-window show:
// the audience gets the chosen display when it is connected, otherwise the
// first display other than editor_on, preferring one that is not primary.
// The presenter stays on editor_on unless the audience took it. ok is false
// when no two distinct displays can be found.
present_show_displays :: proc(w: ^Window, editor_on: sdlhost.Display_Id) -> (audience, presenter: sdlhost.Display_Id, ok: bool) {
	ds := &w.present.displays
	if ds.count < 2 {
		return 0, 0, false
	}
	presenter = editor_on
	if !present_display_known(w, presenter) {
		presenter = ds.list[0].id
		for &d in ds.list[:ds.count] {
			if d.primary { presenter = d.id; break }
		}
	}
	if present_display_known(w, ds.chosen) {
		audience = ds.chosen
	} else {
		for &d in ds.list[:ds.count] {
			if d.id != presenter && !d.primary { audience = d.id; break }
		}
		if audience == 0 {
			for &d in ds.list[:ds.count] {
				if d.id != presenter { audience = d.id; break }
			}
		}
	}
	if audience == presenter {
		presenter = 0
		for &d in ds.list[:ds.count] {
			if d.id != audience { presenter = d.id; break }
		}
	}
	return audience, presenter, audience != 0 && presenter != 0 && audience != presenter
}

// present_note_window_displays records where Dagda observed the show
// windows.
present_note_window_displays :: proc(w: ^Window, session: ^sdlhost.Window_Session) {
	ds := &w.present.displays
	ds.audience_on, ds.presenter_on = 0, 0
	if session == nil { return }
	if w.present.audience_id != 0 {
		ds.audience_on, _ = sdlhost.window_display(session, w.present.audience_id)
	}
	if w.present.presenter_id != 0 {
		ds.presenter_on, _ = sdlhost.window_display(session, w.present.presenter_id)
	}
}

// present_audience_status is Presenter View's line saying where the
// audience window is, as observed.
present_audience_status :: proc(w: ^Window) -> string {
	ds := &w.present.displays
	buf := ds.status_buf[:]
	if !w.present.two_window || w.present.audience_id == 0 {
		return fmt.bprintf(buf, "Audience: this window")
	}
	name := present_display_label(w, ds.audience_on)
	if name == "" {
		return fmt.bprintf(buf, "Audience: display %d", u32(ds.audience_on))
	}
	return fmt.bprintf(buf, "Audience: %s", name)
}

// present_on_display_changed follows Dagda's display events: it refreshes
// the list and keeps a running show on displays that exist.
present_on_display_changed :: proc(w: ^Window, session: ^sdlhost.Window_Session, ev: sdlhost.Display_Event) {
	present_refresh_displays(w)
	// A chosen display that goes keeps its choice for when it returns;
	// until then present_show_displays falls back to Automatic.
	ds := &w.present.displays
	if w.presenting && w.present.show_windows {
		switch ev.kind {
		case .Removed:
			if w.present.two_window {
				present_note_window_displays(w, session)
				if present_display_count(w) < 2 {
					present_handle_display_removed(w)
				} else if ev.display == ds.audience_target || !present_display_known(w, ds.audience_on) || ds.audience_on == ds.presenter_on {
					present_retarget_audience(w, session)
				}
			}
		case .Added:
			if !w.present.two_window && present_display_count(w) >= 2 && present_use_presenter_view(w) && session != nil {
				present_reopen_audience(w, session)
			}
		case .Moved, .Rescaled, .Window_Moved:
			present_note_window_displays(w, session)
		}
	}
	present_rebuild_all(w)
}

// present_retarget_audience moves the audience window to the display the
// show would choose now.
present_retarget_audience :: proc(w: ^Window, session: ^sdlhost.Window_Session) {
	a := w.present.audience
	if a == nil || session == nil { return }
	presenter_on, _ := sdlhost.window_display(session, w.present.presenter_id)
	target, _, ok := present_show_displays(w, presenter_on)
	if !ok { return }
	w.present.displays.audience_target = target
	a.target = target
	if a.rebuild_handle.id != 0 {
		_ = sdlhost.request_fullscreen_on_display(a.rebuild_handle, true, target)
	}
}

// present_rebuild_all asks every window of the show, and the editor, to
// redraw (menus list the displays).
present_rebuild_all :: proc(w: ^Window) {
	if w.rebuild_handle.id != 0 {
		_ = sdlhost.request_rebuild(w.rebuild_handle)
	}
	if w.present.audience != nil && w.present.audience.rebuild_handle.id != 0 {
		_ = sdlhost.request_rebuild(w.present.audience.rebuild_handle)
	}
	if w.present.presenter != nil && w.present.presenter.rebuild_handle.id != 0 {
		_ = sdlhost.request_rebuild(w.present.presenter.rebuild_handle)
	}
}

// present_display_menu_sync lists the displays under View > Audience
// Display and checks the choice.
present_display_menu_sync :: proc(w: ^Window, checks: []dagda.Menu_Check) {
	ds := &w.present.displays
	for &item in ds.items { item = {} }
	for &chk in checks { chk = {} }
	ds.items[0] = {
		info    = {id = ds.item_ids[0], role = ROLE_AUDIENCE_DISPLAY_AUTO},
		text    = AUDIENCE_DISPLAY_AUTO_LABEL,
		enabled = true,
	}
	automatic := !present_display_known(w, ds.chosen)
	checks[0] = {id = ds.item_ids[0], checked = automatic}
	for i in 0 ..< ds.count {
		d := &ds.list[i]
		name := present_display_name(d)
		text := d.primary ? fmt.bprintf(ds.labels[i][:], "%s (primary)", name) : fmt.bprintf(ds.labels[i][:], "%s", name)
		ds.items[1 + i] = {
			info    = {id = ds.item_ids[1 + i], role = ROLE_AUDIENCE_DISPLAY_ITEM},
			text    = text,
			enabled = true,
		}
		checks[1 + i] = {id = ds.item_ids[1 + i], checked = !automatic && d.id == ds.chosen}
	}
	if objs := w.menus.objects; objs != nil {
		objs.submenus[AUDIENCE_SUBMENU_INDEX] = {
			item_id = command_id(w, .Audience_Display)^,
			items   = ds.items[:1 + ds.count],
		}
	}
}

// present_choose_audience_display sets the audience display: 0 is
// Automatic. A running two-window show moves its audience window there.
present_choose_audience_display :: proc(w: ^Window, id: sdlhost.Display_Id) -> bool {
	ds := &w.present.displays
	if ds.chosen == id { return false }
	ds.chosen = id
	if w.presenting && w.present.two_window {
		present_retarget_audience(w, sdlhost.current_window_session())
	}
	return true
}

// present_display_action handles a View > Audience Display item. Which
// display the audience sees is the person's choice: a driver's activation
// changes nothing. handled is false for any other ID.
present_display_action :: proc(w: ^Window, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	if id == 0 { return false, false }
	ds := &w.present.displays
	for item_id, i in ds.item_ids {
		if item_id != id { continue }
		if origin == .Driver { return false, true }
		if i == 0 {
			return present_choose_audience_display(w, 0), true
		}
		if i - 1 >= ds.count { return false, true }
		return present_choose_audience_display(w, ds.list[i - 1].id), true
	}
	return false, false
}
