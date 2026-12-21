#+test
package main

import "core:bytes"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "core:thread"
import "dagda:dagda"
import deck "../deck"

finish_due_write :: proc(w: ^Window, deadline: time.Tick) {
	recovery_flush_due(w, deadline)
	if writer := w.recovery.writer; writer != nil {
		thread.join(writer)
		recovery_flush(w)
	}
}

@(test)
test_recovery_debounce_and_save :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)
	path := fmt.aprintf("%s/document.vdeck", dir)
	defer delete(path)

	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	window_set_document(w, "", save_document)
	r: Recovery
	recovery_init(&r, w, dir)
	defer recovery_destroy(w)
	testing.expect(t, press(&f, f.b.object.id))
	testing.expect(t, present_enter(w, w.selected))
	testing.expect(t, present_exit(w))
	window_canvas(w)
	recovery_flush_due(w, time.tick_add(time.tick_now(), RECOVERY_DELAY))
	testing.expect(t, !r.pending && r.owned == "")

	previous: time.Tick
	for text, i in ([]string{"one", "two", "three"}) {
		testing.expect(t, window_commit(w, f.a.object.id, text))
		if i > 0 {
			// Even the previous edit's due frame is too early for this one.
			recovery_flush_due(w, previous)
		}
		previous = r.deadline
		recovery_flush_due(w, time.tick_add(r.deadline, -time.Millisecond))
		testing.expect(t, r.owned == "" && r.pending)
	}
	finish_due_write(w, r.deadline)
	if !testing.expect(t, r.owned != "" && !r.pending) {
		return
	}
	untitled := strings.clone(r.owned)
	defer delete(untitled)
	meta := fmt.aprintf("%s.json", untitled)
	defer delete(meta)
	encoded, _ := deck.save(w.doc)
	defer delete(encoded)
	actual, _ := os.read_entire_file(untitled, context.allocator)
	defer delete(actual)
	testing.expect(t, bytes.equal(actual, encoded))
	for name in ([2]string{untitled, meta}) {
		info, err := os.stat(name, context.allocator)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, info.mode, SAVE_TEMP_PERMISSIONS)
		os.file_info_delete(info, context.allocator)
	}
	before, _ := os.stat(untitled, context.allocator)
	defer os.file_info_delete(before, context.allocator)
	recovery_flush_due(w, time.tick_add(r.deadline, RECOVERY_DELAY))
	after, _ := os.stat(untitled, context.allocator)
	defer os.file_info_delete(after, context.allocator)
	testing.expect(t, after.inode == before.inode, "idle frames must not rewrite")

	testing.expect_value(t, window_save_as_chosen(w, dir, true), Save_Error.Not_A_File)
	testing.expect(t, os.exists(untitled) && os.exists(meta) && window_is_dirty(w))
	testing.expect_value(t, window_save_as_chosen(w, path, true), Save_Error.None)
	testing.expect(t, !os.exists(untitled) && !os.exists(meta) && !window_is_dirty(w))
	testing.expect(t, window_commit(w, f.a.object.id, "named"))
	finish_due_write(w, r.deadline)
	prefix := recovery_prefix(path)
	defer delete(prefix)
	_, name := os.split_path(r.owned)
	testing.expect(t, strings.has_prefix(name, prefix))
	named := strings.clone(r.owned)
	defer delete(named)
	w.save = proc(_: ^deck.Deck, _: string) -> Save_Error { return .Write_Failed }
	testing.expect_value(t, window_save(w), Save_Error.Write_Failed)
	testing.expect(t, os.exists(named) && window_is_dirty(w))
	w.save = save_document
	testing.expect_value(t, window_save(w), Save_Error.None)
	testing.expect(t, !os.exists(named) && !window_is_dirty(w))
}

