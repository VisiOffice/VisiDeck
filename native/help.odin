// Help menu: Getting Started, Keyboard Shortcuts (generated from the live
// menu_shortcuts and key-dispatch tables), Report a Problem, and About
// VisiDeck (with copyable build ID baked in at build time).
package main

import "core:fmt"
import "core:strings"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"
import sdl "vendor:sdl3"

VISIDECK_VERSION :: #config(VISIDECK_VERSION, "0.1.0-alpha")
VISIDECK_COMMIT :: #config(VISIDECK_COMMIT, "dev")
VISIDECK_DAGDA_VERSION :: #config(VISIDECK_DAGDA_VERSION, "dev")

HELP_GETTING_STARTED_URL :: "https://github.com/VisiOffice/VisiDeck#using-visideck"
HELP_REPORT_PROBLEM_URL :: "https://github.com/VisiOffice/VisiDeck/issues/new"

ROLE_HELP_DIALOG_BG :: "help.dialog_bg"
ROLE_HELP_DIALOG_TITLE :: "help.dialog_title"
ROLE_HELP_DIALOG_BODY :: "help.dialog_body"
ROLE_HELP_BUILD_ID :: "help.about_build_id"
ROLE_HELP_COPY :: "help.copy_build_id"
ROLE_HELP_CLOSE :: "help.close"

Help_Dialog :: enum {
	None,
	Shortcuts,
	About,
}

HELP_ID_GETTING_STARTED :: 0
HELP_ID_SHORTCUTS :: 1
HELP_ID_REPORT_PROBLEM :: 2
HELP_ID_ABOUT :: 3
HELP_ID_DIALOG_BG :: 4
HELP_ID_DIALOG_TITLE :: 5
HELP_ID_DIALOG_BODY :: 6
HELP_ID_BUILD_ID :: 7
HELP_ID_COPY :: 8
HELP_ID_CLOSE :: 9
HELP_VIEW_ID_COUNT :: 10

Help_State :: struct {
	view_ids:      [HELP_VIEW_ID_COUNT]dagda.Object_Id,
	dialog:        Help_Dialog,
	copied:        bool,
	open_url:      proc(url: string) -> bool,
	copy_text:     proc(text: string) -> bool,
	shortcuts_buf: [2048]u8,
	build_id_buf:  [256]u8,
}

Present_Action :: enum {
	Prev,
	Next,
	First,
	Last,
	Exit,
}

Present_Key_Binding :: struct {
	key:    sdlhost.Key,
	name:   string,
	action: Present_Action,
	desc:   string,
}

PRESENT_KEY_BINDINGS :: [8]Present_Key_Binding {
	{.Right, "Right", .Next, "Next slide"},
	{.PageDown, "Page Down", .Next, "Next slide"},
	{.Space, "Space", .Next, "Next slide"},
	{.Left, "Left", .Prev, "Previous slide"},
	{.PageUp, "Page Up", .Prev, "Previous slide"},
	{.Home, "Home", .First, "First slide"},
	{.End, "End", .Last, "Last slide"},
	{.Escape, "Esc", .Exit, "Exit presentation"},
}

Sorter_Action :: enum {
	Left,
	Right,
	Up,
	Down,
	First,
	Last,
	Page_Up,
	Page_Down,
	Delete,
	Close,
}

Sorter_Key_Binding :: struct {
	key:    sdlhost.Key,
	name:   string,
	action: Sorter_Action,
	desc:   string,
}

SORTER_KEY_BINDINGS :: [10]Sorter_Key_Binding {
	{.Left, "Left", .Left, "Previous slide"},
	{.Right, "Right", .Right, "Next slide"},
	{.Up, "Up", .Up, "Row above"},
	{.Down, "Down", .Down, "Row below"},
	{.Home, "Home", .First, "First slide"},
	{.End, "End", .Last, "Last slide"},
	{.PageUp, "Page Up", .Page_Up, "Previous page"},
	{.PageDown, "Page Down", .Page_Down, "Next page"},
	{.Delete, "Delete", .Delete, "Delete slide"},
	{.Escape, "Esc", .Close, "Return to editor"},
}

Box_Action :: enum {
	Nudge_Left,
	Nudge_Right,
	Nudge_Up,
	Nudge_Down,
	Delete,
}

Box_Key_Binding :: struct {
	key:        sdlhost.Key,
	name:       string,
	allow_shift: bool,
	action:     Box_Action,
	desc:       string,
}

BOX_KEY_BINDINGS :: [5]Box_Key_Binding {
	{.Left, "Left", true, .Nudge_Left, "Nudge selected box left (Shift: 10x)"},
	{.Right, "Right", true, .Nudge_Right, "Nudge selected box right (Shift: 10x)"},
	{.Up, "Up", true, .Nudge_Up, "Nudge selected box up (Shift: 10x)"},
	{.Down, "Down", true, .Nudge_Down, "Nudge selected box down (Shift: 10x)"},
	{.Delete, "Delete", false, .Delete, "Delete selected shape or text box"},
}

