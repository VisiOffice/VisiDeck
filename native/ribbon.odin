// The ribbon's tabs and groups (#68): the Ribbon toolbar layout
// (toolbar_layout.odin) shows the existing commands in tabs of captioned
// groups. Nothing here adds behaviour. Each button runs its command through
// the same handler, availability and on state as the command's menu item.
//
// Tabs list only features that exist: Home, Insert, Design, Slide Show and
// View, then the contextual Shape Format, Picture Format and Text tabs while
// the selection calls for them. A group lays its commands out either in columns (a large button,
// then small ones three to a column) or in up to three rows (Font,
// Paragraph). As the window narrows, groups shrink in a fixed order from
// the right: large buttons become small, then small buttons lose their
// labels, then a group becomes one button that opens a list of its
// commands.
//
// Dagda buttons draw text only (no icons), and an image drawn over a button
// would take its clicks. So each ribbon button is a transparent Button on
// top of its own background, icon and label, which are drawn beneath it.
// The button keeps the clicks, hover, focus, KeyTips, tooltip and the
// accessible name.
package main

import "base:runtime"
import "core:math"
import "core:strings"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

Ribbon_Size :: enum u8 {
	Small, // 16 px icon and label, three to a column or in a row
	Large, // 32 px icon over its label, a column of its own
	Icon,  // 16 px icon only, the tooltip names it
}

Ribbon_Entry :: struct {
	command: Command,
	size:    Ribbon_Size,
	row:     i8, // Rows groups: which row (0..2)
}

Ribbon_Group_Layout :: enum u8 {
	Columns,
	Rows,
}

Ribbon_Group :: struct {
	name:    string,
	role:    string,
	layout:  Ribbon_Group_Layout,
	entries: []Ribbon_Entry,
}

// How far a group has shrunk.
Ribbon_Level :: enum u8 {
	Full,      // as declared
	Small,     // large buttons become small
	Icons,     // small buttons lose their labels
	Collapsed, // one button that lists the group's commands
	Hidden,    // not shown: listed by the More button at the tab's end
}

RIBBON_ENTRY_CAP :: 64 // commands on the largest tab
RIBBON_GROUP_CAP :: 10 // groups on the largest tab
RIBBON_POPOVER_CAP :: 40
RIBBON_OPTION_BYTES :: 96
RIBBON_ICON_SLOTS :: 96
RIBBON_ICON_BYTES :: 64 * 64 * 4

// The More button that lists hidden groups takes the group arrays' last
// slot, after RIBBON_GROUP_CAP groups.
RIBBON_MORE :: RIBBON_GROUP_CAP

// Per-frame table sizes the ribbon adds to the window's.
RIBBON_ELEMENTS :: RIBBON_ENTRY_CAP * 6 + (RIBBON_GROUP_CAP + 1) * 4 + RIBBON_POPOVER_CAP + 2
RIBBON_GRAPHICS :: RIBBON_ENTRY_CAP * 4 + (RIBBON_GROUP_CAP + 1) * 3 + 2
RIBBON_LABELS :: RIBBON_ENTRY_CAP + (RIBBON_GROUP_CAP + 1) * 2
RIBBON_BUTTONS :: RIBBON_ENTRY_CAP + RIBBON_GROUP_CAP + 1 + RIBBON_POPOVER_CAP
RIBBON_A11Y :: RIBBON_ENTRY_CAP + RIBBON_GROUP_CAP + 1
RIBBON_TOOLTIPS :: RIBBON_ENTRY_CAP + RIBBON_GROUP_CAP + 1
RIBBON_TOGGLES :: RIBBON_ENTRY_CAP
RIBBON_SCOPES :: RIBBON_GROUP_CAP + 1 // the tab row, then one per group
RIBBON_IMAGES :: RIBBON_ENTRY_CAP + RIBBON_GROUP_CAP
RIBBON_SCOPE_BASE :: 8
RIBBON_TOOLTIP_BASE :: len(TOOLBAR_COMMANDS) + len(Appearance) + 10
RIBBON_TOGGLE_BASE :: HF_TOGGLE_END
RIBBON_ID_COUNT :: len(Command) + RIBBON_ENTRY_CAP * 5 + RIBBON_GROUP_CAP * 6 + 4 + RIBBON_POPOVER_CAP + 1 + RIBBON_SCOPES

// --- The tabs ---

@(rodata) RIBBON_HOME := [?]Ribbon_Group {
	{"Undo", "ribbon.group.undo", .Columns, {{.Undo, .Small, 0}, {.Redo, .Small, 0}}},
	{"Clipboard", "ribbon.group.clipboard", .Columns, {{.Paste, .Large, 0}, {.Cut, .Small, 0}, {.Copy, .Small, 0}, {.Format_Painter, .Small, 0}}},
	{"Slides", "ribbon.group.slides", .Columns, {{.Add_Slide, .Large, 0}, {.Layout, .Small, 0}, {.Reset, .Small, 0}, {.Duplicate, .Small, 0}}},
	{"Font", "ribbon.group.font", .Rows, {
		{.Font_Family, .Small, 0}, {.Point_Size, .Small, 0}, {.Larger_Text, .Icon, 0}, {.Smaller_Text, .Icon, 0},
		{.Bold, .Icon, 1}, {.Italic, .Icon, 1}, {.Underline, .Icon, 1}, {.Strikethrough, .Icon, 1}, {.Text_Color, .Small, 1},
		{.Highlight, .Small, 2}, {.Change_Case, .Small, 2}, {.Clear_Formatting, .Small, 2},
	}},
	{"Paragraph", "ribbon.group.paragraph", .Rows, {
		{.Bullets, .Icon, 0}, {.Numbering, .Small, 0}, {.Decrease_Indent, .Icon, 0}, {.Increase_Indent, .Icon, 0},
		{.Align_Left, .Icon, 1}, {.Align_Center, .Icon, 1}, {.Align_Right, .Icon, 1},
		{.Text_Top, .Icon, 2}, {.Text_Middle, .Icon, 2}, {.Text_Bottom, .Icon, 2},
	}},
	{"Drawing", "ribbon.group.drawing", .Rows, {
		{.Rectangle, .Icon, 0}, {.Ellipse, .Icon, 0}, {.Line, .Icon, 0},
		{.Shape_Fill, .Small, 1}, {.Shape_Outline, .Small, 2},
	}},
	{"Arrange", "ribbon.group.arrange", .Rows, {
		{.Front, .Icon, 0}, {.Back, .Icon, 0}, {.Forward, .Icon, 0}, {.Backward, .Icon, 0}, {.Lock, .Icon, 0},
		{.Align_Left_Edge, .Icon, 1}, {.Center_On_Slide, .Icon, 1}, {.Align_Right_Edge, .Icon, 1}, {.Distribute_Horizontal, .Icon, 1}, {.Fill_Slide, .Icon, 1},
		{.Align_Top, .Icon, 2}, {.Middle_On_Slide, .Icon, 2}, {.Align_Bottom, .Icon, 2}, {.Distribute_Vertical, .Icon, 2},
	}},
	{"Group", "ribbon.group.grouping", .Columns, {{.Group, .Small, 0}, {.Ungroup, .Small, 0}, {.Stack_Layout, .Small, 0}}},
	{"Editing", "ribbon.group.editing", .Columns, {{.Find, .Small, 0}, {.Replace, .Small, 0}, {.Select, .Small, 0}}},
}

