package deck_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"

// layout_of_kind is the new deck's built-in layout of this kind.
layout_of_kind :: proc(d: ^deck.Deck, kind: deck.Layout_Kind) -> deck.Layout_Id {
	for &m in d.masters {
		for &l in m.layouts {
			if l.kind == kind { return l.id }
		}
	}
	return 0
}

type_text :: proc(t: ^testing.T, d: ^deck.Deck, s: ^deck.Slide, f: ^deck.Field, text: string) {
	res := deck.commit(d, deck.target_of(deck.field_snapshot(s, f)), text, PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
}

@(test)
test_a_new_deck_offers_seven_layouts :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"A", "B"}), deck.Error.None)
	defer deck.destroy(&d)
	testing.expect_value(t, len(d.masters[0].layouts), 7)
	for kind in ([?]deck.Layout_Kind{.Title_and_Content, .Title_Slide, .Section_Header, .Blank, .Title_Only, .Two_Content, .Comparison}) {
		testing.expectf(t, layout_of_kind(&d, kind) != 0, "no %v layout", kind)
	}
}

@(test)
test_a_slide_added_with_a_layout_gets_each_placeholder :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"A", "B"}), deck.Error.None)
	defer deck.destroy(&d)
	added, err := deck.add_slide_layout(&d, "Compare", PERSON, layout_of_kind(&d, .Comparison))
	testing.expect_value(t, err, deck.Error.None)
	s := deck.slide_by_id(&d, added.slide)
	// Title, Body 1 (the primary body), Object 2, Body 3 and Object 4.
	testing.expect_value(t, len(s.placeholders), 5)
	testing.expect_value(t, deck.slide_placeholder_count(s), 5)
	testing.expect_value(t, deck.body_ph(s).kind, deck.Placeholder_Type.Body)
	testing.expect_value(t, deck.body_ph(s).index, u32(1))
	m, l := deck.slide_master_layout(&d, s)
	for &ph in deck.extra_placeholders(s) {
		testing.expect(t, ph.present && !ph.has_rect && len(ph.field.text) == 0)
		testing.expect_value(t, ph.field.rect, deck.layout_placeholder_rect(m, l, ph.kind, ph.index))
		testing.expect(t, deck.layer_index(s, ph.field.info.id) >= 0)
	}
	// One undo step takes the slide away.
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect(t, deck.slide_by_id(&d, added.slide) == nil)
}

@(test)
test_switching_layout_keeps_content_and_undoes :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"A", "B"}), deck.Error.None)
	defer deck.destroy(&d)
	order, _ := deck.slide_order(&d)
	s := deck.slide_by_id(&d, order[0])
	type_text(t, &d, s, deck.body_field(s), "Left column")
	before_layers := deck.layer_count(s)
	first_layout := s.layout_id

	// To Two Content: the body becomes the left column and an empty right
	// column arrives.
	two := layout_of_kind(&d, .Two_Content)
	res := deck.apply_layout_id(&d, s.id, two, PERSON)
	testing.expect(t, res.changed)
	testing.expect_value(t, s.layout_id, two)
	testing.expect_value(t, len(deck.extra_placeholders(s)), 1)
	right := &deck.extra_placeholders(s)[0]
	right_id := right.field.info.id
	testing.expect_value(t, right.kind, deck.Placeholder_Type.Body)
	testing.expect_value(t, right.index, u32(2))
	testing.expect_value(t, string(deck.body_field(s).text), "Left column")
	m, l := deck.slide_master_layout(&d, s)
	testing.expect_value(t, deck.body_field(s).rect, deck.layout_placeholder_rect(m, l, .Body, 1))
	testing.expect_value(t, deck.layer_count(s), before_layers + 1)

	// The new placeholder edits and undoes like the body.
	type_text(t, &d, s, &right.field, "Right column")
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, len(deck.extra_placeholders(s)[0].field.text), 0)
	testing.expect_value(t, deck.redo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, string(deck.extra_placeholders(s)[0].field.text), "Right column")

	// Two Content to Title Only: both columns hold text, so both stay where
	// they are, now with their own rectangles.
	left_rect := deck.body_field(s).rect
	only := layout_of_kind(&d, .Title_Only)
	testing.expect(t, deck.apply_layout_id(&d, s.id, only, PERSON).changed)
	testing.expect_value(t, len(deck.extra_placeholders(s)), 1)
	testing.expect(t, deck.body_ph(s).has_rect && deck.body_ph(s).present)
	testing.expect_value(t, deck.body_field(s).rect, left_rect)
	testing.expect_value(t, string(deck.extra_placeholders(s)[0].field.text), "Right column")

	// Undo goes back to Two Content and then to the first layout, which
	// takes the empty right column away again.
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, s.layout_id, two)
	testing.expect(t, !deck.body_ph(s).has_rect)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, s.layout_id, first_layout)
	testing.expect_value(t, len(deck.extra_placeholders(s)), 0)
	testing.expect_value(t, deck.layer_count(s), before_layers)
	// Redo brings the same placeholder back.
	testing.expect_value(t, deck.redo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, len(deck.extra_placeholders(s)), 1)
	testing.expect_value(t, deck.extra_placeholders(s)[0].field.info.id, right_id)
}

