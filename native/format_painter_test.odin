#+test
package main

import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

@(private = "file")
test_painter_clock_ms: i64

@(private = "file")
test_painter_clock :: proc() -> i64 {
	return test_painter_clock_ms
}

@(test)
test_format_painter_word_bounds :: proc(t: ^testing.T) {
	hw := "Hello world"
	lo, hi, ok := painter_word_bounds(hw, 0)
	testing.expect(t, ok)
	testing.expect_value(t, hw[lo:hi], "Hello")

	lo, hi, ok = painter_word_bounds(hw, 2)
	testing.expect(t, ok)
	testing.expect_value(t, hw[lo:hi], "Hello")

	lo, hi, ok = painter_word_bounds(hw, 5)
	testing.expect(t, ok)
	testing.expect_value(t, hw[lo:hi], "Hello")

	lo, hi, ok = painter_word_bounds(hw, 6)
	testing.expect(t, ok)
	testing.expect_value(t, hw[lo:hi], "world")

	cc := "café crème"
	lo, hi, ok = painter_word_bounds(cc, 3)
	testing.expect(t, ok)
	testing.expect_value(t, cc[lo:hi], "café")

	_, _, ok = painter_word_bounds("a   b", 2)
	testing.expect(t, !ok)
}

@(test)
test_format_painter_text_to_text_and_word_click :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	s := deck.slide_by_id(w.doc, w.selected)
	body := deck.body_field(s)
	title := deck.title_field(s)

	testing.expect(t, deck.commit(w.doc, {body.info.id, body.revision}, "  - Source item\nPlain target line", PERSON).changed)
	// Style "Source" (bytes 4..10): bold + underline + Liberation Serif + 26pt + blue + right-aligned.
	testing.expect(t, deck.paint_format(w.doc, {body.info.id, body.revision}, {
		start       = 4,
		end         = 10,
		apply_char  = true,
		char_style  = {bits = deck.BOLD | deck.UNDERLINE, size = 2600, ink = deck.ink_value({15, 75, 210, 255})},
		apply_align = true,
		align       = .Right,
	}, PERSON, "Liberation Serif").changed)
	_ = window_canvas(w)

	// Select "Source" and single-activate Format Painter.
	w.format.selection = {active = true, id = body.info.id, anchor = 4, caret = 10}
	testing.expect(t, command_available(w, .Format_Painter))
	testing.expect(t, command_run(w, .Format_Painter, .Local))
	testing.expect_value(t, w.painter.mode, Painter_Mode.Once)
	testing.expect_value(t, painter_toggle_state(w), dagda.Toggle_State.On)
	testing.expect_value(t, save_status(w), "Format Painter active — click a target or press Esc")

	// Simulate clicking the word "target" on line 2 (bytes 22..28; click at caret 25).
	_ = window_canvas(w)
	body_snap, _ := box_snapshot(w, body.info.id)
	body_rect := box_bounds(w, body_snap)
	pt := dagda.Point{body_rect.x + body_rect.width * 0.5, body_rect.y + body_rect.height * 0.5}
	before_hist := deck.history_len(w.doc)
	testing.expect(t, !window_pointer(w, {phase = .Press, has_target = true, target_id = body.info.id, point = pt, region = .Interior}))
	w.format.selection = {active = true, id = body.info.id, anchor = 25, caret = 25}
	testing.expect(t, window_pointer(w, {phase = .Release, has_target = true, target_id = body.info.id, point = pt, region = .Interior}))

	// Single-shot mode turned off, and one undo step applied char + align + bullet/indent.
	testing.expect_value(t, w.painter.mode, Painter_Mode.Off)
	testing.expect_value(t, deck.history_len(w.doc), before_hist + 1)
	testing.expect_value(t, string(body.text), "  - Source item\n  - Plain target line")
	testing.expect_value(t, deck.alignment_at(body.format, 1), dagda.Label_H_Align.Right)
	// "target" shifted by 4 bytes ("  - ") -> 26..32.
	got := deck.character_at(body.format, 27)
	testing.expect_value(t, got.bits, deck.BOLD | deck.UNDERLINE)
	testing.expect_value(t, got.size, u16(2600))
	testing.expect_value(t, got.ink, deck.ink_value({15, 75, 210, 255}))
	testing.expect_value(t, deck.font_name(&w.doc.fonts, got.family), "Liberation Serif")
	// "Plain" on the same line kept plain formatting.
	testing.expect_value(t, deck.character_at(body.format, 20).bits, u8(0))

	// One undo reverts text prefix, alignment, and character style together.
	testing.expect(t, undo_for_author(w, PERSON))
	testing.expect_value(t, string(body.text), "  - Source item\nPlain target line")
	testing.expect_value(t, deck.alignment_at(body.format, 1), dagda.Label_H_Align.Left)
	testing.expect_value(t, deck.character_at(body.format, 25), deck.Character{})

	// Painting body sample onto a title (non-body) applies char + align, NOT bullets.
	w.format.selection = {active = true, id = headline_id(w, title.info.id), anchor = 0, caret = 5}
	before_title_text := string(title.text)
	testing.expect(t, painter_paste(w, PERSON))
	testing.expect_value(t, string(title.text), before_title_text)
	testing.expect_value(t, deck.character_at(title.format, 0).bits, deck.BOLD | deck.UNDERLINE)
	testing.expect_value(t, deck.alignment_at(title.format, 0), dagda.Label_H_Align.Right)
}

