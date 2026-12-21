#+test
package main

import "core:image"
import "core:image/png"
import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"
import exporter "../export"

@(private = "file")
drop_picture :: proc(t: ^testing.T, w: ^Window) -> (id: dagda.Object_Id, ok: bool) {
	window_canvas(w)
	sheet := editor_slide_bounds(w)
	paths := [1]string{"tests/fixtures/shape-tile.png"}
	at := dagda.Point{sheet.x + sheet.width * 0.5, sheet.y + sheet.height * 0.5}
	if !testing.expect(t, window_file_drop(w, {paths = paths[:], point = at, in_canvas = true})) { return }
	s := deck.slide_by_id(w.doc, w.selected)
	id = s.shapes[len(s.shapes) - 1].id
	select_frame(w, id)
	window_canvas(w)
	return id, true
}

@(private = "file")
count_role :: proc(w: ^Window, role: string) -> (n: int) {
	for el in window_canvas(w).elements { if el.info.role == role { n += 1 } }
	return
}

// Crop shows the whole picture with handles on its frame; dragging a
// handle crops, Enter keeps the crop as one undo step, Escape drops it,
// and the original picture is kept to reset to.
@(test)
test_crop_mode_crops_and_resets_a_picture :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	id, ok := drop_picture(t, w)
	if !ok { return }
	_, sh, _ := deck.find_shape(w.doc, id)
	original := sh.rect
	testing.expect(t, command_available(w, .Crop))
	testing.expect(t, command_available(w, .Crop_Menu))
	testing.expect(t, !command_available(w, .Reset_Picture)) // nothing to reset yet
	history := deck.history_len(w.doc)

	testing.expect(t, command_run(w, .Crop, .Local))
	testing.expect(t, w.crop.active)
	testing.expect_value(t, count_role(w, ROLE_CROP_HANDLE), 8)
	testing.expect_value(t, count_role(w, ROLE_CROP_SHADE), 0) // nothing cropped yet
	testing.expect_value(t, count_role(w, ROLE_CROP_FRAME), 1)

	// Drag the right edge a quarter of the way in.
	sheet := editor_slide_bounds(w)
	fb := deck.slide_bounds(original, sheet, {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU})
	east := dagda.Point{fb.x + fb.width, fb.y + fb.height * 0.5}
	testing.expect_value(t, crop_hit(w, east), sdlhost.Edge_Region.E)
	window_pointer(w, {phase = .Press, point = east})
	window_pointer(w, {phase = .Move, point = {east.x - fb.width * 0.25, east.y}})
	window_pointer(w, {phase = .Release, point = {east.x - fb.width * 0.25, east.y}})
	testing.expect(t, w.crop.active)
	testing.expect_value(t, deck.history_len(w.doc), history) // nothing kept yet
	testing.expect(t, w.crop.frame.width < original.width)
	testing.expect_value(t, w.crop.image, original)
	testing.expect_value(t, count_role(w, ROLE_CROP_SHADE), 1) // the part cut off

	testing.expect(t, navigation_key(w, .Enter, {}, false, .Local))
	testing.expect(t, !w.crop.active)
	testing.expect_value(t, deck.history_len(w.doc), history + 1)
	_, sh, _ = deck.find_shape(w.doc, id)
	testing.expect(t, sh.crop.right > 20_000 && sh.crop.right < 30_000)
	testing.expect_value(t, sh.crop.left, i32(0))
	testing.expect_value(t, sh.rect.x, original.x)
	testing.expect(t, sh.rect.width < original.width)
	image, _ := deck.picture_image_rect(sh.rect, sh.crop)
	testing.expect(t, abs(image.width - original.width) <= 2)

	// Escape leaves crop mode keeping nothing.
	testing.expect(t, command_run(w, .Crop, .Local))
	fb = deck.slide_bounds(sh.rect, sheet, {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU})
	west := dagda.Point{fb.x, fb.y + fb.height * 0.5}
	window_pointer(w, {phase = .Press, point = west})
	window_pointer(w, {phase = .Release, point = {west.x + fb.width * 0.2, west.y}})
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect(t, !w.crop.active)
	testing.expect_value(t, deck.history_len(w.doc), history + 1)

	// Crop to a square, then Reset Picture brings back the whole image.
	testing.expect(t, command_run(w, .Aspect_1_1, .Local))
	_, sh, _ = deck.find_shape(w.doc, id)
	testing.expect(t, abs(sh.rect.width - sh.rect.height) <= 2)
	testing.expect_value(t, deck.history_len(w.doc), history + 2)
	testing.expect(t, command_available(w, .Reset_Picture))
	testing.expect(t, command_run(w, .Reset_Picture, .Local))
	_, sh, _ = deck.find_shape(w.doc, id)
	testing.expect_value(t, sh.crop, deck.Picture_Crop{})
	testing.expect_value(t, deck.history_len(w.doc), history + 3)

	// Undo steps back one crop at a time.
	testing.expect(t, command_run(w, .Undo, .Local))
	_, sh, _ = deck.find_shape(w.doc, id)
	testing.expect(t, sh.crop != {})
}

