#+test
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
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
	return testing.expect_value(t, deck.load(&f.doc, doc), deck.Codec_Error.None) && testing.expect(t, window_init(&f.window, &f.doc, test_canvas_storage(t)))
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
	// And with no chooser there is no Save As either.
	testing.expect_value(t, control_kind(t, w, w.save_as_id, ROLE_SAVE_AS), dagda.Element_Kind.Label)
	testing.expect_value(t, activate(w, w.save_as_id), dagda.Invoke_Result.Unsupported_Action)
}

@(test)
test_save_replaces_the_document_and_changes_nothing_else :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)
	path := fmt.aprintf("%s/deck.vdeck", dir)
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
	only_entry(t, dir, "deck.vdeck")

	// The file is the deck, exactly.
	bytes, read_err := os.read_entire_file(path, context.allocator)
	defer delete(bytes)
	testing.expect_value(t, read_err, nil)
	reopened: deck.Deck
	if testing.expect_value(t, deck.load(&reopened, bytes), deck.Codec_Error.None) {
		defer deck.destroy(&reopened)
		order, count := deck.slide_order(&reopened)
		testing.expect_value(t, count, 4)
		testing.expect(t, order == [deck.MAX_SLIDES]deck.Slide_Id{0 = 5, 1 = 3, 2 = 7, 3 = 1})
		title, _ := deck.snapshot(&reopened, 8)
		testing.expect_value(t, title.text, "Quatrième — 日本")
		first, _ := deck.snapshot(&reopened, 6)
		testing.expect_value(t, first.text, "Troisième — café")
	}

	// "Saved" stands until the deck next changes.
	testing.expect(t, window_move_selected(w, -1))
	testing.expect_value(t, save_status(w), "Unsaved changes")
}

// A save that cannot create its temporary file, and one whose
// destination is not a file: the file, the deck and the window's state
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
	missing := fmt.aprintf("%s/not-here/deck.vdeck", dir)
	defer delete(missing)
	window_set_document(w, missing, save_document)
	testing.expect_value(t, activate(w, w.save_id), dagda.Invoke_Result.Applied)
	testing.expect_value(t, w.save_error, Save_Error.Create_Failed)
	testing.expect_value(t, save_status(w), save_error_message(.Create_Failed))
	testing.expect(t, !os.exists(missing))

	// The destination is a directory: refused before anything is created.
	blocked := fmt.aprintf("%s/blocked", dir)
	defer delete(blocked)
	inside := fmt.aprintf("%s/kept.txt", blocked)
	defer delete(inside)
	testing.expect_value(t, os.make_directory(blocked), nil)
	testing.expect_value(t, os.write_entire_file(inside, "kept"), nil)
	window_set_document(w, blocked, save_document)
	testing.expect_value(t, activate(w, w.save_id), dagda.Invoke_Result.Applied)
	testing.expect_value(t, w.save_error, Save_Error.Not_A_File)
	testing.expect_value(t, save_status(w), save_error_message(.Not_A_File))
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
	testing.expect_value(t, save_status(w), save_error_message(.Not_A_File))

	// A save that works clears it.
	good := fmt.aprintf("%s/deck.vdeck", dir)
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
	path := fmt.aprintf("%s/deck.vdeck", dir)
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

	// A save that is refused beside an occupied name leaves it alone too.
	blocked := fmt.aprintf("%s/blocked", dir)
	defer delete(blocked)
	inside := fmt.aprintf("%s/kept.txt", blocked)
	defer delete(inside)
	testing.expect_value(t, os.make_directory(blocked), nil)
	testing.expect_value(t, os.write_entire_file(inside, "kept"), nil)
	taken := save_temp_name(blocked, 0)
	defer delete(taken)
	testing.expect_value(t, os.write_entire_file(taken, "someone else's"), nil)
	testing.expect_value(t, save_document(&f.doc, blocked), Save_Error.Not_A_File)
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
	path := fmt.aprintf("%s/deck.vdeck", dir)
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
	path := fmt.aprintf("%s/gone.vdeck", dir)
	defer delete(path)

	f: Fixture
	if !four(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	testing.expect_value(t, save_document(&f.doc, path), Save_Error.None)
	testing.expect_value(t, mode_of(t, path), SAVE_TEMP_PERMISSIONS)
	only_entry(t, dir, "gone.vdeck")
	// Saving again keeps what the document now has.
	testing.expect_value(t, os.chmod(path, os.Permissions_Read_All + {.Write_User, .Write_Group}), nil)
	testing.expect_value(t, save_document(&f.doc, path), Save_Error.None)
	testing.expect_value(t, mode_of(t, path), os.Permissions_Read_All + {.Write_User, .Write_Group})
}

