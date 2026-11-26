package main

import "core:fmt"
import "core:os"
import "core:sys/posix"
import "core:testing"
import "dagda:dagda"
import deck "../deck"

// --- Save ---

// A directory of its own for one test, removed afterwards.
scratch :: proc(t: ^testing.T) -> (dir: string, ok: bool) {
	base, _ := os.temp_directory(context.allocator)
	defer delete(base)
	made, err := os.make_directory_temp(base, "visideck-save-*", context.allocator)
	return made, testing.expect_value(t, err, nil)
}

scratch_done :: proc(dir: string) {
	os.remove_all(dir)
	delete(dir)
}

// Nothing of ours is left beside the document: no temporary file.
only_entry :: proc(t: ^testing.T, dir, name: string, loc := #caller_location) {
	entries, err := os.read_directory_by_path(dir, 0, context.allocator)
	defer os.file_info_slice_delete(entries, context.allocator)
	testing.expect_value(t, err, nil, loc = loc)
	if testing.expect_value(t, len(entries), 1, loc = loc) {
		testing.expect_value(t, entries[0].name, name, loc = loc)
	}
}

four :: proc(t: ^testing.T, f: ^Fixture) -> bool {
	buf: [256]u8
	doc := document(buf[:], {{5, 6, "Troisième — café"}, {3, 4, "b"}, {1, 2, "c"}, {7, 8, "Fourth slide"}})
	return testing.expect_value(t, deck.load(&f.doc, doc), deck.Codec_Error.None) && testing.expect(t, window_init(&f.window, &f.doc))
}

@(test)
test_save_is_unavailable_for_an_untitled_deck :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect_value(t, control_kind(t, w, w.save_id, ROLE_SAVE), dagda.Element_Kind.Label)
	testing.expect_value(t, activate(w, w.save_id), dagda.Invoke_Result.Unsupported_Action)
	testing.expect(t, !window_action(w, w.save_id, .Activate))
	testing.expect_value(t, window_save(w), Save_Error.None)
	testing.expect(t, !w.save_tried)
	testing.expect_value(t, save_status(w), "")
}

@(test)
test_save_replaces_the_document_and_changes_nothing_else :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)
	path := fmt.aprintf("%s/deck.visideck", dir)
	defer delete(path)
	testing.expect_value(t, os.write_entire_file(path, "what was there before"), nil)

	f: Fixture
	if !four(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	window_set_document(w, path, save_document)
	testing.expect_value(t, control_kind(t, w, w.save_id, ROLE_SAVE), dagda.Element_Kind.Button)
	testing.expect_value(t, save_status(w), "")

	// Move slide 7 up and rename its title, then save.
	testing.expect(t, press(&f, 8))
	testing.expect(t, window_move_selected(w, -1))
	testing.expect(t, window_commit(&f.window, 8, "Quatrième — 日本"))
	revision, depth, selected := f.doc.revision, deck.history_len(&f.doc), w.selected
	eight, _ := deck.snapshot(&f.doc, 8)

	testing.expect_value(t, activate(w, w.save_id), dagda.Invoke_Result.Applied)
	testing.expect_value(t, w.save_error, Save_Error.None)
	testing.expect_value(t, save_status(w), SAVED_MESSAGE)
	testing.expect_value(t, f.doc.revision, revision)
	testing.expect_value(t, deck.history_len(&f.doc), depth)
	testing.expect_value(t, w.selected, selected)
	after, _ := deck.snapshot(&f.doc, 8)
	testing.expect_value(t, after.revision, eight.revision)
	only_entry(t, dir, "deck.visideck")

	// The file is the deck, exactly.
	bytes, read_err := os.read_entire_file(path, context.allocator)
	defer delete(bytes)
	testing.expect_value(t, read_err, nil)
	reopened: deck.Deck
	if testing.expect_value(t, deck.load(&reopened, bytes), deck.Codec_Error.None) {
		defer deck.destroy(&reopened)
		order, count := deck.slide_order(&reopened)
		testing.expect_value(t, count, 4)
		testing.expect(t, order == [deck.MAX_SLIDES]deck.Slide_Id{5, 3, 7, 1})
		title, _ := deck.snapshot(&reopened, 8)
		testing.expect_value(t, title.text, "Quatrième — 日本")
		first, _ := deck.snapshot(&reopened, 6)
		testing.expect_value(t, first.text, "Troisième — café")
	}

	// "Saved" stands until the deck next changes.
	testing.expect(t, window_move_selected(w, -1))
	testing.expect_value(t, save_status(w), "")
}

