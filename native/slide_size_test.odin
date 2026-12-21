#+test
package main

import "core:math"
import "core:testing"
import "dagda:dagda"
import deck "../deck"

@(private = "file")
check_of :: proc(w: ^Window, command: Command) -> (checked: bool, found: bool) {
	id := command_id(w, command)^
	for chk in w.menus.checks {
		if chk.id == id {
			value, has := chk.checked.?
			return value, has
		}
	}
	return
}

@(private = "file")
ratio :: proc(r: dagda.Rect) -> f32 { return r.width / r.height }

// Design > Slide Size (#23): Widescreen and Standard are checked by the
// deck's size; choosing one is one undo step, and the editor stage, the
// rail's thumbnails, the sorter and Present all take the deck's shape.
@(test)
test_slide_size_menu_switches_the_deck_and_every_view :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)
	menus := COMMAND_MENU
	testing.expect_value(t, menus[.Slide_Size_Menu], Menu.Design)
	testing.expect_value(t, command_menu_text(w, .Slide_Size_Menu), "Slide Size")
	testing.expect(t, command_available(w, .Slide_Size_Standard))
	wide, has := check_of(w, .Slide_Size_Wide)
	testing.expect(t, has && wide)
	standard, _ := check_of(w, .Slide_Size_Standard)
	testing.expect(t, !standard)
	testing.expect(t, abs(ratio(editor_slide_bounds(w)) - 16.0 / 9.0) < 0.01)
	// Choosing the size the deck has changes nothing.
	testing.expect(t, !command_run(w, .Slide_Size_Wide, .Local))
	history := deck.history_len(w.doc)

	testing.expect(t, command_run(w, .Slide_Size_Standard, .Local))
	testing.expect_value(t, deck.slide_size_preset(w.doc), deck.Slide_Size_Preset.Standard)
	window_canvas(w)
	standard, _ = check_of(w, .Slide_Size_Standard)
	wide, _ = check_of(w, .Slide_Size_Wide)
	testing.expect(t, standard && !wide)
	testing.expect(t, abs(ratio(editor_slide_bounds(w)) - 4.0 / 3.0) < 0.01)
	order, count := deck.slide_order(w.doc)
	testing.expect(t, abs(ratio(thumbnail_bounds(w, 0, count, count)) - 4.0 / 3.0) < 0.05)
	size := present_canvas_size(w.doc)
	testing.expect(t, abs(size.width / size.height - 4.0 / 3.0) < 0.01)
	testing.expect_value(t, size.height, PRESENT_CANVAS_SIZE.height)
	// Points scale against the slide's 540 pt height, as on a 16:9 slide.
	sheet := editor_slide_bounds(w)
	testing.expect(t, abs(sheet_point_scale(w.doc, sheet) - sheet.height / 540) < 0.001)
	_ = order

	// One undo step back to 16:9.
	testing.expect(t, deck.history_len(w.doc) > history)
	testing.expect_value(t, deck.undo(w.doc, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.slide_size_preset(w.doc), deck.Slide_Size_Preset.Wide)
	window_canvas(w)
	testing.expect(t, abs(ratio(editor_slide_bounds(w)) - 16.0 / 9.0) < 0.01)
	testing.expect(t, math.abs(present_canvas_size(w.doc).width - PRESENT_CANVAS_SIZE.width) < 0.001)
}

@(private = "file")
dialog_roles :: proc(w: ^Window) -> map[string]dagda.Canvas_Element {
	window_canvas(w)
	els := make([]dagda.Canvas_Element, 64, context.temp_allocator)
	els = els[:slide_size_dialog_elements(w, els)]
	roles := make(map[string]dagda.Canvas_Element, context.temp_allocator)
	for el in els { roles[el.info.role] = el }
	return roles
}

@(private = "file")
type_size :: proc(w: ^Window, k: int, text: string) -> bool {
	window_canvas(w)
	accepted, handled := slide_size_dialog_commit(w, ssd_id(w, k == 0 ? SSD_ID_WIDTH : SSD_ID_HEIGHT), text)
	return accepted && handled
}

@(private = "file")
toggle_on :: proc(w: ^Window, role: string) -> bool {
	roles := dialog_roles(w)
	el, ok := roles[role]
	if !ok { return false }
	for tg in w.notes_toggle { if tg.id == el.info.id { return tg.state == .On } }
	return false
}

