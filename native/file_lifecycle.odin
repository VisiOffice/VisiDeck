package main

import "core:os"
import "core:strings"
import exporter "../export"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

// File lifecycle: redo wiring lives with the commands in menu.odin;
// everything else about New, Open, unsaved changes, the close guard,
// the save chooser and recent files lives here, so that
// window.odin only gains the File_State field, its view IDs, the
// App hooks and the saved-revision baseline.
//
// Shortcuts. App.menu_shortcuts binds Dagda's standard chords to the
// File menu: Ctrl+S Save, Ctrl+Shift+S Save As, Ctrl+O Open and Ctrl+N
// New (Command on macOS). Dagda tells Save and Save As apart by Shift
// alone, so both are bound at once.

FILE_ID_NEW :: 0
FILE_ID_OPEN :: 1
FILE_ID_REDO :: 2
FILE_ID_PROMPT_SAVE :: 3
FILE_ID_PROMPT_DISCARD :: 4
FILE_ID_PROMPT_CANCEL :: 5
FILE_ID_RECENT_0 :: 6
FILE_ID_MESSAGE :: FILE_ID_RECENT_0 + RECENT_MAX
FILE_ID_PROMPT_LABEL :: FILE_ID_MESSAGE + 1
FILE_VIEW_ID_COUNT :: FILE_ID_PROMPT_LABEL + 1
RECENT_MAX :: 8
FILE_SHORTCUT_SLOTS :: 8

ROLE_FILE_PROMPT :: "file.prompt"
ROLE_FILE_PROMPT_SAVE :: "file.prompt_save"
ROLE_FILE_PROMPT_DISCARD :: "file.prompt_discard"
ROLE_FILE_PROMPT_CANCEL :: "file.prompt_cancel"
ROLE_FILE_RECENT :: "file.recent"
ROLE_FILE_MESSAGE :: "file.message"

File_Prompt :: enum {
	None,
	Guard,
	Recovery,
}

File_Pending :: enum {
	None,
	Close,
	New,
	Open,
}

Chooser_Mode :: enum {
	None,
	Picture,
	Open,
	Save,
	Guard_Save,
	Export_PDF,
	Export_PPTX,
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
	pending_path: [MAX_PATH]u8,
	pending_len:  int,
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
	combined:     []dagda.Canvas_Element,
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
	return redo_for_author(w, PERSON)
}

redo_for_author :: proc(w: ^Window, actor: deck.Actor) -> bool {
	if w.presenting {
		return false
	}
	index := deck.slide_index(w.doc, w.selected)
	result := deck.redo(w.doc, actor)
	if result.err != .None {
		return false
	}
	if result.restored_slide != 0 {
		w.selected = result.restored_slide
	} else if deck.slide_index(w.doc, w.selected) < 0 {
		order, count := deck.slide_order(w.doc)
		w.selected = order[clamp(index, 0, count - 1)]
	}
	return true
}

window_field_redo :: proc(user_data: rawptr, _: dagda.Object_Id) -> bool {
	return window_redo(user_data)
}

// Refresh shortcut IDs after the window assigns its controls.
file_sync :: proc(w: ^Window) {
	w.shortcuts[0] = {item_id = command_id(w, .Save)^, shortcut = .Save}
	w.shortcuts[1] = {item_id = command_id(w, .Save_As)^, shortcut = .Save_As}
	w.shortcuts[2] = {item_id = command_id(w, .Open)^, shortcut = .Open}
	w.shortcuts[3] = {item_id = command_id(w, .New)^, shortcut = .New}
	w.shortcuts[4] = {item_id=command_id(w,.Bold)^,shortcut=.Bold}
	w.shortcuts[5] = {item_id=command_id(w,.Italic)^,shortcut=.Italic}
	w.shortcuts[7] = {item_id=command_id(w,.Undo)^,shortcut=.Undo}
	w.shortcuts[6] = {item_id=command_id(w,.Underline)^,shortcut=.Underline}
}

// --- New and Open ---

file_request_new :: proc(w: ^Window) -> bool {
	if window_is_dirty(w) {
		file_set_message(w, "")
		w.file.pending = .New
		w.file.prompt = .Guard
		return true
	}
	file_do_new(w)
	return true
}

file_request_open :: proc(w: ^Window, path := "") -> bool {
	if w.choosing != .None || w.file.prompt != .None {
		return false
	}
	if len(path) > len(w.file.pending_path) {
		file_set_message(w, "That path is too long.")
		return true
	}
	file_set_message(w, "")
	if window_is_dirty(w) {
		w.file.pending_len = copy(w.file.pending_path[:], path)
		w.file.pending = .Open
		w.file.prompt = .Guard
		return true
	}
	return file_start_open(w, path)
}

file_start_open :: proc(w: ^Window, path: string) -> bool {
	if path != "" {
		file_do_open_path(w, path)
		return true
	}
	return window_choose_file(w, .Open)
}

