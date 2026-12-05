package main

import "core:os"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"
import bridge "../edit_bridge"

// File lifecycle: redo wiring lives with the commands in menu.odin;
// everything else about New, Open, unsaved changes, the close guard,
// the in-window path field and recent files lives here, so that
// window.odin only gains the File_State field, its view IDs, the
// App hooks and the saved-revision baseline.
//
// Shortcuts. Dagda v0.3.1's App.menu_shortcuts binds only its
// Standard_Shortcut chords: Print, Save and Find (Ctrl/Cmd+P/S/F),
// and a chord with Shift never matches. Ctrl+S therefore binds to
// Save below. There is no Dagda chord for Ctrl+Shift+S, Ctrl+O or
// Ctrl+N in this pin: binding Save As, Open or New to .Save would
// collide with Save and Dagda suppresses both items, so their slots
// stay .None until Dagda offers those chords. New, Open and Save As
// are still one activation away in the File menu (and by driver).

FILE_ID_NEW :: 0
FILE_ID_OPEN :: 1
FILE_ID_REDO :: 2
FILE_ID_PROMPT_SAVE :: 3
FILE_ID_PROMPT_DISCARD :: 4
FILE_ID_PROMPT_CANCEL :: 5
FILE_ID_PATH_FIELD :: 6
FILE_ID_PATH_OK :: 7
FILE_ID_PATH_CANCEL :: 8
FILE_ID_RECENT_0 :: 9
FILE_ID_MESSAGE :: 17
FILE_ID_PROMPT_LABEL :: 18
FILE_VIEW_ID_COUNT :: 19
RECENT_MAX :: 8
FILE_SHORTCUT_SLOTS :: 4

ROLE_FILE_PROMPT :: "file.prompt"
ROLE_FILE_PROMPT_SAVE :: "file.prompt_save"
ROLE_FILE_PROMPT_DISCARD :: "file.prompt_discard"
ROLE_FILE_PROMPT_CANCEL :: "file.prompt_cancel"
ROLE_FILE_PATH :: "file.path"
ROLE_FILE_PATH_OK :: "file.path_ok"
ROLE_FILE_PATH_CANCEL :: "file.path_cancel"
ROLE_FILE_RECENT :: "file.recent"
ROLE_FILE_MESSAGE :: "file.message"

File_Prompt :: enum {
	None,
	Guard,
	Path,
}

File_Pending :: enum {
	None,
	Close,
	New,
	Open,
}

File_Path_Mode :: enum {
	None,
	Open,
	Save,
}

Guard_Choice :: enum {
	Save,
	Discard,
	Cancel,
}

File_State :: struct {
	view_ids:     [FILE_VIEW_ID_COUNT]dagda.Object_Id,
	prompt:       File_Prompt,
	pending:      File_Pending,
	path_mode:    File_Path_Mode,
	path_buf:     [MAX_PATH]u8,
	path_len:     int,
	message_buf:  [160]u8,
	message_len:  int,
	recent_buf:   [RECENT_MAX][MAX_PATH]u8,
	recent_len:   [RECENT_MAX]int,
	recent_count: int,
	handle:       sdlhost.Rebuild_Handle,
	// Set when a deferred close has been released (Save or Discard on
	// a close guard). In a live window file_release_close also calls
	// sdlhost.request_close; tests read this flag without a host.
	close_released: bool,
	combined:     [ELEMENT_COUNT + 32]dagda.Canvas_Element,
}

file_id :: proc(w: ^Window, slot: int) -> dagda.Object_Id {
	return w.file.view_ids[slot]
}

// window_is_dirty is the unsaved-changes test: the deck has moved
// since the revision the last successful save, open or new deck
// started from. window_save and window_save_as_chosen now record
// saved_revision only on success, and window_set_document records
// the opened deck's revision, so those are the only baselines.
window_is_dirty :: proc(w: ^Window) -> bool {
	return w.doc.revision != w.saved_revision
}

file_path_text :: proc(w: ^Window) -> string {
	return string(w.file.path_buf[:w.file.path_len])
}

