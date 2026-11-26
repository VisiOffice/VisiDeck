// The window's commands, and the Compact layout that shows them: a
// classic menu bar (File, Edit, View, Slide) over a short toolbar.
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
// Dagda has buttons and labels and no menu of its own. The menu here is
// made of those: a title is a button, an open menu is a column of
// buttons declared after everything they lie over, and an item that is
// not available is a label, as an unavailable control already was. The
// host gives that a mouse and Tab, Enter and Space. It has no arrow-key
// navigation, no Escape, and no way to hand the keyboard back to the
// field it was in; those need the host, and are not imitated here.
package main

import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

Toolbar_Layout :: enum {
	Compact,
}

Command :: enum {
	Save,
	Save_As,
	Undo,
	Toggle_Toolbar,
	Add_Slide,
	Duplicate,
	Move_Up,
	Move_Down,
}

Menu :: enum {
	None,
	File,
	Edit,
	View,
	Slide,
}

MENU_TITLES :: [Menu]string {
	.None  = "",
	.File  = "File",
	.Edit  = "Edit",
	.View  = "View",
	.Slide = "Slide",
}

// Which menu a command is in. Every command is in exactly one.
COMMAND_MENU :: [Command]Menu {
	.Save           = .File,
	.Save_As        = .File,
	.Undo           = .Edit,
	.Toggle_Toolbar = .View,
	.Add_Slide      = .Slide,
	.Duplicate      = .Slide,
	.Move_Up        = .Slide,
	.Move_Down      = .Slide,
}

// The toolbar's commands, left to right.
TOOLBAR_COMMANDS :: [3]Command{.Save, .Undo, .Add_Slide}

// The role a driver finds a command by. The six that were controls
// before there was a menu keep the roles they had.
COMMAND_ROLES :: [Command]string {
	.Save           = ROLE_SAVE,
	.Save_As        = ROLE_SAVE_AS,
	.Undo           = ROLE_UNDO,
	.Toggle_Toolbar = ROLE_TOGGLE_TOOLBAR,
	.Add_Slide      = ROLE_ADD_SLIDE,
	.Duplicate      = ROLE_DUPLICATE,
	.Move_Up        = ROLE_MOVE_UP,
	.Move_Down      = ROLE_MOVE_DOWN,
}

ROLE_UNDO :: "deck.undo"
ROLE_TOGGLE_TOOLBAR :: "view.toggle_toolbar"
ROLE_MENU_TITLE :: "menu.title"
// A menu item for a command whose own element is on the toolbar.
ROLE_MENU_ITEM :: "menu.item"

UNDO_LABEL :: "Undo"
HIDE_TOOLBAR_LABEL :: "Hide Toolbar"
SHOW_TOOLBAR_LABEL :: "Show Toolbar"

// The menu bar is across the top, the toolbar under it. An open menu
// hangs from its title over whatever is below.
MENU_BAR_HEIGHT :: f32(32)
MENU_TITLE :: dagda.Rect{x = 16, y = 2, width = 64, height = 28}
MENU_TITLE_STEP :: f32(72)
MENU_ITEM_WIDTH :: f32(200)
MENU_ITEM_HEIGHT :: f32(32)
TOOLBAR_Y :: f32(36)
TOOLBAR_HEIGHT :: f32(32)
// How far everything under the toolbar moves up when it is hidden.
TOOLBAR_STEP :: f32(36)
TOOLBAR_BOUNDS :: [3]dagda.Rect {
	{x = 16, y = TOOLBAR_Y, width = 88, height = TOOLBAR_HEIGHT},
	{x = 112, y = TOOLBAR_Y, width = 88, height = TOOLBAR_HEIGHT},
	{x = 208, y = TOOLBAR_Y, width = 152, height = TOOLBAR_HEIGHT},
}
// Where a command's element is kept while nothing shows it: beside the
// canvas, where it is not painted and cannot be clicked. A driver still
// finds it by its role and invokes it, with no menu opening on the
// person's screen.
PARKED :: dagda.Rect{x = WINDOW_SIZE.width + 16, y = 0, width = MENU_ITEM_WIDTH, height = MENU_ITEM_HEIGHT}

menu_title_bounds :: proc(menu: Menu) -> dagda.Rect {
	bounds := MENU_TITLE
	bounds.x += f32(int(menu) - 1) * MENU_TITLE_STEP
	return bounds
}

