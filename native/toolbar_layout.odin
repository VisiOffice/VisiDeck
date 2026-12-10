// Toolbar layouts (#67): View > Toolbar Layout chooses Compact, a menu bar
// over one short toolbar, or Ribbon, a row of tabs over the same commands.
// Both lay out the same Command set; only where a command appears changes.
//
// The choice and whether the ribbon is collapsed are kept in
// ~/.config/visideck/toolbar.txt, beside appearance.txt, and change the
// window at once. Ctrl+F1 (View > Toolbar Layout > Collapse Ribbon)
// collapses the ribbon to its tab row; clicking a tab then shows its
// commands until one is used or the tab is clicked again.
//
// The ribbon's tabs and groups are in ribbon.odin.
package main

import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "dagda:dagda"
import aw "../atomic_write"

Toolbar_Layout :: enum u8 {
	Compact,
	Ribbon,
}

// The words toolbar.txt holds: the layout, then "collapsed" when the
// ribbon is collapsed.
TOOLBAR_LAYOUT_WORDS :: [Toolbar_Layout]string {
	.Compact = "compact",
	.Ribbon  = "ribbon",
}
RIBBON_COLLAPSED_WORD :: "collapsed"

Ribbon_Tab :: enum u8 {
	Home,
	Insert,
	Design,
	Slide_Show,
	View,
	// Contextual tabs (#69), shown after the fixed tabs while the selection
	// calls for them: see ribbon_context.
	Shape_Format,
	Picture_Format,
	Text,
}

RIBBON_TAB_LABELS :: [Ribbon_Tab]string {
	.Home       = "Home",
	.Insert     = "Insert",
	.Design     = "Design",
	.Slide_Show = "Slide Show",
	.View       = "View",
	.Shape_Format   = "Shape Format",
	.Picture_Format = "Picture Format",
	.Text           = "Text",
}

RIBBON_TAB_ROLES :: [Ribbon_Tab]string {
	.Home       = "ribbon.tab.home",
	.Insert     = "ribbon.tab.insert",
	.Design     = "ribbon.tab.design",
	.Slide_Show = "ribbon.tab.slide_show",
	.View       = "ribbon.tab.view",
	.Shape_Format   = "ribbon.tab.shape_format",
	.Picture_Format = "ribbon.tab.picture_format",
	.Text           = "ribbon.tab.text",
}

ROLE_TOOLBAR_LAYOUT_MENU :: "view.toolbar_layout"
ROLE_COLLAPSE_RIBBON :: "view.collapse_ribbon"

// The View > Toolbar Layout submenu, in order.
TOOLBAR_LAYOUT_COMMANDS :: [3]Command{.Toolbar_Compact, .Toolbar_Ribbon, .Collapse_Ribbon}

// The menu IDs, one per tab, and the tab strip's background, border and
// the line that marks the contextual tabs.
TOOLBAR_LAYOUT_ID_COUNT :: 4 + len(Ribbon_Tab) + 4

Ribbon_State :: struct {
	collapsed:     bool,
	// Collapsed, but showing the current tab's commands until one is
	// used or the tab is clicked again.
	peek:          bool,
	tab:           Ribbon_Tab,
	// The last fixed tab chosen, shown again when a contextual tab goes
	// away with its selection.
	fixed_tab:     Ribbon_Tab,
	settings_path: string, // toolbar.txt; "" keeps the choice for the session
	menu_ids:      [4]dagda.Object_Id, // Toolbar Layout, Compact, Ribbon, Collapse Ribbon
	tab_ids:       [Ribbon_Tab]dagda.Object_Id,
	strip_id:      dagda.Object_Id,
	strip_border_id: dagda.Object_Id,
	context_id:    dagda.Object_Id,
	// The button that lists the tabs that don't fit, and those tabs.
	tabs_more_id:  dagda.Object_Id,
	tabs_more_rect: dagda.Rect,
	hidden_tabs:   bit_set[Ribbon_Tab],
}

toolbar_settings_file :: proc() -> string {
	dir, err := os.user_config_dir(context.allocator)
	if err != nil { return "" }
	defer delete(dir)
	return filepath.join({dir, "visideck", "toolbar.txt"}) or_else ""
}