file_set_path_text :: proc(w: ^Window, text: string) -> bool {
	if len(text) > len(w.file.path_buf) {
		return false
	}
	w.file.path_len = copy(w.file.path_buf[:], text)
	return true
}

file_message :: proc(w: ^Window) -> string {
	return string(w.file.message_buf[:w.file.message_len])
}

file_set_message :: proc(w: ^Window, text: string) {
	w.file.message_len = copy(w.file.message_buf[:], text)
}

file_recent :: proc(w: ^Window, index: int) -> (string, bool) {
	if index < 0 || index >= w.file.recent_count {
		return "", false
	}
	return string(w.file.recent_buf[index][:w.file.recent_len[index]]), true
}

// file_add_recent puts path at the front of the recent-files list:
// most recent first, no duplicates, RECENT_MAX entries.
file_add_recent :: proc(w: ^Window, path: string) {
	if path == "" || len(path) > MAX_PATH {
		return
	}
	at := -1
	for i in 0 ..< w.file.recent_count {
		if string(w.file.recent_buf[i][:w.file.recent_len[i]]) == path {
			at = i
			break
		}
	}
	if at < 0 {
		if w.file.recent_count < RECENT_MAX {
			w.file.recent_count += 1
		}
		at = w.file.recent_count - 1
	}
	for i := at; i > 0; i -= 1 {
		w.file.recent_buf[i] = w.file.recent_buf[i - 1]
		w.file.recent_len[i] = w.file.recent_len[i - 1]
	}
	w.file.recent_len[0] = copy(w.file.recent_buf[0][:], path)
}

// --- Redo hooks for Dagda's App ---

// window_redo is App.on_redo: Primary+Shift+Z (and Ctrl+Y on
// Windows) outside a focused field. window_field_redo is
// App.on_text_redo, which a focused field routes redo to instead.
// Both redo the desktop author's most recent undo, whatever field
// the change was in, exactly as window_field_undo ignores its field.
window_redo :: proc(user_data: rawptr) -> bool {
	w := (^Window)(user_data)
	return deck.redo(w.doc, PERSON).err == .None
}

window_field_redo :: proc(user_data: rawptr, _: dagda.Object_Id) -> bool {
	return window_redo(user_data)
}

// file_sync runs in the frame builder (from menus_sync): it keeps
// the App.menu_shortcuts backing array pointing at the current menu
// item IDs and, while the path field is shown, keeps it in the
// host's editable list in a spare slot window_sync leaves repeating
// the first title.
file_sync :: proc(w: ^Window) {
	w.shortcuts[0] = {item_id = command_id(w, .Save)^, shortcut = .Save}
	w.shortcuts[1] = {item_id = command_id(w, .Save_As)^, shortcut = .None}
	w.shortcuts[2] = {item_id = command_id(w, .Open)^, shortcut = .None}
	w.shortcuts[3] = {item_id = command_id(w, .New)^, shortcut = .None}
	last := len(w.editable) - 1
	if w.file.prompt == .Path {
		w.editable[last] = file_id(w, FILE_ID_PATH_FIELD)
	} else if w.editable[last] == file_id(w, FILE_ID_PATH_FIELD) && w.count > 0 {
		w.editable[last] = w.fields[0].title
	}
}

// --- New and Open ---

file_show_path :: proc(w: ^Window, mode: File_Path_Mode) {
	w.file.prompt = .Path
	w.file.path_mode = mode
	file_set_message(w, "")
	if w.path != "" {
		file_set_path_text(w, w.path)
	} else if recent, ok := file_recent(w, 0); ok {
		file_set_path_text(w, recent)
	} else {
		file_set_path_text(w, "")
	}
}

file_request_new :: proc(w: ^Window) -> bool {
	if window_is_dirty(w) {
		w.file.pending = .New
		w.file.prompt = .Guard
		return true
	}
	file_do_new(w)
	return true
}

file_request_open :: proc(w: ^Window) -> bool {
	if window_is_dirty(w) {
		w.file.pending = .Open
		w.file.prompt = .Guard
		return true
	}
	file_show_path(w, .Open)
	return true
}

