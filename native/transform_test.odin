#+test
package main

import "core:image"
import "core:image/png"
import "core:testing"
import deck "../deck"
import exporter "../export"
import "dagda:dagda"

@(private = "file")
turn_of :: proc(w: ^Window, id: dagda.Object_Id) -> f32 {
	for r in w.shape_paths.rotations[:w.shape_paths.rotations_used] {
		if r.id == id { return r.angle_degrees }
	}
	return 0
}

@(test)
test_arrange_rotate_and_flip_commands :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	s := deck.slide_by_id(&f.doc, w.selected)
	rect_id, rerr := deck.insert_shape(&f.doc, s.id, default_shape(.Rectangle), PERSON)
	testing.expect_value(t, rerr, deck.Error.None)
	box_id, berr := deck.insert_text_box(&f.doc, s.id, {1_000_000, 1_000_000, 3_000_000, 1_000_000}, PERSON)
	testing.expect_value(t, berr, deck.Error.None)
	window_canvas(w)

	// Nothing selected: nothing to turn.
	select_frame(w, 0)
	window_canvas(w)
	for c in ([?]Command{.Rotate_Right, .Rotate_Left, .Flip_Horizontal, .Flip_Vertical}) {
		testing.expect(t, !command_available(w, c))
	}

	// Each command on a shape is one undo step, and the editor draws it turned.
	select_frame(w, rect_id)
	window_canvas(w)
	testing.expect_value(t, command_label(w, .Rotate_Right), "Rotate Right 90°")
	testing.expect_value(t, command_label(w, .Flip_Vertical), "Flip Vertically")
	before := deck.history_len(&f.doc)
	testing.expect(t, command_run(w, .Rotate_Right, .Local))
	testing.expect_value(t, deck.history_len(&f.doc), before + 1)
	_, sh, _ := deck.find_shape(&f.doc, rect_id)
	testing.expect_value(t, sh.transform, deck.Object_Transform{rotation = deck.QUARTER_TURN})
	window_canvas(w)
	testing.expect_value(t, turn_of(w, rect_id), 90)
	testing.expect(t, command_run(w, .Flip_Horizontal, .Local))
	_, sh, _ = deck.find_shape(&f.doc, rect_id)
	testing.expect_value(t, sh.transform, deck.Object_Transform{rotation = 3 * deck.QUARTER_TURN, flip_h = true})
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect(t, undo_for_author(w, PERSON))
	_, sh, _ = deck.find_shape(&f.doc, rect_id)
	testing.expect_value(t, sh.transform, deck.Object_Transform{})
	window_canvas(w)
	testing.expect_value(t, turn_of(w, rect_id), 0)

	// The keyboard's Alt+Left runs Rotate Left.
	testing.expect(t, keyboard_action(w, {name = "arrange.rotate_left", source = .Key, origin = .Local}))
	_, sh, _ = deck.find_shape(&f.doc, rect_id)
	testing.expect_value(t, sh.transform.rotation, 3 * deck.QUARTER_TURN)

	// A text box turns, and its text turns with it; a vertical flip turns
	// the text upside down rather than mirroring it.
	select_frame(w, box_id)
	window_canvas(w)
	testing.expect(t, command_run(w, .Flip_Vertical, .Local))
	testing.expect_value(t, deck.text_box(s, box_id).transform, deck.Object_Transform{flip_v = true})
	window_canvas(w)
	testing.expect_value(t, turn_of(w, box_id), 180)

	// Both selected: one step for the two.
	select_frame(w, box_id)
	toggle_object_selection(w, rect_id)
	window_canvas(w)
	before = deck.history_len(&f.doc)
	testing.expect(t, command_run(w, .Rotate_Right, .Local))
	testing.expect_value(t, deck.history_len(&f.doc), before + 1)
	_, sh, _ = deck.find_shape(&f.doc, rect_id)
	testing.expect_value(t, sh.transform.rotation, i32(0))
	testing.expect_value(t, deck.text_box(s, box_id).transform, deck.Object_Transform{rotation = deck.QUARTER_TURN, flip_v = true})

	// A locked object is not turned.
	select_frame(w, rect_id)
	window_canvas(w)
	testing.expect(t, command_run(w, .Lock, .Local))
	window_canvas(w)
	testing.expect(t, !command_available(w, .Rotate_Right))
	testing.expect(t, !command_run(w, .Rotate_Right, .Local))
}

