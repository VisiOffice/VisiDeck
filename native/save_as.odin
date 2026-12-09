package main

import "base:runtime"
import "core:os"
import "core:strings"
import "core:sync"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"
import exporter "../export"
import sdl "vendor:sdl3"

// Open, Save As and Export PDF share one SDL file dialog at a time. SDL
// may call back on another thread. Park a copy of the answer under the
// mutex, then let the next canvas rebuild open, save or export on the
// window thread.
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

DOCUMENT_EXTENSION :: ".vdeck"
LEGACY_DOCUMENT_EXTENSION :: ".visideck"

PICTURE_FILTERS := [1]sdl.DialogFileFilter{{name="PNG or JPEG picture", pattern="png;jpg;jpeg"}}
PNG_SAVE_FILTERS := [1]sdl.DialogFileFilter{{name = "PNG picture", pattern = "png"}}
JPEG_SAVE_FILTERS := [1]sdl.DialogFileFilter{{name = "JPEG picture", pattern = "jpg;jpeg"}}
DOCUMENT_FILTERS := [1]sdl.DialogFileFilter{{name = "VisiDeck document", pattern = "vdeck;visideck"}}
OPEN_FILTERS := [2]sdl.DialogFileFilter{{name = "VisiDeck document", pattern = "vdeck;visideck"}, {name = "PowerPoint text import", pattern = "pptx"}}
PDF_EXPORT_FILTERS := [1]sdl.DialogFileFilter{{name = "PDF document", pattern = "pdf"}}
PPTX_EXPORT_FILTERS := [1]sdl.DialogFileFilter{{name = "PowerPoint presentation", pattern = "pptx"}}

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

has_document_extension :: proc(path: string) -> bool {
	ext := os.ext(path)
	return strings.equal_fold(ext, DOCUMENT_EXTENSION) || strings.equal_fold(ext, LEGACY_DOCUMENT_EXTENSION)
}

chooser_suggestion :: proc(mode: Chooser_Mode, current: string) -> string {
	stem := current
	if has_document_extension(current) {
		stem = current[:len(current) - len(os.ext(current))]
	}
	switch mode {
	case .Save, .Guard_Save:
		if current == "" {
			stem = "Untitled"
		}
		return strings.concatenate({stem, DOCUMENT_EXTENSION}, context.temp_allocator)
	case .Export_PDF:
		if current != "" {
			return strings.concatenate({stem, ".pdf"}, context.temp_allocator)
		}
	case .Export_PPTX:
		if current != "" {
			return strings.concatenate({stem, ".pptx"}, context.temp_allocator)
		}
	case .Export_PNG:
		if current != "" {
			return strings.concatenate({stem, ".png"}, context.temp_allocator)
		}
	case .Picture, .Change_Picture, .Save_Picture, .Background_Picture: return ""
	case .Open, .None:
	}
	return current
}

save_picture_suggestion :: proc(current, ext: string) -> string {
	if ext == "" { return "" }
	if i := strings.last_index_byte(current, '/'); i >= 0 {
		return strings.concatenate({current[:i+1], "Picture", ext}, context.temp_allocator)
	}
	return strings.concatenate({"Picture", ext}, context.temp_allocator)
}

save_picture_destination :: proc(path, ext: string) -> string {
	if path == "" || ext == "" || strings.has_suffix(path, "/") || os.is_dir(path) {
		return path
	}
	cur_ext := os.ext(path)
	if strings.equal_fold(cur_ext, ext) || (ext == ".jpg" && strings.equal_fold(cur_ext, ".jpeg")) {
		return path
	}
	return strings.concatenate({path, ext}, context.temp_allocator)
}

// Apply the default extension only to an actual Save As filename. A directory
// answer still goes through the normal destination check and is refused.
save_as_destination :: proc(path: string) -> string {
	if path != "" && os.ext(path) == "" && !strings.has_suffix(path, "/") && !os.is_dir(path) {
		return strings.concatenate({path, DOCUMENT_EXTENSION}, context.temp_allocator)
	}
	return path
}