@(rodata) RIBBON_INSERT := [?]Ribbon_Group {
	{"Slides", "ribbon.group.insert_slides", .Columns, {{.Add_Slide, .Large, 0}}},
	{"Images", "ribbon.group.images", .Columns, {{.Picture, .Large, 0}}},
	{"Shapes", "ribbon.group.shapes", .Columns, {{.Rectangle, .Small, 0}, {.Ellipse, .Small, 0}, {.Line, .Small, 0}, {.Shapes_Menu, .Small, 0}}},
	{"Text", "ribbon.group.text", .Columns, {{.Text_Box, .Large, 0}, {.Header_Footer, .Small, 0}, {.Date_Time, .Small, 0}, {.Slide_Number, .Small, 0}}},
	{"Symbols", "ribbon.group.symbols", .Columns, {{.Symbol, .Small, 0}}},
	{"Comments", "ribbon.group.comments", .Columns, {{.Insert_Comment, .Small, 0}, {.View_Comments, .Small, 0}}},
}

@(rodata) RIBBON_DESIGN := [?]Ribbon_Group {
	{"Themes", "ribbon.group.themes", .Columns, {{.Office_Light, .Small, 0}, {.Office_Dark, .Small, 0}, {.Slate, .Small, 0}, {.Ocean, .Small, 0}, {.Sand, .Small, 0}}},
	{"Customize", "ribbon.group.customize", .Columns, {{.Default_Font, .Small, 0}, {.Format_Background, .Small, 0}, {.Slide_Size_Menu, .Small, 0}}},
}

@(rodata) RIBBON_SLIDE_SHOW := [?]Ribbon_Group {
	{"Start Slide Show", "ribbon.group.start", .Columns, {{.Present_First, .Large, 0}, {.Present, .Large, 0}}},
	{"Set Up", "ribbon.group.set_up", .Columns, {{.Use_Presenter_View, .Small, 0}, {.Audience_Display, .Small, 0}, {.Hide_Slide, .Small, 0}}},
}

@(rodata) RIBBON_VIEW := [?]Ribbon_Group {
	{"Views", "ribbon.group.views", .Columns, {{.Slide_Sorter, .Large, 0}, {.Toggle_Notes, .Small, 0}, {.Slide_Master, .Small, 0}, {.Layers, .Small, 0}}},
	{"Show", "ribbon.group.show", .Columns, {{.Show_Grid, .Small, 0}, {.Show_Guides, .Small, 0}, {.Toggle_Selection_Pane, .Small, 0}, {.Ruler, .Small, 0}}},
	{"Guides", "ribbon.group.guides", .Columns, {{.Add_Vertical_Guide, .Small, 0}, {.Add_Horizontal_Guide, .Small, 0}, {.Grid_Spacing, .Small, 0}, {.Snap_Menu, .Small, 0}}},
	{"Zoom", "ribbon.group.zoom", .Columns, {{.Zoom_In, .Small, 0}, {.Zoom_Out, .Small, 0}, {.Zoom_Fit, .Small, 0}}},
}

// --- Contextual tabs (#69) ---
//
// Shown after the fixed tabs while the selection calls for them, never
// chosen on their own. Their commands are the menus' commands, so each acts
// on the whole selection just as its menu item does.

@(rodata) RIBBON_SHAPE_FORMAT := [?]Ribbon_Group {
	{"Insert Shapes", "ribbon.group.insert_shapes", .Columns, {{.Rectangle, .Small, 0}, {.Ellipse, .Small, 0}, {.Line, .Small, 0}, {.Shapes_Menu, .Small, 0}, {.Text_Box, .Small, 0}}},
	{"Shape Styles", "ribbon.group.shape_styles", .Columns, {{.Shape_Fill, .Small, 0}, {.Shape_Outline, .Small, 0}}},
	{"Text", "ribbon.group.shape_text", .Rows, {
		{.Text_Color, .Small, 0},
		{.Align_Left, .Icon, 1}, {.Align_Center, .Icon, 1}, {.Align_Right, .Icon, 1},
		{.Text_Top, .Icon, 2}, {.Text_Middle, .Icon, 2}, {.Text_Bottom, .Icon, 2},
	}},
	{"Arrange", "ribbon.group.shape_arrange", .Rows, {
		{.Front, .Icon, 0}, {.Back, .Icon, 0}, {.Forward, .Icon, 0}, {.Backward, .Icon, 0}, {.Lock, .Icon, 0},
		{.Align_Left_Edge, .Icon, 1}, {.Center_On_Slide, .Icon, 1}, {.Align_Right_Edge, .Icon, 1}, {.Distribute_Horizontal, .Icon, 1},
		{.Align_Top, .Icon, 2}, {.Middle_On_Slide, .Icon, 2}, {.Align_Bottom, .Icon, 2}, {.Distribute_Vertical, .Icon, 2},
	}},
	{"Group", "ribbon.group.shape_grouping", .Columns, {{.Group, .Small, 0}, {.Ungroup, .Small, 0}, {.Stack_Layout, .Small, 0}}},
	{"Rotate", "ribbon.group.shape_rotate", .Columns, {{.Rotate_Right, .Small, 0}, {.Rotate_Left, .Small, 0}, {.Flip_Horizontal, .Small, 0}, {.Flip_Vertical, .Small, 0}}},
	{"Size", "ribbon.group.shape_size", .Columns, {{.Size_Position, .Small, 0}}},
}

@(rodata) RIBBON_PICTURE_FORMAT := [?]Ribbon_Group {
	{"Crop", "ribbon.group.picture_crop", .Columns, {{.Crop, .Small, 0}, {.Crop_Fill, .Small, 0}, {.Crop_Fit, .Small, 0}, {.Crop_Menu, .Small, 0}, {.Reset_Picture, .Small, 0}}},
	{"Size", "ribbon.group.picture_size", .Columns, {{.Size_Position, .Small, 0}, {.Fill_Slide, .Small, 0}}},
	{"Arrange", "ribbon.group.picture_arrange", .Rows, {
		{.Front, .Icon, 0}, {.Back, .Icon, 0}, {.Forward, .Icon, 0}, {.Backward, .Icon, 0}, {.Lock, .Icon, 0},
		{.Align_Left_Edge, .Icon, 1}, {.Center_On_Slide, .Icon, 1}, {.Align_Right_Edge, .Icon, 1}, {.Distribute_Horizontal, .Icon, 1},
		{.Align_Top, .Icon, 2}, {.Middle_On_Slide, .Icon, 2}, {.Align_Bottom, .Icon, 2}, {.Distribute_Vertical, .Icon, 2},
	}},
	{"Group", "ribbon.group.picture_grouping", .Columns, {{.Group, .Small, 0}, {.Ungroup, .Small, 0}, {.Stack_Layout, .Small, 0}}},
	{"Rotate", "ribbon.group.picture_rotate", .Columns, {{.Rotate_Right, .Small, 0}, {.Rotate_Left, .Small, 0}, {.Flip_Horizontal, .Small, 0}, {.Flip_Vertical, .Small, 0}}},
	{"Accessibility", "ribbon.group.picture_accessibility", .Columns, {{.Alt_Text, .Small, 0}}},
}