// file_do_new replaces the deck with a fresh untitled one. The deck
// struct and the bridge keep their places; only the document goes.
file_do_new :: proc(w: ^Window) {
	deck.destroy(w.doc)
	if deck.init(w.doc, {"Quarterly results", "Next steps"}) != .None {
		return
	}
	_ = bridge.init(&w.bridge, w.doc)
	order, _ := deck.slide_order(w.doc)
	w.selected = order[0]
	window_adopt_path(w, "")
	w.save_tried = false
	w.save_error = .None
	w.saved_revision = w.doc.revision
	w.file.prompt = .None
	w.file.pending = .None
	w.file.path_mode = .None
	window_sync(w)
}

// file_do_open_path opens the document at path over the live deck
// through the bridge, adopts the path, marks the deck clean and
// records the file as most recent. A failure changes nothing but
// the prompt's message.
file_do_open_path :: proc(w: ^Window, path: string) -> bool {
	bytes, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		file_set_message(w, "Could not read that file.")
		return false
	}
	defer delete(bytes)
	if err := bridge.open(&w.bridge, bytes); err != .None {
		file_set_message(w, "That file is not a VisiDeck document this build can open.")
		return false
	}
	if !window_adopt_path(w, path) {
		file_set_message(w, "That path is too long.")
		return false
	}
	w.saved_revision = w.doc.revision
	w.save_tried = false
	w.save_error = .None
	file_add_recent(w, path)
	w.file.prompt = .None
	w.file.pending = .None
	w.file.path_mode = .None
	file_set_message(w, "")
	window_sync(w)
	return true
}

// --- The unsaved-changes guard ---

// window_close_request is App.on_close_request: true closes at
// once, false keeps the window open and the host rebuilds once, so
// the canvas below can ask. A clean deck closes; a dirty one asks.
window_close_request :: proc(user_data: rawptr) -> bool {
	w := (^Window)(user_data)
	if !window_is_dirty(w) {
		return true
	}
	w.file.pending = .Close
	w.file.prompt = .Guard
	return false
}

file_release_close :: proc(w: ^Window) {
	w.file.prompt = .None
	w.file.pending = .None
	w.file.path_mode = .None
	w.file.close_released = true
	if w.file.handle.id != 0 {
		_ = sdlhost.request_close(w.file.handle)
	}
}

file_execute_pending :: proc(w: ^Window) {
	pending := w.file.pending
	w.file.pending = .None
	w.file.prompt = .None
	w.file.path_mode = .None
	switch pending {
	case .Close:
		file_release_close(w)
	case .New:
		file_do_new(w)
	case .Open:
		file_show_path(w, .Open)
	case .None:
	}
}

// file_guard_choice is what the guard's three buttons do. Save
// writes first (through the in-window path field when the deck has
// no file yet) and only then lets the pending action proceed.
file_guard_choice :: proc(w: ^Window, choice: Guard_Choice) -> bool {
	switch choice {
	case .Cancel:
		w.file.prompt = .None
		w.file.pending = .None
		w.file.path_mode = .None
		return true
	case .Discard:
		file_execute_pending(w)
		return true
	case .Save:
		if window_can_save(w) {
			if window_save(w) == .None && !window_is_dirty(w) {
				file_execute_pending(w)
			}
			return true
		}
		// No file yet: ask where, in the window, then proceed.
		w.file.prompt = .Path
		w.file.path_mode = .Save
		file_set_path_text(w, w.path)
		file_set_message(w, "")
		return true
	}
	return false
}

// file_path_confirm runs the path field's confirm button: open the
// typed document, or save to the typed path and then proceed with
// whatever the guard was holding.
file_path_confirm :: proc(w: ^Window) -> bool {
	path := file_path_text(w)
	if path == "" {
		file_set_message(w, "Enter a path.")
		return false
	}
	switch w.file.path_mode {
	case .Open:
		return file_do_open_path(w, path)
	case .Save:
		if w.save == nil {
			file_set_message(w, "Saving is not available.")
			return false
		}
		if err := w.save(w.doc, path); err != .None {
			file_set_message(w, save_error_message(err))
			return false
		}
		window_adopt_path(w, path)
		w.save_error = .None
		w.save_tried = true
		w.saved_revision = w.doc.revision
		file_add_recent(w, path)
		w.file.prompt = .None
		w.file.path_mode = .None
		file_set_message(w, "")
		file_execute_pending(w)
		return true
	case .None:
		return false
	}
	return false
}

