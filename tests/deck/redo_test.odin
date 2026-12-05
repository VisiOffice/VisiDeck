package deck_test

import "core:testing"
import "dagda:dagda"
import deck "../../deck"

// --- Redo: per author, after undo ---

@(test)
test_redo_reapplies_the_authors_undo :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)

	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.Nothing_To_Redo)
	edit(t, &f.d, f.first, "Draft", PERSON)
	edit(t, &f.d, f.first, "Final", PERSON)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.first), "Draft")
	testing.expect_value(t, deck.redo_depth(&f.d, DESKTOP), 1)
	testing.expect_value(t, deck.redo_len(&f.d), 1)

	res := deck.redo(&f.d, PERSON)
	testing.expect_value(t, res.err, deck.Error.None)
	testing.expect_value(t, res.object, f.first)
	testing.expect_value(t, text_of(t, &f.d, f.first), "Final")
	testing.expect_value(t, deck.redo_len(&f.d), 0)
	testing.expect_value(t, deck.history_len(&f.d), 2)
	// The redone change can be undone again.
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.first), "Draft")
	seen := f.events.seen[f.events.count - 2]
	testing.expect_value(t, seen.kind, deck.Change_Kind.Redo)
	testing.expect_value(t, seen_text(&seen), "Final")
}

@(test)
test_redo_reapplies_a_stack_in_order :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	edit(t, &f.d, f.first, "Draft", PERSON)
	edit(t, &f.d, f.first, "Final", PERSON)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.first), FIRST)
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.first), "Draft")
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.first), "Final")
}

@(test)
test_redo_is_per_author :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)

	edit(t, &f.d, f.first, "Mine", PERSON)
	edit(t, &f.d, f.second, "Theirs", PEER)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.undo(&f.d, PEER).err, deck.Error.None)
	testing.expect_value(t, deck.redo_depth(&f.d, DESKTOP), 1)
	testing.expect_value(t, deck.redo_depth(&f.d, REMOTE), 1)

	// One author cannot redo the other's undo.
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.first), "Mine")
	testing.expect_value(t, text_of(t, &f.d, f.second), SECOND)
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.Nothing_To_Redo)
	testing.expect_value(t, deck.redo(&f.d, PEER).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.second), "Theirs")
	// An agent for the desktop author shares that author's redo.
	edit(t, &f.d, f.first, "Agent draft", AGENT)
	testing.expect_value(t, deck.undo(&f.d, AGENT).err, deck.Error.None)
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.first), "Agent draft")
}

@(test)
test_redo_conflict_and_new_commit_clears_redo :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)

	edit(t, &f.d, f.first, "Mine", PERSON)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	// Another author moves the same field: redo would overwrite them.
	edit(t, &f.d, f.first, "Theirs", PEER)
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.Redo_Conflict)
	testing.expect_value(t, text_of(t, &f.d, f.first), "Theirs")
	testing.expect_value(t, deck.redo_depth(&f.d, DESKTOP), 1)
	// Their undo makes the field redoable again.
	testing.expect_value(t, deck.undo(&f.d, PEER).err, deck.Error.None)
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, &f.d, f.first), "Mine")

	// A fresh commit by the same author drops their redo entries.
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	edit(t, &f.d, f.second, "Fresh", PERSON)
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.Nothing_To_Redo)
	_ = dagda.Revision(0)
}

@(test)
test_load_clears_redo :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	edit(t, &f.d, f.first, "Mine", PERSON)
	testing.expect_value(t, deck.undo(&f.d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.redo_len(&f.d), 1)
	data, err := deck.save(&f.d)
	testing.expect_value(t, err, deck.Codec_Error.None)
	defer delete(data)
	testing.expect_value(t, deck.load(&f.d, data), deck.Codec_Error.None)
	testing.expect_value(t, deck.redo_len(&f.d), 0)
	testing.expect_value(t, deck.redo(&f.d, PERSON).err, deck.Error.Nothing_To_Redo)
}