@(test)
test_format_painter_object_to_object_and_cross_kind :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	s := deck.slide_by_id(w.doc, w.selected)

	rect1, err1 := deck.insert_shape(w.doc, s.id, {
		kind = .Rectangle, rect = {1_000_000, 1_000_000, 2_000_000, 1_000_000},
		fill = deck.color_from_rgba({220, 40, 60, 255}), outline = deck.color_from_rgba({10, 20, 30, 255}), outline_width = 45_000, corner_radius = 180_000,
	}, PERSON)
	testing.expect_value(t, err1, deck.Error.None)
	rect2, err2 := deck.insert_shape(w.doc, s.id, {
		kind = .Rectangle, rect = {4_000_000, 1_000_000, 2_500_000, 1_200_000},
		fill = deck.color_from_rgba({20, 180, 90, 255}), outline = deck.color_from_rgba({200, 200, 200, 255}), outline_width = 12_700, corner_radius = 0,
	}, PERSON)
	testing.expect_value(t, err2, deck.Error.None)
	line1, err3 := deck.insert_shape(w.doc, s.id, {
		kind = .Line, rect = {1_000_000, 3_000_000, 2_000_000, 500_000},
		fill = deck.color_transparent(), outline = deck.color_from_rgba({90, 90, 90, 255}), outline_width = 19_050, line_ends = 12,
	}, PERSON)
	testing.expect_value(t, err3, deck.Error.None)
	ellipse1, err4 := deck.insert_shape(w.doc, s.id, {
		kind = .Ellipse, rect = {4_000_000, 3_000_000, 2_000_000, 1_000_000},
		fill = deck.color_from_rgba({80, 90, 200, 255}), outline = deck.color_from_rgba({10, 10, 10, 255}), outline_width = 12_700,
	}, PERSON)
	testing.expect_value(t, err4, deck.Error.None)
	box1, err5 := deck.insert_text_box(w.doc, s.id, {1_000_000, 4_500_000, 3_000_000, 800_000}, PERSON, nil, 18)
	testing.expect_value(t, err5, deck.Error.None)
	box2, err6 := deck.insert_text_box(w.doc, s.id, {5_000_000, 4_500_000, 3_000_000, 800_000}, PERSON, nil, 22)
	testing.expect_value(t, err6, deck.Error.None)
	testing.expect(t, deck.commit(w.doc, {box1, deck.text_box(s, box1).field.revision}, "Alpha", PERSON).changed)
	testing.expect(t, deck.commit(w.doc, {box2, deck.text_box(s, box2).field.revision}, "Beta text", PERSON).changed)
	testing.expect(t, deck.paint_format(w.doc, {box1, deck.text_box(s, box1).field.revision}, {
		start = 0, end = 5, apply_char = true,
		char_style = {bits = deck.ITALIC, size = 3000, ink = deck.ink_value({180, 50, 10, 255})},
		apply_align = true, align = .Center,
	}, PERSON, "DejaVu Sans").changed)
	_ = window_canvas(w)

	// 1. Rectangle -> Rectangle via Format Painter click: copies fill, outline, width, corner radius; keeps rect.
	select_frame(w, rect1)
	testing.expect(t, command_run(w, .Format_Painter, .Local))
	before_hist := deck.history_len(w.doc)
	testing.expect(t, window_pointer(w, {phase = .Press, has_target = true, target_id = rect2, point = {500, 200}, region = .Interior}))
	_ = window_pointer(w, {phase = .Release, has_target = true, target_id = rect2, point = {500, 200}, region = .Interior})
	testing.expect_value(t, w.painter.mode, Painter_Mode.Off)
	testing.expect_value(t, deck.history_len(w.doc), before_hist + 1)
	_, sh2, _ := deck.find_shape(w.doc, rect2)
	testing.expect_value(t, sh2.fill, deck.color_from_rgba({220, 40, 60, 255}))
	testing.expect_value(t, sh2.outline, deck.color_from_rgba({10, 20, 30, 255}))
	testing.expect_value(t, sh2.outline_width, i32(45_000))
	testing.expect_value(t, sh2.corner_radius, i32(180_000))
	testing.expect_value(t, sh2.rect, deck.Box_Rect{4_000_000, 1_000_000, 2_500_000, 1_200_000})
	// Undo reverses in one step.
	testing.expect(t, undo_for_author(w, PERSON))
	_, sh2, _ = deck.find_shape(w.doc, rect2)
	testing.expect_value(t, sh2.fill, deck.color_from_rgba({20, 180, 90, 255}))

	// 2. Line -> Ellipse copies outline and outline_width without clobbering Ellipse fill.
	select_frame(w, line1)
	testing.expect(t, painter_copy(w))
	select_frame(w, ellipse1)
	testing.expect(t, painter_paste(w, PERSON))
	_, el, _ := deck.find_shape(w.doc, ellipse1)
	testing.expect_value(t, el.fill, deck.color_from_rgba({80, 90, 200, 255}))
	testing.expect_value(t, el.outline, deck.color_from_rgba({90, 90, 90, 255}))
	testing.expect_value(t, el.outline_width, i32(19_050))

	// 3. Text box -> Text box (border click) copies whole text formatting in one undo step.
	select_frame(w, box1)
	testing.expect(t, command_run(w, .Format_Painter, .Local))
	_ = window_canvas(w)
	snap2, _ := box_snapshot(w, box2)
	b2_rect := box_bounds(w, snap2)
	border_pt := dagda.Point{b2_rect.x + 1, b2_rect.y + 1}
	before_hist = deck.history_len(w.doc)
	testing.expect(t, window_pointer(w, {phase = .Press, has_target = true, target_id = box2, point = border_pt, region = .Interior}))
	testing.expect_value(t, w.painter.mode, Painter_Mode.Off)
	testing.expect_value(t, deck.history_len(w.doc), before_hist + 1)
	b2_field := &deck.text_box(s, box2).field
	testing.expect_value(t, deck.character_at(b2_field.format, 0).bits, deck.ITALIC)
	testing.expect_value(t, deck.character_at(b2_field.format, 5).size, u16(3000))
	testing.expect_value(t, deck.font_name(&w.doc.fonts, deck.character_at(b2_field.format, 0).family), "DejaVu Sans")
	testing.expect_value(t, deck.alignment_at(b2_field.format, 0), dagda.Label_H_Align.Center)

	// 4. Cross-kind: Graphic shape (rect1, red fill) -> Text (box2): changes ink ONLY, keeps italic/size/family/align.
	select_frame(w, rect1)
	testing.expect(t, painter_copy(w))
	w.format.selection = {active = true, id = box2, anchor = 0, caret = 4}
	w.box.selected = 0
	testing.expect(t, painter_paste(w, PERSON))
	got_box2 := deck.character_at(b2_field.format, 0)
	testing.expect_value(t, got_box2.bits, deck.ITALIC)
	testing.expect_value(t, got_box2.size, u16(3000))
	testing.expect_value(t, got_box2.ink, deck.ink_value({220, 40, 60, 255}))
	testing.expect_value(t, deck.alignment_at(b2_field.format, 0), dagda.Label_H_Align.Center)

	// 5. Cross-kind: Text (box1, ink {180,50,10}) -> Rectangle (rect2 fill) and Line (line1 outline).
	select_frame(w, box1)
	testing.expect(t, painter_copy(w))
	select_frame(w, rect2)
	testing.expect(t, painter_paste(w, PERSON))
	_, sh2, _ = deck.find_shape(w.doc, rect2)
	testing.expect_value(t, sh2.fill, deck.color_from_rgba({180, 50, 10, 255}))
	select_frame(w, line1)
	testing.expect(t, painter_paste(w, PERSON))
	_, ln1, _ := deck.find_shape(w.doc, line1)
	testing.expect_value(t, ln1.outline, deck.color_from_rgba({180, 50, 10, 255}))
}

