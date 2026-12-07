package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

DEFAULT_KEYMAP :: #load("keymap.json", string)

Navigation :: struct {
	name, label: string,
	key: sdlhost.Key,
	mods: sdlhost.Key_Mods,
}
NAVIGATION :: [?]Navigation{
	{"navigate.left", "Move left", .Left, {}},
	{"navigate.right", "Move right", .Right, {}},
	{"navigate.up", "Move up", .Up, {}},
	{"navigate.down", "Move down", .Down, {}},
	{"object.nudge_left_far", "Nudge left further", .Left, {.Shift}},
	{"object.nudge_right_far", "Nudge right further", .Right, {.Shift}},
	{"object.nudge_up_far", "Nudge up further", .Up, {.Shift}},
	{"object.nudge_down_far", "Nudge down further", .Down, {.Shift}},
	{"navigate.first", "First", .Home, {}},
	{"navigate.last", "Last", .End, {}},
	{"navigate.page_up", "Page up", .PageUp, {}},
	{"navigate.page_down", "Page down", .PageDown, {}},
	{"navigate.advance", "Advance", .Space, {}},
	{"navigate.cancel", "Cancel", .Escape, {}},
	{"selection.delete", "Delete selection", .Delete, {}},
}
Extra_Action :: enum { Next_Object, Previous_Object, Next_Placeholder, Select_All, Go_To_Slide, Black, White, Digit, Jump }
EXTRA_NAMES := [Extra_Action]string{.Next_Object = "object.next", .Previous_Object = "object.previous", .Next_Placeholder = "slide.next_placeholder", .Select_All = "object.select_all", .Go_To_Slide = "slide.go", .Black = "present.black", .White = "present.white", .Digit = "present.digit", .Jump = "present.jump"}
EXTRA_LABELS := [Extra_Action]string{.Next_Object = "Next object", .Previous_Object = "Previous object", .Next_Placeholder = "Next placeholder", .Select_All = "Select all objects", .Go_To_Slide = "Go to Slide", .Black = "Black screen", .White = "White screen", .Digit = "Enter slide number", .Jump = "Go to numbered slide"}

Palette_Storage :: struct {
	modes:      [2]sdlhost.Palette_Mode,
	info:       [len(Command) + len(NAVIGATION) + len(Extra_Action) + len(LAYOUT_PRESETS)]sdlhost.Palette_Action_Info,
	rows:       [deck.MAX_SLIDES]sdlhost.Palette_Row,
	row_labels: [deck.MAX_SLIDES][96]u8,
	row_args:   [deck.MAX_SLIDES][8]u8,
}

Keyboard :: struct {
	actions: [len(Command)+len(NAVIGATION)+len(Extra_Action)+len(LAYOUT_PRESETS)+len(Aux)]dagda.Named_Action,
	controls: [len(Command)+len(TOOLBAR_COMMANDS)+len(LAYOUT_PRESETS)+1+AUX_CONTROLS]sdlhost.Action_Control,
	used: int,
	targets: [OUTLINE_PAGE_SIZE+deck.MAX_LAYERS][24]u8,
	contexts: [3+deck.MAX_SLIDE_SHAPES+OUTLINE_PAGE_SIZE]sdlhost.Key_Context,
	canvas_active: bool,
	tab_claimed: bool,
}

user_keymap_file :: proc() -> string {
	dir, err := os.user_config_dir(context.allocator)
	if err != nil { return "" }
	defer delete(dir)
	return filepath.join({dir, "visideck", "keymap.json"}) or_else ""
}

action_name :: proc(cmd: Command) -> string {
	#partial switch cmd {
	case .Save: return "dagda.save"
	case .Save_As: return "dagda.save_as"
	case .New: return "dagda.new"
	case .Open: return "dagda.open"
	case .Bold: return "dagda.bold"
	case .Italic: return "dagda.italic"
	case .Underline: return "dagda.underline"
	}
	roles := COMMAND_ROLES
	return roles[cmd]
}

canvas_tab_active :: proc(w: ^Window) -> bool {
	if w.presenting || w.sorter.active || dialog_open(w) || w.choosing != .None {
		return false
	}
	if w.format.selection.active || w.thumbs.navigating {
		return false
	}
	if _, focused := sdlhost.current_focus_path(); focused {
		return false
	}
	return w.box.selected != 0 || w.keyboard.canvas_active
}

