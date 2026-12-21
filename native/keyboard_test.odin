#+test
package main

import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

@(test)
test_command_palette_actions_and_go_to_slide :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	window_canvas(&f.window)

	app := window_app(&f.window)
	testing.expect(t, app.command_palette.enabled)
	testing.expect_value(t, len(app.command_palette.modes), 2)
	testing.expect_value(t, app.command_palette.modes[0].prefix, ":")
	testing.expect_value(t, app.command_palette.modes[0].action, "slide.go")
	testing.expect(t, app.command_palette.modes[1].commands)
	testing.expect(t, app.command_palette.rows != nil)

	// Every VisiDeck command is represented in App.actions with a name and label.
	for cmd in Command {
		name := action_name(cmd)
		found := false
		for a in app.actions {
			if a.name == name {
				found = true
				testing.expect(t, len(a.label) > 0)
				break
			}
		}
		testing.expect(t, found)
	}

	// Go to slide lists slides by number and title, marks current, and filters.
	all := app.command_palette.rows(&f.window, app.command_palette.modes[0], "")
	testing.expect_value(t, len(all), 2)
	testing.expect_value(t, all[0].label, "1  Quarterly results")
	testing.expect_value(t, all[0].arg, "1")
	testing.expect_value(t, all[0].detail, "current")
	testing.expect_value(t, all[1].label, "2  Next steps")
	testing.expect_value(t, all[1].arg, "2")
	testing.expect_value(t, all[1].detail, "")

	by_num := app.command_palette.rows(&f.window, app.command_palette.modes[0], "2")
	testing.expect_value(t, len(by_num), 1)
	testing.expect_value(t, by_num[0].arg, "2")

	by_title := app.command_palette.rows(&f.window, app.command_palette.modes[0], "STEPS")
	testing.expect_value(t, len(by_title), 1)
	testing.expect_value(t, by_title[0].arg, "2")

	// Empty titles and long UTF-8 titles remain valid UTF-8.
	added, err := deck.add_slide(&f.doc, "", PERSON)
	testing.expect_value(t, err, deck.Error.None)
	long_title := strings.repeat("é", 60)
	defer delete(long_title)
	_, err2 := deck.add_slide(&f.doc, long_title, PERSON)
	testing.expect_value(t, err2, deck.Error.None)
	window_canvas(&f.window)
	four := app.command_palette.rows(&f.window, app.command_palette.modes[0], "")
	testing.expect_value(t, len(four), 4)
	testing.expect_value(t, four[2].label, "3  (Untitled)")
	testing.expect(t, utf8.valid_string(four[3].label))

	// Running slide.go selects the requested slide and refuses out-of-range args.
	testing.expect(t, keyboard_action(&f.window, {name = "slide.go", arg = "3", source = .Palette, origin = .Local}))
	testing.expect_value(t, f.window.selected, added.slide)
	testing.expect(t, !keyboard_action(&f.window, {name = "slide.go", arg = "0", source = .Palette, origin = .Local}))
	testing.expect(t, !keyboard_action(&f.window, {name = "slide.go", arg = "99", source = .Palette, origin = .Local}))
	testing.expect_value(t, f.window.selected, added.slide)
}