@(rodata) RIBBON_TEXT := [?]Ribbon_Group {
	{"Font", "ribbon.group.text_font", .Rows, {
		{.Font_Family, .Small, 0}, {.Point_Size, .Small, 0}, {.Larger_Text, .Icon, 0}, {.Smaller_Text, .Icon, 0},
		{.Bold, .Icon, 1}, {.Italic, .Icon, 1}, {.Underline, .Icon, 1}, {.Strikethrough, .Icon, 1}, {.Text_Color, .Small, 1},
		{.Highlight, .Small, 2}, {.Change_Case, .Small, 2}, {.Clear_Formatting, .Small, 2},
	}},
	{"Paragraph", "ribbon.group.text_paragraph", .Rows, {
		{.Bullets, .Icon, 0}, {.Numbering, .Small, 0}, {.Decrease_Indent, .Icon, 0}, {.Increase_Indent, .Icon, 0},
		{.Align_Left, .Icon, 1}, {.Align_Center, .Icon, 1}, {.Align_Right, .Icon, 1},
		{.Text_Top, .Icon, 2}, {.Text_Middle, .Icon, 2}, {.Text_Bottom, .Icon, 2},
	}},
	{"Clipboard", "ribbon.group.text_clipboard", .Columns, {{.Cut, .Small, 0}, {.Copy, .Small, 0}, {.Paste_Plain, .Small, 0}}},
}

RIBBON_CONTEXTUAL :: bit_set[Ribbon_Tab]{.Shape_Format, .Picture_Format, .Text}

// ribbon_context lists the contextual tabs the selection calls for. Text
// is open while a box's or placeholder's text is being edited. Picture
// Format needs every selected object to be a picture and Shape Format
// every one to be something else, so a mixed selection shows neither.
ribbon_context :: proc(w: ^Window) -> (tabs: bit_set[Ribbon_Tab]) {
	if w.presenting || w.sorter.active || w.master_view.active || w.file.prompt != .None { return }
	if field, _, _ := format_selection(w); field != nil {
		// Speaker notes keep Home's text commands; Text is for the slide.
		s := deck.slide_by_id(w.doc, w.selected)
		if s == nil || field.info.id != s.notes.info.id { tabs += {.Text} }
	}
	pictures, others := 0, 0
	for id in selected_objects(w) {
		if _, sh, _ := deck.find_shape(w.doc, id); sh != nil && sh.kind == .Picture { pictures += 1 } else { others += 1 }
	}
	if pictures > 0 && others == 0 { tabs += {.Picture_Format} }
	if others > 0 && pictures == 0 { tabs += {.Shape_Format} }
	return
}

ribbon_tab_shown :: proc(w: ^Window, tab: Ribbon_Tab) -> bool {
	return tab not_in RIBBON_CONTEXTUAL || tab in ribbon_context(w)
}

// ribbon_sync_tab goes back to the last fixed tab when the chosen
// contextual tab's selection has gone, by a click, undo or redo. The tab
// row calls it, after window_sync has dropped deleted objects from the
// selection.
ribbon_sync_tab :: proc(w: ^Window) {
	r := &w.ribbon
	if ribbon_tab_shown(w, r.tab) { return }
	ribbon_close_popover(w)
	r.tab = r.fixed_tab
	r.peek = false
}

ribbon_groups :: proc(tab: Ribbon_Tab) -> []Ribbon_Group {
	switch tab {
	case .Home:       return RIBBON_HOME[:]
	case .Insert:     return RIBBON_INSERT[:]
	case .Design:     return RIBBON_DESIGN[:]
	case .Slide_Show: return RIBBON_SLIDE_SHOW[:]
	case .View:       return RIBBON_VIEW[:]
	case .Shape_Format:   return RIBBON_SHAPE_FORMAT[:]
	case .Picture_Format: return RIBBON_PICTURE_FORMAT[:]
	case .Text:           return RIBBON_TEXT[:]
	}
	return nil
}

// Shorter names than the menus' where a ribbon button has less room.
ribbon_label :: proc(w: ^Window, command: Command) -> string {
	#partial switch command {
	case .Add_Slide:             return "New Slide"
	case .Present_First:         return "From Beginning"
	case .Present:               return "From Current"
	case .Use_Presenter_View:    return "Presenter View"
	case .Toggle_Notes:          return "Notes"
	case .Toggle_Selection_Pane: return "Selection Pane"
	case .Slide_Sorter:          return "Slide Sorter"
	case .Show_Grid:             return "Gridlines"
	case .Show_Guides:           return "Guides"
	case .Zoom_Fit:              return "Fit"
	case .Add_Vertical_Guide:    return "Vertical Guide"
	case .Add_Horizontal_Guide:  return "Horizontal Guide"
	case .Grid_Spacing:          return "Grid Spacing"
	case .Snap_Menu:             return "Snap"
	case .Header_Footer:         return "Header & Footer"
	case .Date_Time:             return "Date & Time"
	case .Format_Background:     return "Background"
	case .Default_Font:          return "Default Font"
	case .Audience_Display:      return "Audience Display"
	}
	return strings.trim_right(command_label(w, command), ".…")
}

// A command shown as a host dropdown or colour picker.
ribbon_dropdown :: proc(command: Command) -> (Appearance, bool) {
	#partial switch command {
	case .Font_Family:   return .Family, true
	case .Point_Size:    return .Size, true
	case .Text_Color:    return .Text, true
	case .Shape_Fill:    return .Fill, true
	case .Shape_Outline: return .Outline, true
	}
	return {}, false
}

// A command whose menu item opens a submenu; on the ribbon it opens a list
// of the same items.
ribbon_submenu_items :: proc(w: ^Window, command: Command) -> []sdlhost.Menu_Item {
	id := command_id(w, command)^
	if id == 0 { return nil }
	for sub in w.slide_layout.submenus {
		if sub.item_id == id { return sub.items }
	}
	if objs := w.menus.objects; objs != nil {
		for sub in objs.submenus[:TEXT_SUBMENU_BASE] {
			if sub.item_id == id { return sub.items }
		}
	}
	return nil
}

ribbon_is_submenu :: proc(command: Command) -> bool {
	#partial switch command {
	case .Layout, .Audience_Display, .Select, .Grid_Spacing, .Change_Case, .Snap_Menu, .Crop_Menu, .Slide_Size_Menu, .Shapes_Menu: return true
	}
	return false
}

// ribbon_checked is whether a menu item has a check mark, and whether it
// is a checkable item at all.
ribbon_checked :: proc(w: ^Window, id: dagda.Object_Id) -> (checked: bool, checkable: bool) {
	if id == 0 { return }
	for chk in w.menus.checks {
		if chk.id == id {
			value, has := chk.checked.?
			return value, has
		}
	}
	return
}

// ribbon_toggle_state is a toggle command's on state, as its toolbar
// button or menu item shows it.
ribbon_toggle_state :: proc(w: ^Window, command: Command) -> (state: dagda.Toggle_State, is_toggle: bool) {
	#partial switch command {
	case .Bold:      return format_button_state(w, 1 << 0), true
	case .Italic:    return format_button_state(w, 1 << 1), true
	case .Underline: return format_button_state(w, 1 << 2), true
	case .Strikethrough: return format_button_state(w, 1 << 3), true
	case .Align_Left, .Align_Center, .Align_Right: return alignment_state(w, command), true
	case .Text_Top, .Text_Middle, .Text_Bottom: return shape_text_valign_state(w, command), true
	case .Format_Painter: return painter_toggle_state(w), true
	case .Slide_Sorter: return w.sorter.active ? .On : .Off, true
	case .Bullets, .Numbering:
		if lf, lo, hi := list_selection(w); lf != nil {
			state, _ = field_list_state(lf, lo, hi, command == .Numbering)
		}
		return state, true
	case .Highlight: return highlight_button_state(w), true
	}
	if ribbon_is_submenu(command) { return .Off, false }
	if checked, checkable := ribbon_checked(w, command_id(w, command)^); checkable {
		return checked ? .On : .Off, true
	}
	return .Off, false
}

// --- State ---

Ribbon_Popover_Kind :: enum u8 {
	None,
	Submenu, // a command's submenu items
	Group,   // a collapsed group's commands
	More,    // the groups that don't fit, by name
	Tabs,    // the tabs that don't fit
}