// A save that cannot create its temporary file, and one that cannot
// replace the destination: the file, the deck and the window's state
// are as they were, the error is on screen, and a later save works.
@(test)
test_a_failed_save_keeps_the_file_and_the_deck :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)

	f: Fixture
	if !four(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect(t, window_commit(&f.window, 6, "changed"))
	revision, depth := f.doc.revision, deck.history_len(&f.doc)

	// No such directory: the temporary file cannot be created.
	missing := fmt.aprintf("%s/not-here/deck.visideck", dir)
	defer delete(missing)
	window_set_document(w, missing, save_document)
	testing.expect_value(t, activate(w, w.save_id), dagda.Invoke_Result.Applied)
	testing.expect_value(t, w.save_error, Save_Error.Create_Failed)
	testing.expect_value(t, save_status(w), save_error_message(.Create_Failed))
	testing.expect(t, !os.exists(missing))

	// The destination is a directory with something in it: the rename is refused.
	blocked := fmt.aprintf("%s/blocked", dir)
	defer delete(blocked)
	inside := fmt.aprintf("%s/kept.txt", blocked)
	defer delete(inside)
	testing.expect_value(t, os.make_directory(blocked), nil)
	testing.expect_value(t, os.write_entire_file(inside, "kept"), nil)
	window_set_document(w, blocked, save_document)
	testing.expect_value(t, activate(w, w.save_id), dagda.Invoke_Result.Applied)
	testing.expect_value(t, w.save_error, Save_Error.Replace_Failed)
	testing.expect_value(t, save_status(w), save_error_message(.Replace_Failed))
	kept, _ := os.read_entire_file(inside, context.allocator)
	defer delete(kept)
	testing.expect_value(t, string(kept), "kept")
	only_entry(t, blocked, "kept.txt")
	// The temporary file beside it was removed too.
	entries, _ := os.read_directory_by_path(dir, 0, context.allocator)
	testing.expect_value(t, len(entries), 1)
	os.file_info_slice_delete(entries, context.allocator)

	// The deck is as it was, and the error stays on screen while it changes.
	testing.expect_value(t, f.doc.revision, revision)
	testing.expect_value(t, deck.history_len(&f.doc), depth)
	first, _ := deck.snapshot(&f.doc, 6)
	testing.expect_value(t, first.text, "changed")
	testing.expect(t, window_commit(&f.window, 6, "changed again"))
	testing.expect_value(t, save_status(w), save_error_message(.Replace_Failed))

	// A save that works clears it.
	good := fmt.aprintf("%s/deck.visideck", dir)
	defer delete(good)
	window_set_document(w, good, save_document)
	testing.expect_value(t, activate(w, w.save_id), dagda.Invoke_Result.Applied)
	testing.expect_value(t, save_status(w), SAVED_MESSAGE)
	testing.expect(t, os.exists(good))
}