@(test)
test_menu_mnemonics_unique_and_disjoint_from_keytips :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	window_canvas(&f.window)

	app := window_app(&f.window)
	testing.expect(t, len(app.menu_access_keys) == MENU_ACCESS_KEY_COUNT)
	testing.expect(t, len(app.key_tips) == KEY_TIP_COUNT)

	lower :: proc(r: rune) -> u8 {
		return (r >= 'A' && r <= 'Z') ? u8(r + 32) : u8(r)
	}
	has_char :: proc(s: string, k: u8) -> bool {
		for i in 0 ..< len(s) {
			c := (s[i] >= 'A' && s[i] <= 'Z') ? s[i] + 32 : s[i]
			if c == k { return true }
		}
		return false
	}

	// Top-level menus: unique letters matching expected conventions.
	top_seen: [256]bool
	for menu, mi in app.menus {
		key: rune
		for entry in app.menu_access_keys {
			if entry.target == .Menu && entry.menu_index == mi {
				key = entry.key
				break
			}
		}
		testing.expect(t, key != 0)
		k := lower(key)
		testing.expect(t, !top_seen[k])
		top_seen[k] = true
		testing.expect(t, has_char(menu.text, k))
	}
	testing.expect_value(t, MENU_ACCESS_KEYS[.File], 'f')
	testing.expect_value(t, MENU_ACCESS_KEYS[.Edit], 'e')
	testing.expect_value(t, MENU_ACCESS_KEYS[.View], 'v')
	testing.expect_value(t, MENU_ACCESS_KEYS[.Insert], 'i')
	testing.expect_value(t, MENU_ACCESS_KEYS[.Format], 'o')
	testing.expect_value(t, MENU_ACCESS_KEYS[.Help], 'h')

	// Every menu item has a unique mnemonic within its menu, present in its label.
	for menu in app.menus {
		seen: [256]bool
		for item in menu.items {
			if item.info.role == ROLE_FILE_RECENT { continue }
			key: rune
			for entry in app.menu_access_keys {
				if entry.target == .Item && entry.item_id == item.info.id {
					key = entry.key
					break
				}
			}
			testing.expect(t, key != 0)
			k := lower(key)
			testing.expect(t, !seen[k])
			seen[k] = true
			testing.expect(t, has_char(item.text, k))
		}
	}

	// Layout submenu items also have unique mnemonics present in their labels.
	for sub in app.submenus {
		if sub.item_id != f.window.slide_layout.open_id { continue }
		seen: [256]bool
		for item in sub.items {
			key: rune
			for entry in app.menu_access_keys {
				if entry.target == .Item && entry.item_id == item.info.id {
					key = entry.key
					break
				}
			}
			testing.expect(t, key != 0)
			k := lower(key)
			testing.expect(t, !seen[k])
			seen[k] = true
			testing.expect(t, has_char(item.text, k))
		}
	}

	// Toolbar KeyTips are unique and never collide with top-level menu letters.
	for kt, i in app.key_tips {
		testing.expect(t, kt.id != 0)
		testing.expect(t, len(kt.keys) > 0)
		first := lower(rune(kt.keys[0]))
		testing.expect(t, !top_seen[first])
		for kt2, j in app.key_tips {
			if i != j {
				testing.expect(t, kt.keys != kt2.keys)
			}
		}
	}
}