@(test)
test_switching_away_drops_only_empty_placeholders :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"A", "B"}), deck.Error.None)
	defer deck.destroy(&d)
	added, err := deck.add_slide_layout(&d, "Compare", PERSON, layout_of_kind(&d, .Comparison))
	testing.expect_value(t, err, deck.Error.None)
	s := deck.slide_by_id(&d, added.slide)
	// Fill Object 4 only.
	object4: ^deck.Slide_Placeholder
	for &ph in deck.extra_placeholders(s) {
		if ph.kind == .Object && ph.index == 4 { object4 = &ph }
	}
	testing.expect(t, object4 != nil)
	type_text(t, &d, s, &object4.field, "Kept")
	// Comparison to Two Content: Body 1 and Body 2 are the layout's;
	// Object 4 has text and takes Body 2's place, the empty ones go.
	testing.expect(t, deck.apply_layout_id(&d, s.id, layout_of_kind(&d, .Two_Content), PERSON).changed)
	testing.expect_value(t, len(deck.extra_placeholders(s)), 1)
	kept := &deck.extra_placeholders(s)[0]
	testing.expect_value(t, string(kept.field.text), "Kept")
	testing.expect_value(t, kept.kind, deck.Placeholder_Type.Body)
	testing.expect_value(t, kept.index, u32(2))
	testing.expect(t, !kept.has_rect)
}

@(test)
test_reset_slide_clears_overrides :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"A", "B"}), deck.Error.None)
	defer deck.destroy(&d)
	added, err := deck.add_slide_layout(&d, "Two", PERSON, layout_of_kind(&d, .Two_Content))
	testing.expect_value(t, err, deck.Error.None)
	s := deck.slide_by_id(&d, added.slide)
	right := &deck.extra_placeholders(s)[0]
	home := right.field.rect
	moved := home
	moved.x -= 100_000
	moved.y += 50_000
	res := deck.set_box_rect(&d, {id = right.field.info.id, base_revision = right.field.revision}, moved, PERSON)
	testing.expect(t, res.changed)
	testing.expect(t, right.has_rect)
	testing.expect(t, deck.reset_slide(&d, s.id, PERSON).changed)
	testing.expect(t, !right.has_rect)
	testing.expect_value(t, right.field.rect, home)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, right.field.rect, moved)
	// Resetting a slide that already matches its layout changes nothing.
	testing.expect_value(t, deck.redo(&d, PERSON).err, deck.Error.None)
	testing.expect(t, !deck.reset_slide(&d, s.id, PERSON).changed)
}

@(test)
test_placeholders_survive_save_and_load :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"A", "B"}), deck.Error.None)
	defer deck.destroy(&d)
	added, err := deck.add_slide_layout(&d, "Two", PERSON, layout_of_kind(&d, .Two_Content))
	testing.expect_value(t, err, deck.Error.None)
	s := deck.slide_by_id(&d, added.slide)
	type_text(t, &d, s, deck.body_field(s), "Left")
	type_text(t, &d, s, &deck.extra_placeholders(s)[0].field, "Right")
	right_id := deck.extra_placeholders(s)[0].field.info.id

	data, serr := deck.save(&d)
	testing.expect_value(t, serr, deck.Codec_Error.None)
	defer delete(data)
	e: deck.Deck
	testing.expect_value(t, deck.load(&e, data), deck.Codec_Error.None)
	defer deck.destroy(&e)
	r := deck.slide_by_id(&e, added.slide)
	testing.expect(t, r != nil)
	testing.expect_value(t, string(deck.body_field(r).text), "Left")
	testing.expect_value(t, len(deck.extra_placeholders(r)), 1)
	ph := &deck.extra_placeholders(r)[0]
	testing.expect_value(t, ph.field.info.id, right_id)
	testing.expect_value(t, string(ph.field.text), "Right")
	testing.expect_value(t, ph.kind, deck.Placeholder_Type.Body)
	testing.expect_value(t, ph.index, u32(2))
	_, f := deck.field_by_id(&e, right_id)
	testing.expect(t, f == &ph.field)
	again, aerr := deck.save(&e)
	testing.expect_value(t, aerr, deck.Codec_Error.None)
	defer delete(again)
	testing.expect_value(t, string(again), string(data))
}

@(test)
test_free_text_walks_boxes_then_placeholders :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"A", "B"}), deck.Error.None)
	defer deck.destroy(&d)
	added, err := deck.add_slide_layout(&d, "Two", PERSON, layout_of_kind(&d, .Two_Content))
	testing.expect_value(t, err, deck.Error.None)
	s := deck.slide_by_id(&d, added.slide)
	box, berr := deck.insert_text_box(&d, s.id, deck.DEFAULT_BODY_RECT, PERSON)
	testing.expect_value(t, berr, deck.Error.None)
	ids: [4]dagda.Object_Id
	n := 0
	it := 0
	for ft in deck.next_free_text(&d, s, &it) {
		ids[n] = ft.field.info.id
		n += 1
		testing.expect(t, ft.default_size != 0)
	}
	testing.expect_value(t, n, 2)
	testing.expect_value(t, ids[0], box)
	testing.expect_value(t, ids[1], deck.extra_placeholders(s)[0].field.info.id)
	testing.expect(t, deck.is_free_text(s, ids[1]))
	testing.expect(t, !deck.is_free_text(s, deck.body_field(s).info.id))
}
