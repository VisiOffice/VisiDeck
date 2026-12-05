// The window's commands, and the Compact layout that shows them: a
// classic menu bar (File, Edit, View, Slide) over a short toolbar, and a
// context menu on each outline row.
//
// The names follow VisiGrid, which has a Compact toolbar layout and a
// Ribbon one, and a Show/Hide Toolbar command in its View menu. This is
// Compact. Ribbon is to follow, over the same commands.
//
// A command is one thing the window can do: what it is called, when it
// is available, and what it does. Where it appears, in a menu, on the
// toolbar, or both, is layout. Every place a command appears uses the
// same availability and the same action.
//
// The menus are the host's (sdlhost.App.menus and context_menus). The
// host draws them, opens and closes them, moves through them with the
// keyboard, gives the keyboard back to where it was when one closes,
// and lists every item to a driver whether or not its menu is open. The
// window declares what is in them and keeps each item's text and
// availability current from the frame builder, window_canvas. An item
// reaches window_action as an ordinary Activate.
package main

import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

Toolbar_Layout :: enum {
	Compact,
}

Command :: enum {
	New,
	Open,
	Save,
	Save_As,
	Undo,
	Redo,
	Toggle_Toolbar,
	Present,
	Present_First,
	Add_Slide,
	Duplicate,
	Move_Up,
	Move_Down,
}

Menu :: enum {
	File,
	Edit,
	View,
	Slide,
}

MENU_TITLES :: [Menu]string {
	.File  = "File",
	.Edit  = "Edit",
	.View  = "View",
	.Slide = "Slide",
}

// Which menu a command is in. Every command is in exactly one, and the
// commands of a menu are next to each other in Command, in the order the
// menu lists them.
COMMAND_MENU :: [Command]Menu {
	.New            = .File,
	.Open           = .File,
	.Save           = .File,
	.Save_As        = .File,
	.Undo           = .Edit,
	.Redo           = .Edit,
	.Toggle_Toolbar = .View,
	.Present        = .View,
	.Present_First  = .View,
	.Add_Slide      = .Slide,
	.Duplicate      = .Slide,
	.Move_Up        = .Slide,
	.Move_Down      = .Slide,
}

// The toolbar's commands, left to right.
TOOLBAR_COMMANDS :: [4]Command{.Save, .Undo, .Add_Slide, .Present}

// The role a driver finds a command by: its menu item's. The six that
// were controls before there was a menu keep the roles they had. A
// menu item is listed whether or not its menu is open, so each of these
// is in every frame a driver sees exactly once, whatever the toolbar
// shows.
COMMAND_ROLES :: [Command]string {
	.New            = ROLE_NEW,
	.Open           = ROLE_OPEN,
	.Save           = ROLE_SAVE,
	.Save_As        = ROLE_SAVE_AS,
	.Undo           = ROLE_UNDO,
	.Redo           = ROLE_REDO,
	.Toggle_Toolbar = ROLE_TOGGLE_TOOLBAR,
	.Present        = ROLE_PRESENT,
	.Present_First  = "view.present_first",
	.Add_Slide      = ROLE_ADD_SLIDE,
	.Duplicate      = ROLE_DUPLICATE,
	.Move_Up        = ROLE_MOVE_UP,
	.Move_Down      = ROLE_MOVE_DOWN,
}

// A toolbar button is a second place to reach a command, with a role of
// its own so that a command's role still names one element.
TOOLBAR_ROLES :: [4]string{"toolbar.save", "toolbar.undo", "toolbar.add_slide", "toolbar.present"}

ROLE_UNDO :: "deck.undo"
ROLE_REDO :: "deck.redo"
ROLE_NEW :: "file.new"
ROLE_OPEN :: "file.open"
ROLE_TOGGLE_TOOLBAR :: "view.toggle_toolbar"
ROLE_PRESENT :: "view.present"

UNDO_LABEL :: "Undo"
REDO_LABEL :: "Redo"
NEW_LABEL :: "New"
OPEN_LABEL :: "Open"
HIDE_TOOLBAR_LABEL :: "Hide Toolbar"
SHOW_TOOLBAR_LABEL :: "Show Toolbar"

