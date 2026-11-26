package main

import "base:runtime"
import "core:strings"
import "core:sync"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import sdl "vendor:sdl3"

// Save As asks the platform's own file chooser, through SDL
// (SDL_ShowSaveFileDialog: the desktop portal or zenity on Linux, the
// system panels on macOS and Windows). The chooser is the one that
// asks before an existing file is replaced.
//
// SDL answers through a callback, later, and on some platforms from
// another thread. The answer is parked here and the host is asked to
// rebuild; the window takes it on its own thread, just before it next
// describes itself (save_as_canvas). The save, and adopting the path,
// happen there, in window_save_as_chosen.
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

SAVE_AS_FILTERS := [1]sdl.DialogFileFilter{{name = "VisiDeck document", pattern = "visideck"}}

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
choose_with_dialog :: proc(_: ^Window, current: string) -> bool {
	start: cstring
	if current != "" {
		start = strings.clone_to_cstring(current, context.temp_allocator)
	}
	sdl.ShowSaveFileDialog(save_as_dialog_answered, nil, sdl.GetKeyboardFocus(), raw_data(SAVE_AS_FILTERS[:]), len(SAVE_AS_FILTERS), start)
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
		w := save_as_answer.window
		window_save_as_chosen(w, path, chosen)
		if failed {
			w.save_error = .Chooser_Failed
			w.save_tried = true
		}
		delete(path)
	}
	return save_as_answer.canvas(user_data)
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
