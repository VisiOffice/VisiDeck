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
	Export_PDF,
	Export_PPTX,
	Undo,
	Redo, Cut, Copy, Paste,
	Shape_Delete, Duplicate_Box,
	Toggle_Toolbar,
	Toggle_Notes,
	Present,
	Present_First,
	Slide_Sorter,
	Add_Slide,
	Duplicate,
	Move_Up,
	Move_Down,
	Delete, Layout, Reset,
	Rectangle, Ellipse, Line, Picture, Text_Box,
	Office_Light, Office_Dark, Slate, Ocean, Sand, Default_Font,
	Bold, Italic, Underline, Align_Left, Align_Center, Align_Right, Bullets, Increase_Indent, Decrease_Indent, Smaller_Text, Larger_Text, Font_Family, Point_Size, Text_Color, Shape_Fill, Shape_Outline,
	Front, Back, Forward, Backward, Fill_Slide, Center_On_Slide, Middle_On_Slide,
	Getting_Started, Keyboard_Shortcuts, Report_Problem, About,
}

Menu :: enum {
	File,
	Edit,
	View,
	Slide,
	Insert,
	Design, Format, Arrange,
	Help,
}

MENU_TITLES :: [Menu]string {
	.File  = "File",
	.Insert = "Insert", .Arrange = "Arrange",
	.Design = "Design", .Format = "Format",
	.Edit  = "Edit",
	.View  = "View",
	.Slide = "Slide",
	.Help  = "Help",
}

// Which menu a command is in. Every command is in exactly one, and the
// commands of a menu are next to each other in Command, in the order the
// menu lists them.
COMMAND_MENU :: [Command]Menu {
	.Center_On_Slide=.Arrange, .Middle_On_Slide=.Arrange,
	.Default_Font=.Design, .Font_Family=.Format,.Point_Size=.Format,.Text_Color=.Format,.Shape_Fill=.Format,.Shape_Outline=.Format,
	.Slide_Sorter = .View,
	.Smaller_Text = .Format, .Larger_Text = .Format, .Bold = .Format, .Italic = .Format, .Underline = .Format, .Align_Left = .Format, .Align_Center = .Format, .Align_Right = .Format, .Bullets = .Format, .Increase_Indent = .Format, .Decrease_Indent = .Format,
	.Office_Light=.Design, .Office_Dark=.Design, .Slate=.Design, .Ocean=.Design, .Sand=.Design,
	.Rectangle=.Insert, .Ellipse=.Insert, .Line=.Insert, .Picture=.Insert,
	.Shape_Delete = .Edit, .Duplicate_Box = .Edit, .Text_Box = .Insert, .Forward = .Arrange, .Backward = .Arrange, .Front = .Arrange, .Back = .Arrange, .Fill_Slide = .Arrange,
	.New            = .File,
	.Open           = .File,
	.Save           = .File,
	.Save_As        = .File,
	.Export_PDF     = .File,
	.Export_PPTX    = .File,
	.Undo           = .Edit,
	.Cut=.Edit, .Copy=.Edit, .Paste=.Edit,
	.Redo           = .Edit,
	.Toggle_Toolbar = .View,
	.Toggle_Notes   = .View,
	.Present        = .View,
	.Present_First  = .View,
	.Add_Slide      = .Slide,
	.Duplicate      = .Slide,
	.Move_Up        = .Slide,
	.Move_Down      = .Slide,
	.Delete         = .Slide,
	.Layout = .Slide, .Reset = .Slide,
	.Getting_Started = .Help,
	.Keyboard_Shortcuts = .Help,
	.Report_Problem = .Help,
	.About = .Help,
}

// The toolbar's commands, left to right.
TOOLBAR_COMMANDS :: [?]Command{.Save, .Undo, .Add_Slide, .Present, .Bold, .Italic, .Underline, .Align_Left, .Align_Center, .Align_Right, .Bullets, .Increase_Indent, .Decrease_Indent, .Front, .Back, .Forward, .Backward, .Fill_Slide}

