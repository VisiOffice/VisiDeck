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

@(test)
test_redo_delete_follows_slide_id_across_reorder :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, id := &f.d, f.slides[0]
	body, _ := deck.find_body(d, id)
	edit(t, d, body.object.id, "Notes", PERSON)
	testing.expect_value(t, deck.delete_slide(d, id, PERSON), deck.Error.None)
	testing.expect_value(t, deck.undo(d, AGENT).restored_slide, id)
	testing.expect_value(t, deck.move_slide(d, id, 1, PEER), deck.Error.None)
	testing.expect_value(t, deck.redo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.slide_index(d, id), -1)
	testing.expect_value(t, deck.slide_count(d), 1)
	testing.expect_value(t, f.events.seen[f.events.count - 1].kind, deck.Change_Kind.Redo)
	testing.expect_value(t, deck.undo(d, PERSON).restored_slide, id)
	testing.expect_value(t, deck.slide_index(d, id), 1)
	testing.expect_value(t, text_of(t, d, f.first), FIRST)
	restored, _ := deck.find_body(d, id)
	testing.expect_value(t, restored.object.id, body.object.id)
	testing.expect_value(t, restored.text, "Notes")
}

@(test)
test_redo_text_on_deleted_slide_refuses_without_changes :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d, id := &f.d, f.slides[0]
	edit(t, d, f.first, "Draft", PERSON)
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.delete_slide(d, id, PEER), deck.Error.None)
	before, events := shape_of(d), f.events.count
	result := deck.redo(d, PERSON)
	testing.expect_value(t, result.err, deck.Error.Redo_Conflict)
	testing.expect_value(t, result.object, f.first)
	testing.expect_value(t, shape_of(d), before)
	testing.expect_value(t, deck.redo_depth(d, DESKTOP), 1)
	testing.expect_value(t, f.events.count, events)
	testing.expect_value(t, deck.undo(d, PEER).restored_slide, id)
	testing.expect_value(t, deck.redo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, text_of(t, d, f.first), "Draft")
	testing.expect_value(t, deck.redo(d, PEER).err, deck.Error.Redo_Conflict)
}

@(test)
test_new_commit_clears_only_authors_text_and_delete_redo :: proc(t: ^testing.T) {
	f: Fixture
	setup(t, &f)
	defer deck.destroy(&f.d)
	d := &f.d
	edit(t, d, f.second, "Peer", PEER)
	testing.expect_value(t, deck.undo(d, PEER).err, deck.Error.None)
	edit(t, d, f.first, "Draft", PERSON)
	testing.expect_value(t, deck.delete_slide(d, f.slides[0], PERSON), deck.Error.None)
	testing.expect_value(t, deck.undo(d, PERSON).restored_slide, f.slides[0])
	testing.expect_value(t, deck.undo(d, PERSON).err, deck.Error.None)
	testing.expect_value(t, deck.redo_depth(d, DESKTOP), 2)
	edit(t, d, f.first, "Replacement", AGENT)
	testing.expect_value(t, deck.redo(d, PERSON).err, deck.Error.Nothing_To_Redo)
	testing.expect_value(t, deck.redo(d, PEER).err, deck.Error.None)
	testing.expect_value(t, text_of(t, d, f.second), "Peer")
}
