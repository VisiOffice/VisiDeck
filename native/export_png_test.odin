#+test
package main

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import deck "../deck"
import exporter "../export"
import "dagda:dagda"
import "dagda:dagda/sdlhost"

@(private = "file")
png_test_pixel :: proc(img: ^image.Image, x, y: int) -> [4]u8 {
	i := (y * img.width + x) * 4
	p := img.pixels[i:]
	return {p[0], p[1], p[2], p[3]}
}

@(private = "file")
png_test_color_close :: proc(a: [4]u8, b: dagda.Color, tol: int = 3) -> bool {
	return abs(int(a[0]) - int(b.r)) <= tol &&
	       abs(int(a[1]) - int(b.g)) <= tol &&
	       abs(int(a[2]) - int(b.b)) <= tol
}

@(test)
test_png_size_and_aspect :: proc(t: ^testing.T) {
	// Default preset is 1920x1080 on a 16:9 deck, with 1280x720 and 3840x2160 offered.
	testing.expect_value(t, PNG_DEFAULT_PRESET, PNG_Size_Preset.HD_1080)
	testing.expect_value(t, png_preset_size(.HD_720), PNG_Size{1280, 720})
	testing.expect_value(t, png_preset_size(.HD_1080), PNG_Size{1920, 1080})
	testing.expect_value(t, png_preset_size(.UHD_2160), PNG_Size{3840, 2160})

	// Non-16:9 aspect ratios keep the deck's aspect ratio.
	sz43, ok43 := png_size_for_width(1920, 4, 3)
	testing.expect(t, ok43)
	testing.expect_value(t, sz43, PNG_Size{1920, 1440})

	sz43_small, ok43_s := png_size_for_width(1280, 4, 3)
	testing.expect(t, ok43_s)
	testing.expect_value(t, sz43_small, PNG_Size{1280, 960})

	// Fitting mismatched boxes preserves 16:9 without distortion or letterboxing.
	fit_exact, ok_exact := png_fit_size({1920, 1080})
	testing.expect(t, ok_exact)
	testing.expect_value(t, fit_exact, PNG_Size{1920, 1080})

	fit_tall, ok_tall := png_fit_size({1920, 1200})
	testing.expect(t, ok_tall)
	testing.expect_value(t, fit_tall, PNG_Size{1920, 1080})

	fit_wide, ok_wide := png_fit_size({2000, 720})
	testing.expect(t, ok_wide)
	testing.expect_value(t, fit_wide, PNG_Size{1280, 720})

	fit_sq, ok_sq := png_fit_size({1000, 1000})
	testing.expect(t, ok_sq)
	testing.expect_value(t, fit_sq, PNG_Size{1000, 563})

	// Invalid dimensions or aspect ratios are rejected.
	_, bad0 := png_fit_size({0, 1080})
	testing.expect(t, !bad0)
	_, bad_neg := png_fit_size({-100, 1080})
	testing.expect(t, !bad_neg)
	_, bad_tiny := png_fit_size({8, 8})
	testing.expect(t, !bad_tiny)
	_, bad_huge := png_fit_size({PNG_MAX_DIM + 1, 1080})
	testing.expect(t, !bad_huge)
	_, bad_aspect := png_size_for_width(1920, 0, 9)
	testing.expect(t, !bad_aspect)

	buf: [32]u8
	testing.expect_value(t, png_preset_label(.HD_720, buf[:]), "1280×720")
	testing.expect_value(t, png_preset_label(.HD_1080, buf[:]), "1920×1080")
	testing.expect_value(t, png_preset_label(.UHD_2160, buf[:]), "3840×2160")
}

