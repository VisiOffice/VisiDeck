#+test
package main

import "core:fmt"
import "core:os"
import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Minimal valid 2x1 PNG (aspect ratio 2:1) and 1x2 JPEG-like fixture read from tests/fixtures.
picture_drop_fixture :: proc(t: ^testing.T, name: string) -> ([]u8, bool) {
	path := fmt.aprintf("tests/fixtures/%s", name)
	defer delete(path)
	bytes, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read fixture %q: %v", path, err)
		return nil, false
	}
	return bytes, true
}

@(test)
test_file_drop_on_slide_inserts_at_drop_point_and_clamps :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	window_canvas(&f.window)

	png_path := "tests/fixtures/shape-tile.png"
	png_bytes, ok := picture_drop_fixture(t, "shape-tile.png")
	if !ok { return }
	defer delete(png_bytes)

	sheet := editor_slide_bounds(&f.window)
	// Drop near top-left corner of the editor slide sheet -> clamps to x=0, y=0.
	drop_pt := dagda.Point{x = sheet.x + 12, y = sheet.y + 10}
	paths := [1]string{png_path}
	changed := window_file_drop(&f.window, {paths = paths[:], point = drop_pt, in_canvas = true})
	testing.expect(t, changed)
	testing.expect_value(t, deck.history_len(&f.doc), 1)

	s0 := deck.slide_by_id(&f.doc, f.window.selected)
	testing.expect_value(t, len(s0.shapes), 1)
	sh := s0.shapes[0]
	testing.expect_value(t, sh.kind, deck.Shape_Kind.Picture)
	testing.expect_value(t, sh.rect.x, i32(0))
	testing.expect_value(t, sh.rect.y, i32(0))
	testing.expect(t, sh.rect.x >= 0 && sh.rect.y >= 0)
	testing.expect(t, sh.rect.x + sh.rect.width <= deck.SLIDE_WIDTH_EMU)
	testing.expect(t, sh.rect.y + sh.rect.height <= deck.SLIDE_HEIGHT_EMU)
	// shape-tile.png is 2:1 (4x2 or 2x1): preserve exact aspect ratio.
	w_px, h_px, dim_ok := deck.picture_dimensions(png_bytes)
	testing.expect(t, dim_ok)
	testing.expect(t, abs(f64(sh.rect.width)/f64(sh.rect.height) - f64(w_px)/f64(h_px)) < 0.01)

	// Drop near right-middle -> placed near drop point, distinct from top-left and inside slide.
	drop_pt2 := dagda.Point{x = sheet.x + sheet.width * 0.75, y = sheet.y + sheet.height * 0.65}
	changed2 := window_file_drop(&f.window, {paths = paths[:], point = drop_pt2, in_canvas = true})
	testing.expect(t, changed2)
	testing.expect_value(t, len(s0.shapes), 2)
	testing.expect_value(t, deck.history_len(&f.doc), 2)
	// Same PNG bytes dropped twice -> asset deduplicated to 1 entry!
	testing.expect_value(t, len(f.doc.pictures), 1)
	sh2 := s0.shapes[1]
	testing.expect(t, sh2.rect.x > deck.SLIDE_WIDTH_EMU / 2)
	testing.expect(t, sh2.rect.x + sh2.rect.width <= deck.SLIDE_WIDTH_EMU)
	testing.expect(t, sh2.rect.y + sh2.rect.height <= deck.SLIDE_HEIGHT_EMU)

	// Undo removes second drop in one step; Redo restores it in one step.
	testing.expect(t, undo_for_author(&f.window, PERSON))
	testing.expect_value(t, len(s0.shapes), 1)
	testing.expect(t, redo_for_author(&f.window, PERSON))
	testing.expect_value(t, len(s0.shapes), 2)
}

