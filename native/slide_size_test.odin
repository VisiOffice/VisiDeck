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
