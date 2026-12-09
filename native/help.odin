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
HELP_ID_SHORTCUTS_PANEL :: 10
HELP_ID_SHORTCUTS_RIGHT :: 11
HELP_ID_SHORTCUTS_SCROLL :: 12
HELP_VIEW_ID_COUNT :: 13

Help_State :: struct {
	view_ids:      [HELP_VIEW_ID_COUNT]dagda.Object_Id,
	dialog:        Help_Dialog,
	scroll_labels: [2]dagda.Object_Id,
	copied:        bool,
	open_url:      proc(url: string) -> bool,
	copy_text:     proc(text: string) -> bool,
	shortcuts_buf: [3072]u8,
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
		primary :: "Cmd+"
		if app.on_redo != nil {
			append_line(&b, "Cmd+Shift+Z", command_label(w, .Redo))
		}
		if app.text_edit.enabled {
			append_line(&b, "Cmd+X / Cmd+C / Cmd+V", "Cut / Copy / Paste")
			append_line(&b, "Cmd+Shift+V", command_label(w, .Paste_Plain))
			append_line(&b, "Cmd+Alt+C / Cmd+Alt+V", "Copy / Paste Formatting")
		}
		if app.command_palette.enabled {
			append_line(&b, "Cmd+Shift+P / Cmd+/", "Command Palette / Shortcut Sheet")
		}
		if len(app.menu_access_keys) > 0 || len(app.key_tips) > 0 {
			append_line(&b, "Ctrl+F2", "Menu mnemonics & KeyTips")
		}
	} else when ODIN_OS == .Windows {
		primary :: "Ctrl+"
		if app.on_redo != nil {
			append_line(&b, "Ctrl+Y", command_label(w, .Redo))
		}
		if app.text_edit.enabled {
			append_line(&b, "Ctrl+X / Ctrl+C / Ctrl+V", "Cut / Copy / Paste")
			append_line(&b, "Ctrl+Shift+V", command_label(w, .Paste_Plain))
			append_line(&b, "Ctrl+Alt+C / Ctrl+Alt+V", "Copy / Paste Formatting")
		}
		if app.command_palette.enabled {
			append_line(&b, "Ctrl+Shift+P / Ctrl+/", "Command Palette / Shortcut Sheet")
		}
		if len(app.menu_access_keys) > 0 || len(app.key_tips) > 0 {
			append_line(&b, "Alt", "Menu mnemonics & KeyTips")
		}
	} else {
		primary :: "Ctrl+"
		if app.on_redo != nil {
			append_line(&b, "Ctrl+Shift+Z", command_label(w, .Redo))
		}
		if app.text_edit.enabled {
			append_line(&b, "Ctrl+X / Ctrl+C / Ctrl+V", "Cut / Copy / Paste")
			append_line(&b, "Ctrl+Shift+V", command_label(w, .Paste_Plain))
			append_line(&b, "Ctrl+Alt+C / Ctrl+Alt+V", "Copy / Paste Formatting")
		}
		if app.command_palette.enabled {
			append_line(&b, "Ctrl+Shift+P / Ctrl+/", "Command Palette / Shortcut Sheet")
		}
		if len(app.menu_access_keys) > 0 || len(app.key_tips) > 0 {
			append_line(&b, "Alt", "Menu mnemonics & KeyTips")
		}
	}
	append_line(&b, primary + "F / " + primary + "H", "Find / Replace")
	append_line(&b, "F3 / Shift+F3", "Find Next / Previous")
	append_line(&b, primary + "M / " + primary + "D", "Add Slide / Duplicate Slide")
	append_line(&b, primary + "L / E / R; " + primary + "Shift+, / .", "Align / Text Size")
	append_line(&b, primary + "F1", "Collapse / Expand Ribbon")

	strings.write_string(&b, "\nSelected Object:\n")
	for bind in BOX_KEY_BINDINGS {
		append_line(&b, bind.name, bind.desc)
	}
	append_line(&b, "Esc", "End text editing and select box; press again to deselect")
	append_line(&b, "Tab / Shift+Tab", "Cycle slide objects (canvas)")
	append_line(&b, "F6 / Shift+F6", "Cycle editor regions (canvas, notes, selection pane, rail)")
	append_line(&b, "Alt+Up / Alt+Down", "Reorder focused object in Selection Pane")
	append_line(&b, primary + "Enter", "Next text field on slide")
	if app.context_menu_target != nil {
		append_line(&b, "Shift+F10 / Menu", "Context menu (text, object or slide)")
	}

	strings.write_string(&b, "\nPresent:\n")
	for bind in PRESENT_KEY_BINDINGS {
		append_line(&b, bind.name, bind.desc)
	}
	append_line(&b, "F5 / Shift+F5", "Present from First / Current Slide")
	append_line(&b, "B / W; Number, Enter", "Black / white; Jump to slide")
	append_line(&b, "P", "Switch Presenter / Audience View (single display)")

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
	shortcuts := w.help.dialog == .Shortcuts
	panel_id := help_id(w, shortcuts ? HELP_ID_SHORTCUTS_PANEL : HELP_ID_DIALOG_BG)
	panel := dialog_bounds(w, shortcuts ? 840 : 640, shortcuts ? 560 : 238)
	dialog_surface(w, out, {id=panel_id, role=ROLE_HELP_DIALOG_BG}, panel)
	n = 2
	pad := f32(20)
	x, y := panel.x + pad, panel.y + pad
	cw := panel.width - 2*pad
	title := help_id(w, HELP_ID_DIALOG_TITLE)
	body := help_id(w, HELP_ID_DIALOG_BODY)
	close := help_id(w, HELP_ID_CLOSE)
	bh := max(f32(34), w.chrome.button_h)
	footer := panel.y + panel.height - pad - bh
	dialog_element(out, &n, title, ROLE_HELP_DIALOG_TITLE, .Label, shortcuts ? "Keyboard Shortcuts" : "About VisiDeck", {x, y, cw, 32})
	dialog_label(w, out[n-1], w.chrome.control_px * 1.5)
	if shortcuts {
		text := help_format_shortcuts(w, w.help.shortcuts_buf[:])
		split := strings.index(text, "\nPresent:") + 1
		texts := [2]string{text[:split], text[split:]}
		roles := [2]string{ROLE_HELP_DIALOG_BODY, "help.shortcut_navigation"}
		w.help.scroll_labels = {body, help_id(w, HELP_ID_SHORTCUTS_RIGHT)}
		viewport := dagda.Rect{x, y+36, cw, footer-y-44}
		stacked := cw < 560
		col := stacked ? cw : cw/2
		total_height: f32
		for part, i in texts {
			px := dialog_font_size(w, part, col, w.chrome.control_px)
			h := (1+f32(strings.count(part, "\n"))) * (1.35*px+1) + 24
			if !stacked && w.chrome.text_scale <= 1.01 {
				h = min(h, viewport.height)
			}
			r := dagda.Rect{stacked ? 0 : col*f32(i), stacked ? total_height : 0, col, h}
			total_height = stacked ? total_height+h : max(total_height, h)
			dialog_element(out, &n, w.help.scroll_labels[i], roles[i], .Label, part, r)
			dialog_label(w, out[n-1], px, false, .Top)
		}
		w.chrome.scroll_containers[0] = {id=help_id(w, HELP_ID_SHORTCUTS_SCROLL), role="help.shortcut_scroll",
			viewport=viewport, content_size={cw, total_height}, child_ids=w.help.scroll_labels[:]}
	} else {
		dialog_element(out, &n, body, ROLE_HELP_DIALOG_BODY, .Label,
			"Native slide editor and presentation viewer built on Dagda.\nCopy the build ID below when reporting a problem.", {x, y+36, cw, 58})
		dialog_label(w, out[n-1], w.chrome.control_px)
		id := help_id(w, HELP_ID_BUILD_ID)
		text := help_build_id(w.help.build_id_buf[:])
		dialog_element(out, &n, id, ROLE_HELP_BUILD_ID, .Label, text, {x, y+100, cw, 36})
		dialog_label(w, out[n-1], w.chrome.control_px, true)
		copy_id := help_id(w, HELP_ID_COPY)
		dialog_element(out, &n, copy_id, ROLE_HELP_COPY, .Button, w.help.copied ? "Copied Build ID" : "Copy Build ID", {x, footer, min(f32(148), cw*0.48), bh})
		dialog_button(w, out[n-1], false)
	}
	bw := min(f32(100), cw*0.45)
	dialog_element(out, &n, close, ROLE_HELP_CLOSE, .Button, "Close", {x+cw-bw, footer, bw, bh})
	dialog_button(w, out[n-1], true)
	dialog_scope(w, out[:n], close)
	return n
}