// --- Save As ---

// A chooser for tests: it counts being asked and remembers what it was
// started from. The test gives the answer with window_save_as_chosen.
ask :: proc(w: ^Window, current: string) -> bool {
	f := container_of(w, Fixture, "window")
	f.chooser_calls += 1
	f.chooser_start_path = current
	return true
}

cannot_ask :: proc(_: ^Window, _: string) -> bool {
	return false
}

file_bytes :: proc(t: ^testing.T, path: string, loc := #caller_location) -> string {
	bytes, err := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, err, nil, loc = loc)
	return string(bytes)
}

// What a saved file holds: title 6's text, read back through the codec.
title_6_in :: proc(t: ^testing.T, path: string, loc := #caller_location) -> string {
	bytes, err := os.read_entire_file(path, context.allocator)
	defer delete(bytes)
	testing.expect_value(t, err, nil, loc = loc)
	reopened: deck.Deck
	if !testing.expect_value(t, deck.load(&reopened, bytes), deck.Codec_Error.None, loc = loc) {
		return ""
	}
	defer deck.destroy(&reopened)
	title, _ := deck.snapshot(&reopened, 6)
	return strings.clone(title.text, context.temp_allocator)
}

@(test)
test_document_picker_names :: proc(t: ^testing.T) {
	testing.expect_value(t, string(DOCUMENT_FILTERS[0].name), "VisiDeck document")
	testing.expect_value(t, string(DOCUMENT_FILTERS[0].pattern), "vdeck;visideck")
	testing.expect_value(t, string(PPTX_EXPORT_FILTERS[0].name), "PowerPoint presentation")
	testing.expect_value(t, string(PPTX_EXPORT_FILTERS[0].pattern), "pptx")
	testing.expect_value(t, chooser_suggestion(.Save, ""), "Untitled.vdeck")
	testing.expect_value(t, chooser_suggestion(.Guard_Save, ""), "Untitled.vdeck")
	testing.expect_value(t, chooser_suggestion(.Export_PPTX, ""), "")
	testing.expect_value(t, chooser_suggestion(.Open, "/tmp/talk.visideck"), "/tmp/talk.visideck")
	for path in ([]string{"/tmp/talk.vdeck", "/tmp/talk.visideck"}) {
		testing.expect_value(t, chooser_suggestion(.Save, path), "/tmp/talk.vdeck")
		testing.expect_value(t, chooser_suggestion(.Export_PDF, path), "/tmp/talk.pdf")
		testing.expect_value(t, chooser_suggestion(.Export_PPTX, path), "/tmp/talk.pptx")
		testing.expect_value(t, save_as_destination(path), path)
	}
	testing.expect_value(t, chooser_suggestion(.Export_PDF, "/tmp/talk.notes"), "/tmp/talk.notes.pdf")
	testing.expect_value(t, chooser_suggestion(.Export_PPTX, "/tmp/talk.notes"), "/tmp/talk.notes.pptx")
	testing.expect_value(t, save_as_destination("/tmp/talk.notes"), "/tmp/talk.notes")
}