// The role a driver finds a command by: its menu item's. The six that
// were controls before there was a menu keep the roles they had. A
// menu item is listed whether or not its menu is open, so each of these
// is in every frame a driver sees exactly once, whatever the toolbar
// shows.
COMMAND_ROLES :: [Command]string {
	.Center_On_Slide="arrange.center_on_slide", .Middle_On_Slide="arrange.middle_on_slide",
	.Default_Font="design.default_font",.Font_Family="format.font_family",.Point_Size="format.point_size",.Text_Color="format.text_color",.Shape_Fill="format.shape_fill",.Shape_Outline="format.shape_outline",
	.Cut="edit.cut", .Copy="edit.copy", .Paste="edit.paste",
	.Slide_Sorter = "view.slide_sorter",
	.Smaller_Text = "format.smaller_text", .Larger_Text = "format.larger_text", .Bold = "format.bold", .Italic = "format.italic", .Underline = "format.underline", .Align_Left = "format.align_left", .Align_Center = "format.align_center", .Align_Right = "format.align_right", .Bullets = "format.bullets", .Increase_Indent = "format.increase_indent", .Decrease_Indent = "format.decrease_indent",
	.Office_Light="design.office_light", .Office_Dark="design.office_dark", .Slate="design.slate", .Ocean="design.ocean", .Sand="design.sand",
	.Rectangle="insert.rectangle", .Ellipse="insert.ellipse", .Line="insert.line", .Picture="insert.picture",
	.Text_Box = "insert.text_box", .Duplicate_Box = "object.duplicate", .Front = "arrange.bring_to_front", .Back = "arrange.send_to_back",
	.Fill_Slide="picture.fill_slide", .Shape_Delete="shape.delete", .Forward="shape.bring_forward", .Backward="shape.send_backward",
	.New            = ROLE_NEW,
	.Open           = ROLE_OPEN,
	.Save           = ROLE_SAVE,
	.Save_As        = ROLE_SAVE_AS,
	.Export_PDF     = ROLE_EXPORT_PDF,
	.Export_PPTX    = ROLE_EXPORT_PPTX,
	.Undo           = ROLE_UNDO,
	.Redo           = ROLE_REDO,
	.Toggle_Toolbar = ROLE_TOGGLE_TOOLBAR,
	.Toggle_Notes   = ROLE_TOGGLE_NOTES,
	.Present        = ROLE_PRESENT,
	.Present_First  = "view.present_first",
	.Add_Slide      = ROLE_ADD_SLIDE,
	.Duplicate      = ROLE_DUPLICATE,
	.Move_Up        = ROLE_MOVE_UP,
	.Move_Down      = ROLE_MOVE_DOWN,
	.Delete         = "deck.delete_slide",
	.Layout = "slide.layout", .Reset = "slide.reset",
	.Getting_Started = "help.getting_started",
	.Keyboard_Shortcuts = "help.keyboard_shortcuts",
	.Report_Problem = "help.report_problem",
	.About = "help.about",
}

// A toolbar button is a second place to reach a command, with a role of
// its own so that a command's role still names one element.
TOOLBAR_ROLES :: [len(TOOLBAR_COMMANDS)]string{"toolbar.save", "toolbar.undo", "toolbar.add_slide", "toolbar.present", "toolbar.bold", "toolbar.italic", "toolbar.underline", "toolbar.align_left", "toolbar.align_center", "toolbar.align_right", "toolbar.bullets", "toolbar.increase_indent", "toolbar.decrease_indent", "toolbar.front", "toolbar.back", "toolbar.forward", "toolbar.backward", "toolbar.fill_slide"}

ROLE_UNDO :: "deck.undo"
ROLE_REDO :: "deck.redo"
ROLE_NEW :: "file.new"
ROLE_OPEN :: "file.open"
ROLE_TOGGLE_TOOLBAR :: "view.toggle_toolbar"
ROLE_PRESENT :: "view.present"

