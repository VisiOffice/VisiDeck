package main

import "core:testing"
import "dagda:dagda"
import deck "../deck"

// ribbon_test_frame builds the window at a width and resolves it.
ribbon_test_frame :: proc(t: ^testing.T, w: ^Window, width: f32) -> (dagda.Frame, bool) {
	w.viewport = {width, 800}
	resolved, ok := dagda.resolve_canvas(window_canvas(w), w.viewport)
	testing.expect(t, ok, "element IDs must be unique within the window")
	return resolved, ok
}

ribbon_test_find :: proc(frame: dagda.Frame, id: dagda.Object_Id) -> (dagda.Resolved_Element, bool) {
	for el in frame.elements {
		if el.info.id == id { return el, true }
	}
	return {}, false
}

ribbon_test_a11y_name :: proc(w: ^Window, id: dagda.Object_Id) -> string {
	for node in w.chrome.a11y_nodes[:w.chrome.a11y_used] {
		if node.id == id { return node.name }
	}
	return ""
}

@(test)
test_ribbon_tabs_fit_their_tables :: proc(t: ^testing.T) {
	for tab in Ribbon_Tab {
		groups := ribbon_groups(tab)
		testing.expect(t, len(groups) > 0)
		testing.expect(t, len(groups) <= RIBBON_GROUP_CAP, "a tab has more groups than the ribbon draws")
		entries := 0
		for g in groups {
			testing.expect(t, g.name != "" && g.role != "" && len(g.entries) > 0)
			entries += len(g.entries)
			for e in g.entries {
				if g.layout == .Rows { testing.expect(t, e.row >= 0 && e.row <= 2) }
			}
		}
		testing.expect(t, entries <= RIBBON_ENTRY_CAP, "a tab has more commands than the ribbon draws")
	}
}

// Every button is drawn, named, and enabled exactly when its menu item is.
@(test)
test_every_ribbon_button_matches_its_menu_item :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.layout = .Ribbon
	for tab in Ribbon_Tab {
		testing.expect(t, window_action(w, w.ribbon.tab_ids[tab], .Activate))
		testing.expect_value(t, w.ribbon.tab, tab)
		frame, ok := ribbon_test_frame(t, w, 2400)
		if !ok { continue }
		defer dagda.frame_destroy(&frame)
		for level in w.ribbon_body.levels[:len(ribbon_groups(tab))] {
			testing.expect_value(t, level, Ribbon_Level.Full)
		}
		for g in ribbon_groups(tab) {
			for e in g.entries {
				if _, is_dropdown := ribbon_dropdown(e.command); is_dropdown { continue }
				id := w.ribbon_body.ids.buttons[e.command]
				el, found := ribbon_test_find(frame, id)
				testing.expectf(t, found, "%v: %v is not on the ribbon", tab, e.command)
				if !found { continue }
				testing.expect_value(t, el.kind, dagda.Element_Kind.Button)
				testing.expect_value(t, el.info.role, ribbon_role(e.command))
				testing.expectf(t, el.disabled == !command_available(w, e.command), "%v: availability differs from the menu", e.command)
				testing.expect_value(t, ribbon_test_a11y_name(w, id), command_label(w, e.command))
			}
		}
	}
}

@(test)
test_ribbon_buttons_run_their_commands_and_show_their_state :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.layout = .Ribbon
	_ = window_action(w, w.ribbon.tab_ids[.View], .Activate)
	menus_sync(w)
	before := toolbar_test_checked(w, .Show_Grid)
	id := w.ribbon_body.ids.buttons[.Show_Grid]

	toggle_state :: proc(w: ^Window, id: dagda.Object_Id) -> (dagda.Toggle_State, bool) {
		for entry in w.notes_toggle {
			if entry.id == id { return entry.state.? or_else .Off, true }
		}
		return .Off, false
	}
	frame, ok := ribbon_test_frame(t, w, 1600)
	if ok { dagda.frame_destroy(&frame) }
	state, is_toggle := toggle_state(w, id)
	testing.expect(t, is_toggle, "Gridlines is a toggle")
	testing.expect_value(t, state == .On, before)

	testing.expect(t, window_action(w, id, .Activate))
	menus_sync(w)
	testing.expect_value(t, toolbar_test_checked(w, .Show_Grid), !before)
	frame, ok = ribbon_test_frame(t, w, 1600)
	if ok { dagda.frame_destroy(&frame) }
	state, _ = toggle_state(w, id)
	testing.expect_value(t, state == .On, !before)
}