// --- Showing the guard and the path field, and reaching them ---

PROMPT_LABEL_BOUNDS :: dagda.Rect{x = 360, y = 448, width = 804, height = 28}
PROMPT_SAVE_BOUNDS :: dagda.Rect{x = 360, y = 484, width = 140, height = 36}
PROMPT_DISCARD_BOUNDS :: dagda.Rect{x = 508, y = 484, width = 140, height = 36}
PROMPT_CANCEL_BOUNDS :: dagda.Rect{x = 656, y = 484, width = 140, height = 36}
PATH_FIELD_BOUNDS :: dagda.Rect{x = 360, y = 484, width = 560, height = 36}
PATH_OK_BOUNDS :: dagda.Rect{x = 928, y = 484, width = 108, height = 36}
PATH_CANCEL_BOUNDS :: dagda.Rect{x = 1044, y = 484, width = 120, height = 36}
FILE_MESSAGE_BOUNDS :: dagda.Rect{x = 360, y = 528, width = 804, height = 28}
RECENT_ROW :: dagda.Rect{x = 16, y = 80, width = 328, height = 36}

file_prompt_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	add :: proc(out: []dagda.Canvas_Element, n: ^int, id: dagda.Object_Id, role: string, kind: dagda.Element_Kind, text: string, bounds: dagda.Rect) {
		if n^ < len(out) {
			out[n^] = {info = {id = id, role = role}, kind = kind, text = text, bounds = bounds}
			n^ += 1
		}
	}
	switch w.file.prompt {
	case .Guard:
		question := "Save changes before closing?"
		if w.file.pending == .New {
			question = "Save changes before starting a new deck?"
		} else if w.file.pending == .Open {
			question = "Save changes before opening another deck?"
		}
		add(out, &n, file_id(w, FILE_ID_PROMPT_LABEL), ROLE_FILE_PROMPT, .Label, question, PROMPT_LABEL_BOUNDS)
		add(out, &n, file_id(w, FILE_ID_PROMPT_SAVE), ROLE_FILE_PROMPT_SAVE, .Button, SAVE_LABEL, PROMPT_SAVE_BOUNDS)
		add(out, &n, file_id(w, FILE_ID_PROMPT_DISCARD), ROLE_FILE_PROMPT_DISCARD, .Button, "Discard", PROMPT_DISCARD_BOUNDS)
		add(out, &n, file_id(w, FILE_ID_PROMPT_CANCEL), ROLE_FILE_PROMPT_CANCEL, .Button, "Cancel", PROMPT_CANCEL_BOUNDS)
	case .Path:
		label := w.file.path_mode == .Save ? "Save the deck as" : "Open a deck"
		confirm := w.file.path_mode == .Save ? SAVE_LABEL : OPEN_LABEL
		add(out, &n, file_id(w, FILE_ID_PROMPT_LABEL), ROLE_FILE_PROMPT, .Label, label, PROMPT_LABEL_BOUNDS)
		add(out, &n, file_id(w, FILE_ID_PATH_FIELD), ROLE_FILE_PATH, .Label, file_path_text(w), PATH_FIELD_BOUNDS)
		add(out, &n, file_id(w, FILE_ID_PATH_OK), ROLE_FILE_PATH_OK, .Button, confirm, PATH_OK_BOUNDS)
		add(out, &n, file_id(w, FILE_ID_PATH_CANCEL), ROLE_FILE_PATH_CANCEL, .Button, "Cancel", PATH_CANCEL_BOUNDS)
		if w.file.path_mode == .Open {
			for i in 0 ..< w.file.recent_count {
				recent, _ := file_recent(w, i)
				row := RECENT_ROW
				row.y += f32(i) * OUTLINE_ROW_STEP
				add(out, &n, file_id(w, FILE_ID_RECENT_0 + i), ROLE_FILE_RECENT, .Button, recent, row)
			}
		}
	case .None:
	}
	if w.file.prompt != .None && file_message(w) != "" {
		add(out, &n, file_id(w, FILE_ID_MESSAGE), ROLE_FILE_MESSAGE, .Label, file_message(w), FILE_MESSAGE_BOUNDS)
	}
	return n
}

