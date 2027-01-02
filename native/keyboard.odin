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
	{"navigate.confirm", "Confirm", .Enter, {}},
	{"navigate.cancel", "Cancel", .Escape, {}},
	{"selection.delete", "Delete selection", .Delete, {}},
}
Extra_Action :: enum { Copy_Format, Paste_Format, Find_Next, Find_Previous, Find_Close, Find_Replace_Current, Next_Object, Previous_Object, Next_Placeholder, Edit_Text, Change_Picture, Save_As_Picture, Select_All, Select_Objects, Next_Region, Previous_Region, Selection_Pane_Up, Selection_Pane_Down, Selection_Pane_Toggle, Selection_Pane_Range, Selection_Pane_Hide, Selection_Pane_Lock, Selection_Pane_Show_All, Selection_Pane_Hide_All, Selection_Pane_Rename, Selection_Pane_Rename_Keep, Selection_Pane_Rename_Cancel, Go_To_Slide, Black, White, Digit, Jump, Swap_Presenter_View }
EXTRA_NAMES := [Extra_Action]string{
	.Copy_Format           = "edit.copy_format",
	.Paste_Format          = "edit.paste_format",
	.Find_Next             = "edit.find_next",
	.Find_Previous         = "edit.find_previous",
	.Find_Close            = "edit.find_close",
	.Find_Replace_Current  = "edit.find_replace_current",
	.Next_Object           = "object.next",
	.Previous_Object       = "object.previous",
	.Next_Placeholder      = "slide.next_placeholder",
	.Edit_Text             = "object.edit_text",
	.Change_Picture        = "picture.change",
	.Save_As_Picture       = "picture.save_as",
	.Select_All            = "object.select_all",
	.Select_Objects        = "object.select_objects",
	.Next_Region           = "region.next",
	.Previous_Region       = "region.previous",
	.Selection_Pane_Up     = "selection_pane.move_up",
	.Selection_Pane_Down   = "selection_pane.move_down",
	.Selection_Pane_Toggle = "selection_pane.toggle_select",
	.Selection_Pane_Range  = "selection_pane.range_select",
	.Selection_Pane_Hide   = "selection_pane.toggle_hidden",
	.Selection_Pane_Lock   = "selection_pane.toggle_locked",
	.Selection_Pane_Show_All = "selection_pane.show_all",
	.Selection_Pane_Hide_All = "selection_pane.hide_all",
	.Selection_Pane_Rename = "selection_pane.rename",
	.Selection_Pane_Rename_Keep = "selection_pane.rename_keep",
	.Selection_Pane_Rename_Cancel = "selection_pane.rename_cancel",
	.Go_To_Slide           = "slide.go",
	.Black                 = "present.black",
	.White                 = "present.white",
	.Digit                 = "present.digit",
	.Jump                  = "present.jump",
	.Swap_Presenter_View   = ROLE_PRESENT_SWAP_VIEW,
}
EXTRA_LABELS := [Extra_Action]string{
	.Copy_Format           = "Copy Formatting",
	.Paste_Format          = "Paste Formatting",
	.Find_Next             = "Find Next",
	.Find_Previous         = "Find Previous",
	.Find_Close            = "Close Find",
	.Find_Replace_Current  = "Replace Current Match",
	.Next_Object           = "Next object",
	.Previous_Object       = "Previous object",
	.Next_Placeholder      = "Next placeholder",
	.Edit_Text             = "Edit Text",
	.Change_Picture        = "Change Picture…",
	.Save_As_Picture       = "Save as Picture…",
	.Select_All            = "Select All",
	.Select_Objects        = "Select Objects",
	.Next_Region           = "Next Region",
	.Previous_Region       = "Previous Region",
	.Selection_Pane_Up     = "Selection Pane: Move Up",
	.Selection_Pane_Down   = "Selection Pane: Move Down",
	.Selection_Pane_Toggle = "Selection Pane: Toggle Selection",
	.Selection_Pane_Range  = "Selection Pane: Extend Selection",
	.Selection_Pane_Hide   = "Selection Pane: Hide or Show",
	.Selection_Pane_Lock   = "Selection Pane: Lock or Unlock Row",
	.Selection_Pane_Show_All = "Selection Pane: Show All",
	.Selection_Pane_Hide_All = "Selection Pane: Hide All",
	.Selection_Pane_Rename = "Selection Pane: Rename",
	.Selection_Pane_Rename_Keep = "Selection Pane: Keep Name",
	.Selection_Pane_Rename_Cancel = "Selection Pane: Cancel Rename",
	.Go_To_Slide           = "Go to Slide",
	.Black                 = "Black screen",
	.White                 = "White screen",
	.Digit                 = "Enter slide number",
	.Jump                  = "Go to numbered slide",
	.Swap_Presenter_View   = "Switch Presenter / Audience View",
}