window_focus_change :: proc(data: rawptr, change: sdlhost.Focus_Change) -> bool {
	w := (^Window)(data)
	if change.entered {
		w.keyboard.canvas_active = false
	}
	return canvas_tab_active(w) != w.keyboard.tab_claimed
}

keyboard_sync :: proc(w: ^Window) {
	k := &w.keyboard
	editor := !w.presenting && w.file.prompt == .None && w.help.dialog == .None && w.choosing == .None
	tab_active := canvas_tab_active(w)
	k.tab_claimed = tab_active
	for cmd in Command {
		i := int(cmd)
		name := action_name(cmd)
		k.actions[i] = {name, command_label(w, cmd), !editor || !command_available(w, cmd)}
		k.controls[i] = {id=command_id(w,cmd)^, action=name}
	}
	idx := len(Command)
	for nav in NAVIGATION {
		k.actions[idx] = {nav.name, nav.label, !w.presenting && !editor && nav.key != .Escape}
		idx += 1
	}
	for op in Extra_Action {
		if (op == .Next_Object || op == .Previous_Object) && !tab_active {
			k.actions[idx] = {}
			idx += 1
			continue
		}
		active: bool
		if op == .Go_To_Slide {
			active = editor
		} else if op < .Black {
			active = editor && !w.sorter.active
		} else {
			active = w.presenting
		}
		k.actions[idx] = {EXTRA_NAMES[op], EXTRA_LABELS[op], !active}
		idx += 1
	}
	n := len(Command)
	for cmd, i in TOOLBAR_COMMANDS {
		k.controls[n] = {id=w.toolbar_ids[i], action=action_name(cmd)}
		n += 1
	}
	k.controls[n] = {id=w.status_notes_id, action=action_name(.Toggle_Notes)}
	n += 1
	for item in w.slide_layout.items {
		k.actions[idx] = {item.info.role, item.text, !editor || !item.enabled}
		k.controls[n] = {id=item.info.id, action=item.info.role}
		idx += 1
		n += 1
	}
	aux_sync(w,n,editor)
	palette_sync_info(w)
	for id, i in w.editable { k.contexts[i] = {id, "text"} }
	_, start, end := outline_page(w)
	for i in 0..<OUTLINE_PAGE_SIZE {
		id: dagda.Object_Id
		if start+i < end {
			s := deck.slide_by_id(w.doc,w.doc.order[start+i])
			id = s.notes.info.id ~ w.thumbs.mask
		}
		k.contexts[len(w.editable)+i] = {id,"thumbnails"}
	}
}

// Cycle the visible object stack in layer order.
cycle_object :: proc(w: ^Window, step: int) -> bool {
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil { return false }
	id := active_box(w)
	if f, _, _ := format_selection(w); f != nil && w.box.selected == 0 { id = f.info.id }
	count := deck.layer_count(s)
	i := deck.layer_index(s, id)
	if i < 0 && step < 0 { i = 0 }
	for _ in 0..<count {
		i = (i+step+count)%count
		next := deck.layer_id(s,i)
		if deck.layer_visible(s,next) {
			select_frame(w, next)
			w.thumbs.navigating = false
			return true
		}
	}
	return false
}

// Move editing focus to the next visible text field on the selected slide:
// title, body, then any live independent text boxes, wrapping back to the first.
next_text_field :: proc(w: ^Window) -> bool {
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil { return false }
	Target :: struct { doc_id, focus_id: dagda.Object_Id }
	targets: [2 + deck.MAX_SLIDE_SHAPES]Target
	count := 0
	if deck.layer_visible(s, s.title.info.id) {
		if h := headline_id(w, s.title.info.id); h != 0 {
			targets[count] = {s.title.info.id, h}
			count += 1
		}
	}
	if deck.layer_visible(s, s.body.info.id) {
		targets[count] = {s.body.info.id, s.body.info.id}
		count += 1
	}
	for &b in s.boxes {
		if b.live && deck.layer_visible(s, b.field.info.id) && count < len(targets) {
			targets[count] = {b.field.info.id, b.field.info.id}
			count += 1
		}
	}
	if count == 0 { return false }
	current: dagda.Object_Id
	if w.format.selection.active {
		if snap, ok := field_snapshot(w, w.format.selection.id); ok && snap.slide == s.id {
			current = snap.object.id
		}
	} else {
		current = w.box.selected
	}
	idx := -1
	for t, i in targets[:count] {
		if t.doc_id == current {
			idx = i
			break
		}
	}
	next := targets[(idx + 1) % count]
	w.box.multi.count, w.box.multi.moving = 0, false
	w.box.selected = next.doc_id
	w.box.ending_edit = 0
	w.thumbs.navigating = false
	w.keyboard.canvas_active = false
	_ = sdlhost.request_text_focus(next.focus_id)
	return true
}