// Size and Position… sets an exact size; with the aspect ratio locked,
// typing the width shows the height, and Apply is one undo step.
@(test)
test_size_dialog_sets_exact_size :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	id, ok := drop_picture(t, w)
	if !ok { return }
	_, sh, _ := deck.find_shape(w.doc, id)
	original := sh.rect
	history := deck.history_len(w.doc)

	testing.expect(t, command_available(w, .Size_Position))
	testing.expect(t, command_run(w, .Size_Position, .Local))
	d := &w.size_dialog
	testing.expect(t, d.open && dialog_open(w))
	testing.expect(t, d.lock_aspect) // a picture keeps its proportions
	window_canvas(w)
	els := make([]dagda.Canvas_Element, 64, context.temp_allocator)
	els = els[:size_dialog_elements(w, els)]
	roles: [dynamic]string
	roles.allocator = context.temp_allocator
	for el in els { append(&roles, el.info.role) }
	for role in ([?]string{ROLE_SIZE_PANEL, ROLE_SIZE_LOCK, ROLE_SIZE_APPLY, ROLE_SIZE_CANCEL, "size.width", "size.height", "size.x", "size.y"}) {
		found := false
		for r in roles { if r == role { found = true } }
		testing.expectf(t, found, "no %s in the Size dialog", role)
	}

	accepted, handled := window_commit_size(w, 0, "5in")
	testing.expect(t, accepted && handled)
	height, _ := size_parse(string(d.bufs[1][:d.lens[1]]))
	want := i64(original.height) * 5 * 914_400 / i64(original.width)
	testing.expect(t, abs(height - want) < 914_400 / 100 + 1)
	window_commit_size(w, 2, "1 in")

	changed, taken := size_dialog_action(w, size_id(w, SIZE_ID_APPLY))
	testing.expect(t, changed && taken)
	testing.expect(t, !d.open)
	testing.expect_value(t, deck.history_len(w.doc), history + 1)
	_, sh, _ = deck.find_shape(w.doc, id)
	testing.expect_value(t, sh.rect.width, i32(5 * 914_400))
	testing.expect_value(t, sh.rect.x, i32(914_400))
	testing.expect(t, abs(i64(sh.rect.height) - want) <= 1)

	// A rectangle, unlocked: width alone changes; nonsense is refused.
	s := deck.slide_by_id(w.doc, w.selected)
	rect, err := deck.insert_shape(w.doc, s.id, {
		kind = .Rectangle, rect = {1_000_000, 1_000_000, 2_000_000, 1_000_000},
		fill = deck.color_from_rgba({80, 90, 200, 255}),
	}, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	select_frame(w, rect)
	window_canvas(w)
	history = deck.history_len(w.doc)
	testing.expect(t, size_dialog_open(w))
	testing.expect(t, !d.lock_aspect)
	window_commit_size(w, 0, "nonsense")
	size_dialog_action(w, size_id(w, SIZE_ID_APPLY))
	testing.expect(t, d.open && d.invalid)
	testing.expect_value(t, deck.history_len(w.doc), history)
	window_commit_size(w, 0, "4 cm")
	testing.expect(t, navigation_key(w, .Enter, {}, false, .Local))
	testing.expect(t, !d.open)
	_, sh, _ = deck.find_shape(w.doc, rect)
	testing.expect_value(t, sh.rect.width, i32(1_440_000))
	testing.expect_value(t, sh.rect.height, i32(1_000_000))
	testing.expect_value(t, deck.history_len(w.doc), history + 1)

	// Escape closes it changing nothing.
	testing.expect(t, size_dialog_open(w))
	window_commit_size(w, 1, "3in")
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect(t, !d.open)
	testing.expect_value(t, deck.history_len(w.doc), history + 1)
}

