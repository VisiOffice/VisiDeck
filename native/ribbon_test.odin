#+test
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

// A rectangle, a second rectangle, a picture and a text box on the first slide.
Ribbon_Test_Objects :: struct { rect, rect2, picture, box: dagda.Object_Id }

ribbon_test_objects :: proc(t: ^testing.T, f: ^Fixture) -> (o: Ribbon_Test_Objects, ok: bool) {
	s := deck.slide_by_id(&f.doc, f.window.selected)
	e1, e2, e3, e4: deck.Error
	o.rect, e1 = deck.insert_shape(&f.doc, s.id, {kind = .Rectangle, rect = {500_000, 500_000, 1_000_000, 1_000_000}}, PERSON)
	o.rect2, e2 = deck.insert_shape(&f.doc, s.id, {kind = .Ellipse, rect = {3_000_000, 2_000_000, 1_000_000, 1_000_000}}, PERSON)
	o.picture, e3 = deck.insert_shape(&f.doc, s.id, default_shape(.Picture), PERSON, #load("../tests/fixtures/shape-tile.png", []u8))
	o.box, e4 = deck.insert_text_box(&f.doc, s.id, {4_000_000, 1_000_000, 2_000_000, 1_000_000}, PERSON)
	ok = testing.expect(t, e1 == .None && e2 == .None && e3 == .None && e4 == .None)
	window_canvas(&f.window)
	return
}

// ribbon_test_select_for selects what a contextual tab needs, or nothing.
ribbon_test_select_for :: proc(w: ^Window, o: Ribbon_Test_Objects, tab: Ribbon_Tab) {
	w.format.selection = {}
	#partial switch tab {
	case .Shape_Format:   select_frame(w, o.rect)
	case .Picture_Format: select_frame(w, o.picture)
	case .Text:
		select_frame(w, o.box)
		w.format.selection = {active = true, id = o.box}
	}
	window_canvas(w)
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
	objects, have_objects := ribbon_test_objects(t, &f)
	if !have_objects { return }
	for tab in Ribbon_Tab {
		ribbon_test_select_for(w, objects, tab)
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
				testing.expectf(t, chrome_measure_text(w, el.text, px) <= el.bounds.width - 2 * inset + 0.5,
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
	show := -1
	for g, i in ribbon_groups(.View) {
		if g.name == "Show" { show = i }
	}
	testing.expect(t, show >= 0)
	if show < 0 { return }
	// The widest window in which Show is collapsed but not yet hidden.
	width := f32(1200)
	for ; width >= 100; width -= 10 {
		frame, ok := ribbon_test_frame(t, w, width)
		if ok { dagda.frame_destroy(&frame) }
		if w.ribbon_body.levels[show] >= .Collapsed { break }
	}
	testing.expect_value(t, w.ribbon_body.levels[show], Ribbon_Level.Collapsed)
	group := w.ribbon_body.ids.group_buttons[show]
	testing.expect_value(t, ribbon_test_a11y_name(w, group), "Show")

	testing.expect(t, window_action(w, group, .Activate))
	testing.expect(t, ribbon_popover_open(w))
	frame, ok := ribbon_test_frame(t, w, width)
	if !ok { return }
	defer dagda.frame_destroy(&frame)
	testing.expect_value(t, w.ribbon_body.popover_count, 4)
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
				if level >= .Collapsed { continue }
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

// Contextual tabs appear with their selection, after the fixed tabs, and
// never take over the ribbon on their own.
@(test)
test_contextual_tabs_follow_the_selection :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.layout = .Ribbon
	o, ok := ribbon_test_objects(t, &f)
	if !ok { return }

	shown :: proc(t: ^testing.T, w: ^Window) -> (tabs: bit_set[Ribbon_Tab]) {
		frame, ok := ribbon_test_frame(t, w, 1600)
		if !ok { return }
		defer dagda.frame_destroy(&frame)
		last := f32(-1)
		for tab in Ribbon_Tab {
			el, found := ribbon_test_find(frame, w.ribbon.tab_ids[tab])
			if !found { continue }
			testing.expectf(t, el.bounds.x > last, "%v is out of order", tab)
			last = el.bounds.x
			tabs += {tab}
		}
		return
	}
	FIXED :: bit_set[Ribbon_Tab]{.Home, .Insert, .Design, .Slide_Show, .View}

	select_frame(w, 0)
	testing.expect_value(t, shown(t, w), FIXED)

	// One shape: Shape Format appears, and Home stays chosen.
	select_frame(w, o.rect)
	testing.expect_value(t, shown(t, w), FIXED + {.Shape_Format})
	testing.expect_value(t, w.ribbon.tab, Ribbon_Tab.Home)
	testing.expect(t, window_action(w, w.ribbon.tab_ids[.View], .Activate))
	testing.expect(t, window_action(w, w.ribbon.tab_ids[.Shape_Format], .Activate))
	testing.expect_value(t, w.ribbon.tab, Ribbon_Tab.Shape_Format)

	// Two shapes and a text box still share Shape Format.
	toggle_object_selection(w, o.rect2)
	toggle_object_selection(w, o.box)
	testing.expect_value(t, shown(t, w), FIXED + {.Shape_Format})
	testing.expect_value(t, w.ribbon.tab, Ribbon_Tab.Shape_Format)

	// A picture makes the selection mixed: no contextual tab, and the
	// ribbon goes back to the fixed tab last chosen.
	toggle_object_selection(w, o.picture)
	testing.expect_value(t, shown(t, w), FIXED)
	testing.expect_value(t, w.ribbon.tab, Ribbon_Tab.View)
	testing.expect(t, !window_action(w, w.ribbon.tab_ids[.Shape_Format], .Activate) || w.ribbon.tab == .View)

	// Pictures alone get Picture Format.
	select_frame(w, o.picture)
	testing.expect_value(t, shown(t, w), FIXED + {.Picture_Format})

	// Editing a box's text adds Text; editing speaker notes does not.
	select_frame(w, o.box)
	w.format.selection = {active = true, id = o.box}
	testing.expect_value(t, shown(t, w), FIXED + {.Shape_Format, .Text})
	s := deck.slide_by_id(&f.doc, w.selected)
	select_frame(w, 0)
	w.notes_shown = true
	w.format.selection = {active = true, id = s.notes.info.id}
	testing.expect(t, .Text not_in ribbon_context(w))
	w.format.selection = {}

	// Deleting the shape takes its tab away; undo and redo follow it.
	select_frame(w, o.rect)
	testing.expect(t, window_action(w, w.ribbon.tab_ids[.Shape_Format], .Activate))
	testing.expect(t, command_run(w, .Shape_Delete, .Local))
	testing.expect_value(t, shown(t, w), FIXED)
	testing.expect_value(t, w.ribbon.tab, Ribbon_Tab.View)
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, .Shape_Format in shown(t, w), object_selected(w, o.rect))
	select_frame(w, o.rect)
	testing.expect_value(t, shown(t, w), FIXED + {.Shape_Format})
	testing.expect(t, redo_for_author(w, PERSON))
	testing.expect_value(t, shown(t, w), FIXED)
}

// A contextual tab's buttons run their menu commands on every selected object.
@(test)
test_contextual_commands_act_on_the_whole_selection :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.layout = .Ribbon
	o, ok := ribbon_test_objects(t, &f)
	if !ok { return }

	select_frame(w, o.rect)
	toggle_object_selection(w, o.rect2)
	window_canvas(w)
	testing.expect(t, window_action(w, w.ribbon.tab_ids[.Shape_Format], .Activate))
	frame, framed := ribbon_test_frame(t, w, 1600)
	if framed { dagda.frame_destroy(&frame) }
	testing.expect(t, window_action(w, w.ribbon_body.ids.buttons[.Align_Top], .Activate))
	_, a, _ := deck.find_shape(&f.doc, o.rect)
	_, b, _ := deck.find_shape(&f.doc, o.rect2)
	testing.expect_value(t, a.rect.y, b.rect.y)
	testing.expect(t, window_action(w, w.ribbon_body.ids.buttons[.Lock], .Activate))
	testing.expect(t, deck.object_locked(&f.doc, o.rect) && deck.object_locked(&f.doc, o.rect2))
	testing.expect_value(t, w.ribbon.tab, Ribbon_Tab.Shape_Format)

	// Fill Slide on Picture Format matches its menu item.
	select_frame(w, o.picture)
	window_canvas(w)
	testing.expect(t, window_action(w, w.ribbon.tab_ids[.Picture_Format], .Activate))
	frame, framed = ribbon_test_frame(t, w, 1600)
	if framed { dagda.frame_destroy(&frame) }
	testing.expect(t, command_available(w, .Fill_Slide))
	testing.expect(t, window_action(w, w.ribbon_body.ids.buttons[.Fill_Slide], .Activate))
	_, pic, _ := deck.find_shape(&f.doc, o.picture)
	vis := deck.visible_picture_rect(pic.rect)
	testing.expect_value(t, vis, deck.Box_Rect{0, 0, deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU})
}