// The host draws its menu bar across the top of the window, this tall.
// The toolbar is under it.
MENU_BAR_HEIGHT :: sdlhost.MENU_BAR_HEIGHT
TOOLBAR_Y :: f32(36)
TOOLBAR_HEIGHT :: f32(32)
// How far everything under the toolbar moves up when it is hidden.
TOOLBAR_STEP :: f32(36)
TOOLBAR_BOUNDS :: [4]dagda.Rect {
	{x = 16, y = TOOLBAR_Y, width = 88, height = TOOLBAR_HEIGHT},
	{x = 112, y = TOOLBAR_Y, width = 88, height = TOOLBAR_HEIGHT},
	{x = 208, y = TOOLBAR_Y, width = 152, height = TOOLBAR_HEIGHT},
	{x = 368, y = TOOLBAR_Y, width = 104, height = TOOLBAR_HEIGHT},
}

// The commands on an outline row's context menu, in its order. They act
// on that row's slide, which need not be the selected one.
Slide_Command :: enum {
	Duplicate,
	Move_Up,
	Move_Down,
}

SLIDE_COMMAND_LABELS :: [Slide_Command]string {
	.Duplicate = "Duplicate Slide",
	.Move_Up   = MOVE_UP_LABEL,
	.Move_Down = MOVE_DOWN_LABEL,
}

// Every row's menu has these three items. Twelve rows share each role,
// as they share the title role; a driver acting on a particular slide
// uses the Slide menu's commands, which act on the selected one.
SLIDE_COMMAND_ROLES :: [Slide_Command]string {
	.Duplicate = "outline.duplicate_slide",
	.Move_Up   = "outline.move_up",
	.Move_Down = "outline.move_down",
}

// Menus is what the host borrows for the whole run. Each context menu
// slot belongs to one slide from when the slide is first seen until it
// is gone, so an open row menu, and the IDs of its items, stay with
// their slide when the order changes.
Menus :: struct {
	bar:        [len(Menu)]sdlhost.Menu,
	bar_items:  [len(Command)]sdlhost.Menu_Item,
	rows:       [deck.MAX_SLIDES]sdlhost.Context_Menu,
	row_items:  [deck.MAX_SLIDES][len(Slide_Command)]sdlhost.Menu_Item,
	// The slide each slot belongs to, zero for a free slot.
	row_slide:  [deck.MAX_SLIDES]deck.Slide_Id,
	// The items' IDs, kept with the window's other view IDs.
	row_ids:    [deck.MAX_SLIDES][Slide_Command]dagda.Object_Id,
}

// command_id is where the window keeps the ID of a command's menu item.
command_id :: proc(w: ^Window, command: Command) -> ^dagda.Object_Id {
	switch command {
	case .New:
		return &w.file.view_ids[FILE_ID_NEW]
	case .Open:
		return &w.file.view_ids[FILE_ID_OPEN]
	case .Redo:
		return &w.file.view_ids[FILE_ID_REDO]
	case .Save:
		return &w.save_id
	case .Save_As:
		return &w.save_as_id
	case .Undo:
		return &w.undo_id
	case .Toggle_Toolbar:
		return &w.toggle_toolbar_id
	case .Present:
		return &w.present_id
	case .Present_First:
		return &w.present_first_id
	case .Add_Slide:
		return &w.add_id
	case .Duplicate:
		return &w.dup_id
	case .Move_Up:
		return &w.up_id
	case .Move_Down:
		return &w.down_id
	}
	return nil
}

// command_available is the one availability rule for a command,
// wherever it is shown and whoever asks. Present hides the editor menus.
command_available :: proc(w: ^Window, command: Command) -> bool {
	if w.presenting {
		return false
	}
	switch command {
	case .New, .Open:
		return true
	case .Redo:
		return deck.redo_depth(w.doc, DESKTOP_AUTHOR) > 0
	case .Save:
		return window_can_save(w)
	case .Save_As:
		return window_can_save_as(w)
	case .Undo:
		return deck.history_len(w.doc) > 0
	case .Toggle_Toolbar:
		return true
	case .Present, .Present_First:
		return deck.slide_count(w.doc) > 0
	case .Add_Slide:
		return deck.slide_count(w.doc) < deck.MAX_SLIDES
	case .Duplicate:
		return slide_command_available(w, w.selected, .Duplicate)
	case .Move_Up:
		return slide_command_available(w, w.selected, .Move_Up)
	case .Move_Down:
		return slide_command_available(w, w.selected, .Move_Down)
	}
	return false
}