// Design > Slide Size > Custom Size…: the dialog opens on the deck's size,
// takes 16:10 in centimetres or inches, refuses a size the engine does
// not take, swaps orientation, and OK is one undo step.
@(test)
test_custom_slide_size_dialog :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	window_canvas(w)
	d := &w.slide_size_dialog
	testing.expect_value(t, command_menu_text(w, .Slide_Size_Custom), "Custom Size…")
	menus := COMMAND_MENU
	testing.expect_value(t, menus[.Slide_Size_Custom], Menu.Format)
	testing.expect(t, command_available(w, .Slide_Size_Custom))
	// It is on the Slide Size submenu, after the two presets.
	if objs := w.menus.objects; objs != nil {
		sub := objs.submenus[SLIDE_SIZE_SUBMENU_INDEX]
		testing.expect_value(t, len(sub.items), 3)
		if len(sub.items) == 3 { testing.expect_value(t, sub.items[2].info.id, command_id(w, .Slide_Size_Custom)^); testing.expect_value(t, sub.items[2].text, "Custom Size…") }
	}

	d.unit = .Centimetres
	testing.expect(t, command_run(w, .Slide_Size_Custom, .Local))
	testing.expect(t, d.open && dialog_open(w))
	testing.expect(t, !command_available(w, .Slide_Size_Custom))
	roles := dialog_roles(w)
	for role in ([?]string{ROLE_SSD_PANEL, ROLE_SSD_WIDTH, ROLE_SSD_HEIGHT, ROLE_SSD_INCHES, ROLE_SSD_CM, ROLE_SSD_LANDSCAPE, ROLE_SSD_PORTRAIT, ROLE_SSD_OK, ROLE_SSD_CANCEL, ROLE_SSD_NOTE,
		"slide_size.preset_16_9", "slide_size.preset_4_3", "slide_size.preset_16_10", "slide_size.preset_a4", "slide_size.preset_letter", "slide_size.preset_square"}) {
		testing.expectf(t, role in roles, "no %s in the dialog", role)
	}
	// The deck's size, in centimetres.
	testing.expect_value(t, roles[ROLE_SSD_WIDTH].text, "33.867")
	testing.expect_value(t, roles[ROLE_SSD_HEIGHT].text, "19.05")
	testing.expect_value(t, roles[ROLE_SSD_NOTE].text, "Current size: 33.867 × 19.05 cm (16:9)")
	testing.expect(t, toggle_on(w, "slide_size.preset_16_9"))
	testing.expect(t, toggle_on(w, ROLE_SSD_CM) && !toggle_on(w, ROLE_SSD_INCHES))
	testing.expect(t, toggle_on(w, ROLE_SSD_LANDSCAPE) && !toggle_on(w, ROLE_SSD_PORTRAIT))

	// Inches shows the same size in inches.
	changed, handled := slide_size_dialog_action(w, ssd_id(w, SSD_ID_INCHES))
	testing.expect(t, changed && handled)
	roles = dialog_roles(w)
	testing.expect_value(t, roles[ROLE_SSD_WIDTH].text, "13.333")
	testing.expect_value(t, roles[ROLE_SSD_HEIGHT].text, "7.5")
	slide_size_dialog_action(w, ssd_id(w, SSD_ID_CM))

	// Out of range and nonsense are refused with a message, changing nothing.
	history := deck.undo_steps(w.doc)
	testing.expect(t, type_size(w, 0, "200"))
	testing.expect(t, navigation_key(w, .Enter, {}, false, .Local))
	testing.expect(t, d.open)
	testing.expect_value(t, d.problem, Slide_Size_Problem.Out_Of_Range)
	testing.expect_value(t, dialog_roles(w)[ROLE_SSD_NOTE].text, "Width and height must each be between 2.54 and 142.24 cm.")
	testing.expect(t, type_size(w, 0, "2"))
	slide_size_dialog_action(w, ssd_id(w, SSD_ID_OK))
	testing.expect_value(t, d.problem, Slide_Size_Problem.Out_Of_Range)
	testing.expect(t, type_size(w, 0, "wide"))
	slide_size_dialog_action(w, ssd_id(w, SSD_ID_OK))
	testing.expect_value(t, d.problem, Slide_Size_Problem.Not_A_Number)
	testing.expect_value(t, deck.undo_steps(w.doc), history)
	testing.expect(t, deck.slide_size_preset(w.doc) == .Wide)

	// 16:10 typed in centimetres: 25.4 × 15.875.
	testing.expect(t, type_size(w, 0, "25.4"))
	testing.expect(t, type_size(w, 1, "15.875"))
	testing.expect_value(t, d.problem, Slide_Size_Problem.None)
	testing.expect(t, toggle_on(w, "slide_size.preset_16_10"))
	// Portrait swaps the two; Landscape swaps them back.
	slide_size_dialog_action(w, ssd_id(w, SSD_ID_PORTRAIT))
	roles = dialog_roles(w)
	testing.expect_value(t, roles[ROLE_SSD_WIDTH].text, "15.875")
	testing.expect_value(t, roles[ROLE_SSD_HEIGHT].text, "25.4")
	testing.expect(t, toggle_on(w, ROLE_SSD_PORTRAIT))
	slide_size_dialog_action(w, ssd_id(w, SSD_ID_LANDSCAPE))
	testing.expect(t, toggle_on(w, ROLE_SSD_LANDSCAPE))
	changed, handled = slide_size_dialog_action(w, ssd_id(w, SSD_ID_OK))
	testing.expect(t, changed && handled)
	testing.expect(t, !d.open && !dialog_open(w))
	sw, sh := deck.slide_dimensions(w.doc)
	testing.expect_value(t, sw, i32(9_144_000))
	testing.expect_value(t, sh, i32(5_715_000))
	testing.expect_value(t, deck.undo_steps(w.doc), history + 1)
	testing.expect_value(t, deck.slide_size_preset(w.doc), deck.Slide_Size_Preset.Custom)
	window_canvas(w)
	wide, _ := check_of(w, .Slide_Size_Wide)
	standard, _ := check_of(w, .Slide_Size_Standard)
	testing.expect(t, !wide && !standard)
	testing.expect(t, abs(ratio(editor_slide_bounds(w)) - 1.6) < 0.01)
	size := present_canvas_size(w.doc)
	testing.expect(t, abs(size.width / size.height - 1.6) < 0.01)

	// Reopened, it shows the deck's custom size; the unit stays.
	testing.expect(t, slide_size_dialog_open(w))
	roles = dialog_roles(w)
	testing.expect_value(t, roles[ROLE_SSD_WIDTH].text, "25.4")
	testing.expect_value(t, roles[ROLE_SSD_HEIGHT].text, "15.875")
	testing.expect_value(t, roles[ROLE_SSD_NOTE].text, "Current size: 25.4 × 15.875 cm")
	// A preset picked in the dialog is that preset exactly; Escape drops it.
	slide_size_dialog_action(w, ssd_id(w, SSD_ID_PRESETS + int(Slide_Size_Dialog_Preset.Letter)))
	testing.expect_value(t, dialog_roles(w)[ROLE_SSD_WIDTH].text, "27.94")
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect(t, !d.open)
	testing.expect_value(t, deck.undo_steps(w.doc), history + 1)

	// 16:10 in inches from Standard: one more step; Undo takes it back.
	testing.expect(t, command_run(w, .Slide_Size_Standard, .Local))
	testing.expect(t, slide_size_dialog_open(w))
	slide_size_dialog_action(w, ssd_id(w, SSD_ID_INCHES))
	testing.expect(t, type_size(w, 0, "10"))
	testing.expect(t, type_size(w, 1, "6.25 in"))
	testing.expect(t, navigation_key(w, .Enter, {}, false, .Local))
	sw, sh = deck.slide_dimensions(w.doc)
	testing.expect(t, sw == 9_144_000 && sh == 5_715_000)
	testing.expect_value(t, deck.undo(w.doc, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.slide_size_preset(w.doc), deck.Slide_Size_Preset.Standard)

	// OK on the deck's own size closes and changes nothing.
	history = deck.undo_steps(w.doc)
	testing.expect(t, slide_size_dialog_open(w))
	testing.expect(t, navigation_key(w, .Enter, {}, false, .Local))
	testing.expect(t, !d.open)
	testing.expect_value(t, deck.undo_steps(w.doc), history)
}