Ribbon_Icon_Slot :: struct {
	id:     u64,
	width:  int,
	height: int,
	pixels: [RIBBON_ICON_BYTES]u8,
}

// The decoded icons, kept in canvas storage so they outlive a frame.
Ribbon_Icon_Store :: struct {
	slots: [RIBBON_ICON_SLOTS]Ribbon_Icon_Slot,
	next:  int,
}

Ribbon_Ids :: struct {
	buttons:     [Command]dagda.Object_Id,
	backs:       [RIBBON_ENTRY_CAP]dagda.Object_Id,
	icons:       [RIBBON_ENTRY_CAP]dagda.Object_Id,
	labels:      [RIBBON_ENTRY_CAP]dagda.Object_Id,
	chevrons:    [RIBBON_ENTRY_CAP][2]dagda.Object_Id,
	captions:    [RIBBON_GROUP_CAP]dagda.Object_Id,
	dividers:    [RIBBON_GROUP_CAP]dagda.Object_Id,
	// Collapsed groups' buttons, then the More button (RIBBON_MORE).
	group_buttons: [RIBBON_GROUP_CAP + 1]dagda.Object_Id,
	group_backs: [RIBBON_GROUP_CAP + 1]dagda.Object_Id,
	group_icons: [RIBBON_GROUP_CAP + 1]dagda.Object_Id,
	group_labels: [RIBBON_GROUP_CAP + 1]dagda.Object_Id,
	popover:     dagda.Object_Id,
	options:     [RIBBON_POPOVER_CAP]dagda.Object_Id,
	scopes:      [RIBBON_SCOPES]dagda.Object_Id,
}

Ribbon_Body :: struct {
	ids:      Ribbon_Ids,
	icons:    ^Ribbon_Icon_Store,
	images:   []sdlhost.Image_Source, // the window's image table, ribbon slots
	// The open list: what opened it and the items it shows.
	popover:        Ribbon_Popover_Kind,
	popover_owner:  dagda.Object_Id, // the button that opened it
	popover_group:  int,
	popover_anchor: dagda.Rect,
	popover_items:  [RIBBON_POPOVER_CAP]sdlhost.Menu_Item,
	// The options' text, kept here: a driver reads the tree after the
	// frame's temporary memory is gone.
	option_text:    [RIBBON_POPOVER_CAP][RIBBON_OPTION_BYTES]u8,
	popover_count:  int,
	// This frame's layout, for tests and drivers.
	levels:   [RIBBON_GROUP_CAP]Ribbon_Level,
	more_rect: dagda.Rect, // the More button, when groups are hidden
	scope_members: [RIBBON_SCOPES][RIBBON_ENTRY_CAP]dagda.Object_Id,
	images_used: int,
	// Group widths at each level, kept until the tab or the type changes.
	measured:       [RIBBON_GROUP_CAP][Ribbon_Level]f32,
	measured_key:   Ribbon_Fit_Key,
	measured_valid: bool,
	measured_entries: [RIBBON_ENTRY_CAP][Ribbon_Level]f32,
}

@(private = "file")
ribbon_roles: [Command]string

// ribbon_role is a ribbon button's role: "ribbon." and its command's. The
// strings are made once and kept for the life of the program.
ribbon_role :: proc(command: Command) -> string {
	if ribbon_roles[command] == "" {
		roles := COMMAND_ROLES
		ribbon_roles[command] = strings.concatenate({"ribbon.", roles[command]}, runtime.heap_allocator())
	}
	return ribbon_roles[command]
}

ribbon_view_ids_body :: proc(w: ^Window, out: []^dagda.Object_Id) -> (n: int) {
	ids := &w.ribbon_body.ids
	add :: proc(out: []^dagda.Object_Id, n: ^int, id: ^dagda.Object_Id) { out[n^] = id; n^ += 1 }
	for &id in ids.buttons { add(out, &n, &id) }
	for i in 0 ..< RIBBON_ENTRY_CAP {
		add(out, &n, &ids.backs[i])
		add(out, &n, &ids.icons[i])
		add(out, &n, &ids.labels[i])
		add(out, &n, &ids.chevrons[i][0])
		add(out, &n, &ids.chevrons[i][1])
	}
	for i in 0 ..< RIBBON_GROUP_CAP {
		add(out, &n, &ids.captions[i])
		add(out, &n, &ids.dividers[i])
	}
	for i in 0 ..= RIBBON_MORE {
		add(out, &n, &ids.group_buttons[i])
		add(out, &n, &ids.group_backs[i])
		add(out, &n, &ids.group_icons[i])
		add(out, &n, &ids.group_labels[i])
	}
	add(out, &n, &ids.popover)
	for &id in ids.options { add(out, &n, &id) }
	for &id in ids.scopes { add(out, &n, &id) }
	return
}

// --- Metrics ---

// A row of small buttons, fields and colour pickers: room for a picker's
// line of text above its value bar (chrome_text.odin), with breathing room
// on Omarchy where pickers carry a filled frame.
ribbon_row_h :: proc(w: ^Window) -> f32 {
	pad := w.chrome.omarchy_look ? f32(2) : f32(0)
	picker := chrome_grid(math.ceil(w.chrome.control_line.height) + CHROME_PICKER_BAR + pad)
	return math.ceil(max(f32(22), w.chrome.button_h - 4, picker))
}

// Group captions sit smaller and quieter beneath the controls on Omarchy,
// as Strata's section headings do.
ribbon_caption_px :: proc(w: ^Window) -> f32 {
	c := &w.chrome
	if c.omarchy_look {
		return max(f32(9), math.round(c.control_px * 0.8))
	}
	return c.small_px
}

ribbon_caption_color :: proc(w: ^Window) -> dagda.Color {
	return chrome_muted_text(w)
}

// A group caption's row: the caption's line and a little room either side.
ribbon_caption_h :: proc(w: ^Window) -> f32 {
	if w.chrome.omarchy_look {
		return chrome_grid(math.ceil(chrome_line(w, ribbon_caption_px(w)).height) + 4)
	}
	return max(math.ceil(w.chrome.small_px + 8), chrome_grid(math.ceil(w.chrome.small_line.height) + 6))
}

RIBBON_TOP :: f32(6) // above the rows
RIBBON_CAPTION_GAP :: f32(2) // between the rows and the captions
RIBBON_BOTTOM :: f32(2) // under the captions, above the border

ribbon_gap :: proc(w: ^Window) -> f32 {
	return w.chrome.omarchy_look ? f32(4) : RIBBON_GAP
}

ribbon_group_pad :: proc(w: ^Window) -> f32 {
	return w.chrome.omarchy_look ? f32(8) : RIBBON_GROUP_PAD
}

ribbon_divider_w :: proc(w: ^Window) -> f32 {
	return w.chrome.omarchy_look ? f32(11) : RIBBON_DIVIDER
}

ribbon_caption_gap :: proc(w: ^Window) -> f32 {
	return w.chrome.omarchy_look ? f32(4) : RIBBON_CAPTION_GAP
}

ribbon_bottom_pad :: proc(w: ^Window) -> f32 {
	return w.chrome.omarchy_look ? f32(4) : RIBBON_BOTTOM
}

// ribbon_body_height is the height under the tabs: three rows and the
// group captions, which end above the toolbar's bottom border.
ribbon_body_height :: proc(w: ^Window) -> f32 {
	return RIBBON_TOP + 3 * ribbon_row_h(w) + 2 * ribbon_gap(w) + ribbon_caption_gap(w) + ribbon_caption_h(w) + ribbon_bottom_pad(w)
}