// The test seam: a toolbar.txt to use in place of the person's, also in
// a headless run. Set but empty to use none.
TOOLBAR_SETTINGS_ENV :: "VISIDECK_TOOLBAR_SETTINGS"

// toolbar_settings_for_run is the file a run reads and writes: the test
// seam's when set, none for a headless run, else the person's.
toolbar_settings_for_run :: proc(person: string, headless: bool) -> string {
	if path, set := os.lookup_env(TOOLBAR_SETTINGS_ENV, context.temp_allocator); set {
		return path
	}
	return headless ? "" : person
}

toolbar_parse_settings :: proc(text: string) -> (layout: Toolbar_Layout, collapsed: bool) {
	words := TOOLBAR_LAYOUT_WORDS
	rest := text
	first := true
	for word in strings.fields_iterator(&rest) {
		if first {
			for name, l in words {
				if word == name { layout = l }
			}
			first = false
		} else if word == RIBBON_COLLAPSED_WORD {
			collapsed = true
		}
	}
	return
}

toolbar_load_settings :: proc(path: string) -> (layout: Toolbar_Layout, collapsed: bool) {
	if path == "" { return }
	bytes, err := os.read_entire_file(path, context.allocator)
	if err != nil { return }
	defer delete(bytes)
	return toolbar_parse_settings(string(bytes))
}

toolbar_save_settings :: proc(path: string, layout: Toolbar_Layout, collapsed: bool) -> bool {
	if path == "" { return false }
	if dir := filepath.dir(path); len(dir) > 0 && dir != "." {
		_ = os.make_directory_all(dir)
	}
	words := TOOLBAR_LAYOUT_WORDS
	line := collapsed ? strings.concatenate({words[layout], " ", RIBBON_COLLAPSED_WORD, "\n"}, context.temp_allocator) : strings.concatenate({words[layout], "\n"}, context.temp_allocator)
	exists, perm, inspect_err := aw.inspect(path)
	if inspect_err != .None { return false }
	return aw.write_bytes(path, transmute([]u8)line, exists, perm) == .None
}

// toolbar_layout_init reads the saved layout, so the first frame already
// has it.
toolbar_layout_init :: proc(w: ^Window, settings_path: string) {
	w.ribbon.settings_path = settings_path
	w.layout, w.ribbon.collapsed = toolbar_load_settings(settings_path)
}

toolbar_layout_save :: proc(w: ^Window) {
	_ = toolbar_save_settings(w.ribbon.settings_path, w.layout, w.ribbon.collapsed)
}

// toolbar_layout_choose switches the layout and saves it. The selection,
// the caret and undo belong to the deck and the window, not the toolbar,
// so they are untouched.
toolbar_layout_choose :: proc(w: ^Window, layout: Toolbar_Layout) -> bool {
	if w.layout == layout { return false }
	w.layout = layout
	w.ribbon.peek = false
	ribbon_close_popover(w)
	w.chrome.layout_menu_open = false
	toolbar_layout_save(w)
	return true
}

ribbon_set_collapsed :: proc(w: ^Window, collapsed: bool) -> bool {
	if w.ribbon.collapsed == collapsed { return false }
	w.ribbon.collapsed = collapsed
	w.ribbon.peek = false
	ribbon_close_popover(w)
	if collapsed { w.chrome.layout_menu_open = false }
	toolbar_layout_save(w)
	return true
}

// ribbon_shown is whether the window draws the ribbon's tab row.
ribbon_shown :: proc(w: ^Window) -> bool {
	return w.layout == .Ribbon && !w.toolbar_hidden && !w.presenting
}

// ribbon_body_hidden is whether the ribbon shows only its tabs.
ribbon_body_hidden :: proc(w: ^Window) -> bool {
	return w.ribbon.collapsed && !w.ribbon.peek
}

// ribbon_tab_row_height is the tab row's height, or 0 without a ribbon.
ribbon_tab_row_height :: proc(w: ^Window) -> f32 {
	if !ribbon_shown(w) { return 0 }
	return math.ceil(w.chrome.button_h + 8)
}

