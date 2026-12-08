package main

// Everything here exists only in the acceptance executable; see
// TEST_ADD_SLIDE in main.odin. The normal build compiles none of it.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "dagda:dagda"
import "dagda:dagda/sdlhost"

when TEST_ADD_SLIDE {
	ADD_SLIDE_FLAG :: "--test-add-slide"

	// --test-add-slide <file> is for tests. There is no control for adding
	// a slide yet, and a test needs to add one at a moment of its choosing
	// without touching the keyboard or the mouse, which belong to whatever
	// the person is in the middle of. While the window is open, a thread
	// watches for the file. When it appears, its contents become the title
	// of a new slide: the thread hands the title to the window's thread,
	// removes the file, and asks the host to rebuild. The slide is added on
	// the window's thread, by window_add_slide, just before the next frame
	// is described. The file going away tells the test the request was
	// taken; the new row tells it the slide is there.
	Add_Trigger :: struct {
		path:    string,
		mu:      sync.Mutex,
		titles:  [dynamic]string,
		handle:  sdlhost.Rebuild_Handle,
		live:    bool,
		closing: bool,
		window:  ^Window,
		// What the app described itself with before the trigger was put in front.
		canvas:  proc(user_data: rawptr) -> dagda.Canvas,
		ready:   proc(user_data: rawptr, handle: sdlhost.Rebuild_Handle),
	}

	SAVE_AS_FLAG :: "--test-save-as"
	URL_LOG_FLAG :: "--test-url-log"
	DISPLAYS_FLAG :: "--test-displays"
	DISPLAYS_FILE_FLAG :: "--test-displays-file"
	test_url_log_file: string
	test_displays_arg: string
	test_displays_file: string

	test_display_count :: proc() -> int {
		if test_displays_file != "" {
			if raw, err := os.read_entire_file(test_displays_file, context.allocator); err == nil {
				defer delete(raw)
				if n, ok := strconv.parse_int(strings.trim_space(string(raw))); ok && n > 0 {
					return n
				}
			}
		}
		if test_displays_arg != "" {
			if n, ok := strconv.parse_int(strings.trim_space(test_displays_arg)); ok && n > 0 {
				return n
			}
		}
		return 1
	}

	log_test_url :: proc(url: string) -> bool {
		if test_url_log_file == "" {
			return false
		}
		existing, _ := os.read_entire_file(test_url_log_file, context.allocator)
		defer delete(existing)
		out := fmt.aprintf("%s%s\n", string(existing), url)
		defer delete(out)
		return os.write_entire_file(test_url_log_file, transmute([]u8)out) == nil
	}

	// --test-save-as <file> is for tests, which have no way to operate
	// the platform's file chooser. Open and Save As both use this scripted reply.
	// It reads <file> instead: its contents are the path chosen, and a
	// missing or empty file is the person cancelling. The answer takes
	// the same route to the window as the real chooser's, and nothing
	// asks before an existing file is replaced.
	test_chooser_file: string

	choose_from_test_file :: proc(_: ^Window, _: string) -> bool {
		chosen, err := os.read_entire_file(test_chooser_file, context.allocator)
		defer delete(chosen)
		save_as_deliver(string(chosen), err == nil && len(chosen) > 0)
		return true
	}

	trigger: Add_Trigger

	trigger_watch :: proc() {
		for !sync.atomic_load(&trigger.closing) {
			if trigger.path != "" {
				if title, err := os.read_entire_file(trigger.path, context.allocator); err == nil {
					sync.lock(&trigger.mu)
					append(&trigger.titles, string(title))
					handle, live := trigger.handle, trigger.live
					sync.unlock(&trigger.mu)
					// The title is queued before the file goes and before the
					// host is asked.
					_ = os.remove(trigger.path)
					if live {
						_ = sdlhost.request_rebuild(handle)
					}
				}
			}
			time.sleep(2 * time.Millisecond)
		}
	}

	trigger_ready :: proc(user_data: rawptr, handle: sdlhost.Rebuild_Handle) {
		if trigger.ready != nil {
			trigger.ready(user_data, handle)
		}
		sync.lock(&trigger.mu)
		trigger.handle = handle
		trigger.live = true
		sync.unlock(&trigger.mu)
		// A title queued before the window was ready had no one to ask.
		_ = sdlhost.request_rebuild(handle)
	}

	// trigger_canvas adds the slides asked for since the last frame, then
	// describes the window as usual.
	trigger_canvas :: proc(user_data: rawptr) -> dagda.Canvas {
		sync.lock(&trigger.mu)
		titles := trigger.titles
		trigger.titles = nil
		sync.unlock(&trigger.mu)
		for title in titles {
			if _, err := window_add_slide(trigger.window, title); err != .None {
				fmt.eprintf("%s: %v\n", ADD_SLIDE_FLAG, err)
			}
			delete(title)
		}
		delete(titles)
		return trigger.canvas(user_data)
	}

	// run_with_add_trigger runs the window with the watcher beside it.
	run_with_add_trigger :: proc(app: sdlhost.App, opts: sdlhost.Run_Options, window: ^Window, path: string) -> int {
		app := app
		trigger.path = path
		trigger.window = window
		defer trigger.window = nil
		trigger.canvas = app.canvas
		trigger.ready = app.on_ready
		app.canvas = trigger_canvas
		app.on_ready = trigger_ready
		watcher := thread.create_and_start(trigger_watch)
		code := run_visideck_host(window, app, opts)
		// The window is gone: take the handle away, then stop the watcher.
		sync.lock(&trigger.mu)
		trigger.live = false
		trigger.handle = {}
		sync.unlock(&trigger.mu)
		sync.atomic_store(&trigger.closing, true)
		thread.join(watcher)
		thread.destroy(watcher)
		for title in trigger.titles {
			delete(title)
		}
		delete(trigger.titles)
		return code
	}
}