@(test)
test_recovery_ownership_age_and_corruption :: proc(t: ^testing.T) {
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
	testing.expect_value(t, save_document(w.doc, path), Save_Error.None)
	window_set_document(w, path, save_document)
	r: Recovery
	recovery_init(&r, w, dir)
	defer recovery_destroy(w)

	testing.expect(t, window_commit(w, f.a.object.id, "from a crashed window"))
	finish_due_write(w, r.deadline)
	if !testing.expect(t, r.owned != "") {
		return
	}
	copy_path := r.owned
	r.owned = "" // simulate a different window discovering that pair
	defer delete(copy_path)
	meta_path := fmt.aprintf("%s.json", copy_path)
	defer delete(meta_path)
	recovery_offer(w)
	testing.expect(t, r.offer == "" && os.exists(copy_path), "a live owner's copy stays private")

	meta := Recovery_Metadata{path, 2_147_483_647, time.time_to_unix_nano(time.now())}
	data, _ := json.marshal(meta)
	defer delete(data)
	testing.expect_value(t, save_atomic_bytes(meta_path, data, true, SAVE_TEMP_PERMISSIONS), Save_Error.None)
	early := time.Time{}
	testing.expect_value(t, os.chtimes(path, early, early), nil)
	testing.expect(t, file_do_open_path(w, path))
	testing.expect(t, w.file.prompt == .Recovery && !r.corrupt && !r.pending)
	testing.expect(t, recovery_action(w, file_id(w, FILE_ID_PROMPT_CANCEL)))
	testing.expect(t, os.exists(copy_path) && window_close_request(w))

	// A replacement while the prompt is open must be checked separately.
	recovery_offer(w)
	testing.expect(t, !r.corrupt && r.prepared.data != nil)
	junk := []u8{0, 1, 2}
	testing.expect_value(t, save_atomic_bytes(copy_path, junk, true, SAVE_TEMP_PERMISSIONS), Save_Error.None)
	testing.expect(t, recovery_action(w, file_id(w, FILE_ID_PROMPT_SAVE)))
	testing.expect(t, w.file.prompt == .Recovery && r.corrupt)
	elements: [8]dagda.Canvas_Element
	testing.expect_value(t, file_prompt_elements(w, elements[:]), 4)
	testing.expect(t, strings.contains(elements[2].text, "corrupt"))
	testing.expect_value(t, elements[3].info.role, "recovery.discard")
	testing.expect(t, !recovery_action(w, file_id(w, FILE_ID_PROMPT_SAVE)))
	testing.expect(t, !recovery_action(w, file_id(w, FILE_ID_PROMPT_CANCEL)))
	testing.expect(t, !window_is_dirty(w))
	expect_text(t, &f, f.a.object.id, FIRST)
	testing.expect(t, recovery_action(w, file_id(w, FILE_ID_PROMPT_DISCARD)))
	testing.expect(t, !os.exists(copy_path) && !os.exists(meta_path))

	testing.expect_value(t, save_atomic_bytes(meta_path, data, true, SAVE_TEMP_PERMISSIONS), Save_Error.None)
	testing.expect_value(t, save_atomic_bytes(copy_path, junk, true, SAVE_TEMP_PERMISSIONS), Save_Error.None)
	testing.expect_value(t, os.chtimes(path, time.now(), time.now()), nil)
	testing.expect_value(t, os.chtimes(copy_path, early, early), nil)
	recovery_offer(w)
	testing.expect(t, r.offer == "" && !os.exists(copy_path) && !os.exists(meta_path))
}

@(test)
test_recovery_newest_untitled_and_guard_discard :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok {
		return
	}
	defer scratch_done(dir)
	f: Fixture
	if !start(t, &f) {
		return
	}
	defer deck.destroy(&f.doc)
	w := &f.window
	window_set_document(w, "", save_document)
	r: Recovery
	recovery_init(&r, w, dir)
	defer recovery_destroy(w)

	// Make two dead sessions with distinct, deterministic modification times.
	doc, _ := deck.save(w.doc)
	defer delete(doc)
	newest := ""
	defer delete(newest)
	for i in 1 ..= 2 {
		path := fmt.aprintf("%s/untitled-2147483647-%d.vdeck", dir, i)
		defer delete(path)
		side := fmt.aprintf("%s.json", path)
		defer delete(side)
		meta := Recovery_Metadata{"", 2_147_483_647, i64(i)*1_000_000_000}
		data, _ := json.marshal(meta)
		defer delete(data)
		testing.expect_value(t, save_atomic_bytes(side, data, true, SAVE_TEMP_PERMISSIONS), Save_Error.None)
		testing.expect_value(t, save_atomic_bytes(path, doc, true, SAVE_TEMP_PERMISSIONS), Save_Error.None)
		ts := time.unix(i64(i), 0)
		testing.expect_value(t, os.chtimes(path, ts, ts), nil)
		if i == 2 {
			newest = strings.clone(path)
		}
	}
	recovery_offer(w)
	testing.expect_value(t, r.offer, newest)
	testing.expect(t, recovery_action(w, file_id(w, FILE_ID_PROMPT_SAVE)))
	testing.expect(t, window_is_dirty(w) && !os.exists(newest) && os.exists(r.owned))
	testing.expect_value(t, shown(t, w, w.save_status_id).text, "Recovered, not saved yet")
	testing.expect(t, file_request_new(w))
	testing.expect(t, file_guard_choice(w, .Cancel))
	testing.expect(t, os.exists(r.owned))
	owned := strings.clone(r.owned)
	defer delete(owned)
	testing.expect(t, file_request_new(w))
	testing.expect(t, file_guard_choice(w, .Discard))
	testing.expect(t, !os.exists(owned) && !window_is_dirty(w))
	testing.expect_value(t, w.file.prompt, File_Prompt.None)

	// A fresh deck has a new observer. Discarding an Open cancels any
	// scheduled write even if the chosen file no longer exists.
	title, _ := deck.find_title(w.doc, w.selected, deck.ROLE_TITLE)
	testing.expect(t, window_commit(w, title.object.id, "new draft"))
	finish_due_write(w, r.deadline)
	if !testing.expect(t, os.exists(r.owned)) {
		return
	}
	second := strings.clone(r.owned)
	defer delete(second)
	testing.expect(t, window_commit(w, title.object.id, "later change"))
	testing.expect(t, file_request_open(w, "no-such-saved-deck"))
	testing.expect(t, file_guard_choice(w, .Discard))
	finish_due_write(w, r.deadline)
	testing.expect(t, !os.exists(second) && r.owned == "" && !r.pending)

	// The remaining older orphan has a damaged sidecar. Its filename still
	// identifies the dead owner, but its document must never be restored.
	old_side := fmt.aprintf("%s/untitled-2147483647-1.vdeck.json", dir)
	defer delete(old_side)
	testing.expect_value(t, save_atomic_bytes(old_side, []u8{0}, true, SAVE_TEMP_PERMISSIONS), Save_Error.None)
	recovery_offer(w)
	testing.expect(t, r.corrupt && w.file.prompt == .Recovery)
	testing.expect(t, !recovery_action(w, file_id(w, FILE_ID_PROMPT_SAVE)))
	testing.expect(t, recovery_action(w, file_id(w, FILE_ID_PROMPT_DISCARD)))
	testing.expect(t, !os.exists(old_side))
}

