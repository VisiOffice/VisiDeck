#+test
package main

import "core:fmt"
import "core:os"
import "core:testing"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// Acceptance checks for the file lifecycle: redo, menu shortcuts,
// unsaved changes and the close guard, New and Open with the
// platform picker, the positional argument and recent files.
// Each test names the item it checks.

// --- Redo through Dagda's on_redo and on_text_redo ---

@(test)
test_redo_hooks_and_command :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	app := window_app(&f.window)
	testing.expect(t, app.on_redo == window_redo)
	testing.expect(t, app.on_text_redo == window_field_redo)
	testing.expect(t, app.on_close_request == window_close_request)

	testing.expect(t, !window_redo(&f.window), "nothing to redo yet")
	testing.expect(t, window_commit(&f.window, f.a.object.id, "Draft"))
	testing.expect(t, window_undo(&f.window))
	testing.expect_value(t, command_available(&f.window, .Redo), true)
	// The field hook redoes the desktop author's undo, as the
	// app-level hook does.
	testing.expect(t, window_field_redo(&f.window, f.a.object.id))
	expect_text(t, &f, f.a.object.id, "Draft")
	testing.expect(t, window_undo(&f.window))
	changed, handled := menu_action(&f.window, command_id(&f.window, .Redo)^, .Local)
	testing.expect(t, handled && changed)
	expect_text(t, &f, f.a.object.id, "Draft")
	testing.expect_value(t, command_available(&f.window, .Redo), false)
}

// --- File shortcuts through App.menu_shortcuts ---

@(test)
test_menu_shortcuts_bind_the_file_commands :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	window_canvas(&f.window) // the frame builder refreshes the bindings
	app := window_app(&f.window)
	testing.expect_value(t, len(app.menu_shortcuts), FILE_SHORTCUT_SLOTS)
	testing.expect_value(t, app.menu_shortcuts[0].item_id, command_id(&f.window, .Save)^)
	testing.expect_value(t, app.menu_shortcuts[0].shortcut, sdlhost.Standard_Shortcut.Save)
	testing.expect_value(t, app.menu_shortcuts[1].item_id, command_id(&f.window, .Save_As)^)
	testing.expect_value(t, app.menu_shortcuts[1].shortcut, sdlhost.Standard_Shortcut.Save_As)
	testing.expect_value(t, app.menu_shortcuts[2].item_id, command_id(&f.window, .Open)^)
	testing.expect_value(t, app.menu_shortcuts[2].shortcut, sdlhost.Standard_Shortcut.Open)
	testing.expect_value(t, app.menu_shortcuts[3].item_id, command_id(&f.window, .New)^)
	testing.expect_value(t, app.menu_shortcuts[3].shortcut, sdlhost.Standard_Shortcut.New)
}

// --- Unsaved changes ---

@(test)
test_dirty_tracking_and_failed_save :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)
	path := fmt.aprintf("%s/deck.vdeck", dir)
	defer delete(path)

	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect(t, !window_is_dirty(w), "a fresh deck is clean")
	testing.expect(t, window_commit(w, f.a.object.id, "Changed"))
	testing.expect(t, window_is_dirty(w), "an edit makes it dirty")
	testing.expect(t, window_set_document(w, path, save_document))
	testing.expect(t, !window_is_dirty(w), "opening a document makes its revision the baseline")
	testing.expect(t, window_commit(w, f.a.object.id, "Changed once more"))
	testing.expect_value(t, window_save(w), Save_Error.None)
	testing.expect(t, !window_is_dirty(w), "a successful save cleans it")

	missing := fmt.aprintf("%s/not-here/deck.vdeck", dir)
	defer delete(missing)
	testing.expect(t, window_set_document(w, missing, save_document))
	testing.expect(t, window_commit(w, f.a.object.id, "Changed again"))
	testing.expect(t, window_is_dirty(w))
	testing.expect_value(t, window_save(w), Save_Error.Create_Failed)
	testing.expect(t, window_is_dirty(w), "a failed save leaves it dirty")
}

// --- App.on_close_request: Save, Discard or Cancel ---