DELETE_LABEL :: "Delete Slide"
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
TOOLBAR_BOUNDS :: [len(TOOLBAR_COMMANDS)]dagda.Rect {
	{12, TOOLBAR_Y, 68, TOOLBAR_HEIGHT},
	{84, TOOLBAR_Y, 64, TOOLBAR_HEIGHT},
	{152, TOOLBAR_Y, 108, TOOLBAR_HEIGHT},
	{264, TOOLBAR_Y, 86, TOOLBAR_HEIGHT},
	{354, TOOLBAR_Y, 32, TOOLBAR_HEIGHT},
	{390, TOOLBAR_Y, 32, TOOLBAR_HEIGHT},
	{426, TOOLBAR_Y, 32, TOOLBAR_HEIGHT},
	{462, TOOLBAR_Y, 38, TOOLBAR_HEIGHT},
	{504, TOOLBAR_Y, 58, TOOLBAR_HEIGHT},
	{566, TOOLBAR_Y, 45, TOOLBAR_HEIGHT},
	{615, TOOLBAR_Y, 65, TOOLBAR_HEIGHT},
	{684, TOOLBAR_Y, 44, TOOLBAR_HEIGHT},
	{732, TOOLBAR_Y, 44, TOOLBAR_HEIGHT},
	{354, TOOLBAR_Y, 126, TOOLBAR_HEIGHT},
	{484, TOOLBAR_Y, 120, TOOLBAR_HEIGHT},
	{608, TOOLBAR_Y, 132, TOOLBAR_HEIGHT},
	{744, TOOLBAR_Y, 143, TOOLBAR_HEIGHT},
	{891, TOOLBAR_Y, 96, TOOLBAR_HEIGHT},
}

// The commands on an outline row's context menu, in its order. They act
// on that row's slide, which need not be the selected one.
Slide_Command :: enum {
	Duplicate,
	Move_Up,
	Move_Down,
	Delete,
}

SLIDE_COMMAND_LABELS :: [Slide_Command]string {
	.Duplicate = "Duplicate Slide",
	.Move_Up   = MOVE_UP_LABEL,
	.Move_Down = MOVE_DOWN_LABEL,
	.Delete    = DELETE_LABEL,
}

// Every visible row has these four items. Rows share each role,
// as they share the title role; a driver acting on a particular slide
// uses the Slide menu's commands, which act on the selected one.
SLIDE_COMMAND_ROLES :: [Slide_Command]string {
	.Duplicate = "outline.duplicate_slide",
	.Move_Up   = "outline.move_up",
	.Move_Down = "outline.move_down",
	.Delete    = "outline.delete_slide",
}

FILE_COMMAND_COUNT :: int(Command.Export_PPTX) + 1

// The host borrows these arrays for the run. Only visible rows have a
// declared menu. Its item IDs belong to the slide across page changes.
Menus :: struct {
	clipboard_ids: [3]dagda.Object_Id,
	checks: [len(deck.Theme)+1+len(LAYOUT_PRESETS)]dagda.Menu_Check,
	bar:        [len(Menu)]sdlhost.Menu,
	bar_items:  [len(Command)]sdlhost.Menu_Item,
	file_items: [FILE_COMMAND_COUNT + RECENT_MAX]sdlhost.Menu_Item,
	rows: []sdlhost.Context_Menu,
	objects: ^Object_Menus,
	row_items:  [2*OUTLINE_PAGE_SIZE][len(Slide_Command)]sdlhost.Menu_Item,
}

// command_id is where the window keeps the ID of a command's menu item.
command_id :: proc(w: ^Window, command: Command) -> ^dagda.Object_Id {
	switch command {
	case .Default_Font,.Font_Family,.Point_Size,.Text_Color,.Shape_Fill,.Shape_Outline: return &w.appearance.menu_ids[appearance_kind(command)]
	case .Cut, .Copy, .Paste: return &w.menus.clipboard_ids[int(command)-int(Command.Cut)]
	case .Slide_Sorter: return &w.sorter.command
	case .Bold, .Italic, .Underline, .Align_Left, .Align_Center, .Align_Right, .Bullets, .Increase_Indent, .Decrease_Indent: return &w.format.ids[int(command)-int(Command.Bold)]
	case .Center_On_Slide, .Middle_On_Slide, .Smaller_Text, .Larger_Text, .Text_Box, .Duplicate_Box, .Front, .Back, .Fill_Slide, .Shape_Delete, .Forward, .Backward, .Rectangle, .Ellipse, .Line, .Picture:
		return &w.shapes.commands[command]
	case .Office_Light, .Office_Dark, .Slate, .Ocean, .Sand: return &w.theme_ids[command_theme(command)]
	case .Layout: return &w.slide_layout.open_id
	case .Reset: return &w.slide_layout.reset_id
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
	case .Export_PDF:
		return &w.export_pdf_id
	case .Export_PPTX:
		return &w.export_pptx_id
	case .Undo:
		return &w.undo_id
	case .Toggle_Toolbar:
		return &w.toggle_toolbar_id
	case .Toggle_Notes:
		return &w.toggle_notes_id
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
	case .Delete:
		return &w.delete_id
	case .Getting_Started:
		return &w.help.view_ids[HELP_ID_GETTING_STARTED]
	case .Keyboard_Shortcuts:
		return &w.help.view_ids[HELP_ID_SHORTCUTS]
	case .Report_Problem:
		return &w.help.view_ids[HELP_ID_REPORT_PROBLEM]
	case .About:
		return &w.help.view_ids[HELP_ID_ABOUT]
	}
	return nil
}

