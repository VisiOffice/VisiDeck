#+test
package main

import "core:fmt"
import "core:slice"
import "core:testing"
import "core:time"
import "dagda:dagda"
import deck "../deck"

// ribbon_reachable lists the commands a driver finds as ribbon buttons, on
// every tab, with each contextual tab's selection made.
ribbon_reachable :: proc(t: ^testing.T, f: ^Fixture, o: Ribbon_Test_Objects) -> (found: [Command]bool) {
	w := &f.window
	w.layout = .Ribbon
	for tab in Ribbon_Tab {
		ribbon_test_select_for(w, o, tab)
		testing.expect(t, window_action(w, w.ribbon.tab_ids[tab], .Activate))
		frame, ok := ribbon_test_frame(t, w, 2400)
		if !ok { continue }
		defer dagda.frame_destroy(&frame)
		for g in ribbon_groups(tab) {
			for e in g.entries {
				if k, is_dropdown := ribbon_dropdown(e.command); is_dropdown {
					if _, on := ribbon_test_find(frame, w.appearance.ids[int(k)]); on { found[e.command] = true }
					continue
				}
				if _, on := ribbon_test_find(frame, w.ribbon_body.ids.buttons[e.command]); on {
					found[e.command] = true
					// A submenu's button lists its items, so they are reachable too.
					if ribbon_is_submenu(e.command) {
						for item in ribbon_submenu_items(w, e.command) {
							for c in Command { if item.info.id != 0 && command_id(w, c)^ == item.info.id { found[c] = true } }
						}
					}
				}
			}
		}
	}
	return
}

Ribbon_Menu_Only :: struct {
	command: Command,
	reason:  string,
}

// Commands on the menus but deliberately not on the ribbon. The menu bar
// stays in both layouts, so these are reachable in Ribbon too.
RIBBON_MENU_ONLY := [?]Ribbon_Menu_Only {
	{.New, "File menu: the menu bar stays, so the ribbon has no File tab"},
	{.Open, "File menu"},
	{.Save, "File menu"},
	{.Save_As, "File menu"},
	{.Export, "File menu"},
	{.Export_PDF, "File menu"},
	{.Export_PPTX, "File menu"},
	{.Export_PNG, "File menu"},
	{.Shape_Delete, "Delete key and the object's context menu"},
	{.Duplicate_Box, "Edit menu and the object's context menu"},
	{.Review_Agent_Edits, "a session setting for agents, not an editing tool"},
	{.Rotate_Menu, "the ribbon shows its four commands in the Rotate group instead"},
	{.Toggle_Toolbar, "hides the toolbar or ribbon itself"},
	{.Grid_Guides, "a submenu heading; its items are on the View tab"},
	{.Appearance_Menu, "a submenu heading"},
	{.Appearance_System, "window appearance, a View menu setting"},
	{.Appearance_Light, "window appearance, a View menu setting"},
	{.Appearance_Dark, "window appearance, a View menu setting"},
	{.Toolbar_Layout_Menu, "a submenu heading"},
	{.List_Menu, "a submenu heading; Bullets, Numbering and the indents are in the Paragraph group"},
	{.Text_Valign, "a submenu heading; Text at Top, Middle and Bottom are in the Paragraph group"},
	{.Link, "Insert menu, Ctrl+K and the text context menu; no ribbon icon yet"},
	{.Remove_Link, "Insert menu, the Link dialog and the text context menu"},
	{.Toolbar_Compact, "chooses the layout itself"},
	{.Toolbar_Ribbon, "chooses the layout itself"},
	{.Collapse_Ribbon, "Ctrl+F1, or clicking the chosen tab"},
	{.Move_Up, "slide order: Slide menu and the slide list's context menu"},
	{.Move_Down, "slide order: Slide menu and the slide list's context menu"},
	{.Delete, "deletes a slide: Slide menu and the slide list's context menu"},
	{.Insert_Placeholder, "only in Slide Master view"},
	{.Getting_Started, "Help menu"},
	{.Keyboard_Shortcuts, "Help menu"},
	{.Report_Problem, "Help menu"},
	{.About, "Help menu"},
}