// toolbar_body_rect is where the toolbar's commands go: the toolbar's
// region below the ribbon's tabs.
toolbar_body_rect :: proc(w: ^Window) -> dagda.Rect {
	r := w.chrome.toolbar_rect
	tabs := min(ribbon_tab_row_height(w), r.height)
	return {r.x, r.y + tabs, r.width, r.height - tabs}
}

ribbon_is_tab :: proc(w: ^Window, id: dagda.Object_Id) -> (Ribbon_Tab, bool) {
	if id == 0 { return {}, false }
	for tab_id, tab in w.ribbon.tab_ids {
		if tab_id == id { return tab, true }
	}
	return {}, false
}

// ribbon_tab_action handles a click on a tab. A collapsed ribbon shows
// the tab's commands, or puts them away when that tab is clicked again.
ribbon_tab_action :: proc(w: ^Window, id: dagda.Object_Id) -> (changed: bool, handled: bool) {
	tab, ok := ribbon_is_tab(w, id)
	if !ok || !ribbon_shown(w) || !ribbon_tab_shown(w, tab) { return false, ok }
	if tab not_in RIBBON_CONTEXTUAL { w.ribbon.fixed_tab = tab }
	if w.ribbon.collapsed {
		w.ribbon.peek = !(w.ribbon.peek && w.ribbon.tab == tab)
	}
	if w.ribbon.tab != tab { ribbon_close_popover(w) }
	w.ribbon.tab = tab
	return true, true
}

// ribbon_end_peek puts a collapsed ribbon's commands away again once
// something other than a tab is used.
ribbon_end_peek :: proc(w: ^Window, id: dagda.Object_Id) {
	if !w.ribbon.peek { return }
	if _, is_tab := ribbon_is_tab(w, id); is_tab { return }
	if ribbon_is_control(w, id) || ribbon_owns(w, id) { return }
	w.ribbon.peek = false
}

ribbon_view_ids :: proc(w: ^Window, out: []^dagda.Object_Id) -> (n: int) {
	r := &w.ribbon
	for &id in r.menu_ids { out[n] = &id; n += 1 }
	for &id in r.tab_ids { out[n] = &id; n += 1 }
	out[n] = &r.strip_id
	n += 1
	out[n] = &r.strip_border_id
	n += 1
	out[n] = &r.context_id
	n += 1
	out[n] = &r.tabs_more_id
	n += 1
	return
}