@(test)
test_file_drop_on_thumbnail_and_sorter :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	window_canvas(&f.window)

	order, count := deck.slide_order(&f.doc)
	testing.expect_value(t, count, 2)
	s0_id, s1_id := order[0], order[1]
	testing.expect_value(t, f.window.selected, s0_id)

	// Drop JPEG onto slide 1's thumbnail in the outline panel -> inserts centred on slide 1.
	jpg_path := "tests/fixtures/shape-tile.jpg"
	jpg_paths := [1]string{jpg_path}
	thumb1 := thumbnail_bounds(&f.window, 1, count, count)
	pt1 := dagda.Point{x = thumb1.x + thumb1.width / 2, y = thumb1.y + thumb1.height / 2}
	testing.expect(t, window_file_drop(&f.window, {paths = jpg_paths[:], point = pt1, in_canvas = true}))
	s0 := deck.slide_by_id(&f.doc, s0_id)
	s1 := deck.slide_by_id(&f.doc, s1_id)
	testing.expect_value(t, len(s0.shapes), 0)
	testing.expect_value(t, len(s1.shapes), 1)
	pic1 := s1.shapes[0]
	testing.expect_value(t, pic1.rect.x, (deck.SLIDE_WIDTH_EMU - pic1.rect.width) / 2)
	testing.expect_value(t, pic1.rect.y, (deck.SLIDE_HEIGHT_EMU - pic1.rect.height) / 2)

	// Switch to Slide Sorter, select slide 0, drop PNG into sorter background -> inserts centred on slide 0.
	testing.expect(t, command_run(&f.window, .Slide_Sorter, .Local))
	testing.expect(t, f.window.sorter.active)
	f.window.selected = s0_id
	png_paths := [1]string{"tests/fixtures/shape-tile.png"}
	testing.expect(t, window_file_drop(&f.window, {paths = png_paths[:], point = {10, 500}, in_canvas = true}))
	testing.expect_value(t, len(s0.shapes), 1)
	pic0 := s0.shapes[0]
	testing.expect_value(t, pic0.rect.x, (deck.SLIDE_WIDTH_EMU - pic0.rect.width) / 2)
	testing.expect_value(t, pic0.rect.y, (deck.SLIDE_HEIGHT_EMU - pic0.rect.height) / 2)
}

@(test)
test_picture_paste_and_refusals_and_roundtrip :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	window_canvas(&f.window)

	dir, ok_dir := scratch(t)
	if !ok_dir { return }
	defer scratch_done(dir)

	png_bytes, ok_png := picture_drop_fixture(t, "shape-tile.png")
	if !ok_png { return }
	defer delete(png_bytes)

	// Unsupported file refused with clear message and zero deck change.
	txt_path := fmt.aprintf("%s/note.txt", dir)
	defer delete(txt_path)
	testing.expect(t, os.write_entire_file(txt_path, transmute([]u8)string("hello not an image")) == nil)
	rev_before := f.doc.revision
	sheet := editor_slide_bounds(&f.window)
	center := dagda.Point{x = sheet.x + sheet.width / 2, y = sheet.y + sheet.height / 2}
	bad_paths := [1]string{txt_path}
	testing.expect(t, window_file_drop(&f.window, {paths = bad_paths[:], point = center, in_canvas = true}))
	testing.expect_value(t, f.doc.revision, rev_before)
	testing.expect_value(t, file_message(&f.window), "Choose a PNG or JPEG picture.")

	// Oversized file (> MAX_PICTURE_BYTES) refused with clear message and zero deck change.
	big_path := fmt.aprintf("%s/oversized.png", dir)
	defer delete(big_path)
	{
		bf, berr := os.create(big_path)
		testing.expect(t, berr == nil)
		if berr == nil {
			_ = os.truncate(bf, deck.MAX_PICTURE_BYTES + 1)
			os.close(bf)
		}
	}
	big_paths := [1]string{big_path}
	testing.expect(t, window_file_drop(&f.window, {paths = big_paths[:], point = center, in_canvas = true}))
	testing.expect_value(t, f.doc.revision, rev_before)
	testing.expect_value(t, save_status(&f.window), "Picture exceeds the 25 MB limit.")

	// Centred paste inserts the PNG, and pasting again reuses the single asset.
	testing.expect(t, picture_paste_bytes(&f.window, png_bytes))
	testing.expect(t, picture_paste_bytes(&f.window, png_bytes))
	s0 := deck.slide_by_id(&f.doc, f.window.selected)
	testing.expect_value(t, len(s0.shapes), 2)
	testing.expect_value(t, len(f.doc.pictures), 1)
	testing.expect_value(t, file_message(&f.window), "")
	testing.expect_value(t, f.window.shapes.picture_too_large, false)

	// Save & reopen preserves both pictures with the repeated image stored once.
	raw, serr := deck.save(&f.doc)
	testing.expect_value(t, serr, deck.Codec_Error.None)
	defer delete(raw)
	reopened: deck.Deck
	testing.expect_value(t, deck.load(&reopened, raw), deck.Codec_Error.None)
	defer deck.destroy(&reopened)
	testing.expect_value(t, len(reopened.pictures), 1)
	re_order, _ := deck.slide_order(&reopened)
	re_s0 := deck.slide_by_id(&reopened, re_order[0])
	testing.expect_value(t, len(re_s0.shapes), 2)
	testing.expect_value(t, re_s0.shapes[0].image, re_s0.shapes[1].image)
}