// The two layouts offer the same commands: everything the Compact toolbar
// shows is on the ribbon, every ribbon button has its menu item, and every
// menu command is on the ribbon or listed above with its reason. Menus and
// context menus are the same in both layouts.
@(test)
test_compact_and_ribbon_offer_the_same_commands :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	o, ok := ribbon_test_objects(t, &f)
	if !ok { return }

	menu_only: [Command]bool
	for e in RIBBON_MENU_ONLY {
		testing.expectf(t, e.reason != "", "%v needs a reason", e.command)
		testing.expectf(t, !menu_only[e.command], "%v is listed twice", e.command)
		menu_only[e.command] = true
	}

	// Compact: the toolbar's commands, as a driver finds them.
	w.layout = .Compact
	ribbon_test_select_for(w, o, .Shape_Format)
	compact: [Command]bool
	{
		frame, framed := ribbon_test_frame(t, w, 2400)
		if framed {
			defer dagda.frame_destroy(&frame)
			for command, i in TOOLBAR_COMMANDS {
				if _, on := ribbon_test_find(frame, w.toolbar_ids[i]); on { compact[command] = true }
			}
		}
	}
	testing.expect(t, compact_any(compact), "the Compact toolbar shows commands")

	ribbon := ribbon_reachable(t, &f, o)
	for command in Command {
		on_menu := command_id(w, command)^ != 0
		testing.expectf(t, !compact[command] || ribbon[command], "%v is on the Compact toolbar but not the ribbon", command)
		testing.expectf(t, !ribbon[command] || on_menu, "%v is on the ribbon but has no menu item", command)
		if menu_only[command] {
			testing.expectf(t, !ribbon[command], "%v is on the ribbon; take it off the menu-only list", command)
		} else if on_menu {
			testing.expectf(t, ribbon[command], "%v is on a menu but not the ribbon, and is not listed as menu-only", command)
		}
	}
}

// Groups that don't fit even collapsed go behind a More button, and tabs
// that don't fit behind a tab-row button; nothing runs past the window.
@(test)
test_ribbon_overflow_lists_what_does_not_fit :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.layout = .Ribbon
	b := &w.ribbon_body
	groups := ribbon_groups(.Home)

	for width := f32(1600); width >= 200; width -= 20 {
		frame, ok := ribbon_test_frame(t, w, width)
		if !ok { continue }
		defer dagda.frame_destroy(&frame)
		hidden := false
		for gi in 0 ..< len(groups) { hidden ||= b.levels[gi] == .Hidden }
		more, more_shown := ribbon_test_find(frame, b.ids.group_buttons[RIBBON_MORE])
		testing.expectf(t, hidden == more_shown, "at %v: More is shown exactly when groups are hidden", width)
		if more_shown { testing.expectf(t, more.bounds.x + more.bounds.width <= width, "at %v: More runs past the window", width) }
		for g, gi in groups {
			if b.levels[gi] < .Collapsed {
				for e in g.entries {
					if el, on := ribbon_test_find(frame, b.ids.buttons[e.command]); on {
						testing.expectf(t, el.bounds.x + el.bounds.width <= width, "at %v: %v runs past the window", width, e.command)
					}
				}
			}
		}
		for tab in Ribbon_Tab {
			if el, on := ribbon_test_find(frame, w.ribbon.tab_ids[tab]); on {
				testing.expectf(t, el.bounds.x + el.bounds.width <= width, "at %v: the %v tab runs past the window", width, tab)
			}
		}
	}

	// At 300 px some groups are hidden: More lists them by name, and
	// choosing one opens that group's commands.
	frame, ok := ribbon_test_frame(t, w, 300)
	if ok { dagda.frame_destroy(&frame) }
	last := len(groups) - 1
	testing.expect_value(t, b.levels[last], Ribbon_Level.Hidden)
	testing.expect(t, window_action(w, b.ids.group_buttons[RIBBON_MORE], .Activate))
	testing.expect_value(t, b.popover, Ribbon_Popover_Kind.More)
	frame, ok = ribbon_test_frame(t, w, 300)
	if ok { dagda.frame_destroy(&frame) }
	testing.expect(t, b.popover_count > 0)
	testing.expect_value(t, b.popover_items[b.popover_count - 1].text, groups[last].name)
	testing.expect(t, window_action(w, b.ids.options[b.popover_count - 1], .Activate))
	testing.expect_value(t, b.popover, Ribbon_Popover_Kind.Group)
	testing.expect_value(t, b.popover_group, last)
	frame, ok = ribbon_test_frame(t, w, 300)
	if ok { dagda.frame_destroy(&frame) }
	// One item per command, a submenu command's items in its place.
	expected := 0
	for e in groups[last].entries {
		expected += ribbon_is_submenu(e.command) ? len(ribbon_submenu_items(w, e.command)) : 1
	}
	testing.expect_value(t, b.popover_count, expected)
	ribbon_close_popover(w)

	// In a narrow window the tabs overflow too; the chosen tab stays shown.
	frame, ok = ribbon_test_frame(t, w, 200)
	if ok { dagda.frame_destroy(&frame) }
	testing.expect(t, w.ribbon.hidden_tabs != {})
	testing.expect(t, .Home not_in w.ribbon.hidden_tabs)
	testing.expect(t, .View in w.ribbon.hidden_tabs)
	testing.expect(t, window_action(w, w.ribbon.tabs_more_id, .Activate))
	testing.expect_value(t, b.popover, Ribbon_Popover_Kind.Tabs)
	frame, ok = ribbon_test_frame(t, w, 200)
	if ok { dagda.frame_destroy(&frame) }
	view := -1
	for it, i in b.popover_items[:b.popover_count] {
		if it.info.id == w.ribbon.tab_ids[.View] { view = i }
	}
	testing.expect(t, view >= 0, "View is listed")
	if view < 0 { return }
	testing.expect(t, window_action(w, b.ids.options[view], .Activate))
	testing.expect_value(t, w.ribbon.tab, Ribbon_Tab.View)
	frame, ok = ribbon_test_frame(t, w, 200)
	if !ok { return }
	defer dagda.frame_destroy(&frame)
	_, view_shown := ribbon_test_find(frame, w.ribbon.tab_ids[.View])
	testing.expect(t, view_shown, "the chosen tab is shown")
	testing.expect(t, .View not_in w.ribbon.hidden_tabs)
}