keyboard_action :: proc(data: rawptr, inv: sdlhost.Action_Invocation) -> bool {
	w := (^Window)(data)
	// Present is the person's view. As with its on-screen controls, driver
	// edit actions cannot advance, blank or exit the running show.
	if w.presenting && inv.origin == .Driver { return false }
	for cmd in Command {
		if inv.name == action_name(cmd) {
			return command_run(w, cmd, inv.origin)
		}
	}
	for item in w.slide_layout.items {
		if inv.name == item.info.role { return layout_action(w, item.info.id, action_actor(inv.origin)) }
	}
	for nav in NAVIGATION {
		if inv.name == nav.name {
			return navigation_key(data, nav.key, nav.mods, inv.repeat, inv.origin)
		}
	}
	for op in Extra_Action {
		if inv.name != EXTRA_NAMES[op] { continue }
		switch op {
		case .Select_All:
			if inv.origin != .Local || w.format.selection.active { return false }
			select_objects(w, nil)
			return true
		case .Next_Object, .Previous_Object:
			return cycle_object(w, op == .Previous_Object ? -1 : 1)
		case .Next_Placeholder:
			return next_text_field(w)
		case .Go_To_Slide:
			n, ok := strconv.parse_int(inv.arg)
			if !ok || n < 1 || n > w.doc.count { return false }
			target := w.doc.order[n - 1]
			if w.selected != target {
				w.selected = target
				w.box.selected, w.box.drag = 0, {}
				w.box.multi.count, w.box.multi.moving = 0, false
				w.box.ending_edit = 0
				w.thumbs.navigating = false
				w.keyboard.canvas_active = false
			}
			return true
		case .Black, .White:
			if inv.repeat { return false }
			blank := op == .Black ? Blank_Screen.Black : Blank_Screen.White
			w.present.blank = w.present.blank == blank ? .None : blank
			w.present.number = 0
			return true
		case .Digit:
			digit, ok := strconv.parse_int(inv.arg)
			if inv.repeat || !ok || len(inv.arg) != 1 || digit < 0 || digit > 9 { return false }
			w.present.number = min(deck.MAX_SLIDES+1, 10*w.present.number + digit)
			return true
		case .Jump:
			number := w.present.number
			w.present.number = 0
			if number > 0 && number <= w.doc.count {
				w.present.slide = w.doc.order[number-1]
				w.present.at_end, w.present.blank = false, .None
			}
			return number != 0
		}
	}
	return aux_perform(w,inv)
}

keyboard_status :: proc(_: rawptr, status: sdlhost.Keymap_Status) {
	if !status.ok { fmt.eprintf("VisiDeck keymap %s: %s\n", status.path, status.error.message) }
}

palette_init :: proc(w: ^Window) {
	if w.palette == nil { return }
	w.palette.modes = {
		{prefix = ":", label = "Go to slide: type a slide number or title", action = "slide.go"},
		{prefix = ">", label = "Commands", commands = true},
	}
}

