// The window's commands, and the Compact layout that shows them: a
// classic menu bar (File, Edit, View, Slide) over a short toolbar, and a
// context menu on each outline row.
//
// The names follow VisiGrid, which has a Compact toolbar layout and a
// Ribbon one, and a Show/Hide Toolbar command in its View menu. View >
// Toolbar Layout chooses between them (toolbar_layout.odin); both show the
// same commands.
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

import sdl "vendor:sdl3"

import "core:math"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"


Command :: enum {
	New,
	Open,
	Save,
	Save_As,
	Export,
	Export_PDF,
	Export_PPTX,
	Export_PNG,
	Undo,
	Redo, Cut, Copy, Paste, Paste_Plain, Format_Painter,
	Shape_Delete, Duplicate_Box, Select, Find, Replace, Review_Agent_Edits,
	Toggle_Toolbar,
	Toggle_Notes,
	Toggle_Selection_Pane,
	Layers,
	View_Comments,
	Zoom_In,
	Zoom_Out,
	Zoom_Fit,
	Present,
	Present_First,
	Use_Presenter_View,
	Audience_Display,
	Slide_Sorter,
	Slide_Master,
	Ruler, Snap_Menu,
	Grid_Guides, Show_Grid, Show_Guides, Grid_Spacing, Add_Vertical_Guide, Add_Horizontal_Guide,
	Snap_Objects, Snap_Slide, Snap_Guides, Snap_Grid,
	Appearance_Menu, Appearance_System, Appearance_Light, Appearance_Dark,
	Toolbar_Layout_Menu, Toolbar_Compact, Toolbar_Ribbon, Collapse_Ribbon,
	Add_Slide,
	Duplicate,
	Move_Up,
	Move_Down,
	Delete, Layout, Reset, Hide_Slide,
	Rectangle, Ellipse, Line, Shapes_Menu, Picture, Text_Box, Symbol, Header_Footer, Date_Time, Slide_Number, Insert_Placeholder, Insert_Comment, Link, Remove_Link,
	Office_Light, Office_Dark, Slate, Ocean, Sand, Default_Font, Format_Background, Slide_Size_Menu,
	Bold, Italic, Underline, Strikethrough, Highlight, Clear_Formatting, Change_Case, Sentence_Case, Lowercase, Uppercase, Capitalize_Words, Align_Left, Align_Center, Align_Right, List_Menu, Bullets, Numbering, Increase_Indent, Decrease_Indent, Smaller_Text, Larger_Text, Font_Family, Point_Size, Text_Color, Shape_Fill, Shape_Outline, Text_Valign, Text_Top, Text_Middle, Text_Bottom,
	Front, Back, Forward, Backward, Fill_Slide, Center_On_Slide, Middle_On_Slide, Align_Left_Edge, Align_Right_Edge, Align_Top, Align_Bottom, Distribute_Horizontal, Distribute_Vertical, Lock, Group, Ungroup, Stack_Layout, Rotate_Menu,
	// Arrange's last items (#82); Crop and Fit's submenu follows them, outside
	// every menu bar range.
	Crop_Menu, Size_Position, Alt_Text,
	Crop, Crop_Fill, Crop_Fit, Aspect_1_1, Aspect_4_3, Aspect_3_2, Aspect_16_9, Aspect_3_4, Aspect_2_3, Aspect_9_16, Reset_Picture,
	// Design > Slide Size's submenu (#23), outside every menu bar range too.
	Slide_Size_Wide, Slide_Size_Standard, Slide_Size_Custom,
	// Insert > Shapes's submenu (#53), outside every menu bar range too.
	Rounded_Rectangle, Triangle, Right_Arrow, Left_Arrow, Up_Arrow, Down_Arrow, Chevron, Star, Callout,
	// Arrange > Rotate's submenu, outside every menu bar range too.
	Rotate_Right, Rotate_Left, Flip_Horizontal, Flip_Vertical,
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
	.Align_Left_Edge = .Arrange, .Align_Right_Edge = .Arrange, .Align_Top = .Arrange, .Align_Bottom = .Arrange, .Distribute_Horizontal = .Arrange, .Distribute_Vertical = .Arrange, .Lock = .Arrange, .Group = .Arrange, .Ungroup = .Arrange, .Stack_Layout = .Arrange,
	.Rotate_Menu = .Arrange, .Rotate_Right = .Format, .Rotate_Left = .Format, .Flip_Horizontal = .Format, .Flip_Vertical = .Format,
	.Center_On_Slide=.Arrange, .Middle_On_Slide=.Arrange,
	.Default_Font=.Design, .Format_Background=.Design, .Font_Family=.Format,.Point_Size=.Format,.Text_Color=.Format,.Shape_Fill=.Format,.Shape_Outline=.Format,
	.Text_Valign=.Format, .Text_Top=.Format, .Text_Middle=.Format, .Text_Bottom=.Format,
	.Crop_Menu=.Arrange, .Crop=.Format, .Aspect_1_1=.Format, .Aspect_4_3=.Format, .Aspect_3_2=.Format, .Aspect_16_9=.Format, .Aspect_3_4=.Format, .Aspect_2_3=.Format, .Aspect_9_16=.Format, .Crop_Fill=.Format, .Crop_Fit=.Format, .Reset_Picture=.Format, .Size_Position=.Arrange, .Alt_Text=.Arrange,
	.Strikethrough=.Format, .Highlight=.Format, .Clear_Formatting=.Format, .Change_Case=.Format, .Sentence_Case=.Format, .Lowercase=.Format, .Uppercase=.Format, .Capitalize_Words=.Format, .Numbering=.Format, .List_Menu=.Format,
	.Slide_Sorter = .View, .Slide_Master = .View,
	.Grid_Guides = .View, .Show_Grid = .View, .Show_Guides = .View, .Grid_Spacing = .View, .Add_Vertical_Guide = .View, .Add_Horizontal_Guide = .View,
	.Ruler = .View, .Snap_Menu = .View, .Snap_Objects = .View, .Snap_Slide = .View, .Snap_Guides = .View, .Snap_Grid = .View,
	.Appearance_Menu = .View, .Appearance_System = .View, .Appearance_Light = .View, .Appearance_Dark = .View,
	.Toolbar_Layout_Menu = .View, .Toolbar_Compact = .View, .Toolbar_Ribbon = .View, .Collapse_Ribbon = .View,
	.Smaller_Text = .Format, .Larger_Text = .Format, .Bold = .Format, .Italic = .Format, .Underline = .Format, .Align_Left = .Format, .Align_Center = .Format, .Align_Right = .Format, .Bullets = .Format, .Increase_Indent = .Format, .Decrease_Indent = .Format,
	.Office_Light=.Design, .Office_Dark=.Design, .Slate=.Design, .Ocean=.Design, .Sand=.Design,
	.Slide_Size_Menu=.Design, .Slide_Size_Wide=.Format, .Slide_Size_Standard=.Format, .Slide_Size_Custom=.Format,
	.Shapes_Menu=.Insert, .Rounded_Rectangle=.Format, .Triangle=.Format, .Right_Arrow=.Format, .Left_Arrow=.Format, .Up_Arrow=.Format, .Down_Arrow=.Format, .Chevron=.Format, .Star=.Format, .Callout=.Format,
	.Rectangle=.Insert, .Ellipse=.Insert, .Line=.Insert, .Picture=.Insert, .Symbol=.Insert, .Header_Footer=.Insert, .Date_Time=.Insert, .Slide_Number=.Insert, .Insert_Placeholder=.Insert, .Insert_Comment=.Insert, .Link=.Insert, .Remove_Link=.Insert,
	.Shape_Delete = .Edit, .Duplicate_Box = .Edit, .Select = .Edit, .Find = .Edit, .Replace = .Edit, .Review_Agent_Edits = .Edit, .Text_Box = .Insert, .Forward = .Arrange, .Backward = .Arrange, .Front = .Arrange, .Back = .Arrange, .Fill_Slide = .Arrange,
	.New            = .File,
	.Open           = .File,
	.Save           = .File,
	.Save_As        = .File,
	.Export         = .File,
	.Export_PDF     = .File,
	.Export_PPTX    = .File,
	.Export_PNG     = .File,
	.Undo           = .Edit,
	.Cut=.Edit, .Copy=.Edit, .Paste=.Edit, .Paste_Plain=.Edit, .Format_Painter=.Edit,
	.Redo           = .Edit,
	.Toggle_Toolbar        = .View,
	.Toggle_Notes          = .View,
	.Toggle_Selection_Pane = .View,
	.Layers                = .View,
	.View_Comments         = .View,
	.Zoom_In               = .View,
	.Zoom_Out              = .View,
	.Zoom_Fit              = .View,
	.Present               = .View,
	.Present_First         = .View,
	.Use_Presenter_View    = .View,
	.Audience_Display      = .View,
	.Add_Slide      = .Slide,
	.Duplicate      = .Slide,
	.Move_Up        = .Slide,
	.Move_Down      = .Slide,
	.Delete         = .Slide,
	.Layout = .Slide, .Reset = .Slide, .Hide_Slide = .Slide,
	.Getting_Started = .Help,
	.Keyboard_Shortcuts = .Help,
	.Report_Problem = .Help,
	.About = .Help,
}

// The toolbar's commands, left to right (Save stays in File menu and Ctrl+S).
TOOLBAR_COMMANDS :: [?]Command{.Undo, .Redo, .Format_Painter, .Add_Slide, .Present, .Bold, .Italic, .Underline, .Align_Left, .Align_Center, .Align_Right, .Bullets, .Increase_Indent, .Decrease_Indent, .Front, .Back, .Forward, .Backward, .Fill_Slide, .Highlight, .Numbering}