// Groups shrink from the right, a step at a time, and never clip a label.
@(test)
test_ribbon_shrinks_groups_in_order_without_clipping :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.layout = .Ribbon
	for tab in Ribbon_Tab {
		_ = window_action(w, w.ribbon.tab_ids[tab], .Activate)
		groups := ribbon_groups(tab)
		previous: [RIBBON_GROUP_CAP]Ribbon_Level
		for width := f32(2400); width >= 300; width -= 20 {
			levels := ribbon_fit(w, groups, width)
			for i in 0 ..< len(groups) {
				testing.expectf(t, levels[i] >= previous[i], "%v at %v: a group grew as the window narrowed", tab, width)
				if i + 1 < len(groups) {
					testing.expectf(t, levels[i] <= levels[i + 1], "%v at %v: a group shrank before the one to its right", tab, width)
				}
			}
			previous = levels
		}
		for width in ([3]f32{1600, 1180, 820}) {
			frame, ok := ribbon_test_frame(t, w, width)
			if !ok { continue }
			for el in frame.elements {
				if el.kind != .Label || el.text == "" { continue }
				is_ribbon := false
				for label in w.ribbon_body.ids.labels { is_ribbon ||= label == el.info.id }
				for label in w.ribbon_body.ids.group_labels { is_ribbon ||= label == el.info.id }
				if !is_ribbon { continue }
				px := f32(0)
				inset := f32(0)
				for entry in w.label_styles {
					if entry.id == el.info.id {
						px = entry.style.font_size.? or_else 0
						inset = entry.style.inset.? or_else 0
					}
				}
				testing.expect(t, px > 0)
				testing.expectf(t, chrome_measure_text(w, el.text, px, true) <= el.bounds.width - 2 * inset + 0.5,
					"%v at %v: %q is clipped", tab, width, el.text)
			}
			dagda.frame_destroy(&frame)
		}
	}
}

// A collapsed group opens a list of its commands; a list item runs its
// command and puts the list away.
@(test)
test_a_collapsed_group_lists_its_commands :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.layout = .Ribbon
	_ = window_action(w, w.ribbon.tab_ids[.View], .Activate)
	frame, ok := ribbon_test_frame(t, w, 160)
	if ok { dagda.frame_destroy(&frame) }
	show := -1
	for g, i in ribbon_groups(.View) {
		if g.name == "Show" { show = i }
	}
	testing.expect(t, show >= 0)
	if show < 0 { return }
	testing.expect_value(t, w.ribbon_body.levels[show], Ribbon_Level.Collapsed)
	group := w.ribbon_body.ids.group_buttons[show]
	testing.expect_value(t, ribbon_test_a11y_name(w, group), "Show")

	testing.expect(t, window_action(w, group, .Activate))
	testing.expect(t, ribbon_popover_open(w))
	frame, ok = ribbon_test_frame(t, w, 160)
	if !ok { return }
	defer dagda.frame_destroy(&frame)
	testing.expect_value(t, w.ribbon_body.popover_count, 3)
	_, listed := ribbon_test_find(frame, w.ribbon_body.ids.options[0])
	testing.expect(t, listed)
	testing.expect_value(t, w.ribbon_body.popover_items[0].info.id, command_id(w, .Show_Grid)^)

	menus_sync(w)
	before := toolbar_test_checked(w, .Show_Grid)
	testing.expect(t, window_action(w, w.ribbon_body.ids.options[0], .Activate))
	menus_sync(w)
	testing.expect_value(t, toolbar_test_checked(w, .Show_Grid), !before)
	testing.expect(t, !ribbon_popover_open(w))

	// Clicking the group again after opening it puts the list away.
	_ = window_action(w, group, .Activate)
	_ = window_action(w, group, .Activate)
	testing.expect(t, !ribbon_popover_open(w))
}

// Layout opens the same list as its menu item, and a choice applies it.
@(test)
test_a_submenu_button_lists_its_menu_items :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.layout = .Ribbon
	menus_sync(w)
	frame, ok := ribbon_test_frame(t, w, 1600)
	if ok { dagda.frame_destroy(&frame) }
	layout := w.ribbon_body.ids.buttons[.Layout]
	testing.expect(t, window_action(w, layout, .Activate))
	testing.expect(t, ribbon_popover_open(w))
	frame, ok = ribbon_test_frame(t, w, 1600)
	if ok { dagda.frame_destroy(&frame) }
	items := ribbon_submenu_items(w, .Layout)
	testing.expect(t, len(items) > 1)
	testing.expect_value(t, w.ribbon_body.popover_count, len(items))
	for it, i in items[:min(len(items), RIBBON_POPOVER_CAP)] {
		testing.expect_value(t, w.ribbon_body.popover_items[i].info.id, it.info.id)
	}

	// Choosing an item does what choosing it in the menu does.
	revision := f.doc.revision
	pick := -1
	for it, i in items {
		if checked, _ := ribbon_checked(w, it.info.id); !checked && it.enabled { pick = i; break }
	}
	testing.expect(t, pick >= 0)
	if pick < 0 { return }
	testing.expect(t, window_action(w, w.ribbon_body.ids.options[pick], .Activate))
	testing.expect(t, f.doc.revision != revision, "the chosen layout is applied")
	testing.expect(t, !ribbon_popover_open(w))
	testing.expect(t, command_available(w, .Undo))
}

// Buttons after a collapsed group are as wide as their labels need.
@(test)
test_buttons_after_a_collapsed_group_keep_their_widths :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.layout = .Ribbon
	groups := ribbon_groups(.Home)
	for width := f32(1800); width >= 300; width -= 40 {
		frame, ok := ribbon_test_frame(t, w, width)
		if !ok { continue }
		slot := 0
		for g, gi in groups {
			level := w.ribbon_body.levels[gi]
			for e in g.entries {
				defer slot += 1
				if level == .Collapsed { continue }
				if _, is_dropdown := ribbon_dropdown(e.command); is_dropdown { continue }
				el, found := ribbon_test_find(frame, w.ribbon_body.ids.buttons[e.command])
				testing.expectf(t, found, "%v at %v is missing", e.command, width)
				if found {
					testing.expectf(t, el.bounds.width == ribbon_entry_width(w, e, level), "%v at %v: wrong width", e.command, width)
				}
			}
		}
		dagda.frame_destroy(&frame)
	}
}