@(test)
test_close_request_guard :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect(t, window_close_request(w), "a clean deck closes at once")

	testing.expect(t, window_commit(w, f.a.object.id, "Unsaved"))
	testing.expect(t, !window_close_request(w), "a dirty deck is asked about")
	testing.expect_value(t, w.file.prompt, File_Prompt.Guard)
	testing.expect_value(t, w.file.pending, File_Pending.Close)

	// Cancel: the window stays, the deck is untouched.
	testing.expect(t, file_guard_choice(w, .Cancel))
	testing.expect_value(t, w.file.prompt, File_Prompt.None)
	testing.expect(t, !w.file.close_released)
	expect_text(t, &f, f.a.object.id, "Unsaved")

	// Discard: the deferred close is released, the deck still holds
	// the edit in memory (discarding is about the file, not an undo).
	testing.expect(t, !window_close_request(w))
	discard_changed, discard_handled := file_action(w, file_id(w, FILE_ID_PROMPT_DISCARD))
	testing.expect(t, discard_handled && discard_changed)
	testing.expect(t, w.file.close_released)
	expect_text(t, &f, f.a.object.id, "Unsaved")
}

@(test)
test_close_guard_save_writes_then_closes :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)
	path := fmt.aprintf("%s/deck.vdeck", dir)
	defer delete(path)

	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect(t, window_set_document(w, path, save_document))
	testing.expect(t, window_commit(w, f.a.object.id, "To be saved"))
	testing.expect(t, !window_close_request(w))
	testing.expect(t, file_guard_choice(w, .Save))
	testing.expect(t, w.file.close_released)
	testing.expect(t, !window_is_dirty(w))
	bytes, read_err := os.read_entire_file(path, context.allocator)
	defer delete(bytes)
	testing.expect_value(t, read_err, nil)
	reopened: deck.Deck
	if testing.expect_value(t, deck.load(&reopened, bytes), deck.Codec_Error.None) {
		defer deck.destroy(&reopened)
		title, _ := deck.snapshot(&reopened, f.a.object.id)
		testing.expect_value(t, title.text, "To be saved")
	}
}

@(test)
test_close_guard_untitled_retries_the_save_as_picker :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)
	path := fmt.aprintf("%s/new.vdeck", dir)
	defer delete(path)

	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect(t, window_set_document(w, "", save_document))
	testing.expect(t, window_commit(w, f.a.object.id, "Untitled work"))
	testing.expect(t, !window_close_request(w))
	window_set_chooser(w, cannot_ask)
	testing.expect(t, file_guard_choice(w, .Save))
	testing.expect_value(t, file_message(w), save_error_message(.Chooser_Failed))
	window_set_chooser(w, ask)
	testing.expect(t, file_guard_choice(w, .Save))
	testing.expect_value(t, w.choosing, Chooser_Mode.Guard_Save)
	testing.expect(t, !file_guard_choice(w, .Discard))
	window_file_chosen(w, "", false, false)
	testing.expect_value(t, w.file.prompt, File_Prompt.Guard)
	testing.expect(t, !w.file.close_released)
	testing.expect(t, window_is_dirty(w))
	testing.expect(t, file_guard_choice(w, .Save))
	window_file_chosen(w, dir, true, false)
	testing.expect(t, w.save_error != .None)
	testing.expect_value(t, file_message(w), save_error_message(w.save_error))
	testing.expect_value(t, w.file.pending, File_Pending.Close)
	testing.expect_value(t, w.path, "")
	testing.expect(t, file_guard_choice(w, .Save))
	window_file_chosen(w, path, true, false)
	testing.expect(t, w.file.close_released)
	testing.expect_value(t, w.path, path)
	testing.expect(t, !window_is_dirty(w))
	testing.expect(t, os.exists(path))
	testing.expect(t, window_close_request(w))
}

@(test)
test_open_guard_save_then_open_uses_two_chooser_answers :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)
	path := fmt.aprintf("%s/saved.vdeck", dir)
	defer delete(path)
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	window_set_document(w, "", save_document)
	window_set_chooser(w, ask)
	testing.expect(t, window_commit(w, f.a.object.id, "Keep me"))
	testing.expect(t, file_request_open(w))
	testing.expect(t, file_guard_choice(w, .Save))
	testing.expect_value(t, w.choosing, Chooser_Mode.Guard_Save)
	window_file_chosen(w, path, true, false)
	testing.expect_value(t, w.choosing, Chooser_Mode.Open)
	testing.expect_value(t, f.chooser_calls, 2)
	window_file_chosen(w, "", false, false)
	testing.expect_value(t, w.path, path)
	testing.expect(t, !window_is_dirty(w))
	expect_text(t, &f, f.a.object.id, "Keep me")
}