@(test)
test_scoped_tab_cycling_and_ctrl_enter_text_fields :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	window_canvas(&f.window)

	// Fresh startup: canvas Tab cycling is inactive so Tab traverses focus.
	testing.expect(t, !canvas_tab_active(&f.window))
	has_action :: proc(w: ^Window, name: string) -> bool {
		for a in w.keyboard.actions {
			if a.name == name { return true }
		}
		return false
	}
	testing.expect(t, !has_action(&f.window, "object.next"))
	testing.expect(t, !has_action(&f.window, "object.previous"))
	testing.expect(t, has_action(&f.window, "slide.next_placeholder"))

	// Add a shape and an independent text box so layer order has 4 objects.
	s := deck.slide_by_id(&f.doc, f.window.selected)
	rect_id, rerr := deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
	testing.expect_value(t, rerr, deck.Error.None)
	box_id, berr := deck.insert_text_box(&f.doc, s.id, {4_000_000, 1_000_000, 2_000_000, 1_000_000}, PERSON)
	testing.expect_value(t, berr, deck.Error.None)

	// Clicking the slide canvas activates Tab object cycling.
	testing.expect(t, box_pointer(&f.window, {phase = .Press, target_id = f.window.slide_id, has_target = true, point = {300, 300}}))
	testing.expect(t, box_pointer(&f.window, {phase = .Release, target_id = f.window.slide_id, has_target = true, point = {300, 300}}))
	window_canvas(&f.window)
	testing.expect(t, canvas_tab_active(&f.window))
	testing.expect(t, has_action(&f.window, "object.next"))
	testing.expect(t, has_action(&f.window, "object.previous"))

	// Tab cycles forward through every layer in layer order, Shift+Tab goes back.
	s = deck.slide_by_id(&f.doc, f.window.selected)
	count := deck.layer_count(s)
	testing.expect_value(t, count, 4)
	for i in 0 ..< count {
		testing.expect(t, keyboard_action(&f.window, {name = "object.next", source = .Key, origin = .Local}))
		testing.expect_value(t, f.window.box.selected, deck.layer_id(s, i))
	}
	// Wraps back to index 0, then Shift+Tab goes to count - 1.
	testing.expect(t, keyboard_action(&f.window, {name = "object.next", source = .Key, origin = .Local}))
	testing.expect_value(t, f.window.box.selected, deck.layer_id(s, 0))
	testing.expect(t, keyboard_action(&f.window, {name = "object.previous", source = .Key, origin = .Local}))
	testing.expect_value(t, f.window.box.selected, deck.layer_id(s, count - 1))

	// Focusing text deactivates canvas Tab cycling so multiline body Tab indents bullets.
	headline := headline_id(&f.window, deck.title_field(s).info.id)
	f.window.format.selection = {active = true, id = deck.body_field(s).info.id}
	window_canvas(&f.window)
	testing.expect(t, !canvas_tab_active(&f.window))
	testing.expect(t, !has_action(&f.window, "object.next"))

	// Ctrl+Enter moves from title -> body -> text box -> title without setting ending_edit.
	f.window.format.selection = {active = true, id = headline}
	f.window.box.selected = 0
	testing.expect(t, keyboard_action(&f.window, {name = "slide.next_placeholder", source = .Key, origin = .Local}))
	testing.expect_value(t, f.window.box.selected, deck.body_field(s).info.id)
	testing.expect_value(t, f.window.box.ending_edit, dagda.Object_Id(0))

	f.window.format.selection = {active = true, id = deck.body_field(s).info.id}
	testing.expect(t, keyboard_action(&f.window, {name = "slide.next_placeholder", source = .Key, origin = .Local}))
	testing.expect_value(t, f.window.box.selected, box_id)
	testing.expect_value(t, f.window.box.ending_edit, dagda.Object_Id(0))

	f.window.format.selection = {active = true, id = box_id}
	testing.expect(t, keyboard_action(&f.window, {name = "slide.next_placeholder", source = .Key, origin = .Local}))
	testing.expect_value(t, f.window.box.selected, deck.title_field(s).info.id)
	testing.expect_value(t, f.window.box.ending_edit, dagda.Object_Id(0))

	// From a selected shape (no text field focused), Ctrl+Enter starts at title.
	f.window.format.selection = {}
	select_frame(&f.window, rect_id)
	testing.expect(t, keyboard_action(&f.window, {name = "slide.next_placeholder", source = .Key, origin = .Local}))
	testing.expect_value(t, f.window.box.selected, deck.title_field(s).info.id)
}