@(test)
test_export_slide_png_renders_slide_without_chrome :: proc(t: ^testing.T) {
	doc: deck.Deck
	if !testing.expect_value(t, deck.init(&doc, {"PNG Title", ""}), deck.Error.None) {
		return
	}
	defer deck.destroy(&doc)

	order, _ := deck.slide_order(&doc)
	slide1 := order[0]
	slide2 := order[1]

	// Apply a distinct non-default theme and Title and Content layout so
	// title, bullets, shape and picture occupy well-separated regions.
	testing.expect_value(t, deck.set_theme(&doc, .Ocean, PERSON).err, deck.Error.None)
	testing.expect(t, deck.apply_layout(&doc, slide1, .Title_and_Content, PERSON).err == .None)
	bg := deck.palette(.Ocean).background

	// Add body text with bullets.
	body, _ := deck.find_body(&doc, slide1)
	testing.expect_value(t, deck.commit(&doc, {id = body.object.id, base_revision = body.revision}, "- First bullet\n- Second bullet", PERSON).err, deck.Error.None)

	// Add a bright red rectangle on the right half of the slide.
	rect_fill := dagda.Color{210, 48, 60, 255}
	rect_shape := deck.Shape{
		kind          = .Rectangle,
		rect          = {6_096_000, 2_286_000, 3_657_600, 2_286_000}, // x: 50%..80%, y: 33%..67%
		fill          = deck.color_from_rgba(rect_fill),
		outline       = deck.color_transparent(),
		outline_width = 0,
	}
	_, rect_err := deck.insert_shape(&doc, slide1, rect_shape, PERSON)
	testing.expect_value(t, rect_err, deck.Error.None)

	// Add an embedded picture on the bottom-right corner.
	pic_bytes, pic_read_err := os.read_entire_file("tests/fixtures/shape-tile.png", context.allocator)
	if !testing.expect(t, pic_read_err == nil && len(pic_bytes) > 0, "fixture picture") {
		return
	}
	defer delete(pic_bytes)
	pic_shape := deck.Shape{
		kind = .Picture,
		rect = {9_753_600, 4_572_000, 1_828_800, 1_828_800},
	}
	_, pic_err := deck.insert_shape(&doc, slide1, pic_shape, PERSON, pic_bytes, true)
	testing.expect_value(t, pic_err, deck.Error.None)

	// Render at 1280x720, 1920x1080, and 3840x2160 and verify dimensions + pixels.
	for preset in ([?]PNG_Size_Preset{.HD_720, .HD_1080, .UHD_2160}) {
		want := png_preset_size(preset)
		data, err := export_slide_png_bytes(&doc, slide1, want)
		if !testing.expect_value(t, err, exporter.Error.None) {
			return
		}
		defer delete(data)
		testing.expect(t, len(data) > 8 && string(data[:8]) == "\x89PNG\r\n\x1a\n")

		img, dec_err := png.load_from_bytes(data, {.alpha_add_if_missing})
		if !testing.expectf(t, dec_err == nil && img != nil, "decode PNG: %v", dec_err) {
			return
		}
		defer png.destroy(img)
		testing.expect_value(t, img.width, want.width)
		testing.expect_value(t, img.height, want.height)

		// Top-left corner is pure theme background.
		testing.expect(t, png_test_color_close(png_test_pixel(img, 8, 8), bg), "corner matches Ocean background")
		// Centre of the rectangle (65% width, 50% height) is the rectangle fill.
		rx := want.width * 65 / 100
		ry := want.height / 2
		testing.expect(t, png_test_color_close(png_test_pixel(img, rx, ry), rect_fill), "rectangle fill painted")

		// Title region contains non-background glyph pixels.
		title_non_bg := 0
		for y in (want.height * 7 / 100) ..< (want.height * 26 / 100) {
			for x in (want.width * 5 / 100) ..< (want.width * 45 / 100) {
				if !png_test_color_close(png_test_pixel(img, x, y), bg, 12) {
					title_non_bg += 1
				}
			}
		}
		testing.expect(t, title_non_bg > 50, "title glyphs rendered")

		// Body bullet region contains non-background glyph pixels.
		body_non_bg := 0
		for y in (want.height * 28 / 100) ..< (want.height * 55 / 100) {
			for x in (want.width * 5 / 100) ..< (want.width * 45 / 100) {
				if !png_test_color_close(png_test_pixel(img, x, y), bg, 12) {
					body_non_bg += 1
				}
			}
		}
		testing.expect(t, body_non_bg > 50, "body bullet glyphs rendered")

		// Picture region contains non-background pixels.
		pic_non_bg := 0
		for y in (want.height * 70 / 100) ..< (want.height * 90 / 100) {
			for x in (want.width * 82 / 100) ..< (want.width * 93 / 100) {
				if !png_test_color_close(png_test_pixel(img, x, y), bg, 12) {
					pic_non_bg += 1
				}
			}
		}
		testing.expect(t, pic_non_bg > 50, "picture rendered")
	}

	// Empty placeholders draw nothing (no "Click to add" prompts, frames, or handles).
	empty_data, empty_err := export_slide_png_bytes(&doc, slide2, {1280, 720})
	if !testing.expect_value(t, empty_err, exporter.Error.None) {
		return
	}
	defer delete(empty_data)
	empty_img, empty_dec := png.load_from_bytes(empty_data, {.alpha_add_if_missing})
	if !testing.expect(t, empty_dec == nil && empty_img != nil) {
		return
	}
	defer png.destroy(empty_img)
	non_bg := 0
	for y in 0 ..< empty_img.height {
		for x in 0 ..< empty_img.width {
			if !png_test_color_close(png_test_pixel(empty_img, x, y), bg, 2) {
				non_bg += 1
			}
		}
	}
	testing.expect_value(t, non_bg, 0)
}