MENU_ACCESS_KEY_COUNT :: len(Menu) + len(Command) + MAX_LAYOUT_CHOICES + 2
KEY_TIP_COUNT :: len(TOOLBAR_COMMANDS) + 2

MENU_ACCESS_KEYS :: [Menu]rune{
	.File    = 'f',
	.Edit    = 'e',
	.View    = 'v',
	.Slide   = 's',
	.Insert  = 'i',
	.Design  = 'd',
	.Format  = 'o',
	.Arrange = 'a',
	.Help    = 'h',
}

// Toolbar KeyTips stay disjoint from top-level menu mnemonics (F,E,V,S,I,D,O,A,H).
TOOLBAR_KEY_TIPS :: [len(TOOLBAR_COMMANDS)]string{
	"Z",  // Undo
	"Y",  // Redo
	"C",  // Format Painter
	"N",  // Add Slide
	"P",  // Present
	"TB", // Bold
	"TI", // Italic
	"TU", // Underline
	"TL", // Align Left
	"TC", // Align Center
	"TR", // Align Right
	"TM", // Bullets
	"TN", // Increase Indent
	"TD", // Decrease Indent
	"GF", // Bring to Front
	"GB", // Send to Back
	"GW", // Bring Forward
	"GD", // Send Backward
	"GS", // Fill Slide
	"TH", // Highlight
	"TE", // Numbering
}

Palette_Storage :: struct {
	modes:       [2]sdlhost.Palette_Mode,
	info:        [len(Command) + len(NAVIGATION) + len(Extra_Action) + MAX_LAYOUT_CHOICES]sdlhost.Palette_Action_Info,
	rows:        [deck.MAX_SLIDES]sdlhost.Palette_Row,
	row_labels:  [deck.MAX_SLIDES][96]u8,
	row_args:    [deck.MAX_SLIDES][8]u8,
	access_keys: [MENU_ACCESS_KEY_COUNT]sdlhost.Menu_Access_Key,
	key_tips:    [KEY_TIP_COUNT]sdlhost.Key_Tip,
}

KEYBOARD_CONTROLS_CAP :: len(Command)+len(TOOLBAR_COMMANDS)+MAX_LAYOUT_CHOICES+2+4+2+AUX_CONTROLS

Keyboard :: struct {
	actions: [len(Command)+len(NAVIGATION)+len(Extra_Action)+MAX_LAYOUT_CHOICES+len(Aux)]dagda.Named_Action,
	controls: []sdlhost.Action_Control,
	used: int,
	targets: [OUTLINE_PAGE_SIZE+OBJECT_MENU_SLOTS][24]u8,
	contexts: [14+deck.MAX_SLIDE_SHAPES+deck.MAX_PLACEHOLDERS+OUTLINE_PAGE_SIZE]sdlhost.Key_Context,
	canvas_active:      bool,
	tab_claimed:        bool,
	slide_clip_claimed: bool,
	sel_pane_claimed:   bool,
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

is_chrome_control :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	if id == 0 { return false }
	if id == w.chrome.layout_btn_id || id == w.status_notes_id || id == w.page_up_id || id == w.page_down_id {
		return true
	}
	for tid in w.toolbar_ids {
		if id == tid { return true }
	}
	for oid in w.chrome.layout_option_ids {
		if id == oid { return true }
	}
	for aid in w.appearance.ids {
		if id == aid { return true }
	}
	if find_is_bar_control(w, id) { return true }
	if _, is_tab := ribbon_is_tab(w, id); is_tab { return true }
	if ribbon_is_control(w, id) { return true }
	return false
}

// Canvas object Tab/Shift+Tab cycling is active only in canvas object-selection
// mode (an object was selected on the canvas or the canvas background was
// clicked, with no text caret and no chrome control taking focus). Relying on
// canvas_active rather than w.box.selected keeps Shift+Tab free for focus
// traversal after a toolbar control takes focus or disables itself, even during
// window_canvas rebuilds when current_focus_path() has no live frame yet.
canvas_tab_active :: proc(w: ^Window) -> bool {
	if w.presenting || w.sorter.active || dialog_open(w) || w.choosing != .None {
		return false
	}
	if w.format.selection.active || w.thumbs.navigating || selection_pane_has_host_focus(w) {
		return false
	}
	if _, focused := sdlhost.current_focus_path(); focused {
		return false
	}
	return w.keyboard.canvas_active
}