@(private = "file")
window_commit_size :: proc(w: ^Window, k: int, text: string) -> (accepted, handled: bool) {
	window_canvas(w)
	return size_dialog_commit(w, size_id(w, SIZE_ID_FIELDS + k), text)
}

// PNG export (and Present, which it shares) draws only the cropped part:
// the half of the image cut off on the left is not drawn beside the frame.
// shape-tile.png is 8 by 4 and pink throughout.
@(test)
test_png_export_draws_a_picture_crop :: proc(t: ^testing.T) {
	doc: deck.Deck
	testing.expect_value(t, deck.init(&doc, {"Cropped", "Other"}), deck.Error.None)
	defer deck.destroy(&doc)
	slide := doc.order[0]
	frame := deck.Box_Rect{6_000_000, 2_000_000, 2_000_000, 2_000_000}
	id, err := deck.insert_shape(&doc, slide, {kind = .Picture, rect = frame}, PERSON, #load("../tests/fixtures/shape-tile.png", []u8))
	testing.expect_value(t, err, deck.Error.None)
	_, sh, _ := deck.find_shape(&doc, id)
	// Show the right half of the image only.
	testing.expect(t, deck.set_picture_crop(&doc, {id, sh.revision}, frame, {50_000, 0, 0, 0}, PERSON).changed)
	data, perr := export_slide_png_bytes(&doc, slide, {1280, 720})
	if !testing.expect_value(t, perr, exporter.Error.None) { return }
	defer delete(data)
	img, derr := png.load_from_bytes(data, {.alpha_add_if_missing})
	if !testing.expect(t, derr == nil && img != nil) { return }
	defer image.destroy(img)
	at :: proc(img: ^image.Image, x, y: i32) -> [4]u8 {
		px := int(i64(x) * i64(img.width) / i64(deck.SLIDE_WIDTH_EMU))
		py := int(i64(y) * i64(img.height) / i64(deck.SLIDE_HEIGHT_EMU))
		i := (py * img.width + px) * 4
		return {img.pixels[i], img.pixels[i + 1], img.pixels[i + 2], img.pixels[i + 3]}
	}
	pink :: proc(p: [4]u8) -> bool { return abs(int(p[0]) - 226) < 8 && abs(int(p[1]) - 52) < 8 && abs(int(p[2]) - 131) < 8 }
	inside := at(img, frame.x + frame.width / 2, frame.y + frame.height / 2)
	testing.expectf(t, pink(inside), "frame shows the image: %v", inside)
	// Left of the frame, where the cut-off half lies: the slide background.
	beside := at(img, frame.x - frame.width / 2, frame.y + frame.height / 2)
	testing.expectf(t, !pink(beside), "cut-off part not drawn: %v", beside)
	// Uncropped, the frame holds the whole image and nothing lies beside it either.
	_, sh, _ = deck.find_shape(&doc, id)
	testing.expect(t, deck.set_picture_crop(&doc, {id, sh.revision}, {4_000_000, 2_000_000, 4_000_000, 2_000_000}, {}, PERSON).changed)
	whole, _ := export_slide_png_bytes(&doc, slide, {1280, 720})
	defer delete(whole)
	img2, _ := png.load_from_bytes(whole, {.alpha_add_if_missing})
	if !testing.expect(t, img2 != nil) { return }
	defer image.destroy(img2)
	testing.expect(t, pink(at(img2, frame.x - frame.width / 2, frame.y + frame.height / 2)))
}