help_id :: proc(w: ^Window, slot: int) -> dagda.Object_Id {
	return w.help.view_ids[slot]
}

help_build_id :: proc(buf: []u8) -> string {
	return fmt.bprintf(
		buf,
		"VisiDeck %s (commit %s, Dagda %s, format v%d)",
		VISIDECK_VERSION,
		VISIDECK_COMMIT,
		VISIDECK_DAGDA_VERSION,
		deck.FORMAT_VERSION,
	)
}

default_open_url :: proc(url: string) -> bool {
	cstr, err := strings.clone_to_cstring(url)
	if err != nil {
		return false
	}
	defer delete(cstr)
	return sdl.OpenURL(cstr)
}

default_copy_text :: proc(text: string) -> bool {
	cstr, err := strings.clone_to_cstring(text)
	if err != nil {
		return false
	}
	defer delete(cstr)
	return sdl.SetClipboardText(cstr)
}

help_open_url :: proc(w: ^Window, url: string) -> bool {
	opener := w.help.open_url != nil ? w.help.open_url : default_open_url
	if opener(url) {
		file_set_message(w, "")
		return true
	}
	buf: [160]u8
	msg := fmt.bprintf(buf[:], "Could not open browser: %s", url)
	file_set_message(w, msg)
	return true
}

help_copy_build_id :: proc(w: ^Window) -> bool {
	id_text := help_build_id(w.help.build_id_buf[:])
	copier := w.help.copy_text != nil ? w.help.copy_text : default_copy_text
	if copier(id_text) {
		w.help.copied = true
		file_set_message(w, "")
		return true
	}
	file_set_message(w, "Could not copy build ID to clipboard.")
	return true
}

standard_shortcut_label :: proc(shortcut: sdlhost.Standard_Shortcut) -> string {
	when ODIN_OS == .Darwin {
		switch shortcut {
		case .None:      return ""
		case .Print:     return "Cmd+P"
		case .Save:      return "Cmd+S"
		case .Find:      return "Cmd+F"
		case .New:       return "Cmd+N"
		case .Open:      return "Cmd+O"
		case .Save_As:   return "Cmd+Shift+S"
		case .Bold:      return "Cmd+B"
		case .Italic:    return "Cmd+I"
		case .Underline: return "Cmd+U"
		case .Undo:      return "Cmd+Z"
		}
	} else {
		switch shortcut {
		case .None:      return ""
		case .Print:     return "Ctrl+P"
		case .Save:      return "Ctrl+S"
		case .Find:      return "Ctrl+F"
		case .New:       return "Ctrl+N"
		case .Open:      return "Ctrl+O"
		case .Save_As:   return "Ctrl+Shift+S"
		case .Bold:      return "Ctrl+B"
		case .Italic:    return "Ctrl+I"
		case .Underline: return "Ctrl+U"
		case .Undo:      return "Ctrl+Z"
		}
	}
	return ""
}

// help_format_shortcuts builds the Keyboard Shortcuts text directly from the
// window's live menu_shortcuts, host text/redo hooks, and real key-dispatch
// tables (BOX_KEY_BINDINGS, PRESENT_KEY_BINDINGS, SORTER_KEY_BINDINGS).
help_format_shortcuts :: proc(w: ^Window, buf: []u8) -> string {
	b := strings.builder_from_bytes(buf)
	app := window_app(w)

	append_line :: proc(b: ^strings.Builder, chord, label: string) {
		strings.write_string(b, "  ")
		strings.write_string(b, chord)
		strings.write_string(b, " — ")
		strings.write_string(b, label)
		strings.write_byte(b, '\n')
	}

	strings.write_string(&b, "Commands:\n")
	for entry in app.menu_shortcuts {
		if entry.shortcut == .None {
			continue
		}
		chord := standard_shortcut_label(entry.shortcut)
		if chord == "" {
			continue
		}
		label := ""
		for cmd in Command {
			if command_id(w, cmd)^ == entry.item_id {
				label = command_label(w, cmd)
				break
			}
		}
		if label != "" {
			append_line(&b, chord, label)
		}
	}
	append_line(&b, standard_shortcut_label(.Undo), command_label(w, .Undo))
	when ODIN_OS == .Darwin {
		if app.on_redo != nil {
			append_line(&b, "Cmd+Shift+Z", command_label(w, .Redo))
		}
		if app.text_edit.enabled {
			append_line(&b, "Cmd+X / Cmd+C / Cmd+V", "Cut / Copy / Paste")
		}
	} else when ODIN_OS == .Windows {
		if app.on_redo != nil {
			append_line(&b, "Ctrl+Y", command_label(w, .Redo))
		}
		if app.text_edit.enabled {
			append_line(&b, "Ctrl+X / Ctrl+C / Ctrl+V", "Cut / Copy / Paste")
		}
	} else {
		if app.on_redo != nil {
			append_line(&b, "Ctrl+Shift+Z", command_label(w, .Redo))
		}
		if app.text_edit.enabled {
			append_line(&b, "Ctrl+X / Ctrl+C / Ctrl+V", "Cut / Copy / Paste")
		}
	}

	strings.write_string(&b, "\nSelected Object:\n")
	for bind in BOX_KEY_BINDINGS {
		append_line(&b, bind.name, bind.desc)
	}

	strings.write_string(&b, "\nPresent:\n")
	for bind in PRESENT_KEY_BINDINGS {
		append_line(&b, bind.name, bind.desc)
	}

	strings.write_string(&b, "\nSlide Sorter:\n")
	for bind in SORTER_KEY_BINDINGS {
		append_line(&b, bind.name, bind.desc)
	}

	return strings.trim_right(strings.to_string(b), "\n")
}