@(test)
test_export_slide_png_atomic_write :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)

	doc: deck.Deck
	if !testing.expect_value(t, deck.init(&doc, {"Atomic PNG", ""}), deck.Error.None) {
		return
	}
	defer deck.destroy(&doc)
	order, _ := deck.slide_order(&doc)
	slide := order[0]

	// Empty path and directory are rejected without creating temp files.
	testing.expect_value(t, export_slide_png_file(&doc, slide, "", {1280, 720}), exporter.Error.Write_Failed)
	testing.expect_value(t, export_slide_png_file(&doc, slide, dir, {1280, 720}), exporter.Error.Write_Failed)

	// Named pipe (FIFO) is refused without opening or blocking.
	fifo := fmt.aprintf("%s/pipe.png", dir)
	defer delete(fifo)
	fifo_c := strings.clone_to_cstring(fifo)
	defer delete(fifo_c)
	if posix.mkfifo(fifo_c, {.IRUSR, .IWUSR}) == .OK {
		testing.expect_value(t, export_slide_png_file(&doc, slide, fifo, {1280, 720}), exporter.Error.Write_Failed)
	}

	// Overwriting an existing file replaces it atomically and preserves permissions.
	out_path := fmt.aprintf("%s/slide.png", dir)
	defer delete(out_path)
	testing.expect_value(t, os.write_entire_file(out_path, transmute([]u8)string("old-bytes")), nil)
	want_perm := os.Permissions{.Read_User, .Write_User, .Read_Group}
	testing.expect_value(t, os.chmod(out_path, want_perm), nil)

	testing.expect_value(t, export_slide_png_file(&doc, slide, out_path, {1280, 720}), exporter.Error.None)
	written, read_err := os.read_entire_file(out_path, context.allocator)
	if !testing.expect(t, read_err == nil) {
		return
	}
	defer delete(written)
	testing.expect(t, len(written) > 8 && string(written[:8]) == "\x89PNG\r\n\x1a\n")

	exists, perm, insp_err := save_inspect(out_path)
	testing.expect(t, exists && insp_err == .None)
	testing.expect_value(t, perm, want_perm)

	// No sibling temp files remain.
	entries, list_err := os.read_all_directory_by_path(dir, context.allocator)
	if testing.expect(t, list_err == nil) {
		defer os.file_info_slice_delete(entries, context.allocator)
		for entry in entries {
			testing.expect(t, !strings.has_suffix(entry.name, ".tmp"), "stray temp file left behind")
		}
	}

	// Corrupt picture fails before replacing the existing file.
	pic_bytes, pic_err := os.read_entire_file("tests/fixtures/shape-tile.png", context.allocator)
	if testing.expect(t, pic_err == nil && len(pic_bytes) > 8) {
		defer delete(pic_bytes)
		bad_pic := deck.Shape{kind = .Picture, rect = {1_000_000, 1_000_000, 2_000_000, 2_000_000}}
		_, bad_ins := deck.insert_shape(&doc, slide, bad_pic, PERSON, pic_bytes, true)
		testing.expect_value(t, bad_ins, deck.Error.None)
		// Corrupt the stored picture bytes in place to simulate a damaged deferred asset.
		doc.pictures[0].bytes[0] = 'X'
		doc.pictures[0].validation = .Pending
		testing.expect_value(t, export_slide_png_file(&doc, slide, out_path, {1280, 720}), exporter.Error.Invalid_Picture)
		after_fail, after_err := os.read_entire_file(out_path, context.allocator)
		if testing.expect(t, after_err == nil) {
			defer delete(after_fail)
			testing.expect_value(t, string(after_fail), string(written))
		}
	}
}