command_disabled_reason :: proc(w: ^Window, cmd: Command) -> string {
	if w.presenting { return "Exit Present first" }
	if w.file.prompt == .Recovery { return "Answer the recovery prompt first" }
	#partial switch cmd {
	case .Save:
		return "Use Save As to choose a file"
	case .Undo:
		return "Nothing to undo"
	case .Redo:
		return "Nothing to redo"
	case .Cut, .Copy:
		return "Select text or an object first"
	case .Paste:
		return "Clipboard is empty"
	case .Paste_Plain:
		return "Focus a text field with text on the clipboard"
	case .Shape_Delete:
		return "Select a shape or text box first"
	case .Duplicate_Box:
		return "Select a text box first"
	case .Add_Slide, .Duplicate:
		return "Deck is full (200 slides)"
	case .Move_Up:
		return "Already at the first slide"
	case .Move_Down:
		return "Already at the last slide"
	case .Delete:
		return "A deck needs at least one slide"
	case .Fill_Slide:
		return "Select a picture first"
	case .Front, .Forward:
		return active_box(w) == 0 ? "Select an object first" : "Already at the front"
	case .Back, .Backward:
		return active_box(w) == 0 ? "Select an object first" : "Already at the back"
	case .Distribute_Horizontal, .Distribute_Vertical:
		return "Select at least three objects"
	case .Align_Left_Edge, .Align_Right_Edge, .Align_Top, .Align_Bottom, .Center_On_Slide, .Middle_On_Slide:
		return "Select an object first"
	case .Bold, .Italic, .Underline, .Align_Left, .Align_Center, .Align_Right, .Smaller_Text, .Larger_Text, .Font_Family, .Point_Size, .Text_Color:
		return "Select text or a text box first"
	case .Bullets, .Increase_Indent, .Decrease_Indent:
		return "Focus the slide body"
	case .Shape_Fill, .Shape_Outline:
		return "Select a shape first"
	}
	return ""
}

palette_sync_info :: proc(w: ^Window) {
	if w.palette == nil { return }
	info := &w.palette.info
	titles := MENU_TITLES
	menus := COMMAND_MENU
	idx := 0
	for cmd in Command {
		info[idx] = {
			name     = action_name(cmd),
			category = titles[menus[cmd]],
			reason   = command_disabled_reason(w, cmd),
		}
		idx += 1
	}
	for nav in NAVIGATION {
		info[idx] = {name = nav.name, category = "Navigation"}
		idx += 1
	}
	for op in Extra_Action {
		cat := "Object"
		reason := ""
		if op == .Next_Placeholder || op == .Go_To_Slide {
			cat = "Slide"
		} else if op >= .Black {
			cat = "Present"
			reason = "Available in Present mode"
		}
		info[idx] = {name = EXTRA_NAMES[op], category = cat, reason = reason}
		idx += 1
	}
	for item in w.slide_layout.items {
		info[idx] = {name = item.info.role, category = "Slide"}
		idx += 1
	}
}

contains_ascii_fold :: proc(haystack, needle: string) -> bool {
	if len(needle) == 0 { return true }
	if len(needle) > len(haystack) { return false }
	fold :: proc(b: u8) -> u8 { return (b >= 'A' && b <= 'Z') ? b + 32 : b }
	for i in 0 ..= len(haystack) - len(needle) {
		match := true
		for j in 0 ..< len(needle) {
			if fold(haystack[i + j]) != fold(needle[j]) {
				match = false
				break
			}
		}
		if match { return true }
	}
	return false
}

utf8_prefix :: proc(s: string, max_bytes: int) -> string {
	if len(s) <= max_bytes { return s }
	n := max_bytes
	for n > 0 && (s[n] & 0xC0) == 0x80 {
		n -= 1
	}
	return s[:n]
}

palette_slide_rows :: proc(data: rawptr, mode: sdlhost.Palette_Mode, query: string) -> []sdlhost.Palette_Row {
	w := (^Window)(data)
	if w.palette == nil || w.doc == nil { return nil }
	p := w.palette
	q := strings.trim_space(query)
	order, count := deck.slide_order(w.doc)
	n := 0
	for slide_id, i in order[:count] {
		s := deck.slide_by_id(w.doc, slide_id)
		if s == nil { continue }
		title := string(s.title.text)
		display := len(title) > 0 ? title : "(Untitled)"
		arg := fmt.bprintf(p.row_args[n][:], "%d", i + 1)
		if len(q) > 0 && !strings.has_prefix(arg, q) && !contains_ascii_fold(display, q) {
			continue
		}
		trimmed := utf8_prefix(display, len(p.row_labels[n]) - 8)
		p.rows[n] = {
			label  = fmt.bprintf(p.row_labels[n][:], "%d  %s", i + 1, trimmed),
			arg    = arg,
			detail = slide_id == w.selected ? "current" : "",
		}
		n += 1
	}
	return p.rows[:n]
}