// ribbon_large_label_rect is the row a large button's label sits in, at
// the bottom of the button: the small line, with room either side.
ribbon_large_label_rect :: proc(w: ^Window, r: dagda.Rect) -> dagda.Rect {
	h := math.ceil(w.chrome.small_line.height) + 4
	return {r.x, r.y + r.height - h - 4, r.width, h}
}

RIBBON_GAP :: f32(2)
// Room either side of a label, so a glyph's overhang is not cut off.
RIBBON_LABEL_INSET :: f32(2)
RIBBON_GROUP_PAD :: f32(6)
RIBBON_DIVIDER :: f32(9)

ribbon_icon_scale :: proc(w: ^Window) -> int {
	sx, _ := chrome_device_scale(w)
	return sx * max(1, w.chrome.text_scale) >= 1.5 ? 2 : 1
}

// How wide one entry is at a level.
ribbon_entry_width :: proc(w: ^Window, e: Ribbon_Entry, level: Ribbon_Level) -> f32 {
	c := &w.chrome
	rh := ribbon_row_h(w)
	if k, is_dropdown := ribbon_dropdown(e.command); is_dropdown {
		text := APPEARANCE_SHORT[k]
		width := max(rh + 24, math.ceil(chrome_measure_text(w, text, c.control_px)) + 40)
		if k == .Family { width = max(width, 132) }
		if k == .Size { width = max(width, 64) }
		return width
	}
	icons := COMMAND_ICONS
	has_icon := icons[e.command] != .None
	size := e.size
	if size == .Large && level >= .Small { size = .Small }
	if size == .Small && level >= .Icons && has_icon { size = .Icon }
	label := ribbon_label(w, e.command)
	chevron := ribbon_is_submenu(e.command) ? f32(12) : 0
	switch size {
	case .Large:
		return max(rh * 2, math.ceil(chrome_measure_text(w, label, c.small_px)) + 12 + 2 * RIBBON_LABEL_INSET)
	case .Small:
		icon_w := has_icon ? f32(16 + 6) : 0
		return math.ceil(chrome_measure_text(w, label, c.control_px)) + icon_w + 14 + 2 * RIBBON_LABEL_INSET + chevron
	case .Icon:
		return rh + chevron
	}
	return rh
}

// How wide a group is at a level, captions included.
ribbon_group_width :: proc(w: ^Window, g: Ribbon_Group, level: Ribbon_Level) -> f32 {
	if level == .Hidden { return 0 }
	gap := ribbon_gap(w)
	gpad := ribbon_group_pad(w)
	caption := math.ceil(chrome_measure_text(w, g.name, ribbon_caption_px(w))) + 12
	if level == .Collapsed {
		return max(caption, ribbon_row_h(w) * 2)
	}
	content: f32
	switch g.layout {
	case .Columns:
		col, used := f32(0), 0
		for e in g.entries {
			ew := ribbon_entry_width(w, e, level)
			if e.size == .Large && level == .Full {
				if used > 0 { content += col + gap; col, used = 0, 0 }
				content += ew + gap
				continue
			}
			col = max(col, ew)
			used += 1
			if used == 3 { content += col + gap; col, used = 0, 0 }
		}
		if used > 0 { content += col + gap }
	case .Rows:
		rows: [3]f32
		for e in g.entries {
			r := clamp(int(e.row), 0, 2)
			if rows[r] > 0 { rows[r] += gap }
			rows[r] += ribbon_entry_width(w, e, level)
		}
		content = max(rows[0], rows[1], rows[2])
	}
	return max(caption, content + 2 * gpad)
}

// ribbon_fit chooses each group's level so the tab fits in width,
// shrinking groups from the right a level at a time.
// Each group is measured once at each level, so choosing levels is
// arithmetic rather than text measurement.
ribbon_fit :: proc(w: ^Window, groups: []Ribbon_Group, width: f32) -> (levels: [RIBBON_GROUP_CAP]Ribbon_Level) {
	widths: [RIBBON_GROUP_CAP][Ribbon_Level]f32
	for g, i in groups[:min(len(groups), RIBBON_GROUP_CAP)] {
		for level in Ribbon_Level { widths[i][level] = ribbon_group_width(w, g, level) }
	}
	return ribbon_fit_widths(widths, len(groups), width, 0, ribbon_divider_w(w))
}

// ribbon_fit_widths shrinks groups from the right, one level at a time,
// until the tab fits in width. Groups that still don't fit once all are
// collapsed are hidden from the right, and more_w (the More button that
// lists them) is then counted in.
ribbon_fit_widths :: proc(widths: [RIBBON_GROUP_CAP][Ribbon_Level]f32, count: int, width: f32, more_w: f32 = 0, div_w: f32 = RIBBON_DIVIDER) -> (levels: [RIBBON_GROUP_CAP]Ribbon_Level) {
	count := min(count, RIBBON_GROUP_CAP)
	total :: proc(widths: [RIBBON_GROUP_CAP][Ribbon_Level]f32, count: int, levels: [RIBBON_GROUP_CAP]Ribbon_Level, more_w, div_w: f32) -> f32 {
		sum := f32(8)
		hidden := false
		for i in 0 ..< count {
			if levels[i] == .Hidden { hidden = true; continue }
			sum += widths[i][levels[i]] + div_w
		}
		if hidden { sum += more_w + div_w }
		return sum
	}
	if total(widths, count, levels, more_w, div_w) <= width { return }
	for level in Ribbon_Level.Small ..= Ribbon_Level.Hidden {
		for i := count - 1; i >= 0; i -= 1 {
			levels[i] = level
			if total(widths, count, levels, more_w, div_w) <= width { return }
		}
	}
	return
}

RIBBON_MORE_LABEL :: "More"

ribbon_more_width :: proc(w: ^Window) -> f32 {
	return max(ribbon_row_h(w) * 2, math.ceil(chrome_measure_text(w, RIBBON_MORE_LABEL, w.chrome.small_px)) + 28)
}

// What the measured group widths depend on: the tab and the chrome's type.
Ribbon_Fit_Key :: struct {
	tab:          Ribbon_Tab,
	control_px:   f32,
	small_px:     f32,
	button_h:     f32,
	text_scale:   f32,
	face:         u64,
	line_h:       f32, // the face's line at control_px, which sizes the rows
	omarchy_look: bool,
}

// ribbon_measured returns each group's width at each level, measuring
// only when the tab or the chrome's type has changed.
ribbon_measured :: proc(w: ^Window, tab: Ribbon_Tab) -> ^[RIBBON_GROUP_CAP][Ribbon_Level]f32 {
	b := &w.ribbon_body
	c := &w.chrome
	// The host's face: the desktop's interface font, which the host
	// reloads when the desktop changes it, while it follows it.
	face := sdlhost.default_font_path()
	hash := u64(14695981039346656037)
	for ch in transmute([]u8)face { hash = (hash ~ u64(ch)) * 1099511628211 }
	key := Ribbon_Fit_Key{tab, c.control_px, c.small_px, c.button_h, c.text_scale, hash, c.control_line.height, c.omarchy_look}
	if !b.measured_valid || b.measured_key != key {
		b.measured = {}
		b.measured_entries = {}
		groups := ribbon_groups(tab)
		slot := 0
		for g, i in groups[:min(len(groups), RIBBON_GROUP_CAP)] {
			for level in Ribbon_Level { b.measured[i][level] = ribbon_group_width(w, g, level) }
			for e in g.entries {
				if slot >= RIBBON_ENTRY_CAP { break }
				for level in Ribbon_Level.Full ..= Ribbon_Level.Icons {
					b.measured_entries[slot][level] = ribbon_entry_width(w, e, level)
				}
				slot += 1
			}
		}
		b.measured_key, b.measured_valid = key, true
	}
	return &b.measured
}