@(test)
test_export_png_from_file_menu :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	defer bullet_layout_destroy(&w.present.bullets)

	// Disabled without exporter and chooser.
	testing.expect(t, !window_can_export_png(w))

	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)
	doc_path := fmt.aprintf("%s/deck.vdeck", dir)
	defer delete(doc_path)
	png_path := fmt.aprintf("%s/slide.png", dir)
	defer delete(png_path)

	testing.expect(t, window_set_document(w, doc_path, save_document))
	noop_choose :: proc(_: ^Window, _: string) -> bool { return true }
	window_set_chooser(w, noop_choose)
	testing.expect(t, !window_can_export_png(w))

	window_set_png_exporter(w, export_slide_png_file)
	window_canvas(w)

	// Submenu item is under File > Export > Current Slide as PNG…
	app := window_app(w)
	export_sub := app.submenus[EXPORT_SUBMENU_INDEX]
	testing.expect_value(t, export_sub.item_id, w.export_menu_id)
	testing.expect_value(t, export_sub.items[2].text, EXPORT_PNG_LABEL)
	testing.expect_value(t, export_sub.items[2].info.role, ROLE_EXPORT_PNG)
	testing.expect(t, export_sub.items[2].enabled)

	// Chooser filename suggestion matches PDF/PPTX.
	testing.expect_value(t, chooser_suggestion(.Export_PNG, ""), "")
	testing.expect_value(t, chooser_suggestion(.Export_PNG, "/tmp/talk.vdeck"), "/tmp/talk.png")
	testing.expect_value(t, chooser_suggestion(.Export_PNG, "/tmp/talk.visideck"), "/tmp/talk.png")
	testing.expect_value(t, chooser_suggestion(.Export_PNG, "/tmp/talk.notes"), "/tmp/talk.notes.png")

	// Disabled while presenting.
	testing.expect(t, present_enter(w, w.selected))
	window_canvas(w)
	testing.expect(t, !window_can_export_png(w))
	testing.expect(t, !app.submenus[EXPORT_SUBMENU_INDEX].items[2].enabled)
	testing.expect(t, present_exit(w))
	window_canvas(w)
	testing.expect(t, app.submenus[EXPORT_SUBMENU_INDEX].items[2].enabled)

	// Triggering Current Slide as PNG… opens the size dialog at 1920x1080 default.
	changed, handled := menu_action(w, w.export_png_id, .Local)
	testing.expect(t, changed && handled)
	testing.expect(t, w.png_export.open && dialog_open(w))
	testing.expect_value(t, w.png_export.preset, PNG_Size_Preset.HD_1080)
	testing.expect_value(t, w.choosing, Chooser_Mode.None)

	// Escape closes the dialog without exporting.
	testing.expect(t, png_export_key(w, .Escape, {}))
	testing.expect(t, !w.png_export.open && !dialog_open(w))

	// Reopen, choose 1280x720, confirm -> opens chooser in .Export_PNG mode.
	_, _ = menu_action(w, w.export_png_id, .Local)
	testing.expect_value(t, w.png_export.preset, PNG_Size_Preset.HD_1080)
	c720, h720 := png_export_action(w, png_export_id(w, PNG_EXPORT_ID_720))
	testing.expect(t, c720 && h720)
	testing.expect_value(t, w.png_export.preset, PNG_Size_Preset.HD_720)

	rev_before := f.doc.revision
	sel_before := w.selected
	cc, hc := png_export_action(w, png_export_id(w, PNG_EXPORT_ID_CONFIRM))
	testing.expect(t, cc && hc)
	testing.expect(t, !w.png_export.open)
	testing.expect_value(t, w.choosing, Chooser_Mode.Export_PNG)

	// Choosing a path writes a 1280x720 PNG without modifying the deck.
	window_file_chosen(w, png_path, true, false)
	testing.expect_value(t, w.choosing, Chooser_Mode.None)
	testing.expect_value(t, save_status(w), EXPORTED_PNG_MESSAGE)
	testing.expect_value(t, f.doc.revision, rev_before)
	testing.expect_value(t, w.selected, sel_before)
	testing.expect_value(t, w.path, doc_path)

	data, rerr := os.read_entire_file(png_path, context.allocator)
	if testing.expect(t, rerr == nil) {
		defer delete(data)
		img, derr := png.load_from_bytes(data, {.alpha_add_if_missing})
		if testing.expect(t, derr == nil && img != nil) {
			defer png.destroy(img)
			testing.expect_value(t, img.width, 1280)
			testing.expect_value(t, img.height, 720)
		}
	}

	// Failure reporting matches PDF/PPTX.
	_, _ = menu_action(w, w.export_png_id, .Local)
	_, _ = png_export_action(w, png_export_id(w, PNG_EXPORT_ID_CONFIRM))
	window_file_chosen(w, "", false, true)
	testing.expect_value(t, save_status(w), export_png_error_message(.Chooser_Failed))

	_, _ = menu_action(w, w.export_png_id, .Local)
	_, _ = png_export_action(w, png_export_id(w, PNG_EXPORT_ID_CONFIRM))
	window_file_chosen(w, dir, true, false)
	testing.expect_value(t, save_status(w), export_png_error_message(.Write_Failed))
}