@(test)
test_toolbar_focus_releases_canvas_tab_even_with_selected_object :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)

	has_action :: proc(w: ^Window, name: string) -> bool {
		for a in w.keyboard.actions {
			if a.name == name { return true }
		}
		return false
	}

	s := deck.slide_by_id(&f.doc, w.selected)
	rect_id, err := deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
	testing.expect_value(t, err, deck.Error.None)
	select_frame(w, rect_id)
	window_canvas(w)
	testing.expect(t, canvas_tab_active(w))
	testing.expect(t, has_action(w, "object.next"))
	testing.expect(t, has_action(w, "object.previous"))

	// Focusing a toolbar button while the shape stays selected must release
	// Tab and Shift+Tab for normal focus traversal, even across rebuilds where
	// current_focus_path() has no live frame.
	testing.expect(t, window_focus_change(w, {id = w.toolbar_ids[TOOLBAR_PRESENT], entered = true}))
	window_canvas(w)
	testing.expect_value(t, w.box.selected, rect_id)
	testing.expect(t, !canvas_tab_active(w))
	testing.expect(t, !has_action(w, "object.next"))
	testing.expect(t, !has_action(w, "object.previous"))

	// Clicking back on the canvas re-enters object-selection mode; clicking a
	// toolbar button directly releases it again even without a focus_change.
	select_frame(w, rect_id)
	window_canvas(w)
	testing.expect(t, has_action(w, "object.previous"))
	back_btn: dagda.Object_Id
	for cmd, i in TOOLBAR_COMMANDS {
		if cmd == .Back { back_btn = w.toolbar_ids[i]; break }
	}
	testing.expect(t, back_btn != 0)
	testing.expect(t, keyboard_action(w, {name = action_name(.Back), source = .Control, control = back_btn, origin = .Local}))
	window_canvas(w)
	testing.expect_value(t, w.box.selected, rect_id)
	testing.expect(t, !canvas_tab_active(w))
	testing.expect(t, !has_action(w, "object.next"))
	testing.expect(t, !has_action(w, "object.previous"))

	// After Ctrl+Enter focuses a field and focus leaves the field, w.box.selected
	// is still set, but canvas_active is false so Shift+Tab traverses focus.
	select_frame(w, rect_id)
	testing.expect(t, keyboard_action(w, {name = "slide.next_placeholder", source = .Key, origin = .Local}))
	w.format.selection = {}
	window_canvas(w)
	testing.expect(t, w.box.selected != 0)
	testing.expect(t, !canvas_tab_active(w))
	testing.expect(t, !has_action(w, "object.previous"))
}

@(test)
test_context_menu_shortcut_mapping_and_row_target :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	window_canvas(&f.window)

	// Slide 1 is selected; slide 2's row context menu Duplicate Slide maps to
	// deck.duplicate_slide with empty arg (so Dagda displays Ctrl+D), yet
	// activating it still duplicates slide 2 rather than slide 1.
	row2_dup := f.window.menus.rows[1].items[int(Slide_Command.Duplicate)].info.id
	mapped := false
	for c in f.window.keyboard.controls[:f.window.keyboard.used] {
		if c.id == row2_dup {
			testing.expect_value(t, c.action, "deck.duplicate_slide")
			testing.expect_value(t, c.arg, "")
			mapped = true
			break
		}
	}
	testing.expect(t, mapped)

	order_before, _ := deck.slide_order(&f.doc)
	slide2 := order_before[1]
	testing.expect_value(t, f.window.selected, order_before[0])
	testing.expect(t, keyboard_action(&f.window, {name = "deck.duplicate_slide", source = .Control, control = row2_dup, origin = .Local}))
	testing.expect_value(t, deck.slide_count(&f.doc), 3)
	order_after, _ := deck.slide_order(&f.doc)
	// The copy was inserted right after slide 2 (at index 2), with slide 2's title.
	testing.expect_value(t, order_after[1], slide2)
	copied := deck.slide_by_id(&f.doc, order_after[2])
	testing.expect(t, copied != nil)
	testing.expect_value(t, string(deck.title_field(copied).text), "Next steps")
}