@(test)
test_format_painter_sticky_mode_escape_and_cross_slide :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	test_painter_clock_ms = 1000
	w.painter.clock = test_painter_clock

	order, _ := deck.slide_order(w.doc)
	s1 := order[0]
	s2 := order[1]
	r_src, _ := deck.insert_shape(w.doc, s1, {
		kind = .Rectangle, rect = {1_000_000, 1_000_000, 1_500_000, 1_000_000},
		fill = deck.color_from_rgba({12, 34, 56, 255}), outline = deck.color_from_rgba({78, 90, 12, 255}), outline_width = 30_000,
	}, PERSON)
	r_dst1, _ := deck.insert_shape(w.doc, s1, default_shape(.Rectangle, w.doc.theme), PERSON)
	r_dst2, _ := deck.insert_shape(w.doc, s2, default_shape(.Ellipse, w.doc.theme), PERSON)

	// Slow second activation (> 500ms) toggles Once -> Off.
	select_frame(w, r_src)
	testing.expect(t, command_run(w, .Format_Painter, .Local))
	testing.expect_value(t, w.painter.mode, Painter_Mode.Once)
	test_painter_clock_ms = 1600
	testing.expect(t, command_run(w, .Format_Painter, .Local))
	testing.expect_value(t, w.painter.mode, Painter_Mode.Off)

	// Quick double activation (<= 500ms) enters Sticky mode.
	select_frame(w, r_src)
	test_painter_clock_ms = 2000
	testing.expect(t, command_run(w, .Format_Painter, .Local))
	testing.expect_value(t, w.painter.mode, Painter_Mode.Once)
	test_painter_clock_ms = 2150
	testing.expect(t, command_run(w, .Format_Painter, .Local))
	testing.expect_value(t, w.painter.mode, Painter_Mode.Sticky)
	testing.expect_value(t, save_status(w), "Format Painter locked — click targets or press Esc")

	// Apply to r_dst1 on slide 1: stays Sticky.
	testing.expect(t, window_pointer(w, {phase = .Press, has_target = true, target_id = r_dst1, point = {500, 200}, region = .Interior}))
	_ = window_pointer(w, {phase = .Release, has_target = true, target_id = r_dst1, point = {500, 200}, region = .Interior})
	testing.expect_value(t, w.painter.mode, Painter_Mode.Sticky)
	_, d1, _ := deck.find_shape(w.doc, r_dst1)
	testing.expect_value(t, d1.fill, deck.color_from_rgba({12, 34, 56, 255}))

	// Switch to slide 2 via thumbnail click: stays Sticky, then paint r_dst2!
	_ = window_canvas(w)
	s2_title := deck.title_field(deck.slide_by_id(w.doc, s2)).info.id
	testing.expect(t, window_pointer(w, {phase = .Press, has_target = true, target_id = s2_title, point = {40, 180}, region = .Interior}))
	testing.expect_value(t, w.selected, s2)
	testing.expect_value(t, w.painter.mode, Painter_Mode.Sticky)
	testing.expect(t, window_pointer(w, {phase = .Press, has_target = true, target_id = r_dst2, point = {500, 200}, region = .Interior}))
	_ = window_pointer(w, {phase = .Release, has_target = true, target_id = r_dst2, point = {500, 200}, region = .Interior})
	testing.expect_value(t, w.painter.mode, Painter_Mode.Sticky)
	_, d2, _ := deck.find_shape(w.doc, r_dst2)
	testing.expect_value(t, d2.fill, deck.color_from_rgba({12, 34, 56, 255}))

	// Escape turns off Sticky mode.
	testing.expect(t, navigation_key(w, .Escape, {}, false, .Local))
	testing.expect_value(t, w.painter.mode, Painter_Mode.Off)
	testing.expect_value(t, painter_toggle_state(w), dagda.Toggle_State.Off)
}