@(test)
test_export_png_shares_present_layout_and_preserves_editor_state :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	defer bullet_layout_destroy(&w.present.bullets)

	order, _ := deck.slide_order(&f.doc)
	slide := order[0]
	testing.expect_value(t, deck.set_theme(&f.doc, .Ocean, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.apply_layout(&f.doc, slide, .Title_and_Content, PERSON).err, deck.Error.None)
	body, _ := deck.find_body(&f.doc, slide)
	testing.expect_value(t, deck.commit(&f.doc, {id = body.object.id, base_revision = body.revision}, "- First item\n- Second item", PERSON).err, deck.Error.None)
	_, rect_err := deck.insert_shape(&f.doc, slide, {
		kind = .Rectangle,
		rect = {6_096_000, 2_286_000, 2_438_400, 1_714_500},
		fill = deck.color_from_rgba({210, 48, 60, 255}),
	}, PERSON)
	testing.expect_value(t, rect_err, deck.Error.None)
	box_id, box_err := deck.insert_text_box(&f.doc, slide, {914_400, 4_572_000, 3_810_000, 914_400}, PERSON)
	testing.expect_value(t, box_err, deck.Error.None)
	_, bf := deck.field_by_id(&f.doc, box_id)
	testing.expect_value(t, deck.commit(&f.doc, {id = bf.info.id, base_revision = bf.revision}, "Caption note", PERSON).err, deck.Error.None)

	// Enter Present and compare the slide elements emitted by present_canvas
	// (excluding Present corner controls) against present_slide_elements.
	testing.expect(t, present_enter(w, slide))
	w.present.blank = .Black
	blank_canvas := window_canvas(w)
	testing.expect_value(t, len(blank_canvas.elements), 1)
	testing.expect_value(t, blank_canvas.elements[0].info.role, "present.blank")

	// Export must still render the real slide, never Present's black screen or controls.
	w.present.blank = .None
	present_cv := window_canvas(w)
	present_slide_count := 0
	for el in present_cv.elements {
		if el.info.role == ROLE_PRESENT_PREVIOUS || el.info.role == ROLE_PRESENT_POSITION ||
		   el.info.role == ROLE_PRESENT_NEXT || el.info.role == ROLE_PRESENT_EXIT {
			continue
		}
		present_slide_count += 1
	}

	s := deck.slide_by_id(&f.doc, slide)
	elements: [deck.MAX_LAYERS + 4]dagda.Canvas_Element
	graphics: [deck.MAX_SLIDE_SHAPES + 1]sdlhost.Graphic
	images: [deck.MAX_SLIDE_SHAPES]sdlhost.Image_Source
	label_styles: [2 + deck.MAX_SLIDE_SHAPES]dagda.Label_Style_Entry
	styled_texts: [2 + deck.MAX_SLIDE_SHAPES]dagda.Styled_Text_Entry
	text_families: [2 + deck.MAX_SLIDE_SHAPES]dagda.Text_Family_Entry
	spans: [2 + deck.MAX_SLIDE_SHAPES][dynamic]dagda.Text_Style_Span
	defer for &sp in spans { delete(sp) }
	bullets: Bullet_Layout
	defer bullet_layout_destroy(&bullets)
	views: Picture_Views
	defer release_picture_views(&views)

	target := Present_Slide_Target{
		doc             = &f.doc,
		slide           = slide,
		sheet_id        = w.present.sheet_id,
		title_id        = w.present.title_id,
		body_id         = w.present.body_id,
		box_mask        = w.thumbs.mask,
		picture_scale   = 1,
		box_style_start = 2,
		elements        = elements[:],
		graphics        = graphics[:],
		images          = images[:],
		label_styles    = label_styles[:],
		styled_texts    = styled_texts[:],
		text_families   = text_families[:],
		span_storage    = spans[:],
		bullets         = &bullets,
		picture_views   = &views,
	}
	n, corrupt := present_slide_elements(&target)
	testing.expect(t, !corrupt)
	testing.expect_value(t, n, present_slide_count)
	for i in 0 ..< n {
		testing.expect_value(t, elements[i].info.role, present_cv.elements[i].info.role)
		testing.expect_value(t, elements[i].kind, present_cv.elements[i].kind)
		testing.expect_value(t, elements[i].bounds, present_cv.elements[i].bounds)
		testing.expect_value(t, elements[i].text, present_cv.elements[i].text)
	}
	testing.expect(t, present_exit(w))

	// Simulate an active editor text selection and verify both a successful
	// and a failed PNG export leave editor selection and box state intact.
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)
	out_path := fmt.aprintf("%s/shared.png", dir)
	defer delete(out_path)

	noop_choose :: proc(_: ^Window, _: string) -> bool { return true }
	window_set_chooser(w, noop_choose)
	window_set_png_exporter(w, export_slide_png_file)
	window_canvas(w)

	title_snap, _ := deck.find_title(&f.doc, slide, deck.ROLE_TITLE)
	hl_id := headline_id(w, title_snap.object.id)
	w.format.selection = {active = true, id = hl_id, anchor = 1, caret = 5}
	saved_sel := w.format.selection

	// Successful export via the window flow.
	_, _ = menu_action(w, w.export_png_id, .Local)
	_, _ = png_export_action(w, png_export_id(w, PNG_EXPORT_ID_720))
	_, _ = png_export_action(w, png_export_id(w, PNG_EXPORT_ID_CONFIRM))
	window_file_chosen(w, out_path, true, false)
	testing.expect_value(t, save_status(w), EXPORTED_PNG_MESSAGE)
	testing.expect_value(t, w.format.selection, saved_sel)

	// Failed export (directory destination) also leaves selection intact.
	_, _ = menu_action(w, w.export_png_id, .Local)
	_, _ = png_export_action(w, png_export_id(w, PNG_EXPORT_ID_CONFIRM))
	window_file_chosen(w, dir, true, false)
	testing.expect_value(t, save_status(w), export_png_error_message(.Write_Failed))
	testing.expect_value(t, w.format.selection, saved_sel)
	_ = s
}