@(test)
test_png_draws_rotated_and_flipped_shapes :: proc(t: ^testing.T) {
	doc: deck.Deck
	if !testing.expect_value(t, deck.init(&doc, {"", ""}), deck.Error.None) { return }
	defer deck.destroy(&doc)
	order, _ := deck.slide_order(&doc)
	slide := order[0]
	fill := dagda.Color{210, 48, 60, 255}
	// A bar 320 by 48 pixels at 1280 by 720, centred on (480, 360), turned
	// upright.
	bar := deck.Shape{kind = .Rectangle, rect = {3_048_000, 3_200_400, 3_048_000, 457_200}, fill = deck.color_from_rgba(fill), outline = deck.color_transparent(), transform = {rotation = deck.QUARTER_TURN}}
	_, err := deck.insert_shape(&doc, slide, bar, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	// A triangle 210 pixels square at (840, 105), flipped upside down.
	tri := default_shape(.Rectangle, geometry = .Triangle)
	tri.rect, tri.fill, tri.outline, tri.transform = {8_001_000, 1_000_000, 2_000_000, 2_000_000}, deck.color_from_rgba(fill), deck.color_transparent(), {flip_v = true}
	_, err = deck.insert_shape(&doc, slide, tri, PERSON)
	testing.expect_value(t, err, deck.Error.None)

	data, perr := export_slide_png_bytes(&doc, slide, {1280, 720})
	if !testing.expect_value(t, perr, exporter.Error.None) { return }
	defer delete(data)
	img, derr := png.load_from_bytes(data, {.alpha_add_if_missing})
	if !testing.expect(t, derr == nil && img != nil) { return }
	defer png.destroy(img)
	at :: proc(img: ^image.Image, x, y: int) -> bool {
		p := img.pixels[(y * img.width + x) * 4:]
		return abs(int(p[0]) - 210) <= 6 && abs(int(p[1]) - 48) <= 6 && abs(int(p[2]) - 60) <= 6
	}
	// The bar stands: filled above its centre, empty beside it.
	testing.expect(t, at(img, 480, 360))
	testing.expect(t, at(img, 480, 230))
	testing.expect(t, at(img, 480, 490))
	testing.expect(t, !at(img, 360, 360))
	testing.expect(t, !at(img, 600, 360))
	// The triangle's point is at the bottom: its top corners are filled,
	// its bottom corners are not.
	testing.expect(t, at(img, 860, 120))
	testing.expect(t, at(img, 1030, 120))
	testing.expect(t, !at(img, 860, 300))
	testing.expect(t, !at(img, 1030, 300))
	testing.expect(t, at(img, 945, 250))
}

@(test)
test_flipped_picture_is_sampled_mirrored :: proc(t: ^testing.T) {
	// Red on the left, blue on the right; 2 by 1 pixels.
	img := image.Image{width = 2, height = 1, channels = 4, depth = 8}
	append(&img.pixels, 255, 0, 0, 255, 0, 0, 255, 255)
	defer delete(img.pixels)
	full := deck.Box_Rect{0, 0, 2000, 1000}
	plain := sample_picture(&img, full, full, 2, 1)
	defer delete(plain.bytes)
	across := sample_picture(&img, full, full, 2, 1, 1)
	defer delete(across.bytes)
	testing.expect_value(t, plain.bytes[0], u8(255))
	testing.expect_value(t, across.bytes[0], u8(0))
	testing.expect_value(t, across.bytes[2], u8(255))
	testing.expect_value(t, across.bytes[4], u8(255))
	testing.expect(t, plain.id != across.id)
}