@(test)
test_default_keymap_parses_cleanly_without_v011_clashes :: proc(t: ^testing.T) {
	km: dagda.Keymap
	defer dagda.keymap_destroy(&km)
	err, ok := dagda.keymap_parse(&km, DEFAULT_KEYMAP, .App)
	testing.expect(t, ok)
	testing.expect_value(t, err.message, "")

	found_paste_plain := false
	found_copy_format := false
	found_paste_format := false
	found_text_escape := false
	found_find := false
	found_replace := false
	found_find_next := false
	found_find_prev := false
	for b in km.bindings {
		if b.action == "navigate.cancel" && b.key_context == "text" {
			found_text_escape = true
			testing.expect_value(t, b.keys.count, 1)
			testing.expect_value(t, b.keys.strokes[0].key, "escape")
			testing.expect(t, b.keys.strokes[0].mods == {})
		}
		if b.action == "edit.paste_plain" {
			found_paste_plain = true
			testing.expect_value(t, b.keys.count, 1)
			testing.expect_value(t, b.keys.strokes[0].key, "v")
			testing.expect(t, .Shift in b.keys.strokes[0].mods)
		}
		if b.action == "edit.copy_format" {
			found_copy_format = true
			testing.expect_value(t, b.keys.count, 1)
			testing.expect_value(t, b.keys.strokes[0].key, "c")
			testing.expect(t, .Alt in b.keys.strokes[0].mods)
			testing.expect(t, .Ctrl in b.keys.strokes[0].mods || .Cmd in b.keys.strokes[0].mods)
		}
		if b.action == "edit.paste_format" {
			found_paste_format = true
			testing.expect_value(t, b.keys.count, 1)
			testing.expect_value(t, b.keys.strokes[0].key, "v")
			testing.expect(t, .Alt in b.keys.strokes[0].mods)
			testing.expect(t, .Ctrl in b.keys.strokes[0].mods || .Cmd in b.keys.strokes[0].mods)
		}
		if b.action == "edit.find" {
			found_find = true
			testing.expect_value(t, b.keys.count, 1)
			testing.expect_value(t, b.keys.strokes[0].key, "f")
			testing.expect(t, .Ctrl in b.keys.strokes[0].mods || .Cmd in b.keys.strokes[0].mods)
		}
		if b.action == "edit.replace" {
			found_replace = true
			testing.expect_value(t, b.keys.count, 1)
			testing.expect_value(t, b.keys.strokes[0].key, "h")
			testing.expect(t, .Ctrl in b.keys.strokes[0].mods || .Cmd in b.keys.strokes[0].mods)
		}
		if b.action == "edit.find_next" && b.key_context == "" {
			found_find_next = true
			testing.expect_value(t, b.keys.count, 1)
			testing.expect_value(t, b.keys.strokes[0].key, "f3")
			testing.expect(t, .Shift not_in b.keys.strokes[0].mods)
		}
		if b.action == "edit.find_previous" && b.key_context == "" {
			found_find_prev = true
			testing.expect_value(t, b.keys.count, 1)
			testing.expect_value(t, b.keys.strokes[0].key, "f3")
			testing.expect(t, .Shift in b.keys.strokes[0].mods)
		}
		// Must not clash with Dagda defaults: Primary+Shift+P, Primary+/,
		// Alt+<letter> mnemonics, or Ctrl+(Shift+)Up/Down paragraph navigation.
		// Alt+Up/Down is free: a focused text field keeps its arrow keys.
		if b.keys.count == 1 {
			ks := b.keys.strokes[0]
			is_palette := ks.key == "p" && .Shift in ks.mods && (.Ctrl in ks.mods || .Cmd in ks.mods)
			is_sheet := ks.key == "slash" && (.Ctrl in ks.mods || .Cmd in ks.mods) && .Shift not_in ks.mods
			is_alt_mnemonic := .Alt in ks.mods && .Ctrl not_in ks.mods && .Cmd not_in ks.mods && len(ks.key) == 1 && ks.key[0] >= 'a' && ks.key[0] <= 'z'
			is_para_nav := (ks.key == "up" || ks.key == "down") && .Ctrl in ks.mods
			testing.expect(t, !is_palette)
			testing.expect(t, !is_sheet)
			testing.expect(t, !is_alt_mnemonic)
			testing.expect(t, !is_para_nav)
		}
	}
	testing.expect(t, found_paste_plain)
	testing.expect(t, found_copy_format)
	testing.expect(t, found_paste_format)
	testing.expect(t, found_text_escape)
	testing.expect(t, found_find)
	testing.expect(t, found_replace)
	testing.expect(t, found_find_next)
	testing.expect(t, found_find_prev)
}