// file_do_new replaces the deck with a fresh untitled one. The deck
// struct and the bridge keep their places; only the document goes.
file_do_new :: proc(w: ^Window) {
	fresh: deck.Deck
	if deck.init(&fresh, {"Quarterly results", "Next steps"}) != .None {
		return
	}
	deck.destroy(w.doc)
	w.doc^ = fresh
	recovery_watch(w)
	w.format.selection, w.format.typing, w.format.pending_id = {}, nil, 0
	w.appearance.pending_family,w.appearance.panel=nil,nil
	w.count = 0
	order, _ := deck.slide_order(w.doc)
	w.selected = order[0]
	window_adopt_path(w, "")
	w.save_tried = false
	w.save_error = .None
	w.export_tried = false
	w.export_error = .None
	w.status_is_export = false
	w.saved_revision = w.doc.revision
	w.file.prompt = .None
	w.file.pending = .None
	file_set_message(w, "")
	window_sync(w)
}

is_pptx :: proc(path: string) -> bool {
	return len(path) >= 5 && strings.equal_fold(path[len(path)-5:], ".pptx")
}

load_document_bytes :: proc(doc: ^deck.Deck, path: string, bytes: []u8) -> deck.Codec_Error {
	if is_pptx(path) {
		if exporter.import_pptx(doc, bytes) { return .None }
		return .Corrupt
	}
	return deck.load(doc, bytes)
}

// file_do_open_path opens the document at path over the live deck
// through the bridge, adopts the path, marks the deck clean and
// records the file as most recent. A failure changes nothing but
// the prompt's message.
file_do_open_path :: proc(w: ^Window, path: string) -> bool {
	if len(path) > len(w.path_buf) {
		file_set_message(w, "That path is too long.")
		return false
	}
	bytes, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		file_set_message(w, "Could not read that file.")
		return false
	}
	defer delete(bytes)
	if err := load_document_bytes(w.doc, path, bytes); err != .None {
		file_set_message(w, "That file is not a VisiDeck document this build can open.")
		return false
	}
	w.format.selection, w.format.typing, w.format.pending_id = {}, nil, 0
	w.appearance.pending_family,w.appearance.panel=nil,nil
	w.box.selected, w.box.drag = 0, {}
	imported := is_pptx(path)
	window_adopt_path(w, path)
	file_add_recent(w, w.path)
	if imported { window_adopt_path(w, "") }
	w.saved_revision = imported ? 0 : w.doc.revision
	w.save_tried = false
	w.save_error = .None
	w.export_tried = false
	w.export_error = .None
	w.status_is_export = false
	w.file.prompt = .None
	w.file.pending = .None
	file_set_message(w, "")
	window_sync(w)
	if !imported { recovery_offer(w) }
	return true
}

// --- The unsaved-changes guard ---

// window_close_request is App.on_close_request: true closes at
// once, false keeps the window open and the host rebuilds once, so
// the canvas below can ask. A clean deck closes; a dirty one asks.
window_close_request :: proc(user_data: rawptr) -> bool {
	w := (^Window)(user_data)
	if !window_is_dirty(w) {
		recovery_clear(w)
		return true
	}
	if w.choosing == .Guard_Save {
		return false
	}
	file_set_message(w, "")
	w.file.pending = .Close
	w.file.prompt = .Guard
	return false
}

file_release_close :: proc(w: ^Window) {
	w.file.prompt = .None
	w.file.pending = .None
	w.file.close_released = true
	if w.file.handle.id != 0 {
		_ = sdlhost.request_close(w.file.handle)
	}
}

file_execute_pending :: proc(w: ^Window) {
	pending := w.file.pending
	w.file.pending = .None
	w.file.prompt = .None
	switch pending {
	case .Close:
		file_release_close(w)
	case .New:
		file_do_new(w)
	case .Open:
		file_start_open(w, string(w.file.pending_path[:w.file.pending_len]))
	case .None:
	}
}

// Resume the requested operation only after the save completes.
file_guard_choice :: proc(w: ^Window, choice: Guard_Choice) -> bool {
	if w.file.prompt != .Guard || w.choosing != .None {
		return false
	}
	file_set_message(w, "")
	switch choice {
	case .Cancel:
		w.file.prompt = .None
		w.file.pending = .None
	case .Discard:
		recovery_clear(w)
		file_execute_pending(w)
	case .Save:
		if w.save == nil {
			file_set_message(w, "Saving is not available.")
		} else if window_can_save(w) {
			if err := window_save(w); err != .None {
				file_set_message(w, save_error_message(err))
			} else {
				file_execute_pending(w)
			}
		} else if !window_choose_file(w, .Guard_Save) {
			file_set_message(w, save_error_message(.Chooser_Failed))
		}
	}
	return true
}

file_prompt_add :: proc(out: []dagda.Canvas_Element, n: ^int, id: dagda.Object_Id, role: string, kind: dagda.Element_Kind, text: string, bounds: dagda.Rect) {
	if n^ < len(out) {
		out[n^] = {info = {id = id, role = role}, kind = kind, text = text, bounds = bounds}
		n^ += 1
	}
}