// Pressing a ribbon tab or formatting button keeps the caret in the text
// being edited, as Compact's formatting buttons do; New Slide does not.
@(test)
test_ribbon_formatting_keeps_the_caret :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.layout = .Ribbon
	o, ok := ribbon_test_objects(t, &f)
	if !ok { return }
	ribbon_test_select_for(w, o, .Text)
	frame, framed := ribbon_test_frame(t, w, 1600)
	if framed { dagda.frame_destroy(&frame) }
	press :: proc(w: ^Window, id: dagda.Object_Id) -> bool {
		return status_keep_focus(w, {has_target = true, target_id = id})
	}
	testing.expect(t, press(w, w.ribbon.tab_ids[.Text]))
	testing.expect(t, press(w, w.ribbon_body.ids.buttons[.Bold]))
	testing.expect(t, press(w, w.ribbon_body.ids.buttons[.Bullets]))
	testing.expect(t, press(w, w.ribbon_body.ids.buttons[.Text_Top]))
	testing.expect(t, !press(w, w.ribbon_body.ids.buttons[.Add_Slide]))
	testing.expect(t, !press(w, w.ribbon_body.ids.buttons[.Undo]))
}

// Switching layout, and building and laying out the next frame, fits in
// one frame at 60 Hz. The median of ten switches is checked, so one slow
// run on a busy machine does not fail it.
@(test)
test_switching_layout_takes_under_one_frame :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	frame, ok := ribbon_test_frame(t, w, 1180)
	if ok { dagda.frame_destroy(&frame) }
	samples: [10]f64
	for &sample, i in samples {
		start_tick := time.tick_now()
		testing.expect(t, command_run(w, i % 2 == 0 ? .Toolbar_Ribbon : .Toolbar_Compact, .Local))
		frame, ok = ribbon_test_frame(t, w, 1180)
		sample = time.duration_milliseconds(time.tick_since(start_tick))
		if ok { dagda.frame_destroy(&frame) }
	}
	slice.sort(samples[:])
	median := (samples[4] + samples[5]) / 2
	fmt.printfln("layout switch: median %.2f ms, slowest %.2f ms", median, samples[9])
	testing.expectf(t, median < 1000.0 / 60, "switching layout took %.2f ms, more than a frame", median)
}

compact_any :: proc(set: [Command]bool) -> bool {
	for on in set { if on { return true } }
	return false
}