// The role a driver finds a command by: its menu item's. The six that
// were controls before there was a menu keep the roles they had. A
// menu item is listed whether or not its menu is open, so each of these
// is in every frame a driver sees exactly once, whatever the toolbar
// shows.
COMMAND_ROLES :: [Command]string {
	.Align_Left_Edge = "arrange.align_left_edge", .Align_Right_Edge = "arrange.align_right_edge", .Align_Top = "arrange.align_top", .Align_Bottom = "arrange.align_bottom", .Distribute_Horizontal = "arrange.distribute_horizontal", .Distribute_Vertical = "arrange.distribute_vertical", .Lock = "arrange.lock", .Group = "arrange.group", .Ungroup = "arrange.ungroup", .Stack_Layout = "arrange.stack_layout",
	.Rotate_Menu = ROLE_ROTATE_MENU, .Rotate_Right = "arrange.rotate_right", .Rotate_Left = "arrange.rotate_left", .Flip_Horizontal = "arrange.flip_horizontal", .Flip_Vertical = "arrange.flip_vertical",
	.Center_On_Slide="arrange.center_on_slide", .Middle_On_Slide="arrange.middle_on_slide",
	.Default_Font="design.default_font",.Format_Background=ROLE_FORMAT_BACKGROUND,.Font_Family="format.font_family",.Point_Size="format.point_size",.Text_Color="format.text_color",.Shape_Fill="format.shape_fill",.Shape_Outline="format.shape_outline",
	.Text_Valign=ROLE_TEXT_VALIGN_MENU, .Text_Top="format.text_top", .Text_Middle="format.text_middle", .Text_Bottom="format.text_bottom",
	.Crop_Menu=ROLE_CROP_MENU, .Crop="picture.crop", .Aspect_1_1="picture.crop_1_1", .Aspect_4_3="picture.crop_4_3", .Aspect_3_2="picture.crop_3_2", .Aspect_16_9="picture.crop_16_9", .Aspect_3_4="picture.crop_3_4", .Aspect_2_3="picture.crop_2_3", .Aspect_9_16="picture.crop_9_16",
	.Crop_Fill="picture.crop_fill", .Crop_Fit="picture.crop_fit", .Reset_Picture="picture.reset", .Size_Position=ROLE_SIZE_MENU, .Alt_Text=ROLE_ALT_TEXT_MENU,
	.Strikethrough="format.strikethrough", .Highlight="format.highlight", .Clear_Formatting="format.clear_formatting", .Change_Case=ROLE_CHANGE_CASE_MENU, .Sentence_Case="format.sentence_case", .Lowercase="format.lowercase", .Uppercase="format.uppercase", .Capitalize_Words="format.capitalize_words", .Numbering="format.numbering", .List_Menu=ROLE_LIST_MENU,
	.Cut="edit.cut", .Copy="edit.copy", .Paste="edit.paste", .Paste_Plain="edit.paste_plain", .Format_Painter="edit.format_painter",
	.Slide_Sorter = "view.slide_sorter", .Slide_Master = "view.slide_master",
	.Grid_Guides = ROLE_GRID_GUIDES_MENU, .Show_Grid = "view.show_grid", .Show_Guides = "view.show_guides", .Grid_Spacing = ROLE_GRID_SPACING_MENU,
	.Add_Vertical_Guide = "view.add_vertical_guide", .Add_Horizontal_Guide = "view.add_horizontal_guide",
	.Ruler = "view.ruler", .Snap_Menu = ROLE_SNAP_MENU, .Snap_Objects = "view.snap_objects", .Snap_Slide = "view.snap_slide", .Snap_Guides = "view.snap_guides", .Snap_Grid = "view.snap_grid",
	.Appearance_Menu = ROLE_APPEARANCE_MENU, .Appearance_System = "view.appearance_system", .Appearance_Light = "view.appearance_light", .Appearance_Dark = "view.appearance_dark",
	.Toolbar_Layout_Menu = ROLE_TOOLBAR_LAYOUT_MENU, .Toolbar_Compact = "view.toolbar_compact", .Toolbar_Ribbon = "view.toolbar_ribbon", .Collapse_Ribbon = ROLE_COLLAPSE_RIBBON,
	.Smaller_Text = "format.smaller_text", .Larger_Text = "format.larger_text", .Bold = "format.bold", .Italic = "format.italic", .Underline = "format.underline", .Align_Left = "format.align_left", .Align_Center = "format.align_center", .Align_Right = "format.align_right", .Bullets = "format.bullets", .Increase_Indent = "format.increase_indent", .Decrease_Indent = "format.decrease_indent",
	.Office_Light="design.office_light", .Office_Dark="design.office_dark", .Slate="design.slate", .Ocean="design.ocean", .Sand="design.sand",
	.Slide_Size_Menu=ROLE_SLIDE_SIZE_MENU, .Slide_Size_Wide="design.slide_size_16_9", .Slide_Size_Standard="design.slide_size_4_3", .Slide_Size_Custom=ROLE_SLIDE_SIZE_CUSTOM,
	.Shapes_Menu=ROLE_SHAPES_MENU, .Rounded_Rectangle="insert.rounded_rectangle", .Triangle="insert.triangle", .Right_Arrow="insert.right_arrow", .Left_Arrow="insert.left_arrow", .Up_Arrow="insert.up_arrow", .Down_Arrow="insert.down_arrow", .Chevron="insert.chevron", .Star="insert.star", .Callout="insert.callout",
	.Rectangle="insert.rectangle", .Ellipse="insert.ellipse", .Line="insert.line", .Picture="insert.picture", .Symbol=ROLE_SYMBOL_MENU, .Header_Footer=ROLE_HEADER_FOOTER_MENU, .Date_Time=ROLE_DATE_TIME_MENU, .Slide_Number=ROLE_SLIDE_NUMBER_MENU, .Insert_Placeholder=ROLE_INSERT_PLACEHOLDER, .Insert_Comment=ROLE_INSERT_COMMENT, .Link=ROLE_LINK_MENU, .Remove_Link=ROLE_REMOVE_LINK_MENU,
	.Text_Box = "insert.text_box", .Duplicate_Box = "object.duplicate", .Select = ROLE_SELECT_MENU, .Find = ROLE_FIND_MENU, .Replace = ROLE_REPLACE_MENU, .Review_Agent_Edits = ROLE_REVIEW_AGENTS_MENU, .Front = "arrange.bring_to_front", .Back = "arrange.send_to_back",
	.Fill_Slide="picture.fill_slide", .Shape_Delete="shape.delete", .Forward="shape.bring_forward", .Backward="shape.send_backward",
	.New            = ROLE_NEW,
	.Open           = ROLE_OPEN,
	.Save           = ROLE_SAVE,
	.Save_As        = ROLE_SAVE_AS,
	.Export         = ROLE_EXPORT_MENU,
	.Export_PDF     = ROLE_EXPORT_PDF,
	.Export_PPTX    = ROLE_EXPORT_PPTX,
	.Export_PNG     = ROLE_EXPORT_PNG,
	.Undo           = ROLE_UNDO,
	.Redo           = ROLE_REDO,
	.Toggle_Toolbar        = ROLE_TOGGLE_TOOLBAR,
	.Toggle_Notes          = ROLE_TOGGLE_NOTES,
	.Toggle_Selection_Pane = ROLE_TOGGLE_SELECTION_PANE,
	.Layers                = ROLE_VIEW_LAYERS,
	.View_Comments         = ROLE_VIEW_COMMENTS,
	.Zoom_In               = ROLE_ZOOM_IN,
	.Zoom_Out              = ROLE_ZOOM_OUT,
	.Zoom_Fit              = ROLE_ZOOM_FIT,
	.Present               = ROLE_PRESENT,
	.Present_First         = "view.present_first",
	.Use_Presenter_View    = ROLE_USE_PRESENTER_VIEW,
	.Audience_Display      = ROLE_AUDIENCE_DISPLAY_MENU,
	.Add_Slide      = ROLE_ADD_SLIDE,
	.Duplicate      = ROLE_DUPLICATE,
	.Move_Up        = ROLE_MOVE_UP,
	.Move_Down      = ROLE_MOVE_DOWN,
	.Delete         = "deck.delete_slide",
	.Layout = "slide.layout", .Reset = "slide.reset", .Hide_Slide = ROLE_HIDE_SLIDE,
	.Getting_Started = "help.getting_started",
	.Keyboard_Shortcuts = "help.keyboard_shortcuts",
	.Report_Problem = "help.report_problem",
	.About = "help.about",
}

// A toolbar button is a second place to reach a command, with a role of
// its own so that a command's role still names one element.
TOOLBAR_ROLES :: [len(TOOLBAR_COMMANDS)]string{"toolbar.undo", "toolbar.redo", "toolbar.format_painter", "toolbar.add_slide", "toolbar.present", "toolbar.bold", "toolbar.italic", "toolbar.underline", "toolbar.align_left", "toolbar.align_center", "toolbar.align_right", "toolbar.bullets", "toolbar.increase_indent", "toolbar.decrease_indent", "toolbar.front", "toolbar.back", "toolbar.forward", "toolbar.backward", "toolbar.fill_slide", "toolbar.highlight", "toolbar.numbering"}

ROLE_UNDO :: "deck.undo"
ROLE_REDO :: "deck.redo"
ROLE_NEW :: "file.new"
ROLE_OPEN :: "file.open"
ROLE_TOGGLE_TOOLBAR :: "view.toggle_toolbar"
ROLE_PRESENT :: "view.present"
ROLE_APPEARANCE_MENU :: "view.appearance"
ROLE_CHANGE_CASE_MENU :: "format.change_case"
ROLE_TEXT_VALIGN_MENU :: "format.vertical_alignment"
ROLE_LIST_MENU :: "format.bullets_numbering"
ROLE_CROP_MENU :: "picture.crop_menu"
ROLE_ROTATE_MENU :: "arrange.rotate"
ROLE_SIZE_MENU :: "format.size_position"

FORMAT_MENU_COUNT :: int(Command.Change_Case) - int(Command.Bold) + 1 + int(Command.List_Menu) - int(Command.Align_Left) + 1 + int(Command.Shape_Outline) - int(Command.Smaller_Text) + 1 + 1

// format_menu_sync lists Format's items, gives Change Case, Bullets and
// Numbering, and Vertical Alignment their submenus, and checks
// Strikethrough, Highlight and Numbering. The submenus keep Format short
// enough for a small window.
format_menu_sync :: proc(w: ^Window, checks: []dagda.Menu_Check) {
	items := w.menus.bar_items[:]
	n := copy(w.menus.format_items[:], items[int(Command.Bold):int(Command.Change_Case) + 1])
	n += copy(w.menus.format_items[n:], items[int(Command.Align_Left):int(Command.List_Menu) + 1])
	n += copy(w.menus.format_items[n:], items[int(Command.Smaller_Text):int(Command.Shape_Outline) + 1])
	w.menus.format_items[n] = items[int(Command.Text_Valign)]
	n += 1
	checks[0] = {id = command_id(w, .Highlight)^, checked = highlight_button_state(w) == .On}
	numbered := false
	if lf, lo, hi := list_selection(w); lf != nil {
		state, _ := field_list_state(lf, lo, hi, true)
		numbered = state == .On
	}
	checks[1] = {id = command_id(w, .Numbering)^, checked = numbered}
	checks[2] = {id = command_id(w, .Strikethrough)^, checked = format_button_state(w, deck.STRIKETHROUGH) == .On}
	if objs := w.menus.objects; objs != nil {
		objs.submenus[CHANGE_CASE_SUBMENU_INDEX] = {item_id = command_id(w, .Change_Case)^, items = items[int(Command.Sentence_Case):int(Command.Capitalize_Words) + 1]}
		objs.submenus[LIST_SUBMENU_INDEX] = {item_id = command_id(w, .List_Menu)^, items = items[int(Command.Bullets):int(Command.Decrease_Indent) + 1]}
		objs.submenus[TEXT_VALIGN_SUBMENU_INDEX] = {item_id = command_id(w, .Text_Valign)^, items = items[int(Command.Text_Top):int(Command.Text_Bottom) + 1]}
		objs.submenus[CROP_SUBMENU_INDEX] = {item_id = command_id(w, .Crop_Menu)^, items = items[int(Command.Crop):int(Command.Reset_Picture) + 1]}
		objs.submenus[ROTATE_SUBMENU_INDEX] = {item_id = command_id(w, .Rotate_Menu)^, items = items[int(Command.Rotate_Right):int(Command.Flip_Vertical) + 1]}
	}
}

DELETE_LABEL :: "Delete Slide"
UNDO_LABEL :: "Undo"
REDO_LABEL :: "Redo"
NEW_LABEL :: "New"
OPEN_LABEL :: "Open"
HIDE_TOOLBAR_LABEL :: "Hide Toolbar"
SHOW_TOOLBAR_LABEL :: "Show Toolbar"

// The host draws its menu bar across the top of the window, this tall.
// The toolbar sits directly beneath it in the window's column layout.
MENU_BAR_HEIGHT :: sdlhost.MENU_BAR_HEIGHT

// The commands on a rail thumbnail's or Slide Sorter tile's context menu, in
// its order. Each item acts on that row's/tile's slide, selecting it first on
// local activation.
Slide_Command :: enum {
	Cut,
	Copy,
	Paste,
	New_Slide,
	Duplicate,
	Delete,
	Layout,
	Reset,
	Hide,
	Move_Up,
	Move_Down,
	Present,
}

SLIDE_COMMAND_LABELS :: [Slide_Command]string {
	.Cut       = "Cut",
	.Copy      = "Copy",
	.Paste     = "Paste",
	.New_Slide = "New Slide",
	.Duplicate = "Duplicate Slide",
	.Delete    = DELETE_LABEL,
	.Layout    = "Layout",
	.Reset     = "Reset Slide",
	.Hide      = HIDE_SLIDE_LABEL,
	.Move_Up   = MOVE_UP_LABEL,
	.Move_Down = MOVE_DOWN_LABEL,
	.Present   = "Present from This Slide",
}