// slide_command_available is when a command can act on a given slide,
// from where that slide is now.
slide_command_available :: proc(w: ^Window, slide: deck.Slide_Id, command: Slide_Command) -> bool {
	index, count, found := slide_position(w, slide)
	if !found || w.presenting {
		return false
	}
	switch command {
	case .Duplicate:
		return count < deck.MAX_SLIDES
	case .Move_Up:
		return index > 0
	case .Move_Down:
		return index < count - 1
	}
	return false
}

command_label :: proc(w: ^Window, command: Command) -> string {
	switch command {
	case .New:
		return NEW_LABEL
	case .Open:
		return OPEN_LABEL
	case .Redo:
		return REDO_LABEL
	case .Save:
		return SAVE_LABEL
	case .Save_As:
		return SAVE_AS_LABEL
	case .Undo:
		return UNDO_LABEL
	case .Toggle_Toolbar:
		return w.toolbar_hidden ? SHOW_TOOLBAR_LABEL : HIDE_TOOLBAR_LABEL
	case .Present:
		return PRESENT_LABEL
	case .Present_First:
		return PRESENT_FIRST_LABEL
	case .Add_Slide:
		return ADD_SLIDE_LABEL
	case .Duplicate:
		return DUPLICATE_LABEL
	case .Move_Up:
		return MOVE_UP_LABEL
	case .Move_Down:
		return MOVE_DOWN_LABEL
	}
	return ""
}

// command_run does a command for an activation that came from origin,
// and reports whether anything changed. It is the only place a command
// is carried out: a toolbar button, a menu item and a driver's invoke
// all come here.
command_run :: proc(w: ^Window, command: Command, origin: sdlhost.Action_Origin) -> bool {
	if !command_available(w, command) {
		return false
	}
	switch command {
	case .New:
		return file_request_new(w)
	case .Open:
		return file_request_open(w)
	case .Save:
		// Handled whether or not the file was written: a failure is
		// something to show, in the line under the slide.
		window_save(w)
		return true
	case .Save_As:
		return window_save_as(w)
	case .Undo:
		return deck.undo(w.doc, action_actor(origin)).err == .None
	case .Redo:
		return deck.redo(w.doc, action_actor(origin)).err == .None
	case .Toggle_Toolbar:
		// How the person's window is laid out is theirs to change.
		if origin == .Driver {
			return false
		}
		w.toolbar_hidden = !w.toolbar_hidden
		return true
	case .Present, .Present_First:
		// Like the toolbar, the presentation is the person's view.
		if origin == .Driver {
			return false
		}
		if command == .Present_First {
			order, _ := deck.slide_order(w.doc)
			return present_enter(w, order[0])
		}
		return present_enter(w, w.selected)
	case .Add_Slide:
		added, err := window_add_slide(w, NEW_SLIDE_TITLE, action_actor(origin))
		if err != .None {
			return false
		}
		if origin == .Local {
			w.selected = added.slide
		}
		return true
	case .Duplicate:
		return slide_command_run(w, w.selected, .Duplicate, origin)
	case .Move_Up:
		return slide_command_run(w, w.selected, .Move_Up, origin)
	case .Move_Down:
		return slide_command_run(w, w.selected, .Move_Down, origin)
	}
	return false
}

// slide_command_run does a slide command on a given slide, wherever it
// is now. Duplicate follows Add Slide: the person's own activation
// selects the copy, a driver's leaves the selection where it is. A move
// never changes which slide is selected.
slide_command_run :: proc(w: ^Window, slide: deck.Slide_Id, command: Slide_Command, origin: sdlhost.Action_Origin) -> bool {
	if !slide_command_available(w, slide, command) {
		return false
	}
	switch command {
	case .Duplicate:
		return window_duplicate(w, slide, origin)
	case .Move_Up:
		return window_move(w, slide, -1, action_actor(origin))
	case .Move_Down:
		return window_move(w, slide, +1, action_actor(origin))
	}
	return false
}

