package deck_test

import "core:testing"
import deck "../../deck"

@(test)
guides_add_move_remove_undo :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	center := i32(deck.SLIDE_WIDTH_EMU / 2)
	rev := f.d.revision
	i, res := deck.add_guide(&f.d, .Vertical, center, PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect(t, res.changed)
	testing.expect_value(t, i, 0)
	testing.expect_value(t, f.d.revision, rev+1)
	j, _ := deck.add_guide(&f.d, .Horizontal, deck.SLIDE_HEIGHT_EMU / 2, PERSON)
	testing.expect_value(t, j, 1)
	testing.expect(t, deck.move_guide(&f.d, 0, 1_000_000, PERSON).changed)
	testing.expect(t, !deck.move_guide(&f.d, 0, 1_000_000, PERSON).changed)
	testing.expect(t, deck.remove_guide(&f.d, 0, PERSON).changed)
	testing.expect_value(t, len(f.d.guides), 1)
	testing.expect_value(t, f.d.guides[0].orientation, deck.Guide_Orientation.Horizontal)
	testing.expect_value(t, deck.history_len(&f.d), 4)

	// Each change is one step back, in order.
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, len(f.d.guides), 2)
	testing.expect_value(t, f.d.guides[0], deck.Guide{.Vertical, 1_000_000})
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, f.d.guides[0].position, center)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, len(f.d.guides), 1)
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, len(f.d.guides), 1)
	testing.expect_value(t, f.d.guides[0], deck.Guide{.Horizontal, deck.SLIDE_HEIGHT_EMU / 2})
}

@(test)
guides_refuse_bad_input :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	_, r := deck.add_guide(&f.d, .Vertical, -1, PERSON)
	testing.expect_value(t, r.err, deck.Error.Invalid_Position)
	_, r = deck.add_guide(&f.d, .Horizontal, deck.SLIDE_HEIGHT_EMU + 1, PERSON)
	testing.expect_value(t, r.err, deck.Error.Invalid_Position)
	testing.expect_value(t, deck.move_guide(&f.d, 0, 5, PERSON).err, deck.Error.Unknown_Object)
	testing.expect_value(t, deck.remove_guide(&f.d, 0, PERSON).err, deck.Error.Unknown_Object)
	testing.expect_value(t, deck.set_grid_spacing(&f.d, 5, PERSON).err, deck.Error.Invalid_Position)
	for _ in 0 ..< deck.MAX_GUIDES {
		_, r = deck.add_guide(&f.d, .Vertical, 0, PERSON)
		testing.expect_value(t, r.err, deck.Error.None)
	}
	_, r = deck.add_guide(&f.d, .Vertical, 0, PERSON)
	testing.expect_value(t, r.err, deck.Error.Deck_Full)
	// A check alone never changes the deck.
	_, r = deck.add_guide(&f.d, .Vertical, 0, PERSON, apply = false)
	testing.expect_value(t, r.err, deck.Error.Deck_Full)
	rev := f.d.revision
	testing.expect_value(t, deck.move_guide(&f.d, 3, 7, PERSON, apply = false).err, deck.Error.None)
	testing.expect_value(t, f.d.revision, rev)
	testing.expect_value(t, f.d.guides[3].position, 0)
}

@(test)
guides_undo_refuses_anothers_change :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	deck.add_guide(&f.d, .Vertical, 100, PERSON)
	deck.move_guide(&f.d, 0, 200, PEER)
	// The person's add left the guide at 100; it has moved since.
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.Undo_Conflict)
	testing.expect_value(t, len(f.d.guides), 1)
	testing.expect_value(t, deck.undo(&f.d, PEER).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, len(f.d.guides), 0)
}

@(test)
guides_and_spacing_reopen :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	testing.expect_value(t, deck.grid_spacing_of(&f.d), deck.DEFAULT_GRID_SPACING_EMU)
	testing.expect(t, deck.set_grid_spacing(&f.d, 914_400, PERSON).changed)
	testing.expect_value(t, deck.grid_spacing_of(&f.d), 914_400)
	deck.add_guide(&f.d, .Vertical, deck.SLIDE_WIDTH_EMU, PERSON)
	deck.add_guide(&f.d, .Horizontal, 0, PERSON)
	data, err := deck.save(&f.d)
	defer delete(data)
	testing.expect_value(t, err, deck.Codec_Error.None)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, f.d.grid_spacing, 0)
	testing.expect_value(t, deck.load(&f.d, data), deck.Codec_Error.None)
	testing.expect_value(t, f.d.grid_spacing, 914_400)
	testing.expect_value(t, len(f.d.guides), 2)
	testing.expect_value(t, f.d.guides[0], deck.Guide{.Vertical, deck.SLIDE_WIDTH_EMU})
	testing.expect_value(t, f.d.guides[1], deck.Guide{.Horizontal, 0})
	testing.expect_value(t, deck.history_len(&f.d), 0)
	// Removing every guide and the spacing leaves nothing to store.
	deck.remove_guide(&f.d, 1, PERSON)
	deck.remove_guide(&f.d, 0, PERSON)
	deck.set_grid_spacing(&f.d, 0, PERSON)
	again, err2 := deck.save(&f.d)
	defer delete(again)
	testing.expect_value(t, err2, deck.Codec_Error.None)
	testing.expect_value(t, deck.load(&f.d, again), deck.Codec_Error.None)
	testing.expect_value(t, len(f.d.guides), 0)
}