// command_available is the one availability rule for a command,
// wherever it is shown and whoever asks. Present hides the editor menus.
command_available :: proc(w: ^Window, command: Command) -> bool {
	if w.file.prompt == .Recovery || w.presenting {
		return false
	}
	switch command {
	case .Bullets, .Increase_Indent, .Decrease_Indent:
		field, lo, hi := list_selection(w)
		if field == nil { return false }
		_, indented := list_state(string(field.text), lo, hi)
		return command != .Decrease_Indent || indented
	case .Default_Font,.Font_Family,.Point_Size,.Text_Color,.Shape_Fill,.Shape_Outline: return appearance_available(w,appearance_kind(command))
	case .Cut, .Copy, .Paste:
		state := sdlhost.current_text_command_state()
		if command == .Paste && !state.has_field { return clipboard_picture_type(w) != "" }
		return state.has_field && !state.composing && (command == .Paste ? state.has_clipboard : state.has_selection)
	case .Slide_Sorter: return w.file.prompt == .None && w.choosing == .None
	case .Smaller_Text, .Larger_Text:
		s := deck.slide_by_id(w.doc, w.selected)
		b := deck.text_box(s, active_box(w))
		return w.file.prompt == .None && !w.sorter.active && b != nil && b.live && (command == .Smaller_Text ? b.default_points>1 : b.default_points<400)
	case .Bold, .Italic, .Underline, .Align_Left, .Align_Center, .Align_Right:
		f,_,_ := appearance_selection(w)
		return w.file.prompt == .None && f != nil
	case .Text_Box, .Rectangle, .Ellipse, .Line, .Picture:
		s := deck.slide_by_id(w.doc, w.selected)
		return s != nil && w.file.prompt == .None && w.choosing == .None && deck.layer_count(s) < deck.MAX_LAYERS && !w.sorter.active && (command != .Picture || w.choose != nil)
	case .Center_On_Slide, .Middle_On_Slide, .Shape_Delete, .Duplicate_Box, .Forward, .Backward, .Front, .Back, .Fill_Slide:
		return layer_command_available(w, active_box(w), command)
	case .Layout: return !w.sorter.active && w.file.prompt == .None && w.choosing == .None
	case .Office_Light, .Office_Dark, .Slate, .Ocean, .Sand, .Reset:
		return w.file.prompt == .None && w.choosing == .None && w.selected != 0
	case .New, .Open:
		return w.choosing == .None && w.file.prompt == .None
	case .Redo:
		return deck.redo_depth(w.doc, DESKTOP_AUTHOR) > 0
	case .Save:
		return window_can_save(w) || recovery_needs_save_as(w)
	case .Save_As:
		return window_can_save_as(w)
	case .Export_PDF:
		return window_can_export_pdf(w)
	case .Export_PPTX:
		return window_can_export_pptx(w)
	case .Undo:
		return deck.history_len(w.doc) > 0
	case .Toggle_Notes: return !w.sorter.active
	case .Toggle_Toolbar: return true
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
	case .Delete:
		return slide_command_available(w, w.selected, .Delete)
	case .Getting_Started, .Keyboard_Shortcuts, .Report_Problem, .About:
		return w.file.prompt == .None && w.choosing == .None
	}
	return false
}