@(test)
test_format_painter_shortcuts_driver_and_multi_select :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	s := deck.slide_by_id(w.doc, w.selected)

	r_src, _ := deck.insert_shape(w.doc, s.id, {
		kind = .Rectangle, rect = {1_000_000, 1_000_000, 1_500_000, 1_000_000},
		fill = deck.color_from_rgba({5, 160, 120, 255}), outline = deck.color_from_rgba({30, 30, 30, 255}), outline_width = 25_000,
	}, PERSON)
	r_a, _ := deck.insert_shape(w.doc, s.id, default_shape(.Rectangle, w.doc.theme), PERSON)
	r_b, _ := deck.insert_shape(w.doc, s.id, default_shape(.Ellipse, w.doc.theme), PERSON)

	// Driver invokes edit.copy_format and edit.paste_format on multi-selection in one undo step.
	select_frame(w, r_src)
	testing.expect(t, keyboard_action(w, {name = "edit.copy_format", origin = .Driver}))
	testing.expect(t, w.painter.sample.valid)

	w.box.selected = r_a
	w.box.multi.ids[0], w.box.multi.ids[1] = r_a, r_b
	w.box.multi.count = 2
	before_hist := deck.history_len(w.doc)
	testing.expect(t, keyboard_action(w, {name = "edit.paste_format", origin = .Driver}))
	testing.expect_value(t, deck.history_len(w.doc), before_hist + 1)
	_, sa, _ := deck.find_shape(w.doc, r_a)
	_, sb, _ := deck.find_shape(w.doc, r_b)
	testing.expect_value(t, sa.fill, deck.color_from_rgba({5, 160, 120, 255}))
	testing.expect_value(t, sb.fill, deck.color_from_rgba({5, 160, 120, 255}))

	// One undo reverts both objects.
	testing.expect(t, undo_for_author(w, AGENT))
	_, sa, _ = deck.find_shape(w.doc, r_a)
	_, sb, _ = deck.find_shape(w.doc, r_b)
	testing.expect(t, sa.fill != deck.color_from_rgba({5, 160, 120, 255}))
	testing.expect(t, sb.fill != deck.color_from_rgba({5, 160, 120, 255}))
}

