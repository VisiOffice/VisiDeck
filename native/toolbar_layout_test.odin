#+test
package main

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../deck"

toolbar_test_path :: proc(name: string) -> string {
	dir := strings.concatenate({"/tmp/visideck_toolbar_test_", name}, context.temp_allocator)
	return filepath.join({dir, "visideck", "toolbar.txt"}) or_else ""
}

toolbar_test_clear :: proc(path: string) {
	_ = os.remove(path)
	_ = os.remove(filepath.dir(path))
	_ = os.remove(filepath.dir(filepath.dir(path)))
}

toolbar_test_checked :: proc(w: ^Window, command: Command) -> bool {
	for chk in w.menus.checks {
		if chk.id == command_id(w, command)^ { return chk.checked.? or_else false }
	}
	return false
}

// toolbar_test_role finds the element a driver would find by role.
toolbar_test_role :: proc(t: ^testing.T, w: ^Window, role: string) -> (dagda.Resolved_Element, bool) {
	resolved, ok := dagda.resolve_canvas(window_canvas(w), DEFAULT_WINDOW_SIZE)
	testing.expect(t, ok, "element IDs must be unique within the window")
	defer dagda.frame_destroy(&resolved)
	for el in resolved.elements {
		if el.info.role == role { return el, true }
	}
	return {}, false
}

@(test)
test_view_toolbar_layout_menu_lists_compact_ribbon_and_collapse :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	menus_sync(w)

	// View ends with Toolbar Layout, which opens Compact, Ribbon and
	// Collapse Ribbon.
	view := w.menus.bar[int(Menu.View)].items
	last := view[len(view) - 1]
	testing.expect_value(t, last.info.role, ROLE_TOOLBAR_LAYOUT_MENU)
	testing.expect_value(t, last.text, "Toolbar Layout")
	sub := w.menus.objects.submenus[TOOLBAR_LAYOUT_SUBMENU_INDEX]
	testing.expect_value(t, sub.item_id, command_id(w, .Toolbar_Layout_Menu)^)
	labels := [3]string{"Compact", "Ribbon", "Collapse Ribbon"}
	testing.expect_value(t, len(sub.items), len(labels))
	for item, i in sub.items {
		testing.expect_value(t, item.text, labels[i])
		testing.expect(t, item.info.id != 0)
	}
	// Collapse Ribbon only applies to the ribbon.
	testing.expect(t, sub.items[0].enabled && sub.items[1].enabled && !sub.items[2].enabled)
	testing.expect(t, toolbar_test_checked(w, .Toolbar_Compact) && !toolbar_test_checked(w, .Toolbar_Ribbon))
	for command in ([4]Command{.Toolbar_Layout_Menu, .Toolbar_Compact, .Toolbar_Ribbon, .Collapse_Ribbon}) {
		testing.expect(t, command_access_key(w, command) != 0)
	}
	// Ctrl+F1 collapses the ribbon.
	testing.expect(t, strings.contains(DEFAULT_KEYMAP, `{"keys": "primary-f1", "action": "view.collapse_ribbon"}`))
	roles := COMMAND_ROLES
	testing.expect_value(t, roles[.Collapse_Ribbon], "view.collapse_ribbon")
}

@(test)
test_switching_to_the_ribbon_is_live_kept_and_leaves_the_deck_alone :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	path := toolbar_test_path("switch")
	defer delete(path)
	defer toolbar_test_clear(path)
	toolbar_layout_init(w, path)
	testing.expect_value(t, w.layout, Toolbar_Layout.Compact)

	// An edit to undo, and a selection, both of which a switch keeps.
	order, _ := deck.slide_order(&f.doc)
	w.selected = order[1]
	compact_h := toolbar_required_height(w)
	_, found := toolbar_test_role(t, w, RIBBON_TAB_ROLES[.Home])
	testing.expect(t, !found, "Compact has no ribbon tabs")
	revision := f.doc.revision
	undo := command_available(w, .Undo)

	// A driver may not change how the person's window is laid out.
	changed, handled := menu_action(w, command_id(w, .Toolbar_Ribbon)^, .Driver)
	testing.expect(t, handled && !changed)
	testing.expect_value(t, w.layout, Toolbar_Layout.Compact)
	testing.expect(t, !os.exists(path))

	changed, handled = menu_action(w, command_id(w, .Toolbar_Ribbon)^, .Local)
	testing.expect(t, handled && changed)
	testing.expect_value(t, w.layout, Toolbar_Layout.Ribbon)
	menus_sync(w)
	testing.expect(t, toolbar_test_checked(w, .Toolbar_Ribbon) && !toolbar_test_checked(w, .Toolbar_Compact))
	testing.expect(t, command_available(w, .Collapse_Ribbon))

	// The ribbon is its tab row over the groups of the current tab.
	testing.expect_value(t, toolbar_required_height(w), ribbon_tab_row_height(w) + ribbon_body_height(w))
	testing.expect(t, compact_h > 0)
	tab, has_tab := toolbar_test_role(t, w, RIBBON_TAB_ROLES[.Home])
	testing.expect(t, has_tab)
	testing.expect_value(t, tab.text, "Home")
	undo_el, has_undo := toolbar_test_role(t, w, ribbon_role(.Undo))
	testing.expect(t, has_undo, "Home shows Undo")
	testing.expect(t, undo_el.bounds.y >= tab.bounds.y + tab.bounds.height, "commands sit below the tabs")

	// The deck, its undo history and the selection are untouched.
	testing.expect_value(t, f.doc.revision, revision)
	testing.expect_value(t, command_available(w, .Undo), undo)
	testing.expect_value(t, w.selected, order[1])

	saved, err := os.read_entire_file(path, context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, string(saved), "ribbon\n")
	delete(saved)

	// And back again.
	changed, _ = menu_action(w, command_id(w, .Toolbar_Compact)^, .Local)
	testing.expect(t, changed)
	testing.expect_value(t, toolbar_required_height(w), compact_h)
	reloaded, _ := toolbar_load_settings(path)
	testing.expect_value(t, reloaded, Toolbar_Layout.Compact)
}

