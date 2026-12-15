package deck_test

import "core:slice"
import "core:strings"
import "core:testing"
import "dagda:dagda"
import deck "../../deck"

// Slide size (#23): 16:9 and 4:3 per deck, one undo step, and the rules
// for how what is on the slides adapts (deck/slide_size.odin).

@(private = "file")
saved :: proc(d: ^deck.Deck) -> []u8 {
	data, err := deck.save(d, context.temp_allocator)
	assert(err == .None)
	return slice.clone(data, context.temp_allocator)
}

@(private = "file")
Size_Fixture :: struct {
	d:       deck.Deck,
	s:       ^deck.Slide,
	box:     dagda.Object_Id,
	shape:   dagda.Object_Id,
	picture: dagda.Object_Id,
	locked:  dagda.Object_Id,
}

@(private = "file")
size_fixture :: proc(t: ^testing.T, f: ^Size_Fixture) {
	deck.stack_text_measure = nil
	testing.expect_value(t, deck.init(&f.d, {"Title", "Next"}), deck.Error.None)
	f.s = deck.slide_by_id(&f.d, f.d.order[1])
	err: deck.Error
	f.box, err = deck.insert_text_box(&f.d, f.s.id, {8_000_000, 1_000_000, 4_000_000, 1_000_000}, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	f.shape, err = deck.insert_shape(&f.d, f.s.id, {kind = .Ellipse, rect = {0, 2_000_000, 2_000_000, 2_000_000}, fill = deck.color_from_rgba({200, 40, 40, 255})}, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	f.picture, err = deck.insert_shape(&f.d, f.s.id, {kind = .Picture, rect = {0, 0, deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU}}, PERSON, #load("../fixtures/shape-tile.png", []u8))
	testing.expect_value(t, err, deck.Error.None)
	f.locked, err = deck.insert_shape(&f.d, f.s.id, {kind = .Rectangle, rect = {10_000_000, 5_000_000, 2_000_000, 1_000_000}, fill = deck.color_from_rgba({0, 0, 200, 255})}, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	testing.expect_value(t, deck.set_locked(&f.d, f.s.id, {f.locked}, true, PERSON).err, deck.Error.None)
	_, gres := deck.add_guide(&f.d, .Vertical, deck.SLIDE_WIDTH_EMU / 2, PERSON)
	testing.expect_value(t, gres.err, deck.Error.None)
	_, gres = deck.add_guide(&f.d, .Horizontal, 1_000_000, PERSON)
	testing.expect_value(t, gres.err, deck.Error.None)
}

@(private = "file")
rect_of :: proc(d: ^deck.Deck, s: ^deck.Slide, id: dagda.Object_Id) -> deck.Box_Rect {
	r, _ := deck.object_rect(d, s, id)
	return r
}

@(test)
slide_size_change_is_one_undo_step_byte_for_byte :: proc(t: ^testing.T) {
	f: Size_Fixture
	size_fixture(t, &f)
	defer deck.destroy(&f.d)
	before := saved(&f.d)
	steps := deck.undo_steps(&f.d)
	testing.expect_value(t, deck.slide_size_preset(&f.d), deck.Slide_Size_Preset.Wide)

	res := deck.set_slide_size_preset(&f.d, .Standard, PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, res.changed)
	testing.expect_value(t, deck.slide_size_preset(&f.d), deck.Slide_Size_Preset.Standard)
	testing.expect_value(t, f.d.slide_width, deck.SLIDE_4_3_WIDTH_EMU)
	testing.expect_value(t, f.d.slide_height, deck.SLIDE_4_3_HEIGHT_EMU)
	testing.expect_value(t, deck.undo_steps(&f.d), steps + 1)
	after := saved(&f.d)
	testing.expect(t, deck.deck_fits(&f.d, deck.SLIDE_4_3_WIDTH_EMU, deck.SLIDE_4_3_HEIGHT_EMU))

	// The saved 4:3 deck reads back as 4:3 with the same bytes.
	e: deck.Deck
	testing.expect_value(t, deck.load(&e, after), deck.Codec_Error.None)
	testing.expect_value(t, e.slide_width, deck.SLIDE_4_3_WIDTH_EMU)
	testing.expect(t, slice.equal(saved(&e), after))
	deck.destroy(&e)

	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.slide_size_preset(&f.d), deck.Slide_Size_Preset.Wide)
	testing.expect_value(t, deck.undo_steps(&f.d), steps)
	testing.expect(t, slice.equal(saved(&f.d), before))
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.None)
	testing.expect(t, slice.equal(saved(&f.d), after))
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect(t, slice.equal(saved(&f.d), before))
}

@(test)
slide_size_adaptation_rules :: proc(t: ^testing.T) {
	f: Size_Fixture
	size_fixture(t, &f)
	defer deck.destroy(&f.d)
	m := &f.d.masters[0]
	master_title := m.placeholders[0].rect
	picture_before := rect_of(&f.d, f.s, f.picture)
	testing.expect_value(t, deck.set_slide_size_preset(&f.d, .Standard, PERSON).err, deck.Error.None)
	s := deck.slide_by_id(&f.d, f.s.id)

	// Text containers stretch across: x and width by 0.75, height kept.
	testing.expect_value(t, rect_of(&f.d, s, f.box), deck.Box_Rect{6_000_000, 1_000_000, 3_000_000, 1_000_000})
	narrow := deck.Size_Map{from = {deck.SLIDE_WIDTH_EMU, deck.SLIDE_HEIGHT_EMU}, to = {deck.SLIDE_4_3_WIDTH_EMU, deck.SLIDE_4_3_HEIGHT_EMU}}
	mt := f.d.masters[0].placeholders[0].rect
	testing.expect_value(t, mt, deck.size_map_text(narrow, master_title))
	testing.expect(t, abs(mt.x - master_title.x * 3 / 4) <= 1 && abs(mt.width - master_title.width * 3 / 4) <= 1)
	testing.expect_value(t, mt.y, master_title.y)
	testing.expect_value(t, mt.height, master_title.height)
	// A slide placeholder without its own rectangle follows its layout.
	title := deck.title_ph(s)
	testing.expect(t, !title.has_rect)
	testing.expect_value(t, title.field.rect, deck.resolve_slide_placeholder_rect(&f.d, s, title))

	// Shapes and pictures keep their proportions: scaled by 0.75 about a
	// centre that moves across by 0.75.
	testing.expect_value(t, rect_of(&f.d, s, f.shape), deck.Box_Rect{0, 2_250_000, 1_500_000, 1_500_000})
	testing.expect_value(t, rect_of(&f.d, s, f.picture), deck.size_map_shape(narrow, picture_before))
	// Locked objects follow the slide too.
	testing.expect_value(t, rect_of(&f.d, s, f.locked), deck.Box_Rect{7_500_000, 5_125_000, 1_500_000, 750_000})
	testing.expect(t, deck.object_locked(&f.d, f.locked))
	// Guides keep their fraction of the slide.
	testing.expect_value(t, f.d.guides[0], deck.Guide{.Vertical, deck.SLIDE_4_3_WIDTH_EMU / 2})
	testing.expect_value(t, f.d.guides[1], deck.Guide{.Horizontal, 1_000_000})

	// Back to 16:9: text containers stretch back exactly; shapes keep
	// their size (nothing grows) and move with the slide.
	testing.expect_value(t, deck.set_slide_size_preset(&f.d, .Wide, PERSON).err, deck.Error.None)
	s = deck.slide_by_id(&f.d, f.s.id)
	testing.expect_value(t, rect_of(&f.d, s, f.box), deck.Box_Rect{8_000_000, 1_000_000, 4_000_000, 1_000_000})
	back := f.d.masters[0].placeholders[0].rect
	testing.expect(t, abs(back.x - master_title.x) <= 1 && abs(back.width - master_title.width) <= 1)
	testing.expect_value(t, rect_of(&f.d, s, f.shape), deck.Box_Rect{250_000, 2_250_000, 1_500_000, 1_500_000})
	testing.expect_value(t, f.d.guides[0], deck.Guide{.Vertical, deck.SLIDE_WIDTH_EMU / 2})
	// Two changes, two steps.
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.slide_size_preset(&f.d), deck.Slide_Size_Preset.Standard)
}

@(test)
slide_size_groups_keep_their_arrangement :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Next"}), deck.Error.None)
	defer deck.destroy(&d)
	sid := d.order[1]
	a, _ := deck.insert_shape(&d, sid, {kind = .Rectangle, rect = {4_000_000, 1_000_000, 1_000_000, 1_000_000}}, PERSON)
	b, _ := deck.insert_text_box(&d, sid, {6_000_000, 3_000_000, 2_000_000, 1_000_000}, PERSON)
	g, res := deck.group_objects(&d, sid, {a, b}, PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	before := saved(&d)
	testing.expect_value(t, deck.set_slide_size_preset(&d, .Standard, PERSON).err, deck.Error.None)
	s := deck.slide_by_id(&d, sid)
	// Bounds {4M, 1M, 4M, 3M} scale by 0.75 about their centre (6M, 2.5M),
	// which moves to (4.5M, 2.5M): {3M, 1.375M, 3M, 2.25M}.
	testing.expect_value(t, rect_of(&d, s, g), deck.Box_Rect{3_000_000, 1_375_000, 3_000_000, 2_250_000})
	// The text box is scaled with the group, not stretched on its own.
	testing.expect_value(t, rect_of(&d, s, b), deck.Box_Rect{4_500_000, 2_875_000, 1_500_000, 750_000})
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect(t, slice.equal(saved(&d), before))
}

@(test)
slide_size_stacks_scale_frame_and_spacing :: proc(t: ^testing.T) {
	d: deck.Deck
	deck.stack_text_measure = nil
	testing.expect_value(t, deck.init(&d, {"Title", "Next"}), deck.Error.None)
	defer deck.destroy(&d)
	sid := d.order[0]
	ids: [2]dagda.Object_Id
	ids[0], _ = deck.insert_shape(&d, sid, {kind = .Rectangle, rect = {1_000_000, 3_000_000, 2_000_000, 1_000_000}}, PERSON)
	ids[1], _ = deck.insert_shape(&d, sid, {kind = .Rectangle, rect = {4_000_000, 3_000_000, 2_000_000, 1_000_000}}, PERSON)
	g, res := deck.group_objects(&d, sid, ids[:], PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	s := deck.slide_by_id(&d, sid)
	_, rev := deck.object_revision(&d, g)
	testing.expect_value(t, deck.set_stack(&d, {id = g, base_revision = rev}, {direction = .Row, gap = 400_000, padding = 200_000, hug_width = true, hug_height = true}, PERSON).err, deck.Error.None)
	before := saved(&d)
	testing.expect_value(t, deck.set_slide_size_preset(&d, .Standard, PERSON).err, deck.Error.None)
	s = deck.slide_by_id(&d, sid)
	st := deck.stack_of(s, g)
	testing.expect(t, st != nil)
	testing.expect_value(t, st.gap, i32(300_000))
	testing.expect_value(t, st.padding, i32(150_000))
	r0, r1 := rect_of(&d, s, ids[0]), rect_of(&d, s, ids[1])
	testing.expect_value(t, r0.width, i32(1_500_000))
	testing.expect_value(t, r1.x, r0.x + r0.width + 300_000)
	testing.expect(t, deck.deck_fits(&d, deck.SLIDE_4_3_WIDTH_EMU, deck.SLIDE_4_3_HEIGHT_EMU))
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect(t, slice.equal(saved(&d), before))
}

@(test)
slide_size_refuses_bad_sizes_and_same_size :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Next"}), deck.Error.None)
	defer deck.destroy(&d)
	steps := deck.undo_steps(&d)
	testing.expect_value(t, deck.set_slide_size(&d, 0, 6_858_000, PERSON).err, deck.Error.Invalid_Position)
	testing.expect_value(t, deck.set_slide_size(&d, deck.MAX_SLIDE_DIM_EMU + 1, 6_858_000, PERSON).err, deck.Error.Invalid_Position)
	testing.expect_value(t, deck.set_slide_size_preset(&d, .Custom, PERSON).err, deck.Error.Invalid_Position)
	same := deck.set_slide_size_preset(&d, .Wide, PERSON)
	testing.expect_value(t, same.err, deck.Error.None)
	testing.expect(t, !same.changed)
	// A check alone changes nothing.
	testing.expect_value(t, deck.set_slide_size_preset(&d, .Standard, PERSON, apply = false).err, deck.Error.None)
	testing.expect_value(t, deck.slide_size_preset(&d), deck.Slide_Size_Preset.Wide)
	testing.expect_value(t, deck.undo_steps(&d), steps)
	// A 16:9 deck saves no SLSZ section; a 4:3 one does.
	testing.expect(t, !strings.contains(string(saved(&d)), "SLSZ"))
	testing.expect_value(t, deck.set_slide_size_preset(&d, .Standard, PERSON).err, deck.Error.None)
	testing.expect(t, strings.contains(string(saved(&d)), "SLSZ"))
}

@(test)
slide_size_another_authors_undo_waits :: proc(t: ^testing.T) {
	// The size change is the person's; the peer's earlier move of the same
	// box cannot be undone while the box sits where the size change put it.
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Next"}), deck.Error.None)
	defer deck.destroy(&d)
	sid := d.order[1]
	box, _ := deck.insert_text_box(&d, sid, {1_000_000, 1_000_000, 2_000_000, 1_000_000}, PEER)
	snap, _ := deck.text_snapshot(&d, box)
	testing.expect_value(t, deck.set_box_rect(&d, deck.target_of(snap), {11_000_000, 1_000_000, 1_000_000, 1_000_000}, PEER).err, deck.Error.None)
	testing.expect_value(t, deck.set_slide_size_preset(&d, .Standard, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, PEER).err, deck.Error.Undo_Conflict)
	testing.expect(t, deck.deck_fits(&d, deck.SLIDE_4_3_WIDTH_EMU, deck.SLIDE_4_3_HEIGHT_EMU))
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, PEER).err, deck.Error.None)
}