// command_id is where the window keeps the ID of a command's own
// element, the one that carries the command's role.
command_id :: proc(w: ^Window, command: Command) -> ^dagda.Object_Id {
	switch command {
	case .Save:
		return &w.save_id
	case .Save_As:
		return &w.save_as_id
	case .Undo:
		return &w.undo_id
	case .Toggle_Toolbar:
		return &w.toggle_toolbar_id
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

on_toolbar :: proc(command: Command) -> bool {
	for shown in TOOLBAR_COMMANDS {
		if shown == command {
			return true
		}
	}
	return false
}

// command_available is the one availability rule for a command,
// wherever it is shown and whoever asks.
command_available :: proc(w: ^Window, command: Command) -> bool {
	index, count, found := selected_position(w)
	switch command {
	case .Save:
		return window_can_save(w)
	case .Save_As:
		return window_can_save_as(w)
	case .Undo:
		return deck.history_len(w.doc) > 0
	case .Toggle_Toolbar:
		return true
	case .Add_Slide, .Duplicate:
		return count < deck.MAX_SLIDES
	case .Move_Up:
		return found && index > 0
	case .Move_Down:
		return found && index < count - 1
	}
	return false
}

command_label :: proc(w: ^Window, command: Command) -> string {
	switch command {
	case .Save:
		return SAVE_LABEL
	case .Save_As:
		return SAVE_AS_LABEL
	case .Undo:
		return UNDO_LABEL
	case .Toggle_Toolbar:
		return w.toolbar_hidden ? SHOW_TOOLBAR_LABEL : HIDE_TOOLBAR_LABEL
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
	case .Save:
		// Handled whether or not the file was written: a failure is
		// something to show, in the line under the slide.
		window_save(w)
		return true
	case .Save_As:
		return window_save_as(w)
	case .Undo:
		return deck.undo(w.doc, action_actor(origin)).err == .None
	case .Toggle_Toolbar:
		// How the person's window is laid out is theirs to change.
		if origin == .Driver {
			return false
		}
		w.toolbar_hidden = !w.toolbar_hidden
		return true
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
		return window_duplicate_selected(w, origin)
	case .Move_Up:
		return window_move_selected(w, -1, action_actor(origin))
	case .Move_Down:
		return window_move_selected(w, +1, action_actor(origin))
	}
	return false
}

// menu_element reports whether an ID is part of the menu as it is drawn
// now: a title, or an item of the open menu.
menu_element :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	for title in w.menu_ids {
		if id == title {
			return true
		}
	}
	if w.open_menu == .None {
		return false
	}
	menus := COMMAND_MENU
	for command in Command {
		if menus[command] == w.open_menu && (id == command_id(w, command)^ || id == w.item_ids[command]) {
			return true
		}
	}
	return false
}

// menu_action handles an activation of a menu title or of a command's
// element, from the toolbar, an open menu or a driver. handled is false
// for any other ID.
//
// A title opens its menu, closes it if it is the one open, and replaces
// another that is. Doing a command from the person's side closes the
// open menu. A driver's activation leaves the person's menu as it is,
// open or closed, and cannot open one.
menu_action :: proc(w: ^Window, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	for menu in Menu {
		if menu != .None && id == w.menu_ids[menu] {
			if origin == .Driver {
				return false, true
			}
			w.open_menu = w.open_menu == menu ? .None : menu
			return true, true
		}
	}
	for command in Command {
		if id != command_id(w, command)^ && id != w.item_ids[command] {
			continue
		}
		changed = command_run(w, command, origin)
		if origin != .Driver && w.open_menu != .None {
			w.open_menu = .None
			changed = true
		}
		return changed, true
	}
	return false, false
}

// menu_elements writes the toolbar, the menu bar, the open menu and the
// parked commands into out, in that order, and returns how many. They go
// after everything else in the frame: a later element is painted over an
// earlier one and is the one a click reaches, which is what lets an open
// menu lie over the toolbar, the outline and the slide. An open menu's
// items follow their title, so Tab goes from a title into its menu.
menu_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	put :: proc(w: ^Window, out: []dagda.Canvas_Element, n: ^int, id: dagda.Object_Id, role: string, command: Command, text: string, bounds: dagda.Rect) {
		kind: dagda.Element_Kind = command_available(w, command) ? .Button : .Label
		out[n^] = {info = {id = id, role = role}, kind = kind, text = text, bounds = bounds}
		n^ += 1
	}
	roles := COMMAND_ROLES
	menus := COMMAND_MENU
	titles := MENU_TITLES
	// Which commands have their own element on the toolbar.
	shown: [Command]bool
	if !w.toolbar_hidden {
		bounds := TOOLBAR_BOUNDS
		for command, i in TOOLBAR_COMMANDS {
			text := command_label(w, command)
			// The toolbar says why there is no adding, as the control did.
			if command == .Add_Slide && !command_available(w, command) {
				text = DECK_FULL_LABEL
			}
			put(w, out, &n, command_id(w, command)^, roles[command], command, text, bounds[i])
			shown[command] = true
		}
	}
	for menu in Menu {
		if menu == .None {
			continue
		}
		title := menu_title_bounds(menu)
		out[n] = {info = {id = w.menu_ids[menu], role = ROLE_MENU_TITLE}, kind = .Button, text = titles[menu], bounds = title}
		n += 1
		if menu != w.open_menu {
			continue
		}
		item := dagda.Rect{x = title.x, y = MENU_BAR_HEIGHT, width = MENU_ITEM_WIDTH, height = MENU_ITEM_HEIGHT}
		for command in Command {
			if menus[command] != menu {
				continue
			}
			// The item is the command's own element unless the toolbar
			// already has that.
			if shown[command] {
				put(w, out, &n, w.item_ids[command], ROLE_MENU_ITEM, command, command_label(w, command), item)
			} else {
				put(w, out, &n, command_id(w, command)^, roles[command], command, command_label(w, command), item)
				shown[command] = true
			}
			item.y += MENU_ITEM_HEIGHT
		}
	}
	parked := PARKED
	for command in Command {
		// The toolbar's show and hide is the person's own; a driver has
		// no use for it while its menu is closed.
		if shown[command] || command == .Toggle_Toolbar {
			continue
		}
		put(w, out, &n, command_id(w, command)^, roles[command], command, command_label(w, command), parked)
		parked.y += MENU_ITEM_HEIGHT + 8
	}
	return
}