window_focus_change :: proc(data: rawptr, change: sdlhost.Focus_Change) -> bool {
	w := (^Window)(data)
	rebuild := false
	if review_focus_change(w, change) { rebuild = true }
	if layers_focus_change(w, change) { rebuild = true }
	if change.entered {
		w.keyboard.canvas_active = false
		if !change.is_scope {
			if selection_pane_is_control_id(w, change.id) {
				w.selection_pane.host_focused_id = change.id
				if obj, ok := selection_pane_object_of_row(w, change.id); ok {
					w.selection_pane.cursor = obj
					if w.selection_pane.storage != nil {
						if idx := selection_pane_row_index(w.selection_pane.storage.row_objects[:w.selection_pane.row_count], obj); idx >= 0 {
							selection_pane_scroll_to_row(w, idx)
						}
					}
					rebuild = true
				}
			} else {
				w.selection_pane.host_focused_id = 0
			}
		}
	} else if !change.is_scope {
		if w.selection_pane.host_focused_id == change.id {
			w.selection_pane.host_focused_id = 0
		}
		if w.selection_pane.blur_id != 0 && w.selection_pane.blur_id == change.id {
			w.selection_pane.blur_id = 0
			rebuild = true
		}
	}
	_, slide_clip := slide_clipboard_context(w)
	sel_pane_focus := selection_pane_has_host_focus(w)
	return rebuild || canvas_tab_active(w) != w.keyboard.tab_claimed || slide_clip != w.keyboard.slide_clip_claimed || sel_pane_focus != w.keyboard.sel_pane_claimed
}

