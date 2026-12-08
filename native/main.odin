package main

import "core:fmt"
import "core:os"
import "core:strings"
import "dagda:dagda/sdlhost"
import deck "../deck"

// TEST_ADD_SLIDE is set only for the acceptance executable that
// scripts/native.sh test builds (-define:VISIDECK_TEST_ADD_SLIDE=true).
// Without it there is no --test-add-slide flag and none of the code in
// test_add_slide.odin: the flag is an unknown argument like any other.
TEST_ADD_SLIDE :: #config(VISIDECK_TEST_ADD_SLIDE, false)

when TEST_ADD_SLIDE {
	USAGE :: "usage: visideck [<document>] [--open <document>] [--test-add-slide <file>] [--test-save-as <file>] [--test-url-log <file>] [Dagda host options]"
} else {
	USAGE :: "usage: visideck [<document>] [--open <document>] [Dagda host options]"
}

// parse_visideck_args takes VisiDeck's own arguments out of args:
// --open <document>, a positional <document>, and (in the acceptance
// build) the test flags. Everything else is the host's, in order.
parse_visideck_args :: proc(args: []string) -> (document, add_file, save_as_file: string, host_args: [dynamic]string, ok: bool) {
	host_args = make([dynamic]string, 0, len(args))
	when TEST_ADD_SLIDE {
		test_url_log_file = ""
		test_displays_arg = ""
		test_displays_file = ""
	}
	for i := 0; i < len(args); i += 1 {
		value: ^string
		if args[i] == "--open" {
			value = &document
		}
		when TEST_ADD_SLIDE {
			if args[i] == ADD_SLIDE_FLAG {
				value = &add_file
			}
			if args[i] == SAVE_AS_FLAG {
				value = &save_as_file
			}
			if args[i] == URL_LOG_FLAG {
				value = &test_url_log_file
			}
			if args[i] == DISPLAYS_FLAG {
				value = &test_displays_arg
			}
			if args[i] == DISPLAYS_FILE_FLAG {
				value = &test_displays_file
			}
		}
		if value == nil {
			if strings.has_prefix(args[i], "-") {
				append(&host_args, args[i])
				// Dagda owns its option grammar. A switch parses alone. A
				// value-taking option and its operand must travel together.
				_, standalone := sdlhost.parse_cli_args(args[i:i+1])
				if !standalone && i+1 < len(args) {
					i += 1
					append(&host_args, args[i])
				}
			} else {
				if document != "" || args[i] == "" {
					return document, add_file, save_as_file, host_args, false
				}
				document = args[i]
			}
			continue
		}
		if i + 1 >= len(args) || value^ != "" {
			return document, add_file, save_as_file, host_args, false
		}
		value^ = args[i + 1]
		i += 1
	}
	return document, add_file, save_as_file, host_args, true
}