// The first temporary name is taken by a file that is not ours. The
// save goes round it, and neither a save that works nor one that
// fails touches it.
@(test)
test_save_leaves_an_occupied_temporary_name_alone :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)
	path := fmt.aprintf("%s/deck.visideck", dir)
	defer delete(path)
	testing.expect_value(t, os.write_entire_file(path, "what was there before"), nil)
	neighbour := save_temp_name(path, 0)
	defer delete(neighbour)
	testing.expect_value(t, os.write_entire_file(neighbour, "someone else's"), nil)

	f: Fixture
	if !four(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)

	still_theirs :: proc(t: ^testing.T, neighbour: string, loc := #caller_location) {
		kept, err := os.read_entire_file(neighbour, context.allocator)
		defer delete(kept)
		testing.expect_value(t, err, nil, loc = loc)
		testing.expect_value(t, string(kept), "someone else's", loc = loc)
	}
	count :: proc(dir: string) -> int {
		entries, _ := os.read_directory_by_path(dir, 0, context.allocator)
		defer os.file_info_slice_delete(entries, context.allocator)
		return len(entries)
	}

	testing.expect_value(t, save_document(&f.doc, path), Save_Error.None)
	still_theirs(t, neighbour)
	testing.expect_value(t, count(dir), 2)
	bytes, _ := os.read_entire_file(path, context.allocator)
	defer delete(bytes)
	reopened: deck.Deck
	if testing.expect_value(t, deck.load(&reopened, bytes), deck.Codec_Error.None) {
		deck.destroy(&reopened)
	}

	// A save that fails after creating its own file removes that one only.
	blocked := fmt.aprintf("%s/blocked", dir)
	defer delete(blocked)
	inside := fmt.aprintf("%s/kept.txt", blocked)
	defer delete(inside)
	testing.expect_value(t, os.make_directory(blocked), nil)
	testing.expect_value(t, os.write_entire_file(inside, "kept"), nil)
	taken := save_temp_name(blocked, 0)
	defer delete(taken)
	testing.expect_value(t, os.write_entire_file(taken, "someone else's"), nil)
	testing.expect_value(t, save_document(&f.doc, blocked), Save_Error.Replace_Failed)
	still_theirs(t, taken)
	still_theirs(t, neighbour)
	testing.expect_value(t, count(dir), 4)

	// Every name taken: nothing is created, nothing is removed.
	for attempt in 1 ..< SAVE_TEMP_ATTEMPTS {
		name := save_temp_name(path, attempt)
		testing.expect_value(t, os.write_entire_file(name, "someone else's"), nil)
		delete(name)
	}
	before, _ := os.read_entire_file(path, context.allocator)
	defer delete(before)
	testing.expect_value(t, save_document(&f.doc, path), Save_Error.Create_Failed)
	after, _ := os.read_entire_file(path, context.allocator)
	defer delete(after)
	testing.expect_value(t, string(after), string(before))
	testing.expect_value(t, count(dir), 4 + SAVE_TEMP_ATTEMPTS - 1)
	still_theirs(t, neighbour)
}

mode_of :: proc(t: ^testing.T, path: string, loc := #caller_location) -> os.Permissions {
	info, err := os.stat(path, context.allocator)
	testing.expect_value(t, err, nil, loc = loc)
	defer os.file_info_delete(info, context.allocator)
	return info.mode
}

// The temporary file is private to its owner from the moment it
// exists, before a byte of the document is in it, even under a umask
// that would let a new file be read by everyone.
@(test)
test_save_temporary_file_is_created_owner_only :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)
	path := fmt.aprintf("%s/deck.visideck", dir)
	defer delete(path)
	testing.expect_value(t, os.write_entire_file(path, "what was there before"), nil)
	testing.expect_value(t, os.chmod(path, os.Permissions_Read_All + {.Write_User, .Write_Group}), nil)

	previous := posix.umask({.IWGRP, .IWOTH}) // 0022
	file, temp, created := save_create_temp(path)
	posix.umask(previous)
	if !testing.expect(t, created) {
		return
	}
	defer delete(temp)
	// As created: empty, and nobody but the owner.
	testing.expect_value(t, mode_of(t, temp), SAVE_TEMP_PERMISSIONS)
	info, _ := os.stat(temp, context.allocator)
	testing.expect_value(t, info.size, 0)
	os.file_info_delete(info, context.allocator)
	testing.expect_value(t, os.close(file), nil)
	testing.expect_value(t, os.remove(temp), nil)
}

// A document that is no longer there is written anyway, private to
// its owner: there are no permissions to carry over.
@(test)
test_save_to_a_missing_destination_is_owner_only :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)
	path := fmt.aprintf("%s/gone.visideck", dir)
	defer delete(path)

	f: Fixture
	if !four(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	testing.expect_value(t, save_document(&f.doc, path), Save_Error.None)
	testing.expect_value(t, mode_of(t, path), SAVE_TEMP_PERMISSIONS)
	only_entry(t, dir, "gone.visideck")
	// Saving again keeps what the document now has.
	testing.expect_value(t, os.chmod(path, os.Permissions_Read_All + {.Write_User, .Write_Group}), nil)
	testing.expect_value(t, save_document(&f.doc, path), Save_Error.None)
	testing.expect_value(t, mode_of(t, path), os.Permissions_Read_All + {.Write_User, .Write_Group})
}