keyboard_sync :: proc(w: ^Window) {
	k := &w.keyboard
	editor := !w.presenting && !dialog_open(w) && w.choosing == .None
	tab_active := canvas_tab_active(w)
	k.tab_claimed = tab_active
	_, k.slide_clip_claimed = slide_clipboard_context(w)
	k.sel_pane_claimed = selection_pane_has_host_focus(w)
	for cmd in Command {
		i := int(cmd)
		name := action_name(cmd)
		label := cmd == .Export_PNG ? EXPORT_PNG_PALETTE_LABEL : command_label(w, cmd)
		k.actions[i] = {name, label, !editor || !command_available(w, cmd)}
		k.controls[i] = {id=command_id(w,cmd)^, action=name}
	}
	idx := len(Command)
	for nav in NAVIGATION {
		nav_enabled := w.presenting || editor || w.symbol.open || nav.key == .Escape
		k.actions[idx] = {nav.name, nav.label, !nav_enabled}
		idx += 1
	}
	for op in Extra_Action {
		if (op == .Next_Object || op == .Previous_Object) && !tab_active {
			k.actions[idx] = {}
			idx += 1
			continue
		}
		active: bool
		if op == .Copy_Format {
			active = editor && painter_can_copy(w)
		} else if op == .Paste_Format {
			active = editor && painter_can_paste(w)
		} else if op == .Find_Next || op == .Find_Previous {
			active = editor && !w.sorter.active && (w.find.open || w.find.query_len > 0)
		} else if op == .Find_Close {
			active = editor && !w.sorter.active && w.find.open
		} else if op == .Find_Replace_Current {
			active = editor && !w.sorter.active && w.find.open && w.find.replace_mode
		} else if op == .Go_To_Slide {
			active = editor
		} else if op == .Edit_Text {
			// F2 on a focused Selection Pane row renames it.
			active = editor && !w.sorter.active && (object_can_edit_text(w, active_box(w)) || selection_pane_rename_target(w) != 0)
		} else if op == .Change_Picture {
			active = editor && !w.sorter.active && object_can_change_picture(w, active_box(w))
		} else if op == .Save_As_Picture {
			active = editor && !w.sorter.active && object_can_save_picture(w, active_box(w))
		} else if op == .Select_All {
			s := deck.slide_by_id(w.doc, w.selected)
			text_state := sdlhost.current_text_command_state()
			if editor && !w.sorter.active && text_state.has_field {
				active = !text_state.composing && text_state.has_text
			} else {
				active = editor && !w.sorter.active && slide_has_visible_objects(s)
			}
		} else if op == .Select_Objects {
			s := deck.slide_by_id(w.doc, w.selected)
			active = editor && !w.sorter.active && slide_has_visible_objects(s)
		} else if op == .Next_Region || op == .Previous_Region {
			active = editor && !w.sorter.active
		} else if op == .Selection_Pane_Up {
			active = editor && selection_pane_can_reorder(w, -1)
		} else if op == .Selection_Pane_Down {
			active = editor && selection_pane_can_reorder(w, +1)
		} else if op == .Selection_Pane_Toggle || op == .Selection_Pane_Range || op == .Selection_Pane_Lock {
			active = editor && selection_pane_rename_target(w) != 0
		} else if op == .Selection_Pane_Hide {
			active = editor && selection_pane_can_toggle_hidden(w)
		} else if op == .Selection_Pane_Show_All || op == .Selection_Pane_Hide_All {
			active = editor && selection_pane_can_set_all(w, op == .Selection_Pane_Hide_All)
		} else if op == .Selection_Pane_Rename {
			active = editor && selection_pane_rename_target(w) != 0
		} else if op == .Selection_Pane_Rename_Keep || op == .Selection_Pane_Rename_Cancel {
			active = editor && w.selection_pane.renaming != 0
		} else if op < .Black {
			active = editor && !w.sorter.active
		} else if op == .Swap_Presenter_View {
			active = w.presenting && !w.present.two_window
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
	k.controls[n] = {id=w.zoom.status_id, action=action_name(.Zoom_Fit)}
	n += 1
	k.controls[n] = {id=w.selection_pane.select_items[0].info.id, action=EXTRA_NAMES[.Select_All]}
	n += 1
	k.controls[n] = {id=w.selection_pane.select_items[1].info.id, action=EXTRA_NAMES[.Select_Objects]}
	n += 1
	k.controls[n] = {id=w.selection_pane.up_btn_id, action=EXTRA_NAMES[.Selection_Pane_Up]}
	n += 1
	k.controls[n] = {id=w.selection_pane.down_btn_id, action=EXTRA_NAMES[.Selection_Pane_Down]}
	n += 1
	k.controls[n] = {id=find_id(w, FIND_ID_PREV), action=EXTRA_NAMES[.Find_Previous]}
	n += 1
	k.controls[n] = {id=find_id(w, FIND_ID_NEXT), action=EXTRA_NAMES[.Find_Next]}
	n += 1
	layout_choices_sync(w)
	for item in w.slide_layout.items[:w.slide_layout.count] {
		k.actions[idx] = {item.info.role, item.text, !editor || !item.enabled}
		k.controls[n] = {id=item.info.id, action=item.info.role}
		idx += 1
		n += 1
	}
	aux_sync(w,n,editor)
	palette_sync_info(w)
	mnemonics_sync(w)
	for &kc in k.contexts { kc = {} }
	ci := 0
	doc_ctx := w.find.open ? "find_doc" : "text"
	for id in w.editable[:len(w.editable)-3] {
		context_name := doc_ctx
		if id != 0 && id == w.selection_pane.search_id {
			context_name = "selection_pane_search"
		} else if id != 0 && id == w.selection_pane.rename_id && w.selection_pane.renaming != 0 {
			context_name = "selection_pane_rename"
		}
		k.contexts[ci] = {id, context_name}
		ci += 1
	}
	// While Insert Symbol is open this slot holds its search field.
	k.contexts[ci] = {w.editable[len(w.editable)-3], w.symbol.open ? "symbol_search" : "text"}
	ci += 1
	if w.find.open {
		k.contexts[ci] = {find_id(w, FIND_ID_QUERY), "find_query"}
		ci += 1
		if w.find.replace_mode {
			k.contexts[ci] = {find_id(w, FIND_ID_REPLACE_INPUT), "find_replace"}
			ci += 1
		}
		k.contexts[ci] = {find_id(w, FIND_ID_SCOPE), "find"}
		ci += 1
	}
	_, start, end := outline_page(w)
	for i in 0..<OUTLINE_PAGE_SIZE {
		id: dagda.Object_Id
		if start+i < end {
			s := deck.slide_by_id(w.doc,w.doc.order[start+i])
			id = s.notes.info.id ~ w.thumbs.mask
		}
		k.contexts[ci] = {id,"thumbnails"}
		ci += 1
	}
	k.contexts[ci] = {w.selection_pane.list_scope_id, "selection_pane"}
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
		if deck.layer_shown(s,next) {
			select_frame(w, next)
			w.thumbs.navigating = false
			return true
		}
	}
	return false
}

// Move editing focus to the next visible text field on the selected slide:
// title, body, then any live independent text boxes and further
// placeholders, wrapping back to the first.
next_text_field :: proc(w: ^Window) -> bool {
	s := deck.slide_by_id(w.doc, w.selected)
	if s == nil { return false }
	Target :: struct { doc_id, focus_id: dagda.Object_Id }
	targets: [2 + deck.MAX_SLIDE_SHAPES + deck.MAX_PLACEHOLDERS]Target
	count := 0
	if deck.layer_shown(s, deck.title_field(s).info.id) {
		if h := headline_id(w, deck.title_field(s).info.id); h != 0 {
			targets[count] = {deck.title_field(s).info.id, h}
			count += 1
		}
	}
	if deck.layer_shown(s, deck.body_field(s).info.id) {
		targets[count] = {deck.body_field(s).info.id, deck.body_field(s).info.id}
		count += 1
	}
	it := 0
	for t in deck.next_free_text(w.doc, s, &it) {
		if deck.layer_shown(s, t.field.info.id) && count < len(targets) {
			targets[count] = {t.field.info.id, t.field.info.id}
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
	if w.presenting {
		if present_handle_action(w, inv) {
			return true
		}
		return inv.origin != .Driver && aux_perform(w, inv)
	}
	if inv.source == .Control && inv.origin == .Local && is_chrome_control(w, inv.control) {
		w.keyboard.canvas_active = false
	}
	// Context menu items mapped to a named action (so Dagda displays their
	// shortcut) must still act on the right-clicked row or object.
	if inv.source == .Control && inv.control != 0 {
		if changed, handled := menu_context_action(w, inv.control, inv.origin); handled {
			return changed
		}
	}
	for cmd in Command {
		if inv.name == action_name(cmd) {
			if cmd == .Find && inv.source == .Key && inv.origin == .Local && selection_pane_has_focus(w) {
				if w.selection_pane.renaming != 0 { selection_pane_finish_rename(w, true) }
				return sdlhost.request_text_focus(w.selection_pane.search_id)
			}
			// Its key opens Layers as a peek while it is held.
			if cmd == .Layers && inv.source == .Key && inv.origin == .Local && command_available(w, cmd) {
				return layers_key_command(w, inv.repeat)
			}
			return command_run(w, cmd, inv.origin)
		}
	}
	for item in w.slide_layout.items[:w.slide_layout.count] {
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
		case .Copy_Format:
			return painter_copy(w)
		case .Paste_Format:
			return painter_paste(w, action_actor(inv.origin))
		case .Find_Next:
			return find_step(w, +1)
		case .Find_Previous:
			return find_step(w, -1)
		case .Find_Close:
			return find_close(w)
		case .Find_Replace_Current:
			return find_replace_current(w, inv.origin)
		case .Select_All:
			text_state := sdlhost.current_text_command_state()
			if text_state.has_field {
				return sdlhost.invoke_text_command(.Select_All)
			}
			s := deck.slide_by_id(w.doc, w.selected)
			if !slide_has_visible_objects(s) { return false }
			select_objects(w, nil)
			if w.box.selected != 0 { w.keyboard.canvas_active = true }
			return true
		case .Select_Objects:
			s := deck.slide_by_id(w.doc, w.selected)
			if !slide_has_visible_objects(s) { return false }
			select_objects(w, nil)
			if w.box.selected != 0 { w.keyboard.canvas_active = true }
			return true
		case .Next_Region:
			return cycle_editor_region(w, +1)
		case .Previous_Region:
			return cycle_editor_region(w, -1)
		case .Selection_Pane_Up:
			return selection_pane_reorder_step(w, -1, action_actor(inv.origin))
		case .Selection_Pane_Down:
			return selection_pane_reorder_step(w, +1, action_actor(inv.origin))
		case .Selection_Pane_Toggle:
			return selection_pane_multi_select_key(w, false)
		case .Selection_Pane_Range:
			return selection_pane_multi_select_key(w, true)
		case .Selection_Pane_Lock:
			obj, ok := selection_pane_focused_row_object(w)
			return ok && lock_run(w, []dagda.Object_Id{obj}, action_actor(inv.origin))
		case .Selection_Pane_Hide:
			return selection_pane_toggle_hidden(w, action_actor(inv.origin))
		case .Selection_Pane_Show_All, .Selection_Pane_Hide_All:
			return selection_pane_set_all(w, op == .Selection_Pane_Hide_All, action_actor(inv.origin))
		case .Selection_Pane_Rename:
			// Renaming is typing into the row: a person's action.
			if inv.origin == .Driver { return false }
			return selection_pane_start_rename(w, selection_pane_rename_target(w))
		case .Selection_Pane_Rename_Keep:
			return selection_pane_finish_rename(w, true)
		case .Selection_Pane_Rename_Cancel:
			return selection_pane_finish_rename(w, false) || true
		case .Next_Object, .Previous_Object:
			return cycle_object(w, op == .Previous_Object ? -1 : 1)
		case .Next_Placeholder:
			return next_text_field(w)
		case .Edit_Text:
			if obj := selection_pane_rename_target(w); obj != 0 && inv.origin != .Driver {
				return selection_pane_start_rename(w, obj)
			}
			return edit_text_object(w, active_box(w))
		case .Change_Picture:
			return change_picture_object(w, active_box(w), action_actor(inv.origin))
		case .Save_As_Picture:
			return save_picture_object(w, active_box(w))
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
			return !inv.repeat && present_toggle_blank(w, op == .Black ? .Black : .White)
		case .Digit:
			return !inv.repeat && present_push_digit(w, inv.arg)
		case .Jump:
			return present_commit_number(w)
		case .Swap_Presenter_View:
			return !inv.repeat && present_swap_view(w)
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

command_access_key :: proc(w: ^Window, cmd: Command) -> rune {
	switch cmd {
	// File
	case .New:                   return 'n'
	case .Open:                  return 'o'
	case .Save:                  return 's'
	case .Save_As:               return 'a'
	case .Export:                return 'e'
	case .Export_PDF:            return 'p'
	case .Export_PPTX:           return 'w'
	case .Export_PNG:            return 'c'
	// Edit
	case .Undo:                  return 'u'
	case .Redo:                  return 'r'
	case .Cut:                   return 't'
	case .Copy:                  return 'c'
	case .Paste:                 return 'p'
	case .Paste_Plain:           return 'l'
	case .Format_Painter:        return 'm'
	case .Shape_Delete:          return 'd'
	case .Duplicate_Box:         return 'b'
	case .Select:                return 's'
	case .Find:                  return 'f'
	case .Replace:               return 'e'
	case .Review_Agent_Edits:    return 'a'
	// View
	case .Toggle_Toolbar:        return 't'
	case .Toggle_Notes:          return 'n'
	case .Zoom_In:               return 'z'
	case .Zoom_Out:              return 'o'
	case .Zoom_Fit:              return 'i'
	case .Toggle_Selection_Pane: return 'e'
	case .Layers:                return 'y'
	case .View_Comments:         return 'c'
	case .Present:               return 'p'
	case .Present_First:         return 'f'
	case .Use_Presenter_View:    return 'u'
	case .Audience_Display:      return 'd'
	case .Slide_Sorter:          return w.sorter.active ? 'v' : 's'
	case .Slide_Master:          return 'm'
	case .Grid_Guides:           return 'g'
	case .Show_Grid:             return 'g'
	case .Show_Guides:           return 'u'
	case .Grid_Spacing:          return 's'
	case .Add_Vertical_Guide:    return 'v'
	case .Add_Horizontal_Guide:  return 'h'
	case .Ruler:                 return 'r'
	case .Snap_Menu:             return 'w'
	case .Snap_Objects:          return 'o'
	case .Snap_Slide:            return 's'
	case .Snap_Guides:           return 'u'
	case .Snap_Grid:             return 'g'
	case .Appearance_Menu:       return 'a'
	case .Appearance_System:     return 'f'
	case .Appearance_Light:      return 'l'
	case .Appearance_Dark:       return 'd'
	case .Toolbar_Layout_Menu:   return 'l'
	case .Toolbar_Compact:       return 'c'
	case .Toolbar_Ribbon:        return 'r'
	case .Collapse_Ribbon:       return 'o'
	// Slide
	case .Add_Slide:             return 'a'
	case .Duplicate:             return 'p'
	case .Move_Up:               return 'u'
	case .Move_Down:             return 'w'
	case .Delete:                return 'd'
	case .Layout:                return 'l'
	case .Reset:                 return 'r'
	case .Hide_Slide:            return 'h'
	// Insert
	case .Rectangle:             return 'r'
	case .Ellipse:               return 'e'
	case .Line:                  return 'l'
	case .Shapes_Menu:           return 's'
	case .Rounded_Rectangle:     return 'r'
	case .Triangle:              return 't'
	case .Right_Arrow:           return 'i'
	case .Left_Arrow:            return 'l'
	case .Up_Arrow:              return 'u'
	case .Down_Arrow:            return 'd'
	case .Chevron:               return 'c'
	case .Star:                  return 's'
	case .Callout:               return 'b'
	case .Picture:               return 'p'
	case .Text_Box:              return 't'
	case .Symbol:                return 'y'
	case .Header_Footer:         return 'h'
	case .Date_Time:             return 'd'
	case .Slide_Number:          return 'n'
	case .Insert_Placeholder:    return 'a'
	case .Insert_Comment:        return 'm'
	case .Link:                  return 'k'
	case .Remove_Link:           return 'v'
	// Design
	case .Office_Light:          return 'l'
	case .Office_Dark:           return 'd'
	case .Slate:                 return 's'
	case .Ocean:                 return 'o'
	case .Sand:                  return 'a'
	case .Default_Font:          return 'f'
	case .Format_Background:     return 'b'
	case .Slide_Size_Menu:       return 'z'
	case .Slide_Size_Wide:       return 'w'
	case .Slide_Size_Standard:   return 's'
	case .Slide_Size_Custom:     return 'c'
	// Format
	case .Bold:                  return 'b'
	case .Italic:                return 'i'
	case .Underline:             return 'u'
	case .Strikethrough:         return 'k'
	case .Highlight:             return 'h'
	case .Clear_Formatting:      return 'f'
	case .Change_Case:           return 'g'
	case .Sentence_Case:         return 's'
	case .Lowercase:             return 'l'
	case .Uppercase:             return 'u'
	case .Capitalize_Words:      return 'c'
	case .Align_Left:            return 'l'
	case .Align_Center:          return 'c'
	case .Align_Right:           return 'r'
	case .List_Menu:             return 't'
	case .Bullets:               return 'b'
	case .Numbering:             return 'm'
	case .Increase_Indent:       return 'n'
	case .Decrease_Indent:       return 'd'
	case .Smaller_Text:          return 's'
	case .Larger_Text:           return 'x'
	case .Font_Family:           return 'y'
	case .Point_Size:            return 'p'
	case .Text_Color:            return 'e'
	case .Shape_Fill:            return 'a'
	case .Shape_Outline:         return 'o'
	case .Text_Valign:           return 'v'
	case .Text_Top:              return 'a'
	case .Text_Middle:           return 'm'
	case .Text_Bottom:           return 'x'
	case .Crop_Menu:             return 'n'
	case .Crop:                  return 'c'
	case .Crop_Fill:             return 'l'
	case .Crop_Fit:              return 'f'
	case .Aspect_1_1:            return 'q'
	case .Aspect_4_3:            return '4'
	case .Aspect_3_2:            return '3'
	case .Aspect_16_9:           return 'w'
	case .Aspect_3_4:            return 'p'
	case .Aspect_2_3:            return '2'
	case .Aspect_9_16:           return 'a'
	case .Reset_Picture:         return 'r'
	case .Size_Position:         return 'z'
	case .Alt_Text:              return 'x'
	// Arrange
	case .Front:                 return 'f'
	case .Back:                  return 'k'
	case .Forward:               return 'w'
	case .Backward:              return 'd'
	case .Fill_Slide:            return 's'
	case .Center_On_Slide:       return 'c'
	case .Middle_On_Slide:       return 'm'
	case .Align_Left_Edge:       return 'l'
	case .Align_Right_Edge:      return 'r'
	case .Align_Top:             return 't'
	case .Align_Bottom:          return 'b'
	case .Distribute_Horizontal: return 'h'
	case .Distribute_Vertical:   return 'v'
	case .Lock:                  return 'o'
	case .Group:                 return 'g'
	case .Ungroup:               return 'u'
	case .Stack_Layout:          return 'a'
	case .Rotate_Menu:           return 'e'
	case .Rotate_Right:          return 'r'
	case .Rotate_Left:           return 'l'
	case .Flip_Horizontal:       return 'h'
	case .Flip_Vertical:         return 'v'
	// Help
	case .Getting_Started:       return 'g'
	case .Keyboard_Shortcuts:    return 'k'
	case .Report_Problem:        return 'r'
	case .About:                 return 'a'
	}
	return 0
}

mnemonics_sync :: proc(w: ^Window) {
	if w.palette == nil { return }
	ak := &w.palette.access_keys
	n := 0
	menu_keys := MENU_ACCESS_KEYS
	for menu in Menu {
		ak[n] = {target = .Menu, menu_index = int(menu), key = menu_keys[menu]}
		n += 1
	}
	for cmd in Command {
		ak[n] = {target = .Item, item_id = command_id(w, cmd)^, key = command_access_key(w, cmd)}
		n += 1
	}
	for item, i in w.slide_layout.items[:w.slide_layout.count] {
		ak[n] = {target = .Item, item_id = item.info.id, key = layout_choice_key(w, i)}
		n += 1
	}
	ak[n] = {target = .Item, item_id = w.selection_pane.select_items[0].info.id, key = 'a'}
	n += 1
	ak[n] = {target = .Item, item_id = w.selection_pane.select_items[1].info.id, key = 'o'}
	n += 1

	kt := &w.palette.key_tips
	tips := TOOLBAR_KEY_TIPS
	cmds := TOOLBAR_COMMANDS
	for cmd, i in cmds {
		kt[i] = {id = w.toolbar_ids[i], keys = tips[i], action = action_name(cmd)}
	}
	kt[len(TOOLBAR_COMMANDS)] = {id = w.chrome.layout_btn_id, keys = "L", action = AUX_NAMES[.New_Layout]}
	kt[len(TOOLBAR_COMMANDS) + 1] = {id = w.status_notes_id, keys = "M", action = action_name(.Toggle_Notes)}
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
		return "Select text, an object, or a slide first"
	case .Paste:
		return "Clipboard is empty"
	case .Paste_Plain:
		return "Focus a text field with text on the clipboard"
	case .Format_Painter:
		return "Select text or an object first"
	case .Shape_Delete:
		return "Select a shape or text box first"
	case .Duplicate_Box:
		return "Select a text box first"
	case .Select:
		return "Exit Slide Sorter first"
	case .Find, .Replace:
		return w.sorter.active ? "Available in Normal View" : ""
	case .Toggle_Selection_Pane:
		return "Exit Slide Sorter first"
	case .Layers:
		return w.master_view.active ? "Close Slide Master view first" : "Exit Slide Sorter first"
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
	case .Bold, .Italic, .Underline, .Strikethrough, .Highlight, .Clear_Formatting, .Align_Left, .Align_Center, .Align_Right, .Smaller_Text, .Larger_Text, .Font_Family, .Point_Size, .Text_Color:
		return "Select text or a text box first"
	case .Change_Case, .Sentence_Case, .Lowercase, .Uppercase, .Capitalize_Words:
		return "Select text first"
	case .List_Menu, .Bullets, .Numbering, .Increase_Indent, .Decrease_Indent:
		return "Focus the slide body"
	case .Shape_Fill, .Shape_Outline:
		return "Select a shape first"
	case .Text_Valign, .Text_Top, .Text_Middle, .Text_Bottom:
		return "Select a text box, placeholder or shape first"
	case .Zoom_In:
		return w.sorter.active ? "Available in Normal View" : "Already at maximum zoom"
	case .Zoom_Out:
		return w.sorter.active ? "Available in Normal View" : "Already at minimum zoom"
	case .Zoom_Fit:
		return "Available in Normal View"
	case .Symbol:
		return w.sorter.active ? "Available in Normal View" : "Place the caret in a text field first"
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
		if op == .Copy_Format {
			cat = "Edit"
			reason = "Select text or an object first"
		} else if op == .Paste_Format {
			cat = "Edit"
			reason = !w.painter.sample.valid ? "Copy formatting first" : "Select a target text or object first"
		} else if op == .Find_Next || op == .Find_Previous {
			cat = "Edit"
			reason = w.sorter.active ? "Available in Normal View" : "Open Find and enter search text"
		} else if op == .Find_Close {
			cat = "Edit"
			reason = "Find bar is not open"
		} else if op == .Find_Replace_Current {
			cat = "Edit"
			reason = "Open Replace first"
		} else if op == .Next_Placeholder || op == .Go_To_Slide {
			cat = "Slide"
		} else if op == .Select_All || op == .Select_Objects {
			cat = "Edit"
			reason = "No objects on slide"
		} else if op == .Next_Region || op == .Previous_Region {
			cat = "Navigation"
		} else if op == .Selection_Pane_Up || op == .Selection_Pane_Down {
			cat = "Arrange"
			reason = "Open Selection Pane and select a movable object"
		} else if op == .Selection_Pane_Toggle || op == .Selection_Pane_Range || op == .Selection_Pane_Lock || op == .Selection_Pane_Rename {
			cat = "Object"
			reason = "Focus a row in the Selection Pane"
		} else if op == .Selection_Pane_Hide {
			cat = "Object"
			reason = "Open the Selection Pane and select an object"
		} else if op == .Selection_Pane_Show_All || op == .Selection_Pane_Hide_All {
			cat = "Object"
			reason = "Open the Selection Pane on a slide with objects to change"
		} else if op == .Selection_Pane_Rename_Keep || op == .Selection_Pane_Rename_Cancel {
			cat = "Object"
			reason = "Rename a row in the Selection Pane first"
		} else if op == .Edit_Text {
			reason = "Select a text box or placeholder first"
		} else if op == .Change_Picture || op == .Save_As_Picture {
			reason = "Select a picture first"
		} else if op == .Swap_Presenter_View {
			cat = "Present"
			reason = "Available in single-display Present mode"
		} else if op >= .Black {
			cat = "Present"
			reason = "Available in Present mode"
		}
		info[idx] = {name = EXTRA_NAMES[op], category = cat, reason = reason}
		idx += 1
	}
	for item in w.slide_layout.items[:w.slide_layout.count] {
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
		title := string(deck.title_field(s).text)
		display := len(title) > 0 ? title : "(Untitled)"
		arg := fmt.bprintf(p.row_args[n][:], "%d", i + 1)
		if len(q) > 0 && !strings.has_prefix(arg, q) && !contains_ascii_fold(display, q) {
			continue
		}
		trimmed := utf8_prefix(display, len(p.row_labels[n]) - 8)
		p.rows[n] = {
			label  = fmt.bprintf(p.row_labels[n][:], "%d  %s", i + 1, trimmed),
			arg    = arg,
			detail = slide_id == w.selected ? (s.hidden ? "current, hidden" : "current") : (s.hidden ? "hidden" : ""),
		}
		n += 1
	}
	return p.rows[:n]
}