// file_action handles an activation of a guard, path or recent
// element. handled is false for any other ID.
file_action :: proc(w: ^Window, id: dagda.Object_Id) -> (changed: bool, handled: bool) {
	switch id {
	case file_id(w, FILE_ID_PROMPT_SAVE):
		return file_guard_choice(w, .Save), true
	case file_id(w, FILE_ID_PROMPT_DISCARD):
		return file_guard_choice(w, .Discard), true
	case file_id(w, FILE_ID_PROMPT_CANCEL):
		return file_guard_choice(w, .Cancel), true
	case file_id(w, FILE_ID_PATH_OK):
		return file_path_confirm(w), true
	case file_id(w, FILE_ID_PATH_CANCEL):
		return file_path_cancel(w), true
	}
	if w.file.prompt == .Path && w.file.path_mode == .Open {
		for i in 0 ..< w.file.recent_count {
			if id == file_id(w, FILE_ID_RECENT_0 + i) {
				recent, _ := file_recent(w, i)
				file_set_path_text(w, recent)
				return file_path_confirm(w), true
			}
		}
	}
	return false, false
}

File_Attach :: struct {
	window: ^Window,
	canvas: sdlhost.Canvas_Proc,
	handle: dagda.Action_Handler,
	commit: sdlhost.Text_Commit_Handler,
	ready:  proc(user_data: rawptr, handle: sdlhost.Rebuild_Handle),
}

file_attach_state: File_Attach

file_canvas :: proc(user_data: rawptr) -> dagda.Canvas {
	base := file_attach_state.canvas(user_data)
	w := file_attach_state.window
	if w.file.prompt == .None {
		return base
	}
	n := copy(w.file.combined[:], base.elements)
	n += file_prompt_elements(w, w.file.combined[n:])
	return {size = base.size, elements = w.file.combined[:n]}
}

file_handle :: proc(user_data: rawptr, id: dagda.Object_Id, action: dagda.Action) -> bool {
	w := (^Window)(user_data)
	if action == .Activate {
		if changed, handled := file_action(w, id); handled {
			return changed
		}
	}
	if file_attach_state.handle == nil {
		return false
	}
	return file_attach_state.handle(user_data, id, action)
}

file_commit :: proc(user_data: rawptr, id: dagda.Object_Id, new_text: string) -> bool {
	w := (^Window)(user_data)
	if id == file_id(w, FILE_ID_PATH_FIELD) {
		return file_set_path_text(w, new_text)
	}
	if file_attach_state.commit == nil {
		return false
	}
	return file_attach_state.commit(user_data, id, new_text)
}

file_ready :: proc(user_data: rawptr, handle: sdlhost.Rebuild_Handle) {
	file_attach_state.window.file.handle = handle
	if file_attach_state.ready != nil {
		file_attach_state.ready(user_data, handle)
	}
}

// file_attach wraps the app's canvas, action handler, text commit
// and ready callbacks so the guard and the path field can be shown
// and reached, in the same way save_as_attach wraps the chooser's
// answer in. Call it after save_as_attach.
file_attach :: proc(app: ^sdlhost.App, window: rawptr) {
	file_attach_state.window = (^Window)(window)
	file_attach_state.canvas = app.canvas
	file_attach_state.handle = app.handle
	file_attach_state.commit = app.text_edit.on_commit
	file_attach_state.ready = app.on_ready
	app.canvas = file_canvas
	app.handle = file_handle
	app.text_edit.on_commit = file_commit
	app.on_ready = file_ready
}

file_path_cancel :: proc(w: ^Window) -> bool {
	if w.file.path_mode == .Save && w.file.pending != .None {
		w.file.prompt = .Guard
	} else {
		w.file.prompt = .None
		w.file.pending = .None
	}
	w.file.path_mode = .None
	return true
}