@(test)
test_v10_migration_preserves_present_pixels :: proc(t: ^testing.T) {
	fixtures := [?]string{
		"tests/fixtures/four-slides-v1.vdeck",
		"tests/fixtures/four-slides-v2.vdeck",
		"tests/fixtures/six-slides-v2.vdeck",
		"tests/fixtures/two-slides-body-v2.vdeck",
		"tests/fixtures/text-box-v8.vdeck",
	}
	for path in fixtures {
		raw, rerr := os.read_entire_file(path, context.allocator)
		if !testing.expectf(t, rerr == nil, "read fixture %s", path) { continue }
		defer delete(raw)

		before: deck.Deck
		if !testing.expectf(t, deck.load(&before, raw) == .None, "load fixture %s", path) { continue }
		defer deck.destroy(&before)

		v10_bytes, serr := deck.save(&before)
		if !testing.expect_value(t, serr, deck.Codec_Error.None) { continue }
		defer delete(v10_bytes)

		after: deck.Deck
		if !testing.expect_value(t, deck.load(&after, v10_bytes), deck.Codec_Error.None) { continue }
		defer deck.destroy(&after)

		order, count := deck.slide_order(&before)
		for i in 0 ..< count {
			png1, e1 := export_slide_png_bytes(&before, order[i], {960, 540})
			if !testing.expect_value(t, e1, exporter.Error.None) { break }
			defer delete(png1)
			png2, e2 := export_slide_png_bytes(&after, order[i], {960, 540})
			if !testing.expect_value(t, e2, exporter.Error.None) { break }
			defer delete(png2)
			testing.expectf(t, string(png1) == string(png2), "%s slide %d: Present PNG differs after v10 round-trip", path, i)
		}
	}
}