// --- File > New and File > Open ---

@(test)
test_file_new :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect(t, window_set_document(w, "somewhere.vdeck", save_document))
	testing.expect(t, window_commit(w, f.a.object.id, "Dirty"))
	// Dirty: New asks first; Cancel keeps the deck.
	changed, handled := menu_action(w, command_id(w, .New)^, .Local)
	testing.expect(t, handled && changed)
	testing.expect_value(t, w.file.prompt, File_Prompt.Guard)
	testing.expect_value(t, w.file.pending, File_Pending.New)
	testing.expect(t, file_guard_choice(w, .Cancel))
	expect_text(t, &f, f.a.object.id, "Dirty")
	// Discard: a fresh untitled two-slide deck, clean.
	testing.expect(t, file_request_new(w))
	testing.expect(t, file_guard_choice(w, .Discard))
	testing.expect_value(t, deck.slide_count(&f.doc), deck.SLIDE_COUNT)
	testing.expect_value(t, w.path, "")
	testing.expect(t, !window_is_dirty(w))
	title, _ := deck.find_title(&f.doc, deck.Slide_Id(1), deck.ROLE_TITLE)
	testing.expect_value(t, title.text, "Quarterly results")
}

@(test)
test_file_open_with_the_platform_chooser :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)
	path := fmt.aprintf("%s/other.vdeck", dir)
	defer delete(path)

	// A document on disk with known titles.
	{
		source: deck.Deck
		testing.expect_value(t, deck.init(&source, {"Opened one", "Opened two"}), deck.Error.None)
		testing.expect_value(t, save_document(&source, path), Save_Error.None)
		deck.destroy(&source)
	}

	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	testing.expect(t, window_set_document(w, "", save_document))
	window_set_chooser(w, ask)
	changed, handled := menu_action(w, command_id(w, .Open)^, .Local)
	testing.expect(t, handled && changed)
	testing.expect_value(t, w.choosing, Chooser_Mode.Open)
	testing.expect_value(t, f.chooser_calls, 1)
	testing.expect(t, !window_save_as(w), "only one dialog may be open")
	window_file_chosen(w, "", false, false)
	testing.expect_value(t, w.choosing, Chooser_Mode.None)
	testing.expect_value(t, w.file.recent_count, 0)
	expect_text(t, &f, f.a.object.id, FIRST)

	window_set_chooser(w, cannot_ask)
	testing.expect(t, file_request_open(w))
	testing.expect_value(t, w.choosing, Chooser_Mode.None)
	testing.expect(t, file_message(w) != "")
	window_set_chooser(w, ask)
	missing := fmt.aprintf("%s/missing.vdeck", dir)
	defer delete(missing)
	testing.expect(t, file_request_open(w))
	window_file_chosen(w, missing, true, false)
	testing.expect(t, file_message(w) != "")
	expect_text(t, &f, f.a.object.id, FIRST)

	testing.expect(t, file_request_open(w))
	window_file_chosen(w, path, true, false)
	testing.expect_value(t, w.file.prompt, File_Prompt.None)
	testing.expect_value(t, w.path, path)
	testing.expect(t, !window_is_dirty(w))
	order, _ := deck.slide_order(&f.doc)
	opened, _ := deck.find_title(&f.doc, order[0], deck.ROLE_TITLE)
	testing.expect_value(t, opened.text, "Opened one")
	recent, has_recent := file_recent(w, 0)
	testing.expect(t, has_recent)
	testing.expect_value(t, recent, path)

	testing.expect(t, window_commit(w, opened.object.id, "Unsaved draft"))
	testing.expect(t, file_request_open(w))
	testing.expect_value(t, w.file.prompt, File_Prompt.Guard)
	testing.expect_value(t, w.choosing, Chooser_Mode.None)
	testing.expect(t, file_guard_choice(w, .Discard))
	testing.expect_value(t, w.choosing, Chooser_Mode.Open)
	window_file_chosen(w, "", false, false)
	testing.expect(t, window_is_dirty(w))
	expect_text(t, &f, opened.object.id, "Unsaved draft")

	// A driver edit arriving after Open launched its dialog needs a fresh guard.
	testing.expect(t, file_request_open(w))
	testing.expect(t, file_guard_choice(w, .Discard))
	testing.expect(t, window_commit(w, opened.object.id, "While choosing"))
	window_file_chosen(w, path, true, false)
	testing.expect_value(t, w.file.prompt, File_Prompt.Guard)
	testing.expect(t, file_guard_choice(w, .Cancel))
	expect_text(t, &f, opened.object.id, "While choosing")

	// A recent item keeps the unsaved-changes guard and skips the chooser.
	testing.expect(t, window_commit(w, opened.object.id, "Edited"))
	calls := f.chooser_calls
	changed2, handled2 := file_action(w, file_id(w, FILE_ID_RECENT_0))
	testing.expect(t, handled2 && changed2)
	testing.expect_value(t, w.file.prompt, File_Prompt.Guard)
	testing.expect(t, file_guard_choice(w, .Discard))
	testing.expect_value(t, f.chooser_calls, calls)
	again, _ := deck.find_title(&f.doc, order[0], deck.ROLE_TITLE)
	testing.expect_value(t, again.text, "Opened one")
}

