package deck_test

import "core:slice"
import "core:testing"
import deck "../../deck"

// Batches (#78): entries sealed together undo and redo as one step.

@(private = "file")
REVIEWER :: deck.Actor{author = 1, origin = .Agent}
@(private = "file")
SOMEONE :: deck.Actor{author = 9, origin = .Human}

@(private = "file")
bytes_of :: proc(d: ^deck.Deck) -> []u8 {
	data, err := deck.save(d, context.temp_allocator)
	assert(err == .None)
	return data
}

@(test)
test_batch_undoes_and_redoes_as_one_step :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"One", "Two"}), deck.Error.None)
	defer deck.destroy(&d)
	before := slice.clone(bytes_of(&d), context.temp_allocator)
	s := deck.slide_by_id(&d, d.order[0])
	title, _ := deck.find_title(&d, s.id, deck.ROLE_TITLE)

	mark := deck.batch_mark(&d)
	testing.expect_value(t, deck.commit(&d, deck.target_of(title), "Uno", REVIEWER).err, deck.Error.None)
	title, _ = deck.find_title(&d, s.id, deck.ROLE_TITLE)
	// A family the deck has not named yet.
	testing.expect(t, deck.edit_family(&d, deck.target_of(title), 0, 3, "Inter", REVIEWER).changed)
	_, err := deck.add_slide(&d, "Three", REVIEWER, after = s.id)
	testing.expect_value(t, err, deck.Error.None)
	batch := deck.batch_seal(&d, mark, REVIEWER.author)
	testing.expect(t, batch != 0)
	testing.expect_value(t, deck.history_len(&d), 3)
	testing.expect_value(t, deck.undo_steps(&d), 1)
	after := slice.clone(bytes_of(&d), context.temp_allocator)

	testing.expect_value(t, deck.undo(&d, REVIEWER).err, deck.Error.None)
	testing.expect_value(t, deck.history_len(&d), 0)
	testing.expect_value(t, deck.slide_count(&d), 2)
	testing.expect(t, slice.equal(bytes_of(&d), before))
	testing.expect_value(t, deck.redo(&d, REVIEWER).err, deck.Error.None)
	testing.expect_value(t, deck.undo_steps(&d), 1)
	testing.expect(t, slice.equal(bytes_of(&d), after))
	for i in 0 ..< deck.history_len(&d) {
		info, _ := deck.history_at(&d, i)
		testing.expect_value(t, info.batch, batch)
	}

	// Undone again, then someone names another family: the batch's family
	// cannot come back at its place, so redo refuses and changes nothing.
	testing.expect_value(t, deck.undo(&d, REVIEWER).err, deck.Error.None)
	other, _ := deck.find_title(&d, d.order[1], deck.ROLE_TITLE)
	testing.expect(t, deck.edit_family(&d, deck.target_of(other), 0, 3, "Lato", SOMEONE).changed)
	held := slice.clone(bytes_of(&d), context.temp_allocator)
	testing.expect_value(t, deck.redo(&d, REVIEWER).err, deck.Error.Redo_Conflict)
	testing.expect(t, slice.equal(bytes_of(&d), held))
}

// A family still in use elsewhere stays in the table after the undo.
@(test)
test_batch_keeps_a_family_someone_else_uses :: proc(t: ^testing.T) {
	d: deck.Deck
	testing.expect_value(t, deck.init(&d, {"One", "Two"}), deck.Error.None)
	defer deck.destroy(&d)
	mark := deck.batch_mark(&d)
	first, _ := deck.find_title(&d, d.order[0], deck.ROLE_TITLE)
	testing.expect(t, deck.edit_family(&d, deck.target_of(first), 0, 3, "Inter", REVIEWER).changed)
	deck.batch_seal(&d, mark, REVIEWER.author)
	second, _ := deck.find_title(&d, d.order[1], deck.ROLE_TITLE)
	testing.expect(t, deck.edit_family(&d, deck.target_of(second), 0, 3, "Inter", SOMEONE).changed)
	count := d.fonts.count
	testing.expect_value(t, deck.undo(&d, REVIEWER).err, deck.Error.None)
	testing.expect_value(t, d.fonts.count, count)
	testing.expect_value(t, deck.redo(&d, REVIEWER).err, deck.Error.None)
}