@(test)
png_fit_size_keeps_every_width_png_size_for_width_gives :: proc(t: ^testing.T) {
	// A width asked for is the width drawn (vdeck --width), whatever it is.
	for width in PNG_MIN_DIM ..= 4000 {
		size, ok := png_size_for_width(width)
		if !ok { continue }
		fitted, fit_ok := png_fit_size(size)
		if !fit_ok || fitted != size {
			testing.expectf(t, false, "width %d: %v fitted to %v", width, size, fitted)
			return
		}
	}
}

@(private = "file")
LONG_BODY :: "Quarterly results came in ahead of plan across every region, with the strongest growth in the new markets we opened this spring and steady retention elsewhere in the business."

@(private = "file")
Ink_Line :: struct { top, bottom, left, right: int }

// The lines of text drawn in [x0, x1) x [y0, y1): runs of rows holding a
// pixel away from the background, each with its leftmost and rightmost ink.
@(private = "file")
png_test_ink_lines :: proc(img: ^image.Image, bg: dagda.Color, x0, y0, x1, y1: int) -> (lines: [dynamic]Ink_Line) {
	inside := false
	for y in y0 ..< y1 {
		left, right := -1, -1
		for x in x0 ..< x1 {
			if !png_test_color_close(png_test_pixel(img, x, y), bg, 40) {
				if left < 0 { left = x }
				right = x
			}
		}
		if left < 0 {
			inside = false
			continue
		}
		if !inside {
			append(&lines, Ink_Line{top = y, bottom = y, left = left, right = right})
			inside = true
			continue
		}
		l := &lines[len(lines) - 1]
		l.bottom, l.left, l.right = y, min(l.left, left), max(l.right, right)
	}
	return
}