// Every visible row/tile has these items. Rows share each role, as they share
// the title role; a driver acting on the selected slide uses the Slide menu.
SLIDE_COMMAND_ROLES :: [Slide_Command]string {
	.Cut       = "outline.cut_slide",
	.Copy      = "outline.copy_slide",
	.Paste     = "outline.paste_slide",
	.New_Slide = "outline.new_slide",
	.Duplicate = "outline.duplicate_slide",
	.Delete    = "outline.delete_slide",
	.Layout    = "outline.layout_menu",
	.Reset     = "outline.reset_slide",
	.Hide      = "outline.hide_slide",
	.Move_Up   = "outline.move_up",
	.Move_Down = "outline.move_down",
	.Present   = "outline.present",
}

THUMBNAIL_COMMAND_ROLES :: [Slide_Command]string {
	.Cut       = "thumbnail.cut_slide",
	.Copy      = "thumbnail.copy_slide",
	.Paste     = "thumbnail.paste_slide",
	.New_Slide = "thumbnail.new_slide",
	.Duplicate = "thumbnail.duplicate_slide",
	.Delete    = "thumbnail.delete_slide",
	.Layout    = "thumbnail.layout_menu",
	.Reset     = "thumbnail.reset_slide",
	.Hide      = "thumbnail.hide_slide",
	.Move_Up   = "thumbnail.move_up",
	.Move_Down = "thumbnail.move_down",
	.Present   = "thumbnail.present",
}

FILE_COMMAND_COUNT :: int(Command.Export) + 1
VIEW_MENU_COUNT :: int(Command.Grid_Guides) - int(Command.Toggle_Toolbar) + 3
// Check marks: themes, four View toggles, View > Use Presenter View and
// the Audience Display list, the Layout submenu, Slide > Hide Slide and the slide context menu's Hide Slide,
// Grid and Guides, Format > Text at Top / in Middle / at Bottom, View >
// Appearance and Toolbar Layout, the text
// context menu, then each visible row's and thumbnail's Layout submenu and
// Hide Slide.
PRESENTER_VIEW_CHECK :: len(deck.Theme) + 4
AUDIENCE_CHECKS_START :: PRESENTER_VIEW_CHECK + 1
HIDE_CHECK :: AUDIENCE_CHECKS_START + AUDIENCE_DISPLAY_ITEMS + MAX_LAYOUT_CHOICES
GUIDE_CHECKS_START :: HIDE_CHECK + 2
SNAP_CHECKS_START :: GUIDE_CHECKS_START + GUIDE_CHECK_COUNT
VALIGN_CHECKS_START :: SNAP_CHECKS_START + SNAP_CHECK_COUNT
FORMAT_CHECKS_START :: VALIGN_CHECKS_START + 3 // Highlight, Numbering, Strikethrough
APPEARANCE_CHECKS_START :: FORMAT_CHECKS_START + 3
TOOLBAR_CHECKS_START :: APPEARANCE_CHECKS_START + len(APPEARANCE_COMMANDS)
SLIDE_SIZE_CHECKS_START :: TOOLBAR_CHECKS_START + len(TOOLBAR_LAYOUT_COMMANDS)
REVIEW_AGENTS_CHECK :: SLIDE_SIZE_CHECKS_START + 2 // Design > Slide Size; then Edit > Review Agent Edits
TEXT_CHECKS_START :: REVIEW_AGENTS_CHECK + 1
ROW_CHECK_BASE :: TEXT_CHECKS_START + TEXT_MENU_CHECKS_CAP
ROW_HIDE_CHECK_BASE :: ROW_CHECK_BASE + 2*OUTLINE_PAGE_SIZE*MAX_LAYOUT_CHOICES

// The host borrows these arrays for the run. Only visible rows/tiles have a
// declared menu. Its item IDs belong to the slide across page changes.
Menus :: struct {
	clipboard_ids: [4]dagda.Object_Id,
	checks:        [ROW_HIDE_CHECK_BASE + 2*OUTLINE_PAGE_SIZE]dagda.Menu_Check,
	bar:           [len(Menu)]sdlhost.Menu,
	bar_items:     [len(Command)]sdlhost.Menu_Item,
	file_items:    [FILE_COMMAND_COUNT + RECENT_MAX]sdlhost.Menu_Item,
	// View lists its commands up to Grid and Guides, then Appearance and
	// Toolbar Layout; each
	// opens a submenu of the commands after it.
	view_items:    [VIEW_MENU_COUNT]sdlhost.Menu_Item,
	// Format lists its commands with Change Case and Vertical Alignment
	// each opening a submenu of the commands after it.
	format_items:  [FORMAT_MENU_COUNT]sdlhost.Menu_Item,
	rows:          []sdlhost.Context_Menu,
	objects:       ^Object_Menus,
}

// command_id is where the window keeps the ID of a command's menu item.
command_id :: proc(w: ^Window, command: Command) -> ^dagda.Object_Id {
	switch command {
	case .Default_Font,.Font_Family,.Point_Size,.Text_Color,.Shape_Fill,.Shape_Outline: return &w.appearance.menu_ids[appearance_kind(command)]
	case .Cut, .Copy, .Paste, .Paste_Plain: return &w.menus.clipboard_ids[int(command)-int(Command.Cut)]
	case .Format_Painter: return &w.painter.menu_id
	case .Slide_Sorter: return &w.sorter.command
	case .Appearance_Menu, .Appearance_System, .Appearance_Light, .Appearance_Dark:
		return &w.desktop.menu_ids[int(command) - int(Command.Appearance_Menu)]
	case .Toolbar_Layout_Menu, .Toolbar_Compact, .Toolbar_Ribbon, .Collapse_Ribbon:
		return &w.ribbon.menu_ids[int(command) - int(Command.Toolbar_Layout_Menu)]
	case .Slide_Master: return &w.master_view.command
	case .Insert_Placeholder: return &w.master_view.placeholder_command
	case .Grid_Guides, .Show_Grid, .Show_Guides, .Grid_Spacing, .Add_Vertical_Guide, .Add_Horizontal_Guide:
		return &w.guides.ids[GUIDE_ID_COMMANDS + int(command) - int(Command.Grid_Guides)]
	case .Ruler, .Snap_Menu, .Snap_Objects, .Snap_Slide, .Snap_Guides, .Snap_Grid:
		return snap_command_id(w, command)
	case .Bold, .Italic, .Underline: return &w.format.ids[int(command)-int(Command.Bold)]
	case .Align_Left, .Align_Center, .Align_Right: return &w.format.ids[3+int(command)-int(Command.Align_Left)]
	case .Bullets: return &w.format.ids[6]
	case .Increase_Indent, .Decrease_Indent: return &w.format.ids[7+int(command)-int(Command.Increase_Indent)]
	case .Strikethrough, .Highlight, .Clear_Formatting, .Change_Case, .Sentence_Case, .Lowercase, .Uppercase, .Capitalize_Words, .Numbering, .Text_Valign, .List_Menu:
		return &w.shapes.commands[command]
	case .Crop_Menu, .Crop, .Aspect_1_1, .Aspect_4_3, .Aspect_3_2, .Aspect_16_9, .Aspect_3_4, .Aspect_2_3, .Aspect_9_16, .Crop_Fill, .Crop_Fit, .Reset_Picture, .Size_Position, .Alt_Text:
		return &w.shapes.commands[command]
	case .Align_Left_Edge, .Align_Right_Edge, .Align_Top, .Align_Bottom, .Distribute_Horizontal, .Distribute_Vertical, .Lock, .Group, .Ungroup, .Stack_Layout, .Center_On_Slide, .Middle_On_Slide, .Smaller_Text, .Larger_Text, .Text_Box, .Duplicate_Box, .Front, .Back, .Fill_Slide, .Shape_Delete, .Forward, .Backward, .Rectangle, .Ellipse, .Line, .Picture, .Text_Top, .Text_Middle, .Text_Bottom:
		return &w.shapes.commands[command]
	case .Rotate_Menu, .Rotate_Right, .Rotate_Left, .Flip_Horizontal, .Flip_Vertical: return &w.shapes.commands[command]
	case .Slide_Size_Menu, .Slide_Size_Wide, .Slide_Size_Standard, .Slide_Size_Custom: return &w.shapes.commands[command]
	case .Shapes_Menu, .Rounded_Rectangle, .Triangle, .Right_Arrow, .Left_Arrow, .Up_Arrow, .Down_Arrow, .Chevron, .Star, .Callout: return &w.shapes.commands[command]
	case .Office_Light, .Office_Dark, .Slate, .Ocean, .Sand: return &w.theme_ids[command_theme(command)]
	case .Layout: return &w.slide_layout.open_id
	case .Reset: return &w.slide_layout.reset_id
	case .Hide_Slide: return &w.slide_layout.hide_id
	case .Format_Background: return &w.format_bg.command
	case .Header_Footer, .Date_Time, .Slide_Number: return &w.hf.commands[int(command) - int(Command.Header_Footer)]
	case .Insert_Comment: return &w.comments.commands[0]
	case .Link, .Remove_Link: return &w.shapes.commands[command]
	case .View_Comments: return &w.comments.commands[1]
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
	case .Export:
		return &w.export_menu_id
	case .Export_PDF:
		return &w.export_pdf_id
	case .Export_PPTX:
		return &w.export_pptx_id
	case .Export_PNG:
		return &w.export_png_id
	case .Undo:
		return &w.undo_id
	case .Select:
		return &w.selection_pane.select_menu_id
	case .Find:
		return &w.find.storage.view_ids[FIND_ID_MENU_FIND]
	case .Replace:
		return &w.find.storage.view_ids[FIND_ID_MENU_REPLACE]
	case .Review_Agent_Edits:
		return &w.review.agents_command
	case .Toggle_Toolbar:
		return &w.toggle_toolbar_id
	case .Toggle_Notes:
		return &w.toggle_notes_id
	case .Toggle_Selection_Pane:
		return &w.selection_pane.toggle_id
	case .Layers:
		return &w.layers.command_id
	case .Zoom_In:
		return &w.zoom.zoom_in_id
	case .Zoom_Out:
		return &w.zoom.zoom_out_id
	case .Zoom_Fit:
		return &w.zoom.zoom_fit_id
	case .Present:
		return &w.present_id
	case .Present_First:
		return &w.present_first_id
	case .Use_Presenter_View:
		return &w.use_presenter_view_id
	case .Audience_Display:
		return &w.audience_display_id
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
	case .Symbol:
		return &w.symbol.storage.view_ids[SYMBOL_ID_MENU]
	}
	return nil
}