@(test)
test_slide_size_units :: proc(t: ^testing.T) {
	testing.expect_value(t, slide_size_unit_for_locale("en_US.UTF-8"), Slide_Size_Unit.Inches)
	testing.expect_value(t, slide_size_unit_for_locale("en_GB.UTF-8"), Slide_Size_Unit.Centimetres)
	testing.expect_value(t, slide_size_unit_for_locale("de_DE@euro"), Slide_Size_Unit.Centimetres)
	testing.expect_value(t, slide_size_unit_for_locale("C.UTF-8"), Slide_Size_Unit.Inches)
	testing.expect_value(t, slide_size_unit_for_locale("POSIX"), Slide_Size_Unit.Inches)
	v, ok := slide_size_parse("25.4", .Centimetres)
	testing.expect(t, ok && v == 9_144_000)
	v, ok = slide_size_parse("10", .Inches)
	testing.expect(t, ok && v == 9_144_000)
	v, ok = slide_size_parse("297mm", .Inches)
	testing.expect(t, ok && v == 10_692_000)
	_, ok = slide_size_parse("", .Inches)
	testing.expect(t, !ok)
	buf: [32]u8
	testing.expect_value(t, string(buf[:slide_size_format(buf[:], 7_560_000, .Centimetres)]), "21")
	testing.expect_value(t, string(buf[:slide_size_format(buf[:], 914_400 * 56, .Inches)]), "56")
}