// A long body paragraph wraps at its box on the slide, as the desktop
// editor, Present and vdeck draw it, and a justified one stretches every
// line but its last to the box's right edge (#52).
@(test)
test_export_png_wraps_and_justifies_body_text :: proc(t: ^testing.T) {
	for justify in ([2]bool{false, true}) {
		doc: deck.Deck
		if !testing.expect_value(t, deck.init(&doc, {"Results", ""}), deck.Error.None) { return }
		defer deck.destroy(&doc)
		s := deck.slide_by_id(&doc, doc.order[0])
		// A content body, tall enough for every line.
		testing.expect(t, deck.apply_layout(&doc, s.id, .Title_and_Content, PERSON).err == .None)
		body := deck.body_field(s)
		testing.expect(t, deck.commit(&doc, {body.info.id, body.revision}, LONG_BODY, PERSON).changed)
		if justify {
			testing.expect(t, deck.edit_format(&doc, {body.info.id, body.revision}, {align = .Justify}, PERSON).changed)
		}
		size := PNG_Size{1920, 1080}
		data, err := export_slide_png_bytes(&doc, s.id, size)
		if !testing.expect_value(t, err, exporter.Error.None) { return }
		defer delete(data)
		img, dec_err := png.load_from_bytes(data, {.alpha_add_if_missing})
		if !testing.expectf(t, dec_err == nil && img != nil, "decode PNG: %v", dec_err) { return }
		defer png.destroy(img)

		// Where the body's text goes, in output pixels.
		canvas := present_canvas_size(&doc)
		k := f32(size.width) / canvas.width
		area := deck.editor_text_area(body.rect, present_sheet_for(&doc), deck.slide_size_of(&doc))
		text_left, text_right := int(area.x * k), int((area.x + area.width) * k)
		box := deck.slide_bounds(body.rect, present_sheet_for(&doc), deck.slide_size_of(&doc))
		lines := png_test_ink_lines(img, deck.palette(doc.theme).background, int(box.x * k), int(box.y * k), min(img.width, int((box.x + box.width) * k) + 1), min(img.height, int((box.y + box.height) * k)))
		defer delete(lines)

		how := justify ? "justified" : "left"
		if !testing.expectf(t, len(lines) >= 3, "%s: the long body takes three lines or more, got %d", how, len(lines)) { continue }
		tolerance := 12 // a glyph's side bearing, in pixels
		for l, i in lines {
			testing.expectf(t, l.right <= text_right + tolerance, "%s: line %d ends at %d, inside the text box (%d)", how, i, l.right, text_right)
			testing.expectf(t, abs(l.left - lines[0].left) <= tolerance, "%s: line %d starts at %d, under line 0 (%d)", how, i, l.left, lines[0].left)
		}
		testing.expectf(t, abs(lines[0].left - text_left) <= tolerance, "%s: text starts at %d, the box's text edge %d", how, lines[0].left, text_left)
		last := lines[len(lines) - 1]
		if justify {
			// Every line but the last reaches the right edge; the last sits left.
			for l, i in lines[:len(lines) - 1] {
				testing.expectf(t, l.right >= text_right - tolerance, "justified: line %d ends at %d, at the box's right edge %d", i, l.right, text_right)
			}
			testing.expectf(t, last.right < text_right - 4 * tolerance, "justified: the last line ends at %d, short of %d", last.right, text_right)
		}
	}
}