// menu_action handles an activation of a toolbar button, a menu bar item
// or an outline row's menu item, from the person or a driver. handled is
// false for any other ID.
menu_action :: proc(w: ^Window, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	if id == 0 {
		return false, false
	}
	for command in Command {
		if id == command_id(w, command)^ {
			return command_run(w, command, origin), true
		}
	}
	for command, i in TOOLBAR_COMMANDS {
		if id == w.toolbar_ids[i] {
			return command_run(w, command, origin), true
		}
	}
	if changed, handled := present_action(w, id, origin); handled {
		return changed, true
	}
	for slot in 0 ..< deck.MAX_SLIDES {
		slide := w.menus.row_slide[slot]
		if slide == 0 {
			continue
		}
		for command in Slide_Command {
			if id == w.menus.row_ids[slot][command] {
				return slide_command_run(w, slide, command, origin), true
			}
		}
	}
	return false, false
}

// menus_init points the menu bar's menus at their items. It runs once,
// before the host is given the menus.
menus_init :: proc(w: ^Window) {
	titles := MENU_TITLES
	menus := COMMAND_MENU
	for menu in Menu {
		first, last := -1, -1
		for command in Command {
			if menus[command] == menu {
				if first < 0 {
					first = int(command)
				}
				last = int(command)
			}
		}
		items := w.menus.bar_items[:]
		w.menus.bar[int(menu)] = {text = titles[menu], items = items[first:last + 1]}
	}
}

// menus_sync gives each slide a row menu, frees the slot of a slide that
// is gone, and brings every item's ID, text and availability up to date.
// It runs in the frame builder, the one place the host lets them change.
menus_sync :: proc(w: ^Window) {
	order, count := deck.slide_order(w.doc)
	present :: proc(order: []deck.Slide_Id, slide: deck.Slide_Id) -> bool {
		for s in order {
			if s == slide {
				return true
			}
		}
		return false
	}
	for &slide in w.menus.row_slide {
		if slide != 0 && !present(order[:count], slide) {
			slide = 0
		}
	}
	for slide in order[:count] {
		bound := false
		for owner in w.menus.row_slide {
			if owner == slide {
				bound = true
				break
			}
		}
		if bound {
			continue
		}
		for &owner in w.menus.row_slide {
			if owner == 0 {
				owner = slide
				break
			}
		}
	}

	roles := COMMAND_ROLES
	for command in Command {
		w.menus.bar_items[int(command)] = {
			info    = {id = command_id(w, command)^, role = roles[command]},
			text    = command_label(w, command),
			enabled = command_available(w, command),
		}
	}
	labels := SLIDE_COMMAND_LABELS
	slide_roles := SLIDE_COMMAND_ROLES
	for slot in 0 ..< deck.MAX_SLIDES {
		slide := w.menus.row_slide[slot]
		target: dagda.Object_Id
		if slide != 0 {
			title, _ := deck.find_title(w.doc, slide, deck.ROLE_TITLE)
			target = title.object.id
		}
		for command in Slide_Command {
			w.menus.row_items[slot][int(command)] = {
				info    = {id = w.menus.row_ids[slot][command], role = slide_roles[command]},
				text    = labels[command],
				enabled = slide != 0 && slide_command_available(w, slide, command),
			}
		}
		// A free slot's target is no element, so it never opens.
		w.menus.rows[slot] = {target_id = target, items = w.menus.row_items[slot][:]}
	}
	file_sync(w)
}

// toolbar_elements writes the toolbar's buttons into out and returns how
// many: none while it is hidden.
toolbar_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	if w.toolbar_hidden || w.presenting {
		return 0
	}
	bounds := TOOLBAR_BOUNDS
	roles := TOOLBAR_ROLES
	for command, i in TOOLBAR_COMMANDS {
		text := command_label(w, command)
		available := command_available(w, command)
		// The toolbar says why there is no adding, as the control did.
		if command == .Add_Slide && !available {
			text = DECK_FULL_LABEL
		}
		out[n] = {
			info   = {id = w.toolbar_ids[i], role = roles[i]},
			kind   = available ? .Button : .Label,
			text   = text,
			bounds = bounds[i],
		}
		n += 1
	}
	return
}