@(test)
slide_size_taller_than_16_9_round_trips :: proc(t: ^testing.T) {
	// A custom size taller than 16:9, as a .pptx may bring: objects below
	// the 16:9 bottom edge save and load.
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Next"}), deck.Error.None)
	defer deck.destroy(&d)
	testing.expect(t, deck.set_slide_size(&d, 10_692_000, 7_560_000, PERSON).changed)
	order, _ := deck.slide_order(&d)
	low, err := deck.insert_shape(&d, order[0], {kind = .Rectangle, rect = {9_000_000, 7_000_000, 1_000_000, 500_000}}, PERSON)
	testing.expect_value(t, err, deck.Error.None)
	data := saved(&d)
	e: deck.Deck
	testing.expect_value(t, deck.load(&e, data), deck.Codec_Error.None)
	defer deck.destroy(&e)
	w, h := deck.slide_dimensions(&e)
	testing.expect_value(t, w, 10_692_000)
	testing.expect_value(t, h, 7_560_000)
	_, sh, _ := deck.find_shape(&e, low)
	testing.expect(t, sh != nil)
	if sh != nil do testing.expect_value(t, sh.rect, deck.Box_Rect{9_000_000, 7_000_000, 1_000_000, 500_000})
	testing.expect(t, slice.equal(saved(&e), data))
}