// --- Drawing ---

ribbon_icon_source :: proc(w: ^Window, icon: Icon, size: Icon_Size, tint: dagda.Color) -> (id: u64, ok: bool) {
	b := &w.ribbon_body
	if b.icons == nil || b.images_used >= len(b.images) { return 0, false }
	scale := ribbon_icon_scale(w)
	id = icon_image_id(icon, size, scale, tint)
	store := b.icons
	slot: ^Ribbon_Icon_Slot
	for &s in store.slots {
		if s.id == id { slot = &s; break }
	}
	if slot == nil {
		pixels, width, height, decoded := icon_rgba(icon, size, scale, tint, context.temp_allocator)
		if !decoded || len(pixels) > RIBBON_ICON_BYTES { return 0, false }
		slot = &store.slots[store.next]
		store.next = (store.next + 1) % RIBBON_ICON_SLOTS
		slot.id, slot.width, slot.height = id, width, height
		copy(slot.pixels[:], pixels)
	}
	b.images[b.images_used] = {id = id, format = .RGBA, width = slot.width, height = slot.height, bytes = slot.pixels[:4 * slot.width * slot.height]}
	b.images_used += 1
	return id, true
}

// ribbon_transparent_style is a button that paints nothing of its own:
// the ribbon draws its face beneath it.
ribbon_transparent_style :: proc(w: ^Window) -> dagda.Button_Style {
	t := w.chrome.tokens
	pressed := t.control_pressed
	pressed.a = 110
	return {
		fill            = dagda.Color{},
		hover           = dagda.Color{},
		pressed         = pressed,
		border          = t.high_contrast ? t.border_strong : dagda.Color{},
		text            = t.text,
		corner_radius   = 4,
		font_size       = 1,
		disabled_fill   = dagda.Color{},
		disabled_border = dagda.Color{},
		disabled_text   = dagda.Color{},
	}
}

Ribbon_Face :: struct {
	id:        dagda.Object_Id, // the button
	role:      string,
	rect:      dagda.Rect,
	icon:      Icon,
	size:      Ribbon_Size,
	label:     string,
	name:      string, // accessible name and tooltip
	available: bool,
	state:     dagda.Toggle_State,
	is_toggle: bool,
	chevron:   bool,
	tip_command: dagda.Object_Id,
	slot:      int,
	group:     bool, // a collapsed group's button (uses the group IDs)
}

// ribbon_face writes one button: its background, icon, label and chevron
// beneath a transparent Button.
ribbon_face :: proc(w: ^Window, out: []dagda.Canvas_Element, f: Ribbon_Face) -> (n: int) {
	c := &w.chrome
	t := c.tokens
	ids := &w.ribbon_body.ids
	back, icon_id, label_id := ids.backs[f.slot], ids.icons[f.slot], ids.labels[f.slot]
	chev: [2]dagda.Object_Id = ids.chevrons[f.slot]
	if f.group {
		back, icon_id, label_id = ids.group_backs[f.slot], ids.group_icons[f.slot], ids.group_labels[f.slot]
		chev = {}
	}
	r := f.rect
	on := f.is_toggle && f.state != .Off
	hovered := f.available && c.hovered_id == f.id
	open := w.ribbon_body.popover != .None && w.ribbon_body.popover_owner == f.id
	if on || hovered || open {
		fill := on ? t.selection : t.hover
		if open && !on { fill = t.hover }
		chrome_add_graphic(w, {id = back, fill = fill, corner_radius = 4})
		out[n] = {info = {id = back}, kind = .Rectangle, bounds = r}
		n += 1
	}
	ink := f.available ? (on ? t.selection_text : t.text) : c.text_disabled
	text_x := r.x + 7
	if f.icon != .None {
		size := f.size == .Large ? Icon_Size.Large : Icon_Size.Small
		// A large button whose icon is drawn only at 16 px centres that.
		if size == .Large && len(icon_png(f.icon, .Large, 1)) == 0 { size = .Small }
		px := f32(size == .Large ? 32 : 16)
		ix := f.size == .Large ? r.x + (r.width - px) * 0.5 : r.x + 4
		iy := f.size == .Large ? r.y + (size == .Large ? 4 : 12) : r.y + (r.height - px) * 0.5
		if f.size == .Icon { ix = r.x + (r.width - (f.chevron ? 12 : 0) - px) * 0.5 }
		if image_id, ok := ribbon_icon_source(w, f.icon, size, ink); ok {
			chrome_add_graphic(w, {id = icon_id, image_id = image_id, image_fit = .Stretch})
			out[n] = {info = {id = icon_id}, kind = .Image, bounds = {math.round(ix), math.round(iy), px, px}}
			n += 1
		}
		text_x = r.x + 4 + 16 + 6
	}
	if f.size != .Icon && f.label != "" {
		px := f.size == .Large ? c.small_px : c.control_px
		lr: dagda.Rect
		align := dagda.Label_H_Align.Left
		if f.size == .Large {
			lr = ribbon_large_label_rect(w, r)
			align = .Center
		} else {
			lr = {text_x - RIBBON_LABEL_INSET, r.y, max(1, r.x + r.width - text_x + RIBBON_LABEL_INSET - (f.chevron ? 12 : 4)), r.height}
		}
		chrome_add_label_style(w, label_id, {box = .None, color = ink, font_size = px, align = align, valign = .Middle, inset = RIBBON_LABEL_INSET})
		out[n] = {info = {id = label_id}, kind = .Label, text = f.label, bounds = lr}
		n += 1
	}
	if f.chevron && chev[0] != 0 {
		cx := r.x + r.width - 11
		cy := f.size == .Large ? r.y + r.height - 8 : r.y + r.height * 0.5 - 2
		for i in 0 ..< 2 {
			start, end := i == 0 ? dagda.Point{0, 0} : dagda.Point{0, 1}, i == 0 ? dagda.Point{1, 1} : dagda.Point{1, 0}
			chrome_add_graphic(w, {id = chev[i], stroke = ink, stroke_width = 1.5, start = start, end = end})
			out[n] = {info = {id = chev[i]}, kind = .Line, bounds = {cx + f32(i) * 4, cy, 4, 4}}
			n += 1
		}
	}
	out[n] = {info = {id = f.id, role = f.role}, kind = .Button, text = "", bounds = r, disabled = !f.available}
	n += 1
	chrome_add_button_style(w, f.id, ribbon_transparent_style(w))
	chrome_add_a11y(w, {id = f.id, role = .Button, name = f.name})
	ribbon_add_tooltip(w, {id = f.id, text = f.name, command = f.tip_command})
	if f.is_toggle {
		ribbon_add_toggle(w, {id = f.id, state = f.state})
	}
	return
}

ribbon_add_tooltip :: proc(w: ^Window, tip: dagda.Tooltip) {
	for &slot in w.tooltips[RIBBON_TOOLTIP_BASE:][:RIBBON_TOOLTIPS] {
		if slot.id == 0 { slot = tip; return }
	}
}

ribbon_add_toggle :: proc(w: ^Window, toggle: dagda.Toggle_Button) {
	for &slot in w.notes_toggle[RIBBON_TOGGLE_BASE:][:RIBBON_TOGGLES] {
		if slot.id == 0 { slot = toggle; return }
	}
}

ribbon_frame_reset :: proc(w: ^Window) {
	b := &w.ribbon_body
	for &tip in w.tooltips[RIBBON_TOOLTIP_BASE:][:RIBBON_TOOLTIPS] { tip = {} }
	for &im in b.images { im = {} }
	b.images_used = 0
	for &s in w.chrome.scopes[RIBBON_SCOPE_BASE:][:RIBBON_SCOPES] { s = {} }
}