file_prompt_elements :: proc(w: ^Window, out: []dagda.Canvas_Element) -> (n: int) {
	stage := w.chrome.stage_rect
	if stage.width <= 0 || stage.height <= 0 {
		stage = {226, 72, 954, 512}
	}
	pad := f32(24)
	px := stage.x + pad
	pw := max(f32(240), stage.width - 2 * pad)
	bh := max(w.chrome.button_h, f32(32))
	msg_y := stage.y + stage.height - 28
	btn_y := msg_y - bh - 8
	lbl_y := btn_y - 32
	switch w.file.prompt {
	case .Recovery:
		n = recovery_elements(w, out)
	case .Guard:
		question := "Save changes before closing?"
		if w.file.pending == .New {
			question = "Save changes before starting a new deck?"
		} else if w.file.pending == .Open {
			question = "Save changes before opening another deck?"
		}
		file_prompt_add(out, &n, file_id(w, FILE_ID_PROMPT_LABEL), ROLE_FILE_PROMPT, .Label, question, {px, lbl_y, pw, 28})
		kind: dagda.Element_Kind = w.choosing == .None ? .Button : .Label
		bw := f32(120)
		file_prompt_add(out, &n, file_id(w, FILE_ID_PROMPT_SAVE), ROLE_FILE_PROMPT_SAVE, kind, SAVE_LABEL, {px, btn_y, bw, bh})
		file_prompt_add(out, &n, file_id(w, FILE_ID_PROMPT_DISCARD), ROLE_FILE_PROMPT_DISCARD, kind, "Discard", {px + bw + 8, btn_y, bw, bh})
		file_prompt_add(out, &n, file_id(w, FILE_ID_PROMPT_CANCEL), ROLE_FILE_PROMPT_CANCEL, kind, "Cancel", {px + 2 * (bw + 8), btn_y, bw, bh})
	case .None:
	}
	if file_message(w) != "" {
		file_prompt_add(out, &n, file_id(w, FILE_ID_MESSAGE), ROLE_FILE_MESSAGE, .Label, file_message(w), {px, msg_y, pw, 24})
		chrome_add_label_style(w, file_id(w, FILE_ID_MESSAGE), {
			box       = .None,
			color     = w.chrome.tokens.text_muted,
			font_size = w.chrome.small_px,
			align     = .Left,
			valign    = .Middle,
		})
	}
	return n
}

// file_action handles an activation of a guard, path or recent
// element. handled is false for any other ID.
file_action :: proc(w: ^Window, id: dagda.Object_Id) -> (changed: bool, handled: bool) {
	if w.file.prompt == .Recovery {
		return recovery_action(w, id), true
	}
	switch id {
	case file_id(w, FILE_ID_PROMPT_SAVE):
		return file_guard_choice(w, .Save), true
	case file_id(w, FILE_ID_PROMPT_DISCARD):
		return file_guard_choice(w, .Discard), true
	case file_id(w, FILE_ID_PROMPT_CANCEL):
		return file_guard_choice(w, .Cancel), true

	}
	if !w.presenting && w.file.prompt == .None && w.choosing == .None {
		for i in 0 ..< w.file.recent_count {
			if id == file_id(w, FILE_ID_RECENT_0 + i) {
				recent, _ := file_recent(w, i)
				return file_request_open(w, recent), true
			}
		}
	}
	return false, false
}

File_Attach :: struct {
	window: ^Window,
	canvas: sdlhost.Canvas_Proc,
	handle: dagda.Action_Handler,
	ready:  proc(user_data: rawptr, handle: sdlhost.Rebuild_Handle),
}

file_attach_state: File_Attach

file_canvas :: proc(user_data: rawptr) -> dagda.Canvas {
	base := file_attach_state.canvas(user_data)
	w := file_attach_state.window
	if w.file.prompt == .None && file_message(w) == "" && w.help.dialog == .None {
		return base
	}
	n := 0
	if w.file.prompt != .Recovery {
		n = copy(w.file.combined[:], base.elements)
	}
	n += file_prompt_elements(w, w.file.combined[n:])
	n += help_elements(w, w.file.combined[n:])
	return {size = base.size, elements = w.file.combined[:n]}
}

file_handle :: proc(user_data: rawptr, id: dagda.Object_Id, action: dagda.Action) -> bool {
	w := (^Window)(user_data)
	if action == .Activate {
		if changed, handled := help_action(w, id); handled {
			return changed
		}
		if changed, handled := file_action(w, id); handled {
			return changed
		}
	}
	if file_attach_state.handle == nil {
		return false
	}
	return file_attach_state.handle(user_data, id, action)
}

file_ready :: proc(user_data: rawptr, handle: sdlhost.Rebuild_Handle) {
	file_attach_state.window.file.handle = handle
	recovery_start(file_attach_state.window, handle)
	if file_attach_state.ready != nil {
		file_attach_state.ready(user_data, handle)
	}
}

// Attach the prompt and its actions after the chooser wraps the base canvas.
file_attach :: proc(app: ^sdlhost.App, window: rawptr) {
	file_attach_state.window = (^Window)(window)
	file_attach_state.canvas = app.canvas
	file_attach_state.handle = app.handle
	file_attach_state.ready = app.on_ready
	app.canvas = file_canvas
	app.handle = file_handle
	app.on_ready = file_ready
}