@(test)
test_recovery_snapshot_edits_and_clear :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok { return }
	defer scratch_done(dir)
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	r: Recovery
	recovery_init(&r, w, dir)
	defer recovery_destroy(w)

	testing.expect(t, window_commit(w, f.a.object.id, "first snapshot"))
	expected, err := deck.save(w.doc)
	defer delete(expected)
	testing.expect_value(t, err, deck.Codec_Error.None)
	recovery_flush_due(w, r.deadline)
	if !testing.expect(t, r.writer != nil) { return }
	testing.expect(t, window_commit(w, f.a.object.id, "newer edit"))
	thread.join(r.writer)
	recovery_flush(w)
	actual, read_err := os.read_entire_file(r.owned, context.allocator)
	defer delete(actual)
	testing.expect(t, read_err == nil && bytes.equal(actual, expected) && r.pending)

	// Clearing before the window receives the second write's completion
	// must also work if its last rename raced the clear.
	recovery_flush_due(w, r.deadline)
	if !testing.expect(t, r.writer != nil) { return }
	path := strings.clone(r.owned)
	defer delete(path)
	side := fmt.aprintf("%s.json", path)
	defer delete(side)
	recovery_clear(w)
	thread.join(r.writer)
	recovery_flush(w)
	testing.expect(t, !os.exists(path) && !os.exists(side) && r.owned == "" && !r.pending)
}

@(test)
invalid_pending_picture_preserves_the_last_good_recovery :: proc(t: ^testing.T) {
	dir, ok := scratch(t)
	if !ok { return }
	defer scratch_done(dir)
	f: Fixture
	if !start(t, &f) { return }
	defer deck.destroy(&f.doc)
	w := &f.window
	r: Recovery
	recovery_init(&r, w, dir)
	defer recovery_destroy(w)
	if !testing.expect(t, window_commit(w, f.a.object.id, "recover this edit")) { return }
	finish_due_write(w, r.deadline)
	before, err := os.read_entire_file(r.owned, context.allocator)
	defer delete(before)
	if !testing.expect_value(t, err, nil) { return }

	_, insert_err := deck.insert_shape(w.doc, w.selected, default_shape(.Picture), PERSON, #load("../tests/fixtures/shape-tile.png", []u8))
	if !testing.expect_value(t, insert_err, deck.Error.None) { return }
	// Simulate a deferred image whose payload fails the decoder.
	w.doc.pictures[0].bytes[12] = 'X'
	w.doc.pictures[0].validation = .Pending
	finish_due_write(w, r.deadline)
	testing.expect_value(t, file_message(w), CORRUPT_PICTURE_MESSAGE)
	testing.expect_value(t, w.doc.pictures[0].validation, deck.Picture_Validation.Invalid)
	after, read_err := os.read_entire_file(r.owned, context.allocator)
	defer delete(after)
	testing.expect_value(t, read_err, nil)
	testing.expect(t, bytes.equal(before, after))
}