// --- Recent files and the positional argument ---

@(test)
test_recent_files_list :: proc(t: ^testing.T) {
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	file_add_recent(w, "/a.vdeck")
	file_add_recent(w, "/b.vdeck")
	file_add_recent(w, "/a.vdeck")
	testing.expect_value(t, w.file.recent_count, 2)
	first, _ := file_recent(w, 0)
	second, _ := file_recent(w, 1)
	testing.expect_value(t, first, "/a.vdeck")
	testing.expect_value(t, second, "/b.vdeck")
	for i in 0 ..< RECENT_MAX + 4 {
		name := fmt.aprintf("/r%d.vdeck", i)
		file_add_recent(w, name)
		delete(name)
	}
	testing.expect_value(t, w.file.recent_count, RECENT_MAX)
	front, _ := file_recent(w, 0)
	want_front := fmt.aprintf("/r%d.vdeck", RECENT_MAX + 3)
	defer delete(want_front)
	testing.expect_value(t, front, want_front)
}

@(test)
test_positional_document_argument :: proc(t: ^testing.T) {
	document, _, _, host_args, ok := parse_visideck_args({"deck.vdeck", "--size", "800x600"})
	defer delete(host_args)
	testing.expect(t, ok)
	testing.expect_value(t, document, "deck.vdeck")
	testing.expect_value(t, len(host_args), 2)

	document2, _, _, host2, ok2 := parse_visideck_args({"--open", "a.vdeck"})
	defer delete(host2)
	testing.expect(t, ok2)
	testing.expect_value(t, document2, "a.vdeck")
	testing.expect_value(t, len(host2), 0)

	_, _, _, host3, ok3 := parse_visideck_args({"a.vdeck", "b.vdeck"})
	defer delete(host3)
	testing.expect(t, !ok3, "two documents are refused")

	_, _, _, host4, ok4 := parse_visideck_args({"a.vdeck", "--open", "b.vdeck"})
	defer delete(host4)
	testing.expect(t, !ok4, "a positional document and --open together are refused")
}

@(test)
test_host_option_operands_and_document :: proc(t: ^testing.T) {
	doc, _, _, host, ok := parse_visideck_args({"--final-frame", "report dir", "--reduced-motion", "slide deck", "--virtual-time", "350"})
	defer delete(host)
	options, valid := sdlhost.parse_cli_args(host[:])
	testing.expect(t, ok && valid && options.reduced_motion)
	testing.expect_value(t, doc, "slide deck")
	testing.expect_value(t, options.final_frame_dir, "report dir")
	testing.expect_value(t, options.virtual_time_ms, 350)

	empty, _, _, script, accepted := parse_visideck_args({"--script", "actions", "--trace", "log", "--final-frame", "out"})
	defer delete(script)
	run, parsed := sdlhost.parse_cli_args(script[:])
	testing.expect(t, accepted && parsed)
	testing.expect_value(t, empty, "")
	testing.expect_value(t, run.script_path, "actions")
	testing.expect_value(t, run.trace_path, "log")
}