@(test)
test_collapsed_ribbon_shows_tabs_and_peeks_at_a_tab :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	path := toolbar_test_path("collapse")
	defer delete(path)
	defer toolbar_test_clear(path)
	toolbar_layout_init(w, path)

	// Nothing to collapse in Compact.
	changed, handled := menu_action(w, command_id(w, .Collapse_Ribbon)^, .Local)
	testing.expect(t, handled && !changed)
	testing.expect(t, !w.ribbon.collapsed)

	_, _ = menu_action(w, command_id(w, .Toolbar_Ribbon)^, .Local)
	full_h := toolbar_required_height(w)
	changed, handled = menu_action(w, command_id(w, .Collapse_Ribbon)^, .Local)
	testing.expect(t, handled && changed)
	testing.expect(t, w.ribbon.collapsed)
	menus_sync(w)
	testing.expect(t, toolbar_test_checked(w, .Collapse_Ribbon))

	// Collapsed: the tab row only, and none of the commands.
	tabs_h := ribbon_tab_row_height(w)
	testing.expect_value(t, toolbar_required_height(w), tabs_h)
	testing.expect(t, tabs_h < full_h)
	_, has_tab := toolbar_test_role(t, w, RIBBON_TAB_ROLES[.Home])
	testing.expect(t, has_tab)
	_, has_undo := toolbar_test_role(t, w, ribbon_role(.Undo))
	testing.expect(t, !has_undo)
	saved, err := os.read_entire_file(path, context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, string(saved), "ribbon collapsed\n")
	delete(saved)

	// Clicking the tab shows its commands; using one puts them away.
	home := w.ribbon.tab_ids[.Home]
	testing.expect(t, window_action(w, home, .Activate))
	testing.expect(t, w.ribbon.peek)
	testing.expect_value(t, toolbar_required_height(w), full_h)
	_, has_undo = toolbar_test_role(t, w, ribbon_role(.Undo))
	testing.expect(t, has_undo)
	_ = window_action(w, command_id(w, .Toggle_Notes)^, .Activate)
	testing.expect(t, !w.ribbon.peek)
	testing.expect_value(t, toolbar_required_height(w), tabs_h)

	// Clicking the tab twice shows and then hides them.
	_ = window_action(w, home, .Activate)
	_ = window_action(w, home, .Activate)
	testing.expect(t, !w.ribbon.peek)

	// Ctrl+F1 again expands it.
	changed, _ = menu_action(w, command_id(w, .Collapse_Ribbon)^, .Local)
	testing.expect(t, changed && !w.ribbon.collapsed)
	testing.expect_value(t, toolbar_required_height(w), full_h)

	// Hiding the toolbar hides the ribbon too, and leaves nothing to collapse.
	w.toolbar_hidden = true
	testing.expect_value(t, toolbar_required_height(w), f32(0))
	testing.expect(t, !command_available(w, .Collapse_Ribbon))
}

@(test)
test_toolbar_layout_survives_a_restart :: proc(t: ^testing.T) {
	path := toolbar_test_path("restart")
	defer delete(path)
	defer toolbar_test_clear(path)
	testing.expect(t, toolbar_save_settings(path, .Ribbon, true))

	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	toolbar_layout_init(&f.window, path)
	testing.expect_value(t, f.window.layout, Toolbar_Layout.Ribbon)
	testing.expect(t, f.window.ribbon.collapsed)

	// Anything unreadable starts in Compact, expanded.
	cases := [?]string{"", "sepia", "collapsed", "  ribbon  \n", "compact collapsed\n"}
	want := [?]Toolbar_Layout{.Compact, .Compact, .Compact, .Ribbon, .Compact}
	want_collapsed := [?]bool{false, false, false, false, true}
	for text, i in cases {
		layout, collapsed := toolbar_parse_settings(text)
		testing.expect_value(t, layout, want[i])
		testing.expect_value(t, collapsed, want_collapsed[i])
	}
	layout, collapsed := toolbar_load_settings("")
	testing.expect_value(t, layout, Toolbar_Layout.Compact)
	testing.expect(t, !collapsed)
	// No settings file keeps the choice for the session only.
	testing.expect(t, !toolbar_save_settings("", .Ribbon, false))
}

@(test)
test_headless_runs_use_compact_unless_given_a_settings_file :: proc(t: ^testing.T) {
	// Only this test sets the variable.
	_ = os.unset_env(TOOLBAR_SETTINGS_ENV)
	testing.expect_value(t, toolbar_settings_for_run("/home/a/.config/visideck/toolbar.txt", false), "/home/a/.config/visideck/toolbar.txt")
	testing.expect_value(t, toolbar_settings_for_run("/home/a/.config/visideck/toolbar.txt", true), "")
	_ = os.set_env(TOOLBAR_SETTINGS_ENV, "/tmp/ribbon.txt")
	defer _ = os.unset_env(TOOLBAR_SETTINGS_ENV)
	testing.expect_value(t, toolbar_settings_for_run("/home/a/.config/visideck/toolbar.txt", true), "/tmp/ribbon.txt")
	testing.expect_value(t, toolbar_settings_for_run("/home/a/.config/visideck/toolbar.txt", false), "/tmp/ribbon.txt")
}
