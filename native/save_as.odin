package main

import "base:runtime"
import "core:strings"
import "core:sync"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import sdl "vendor:sdl3"

// Open and Save As share one SDL file dialog at a time. SDL may call
// back on another thread. Park a copy of the answer under the mutex,
// then let the next canvas rebuild open or save on the window thread.
Save_As_Answer :: struct {
	mu:      sync.Mutex,
	handle:  sdlhost.Rebuild_Handle,
	live:    bool,
	pending: bool,
	chosen:  bool,
	failed:  bool,
	path:    string,
	window:  ^Window,
	canvas:  proc(user_data: rawptr) -> dagda.Canvas,
	ready:   proc(user_data: rawptr, handle: sdlhost.Rebuild_Handle),
}

save_as_answer: Save_As_Answer

DOCUMENT_FILTERS := [1]sdl.DialogFileFilter{{name = "VisiDeck document", pattern = "visideck"}}

// save_as_deliver parks an answer for the window: a chosen path
// (copied), a cancel, or failed = true if the chooser did not open.
save_as_deliver :: proc(path: string, chosen: bool, failed := false) {
	sync.lock(&save_as_answer.mu)
	delete(save_as_answer.path)
	save_as_answer.path = strings.clone(path)
	save_as_answer.chosen = chosen
	save_as_answer.failed = failed
	save_as_answer.pending = true
	handle, live := save_as_answer.handle, save_as_answer.live
	sync.unlock(&save_as_answer.mu)
	if live {
		_ = sdlhost.request_rebuild(handle)
	}
}

save_as_dialog_answered :: proc "c" (_: rawptr, files: [^]cstring, _: i32) {
	context = runtime.default_context()
	switch {
	case files == nil:
		// SDL could not show a chooser at all.
		save_as_deliver("", false, failed = true)
	case files[0] == nil:
		save_as_deliver("", false)
	case:
		save_as_deliver(string(files[0]), true)
	}
}

// choose_with_dialog is the window's Choose_Proc in the application.
choose_with_dialog :: proc(w: ^Window, current: string) -> bool {
	start: cstring
	if current != "" {
		start = strings.clone_to_cstring(current, context.temp_allocator)
	}
	filters := raw_data(DOCUMENT_FILTERS[:])
	parent := sdl.GetKeyboardFocus()
	switch w.choosing {
	case .Open:
		sdl.ShowOpenFileDialog(save_as_dialog_answered, nil, parent, filters, len(DOCUMENT_FILTERS), start, false)
	case .Save, .Guard_Save:
		sdl.ShowSaveFileDialog(save_as_dialog_answered, nil, parent, filters, len(DOCUMENT_FILTERS), start)
	case .None:
		return false
	}
	return true
}

save_as_ready :: proc(user_data: rawptr, handle: sdlhost.Rebuild_Handle) {
	sync.lock(&save_as_answer.mu)
	save_as_answer.handle = handle
	save_as_answer.live = true
	sync.unlock(&save_as_answer.mu)
	if save_as_answer.ready != nil {
		save_as_answer.ready(user_data, handle)
	}
}

// save_as_canvas hands a parked answer to the window, then describes
// the window as usual.
save_as_canvas :: proc(user_data: rawptr) -> dagda.Canvas {
	sync.lock(&save_as_answer.mu)
	pending, chosen, failed, path := save_as_answer.pending, save_as_answer.chosen, save_as_answer.failed, save_as_answer.path
	save_as_answer.pending = false
	save_as_answer.path = ""
	sync.unlock(&save_as_answer.mu)
	if pending {
		window_file_chosen(save_as_answer.window, path, chosen, failed)
		delete(path)
	}
	return save_as_answer.canvas(user_data)
}

window_file_chosen :: proc(w: ^Window, path: string, chosen, failed: bool) {
	switch w.choosing {
	case .Open:
		w.choosing = .None
		if failed {
			file_set_message(w, "Could not show the file chooser.")
		} else if chosen && w.file.prompt == .None {
			// A driver can edit the deck while the platform dialog is open.
			if w.doc.revision != w.chooser_revision && window_is_dirty(w) {
				file_request_open(w, path)
			} else {
				file_do_open_path(w, path)
			}
		}
	case .Save, .Guard_Save:
		guarded := w.choosing == .Guard_Save
		err := window_save_as_chosen(w, path, chosen)
		if failed {
			err = .Chooser_Failed
			w.save_error = err
			w.save_tried = true
		}
		if guarded {
			if err != .None {
				file_set_message(w, save_error_message(err))
			} else if chosen {
				file_execute_pending(w)
			}
		}
	case .None:
	}
}

// save_as_attach gives the window a chooser and puts the answer's
// path into the app: its canvas and on_ready are wrapped, not replaced.
save_as_attach :: proc(app: ^sdlhost.App, window: rawptr, choose: Choose_Proc) {
	w := (^Window)(window)
	window_set_chooser(w, choose)
	save_as_answer.window = w
	save_as_answer.canvas = app.canvas
	save_as_answer.ready = app.on_ready
	app.canvas = save_as_canvas
	app.on_ready = save_as_ready
}

// save_as_detach is for after the window has closed: a late answer
// has no one to ask and nothing to do.
save_as_detach :: proc() {
	sync.lock(&save_as_answer.mu)
	save_as_answer.live = false
	save_as_answer.handle = {}
	delete(save_as_answer.path)
	save_as_answer.path = ""
	save_as_answer.pending = false
	save_as_answer.window = nil
	sync.unlock(&save_as_answer.mu)
}