@(test)
test_save_as_gives_an_untitled_deck_a_file :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)
	path := fmt.aprintf("%s/new — café.vdeck", dir)
	defer delete(path)

	f: Fixture
	if !four(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	// Without a chooser there is no Save As; with one there is, though the deck has no file.
	testing.expect(t, window_set_document(w, "", save_document))
	testing.expect_value(t, control_kind(t, w, w.save_as_id, ROLE_SAVE_AS), dagda.Element_Kind.Label)
	window_set_chooser(w, ask)
	testing.expect_value(t, control_kind(t, w, w.save_as_id, ROLE_SAVE_AS), dagda.Element_Kind.Button)
	testing.expect_value(t, control_kind(t, w, w.save_id, ROLE_SAVE), dagda.Element_Kind.Label)

	testing.expect_value(t, activate(w, w.save_as_id), dagda.Invoke_Result.Applied)
	testing.expect_value(t, f.chooser_calls, 1)
	testing.expect_value(t, f.chooser_start_path, "")
	// One chooser at a time, and nothing has happened yet.
	testing.expect_value(t, activate(w, w.save_as_id), dagda.Invoke_Result.Not_Handled)
	testing.expect_value(t, f.chooser_calls, 1)
	testing.expect_value(t, save_status(w), "")
	testing.expect_value(t, w.path, "")

	revision, depth, selected := f.doc.revision, deck.history_len(&f.doc), w.selected
	testing.expect_value(t, window_save_as_chosen(w, path, true), Save_Error.None)
	testing.expect_value(t, w.path, path)
	testing.expect_value(t, save_status(w), SAVED_MESSAGE)
	testing.expect_value(t, f.doc.revision, revision)
	testing.expect_value(t, deck.history_len(&f.doc), depth)
	testing.expect_value(t, w.selected, selected)
	testing.expect_value(t, title_6_in(t, path), "Troisième — café")
	only_entry(t, dir, "new — café.vdeck")

	// Now it has a file: edit, and the ordinary Save goes there.
	testing.expect_value(t, control_kind(t, w, w.save_id, ROLE_SAVE), dagda.Element_Kind.Button)
	testing.expect(t, window_commit(w, 6, "edited after Save As"))
	testing.expect_value(t, save_status(w), "Unsaved changes")
	testing.expect_value(t, activate(w, w.save_id), dagda.Invoke_Result.Applied)
	testing.expect_value(t, title_6_in(t, path), "edited after Save As")
	// The next Save As starts from it.
	testing.expect_value(t, activate(w, w.save_as_id), dagda.Invoke_Result.Applied)
	testing.expect_value(t, f.chooser_start_path, path)
	free_all(context.temp_allocator)
}

@(test)
test_save_as_moves_the_document_and_leaves_the_old_file :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)
	a := fmt.aprintf("%s/a.vdeck", dir)
	defer delete(a)
	b := fmt.aprintf("%s/b.vdeck", dir)
	defer delete(b)

	f: Fixture
	if !four(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect_value(t, save_document(&f.doc, a), Save_Error.None)
	before := strings.clone(file_bytes(t, a))
	defer delete(before)
	testing.expect(t, window_set_document(w, a, save_document))
	window_set_chooser(w, ask)

	testing.expect(t, window_commit(w, 6, "first edit"))
	testing.expect_value(t, activate(w, w.save_as_id), dagda.Invoke_Result.Applied)
	testing.expect_value(t, f.chooser_start_path, a)
	testing.expect_value(t, window_save_as_chosen(w, b, true), Save_Error.None)
	testing.expect_value(t, w.path, b)
	testing.expect_value(t, title_6_in(t, b), "first edit")

	testing.expect(t, window_commit(w, 6, "later edit"))
	testing.expect_value(t, activate(w, w.save_id), dagda.Invoke_Result.Applied)
	testing.expect_value(t, title_6_in(t, b), "later edit")
	testing.expect_value(t, file_bytes(t, a), before)
	free_all(context.temp_allocator)
}

// Cancelling, a save that fails, and a chooser that cannot open: the
// document Save writes to is the one it was, and the deck is untouched.
@(test)
test_save_as_cancel_or_failure_keeps_the_previous_document :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)
	a := fmt.aprintf("%s/a.vdeck", dir)
	defer delete(a)
	missing := fmt.aprintf("%s/not-here/b.vdeck", dir)
	defer delete(missing)

	f: Fixture
	if !four(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect_value(t, save_document(&f.doc, a), Save_Error.None)
	before := strings.clone(file_bytes(t, a))
	defer delete(before)
	testing.expect(t, window_set_document(w, a, save_document))
	window_set_chooser(w, ask)
	testing.expect(t, window_commit(w, 6, "unsaved"))
	revision, depth := f.doc.revision, deck.history_len(&f.doc)

	// Cancel: nothing at all.
	testing.expect_value(t, activate(w, w.save_as_id), dagda.Invoke_Result.Applied)
	testing.expect_value(t, window_save_as_chosen(w, "", false), Save_Error.None)
	testing.expect_value(t, w.path, a)
	testing.expect_value(t, save_status(w), "Unsaved changes")
	testing.expect(t, w.choosing == .None)
	only_entry(t, dir, "a.vdeck")

	// A destination that cannot be written.
	testing.expect_value(t, activate(w, w.save_as_id), dagda.Invoke_Result.Applied)
	testing.expect_value(t, window_save_as_chosen(w, missing, true), Save_Error.Create_Failed)
	testing.expect_value(t, w.path, a)
	testing.expect_value(t, save_status(w), save_error_message(.Create_Failed))
	testing.expect(t, !os.exists(missing))
	testing.expect_value(t, file_bytes(t, a), before)
	testing.expect_value(t, f.doc.revision, revision)
	testing.expect_value(t, deck.history_len(&f.doc), depth)

	// A chooser that cannot open says so and is not left open.
	window_set_chooser(w, cannot_ask)
	testing.expect_value(t, activate(w, w.save_as_id), dagda.Invoke_Result.Applied)
	testing.expect(t, w.choosing == .None)
	testing.expect_value(t, save_status(w), save_error_message(.Chooser_Failed))
	testing.expect_value(t, w.path, a)

	// Save still goes to the document it had.
	testing.expect_value(t, activate(w, w.save_id), dagda.Invoke_Result.Applied)
	testing.expect_value(t, title_6_in(t, a), "unsaved")
	testing.expect_value(t, save_status(w), SAVED_MESSAGE)
	only_entry(t, dir, "a.vdeck")
	free_all(context.temp_allocator)
}