// choose_with_dialog is the window's Choose_Proc in the application.
choose_with_dialog :: proc(w: ^Window, current: string) -> bool {
	start: cstring
	if suggested := chooser_suggestion(w.choosing, current); suggested != "" {
		start = strings.clone_to_cstring(suggested, context.temp_allocator)
	}
	parent := sdl.GetKeyboardFocus()
	switch w.choosing {
	case .Picture, .Change_Picture, .Background_Picture:
		sdl.ShowOpenFileDialog(save_as_dialog_answered, nil, parent, raw_data(PICTURE_FILTERS[:]), len(PICTURE_FILTERS), nil, false)
	case .Save_Picture:
		ext := shape_picture_extension(w, w.shapes.picture_target)
		filters := ext == ".jpg" ? JPEG_SAVE_FILTERS[:] : PNG_SAVE_FILTERS[:]
		if suggested := save_picture_suggestion(current, ext); suggested != "" {
			start = strings.clone_to_cstring(suggested, context.temp_allocator)
		}
		sdl.ShowSaveFileDialog(save_as_dialog_answered, nil, parent, raw_data(filters), i32(len(filters)), start)
	case .Open:
		sdl.ShowOpenFileDialog(save_as_dialog_answered, nil, parent, raw_data(OPEN_FILTERS[:]), len(OPEN_FILTERS), start, false)
	case .Save, .Guard_Save:
		sdl.ShowSaveFileDialog(save_as_dialog_answered, nil, parent, raw_data(DOCUMENT_FILTERS[:]), len(DOCUMENT_FILTERS), start)
	case .Export_PDF:
		sdl.ShowSaveFileDialog(save_as_dialog_answered, nil, parent, raw_data(PDF_EXPORT_FILTERS[:]), len(PDF_EXPORT_FILTERS), start)
	case .Export_PPTX:
		sdl.ShowSaveFileDialog(save_as_dialog_answered, nil, parent, raw_data(PPTX_EXPORT_FILTERS[:]), len(PPTX_EXPORT_FILTERS), start)
	case .Export_PNG:
		sdl.ShowSaveFileDialog(save_as_dialog_answered, nil, parent, raw_data(PNG_SAVE_FILTERS[:]), len(PNG_SAVE_FILTERS), start)
	case .None:
		return false
	}
	return true
}

export_pdf_document :: proc(doc: ^deck.Deck, path: string) -> exporter.Error {
	return exporter.export_pdf_file(doc, path)
}

export_pptx_document :: proc(doc: ^deck.Deck, path: string) -> exporter.Error {
	return exporter.export_pptx_file(doc, path)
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
	case .Picture:
		w.choosing = .None
		if failed { file_set_message(w, "Could not show the picture chooser.") }
		else if chosen { shape_picture_chosen(w, path) }
	case .Change_Picture:
		w.choosing = .None
		if failed { file_set_message(w, "Could not show the picture chooser.") }
		else if chosen { shape_change_picture_chosen(w, path) }
	case .Background_Picture:
		w.choosing = .None
		if failed { file_set_message(w, "Could not show the picture chooser.") }
		else if chosen { format_background_picture_chosen(w, path) }
	case .Save_Picture:
		w.choosing = .None
		if failed { file_set_message(w, "Could not show the file chooser.") }
		else if chosen { shape_save_picture_chosen(w, path) }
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
			w.status_is_export = false
		}
		if guarded {
			if err != .None {
				file_set_message(w, save_error_message(err))
			} else if chosen {
				file_execute_pending(w)
			}
		}
	case .Export_PDF:
		_ = window_export_pdf_chosen(w, path, chosen)
		if failed {
			w.export_kind = .PDF
			w.export_error = .Chooser_Failed
			w.export_tried = true
			w.status_is_export = true
		}
	case .Export_PPTX:
		_ = window_export_pptx_chosen(w, path, chosen)
		if failed {
			w.export_kind = .PPTX
			w.export_error = .Chooser_Failed
			w.export_tried = true
			w.status_is_export = true
		}
	case .Export_PNG:
		_ = window_export_png_chosen(w, path, chosen)
		if failed {
			w.export_kind = .PNG
			w.export_error = .Chooser_Failed
			w.export_tried = true
			w.status_is_export = true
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