// slide_command_available is when a command can act on a given slide,
// from where that slide is now.
slide_command_available :: proc(w: ^Window, slide: deck.Slide_Id, command: Slide_Command) -> bool {
	index, count, found := slide_position(w, slide)
	if !found || w.presenting || w.file.prompt == .Recovery {
		return false
	}
	switch command {
	case .Duplicate:
		return count < deck.MAX_SLIDES
	case .Move_Up:
		return index > 0
	case .Move_Down:
		return index < count - 1
	case .Delete:
		return count > deck.MIN_SLIDES
	}
	return false
}

command_label :: proc(w: ^Window, command: Command) -> string {
	switch command {
	case .Default_Font,.Font_Family,.Point_Size,.Text_Color,.Shape_Fill,.Shape_Outline: return APPEARANCE_NAMES[appearance_kind(command)]
	case .Slide_Sorter: return w.sorter.active ? "Normal View" : "Slide Sorter"
	case .Cut: return "Cut"
	case .Copy: return "Copy"
	case .Paste: return "Paste"
	case .Smaller_Text: return "Smaller Text"
	case .Larger_Text: return "Larger Text"
	case .Center_On_Slide: return "Center on Slide"
	case .Middle_On_Slide: return "Middle on Slide"
	case .Bold: return "Bold"
	case .Italic: return "Italic"
	case .Underline: return "Underline"
	case .Align_Left: return "Align Left"
	case .Align_Center: return "Align Center"
	case .Align_Right: return "Align Right"
	case .Bullets: return "Bullets"
	case .Increase_Indent: return "Increase Indent"
	case .Decrease_Indent: return "Decrease Indent"
	case .Office_Light, .Office_Dark, .Slate, .Ocean, .Sand:
		return theme_label(command_theme(command))
	case .Layout: return "Layout"
	case .Reset: return "Reset Slide"
	case .Rectangle: return "Rectangle"
	case .Ellipse: return "Ellipse"
	case .Line: return "Line"
	case .Picture: return "Picture…"
	case .Text_Box: return "Text Box"
	case .Duplicate_Box: return "Duplicate Text Box"
	case .Front: return "Bring to Front"
	case .Fill_Slide: return "Fill Slide"
	case .Back: return "Send to Back"
	case .Shape_Delete: return "Delete"
	case .Forward: return "Bring Forward"
	case .Backward: return "Send Backward"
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
	case .Export_PDF:
		return EXPORT_PDF_LABEL
	case .Export_PPTX:
		return EXPORT_PPTX_LABEL
	case .Undo:
		return UNDO_LABEL
	case .Toggle_Toolbar:
		return w.toolbar_hidden ? SHOW_TOOLBAR_LABEL : HIDE_TOOLBAR_LABEL
	case .Toggle_Notes:
		return NOTES_LABEL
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
	case .Delete:
		return DELETE_LABEL
	case .Getting_Started:
		return "Getting Started"
	case .Keyboard_Shortcuts:
		return "Keyboard Shortcuts"
	case .Report_Problem:
		return "Report a Problem"
	case .About:
		return "About VisiDeck"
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
	case .Default_Font,.Font_Family,.Point_Size,.Text_Color,.Shape_Fill,.Shape_Outline: w.appearance.panel=appearance_kind(command); return true
	case .Bullets, .Increase_Indent, .Decrease_Indent:
		return list_command(w, command, action_actor(origin))
	case .Cut: return sdlhost.invoke_text_command(.Cut)
	case .Copy: return sdlhost.invoke_text_command(.Copy)
	case .Paste:
		if sdlhost.current_text_command_state().has_field { return sdlhost.invoke_text_command(.Paste) }
		return paste_clipboard_picture(w, action_actor(origin))
	case .Slide_Sorter: return sorter_toggle(w)
	case .Bold, .Italic, .Underline, .Align_Left, .Align_Center, .Align_Right: return format_command(w,command,action_actor(origin))
	case .Center_On_Slide, .Middle_On_Slide, .Smaller_Text, .Larger_Text, .Text_Box, .Duplicate_Box, .Front, .Back, .Fill_Slide, .Shape_Delete, .Forward, .Backward, .Rectangle, .Ellipse, .Line, .Picture:
		return shape_command(w, command, action_actor(origin))
	case .Office_Light, .Office_Dark, .Slate, .Ocean, .Sand:
		return deck.set_theme(w.doc, command_theme(command), action_actor(origin)).changed
	case .Layout:
		return false // The host opens the submenu.
	case .Reset:
		return deck.reset_slide(w.doc, w.selected, action_actor(origin)).changed
	case .New:
		return file_request_new(w)
	case .Open:
		return file_request_open(w)
	case .Save:
		if recovery_needs_save_as(w) {
			return window_save_as(w)
		}
		// Handled whether or not the file was written: a failure is
		// something to show, in the line under the slide.
		window_save(w)
		return true
	case .Save_As:
		return window_save_as(w)
	case .Export_PDF:
		return window_export_pdf(w)
	case .Export_PPTX:
		return window_export_pptx(w)
	case .Undo:
		return undo_for_author(w, action_actor(origin))
	case .Redo:
		return redo_for_author(w, action_actor(origin))
	case .Toggle_Toolbar:
		// How the person's window is laid out is theirs to change.
		if origin == .Driver {
			return false
		}
		w.toolbar_hidden = !w.toolbar_hidden
		return true
	case .Toggle_Notes:
		// Showing or hiding the notes pane belongs to the person's session.
		if origin == .Driver {
			return false
		}
		w.notes_shown = !w.notes_shown
		return true
	case .Present, .Present_First:
		// Like the toolbar, the presentation is the person's view.
		if origin == .Driver {
			return false
		}
		start := w.selected
		if command == .Present_First {
			order, _ := deck.slide_order(w.doc)
			start = order[0]
		}
		focus, had_focus := sdlhost.saved_text_focus()
		if !present_enter(w, start) {
			return false
		}
		if had_focus {
			if field, found := field_snapshot(w, focus.id); found && field.slide == w.selected {
				w.present_focus_id = focus.id
				w.present_focus_slide = field.slide
			}
		}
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
		return slide_command_run(w, w.selected, .Duplicate, origin)
	case .Move_Up:
		return slide_command_run(w, w.selected, .Move_Up, origin)
	case .Move_Down:
		return slide_command_run(w, w.selected, .Move_Down, origin)
	case .Delete:
		return slide_command_run(w, w.selected, .Delete, origin)
	case .Getting_Started, .Keyboard_Shortcuts, .Report_Problem, .About:
		return help_command(w, command)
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
	case .Delete:
		return window_delete(w, slide, action_actor(origin))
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
	if id == w.status_notes_id {
		return command_run(w, .Toggle_Notes, origin), true
	}
	if id == w.status_present_id {
		return command_run(w, .Present, origin), true
	}
	if changed, handled := present_action(w, id, origin); handled {
		return changed, true
	}
	for row, slot in w.menus.rows {
		for item, i in row.items {
			if item.info.id == id {
				if slot >= 2*OUTLINE_PAGE_SIZE {
					s := deck.slide_by_id(w.doc, w.selected)
					target := row.target_id
					if target == headline_id(w, s.title.info.id) { target = s.title.info.id }
					w.box.selected = target
					commands := ARRANGE_COMMANDS
					return run_layer_command(w, target, commands[i], action_actor(origin)), true
				}
				title, err := deck.snapshot(w.doc, w.menus.rows[slot%OUTLINE_PAGE_SIZE].target_id)
				return err == .None && slide_command_run(w, title.slide, Slide_Command(i), origin), true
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

// Rebind the host menus to this frame's rows and command availability.
menus_sync :: proc(w: ^Window) {
	order, _ := deck.slide_order(w.doc)
	roles := COMMAND_ROLES
	for command in Command {
		w.menus.bar_items[int(command)] = {
			info    = {id = command_id(w, command)^, role = roles[command]},
			text    = command_label(w, command),
			enabled = command_available(w, command),
		}
	}
	for id, theme in w.theme_ids {
		w.menus.checks[int(theme)] = {id=id, checked=w.doc.theme == theme}
	}
	w.menus.checks[len(deck.Theme)] = {id=w.toggle_notes_id, checked=w.notes_shown}
	layout_menu_sync(w, w.menus.checks[len(deck.Theme)+1:])
	file := &w.menus.bar[int(Menu.File)]
	n := copy(w.menus.file_items[:], w.menus.bar_items[:FILE_COMMAND_COUNT])
	for i in 0 ..< w.file.recent_count {
		path, _ := file_recent(w, i)
		w.menus.file_items[n] = {
			info = {id = file_id(w, FILE_ID_RECENT_0 + i), role = ROLE_FILE_RECENT},
			text = path, enabled = command_available(w, .Open),
		}
		n += 1
	}
	file.items = w.menus.file_items[:n]
	labels := SLIDE_COMMAND_LABELS
	slide_roles := SLIDE_COMMAND_ROLES
	_, start, end := outline_page(w)
	for &row in w.menus.rows { row = {} }
	for slide, slot in order[start:end] {
		field := w.fields[start + slot]
		for command in Slide_Command {
			w.menus.row_items[slot][int(command)] = {
				info    = {id = field.row_ids[command], role = slide_roles[command]},
				text    = labels[command],
				enabled = slide_command_available(w, slide, command),
			}
		}
		w.menus.rows[slot] = {target_id = field.title, items = w.menus.row_items[slot][:]}
		// The slide number is the keyboard focus target for the same thumbnail.
		alias := slot + OUTLINE_PAGE_SIZE
		roles := [Slide_Command]string{.Duplicate="thumbnail.duplicate_slide", .Delete="thumbnail.delete_slide", .Move_Up="thumbnail.move_up", .Move_Down="thumbnail.move_down"}
		for cmd in Slide_Command {
			item := w.menus.row_items[slot][int(cmd)]
			item.info = {id=item.info.id ~ w.thumbs.mask, role=roles[cmd]}
			w.menus.row_items[alias][int(cmd)] = item
		}
		s := deck.slide_by_id(w.doc, slide)
		w.menus.rows[alias] = {target_id=s.notes.info.id ~ w.thumbs.mask, items=w.menus.row_items[alias][:]}
	}
	object_menu_sync(w)
	file_sync(w)
}

// toolbar_elements writes the toolbar's buttons into out and returns how
// many: none while it is hidden.
toolbar_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	if w.toolbar_hidden || w.presenting {
		return 0
	}
	field, _, _ := appearance_selection(w)
	_, shape, _ := deck.find_shape(w.doc, w.box.selected)
	bounds := TOOLBAR_BOUNDS
	roles := TOOLBAR_ROLES
	for command, i in TOOLBAR_COMMANDS {
		if command >= .Bold && command <= .Decrease_Indent && field == nil { continue }
		if command >= .Front && command <= .Fill_Slide {
			if shape == nil || (command == .Fill_Slide && shape.kind != .Picture) { continue }
		}
		text := command_label(w, command)
		w.tooltips[i] = {id = w.toolbar_ids[i], text = text, command = command_id(w, command)^}
		available := command_available(w, command)
		if command >= .Bold && command <= .Underline {
			slot := int(command)-int(Command.Bold)
			labels := [3]string{"B","I","U"}
			text = labels[slot]
			w.notes_toggle[1+slot] = {id=w.toolbar_ids[i],state=format_button_state(w,1<<uint(slot))}
		}
		if command >= .Align_Left && command <= .Align_Right {
			slot := int(command) - int(Command.Align_Left)
			labels := [3]string{"Left", "Center", "Right"}
			text = labels[slot]
			w.notes_toggle[4+slot] = {id=w.toolbar_ids[i], state=alignment_state(w, command)}
		}
		if command == .Bullets {
			state := dagda.Toggle_State.Off
			if field, lo, hi := list_selection(w); field != nil {
				state, _ = list_state(string(field.text), lo, hi)
			}
			w.notes_toggle[7] = {id=w.toolbar_ids[i], state=state}
		}
		if command == .Increase_Indent { text = "→" }
		if command == .Decrease_Indent { text = "←" }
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