// ribbon_body_elements lays out and writes the current tab's groups in bar.
ribbon_body_elements :: proc(w: ^Window, out: []dagda.Canvas_Element, bar: dagda.Rect) -> (n: int) {
	c := &w.chrome
	t := c.tokens
	b := &w.ribbon_body
	ids := &b.ids
	groups := ribbon_groups(w.ribbon.tab)
	measured := ribbon_measured(w, w.ribbon.tab)
	more_w := ribbon_more_width(w)
	gap := ribbon_gap(w)
	gpad := ribbon_group_pad(w)
	div_w := ribbon_divider_w(w)
	levels := ribbon_fit_widths(measured^, len(groups), bar.width, more_w, div_w)
	b.levels = levels
	b.more_rect = {}
	rh := ribbon_row_h(w)
	top := bar.y + RIBBON_TOP
	content_h := 3 * rh + 2 * gap
	caption_y := top + content_h + ribbon_caption_gap(w)
	cap_px := ribbon_caption_px(w)
	cap_col := ribbon_caption_color(w)
	cap_h := ribbon_caption_h(w)
	div_col := chrome_divider_color(w)
	x := bar.x + 8
	slot := 0
	for g, gi in groups {
		if gi >= RIBBON_GROUP_CAP { break }
		level := levels[gi]
		if level == .Hidden {
			slot += len(g.entries)
			continue
		}
		gw := measured[gi][level]
		members := 0
		if level == .Collapsed {
			// Its commands keep their slots, so later groups keep theirs.
			slot += len(g.entries)
			any_available := false
			for e in g.entries { any_available ||= command_available(w, e.command) }
			group_icons := COMMAND_ICONS
			first_icon := group_icons[g.entries[0].command]
			id := ids.group_buttons[gi]
			n += ribbon_face(w, out[n:], {
				id = id, role = g.role, rect = {x, top, gw, content_h},
				icon = first_icon, size = .Large, label = g.name, name = g.name,
				available = any_available, chevron = true, slot = gi, group = true,
			})
			if b.popover == .Group && b.popover_owner == id { b.popover_anchor = {x, top, gw, content_h} }
			b.scope_members[1 + gi][0] = id
			members = 1
		} else {
			inner := x + gpad
			col_x, col_w, used := inner, f32(0), 0
			row_x: [3]f32 = {inner, inner, inner}
			for e in g.entries {
				if slot >= RIBBON_ENTRY_CAP { break }
				ew := w.ribbon_body.measured_entries[slot][level]
				rect: dagda.Rect
				size := e.size
				if size == .Large && level >= .Small { size = .Small }
				icons := COMMAND_ICONS
				icon := icons[e.command]
				if size == .Small && level >= .Icons && icon != .None { size = .Icon }
				switch g.layout {
				case .Columns:
					if size == .Large {
						if used > 0 { col_x += col_w + gap; col_w, used = 0, 0 }
						rect = {col_x, top, ew, content_h}
						col_x += ew + gap
					} else {
						rect = {col_x, top + f32(used) * (rh + gap), ew, rh}
						col_w = max(col_w, ew)
						used += 1
						if used == 3 { col_x += col_w + gap; col_w, used = 0, 0 }
					}
				case .Rows:
					r := clamp(int(e.row), 0, 2)
					rect = {row_x[r], top + f32(r) * (rh + gap), ew, rh}
					row_x[r] += ew + gap
				}
				avail := command_available(w, e.command)
				if k, is_dropdown := ribbon_dropdown(e.command); is_dropdown {
					id, role, label, ok := appearance_prepare_control(w, k)
					out[n] = {info = {id = id, role = role}, kind = .Button, text = label, bounds = rect, disabled = !ok}
					chrome_add_button_style(w, id, chrome_dropdown_button_style(w))
					n += 1
					if ok && members < RIBBON_ENTRY_CAP { b.scope_members[1 + gi][members] = id; members += 1 }
					slot += 1
					continue
				}
				state, is_toggle := ribbon_toggle_state(w, e.command)
				id := ids.buttons[e.command]
				n += ribbon_face(w, out[n:], {
					id = id, role = ribbon_role(e.command), rect = rect, icon = icon, size = size,
					label = ribbon_label(w, e.command), name = command_label(w, e.command),
					available = avail, state = state, is_toggle = is_toggle,
					chevron = ribbon_is_submenu(e.command), tip_command = command_id(w, e.command)^, slot = slot,
				})
				if b.popover == .Submenu && b.popover_owner == id { b.popover_anchor = rect }
				if avail && members < RIBBON_ENTRY_CAP { b.scope_members[1 + gi][members] = id; members += 1 }
				slot += 1
			}
		}
		// The caption (a collapsed group's button already names it), then a
		// divider before the next group.
		if level != .Collapsed {
			cap_id := ids.captions[gi]
			chrome_add_label_style(w, cap_id, {box = .None, color = cap_col, font_size = cap_px, align = .Center, valign = .Middle, inset = 0})
			out[n] = {info = {id = cap_id, role = "ribbon.caption"}, kind = .Label, text = g.name, bounds = {x, caption_y, gw, cap_h}}
			n += 1
		}
		div := ids.dividers[gi]
		chrome_add_graphic(w, {id = div, fill = div_col})
		out[n] = {info = {id = div}, kind = .Rectangle, bounds = {math.floor(x + gw + div_w * 0.5), top, 1, content_h + cap_h}}
		n += 1
		if members > 0 {
			c.scopes[RIBBON_SCOPE_BASE + 1 + gi] = {
				id = ids.scopes[1 + gi], role = g.role, kind = .Toolbar, axis = .Horizontal,
				members = b.scope_members[1 + gi][:members],
			}
		}
		x += gw + div_w
	}
	// The groups that don't fit, behind one button.
	if len(groups) > 0 && levels[min(len(groups), RIBBON_GROUP_CAP) - 1] == .Hidden {
		id := ids.group_buttons[RIBBON_MORE]
		b.more_rect = {x, top, more_w, content_h}
		n += ribbon_face(w, out[n:], {
			id = id, role = "ribbon.more", rect = b.more_rect, size = .Large,
			label = RIBBON_MORE_LABEL, name = "More groups", available = true, chevron = true,
			slot = RIBBON_MORE, group = true,
		})
		if b.popover == .More { b.popover_anchor = b.more_rect }
		// It takes the focus scope of the first group it stands for.
		first := 0
		for first < len(groups) - 1 && levels[first] != .Hidden { first += 1 }
		b.scope_members[1 + first][0] = id
		c.scopes[RIBBON_SCOPE_BASE + 1 + first] = {
			id = ids.scopes[1 + first], role = "ribbon.group.more", kind = .Toolbar, axis = .Horizontal,
			members = b.scope_members[1 + first][:1],
		}
	}
	return
}

// --- The list a submenu button or a collapsed group opens ---

ribbon_popover_open :: proc(w: ^Window) -> bool {
	return w.ribbon_body.popover != .None
}

ribbon_close_popover :: proc(w: ^Window) {
	w.ribbon_body.popover = .None
	w.ribbon_body.popover_owner = 0
	w.ribbon_body.popover_count = 0
}

