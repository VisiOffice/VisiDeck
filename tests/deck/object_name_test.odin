package deck_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"

@(test)
rename_is_one_undo_step_per_author :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Next"}), deck.Error.None)
	defer deck.destroy(&d)
	s := deck.slide_by_id(&d, d.order[0])
	shape, se := deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = {100_000, 100_000, 1_000_000, 500_000}, fill = deck.color_from_rgba({1, 2, 3, 255}), outline = deck.color_transparent()}, PERSON)
	testing.expect_value(t, se, deck.Error.None)
	testing.expect_value(t, deck.object_name(s, shape), "")

	before := deck.history_len(&d)
	_, rev := deck.object_revision(&d, shape)
	res := deck.set_object_name(&d, {shape, rev}, "  Logo backdrop  ", PERSON)
	testing.expect(t, res.changed)
	testing.expect_value(t, deck.object_name(s, shape), "Logo backdrop")
	testing.expect_value(t, deck.history_len(&d), before + 1)

	// The old revision is stale now; the same name again records nothing.
	testing.expect_value(t, deck.set_object_name(&d, {shape, rev}, "Other", PERSON).err, deck.Error.Stale_Revision)
	_, rev = deck.object_revision(&d, shape)
	testing.expect(t, !deck.set_object_name(&d, {shape, rev}, "Logo backdrop", PERSON).changed)
	testing.expect_value(t, deck.history_len(&d), before + 1)

	// Control characters and over-long names are refused.
	testing.expect_value(t, deck.set_object_name(&d, {shape, rev}, "a\tb", PERSON).err, deck.Error.Invalid_Text)
	long: [deck.MAX_NAME_BYTES + 1]u8
	for &c in long { c = 'x' }
	testing.expect_value(t, deck.set_object_name(&d, {shape, rev}, string(long[:]), PERSON).err, deck.Error.Invalid_Text)

	// Another author's rename does not join the person's undo.
	title := deck.title_field(s).info.id
	testing.expect(t, deck.set_object_name(&d, {title, deck.title_field(s).revision}, "Headline", PEER).changed)
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.object_name(s, shape), "")
	testing.expect_value(t, deck.object_name(s, title), "Headline")
	testing.expect_value(t, deck.redo(&d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.object_name(s, shape), "Logo backdrop")

	// An empty name clears the stored one.
	_, rev = deck.object_revision(&d, shape)
	testing.expect(t, deck.set_object_name(&d, {shape, rev}, "   ", PERSON).changed)
	testing.expect_value(t, deck.object_name(s, shape), "")

	// Speaker notes have no name.
	testing.expect_value(t, deck.set_object_name(&d, {s.notes.info.id, s.notes.revision}, "Notes", PERSON).err, deck.Error.Unknown_Object)
}

@(test)
hide_show_and_show_all_are_single_undo_steps :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Next"}), deck.Error.None)
	defer deck.destroy(&d)
	s := deck.slide_by_id(&d, d.order[0])
	box, e := deck.insert_text_box(&d, s.id, deck.DEFAULT_BODY_RECT, PERSON)
	testing.expect_value(t, e, deck.Error.None)
	shape, se := deck.insert_shape(&d, s.id, {kind = .Ellipse, rect = {100_000, 100_000, 1_000_000, 500_000}, fill = deck.color_from_rgba({1, 2, 3, 255}), outline = deck.color_transparent()}, PERSON)
	testing.expect_value(t, se, deck.Error.None)
	title := deck.title_field(s).info.id

	before := deck.history_len(&d)
	_, rev := deck.object_revision(&d, shape)
	testing.expect(t, deck.set_object_hidden(&d, {shape, rev}, true, PERSON).changed)
	testing.expect(t, deck.object_hidden(s, shape))
	// Hidden objects stay in the layer order and the list, but are not shown.
	testing.expect(t, deck.layer_index(s, shape) >= 0)
	testing.expect(t, deck.layer_visible(s, shape))
	testing.expect(t, !deck.layer_shown(s, shape))
	testing.expect_value(t, deck.history_len(&d), before + 1)

	// Hide All hides the rest in one step; Show All shows all in one step.
	testing.expect(t, deck.set_all_hidden(&d, s.id, true, PERSON).changed)
	testing.expect_value(t, deck.history_len(&d), before + 2)
	for id in ([3]dagda.Object_Id{title, box, shape}) { testing.expect(t, deck.object_hidden(s, id)) }
	testing.expect(t, !deck.set_all_hidden(&d, s.id, true, PERSON).changed)
	testing.expect(t, deck.set_all_hidden(&d, s.id, false, PERSON).changed)
	for id in ([3]dagda.Object_Id{title, box, shape}) { testing.expect(t, !deck.object_hidden(s, id)) }

	// Undo restores Hide All, then the single hide, then nothing hidden.
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	for id in ([3]dagda.Object_Id{title, box, shape}) { testing.expect(t, deck.object_hidden(s, id)) }
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect(t, deck.object_hidden(s, shape))
	testing.expect(t, !deck.object_hidden(s, box))
	testing.expect_value(t, deck.undo(&d, PERSON).err, deck.Error.None)
	testing.expect(t, !deck.object_hidden(s, shape))

	// A hidden object still edits; its text and geometry are unchanged by hiding.
	_, rev = deck.object_revision(&d, box)
	testing.expect(t, deck.set_object_hidden(&d, {box, rev}, true, AGENT).changed)
	_, rev = deck.object_revision(&d, box)
	testing.expect(t, deck.commit(&d, {box, rev}, "Backup", PERSON).changed)
	testing.expect(t, deck.object_hidden(s, box))
}

@(test)
names_and_hidden_flags_survive_save_and_load :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"Title", "Next"}), deck.Error.None)
	defer deck.destroy(&d)
	s := deck.slide_by_id(&d, d.order[0])
	box, _ := deck.insert_text_box(&d, s.id, deck.DEFAULT_BODY_RECT, PERSON)
	shape, _ := deck.insert_shape(&d, s.id, {kind = .Rectangle, rect = {100_000, 100_000, 1_000_000, 500_000}, fill = deck.color_from_rgba({1, 2, 3, 255}), outline = deck.color_transparent()}, PERSON)
	title := deck.title_field(s).info.id
	_, rev := deck.object_revision(&d, shape)
	testing.expect(t, deck.set_object_name(&d, {shape, rev}, "Ünïcode name", PERSON).changed)
	testing.expect(t, deck.set_hidden(&d, s.id, []dagda.Object_Id{shape, box}, true, PERSON).changed)
	testing.expect(t, deck.set_object_name(&d, {title, deck.title_field(s).revision}, "Headline", PERSON).changed)

	data, err := deck.save(&d)
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(data)
	loaded: deck.Deck
	testing.expect_value(t, deck.init(&loaded, {"x", "y"}), deck.Error.None)
	defer deck.destroy(&loaded)
	testing.expect_value(t, deck.load(&loaded, data), deck.Codec_Error.None)
	ls := deck.slide_by_id(&loaded, loaded.order[0])
	testing.expect_value(t, deck.object_name(ls, shape), "Ünïcode name")
	testing.expect_value(t, deck.object_name(ls, deck.title_field(ls).info.id), "Headline")
	testing.expect(t, deck.object_hidden(ls, shape))
	testing.expect(t, deck.object_hidden(ls, box))
	testing.expect(t, !deck.object_hidden(ls, deck.title_field(ls).info.id))
}
