package main

import "core:fmt"
import "core:os"
import "core:sync"
import "core:thread"
import "core:time"
import "dagda:dagda"
import "dagda:dagda/sdlhost"
import deck "../deck"

USAGE :: "usage: visideck [--open <document>] [--test-add-slide <file>] [--size WxH] [--socket <socket-path>] [--control-stdin]"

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
}

trigger: Add_Trigger

trigger_watch :: proc() {
	for !sync.atomic_load(&trigger.closing) {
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
		time.sleep(2 * time.Millisecond)
	}
}

trigger_ready :: proc(_: rawptr, handle: sdlhost.Rebuild_Handle) {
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
			fmt.eprintf("--test-add-slide: %v\n", err)
		}
		delete(title)
	}
	delete(titles)
	return window_canvas(user_data)
}


run :: proc() -> int {
	// --open is VisiDeck's; everything else is the host's.
	document := ""
	add_file := ""
	host_args := make([dynamic]string, 0, len(os.args))
	defer delete(host_args)
	for i := 1; i < len(os.args); i += 1 {
		if os.args[i] != "--open" && os.args[i] != "--test-add-slide" {
			append(&host_args, os.args[i])
			continue
		}
		value := os.args[i] == "--open" ? &document : &add_file
		if i + 1 >= len(os.args) || value^ != "" {
			fmt.eprintln(USAGE)
			return 2
		}
		value^ = os.args[i + 1]
		i += 1
	}
	opts, ok := sdlhost.parse_cli_args(host_args[:])
	if !ok {
		fmt.eprintln(USAGE)
		return 2
	}

	doc: deck.Deck
	if document == "" {
		if err := deck.init(&doc, {"Quarterly results", "Next steps"}); err != .None {
			fmt.eprintf("deck.init failed: %v\n", err)
			return 1
		}
	} else {
		bytes, read_err := os.read_entire_file(document, context.allocator)
		if read_err != nil {
			fmt.eprintf("could not read %q: %v\n", document, read_err)
			return 1
		}
		err := deck.load(&doc, bytes)
		delete(bytes)
		if err != .None {
			fmt.eprintf("could not open %q: %v\n", document, err)
			return 1
		}
	}
	defer deck.destroy(&doc)

	window: Window
	if !window_init(&window, &doc) {
		fmt.eprintln("could not describe the deck to the window")
		return 1
	}
	app := window_app(&window)
	if add_file == "" {
		return sdlhost.run(app, opts)
	}
	trigger.path = add_file
	trigger.window = &window
	defer trigger.window = nil
	app.canvas = trigger_canvas
	app.on_ready = trigger_ready
	watcher := thread.create_and_start(trigger_watch)
	code := sdlhost.run(app, opts)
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

main :: proc() {
	if code := run(); code != 0 {
		os.exit(code)
	}
}