run :: proc() -> int {
	document, add_file, save_as_file, host_args, parsed := parse_visideck_args(os.args[1:])
	defer delete(host_args)
	if !parsed {
		fmt.eprintln(USAGE)
		return 2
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
		err := load_document_bytes(&doc, document, bytes)
		delete(bytes)
		if err != .None {
			fmt.eprintf("could not open %q: %v\n", document, err)
			return 1
		}
	}
	defer deck.destroy(&doc)

	window: Window
	storage, storage_err := new(Canvas_Storage)
	if storage_err != nil { return 1 }
	defer free(storage)
	defer {
		for spans in storage.box_spans { delete(spans) }
		for aligns in storage.shape_aligns { delete(aligns) }
		delete(storage.find.matches)
		delete(storage.paste_runs)
		strings.builder_destroy(&storage.paste_buf)
	}
	defer release_picture_views(&storage.picture_views)
	storage.picture_views.async = !sdlhost.run_is_headless(opts) && opts.script_path == ""
	if !window_init(&window, &doc, storage) {
		fmt.eprintln("could not describe the deck to the window")
		return 1
	}
	// An untitled deck has no path yet: Save As gives it one.
	if !window_set_document(&window, is_pptx(document) ? "" : document, save_document) {
		fmt.eprintf("the path %q is too long\n", document)
		return 1
	}
	if is_pptx(document) { window.saved_revision = 0 }
	defer strings.builder_destroy(&window.bullet_edit_text)
	defer present_destroy(&window)
	window_set_pdf_exporter(&window, export_pdf_document)
	window_set_pptx_exporter(&window, export_pptx_document)
	window_set_png_exporter(&window, export_slide_png_file)
	dir := recovery_directory()
	defer delete(dir)
	recovery: Recovery
	recovery_init(&recovery, &window, dir, offer = !is_pptx(document))
	defer recovery_destroy(&window)
	app := window_app(&window)
	app.user_keymap_path = user_keymap_file()
	defer delete(app.user_keymap_path)
	window.symbol.recent_path = user_recent_symbols_file()
	defer delete(window.symbol.recent_path)
	choose: Choose_Proc = choose_with_dialog
	when TEST_ADD_SLIDE {
		if save_as_file != "" {
			test_chooser_file = save_as_file
			choose = choose_from_test_file
		}
		if test_url_log_file != "" {
			window.help.open_url = log_test_url
		}
		if test_displays_arg != "" || test_displays_file != "" {
			window.present.display_count_fn = test_display_count
		}
	}
	if document != "" {
		file_add_recent(&window, document)
	}
	save_as_attach(&app, rawptr(&window), choose)
	defer save_as_detach()
	file_attach(&app, rawptr(&window))
	when TEST_ADD_SLIDE {
		if add_file != "" {
			return run_with_add_trigger(app, opts, &window, add_file)
		}
	}
	return run_visideck_host(&window, app, opts)
}

Multi_Host_Context :: struct {
	window: ^Window,
	app:    sdlhost.App,
	opts:   sdlhost.Run_Options,
}

// run_visideck_host runs VisiDeck on Dagda's multi-window host so Present can
// open separate audience and presenter windows.
//
// Two Dagda v0.14.0 run_multi limitations require falling back to sdlhost.run:
//   1. run_multi does not implement --snap, --tree, --final-frame, --script or
//      --trace (needed by dagda verify and scripted runs).
//   2. run_multi's multi_poll_control_stdin trims lines with strings.trim_space
//      (deadlocking `text  ` and stripping trailing spaces from `text ...`),
//      and multi_register_host_ops omits the `palette`/`palette-set` driver ops.
//      So single-display --control-stdin test runs stay on sdlhost.run while
//      real desktop runs (control_stdin == false) and multi-display test runs
//      use sdlhost.run_multi.
run_visideck_host :: proc(w: ^Window, app: sdlhost.App, opts: sdlhost.Run_Options) -> int {
	if sdlhost.run_is_headless(opts) ||
	   len(opts.script_path) > 0 ||
	   len(opts.trace_path) > 0 ||
	   len(opts.final_frame_dir) > 0 ||
	   (opts.control_stdin && present_display_count(w) < 2) {
		return sdlhost.run(app, opts)
	}
	ctx := Multi_Host_Context{
		window = w,
		app    = app,
		opts   = opts,
	}
	mapp := sdlhost.Multi_App{
		user_data          = &ctx,
		last_window_policy = .Platform_Default,
		on_start           = proc(ud: rawptr, session: ^sdlhost.Window_Session) -> bool {
			c := (^Multi_Host_Context)(ud)
			_ = present_display_count(c.window)
			editor_app := c.app
			if c.opts.width > 0 { editor_app.width = c.opts.width }
			if c.opts.height > 0 { editor_app.height = c.opts.height }
			id, _, ok := sdlhost.open_window(session, editor_app)
			if !ok {
				return false
			}
			c.window.editor_window_id = id
			return true
		},
		on_window_closed   = proc(ud: rawptr, wid: sdlhost.Window_Id, remaining: int) {
			c := (^Multi_Host_Context)(ud)
			present_on_window_closed(c.window, sdlhost.current_window_session(), wid, remaining)
		},
	}
	return sdlhost.run_multi(mapp, opts)
}

main :: proc() {
	if code := run(); code != 0 {
		os.exit(code)
	}
}