// ribbon_popover_fill lists the items the open list shows: a submenu's,
// or each command of a collapsed group (a submenu command's items in its
// place).
ribbon_popover_fill :: proc(w: ^Window) {
	b := &w.ribbon_body
	b.popover_count = 0
	add :: proc(b: ^Ribbon_Body, it: sdlhost.Menu_Item) {
		if b.popover_count < RIBBON_POPOVER_CAP && it.info.id != 0 {
			b.popover_items[b.popover_count] = it
			b.popover_count += 1
		}
	}
	switch b.popover {
	case .None:
	case .Submenu:
		for command in Command {
			if w.ribbon_body.ids.buttons[command] == b.popover_owner {
				for it in ribbon_submenu_items(w, command) { add(b, it) }
				break
			}
		}
	case .More:
		groups := ribbon_groups(w.ribbon.tab)
		for g, gi in groups[:min(len(groups), RIBBON_GROUP_CAP)] {
			if b.levels[gi] == .Hidden { add(b, {info = {id = b.ids.group_buttons[gi]}, text = g.name, enabled = true}) }
		}
	case .Tabs:
		labels := RIBBON_TAB_LABELS
		for tab in w.ribbon.hidden_tabs { add(b, {info = {id = w.ribbon.tab_ids[tab]}, text = labels[tab], enabled = true}) }
	case .Group:
		groups := ribbon_groups(w.ribbon.tab)
		if b.popover_group < len(groups) {
			for e in groups[b.popover_group].entries {
				if ribbon_is_submenu(e.command) {
					for it in ribbon_submenu_items(w, e.command) { add(b, it) }
				} else {
					add(b, w.menus.bar_items[int(e.command)])
				}
			}
		}
	}
}

ribbon_popover_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	b := &w.ribbon_body
	if b.popover == .None { return }
	ribbon_popover_fill(w)
	if b.popover_count == 0 { return }
	c := &w.chrome
	t := c.tokens
	px := c.control_px
	item_h := c.button_h
	pad := f32(4)
	pop_w := f32(180)
	for it in b.popover_items[:b.popover_count] {
		pop_w = max(pop_w, math.ceil(chrome_measure_text(w, it.text, px)) + 44)
	}
	pop_w = min(pop_w, max(40, w.viewport.width - 8))
	pop_h := 2 * pad + f32(b.popover_count) * item_h
	a := b.popover_anchor
	pop_x := clamp(a.x, 4, max(4, w.viewport.width - pop_w - 4))
	pop_y := a.y + a.height + 4
	// A list too long to fit below its button moves up to stay on screen.
	if pop_y + pop_h > w.viewport.height - 4 { pop_y = max(4, w.viewport.height - pop_h - 4) }
	chrome_add_graphic(w, {id = b.ids.popover, fill = t.surface_raised, stroke = t.border, stroke_width = 1, corner_radius = chrome_control_radius(w)})
	out[n] = {info = {id = b.ids.popover, role = "ribbon.list"}, kind = .Rectangle, bounds = {pop_x, pop_y, pop_w, pop_h}}
	n += 1
	for it, i in b.popover_items[:b.popover_count] {
		id := b.ids.options[i]
		checked, _ := ribbon_checked(w, it.info.id)
		buf := &b.option_text[i]
		// Lists of commands keep room for a check; lists of groups and tabs
		// never show one.
		lead := checked ? "✓  " : (b.popover == .More || b.popover == .Tabs ? "" : "    ")
		text := strings.string_from_ptr(&buf[0], copy(buf[:], lead))
		text = strings.string_from_ptr(&buf[0], len(text) + copy(buf[len(text):], it.text))
		out[n] = {
			info     = {id = id, role = "ribbon.list.option"},
			kind     = .Button,
			text     = text,
			bounds   = {pop_x + pad, pop_y + pad + f32(i) * item_h, pop_w - 2 * pad, item_h},
			disabled = !it.enabled,
		}
		st := chrome_ghost_button_style(w)
		st.align = .Left
		st.inset = 10
		chrome_add_button_style(w, id, st)
		n += 1
	}
	return
}

// ribbon_action handles the ribbon's own buttons. A command button runs
// its command, a submenu button or collapsed group opens its list, and a
// list item runs the item it stands for.
ribbon_action :: proc(w: ^Window, id: dagda.Object_Id) -> (changed: bool, handled: bool) {
	if id == 0 || w.layout != .Ribbon { return false, false }
	b := &w.ribbon_body
	for option, i in b.ids.options {
		if option != id { continue }
		if b.popover == .None || i >= b.popover_count { return false, true }
		target := b.popover_items[i]
		ribbon_close_popover(w)
		w.ribbon.peek = false
		if !target.enabled { return true, true }
		return window_action(w, target.info.id, .Activate) || true, true
	}
	if id == w.ribbon.tabs_more_id || id == b.ids.group_buttons[RIBBON_MORE] {
		kind := id == w.ribbon.tabs_more_id ? Ribbon_Popover_Kind.Tabs : .More
		if b.popover == kind {
			ribbon_close_popover(w)
		} else {
			b.popover, b.popover_owner = kind, id
			if kind == .Tabs { b.popover_anchor = w.ribbon.tabs_more_rect } else { b.popover_anchor = b.more_rect }
		}
		return true, true
	}
	for group_id, gi in b.ids.group_buttons[:RIBBON_GROUP_CAP] {
		if group_id != id { continue }
		if b.popover == .Group && b.popover_owner == id {
			ribbon_close_popover(w)
		} else {
			b.popover, b.popover_owner, b.popover_group = .Group, id, gi
			// A hidden group's list opens from the More button.
			if b.levels[gi] == .Hidden { b.popover_anchor = b.more_rect }
		}
		return true, true
	}
	for button_id, command in b.ids.buttons {
		if button_id != id { continue }
		if ribbon_is_submenu(command) {
			if !command_available(w, command) { return false, true }
			if b.popover == .Submenu && b.popover_owner == id {
				ribbon_close_popover(w)
			} else {
				b.popover, b.popover_owner = .Submenu, id
			}
			return true, true
		}
		ribbon_close_popover(w)
		w.ribbon.peek = false
		return window_action(w, command_id(w, command)^, .Activate), true
	}
	return false, false
}

// ribbon_owns reports whether id is one of the ribbon's list parts, which
// a click may land on without closing the list.
ribbon_owns :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	b := &w.ribbon_body
	if id == 0 { return false }
	if id == b.ids.popover || id == b.popover_owner || id == w.ribbon.tabs_more_id { return true }
	for option in b.ids.options { if option == id { return true } }
	return false
}

// ribbon_keeps_text_focus says whether pressing id leaves the caret where
// it is, as Compact's formatting buttons do: the tabs, the lists and the
// buttons that open them, and every command the Compact toolbar keeps the
// caret for or the Text tab shows.
ribbon_keeps_text_focus :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	if id == 0 || w.layout != .Ribbon { return false }
	if _, is_tab := ribbon_is_tab(w, id); is_tab { return true }
	b := &w.ribbon_body
	if id == w.ribbon.tabs_more_id || id == b.ids.popover { return true }
	for button in b.ids.group_buttons { if button == id { return true } }
	for option in b.ids.options { if option == id { return true } }
	for button_id, command in b.ids.buttons {
		if button_id != id { continue }
		if command == .Format_Painter { return true }
		toolbar := TOOLBAR_COMMANDS
		for c in toolbar[TOOLBAR_PRESENT:] { if c == command { return true } }
		for g in RIBBON_TEXT { for e in g.entries { if e.command == command { return true } } }
		return false
	}
	return false
}

ribbon_is_control :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
	if id == 0 { return false }
	b := &w.ribbon_body
	for button in b.ids.buttons { if button == id { return true } }
	for button in b.ids.group_buttons { if button == id { return true } }
	for option in b.ids.options { if option == id { return true } }
	return id == w.ribbon.tabs_more_id
}