// Save As is pointed at a named pipe nobody is writing to. Opening it
// would wait for a writer that never comes; the save must not open it.
// It is refused at once, the pipe is still a pipe, nothing is left
// beside it, and the document is the one it was.
@(test)
test_save_as_refuses_a_named_pipe_without_waiting :: proc(t: ^testing.T) {
	// If the save does wait, fail instead of hanging the run.
	testing.set_fail_timeout(t, 10 * time.Second)
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)
	a := fmt.aprintf("%s/a.vdeck", dir)
	defer delete(a)
	pipe := fmt.aprintf("%s/pipe.vdeck", dir)
	defer delete(pipe)
	cpipe := strings.clone_to_cstring(pipe)
	defer delete(cpipe)
	testing.expect_value(t, posix.mkfifo(cpipe, {.IRUSR, .IWUSR}), posix.result.OK)

	is_pipe :: proc(cpath: cstring) -> bool {
		st: posix.stat_t
		return posix.stat(cpath, &st) == .OK && posix.S_ISFIFO(st.st_mode)
	}

	f: Fixture
	if !four(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect_value(t, save_document(&f.doc, a), Save_Error.None)
	testing.expect(t, window_set_document(w, a, save_document))
	window_set_chooser(w, ask)
	testing.expect(t, window_commit(w, 6, "unsaved"))
	revision, depth := f.doc.revision, deck.history_len(&f.doc)

	started := time.tick_now()
	exists, _, inspect_err := save_inspect(pipe)
	testing.expect(t, exists)
	testing.expect_value(t, inspect_err, Save_Error.Not_A_File)
	testing.expect_value(t, activate(w, w.save_as_id), dagda.Invoke_Result.Applied)
	testing.expect_value(t, window_save_as_chosen(w, pipe, true), Save_Error.Not_A_File)
	testing.expect(t, time.tick_since(started) < 2 * time.Second, "the save waited on the pipe")

	testing.expect_value(t, save_status(w), save_error_message(.Not_A_File))
	testing.expect(t, is_pipe(cpipe), "the pipe was replaced or removed")
	entries, _ := os.read_directory_by_path(dir, 0, context.allocator)
	testing.expect_value(t, len(entries), 2) // a.vdeck and the pipe: no temporary file
	os.file_info_slice_delete(entries, context.allocator)
	testing.expect_value(t, w.path, a)
	testing.expect_value(t, f.doc.revision, revision)
	testing.expect_value(t, deck.history_len(&f.doc), depth)

	// The ordinary Save still goes to the document it had.
	testing.expect_value(t, activate(w, w.save_id), dagda.Invoke_Result.Applied)
	testing.expect_value(t, save_status(w), SAVED_MESSAGE)
	testing.expect_value(t, title_6_in(t, a), "unsaved")
	testing.expect(t, is_pipe(cpipe))

	// A directory is refused the same way, and a missing destination is still fine.
	_, _, dir_err := save_inspect(dir)
	testing.expect_value(t, dir_err, Save_Error.Not_A_File)
	gone := fmt.aprintf("%s/gone.vdeck", dir)
	defer delete(gone)
	there, _, gone_err := save_inspect(gone)
	testing.expect(t, !there)
	testing.expect_value(t, gone_err, Save_Error.None)
	free_all(context.temp_allocator)
}