// command_available is the one availability rule for a command,
// wherever it is shown and whoever asks. Present hides the editor menus.
command_available :: proc(w: ^Window, command: Command) -> bool {
	if w.file.prompt == .Recovery || w.presenting {
		return false
	}
	if w.master_view.active {
		if available, handled := master_view_command_available(w, command); handled { return available }
	}
	switch command {
	case .List_Menu:
		field, _, _ := list_selection(w)
		return field != nil
	case .Bullets, .Numbering, .Increase_Indent, .Decrease_Indent:
		field, lo, hi := list_selection(w)
		if field == nil { return false }
		_, indented := list_state(string(field.text), lo, hi)
		return command != .Decrease_Indent || indented
	case .Highlight, .Clear_Formatting:
		f,_,_ := appearance_selection(w)
		return w.file.prompt == .None && f != nil
	case .Change_Case, .Sentence_Case, .Lowercase, .Uppercase, .Capitalize_Words:
		return change_case_available(w)
	case .Default_Font,.Font_Family,.Point_Size,.Text_Color,.Shape_Fill,.Shape_Outline: return appearance_available(w,appearance_kind(command))
	case .Cut, .Copy, .Paste, .Paste_Plain:
		state := sdlhost.current_text_command_state()
		if !state.has_field {
			if command == .Paste_Plain { return false }
			if slide, ok := slide_clipboard_context(w); ok {
				if command == .Cut { return slide_command_available(w, slide, .Cut) }
				if command == .Copy { return slide_command_available(w, slide, .Copy) }
				if command == .Paste {
					if slide_command_available(w, slide, .Paste) { return true }
					return clipboard_picture_type(w) != ""
				}
			}
			if command == .Paste {
				return (!w.sorter.active && object_clipboard_has_data(w)) ||
				       slide_command_available(w, w.selected, .Paste) ||
				       clipboard_picture_type(w) != ""
			}
			if w.box.selected != 0 { return command == .Copy || layer_command_available(w, w.box.selected, .Shape_Delete) || (len(selected_objects(w)) > 1 && selection_has_unlocked(w)) }
		}
		return state.has_field && !state.composing && (command == .Paste || command == .Paste_Plain ? state.has_clipboard : state.has_selection)
	case .Format_Painter:
		return painter_can_activate(w)
	case .Slide_Sorter: return w.file.prompt == .None && w.choosing == .None
	case .Slide_Master: return w.file.prompt == .None && w.choosing == .None && len(w.doc.masters) > 0
	case .Insert_Placeholder: return false // Slide Master view only
	case .Grid_Guides, .Show_Grid, .Show_Guides, .Grid_Spacing, .Add_Vertical_Guide, .Add_Horizontal_Guide:
		return guides_command_available(w, command)
	case .Ruler, .Snap_Menu, .Snap_Objects, .Snap_Slide, .Snap_Guides, .Snap_Grid:
		return snap_command_available(w, command)
	case .Smaller_Text, .Larger_Text:
		return appearance_available(w, .Size)
	case .Text_Valign, .Text_Top, .Text_Middle, .Text_Bottom:
		return w.file.prompt == .None && !w.sorter.active && len(text_valign_targets(w)) > 0
	case .Bold, .Italic, .Underline, .Strikethrough, .Align_Left, .Align_Center, .Align_Right:
		f,_,_ := appearance_selection(w)
		return w.file.prompt == .None && f != nil
	case .Text_Box, .Rectangle, .Ellipse, .Line, .Picture, .Shapes_Menu, .Rounded_Rectangle, .Triangle, .Right_Arrow, .Left_Arrow, .Up_Arrow, .Down_Arrow, .Chevron, .Star, .Callout:
		s := deck.slide_by_id(w.doc, w.selected)
		return s != nil && w.file.prompt == .None && w.choosing == .None && deck.layer_count(s) < deck.MAX_LAYERS && !w.sorter.active && (command != .Picture || w.choose != nil)
	case .Symbol:
		return symbol_has_caret(w)
	case .Align_Left_Edge, .Align_Right_Edge, .Align_Top, .Align_Bottom, .Distribute_Horizontal, .Distribute_Vertical, .Center_On_Slide, .Middle_On_Slide, .Shape_Delete, .Duplicate_Box, .Forward, .Backward, .Front, .Back, .Fill_Slide:
		if command == .Shape_Delete && w.box.multi.count > 1 { return selection_has_unlocked(w) }
		return layer_command_available(w, active_box(w), command)
	case .Lock:
		return lock_available_for(w, lock_targets(w, PERSON))
	case .Group, .Ungroup:
		return group_command_available(w, command)
	case .Stack_Layout:
		return stack_dialog_available(w)
	case .Rotate_Menu, .Rotate_Right, .Rotate_Left, .Flip_Horizontal, .Flip_Vertical:
		return transform_command_available(w, command)
	case .Crop_Menu, .Crop, .Aspect_1_1, .Aspect_4_3, .Aspect_3_2, .Aspect_16_9, .Aspect_3_4, .Aspect_2_3, .Aspect_9_16, .Crop_Fill, .Crop_Fit, .Reset_Picture:
		return crop_command_available(w, command)
	case .Size_Position:
		return size_dialog_available(w)
	case .Alt_Text:
		return alt_text_available(w)
	case .Layout: return w.file.prompt == .None && w.choosing == .None && w.selected != 0
	case .Format_Background: return format_background_available(w) && !w.sorter.active
	case .Header_Footer, .Date_Time, .Slide_Number: return header_footer_available(w)
	case .Insert_Comment, .View_Comments: return comments_available(w)
	case .Link: return link_available(w)
	case .Remove_Link: return remove_link_available(w)
	case .Office_Light, .Office_Dark, .Slate, .Ocean, .Sand, .Reset, .Hide_Slide:
		return w.file.prompt == .None && w.choosing == .None && w.selected != 0
	case .Slide_Size_Menu, .Slide_Size_Wide, .Slide_Size_Standard: return slide_size_command_available(w, command)
	case .Slide_Size_Custom: return slide_size_dialog_available(w)
	case .New, .Open:
		return w.choosing == .None && w.file.prompt == .None
	case .Redo:
		return deck.redo_depth(w.doc, DESKTOP_AUTHOR) > 0
	case .Save:
		return window_can_save(w) || recovery_needs_save_as(w)
	case .Save_As:
		return window_can_save_as(w)
	case .Export:
		return w.file.prompt == .None && w.choosing == .None && (window_can_export_pdf(w) || window_can_export_pptx(w) || window_can_export_png(w))
	case .Export_PDF:
		return window_can_export_pdf(w)
	case .Export_PPTX:
		return window_can_export_pptx(w)
	case .Export_PNG:
		return window_can_export_png(w)
	case .Undo:
		return deck.history_len(w.doc) > 0
	case .Select:
		return !w.sorter.active && w.file.prompt == .None && w.choosing == .None && w.selected != 0
	case .Find, .Replace:
		return !w.sorter.active && w.file.prompt == .None && w.choosing == .None && deck.slide_count(w.doc) > 0
	case .Review_Agent_Edits: return review_agents_available(w)
	case .Toggle_Notes, .Toggle_Selection_Pane: return !w.sorter.active
	case .Layers: return w.layers.open || layers_available(w)
	case .Zoom_In: return !w.sorter.active && zoom_can_in(w)
	case .Zoom_Out: return !w.sorter.active && zoom_can_out(w)
	case .Zoom_Fit: return !w.sorter.active
	case .Toggle_Toolbar: return true
	case .Appearance_Menu, .Appearance_System, .Appearance_Light, .Appearance_Dark: return true
	case .Toolbar_Layout_Menu, .Toolbar_Compact, .Toolbar_Ribbon: return true
	case .Collapse_Ribbon: return w.layout == .Ribbon && !w.toolbar_hidden
	case .Present, .Present_First:
		return deck.slide_count(w.doc) > 0
	case .Use_Presenter_View, .Audience_Display:
		return true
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

focused_thumbnail_slide :: proc(w: ^Window) -> (deck.Slide_Id, bool) {
	path, focused := sdlhost.current_focus_path()
	if !focused || path.count == 0 || path.entries[0].role != "thumbnail.number" {
		return 0, false
	}
	if s, f := deck.field_by_id(w.doc, path.entries[0].id ~ w.thumbs.mask); f != nil && f == &s.notes {
		return s.id, true
	}
	return 0, false
}

// slide_clipboard_context reports whether Edit > Cut/Copy/Paste and Ctrl+X/C/V
// currently target a slide (Slide Sorter, a focused thumbnail number, or an
// active thumbnail-rail navigation state).
slide_clipboard_context :: proc(w: ^Window) -> (deck.Slide_Id, bool) {
	if w.presenting || w.file.prompt != .None {
		return 0, false
	}
	if slide, ok := focused_thumbnail_slide(w); ok {
		return slide, true
	}
	if _, focused := sdlhost.current_focus_path(); focused {
		return 0, false
	}
	if w.sorter.active {
		return w.selected, w.selected != 0 && deck.slide_by_id(w.doc, w.selected) != nil
	}
	if w.thumbs.navigating && w.box.selected == 0 && !sdlhost.current_text_command_state().has_field {
		return w.selected, w.selected != 0 && deck.slide_by_id(w.doc, w.selected) != nil
	}
	return 0, false
}

// slide_command_available is when a command can act on a given slide,
// from where that slide is now.
// has_clip lets a caller that checks many rows ask the system clipboard once.
slide_command_available :: proc(w: ^Window, slide: deck.Slide_Id, command: Slide_Command, has_clip: Maybe(bool) = nil) -> bool {
	index, count, found := slide_position(w, slide)
	if !found || w.presenting || w.file.prompt == .Recovery {
		return false
	}
	switch command {
	case .Cut:
		return w.file.prompt == .None && count > deck.MIN_SLIDES
	case .Copy:
		return w.file.prompt == .None
	case .Paste:
		clip, known := has_clip.?
		if !known { clip = slide_clipboard_has_data(w) }
		return w.file.prompt == .None && clip && count < deck.MAX_SLIDES
	case .New_Slide:
		return count < deck.MAX_SLIDES
	case .Duplicate:
		return count < deck.MAX_SLIDES
	case .Delete:
		return count > deck.MIN_SLIDES
	case .Layout:
		return w.file.prompt == .None && w.choosing == .None
	case .Reset, .Hide:
		return w.file.prompt == .None && w.choosing == .None
	case .Move_Up:
		return index > 0
	case .Move_Down:
		return index < count - 1
	case .Present:
		return count > 0
	}
	return false
}

command_label :: proc(w: ^Window, command: Command) -> string {
	switch command {
	case .Default_Font,.Font_Family,.Point_Size,.Text_Color,.Shape_Fill,.Shape_Outline: return APPEARANCE_NAMES[appearance_kind(command)]
	case .Slide_Sorter: return w.sorter.active ? "Normal View" : "Slide Sorter"
	case .Slide_Master: return w.master_view.active ? "Close Master View" : "Slide Master"
	case .Insert_Placeholder: return "Placeholder"
	case .Grid_Guides: return "Grid and Guides"
	case .Ruler, .Snap_Menu, .Snap_Objects, .Snap_Slide, .Snap_Guides, .Snap_Grid: return snap_command_label(command)
	case .Show_Grid: return "Show Grid"
	case .Show_Guides: return "Show Guides"
	case .Grid_Spacing: return "Grid Spacing"
	case .Add_Vertical_Guide: return "Add Vertical Guide"
	case .Add_Horizontal_Guide: return "Add Horizontal Guide"
	case .Appearance_Menu: return "Appearance"
	case .Toolbar_Layout_Menu: return "Toolbar Layout"
	case .Toolbar_Compact: return "Compact"
	case .Toolbar_Ribbon: return "Ribbon"
	case .Collapse_Ribbon: return "Collapse Ribbon"
	case .Appearance_System: return "Follow System"
	case .Appearance_Light: return "Light"
	case .Appearance_Dark: return "Dark"
	case .Cut: return "Cut"
	case .Copy: return "Copy"
	case .Paste: return "Paste"
	case .Paste_Plain: return "Paste as Plain Text"
	case .Format_Painter: return "Format Painter"
	case .Smaller_Text: return "Smaller Text"
	case .Larger_Text: return "Larger Text"
	case .Text_Valign: return "Vertical Alignment"
	case .Text_Top: return "Text at Top"
	case .Text_Middle: return "Text in Middle"
	case .Text_Bottom: return "Text at Bottom"
	case .Align_Left_Edge: return "Align Left"
	case .Align_Right_Edge: return "Align Right"
	case .Align_Top: return "Align Top"
	case .Align_Bottom: return "Align Bottom"
	case .Distribute_Horizontal: return "Distribute Horizontally"
	case .Distribute_Vertical: return "Distribute Vertically"
	case .Lock: return lock_label(w, lock_targets(w, PERSON))
	case .Group: return GROUP_LABEL
	case .Ungroup: return UNGROUP_LABEL
	case .Stack_Layout: return STACK_LAYOUT_LABEL
	case .Rotate_Menu, .Rotate_Right, .Rotate_Left, .Flip_Horizontal, .Flip_Vertical: return transform_command_label(command)
	case .Crop_Menu, .Crop, .Aspect_1_1, .Aspect_4_3, .Aspect_3_2, .Aspect_16_9, .Aspect_3_4, .Aspect_2_3, .Aspect_9_16, .Crop_Fill, .Crop_Fit, .Reset_Picture, .Size_Position:
		return crop_command_label(command)
	case .Alt_Text: return ALT_TEXT_MENU_LABEL
	case .Center_On_Slide: return w.box.multi.count > 1 ? "Align Center" : "Center on Slide"
	case .Middle_On_Slide: return w.box.multi.count > 1 ? "Align Middle" : "Middle on Slide"
	case .Bold: return "Bold"
	case .Italic: return "Italic"
	case .Underline: return "Underline"
	case .Strikethrough: return "Strikethrough"
	case .Align_Left: return "Align Left"
	case .Align_Center: return "Align Center"
	case .Align_Right: return "Align Right"
	case .Bullets: return "Bullets"
	case .Numbering: return "Numbering"
	case .Highlight: return "Highlight"
	case .Clear_Formatting: return "Clear Formatting"
	case .Change_Case: return "Change Case"
	case .List_Menu: return "Bullets and Numbering"
	case .Sentence_Case: return "Sentence case"
	case .Lowercase: return "lowercase"
	case .Uppercase: return "UPPERCASE"
	case .Capitalize_Words: return "Capitalize Each Word"
	case .Increase_Indent: return "Increase Indent"
	case .Decrease_Indent: return "Decrease Indent"
	case .Office_Light, .Office_Dark, .Slate, .Ocean, .Sand:
		return theme_label(command_theme(command))
	case .Slide_Size_Menu, .Slide_Size_Wide, .Slide_Size_Standard, .Slide_Size_Custom: return slide_size_command_text(command)
	case .Shapes_Menu, .Rounded_Rectangle, .Triangle, .Right_Arrow, .Left_Arrow, .Up_Arrow, .Down_Arrow, .Chevron, .Star, .Callout: return shapes_command_text(command)
	case .Layout: return "Layout"
	case .Reset: return "Reset Slide"
	case .Hide_Slide: return HIDE_SLIDE_LABEL
	case .Format_Background: return FORMAT_BACKGROUND_LABEL
	case .Rectangle: return "Rectangle"
	case .Ellipse: return "Ellipse"
	case .Line: return "Line"
	case .Picture: return "Picture…"
	case .Text_Box: return "Text Box"
	case .Symbol: return "Symbol…"
	case .Header_Footer: return HEADER_FOOTER_LABEL
	case .Date_Time: return DATE_TIME_LABEL
	case .Slide_Number: return SLIDE_NUMBER_LABEL
	case .Insert_Comment: return INSERT_COMMENT_LABEL
	case .Link: return LINK_MENU_LABEL
	case .Remove_Link: return REMOVE_LINK_MENU_LABEL
	case .View_Comments: return VIEW_COMMENTS_LABEL
	case .Duplicate_Box: return "Duplicate Text Box"
	case .Select: return "Select"
	case .Find: return "Find…"
	case .Replace: return "Replace…"
	case .Review_Agent_Edits: return REVIEW_AGENTS_LABEL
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
	case .Export:
		return EXPORT_MENU_LABEL
	case .Export_PDF:
		return EXPORT_PDF_LABEL
	case .Export_PPTX:
		return EXPORT_PPTX_LABEL
	case .Export_PNG:
		return EXPORT_PNG_LABEL
	case .Undo:
		return UNDO_LABEL
	case .Toggle_Toolbar:
		return w.toolbar_hidden ? SHOW_TOOLBAR_LABEL : HIDE_TOOLBAR_LABEL
	case .Toggle_Notes:
		return NOTES_LABEL
	case .Toggle_Selection_Pane:
		return SELECTION_PANE_LABEL
	case .Layers:
		return LAYERS_LABEL
	case .Zoom_In:
		return ZOOM_IN_LABEL
	case .Zoom_Out:
		return ZOOM_OUT_LABEL
	case .Zoom_Fit:
		return ZOOM_FIT_LABEL
	case .Present:
		return PRESENT_LABEL
	case .Present_First:
		return PRESENT_FIRST_LABEL
	case .Use_Presenter_View:
		return USE_PRESENTER_VIEW_LABEL
	case .Audience_Display:
		return AUDIENCE_DISPLAY_LABEL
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
	if w.master_view.active {
		if changed, handled := master_view_command_run(w, command, origin); handled { return changed }
	}
	// Any other command puts the slide back together first; undo and redo
	// leave it apart to show what they did.
	if w.layers.open && command != .Layers && command != .Undo && command != .Redo { layers_close(w, instant = true) }
	switch command {
	case .Slide_Master: return master_view_toggle(w)
	case .Insert_Placeholder: return false // The host opens the submenu.
	case .Default_Font,.Font_Family,.Point_Size,.Text_Color,.Shape_Fill,.Shape_Outline: w.appearance.panel=appearance_kind(command); return true
	case .Bullets, .Numbering, .Increase_Indent, .Decrease_Indent:
		return list_command(w, command, action_actor(origin))
	case .Highlight:
		return highlight_command(w, action_actor(origin))
	case .Clear_Formatting:
		return clear_formatting_command(w, action_actor(origin))
	case .Change_Case, .Text_Valign, .List_Menu:
		return false // The host opens the submenu.
	case .Sentence_Case, .Lowercase, .Uppercase, .Capitalize_Words:
		return change_case_command(w, command, action_actor(origin))
	case .Cut:
		if !sdlhost.current_text_command_state().has_field {
			if slide, ok := slide_clipboard_context(w); ok {
				return row_menu_run(w, slide, .Cut, origin)
			}
			if origin == .Local && w.box.selected != 0 {
				if !copy_selection(w) { return false }
				return shape_command(w, .Shape_Delete, PERSON)
			}
		}
		return sdlhost.invoke_text_command(.Cut)
	case .Copy:
		if !sdlhost.current_text_command_state().has_field {
			if slide, ok := slide_clipboard_context(w); ok {
				return row_menu_run(w, slide, .Copy, origin)
			}
			if origin == .Local && w.box.selected != 0 { return copy_selection(w) }
		}
		return sdlhost.invoke_text_command(.Copy)
	case .Paste:
		if sdlhost.current_text_command_state().has_field { return sdlhost.invoke_text_command(.Paste) }
		if slide, ok := slide_clipboard_context(w); ok && slide_command_available(w, slide, .Paste) {
			return row_menu_run(w, slide, .Paste, origin)
		}
		if origin == .Local && !w.sorter.active && object_clipboard_has_data(w) { return paste_selection(w) }
		if slide_command_available(w, w.selected, .Paste) {
			return paste_slide_after(w, w.selected, origin)
		}
		return paste_clipboard_picture(w, action_actor(origin))
	case .Paste_Plain:
		return paste_plain_text(w)
	case .Format_Painter:
		return painter_activate(w, origin)
	case .Slide_Sorter: return sorter_toggle(w)
	case .Grid_Guides, .Show_Grid, .Show_Guides, .Grid_Spacing, .Add_Vertical_Guide, .Add_Horizontal_Guide:
		return guides_command_run(w, command, origin)
	case .Ruler, .Snap_Menu, .Snap_Objects, .Snap_Slide, .Snap_Guides, .Snap_Grid:
		return snap_command_run(w, command, origin)
	case .Appearance_Menu, .Toolbar_Layout_Menu:
		return false // The host opens the submenu.
	case .Toolbar_Compact, .Toolbar_Ribbon:
		// Like showing or hiding the toolbar, the layout is the person's.
		if origin == .Driver { return false }
		return toolbar_layout_choose(w, command == .Toolbar_Ribbon ? .Ribbon : .Compact)
	case .Collapse_Ribbon:
		if origin == .Driver || !command_available(w, .Collapse_Ribbon) { return false }
		return ribbon_set_collapsed(w, !w.ribbon.collapsed)
	case .Appearance_System, .Appearance_Light, .Appearance_Dark:
		// How the window looks is the person's, like the toolbar.
		if origin == .Driver { return false }
		return desktop_choose(w, desktop_command_choice(command))
	case .Bold, .Italic, .Underline, .Strikethrough, .Align_Left, .Align_Center, .Align_Right: return format_command(w,command,action_actor(origin))
	case .Align_Left_Edge, .Align_Right_Edge, .Align_Top, .Align_Bottom, .Distribute_Horizontal, .Distribute_Vertical, .Center_On_Slide, .Middle_On_Slide, .Smaller_Text, .Larger_Text, .Text_Box, .Duplicate_Box, .Front, .Back, .Fill_Slide, .Shape_Delete, .Forward, .Backward, .Rectangle, .Ellipse, .Line, .Picture:
		return shape_command(w, command, action_actor(origin))
	case .Text_Top, .Text_Middle, .Text_Bottom:
		return shape_text_valign_command(w, command, action_actor(origin))
	case .Symbol:
		return symbol_open(w)
	case .Lock:
		actor := action_actor(origin)
		return lock_run(w, lock_targets(w, actor), actor)
	case .Group, .Ungroup:
		return group_command(w, command, action_actor(origin))
	case .Stack_Layout:
		return stack_dialog_open(w)
	case .Rotate_Menu: return false // The host opens the submenu.
	case .Rotate_Right, .Rotate_Left, .Flip_Horizontal, .Flip_Vertical:
		return transform_command(w, command, action_actor(origin))
	case .Crop_Menu:
		return false // The host opens the submenu.
	case .Crop, .Aspect_1_1, .Aspect_4_3, .Aspect_3_2, .Aspect_16_9, .Aspect_3_4, .Aspect_2_3, .Aspect_9_16, .Crop_Fill, .Crop_Fit, .Reset_Picture:
		return crop_command(w, command, action_actor(origin))
	case .Size_Position:
		return size_dialog_open(w)
	case .Alt_Text:
		return alt_text_open(w)
	case .Slide_Size_Menu: return false // The host opens the submenu.
	case .Slide_Size_Wide, .Slide_Size_Standard: return slide_size_command_run(w, command, action_actor(origin))
	case .Slide_Size_Custom: return slide_size_dialog_open(w)
	case .Shapes_Menu: return false // The host opens the submenu.
	case .Rounded_Rectangle, .Triangle, .Right_Arrow, .Left_Arrow, .Up_Arrow, .Down_Arrow, .Chevron, .Star, .Callout: return shape_command(w, command, action_actor(origin))
	case .Office_Light, .Office_Dark, .Slate, .Ocean, .Sand:
		return deck.set_theme(w.doc, command_theme(command), action_actor(origin)).changed
	case .Select:
		return false // The host opens the submenu.
	case .Find:
		return find_open(w, false, origin)
	case .Replace:
		return find_open(w, true, origin)
	case .Review_Agent_Edits:
		return review_agents_toggle(w, origin)
	case .Layout:
		return false // The host opens the submenu.
	case .Reset:
		return deck.reset_slide(w.doc, w.selected, action_actor(origin)).changed
	case .Hide_Slide:
		return slide_toggle_hidden(w, w.selected, action_actor(origin))
	case .Format_Background:
		return format_background_open(w)
	case .Header_Footer, .Date_Time:
		return header_footer_open(w, .Date)
	case .Slide_Number:
		return header_footer_open(w, .Slide_Number)
	case .Insert_Comment:
		return comments_open(w, true)
	case .Link:
		return link_open_dialog(w)
	case .Remove_Link:
		return link_remove_command(w, origin)
	case .View_Comments:
		return comments_open(w, false)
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
	case .Export:
		return false
	case .Export_PDF:
		return window_export_pdf(w)
	case .Export_PPTX:
		return window_export_pptx(w)
	case .Export_PNG:
		return window_export_png(w)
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
	case .Layers:
		// Like the Selection Pane, the view belongs to the person's session.
		if origin == .Driver { return false }
		return layers_toggle(w)
	case .Toggle_Selection_Pane:
		// Showing or hiding the selection pane belongs to the person's session.
		if origin == .Driver {
			return false
		}
		if w.selection_pane.open {
			selection_pane_blur_host_focus(w)
			w.selection_pane.open = false
			w.selection_pane.drag = {}
		} else {
			w.selection_pane.open = true
		}
		return true
	case .Zoom_In:
		if origin == .Driver {
			return false
		}
		return zoom_in(w)
	case .Zoom_Out:
		if origin == .Driver {
			return false
		}
		return zoom_out(w)
	case .Zoom_Fit:
		if origin == .Driver {
			return false
		}
		return zoom_fit(w)
	case .Present, .Present_First:
		// Like the toolbar, the presentation is the person's view.
		if origin == .Driver {
			return false
		}
		start := w.selected
		any_shown := true
		if command == .Present_First {
			start, any_shown = present_first_shown(w.doc)
		}
		focus, had_focus := sdlhost.saved_text_focus()
		if !present_enter(w, start) {
			return false
		}
		// Every slide hidden: the show is over before it starts.
		w.present.at_end = !any_shown
		if had_focus {
			if field, found := field_snapshot(w, focus.id); found && field.slide == w.selected {
				w.present_focus_id = focus.id
				w.present_focus_slide = field.slide
			}
		}
		return true
	case .Use_Presenter_View:
		if origin == .Driver {
			return false
		}
		return present_toggle_use_presenter_view(w)
	case .Audience_Display:
		return false // opens the display list
	case .Add_Slide:
		added, err := window_add_slide(w, NEW_SLIDE_TITLE, action_actor(origin))
		if err != .None {
			return false
		}
		if origin == .Local {
			w.selected = added.slide
			w.keyboard.canvas_active = false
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

select_slide_for_menu :: proc(w: ^Window, slide: deck.Slide_Id) -> bool {
	if w.selected == slide {
		if w.box.selected != 0 || w.box.multi.count > 0 {
			w.box.selected, w.box.drag = 0, {}
			w.box.multi.count, w.box.multi.moving = 0, false
			return true
		}
		return false
	}
	w.selected = slide
	w.box.selected, w.box.drag = 0, {}
	w.box.multi.count, w.box.multi.moving = 0, false
	w.box.ending_edit = 0
	w.keyboard.canvas_active = false
	return true
}

// slide_command_run does a slide command on a given slide, wherever it
// is now. Duplicate follows Add Slide: the person's own activation
// selects the copy, a driver's leaves the selection where it is.
slide_command_run :: proc(w: ^Window, slide: deck.Slide_Id, command: Slide_Command, origin: sdlhost.Action_Origin) -> bool {
	if !slide_command_available(w, slide, command) {
		return false
	}
	actor := action_actor(origin)
	switch command {
	case .Cut:
		if !copy_slide_to_clipboard(w, slide) { return false }
		return window_delete(w, slide, actor)
	case .Copy:
		return copy_slide_to_clipboard(w, slide)
	case .Paste:
		return paste_slide_after(w, slide, origin)
	case .New_Slide:
		added, err := deck.add_slide(w.doc, NEW_SLIDE_TITLE, actor, .Title_and_Content, slide)
		if err != .None { return false }
		if origin == .Local {
			w.selected = added.slide
			w.keyboard.canvas_active = false
		}
		return true
	case .Duplicate:
		return window_duplicate(w, slide, origin)
	case .Delete:
		return window_delete(w, slide, actor)
	case .Layout:
		return false
	case .Reset:
		return deck.reset_slide(w.doc, slide, actor).changed
	case .Hide:
		return slide_toggle_hidden(w, slide, actor)
	case .Move_Up:
		return window_move(w, slide, -1, actor)
	case .Move_Down:
		return window_move(w, slide, +1, actor)
	case .Present:
		if origin == .Driver { return false }
		focus, had_focus := sdlhost.saved_text_focus()
		if !present_enter(w, slide) { return false }
		if had_focus {
			if field, found := field_snapshot(w, focus.id); found && field.slide == slide {
				w.present_focus_id = focus.id
				w.present_focus_slide = field.slide
			}
		}
		return true
	}
	return false
}

// row_menu_run runs a rail thumbnail or Slide Sorter tile context menu command
// on `slide`, selecting it first on local activation.
row_menu_run :: proc(w: ^Window, slide: deck.Slide_Id, command: Slide_Command, origin: sdlhost.Action_Origin) -> bool {
	if !slide_command_available(w, slide, command) {
		return false
	}
	if command == .Layout { return false }
	if command == .Present && origin == .Driver { return false }
	sel_changed := false
	if origin == .Local {
		sel_changed = select_slide_for_menu(w, slide)
	}
	return slide_command_run(w, slide, command, origin) || sel_changed
}

// row_layout_run applies one of the deck's layouts from a rail or sorter
// context menu to `slide`, selecting it first on local activation.
row_layout_run :: proc(w: ^Window, slide: deck.Slide_Id, layout: deck.Layout_Id, origin: sdlhost.Action_Origin) -> bool {
	if !slide_command_available(w, slide, .Layout) {
		return false
	}
	sel_changed := false
	if origin == .Local {
		sel_changed = select_slide_for_menu(w, slide)
	}
	return deck.apply_layout_id(w.doc, slide, layout, action_actor(origin)).changed || sel_changed
}

menu_context_action :: proc(w: ^Window, id: dagda.Object_Id, origin: sdlhost.Action_Origin) -> (changed: bool, handled: bool) {
	if id == 0 {
		return false, false
	}
	if slide_changed, slide_handled := slide_menu_action(w, id, origin); slide_handled {
		return slide_changed, true
	}
	if text_changed, text_handled := text_menu_action(w, id, origin); text_handled {
		return text_changed, true
	}
	if obj_changed, obj_handled := object_menu_action(w, id, origin); obj_handled {
		return obj_changed, true
	}
	for row, slot in w.menus.rows[:2*OUTLINE_PAGE_SIZE] {
		if row.target_id == 0 { continue }
		for item, i in row.items {
			if item.info.id == id {
				title, err := deck.snapshot(w.doc, w.menus.rows[slot%OUTLINE_PAGE_SIZE].target_id)
				return err == .None && row_menu_run(w, title.slide, Slide_Command(i), origin), true
			}
		}
		if w.menus.objects != nil {
			for item, i in w.menus.objects.row_layout_items[slot][:w.slide_layout.count] {
				if item.info.id == id {
					title, err := deck.snapshot(w.doc, w.menus.rows[slot%OUTLINE_PAGE_SIZE].target_id)
					return err == .None && row_layout_run(w, title.slide, w.slide_layout.layouts[i], origin), true
				}
			}
		}
	}
	return false, false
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
	if id == w.zoom.status_id {
		return command_run(w, .Zoom_Fit, origin), true
	}
	if id == w.selection_pane.select_items[0].info.id {
		return keyboard_action(w, {name = EXTRA_NAMES[.Select_All], source = .Control, control = id, origin = origin}), true
	}
	if id == w.selection_pane.select_items[1].info.id {
		return keyboard_action(w, {name = EXTRA_NAMES[.Select_Objects], source = .Control, control = id, origin = origin}), true
	}
	if changed, handled := present_action(w, id, origin); handled {
		return changed, true
	}
	if changed, handled := guides_action(w, id, origin); handled {
		return changed, true
	}
	if changed, handled := present_display_action(w, id, origin); handled {
		return changed, true
	}
	return menu_context_action(w, id, origin)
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
		// Grid and Guides and Appearance open submenus holding the View
		// commands after each; menus_sync fills view_items.
		if menu == .View {
			w.menus.bar[int(menu)] = {text = titles[menu], items = w.menus.view_items[:]}
			continue
		}
		if menu == .Format {
			w.menus.bar[int(menu)] = {text = titles[menu], items = w.menus.format_items[:]}
			continue
		}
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
			text    = command_menu_text(w, command),
			enabled = command_available(w, command),
		}
	}
	for id, theme in w.theme_ids {
		w.menus.checks[int(theme)] = {id=id, checked=w.doc.theme == theme}
	}
	w.menus.checks[len(deck.Theme)] = {id=w.toggle_notes_id, checked=w.notes_shown}
	w.menus.checks[len(deck.Theme)+1] = {id=w.painter.menu_id, checked=w.painter.mode != .Off}
	w.menus.checks[len(deck.Theme)+2] = {id=w.selection_pane.toggle_id, checked=w.selection_pane.open}
	w.menus.checks[len(deck.Theme)+3] = {id=w.layers.command_id, checked=w.layers.open && !w.layers.closing}
	w.menus.checks[PRESENTER_VIEW_CHECK] = {id=w.use_presenter_view_id, checked=present_use_presenter_view(w)}
	present_display_menu_sync(w, w.menus.checks[AUDIENCE_CHECKS_START:AUDIENCE_CHECKS_START + AUDIENCE_DISPLAY_ITEMS])
	layout_menu_sync(w, w.menus.checks[AUDIENCE_CHECKS_START + AUDIENCE_DISPLAY_ITEMS:HIDE_CHECK])
	w.menus.checks[HIDE_CHECK] = {id=w.slide_layout.hide_id, checked=slide_is_hidden(w, w.selected)}
	w.menus.checks[HIDE_CHECK + 1] = {} // set by slide_menu_sync when the slide context menu is live
	guides_menu_checks(w, w.menus.checks[GUIDE_CHECKS_START:SNAP_CHECKS_START])
	snap_menu_checks(w, w.menus.checks[SNAP_CHECKS_START:VALIGN_CHECKS_START])
	for command, i in ([3]Command{.Text_Top, .Text_Middle, .Text_Bottom}) {
		w.menus.checks[VALIGN_CHECKS_START + i] = {id = command_id(w, command)^, checked = shape_text_valign_state(w, command) == .On}
	}
	format_menu_sync(w, w.menus.checks[FORMAT_CHECKS_START:APPEARANCE_CHECKS_START])
	desktop_menu_sync(w, w.menus.checks[APPEARANCE_CHECKS_START:TOOLBAR_CHECKS_START])
	toolbar_layout_menu_sync(w, w.menus.checks[TOOLBAR_CHECKS_START:SLIDE_SIZE_CHECKS_START])
	slide_size_menu_sync(w, w.menus.checks[SLIDE_SIZE_CHECKS_START:REVIEW_AGENTS_CHECK])
	shapes_menu_sync(w)
	w.menus.checks[REVIEW_AGENTS_CHECK] = {id = w.review.agents_command, checked = w.review.store.agents == .Propose}
	for &chk in w.menus.checks[ROW_CHECK_BASE:] { chk = {} }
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
	thumb_roles := THUMBNAIL_COMMAND_ROLES
	layout_choices_sync(w)
	choices := &w.slide_layout
	_, start, end := outline_page(w)
	objs := w.menus.objects
	for &row in w.menus.rows { row = {} }
	if objs != nil {
		for &sub in objs.submenus[ROW_SUBMENU_BASE:OBJECT_SUBMENU_BASE] { sub = {} }
	}
	row_clip := slide_clipboard_has_data(w)
	for slide, slot in order[start:end] {
		field := w.fields[start + slot]
		s := deck.slide_by_id(w.doc, slide)
		if objs == nil { continue }
		for command in Slide_Command {
			objs.row_items[slot][int(command)] = {
				info    = {id = field.row_ids[command], role = slide_roles[command]},
				text    = labels[command],
				enabled = slide_command_available(w, slide, command, row_clip),
			}
		}
		w.menus.rows[slot] = {target_id = field.title, items = objs.row_items[slot][:]}
		// The slide number is the keyboard focus target for the same thumbnail/tile.
		alias := slot + OUTLINE_PAGE_SIZE
		for cmd in Slide_Command {
			item := objs.row_items[slot][int(cmd)]
			item.info = {id = item.info.id ~ w.thumbs.mask, role = thumb_roles[cmd]}
			objs.row_items[alias][int(cmd)] = item
		}
		w.menus.rows[alias] = {target_id = s.notes.info.id ~ w.thumbs.mask, items = objs.row_items[alias][:]}
		hide_id := field.row_ids[.Hide]
		w.menus.checks[ROW_HIDE_CHECK_BASE + slot] = {id = hide_id, checked = s.hidden}
		w.menus.checks[ROW_HIDE_CHECK_BASE + alias] = {id = hide_id ~ w.thumbs.mask, checked = s.hidden}

		layout_ok := slide_command_available(w, slide, .Layout)
		// The same layouts, labels and check as Slide > Layout.
		for i in 0 ..< MAX_LAYOUT_CHOICES {
			w.menus.checks[ROW_CHECK_BASE + slot*MAX_LAYOUT_CHOICES + i] = {}
			w.menus.checks[ROW_CHECK_BASE + alias*MAX_LAYOUT_CHOICES + i] = {}
		}
		for i in 0 ..< choices.count {
			lid := field.row_layout_ids[i]
			role := choices.items[i].info.role
			current := s.layout_id == choices.layouts[i]
			objs.row_layout_items[slot][i] = {
				info    = {id = lid, role = row_layout_role(role, false)},
				text    = choices.items[i].text,
				enabled = layout_ok,
			}
			w.menus.checks[ROW_CHECK_BASE + slot*MAX_LAYOUT_CHOICES + i] = {id = lid, checked = current}
			alid := lid ~ w.thumbs.mask
			objs.row_layout_items[alias][i] = {
				info    = {id = alid, role = row_layout_role(role, true)},
				text    = choices.items[i].text,
				enabled = layout_ok,
			}
			w.menus.checks[ROW_CHECK_BASE + alias*MAX_LAYOUT_CHOICES + i] = {id = alid, checked = current}
		}
		objs.submenus[ROW_SUBMENU_BASE + slot] = {
			item_id = objs.row_items[slot][int(Slide_Command.Layout)].info.id,
			items   = objs.row_layout_items[slot][:choices.count],
		}
		objs.submenus[ROW_SUBMENU_BASE + alias] = {
			item_id = objs.row_items[alias][int(Slide_Command.Layout)].info.id,
			items   = objs.row_layout_items[alias][:choices.count],
		}
	}
	object_menu_sync(w)
	guides_menu_sync(w)
	snap_menu_sync(w)
	select_menu_sync(w)
	file_sync(w)
	master_view_menu_sync(w)
}

Toolbar_Item :: struct {
	id:              dagda.Object_Id,
	role:            string,
	text:            string,
	group:           int, // 0=history, 1=slide, 2=context, 3=present
	available:       bool,
	primary:         bool,
	toggle_active:   bool,
	host_dropdown:   bool, // Dagda Dropdown or Color_Picker (paints at 18px + chevron)
	square:          bool,
	width:           f32,
	height:          f32,
}

toolbar_cmd_index :: proc(cmd: Command) -> int {
	cmds := TOOLBAR_COMMANDS
	for c, i in cmds {
		if c == cmd { return i }
	}
	return -1
}

toolbar_collect_items :: proc(w: ^Window, compact: bool, omit_layout: bool, out: ^[24]Toolbar_Item) -> (n: int) {
	c := &w.chrome
	roles := TOOLBAR_ROLES
	px := c.control_px
	bh := c.button_h
	pad_x := compact ? f32(7) : f32(10)

	measure_item :: proc(w: ^Window, item: ^Toolbar_Item, px, bh, pad_x: f32) {
		if item.host_dropdown {
			tw := math.ceil(chrome_measure_text(w, item.text, px))
			item.width = max(bh + 24, tw + 40)
			item.height = max(bh, 28)
		} else if item.square {
			tw := math.ceil(chrome_measure_text(w, item.text, px))
			item.width = max(bh, tw + 12)
			item.height = bh
		} else {
			tw := math.ceil(chrome_measure_text(w, item.text, px))
			item.width = max(bh, tw + 2 * pad_x)
			item.height = bh
		}
	}

	add_cmd :: proc(w: ^Window, out: ^[24]Toolbar_Item, n: ^int, cmd: Command, group: int, label: string, px, bh, pad_x: f32, primary := false, square := false, toggle_slot := -1, toggle_state := dagda.Toggle_State.Off) {
		idx := toolbar_cmd_index(cmd)
		if idx < 0 || n^ >= len(out) { return }
		roles := TOOLBAR_ROLES
		id := w.toolbar_ids[idx]
		tip := command_label(w, cmd)
		w.tooltips[idx] = {id = id, text = tip, command = command_id(w, cmd)^}
		avail := command_available(w, cmd)
		text := label
		if cmd == .Add_Slide && !avail {
			text = DECK_FULL_LABEL
		}
		if toggle_slot >= 0 {
			w.notes_toggle[toggle_slot] = {id = id, state = toggle_state}
		}
		item := Toolbar_Item{
			id            = id,
			role          = roles[idx],
			text          = text,
			group         = group,
			available     = avail,
			primary       = primary,
			toggle_active = toggle_slot >= 0 && toggle_state != .Off,
			square        = square,
		}
		measure_item(w, &item, px, bh, pad_x)
		out[n^] = item
		n^ += 1
	}

	// Group 0: Undo, Redo, Format Painter.
	add_cmd(w, out, &n, .Undo, 0, "Undo", px, bh, pad_x)
	add_cmd(w, out, &n, .Redo, 0, "Redo", px, bh, pad_x)
	if !w.sorter.active && !w.master_view.active {
		fp_label := (compact || w.viewport.width < 480 || w.chrome.text_scale > 2.0) ? "Paint" : "Format Painter"
		add_cmd(w, out, &n, .Format_Painter, 0, fp_label, px, bh, pad_x, toggle_slot = 8, toggle_state = painter_toggle_state(w))
	}

	// Group 1: Add Slide + layout dropdown.
	add_cmd(w, out, &n, .Add_Slide, 1, ADD_SLIDE_LABEL, px, bh, pad_x)
	if !omit_layout && !w.sorter.active && !w.master_view.active {
		w.tooltips[len(TOOLBAR_COMMANDS) + len(Appearance)] = {
			id      = w.chrome.layout_btn_id,
			text    = "Add Slide with Layout",
			command = w.slide_layout.open_id,
		}
		item := Toolbar_Item{
			id            = w.chrome.layout_btn_id,
			role          = ROLE_TOOLBAR_LAYOUT,
			text          = "Layout",
			group         = 1,
			available     = command_available(w, .Add_Slide),
			toggle_active = w.chrome.layout_menu_open,
		}
		measure_item(w, &item, px, bh, pad_x)
		item.width += 14 // space for the crisp vector dropdown chevron
		out[n] = item
		n += 1
	}

	// Group 2: Contextual controls for the current selection. In Slide
	// Master view: a placeholder's text style, or an art shape's colours.
	if w.master_view.active && w.file.prompt == .None {
		for k in ([5]Appearance{.Family, .Size, .Text, .Fill, .Outline}) {
			if !appearance_available(w, k) { continue }
			if k == .Text {
				add_cmd(w, out, &n, .Bold, 2, "B", px, bh, pad_x, square = true)
				add_cmd(w, out, &n, .Italic, 2, "I", px, bh, pad_x, square = true)
				add_cmd(w, out, &n, .Underline, 2, "U", px, bh, pad_x, square = true)
			}
			id, role, label, avail := appearance_prepare_control(w, k, compact)
			item := Toolbar_Item{id = id, role = role, text = label, group = 2, available = avail, host_dropdown = true}
			measure_item(w, &item, px, bh, pad_x)
			out[n] = item
			n += 1
		}
	} else if !w.sorter.active && w.file.prompt == .None {
		field, _, _ := appearance_selection(w)
		_, shape, _ := deck.find_shape(w.doc, w.box.selected)
		if field != nil {
			for k in ([2]Appearance{.Family, .Size}) {
				if !appearance_available(w, k) { continue }
				id, role, label, avail := appearance_prepare_control(w, k, compact)
				item := Toolbar_Item{id = id, role = role, text = label, group = 2, available = avail, host_dropdown = true}
				measure_item(w, &item, px, bh, pad_x)
				out[n] = item
				n += 1
			}
			add_cmd(w, out, &n, .Bold, 2, "B", px, bh, pad_x, square = true, toggle_slot = 1, toggle_state = format_button_state(w, 1 << 0))
			add_cmd(w, out, &n, .Italic, 2, "I", px, bh, pad_x, square = true, toggle_slot = 2, toggle_state = format_button_state(w, 1 << 1))
			add_cmd(w, out, &n, .Underline, 2, "U", px, bh, pad_x, square = true, toggle_slot = 3, toggle_state = format_button_state(w, 1 << 2))
			add_cmd(w, out, &n, .Highlight, 2, "H", px, bh, pad_x, square = true, toggle_slot = TOOLBAR_TOGGLE_HIGHLIGHT, toggle_state = highlight_button_state(w))
			if appearance_available(w, .Text) {
				id, role, label, avail := appearance_prepare_control(w, .Text, compact)
				item := Toolbar_Item{id = id, role = role, text = label, group = 2, available = avail, host_dropdown = true}
				measure_item(w, &item, px, bh, pad_x)
				out[n] = item
				n += 1
			}
			add_cmd(w, out, &n, .Align_Left, 2, compact ? "L" : "Left", px, bh, pad_x, square = compact, toggle_slot = 4, toggle_state = alignment_state(w, .Align_Left))
			add_cmd(w, out, &n, .Align_Center, 2, compact ? "C" : "Center", px, bh, pad_x, square = compact, toggle_slot = 5, toggle_state = alignment_state(w, .Align_Center))
			add_cmd(w, out, &n, .Align_Right, 2, compact ? "R" : "Right", px, bh, pad_x, square = compact, toggle_slot = 6, toggle_state = alignment_state(w, .Align_Right))
			bstate := dagda.Toggle_State.Off
			if lf, lo, hi := list_selection(w); lf != nil {
				bstate, _ = field_list_state(lf, lo, hi)
			}
			add_cmd(w, out, &n, .Bullets, 2, compact ? "•" : "Bullets", px, bh, pad_x, square = compact, toggle_slot = 7, toggle_state = bstate)
			nstate := dagda.Toggle_State.Off
			if lf, lo, hi := list_selection(w); lf != nil {
				nstate, _ = field_list_state(lf, lo, hi, true)
			}
			add_cmd(w, out, &n, .Numbering, 2, "1.", px, bh, pad_x, square = true, toggle_slot = TOOLBAR_TOGGLE_NUMBERING, toggle_state = nstate)
			add_cmd(w, out, &n, .Increase_Indent, 2, "→", px, bh, pad_x, square = true)
			add_cmd(w, out, &n, .Decrease_Indent, 2, "←", px, bh, pad_x, square = true)
		} else if shape != nil {
			for k in ([2]Appearance{.Fill, .Outline}) {
				if !appearance_available(w, k) { continue }
				id, role, label, avail := appearance_prepare_control(w, k, compact)
				item := Toolbar_Item{id = id, role = role, text = label, group = 2, available = avail, host_dropdown = true}
				measure_item(w, &item, px, bh, pad_x)
				out[n] = item
				n += 1
			}
			add_cmd(w, out, &n, .Front, 2, "Front", px, bh, pad_x)
			add_cmd(w, out, &n, .Back, 2, "Back", px, bh, pad_x)
			add_cmd(w, out, &n, .Forward, 2, "Forward", px, bh, pad_x)
			add_cmd(w, out, &n, .Backward, 2, "Backward", px, bh, pad_x)
			if shape.kind == .Picture {
				add_cmd(w, out, &n, .Fill_Slide, 2, "Fill Slide", px, bh, pad_x)
			}
		}
	}

	// Group 3: Present (right-aligned, primary filled accent button).
	add_cmd(w, out, &n, .Present, 3, PRESENT_LABEL, px, bh, pad_x, primary = true)
	return n
}

toolbar_single_row_width :: proc(items: []Toolbar_Item, gap: f32, div_w: f32) -> f32 {
	if len(items) == 0 { return 0 }
	total := f32(24) // 12px left + 12px right padding
	for it, i in items {
		if i > 0 {
			if it.group != items[i - 1].group {
				total += (it.group == 3) ? max(f32(8), gap * 2) : div_w
			} else {
				total += gap
			}
		}
		total += it.width
	}
	return total
}

toolbar_row_count :: proc(items: []Toolbar_Item, avail_w, gap, div_w: f32) -> int {
	if len(items) == 0 { return 0 }
	rows := 1
	x := f32(12)
	right := max(f32(64), avail_w - 12)
	for it, i in items {
		step: f32
		if i > 0 && x > 12 {
			step = (it.group != items[i - 1].group && it.group != 3) ? div_w : gap
		}
		if x > 12 && x + step + it.width > right {
			rows += 1
			x = 12 + it.width
		} else {
			x += step + it.width
		}
	}
	return rows
}

// Compute the toolbar's required height before window region layout runs:
// the ribbon's tab row, if any, over the commands' rows.
toolbar_required_height :: proc(w: ^Window) -> f32 {
	if w.presenting { return 0 }
	tabs := ribbon_tab_row_height(w)
	if tabs > 0 && w.appearance.panel == nil && ribbon_body_hidden(w) {
		w.chrome.toolbar_rows = 0
		return tabs
	}
	return tabs + toolbar_body_height(w)
}

toolbar_body_height :: proc(w: ^Window) -> f32 {
	if w.appearance.panel != nil {
		w.chrome.toolbar_rows = 1
		return w.chrome.toolbar_row_h
	}
	if w.toolbar_hidden {
		w.chrome.toolbar_rows = 0
		return 0
	}
	if w.layout == .Ribbon {
		w.chrome.toolbar_rows = 1
		return ribbon_body_height(w)
	}
	// Reset appearance dropdown/picker tables once before measuring.
	w.appearance.dropdowns, w.appearance.pickers = {}, {}
	items: [24]Toolbar_Item
	n := toolbar_collect_items(w, false, false, &items)
	vp_w := w.viewport.width
	if toolbar_single_row_width(items[:n], 4, 17) <= vp_w {
		w.chrome.toolbar_rows = 1
		return w.chrome.toolbar_row_h
	}
	if vp_w >= 680 && w.chrome.text_scale <= 1.25 {
		w.appearance.dropdowns, w.appearance.pickers = {}, {}
		n = toolbar_collect_items(w, true, false, &items)
		if toolbar_single_row_width(items[:n], 2, 11) <= vp_w {
			w.chrome.toolbar_rows = 1
			return w.chrome.toolbar_row_h
		}
		w.appearance.dropdowns, w.appearance.pickers = {}, {}
		n = toolbar_collect_items(w, true, true, &items)
		if toolbar_single_row_width(items[:n], 2, 11) <= vp_w {
			w.chrome.toolbar_rows = 1
			return w.chrome.toolbar_row_h
		}
	}
	rows := toolbar_row_count(items[:n], vp_w, 4, 13)
	w.chrome.toolbar_rows = rows
	return f32(rows) * w.chrome.toolbar_row_h
}

// toolbar_elements writes the toolbar background, dividers, grouped buttons,
// contextual appearance controls and focus scopes into out.
toolbar_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	w.appearance.dropdowns, w.appearance.pickers = {}, {}
	if w.presenting {
		return 0
	}
	full := w.chrome.toolbar_rect
	tabs := ribbon_tab_row_height(w)
	if w.appearance.panel != nil && tabs == 0 {
		return appearance_panel_elements(w, out)
	}
	if w.toolbar_hidden {
		return 0
	}
	if full.width <= 0 || full.height <= 0 {
		return 0
	}
	t := w.chrome.tokens

	// The ribbon's tab row draws its own strip; the commands sit below it.
	if tabs > 0 {
		n += ribbon_tab_elements(w, out[n:], {full.x, full.y, full.width, tabs})
	}
	if w.appearance.panel != nil {
		n += appearance_panel_elements(w, out[n:])
		return n
	}
	bar := toolbar_body_rect(w)
	if bar.height <= 0 {
		return n
	}

	// Toolbar surface + 1px bottom border.
	chrome_add_graphic(w, {id = w.chrome.toolbar_bg_id, fill = t.surface})
	out[n] = {info = {id = w.chrome.toolbar_bg_id}, kind = .Rectangle, bounds = bar}
	n += 1
	chrome_add_graphic(w, {id = w.chrome.toolbar_border_id, fill = t.border})
	out[n] = {info = {id = w.chrome.toolbar_border_id}, kind = .Rectangle, bounds = {bar.x, bar.y + bar.height - 1, bar.width, 1}}
	n += 1
	if w.layout == .Ribbon {
		n += ribbon_body_elements(w, out[n:], bar)
		n += ribbon_popover_elements(w, out[n:])
		return n
	}

	items: [24]Toolbar_Item
	gap := f32(4)
	div_w := f32(17)
	count := toolbar_collect_items(w, false, false, &items)
	single_row := toolbar_single_row_width(items[:count], gap, div_w) <= bar.width
	if !single_row && bar.width >= 680 && w.chrome.text_scale <= 1.25 {
		w.appearance.dropdowns, w.appearance.pickers = {}, {}
		count = toolbar_collect_items(w, true, false, &items)
		gap, div_w = 2, 11
		single_row = toolbar_single_row_width(items[:count], gap, div_w) <= bar.width
		if !single_row {
			w.appearance.dropdowns, w.appearance.pickers = {}, {}
			count = toolbar_collect_items(w, true, true, &items)
			single_row = toolbar_single_row_width(items[:count], gap, div_w) <= bar.width
		}
	}

	row_h := w.chrome.toolbar_row_h
	div_used := 0
	scope_counts: [4]int

	emit_item :: proc(w: ^Window, out: []dagda.Canvas_Element, n: ^int, it: Toolbar_Item, x, row_y, row_h: f32, scope_counts: ^[4]int) {
		y := row_y + (row_h - it.height) * 0.5
		is_layout := it.id == w.chrome.layout_btn_id
		if is_layout {
			w.chrome.layout_btn_rect = {x, y, it.width, it.height}
			// Draw a crisp vector chevron behind the transparent ghost button so it
			// never depends on a font glyph and never intercepts clicks.
			chev_x := x + it.width - 15
			chev_y := y + it.height * 0.5 - 2
			col := it.available ? chrome_muted_text(w) : w.chrome.text_disabled
			c0 := w.chrome.layout_chevron_ids[0]
			c1 := w.chrome.layout_chevron_ids[1]
			chrome_add_graphic(w, {id = c0, stroke = col, stroke_width = 1.5, start = {0, 0}, end = {1, 1}})
			out[n^] = {info = {id = c0}, kind = .Line, bounds = {chev_x, chev_y, 4, 4}}
			n^ += 1
			chrome_add_graphic(w, {id = c1, stroke = col, stroke_width = 1.5, start = {0, 1}, end = {1, 0}})
			out[n^] = {info = {id = c1}, kind = .Line, bounds = {chev_x + 4, chev_y, 4, 4}}
			n^ += 1
		}
		out[n^] = {
			info     = {id = it.id, role = it.role},
			kind     = .Button,
			text     = it.text,
			bounds   = {x, y, it.width, it.height},
			disabled = !it.available,
		}
		if it.host_dropdown {
			chrome_add_button_style(w, it.id, chrome_dropdown_button_style(w))
		} else if it.primary {
			chrome_add_button_style(w, it.id, chrome_primary_button_style(w))
		} else {
			st := chrome_ghost_button_style(w, it.toggle_active)
			if is_layout {
				st.align = .Left
				st.inset = 10
			}
			chrome_add_button_style(w, it.id, st)
		}
		if it.available {
			g := clamp(it.group, 0, 3)
			if scope_counts[g] < len(w.chrome.scope_members[g]) {
				w.chrome.scope_members[g][scope_counts[g]] = it.id
				scope_counts[g] += 1
			}
		}
		n^ += 1
	}

	if single_row {
		x := bar.x + 12
		for it, i in items[:count] {
			if it.group == 3 {
				px_x := max(x + gap, bar.x + bar.width - 12 - it.width)
				emit_item(w, out, &n, it, px_x, bar.y, row_h, &scope_counts)
				continue
			}
			if i > 0 {
				if it.group != items[i - 1].group {
					if div_used < len(w.chrome.toolbar_div_ids) {
						div_x := x + math.floor(div_w * 0.5)
						div_h := max(f32(16), w.chrome.button_h - 8)
						div_id := w.chrome.toolbar_div_ids[div_used]
						div_used += 1
						chrome_add_graphic(w, {id = div_id, fill = chrome_divider_color(w)})
						out[n] = {info = {id = div_id}, kind = .Rectangle, bounds = {div_x, bar.y + (row_h - div_h) * 0.5, 1, div_h}}
						n += 1
					}
					x += div_w
				} else {
					x += gap
				}
			}
			emit_item(w, out, &n, it, x, bar.y, row_h, &scope_counts)
			x += it.width
		}
	} else {
		// Multi-row wrap for ultra-narrow widths or extreme text scale (e.g. dagda verify 360px / 4x).
		x := bar.x + 12
		row := 0
		right := max(bar.x + 64, bar.x + bar.width - 12)
		for it, i in items[:count] {
			step: f32
			if i > 0 && x > bar.x + 12 {
				step = (it.group != items[i - 1].group && it.group != 3) ? 13 : 4
			}
			if x > bar.x + 12 && x + step + it.width > right {
				row += 1
				x = bar.x + 12
				step = 0
			}
			if step == 13 && div_used < len(w.chrome.toolbar_div_ids) {
				div_x := x + 6
				div_h := max(f32(16), w.chrome.button_h - 8)
				div_id := w.chrome.toolbar_div_ids[div_used]
				div_used += 1
				chrome_add_graphic(w, {id = div_id, fill = t.border})
				out[n] = {info = {id = div_id}, kind = .Rectangle, bounds = {div_x, bar.y + f32(row) * row_h + (row_h - div_h) * 0.5, 1, div_h}}
				n += 1
			}
			x += step
			emit_item(w, out, &n, it, x, bar.y + f32(row) * row_h, row_h, &scope_counts)
			x += it.width
		}
	}

	// Register one .Toolbar focus scope per non-empty group so Tab steps
	// through toolbar groups in order and Left/Right arrows move within each.
	scope_roles := [4]string{"toolbar.group.history", "toolbar.group.slide", "toolbar.group.context", "toolbar.group.present"}
	for g in 0 ..< 4 {
		if scope_counts[g] > 0 {
			w.chrome.scopes[g] = {
				id      = w.chrome.scope_ids[g],
				role    = scope_roles[g],
				kind    = .Toolbar,
				axis    = .Horizontal,
				members = w.chrome.scope_members[g][:scope_counts[g]],
			}
		} else {
			w.chrome.scopes[g] = {}
		}
	}
	if w.chrome.layout_menu_open && command_available(w, .Add_Slide) && !w.sorter.active && w.chrome.layout_btn_rect.width > 0 {
		n += toolbar_layout_popover_elements(w, out[n:])
	}
	return n
}

toolbar_layout_popover_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	c := &w.chrome
	t := c.tokens
	// The New Slide picker lists the same layouts as Slide > Layout.
	layout_choices_sync(w)
	labels := w.slide_layout.items[:w.slide_layout.count]
	px := c.control_px
	item_h := c.button_h
	pad := f32(4)
	pop_w := f32(160)
	for item in labels {
		pop_w = max(pop_w, math.ceil(chrome_measure_text(w, item.text, px)) + 28)
	}
	pop_h := 2 * pad + f32(len(labels)) * item_h
	pop_x := clamp(c.layout_btn_rect.x, 4, max(4, w.viewport.width - pop_w - 4))
	pop_y := c.layout_btn_rect.y + c.layout_btn_rect.height + 4
	chrome_add_graphic(w, {id = c.layout_popover_id, fill = t.surface_raised, stroke = t.border, stroke_width = 1, corner_radius = 6})
	out[n] = {info = {id = c.layout_popover_id}, kind = .Rectangle, bounds = {pop_x, pop_y, pop_w, pop_h}}
	n += 1
	for item, i in labels {
		id := c.layout_option_ids[i]
		out[n] = {
			info   = {id = id, role = ROLE_TOOLBAR_LAYOUT_OPTION},
			kind   = .Button,
			text   = item.text,
			bounds = {pop_x + pad, pop_y + pad + f32(i) * item_h, pop_w - 2 * pad, item_h},
		}
		st := chrome_ghost_button_style(w)
		st.align = .Left
		st.inset = 10
		chrome_add_button_style(w, id, st)
		n += 1
	}
	return n
}