help_command :: proc(w: ^Window, command: Command) -> bool {
	#partial switch command {
	case .Getting_Started:
		return help_open_url(w, HELP_GETTING_STARTED_URL)
	case .Keyboard_Shortcuts:
		w.help.dialog = .Shortcuts
		w.help.copied = false
		return true
	case .Report_Problem:
		return help_open_url(w, HELP_REPORT_PROBLEM_URL)
	case .About:
		w.help.dialog = .About
		w.help.copied = false
		return true
	}
	return false
}

help_action :: proc(w: ^Window, id: dagda.Object_Id) -> (changed: bool, handled: bool) {
	if w.help.dialog == .None {
		return false, false
	}
	if id == help_id(w, HELP_ID_CLOSE) {
		w.help.dialog = .None
		w.help.copied = false
		return true, true
	}
	if w.help.dialog == .About && id == help_id(w, HELP_ID_COPY) {
		return help_copy_build_id(w), true
	}
	return false, false
}

help_key :: proc(w: ^Window, key: sdlhost.Key, mods: sdlhost.Key_Mods) -> bool {
	if w.help.dialog == .None {
		return false
	}
	if key == .Escape && mods == {} {
		w.help.dialog = .None
		w.help.copied = false
		return true
	}
	return false
}

help_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	if w.help.dialog == .None || w.presenting {
		return 0
	}
	vp := w.viewport
	if vp.width <= 0 || vp.height <= 0 { vp = DEFAULT_WINDOW_SIZE }
	pw := min(f32(740), max(f32(280), vp.width - 48))
	ph := min(f32(496), max(f32(260), vp.height - MENU_BAR_HEIGHT - 48))
	px := (vp.width - pw) * 0.5
	py := MENU_BAR_HEIGHT + (vp.height - MENU_BAR_HEIGHT - ph) * 0.5
	panel := dagda.Rect{px, py, pw, ph}
	pad := f32(24)
	cw := pw - 2 * pad
	title_r := dagda.Rect{px + pad, py + 16, cw, 30}
	close_r := dagda.Rect{px + pw - pad - 100, py + ph - 48, 100, 34}
	out[n] = {info = {id = help_id(w, HELP_ID_DIALOG_BG), role = ROLE_HELP_DIALOG_BG}, kind = .Frame, bounds = panel}
	n += 1
	switch w.help.dialog {
	case .None:
		return 0
	case .Shortcuts:
		out[n] = {info = {id = help_id(w, HELP_ID_DIALOG_TITLE), role = ROLE_HELP_DIALOG_TITLE}, kind = .Label, text = "Keyboard Shortcuts", bounds = title_r}
		n += 1
		body := help_format_shortcuts(w, w.help.shortcuts_buf[:])
		out[n] = {info = {id = help_id(w, HELP_ID_DIALOG_BODY), role = ROLE_HELP_DIALOG_BODY}, kind = .Label, text = body, bounds = {px + pad, py + 52, cw, max(64, close_r.y - (py + 60))}}
		n += 1
	case .About:
		out[n] = {info = {id = help_id(w, HELP_ID_DIALOG_TITLE), role = ROLE_HELP_DIALOG_TITLE}, kind = .Label, text = "About VisiDeck", bounds = title_r}
		n += 1
		out[n] = {
			info   = {id = help_id(w, HELP_ID_DIALOG_BODY), role = ROLE_HELP_DIALOG_BODY},
			kind   = .Label,
			text   = "Native slide editor and presentation viewer built on Dagda.\nCopy the build ID below when reporting a problem.",
			bounds = {px + pad, py + 68, cw, 84},
		}
		n += 1
		id_text := help_build_id(w.help.build_id_buf[:])
		out[n] = {info = {id = help_id(w, HELP_ID_BUILD_ID), role = ROLE_HELP_BUILD_ID}, kind = .Label, text = id_text, bounds = {px + pad, py + 164, cw, 44}}
		n += 1
		copy_label := w.help.copied ? "Copied Build ID" : "Copy Build ID"
		out[n] = {info = {id = help_id(w, HELP_ID_COPY), role = ROLE_HELP_COPY}, kind = .Button, text = copy_label, bounds = {px + pad, py + 224, 180, 34}}
		n += 1
	}
	out[n] = {info = {id = help_id(w, HELP_ID_CLOSE), role = ROLE_HELP_CLOSE}, kind = .Button, text = "Close", bounds = close_r}
	n += 1
	return n
}