// ribbon_tab_elements writes the tab strip: a surface, the tabs, and a
// line under it when the commands are put away.
ribbon_tab_elements :: proc(w: ^Window, out: []dagda.Canvas_Element, strip: dagda.Rect) -> (n: int) {
	c := &w.chrome
	t := c.tokens
	r := &w.ribbon
	ribbon_sync_tab(w)
	chrome_add_graphic(w, {id = r.strip_id, fill = t.surface})
	out[n] = {info = {id = r.strip_id}, kind = .Rectangle, bounds = strip}
	n += 1
	if ribbon_body_hidden(w) {
		chrome_add_graphic(w, {id = r.strip_border_id, fill = t.border})
		out[n] = {info = {id = r.strip_border_id}, kind = .Rectangle, bounds = {strip.x, strip.y + strip.height - 1, strip.width, 1}}
		n += 1
	}
	labels := RIBBON_TAB_LABELS
	roles := RIBBON_TAB_ROLES
	x := strip.x + 8
	h := c.button_h
	y := strip.y + (strip.height - h) * 0.5
	contextual_tabs := ribbon_context(w)
	// Measure the tabs the selection shows, then hide tabs until they fit
	// beside a More button, always keeping the chosen tab.
	widths: [Ribbon_Tab]f32
	shown: bit_set[Ribbon_Tab]
	for tab in Ribbon_Tab {
		if tab in RIBBON_CONTEXTUAL && tab not_in contextual_tabs { continue }
		widths[tab] = max(h, math.ceil(chrome_measure_text(w, labels[tab], c.control_px)) + 24)
		shown += {tab}
	}
	tab_gap := c.omarchy_look ? f32(4) : f32(2)
	row_width :: proc(widths: [Ribbon_Tab]f32, shown: bit_set[Ribbon_Tab], gap: f32) -> (sum: f32) {
		for tab in shown { sum += widths[tab] + gap }
		if shown & RIBBON_CONTEXTUAL != {} { sum += 6 }
		return
	}
	more_label :: "»"
	more_w := max(h, math.ceil(chrome_measure_text(w, more_label, c.control_px)) + 20)
	room := strip.width - 16
	r.hidden_tabs = {}
	if row_width(widths, shown, tab_gap) > room {
		// Fixed tabs go first, from the right: while the selection shows a
		// contextual tab, it is the one most likely to be wanted.
		for pass in 0 ..< 2 {
			for i := len(Ribbon_Tab) - 1; i >= 0; i -= 1 {
				tab := Ribbon_Tab(i)
				if (tab in RIBBON_CONTEXTUAL) != (pass == 1) { continue }
				if tab in shown && tab != r.tab && row_width(widths, shown - r.hidden_tabs, tab_gap) + more_w > room {
					r.hidden_tabs += {tab}
				}
			}
		}
	}
	context_x := f32(-1)
	for tab in shown - r.hidden_tabs {
		contextual := tab in RIBBON_CONTEXTUAL
		if contextual && context_x < 0 {
			x += 6 // a gap before the contextual tabs
			context_x = x
		}
		width := widths[tab]
		id := r.tab_ids[tab]
		out[n] = {info = {id = id, role = roles[tab]}, kind = .Button, text = labels[tab], bounds = {x, y, width, h}}
		style := chrome_ghost_button_style(w, tab == r.tab && !ribbon_body_hidden(w))
		// Contextual tabs are marked by their accent text and the accent
		// line above them, as in other office suites.
		if contextual && !(tab == r.tab && !ribbon_body_hidden(w)) { style.text = t.accent }
		chrome_add_button_style(w, id, style)
		n += 1
		x += width + tab_gap
	}
	r.tabs_more_rect = {}
	if r.hidden_tabs != {} {
		r.tabs_more_rect = {x, y, more_w, h}
		out[n] = {info = {id = r.tabs_more_id, role = "ribbon.tab.more"}, kind = .Button, text = more_label, bounds = r.tabs_more_rect}
		chrome_add_button_style(w, r.tabs_more_id, chrome_ghost_button_style(w, w.ribbon_body.popover == .Tabs))
		chrome_add_a11y(w, {id = r.tabs_more_id, role = .Button, name = "More tabs"})
		n += 1
		if w.ribbon_body.popover == .Tabs { w.ribbon_body.popover_anchor = r.tabs_more_rect }
		x += more_w + tab_gap
	} else if w.ribbon_body.popover == .Tabs {
		ribbon_close_popover(w)
	}
	if context_x >= 0 {
		chrome_add_graphic(w, {id = r.context_id, fill = t.accent})
		out[n] = {info = {id = r.context_id}, kind = .Rectangle, bounds = {context_x, max(strip.y, y - 3), x - tab_gap - context_x, 2}}
		n += 1
	}
	return
}

// toolbar_layout_menu_sync lists Toolbar Layout last in View, gives it
// its submenu and marks the layout and whether the ribbon is collapsed.
toolbar_layout_menu_sync :: proc(w: ^Window, checks: []dagda.Menu_Check) {
	n := int(Command.Grid_Guides) - int(Command.Toggle_Toolbar) + 2
	w.menus.view_items[n] = w.menus.bar_items[int(Command.Toolbar_Layout_Menu)]
	checks[0] = {id = command_id(w, .Toolbar_Compact)^, checked = w.layout == .Compact}
	checks[1] = {id = command_id(w, .Toolbar_Ribbon)^, checked = w.layout == .Ribbon}
	checks[2] = {id = command_id(w, .Collapse_Ribbon)^, checked = w.layout == .Ribbon && w.ribbon.collapsed}
	if objs := w.menus.objects; objs != nil {
		objs.submenus[TOOLBAR_LAYOUT_SUBMENU_INDEX] = {
			item_id = command_id(w, .Toolbar_Layout_Menu)^,
			items   = w.menus.bar_items[int(Command.Toolbar_Compact):int(Command.Collapse_Ribbon) + 1],
		}
	}
}