@(test)
test_format_painter_pointer_shape :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	w.notes_shown = true
	s := deck.slide_by_id(w.doc, w.selected)
	rect_id, rerr := deck.insert_shape(w.doc, s.id, default_shape(.Rectangle, w.doc.theme), PERSON)
	testing.expect_value(t, rerr, deck.Error.None)
	box_id, berr := deck.insert_text_box(w.doc, s.id, {1_000_000, 3_000_000, 2_000_000, 800_000}, PERSON)
	testing.expect_value(t, berr, deck.Error.None)
	_ = window_canvas(w)

	headline := headline_id(w, deck.title_field(s).info.id)
	body := deck.body_field(s).info.id
	notes := s.notes.info.id
	thumb := deck.title_field(s).info.id
	tb_btn := w.toolbar_ids[toolbar_cmd_index(.Format_Painter)]

	// Off: normal pointer shapes.
	testing.expect_value(t, box_pointer_shape(w, {has_target = true, target_id = w.slide_id}), sdlhost.Pointer_Shape.Auto)
	testing.expect_value(t, box_pointer_shape(w, {has_target = true, target_id = rect_id, region = .Interior}), sdlhost.Pointer_Shape.Move)
	testing.expect_value(t, box_pointer_shape(w, {has_target = true, target_id = headline, region = .Interior}), sdlhost.Pointer_Shape.Auto)
	testing.expect_value(t, box_pointer_shape(w, {has_target = true, target_id = notes, region = .Interior}), sdlhost.Pointer_Shape.Auto)

	// Arm Format Painter (Once): tool cursor over slide canvas, normal cursors elsewhere.
	select_frame(w, rect_id)
	testing.expect(t, command_run(w, .Format_Painter, .Local))
	testing.expect_value(t, w.painter.mode, Painter_Mode.Once)

	for canvas_id in ([?]dagda.Object_Id{w.slide_id, headline, body, rect_id, box_id, w.chrome.slide_border_id}) {
		testing.expect_value(t, box_pointer_shape(w, {has_target = true, target_id = canvas_id, region = .Interior}), PAINTER_CURSOR)
	}
	for non_canvas_id in ([?]dagda.Object_Id{notes, thumb, tb_btn, w.save_status_id, w.zoom.vthumb_id}) {
		testing.expect_value(t, box_pointer_shape(w, {has_target = true, target_id = non_canvas_id, region = .Interior}), sdlhost.Pointer_Shape.Auto)
	}
	testing.expect_value(t, box_pointer_shape(w, {has_target = false}), sdlhost.Pointer_Shape.Auto)
	testing.expect_value(t, box_pointer_shape(w, {has_target = true, target_id = w.chrome.rail_divider_id}), sdlhost.Pointer_Shape.Resize_EW)
	testing.expect_value(t, box_pointer_shape(w, {has_target = true, target_id = w.chrome.notes_divider_id}), sdlhost.Pointer_Shape.Resize_NS)
	testing.expect_value(t, box_pointer_shape(w, {has_target = true, target_id = w.selection_pane.divider_id}), sdlhost.Pointer_Shape.Resize_EW)

	// Sticky mode keeps the tool cursor over the slide canvas.
	w.painter.mode = .Sticky
	testing.expect_value(t, box_pointer_shape(w, {has_target = true, target_id = w.slide_id}), PAINTER_CURSOR)
	testing.expect_value(t, box_pointer_shape(w, {has_target = true, target_id = rect_id, region = .Interior}), PAINTER_CURSOR)

	// Cancelling Format Painter restores normal cursors.
	painter_cancel(w)
	testing.expect_value(t, box_pointer_shape(w, {has_target = true, target_id = w.slide_id}), sdlhost.Pointer_Shape.Auto)
	testing.expect_value(t, box_pointer_shape(w, {has_target = true, target_id = rect_id, region = .Interior}), sdlhost.Pointer_Shape.Move)
}
