package main

import "core:fmt"
import "core:os"
import "core:strings"
import exporter "../export"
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
	report: exporter.Import_Report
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
		err := load_document_bytes(&doc, document, bytes, &report)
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
		delete(storage.selection_pane.collapsed)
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
	if is_pptx(document) {
		window.saved_revision = 0
		import_notice_show(&window, &report)
	}
	defer strings.builder_destroy(&window.bullet_edit_text)
	defer strings.builder_destroy(&window.list_text)
	defer list_pending_clear(&window)
	defer present_destroy(&window)
	// Stacks (#86) size hugging text with the PDF layout's fonts.
	_ = exporter.install_stack_measure()
	window_set_pdf_exporter(&window, export_pdf_document)
	window_set_pptx_exporter(&window, export_pptx_document)
	window_set_png_exporter(&window, export_slide_png_file)
	dir := recovery_directory()
	defer delete(dir)
	recovery: Recovery
	recovery_init(&recovery, &window, dir, offer = !is_pptx(document))
	defer recovery_destroy(&window)
	// After window_init, which starts the window from zero.
	settings := desktop_settings_file()
	defer delete(settings)
	desktop_init(&window, settings, sdlhost.run_is_headless(opts))
	toolbar_settings := toolbar_settings_file()
	defer delete(toolbar_settings)
	// A headless run (tests, drivers) starts in Compact whatever this
	// person chose, so its results do not depend on their settings, unless
	// VISIDECK_TOOLBAR_SETTINGS names a file to use instead.
	toolbar_layout_init(&window, toolbar_settings_for_run(toolbar_settings, sdlhost.run_is_headless(opts)))
	view_settings := view_settings_file()
	defer delete(view_settings)
	// Snap targets and the ruler, likewise kept out of headless runs.
	snap_init(&window, view_settings_for_run(view_settings, sdlhost.run_is_headless(opts)))
	defer desktop_destroy(&window)
	defer chrome_face_destroy(&window)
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
	}
	if document != "" {
		file_add_recent(&window, document)
	}
	save_as_attach(&app, rawptr(&window), choose)
	defer save_as_detach()
	file_attach(&app, rawptr(&window))
	chrome_text_attach(&app, &window)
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
}

// run_visideck_host runs VisiDeck on Dagda's multi-window host, so Present
// can open separate audience and presenter windows. Every run uses it:
// desktop, headless (--snap, --tree, --final-frame), --script, --trace and
// --control-stdin. Since Dagda v0.16.0 run_multi takes every Run_Options
// field run does and behaves the same way (dagda#296), taking --size and the
// captures from the first window, which is the editor here. The editor is
// window 1; Present's show windows follow it.
run_visideck_host :: proc(w: ^Window, app: sdlhost.App, opts: sdlhost.Run_Options) -> int {
	ctx := Multi_Host_Context{window = w, app = app}
	mapp := sdlhost.Multi_App{
		user_data          = &ctx,
		// One document per process: closing the editor ends the run on
		// every platform, as run does.
		last_window_policy = .Quit,
		on_start           = proc(ud: rawptr, session: ^sdlhost.Window_Session) -> bool {
			c := (^Multi_Host_Context)(ud)
			id, _, ok := sdlhost.open_window(session, c.app)
			if !ok {
				return false
			}
			c.window.editor_window_id = id
			present_refresh_displays(c.window)
			return true
		},
		on_window_closed   = proc(ud: rawptr, wid: sdlhost.Window_Id, remaining: int) {
			c := (^Multi_Host_Context)(ud)
			present_on_window_closed(c.window, sdlhost.current_window_session(), wid, remaining)
		},
		on_display_changed = proc(ud: rawptr, session: ^sdlhost.Window_Session, ev: sdlhost.Display_Event) {
			c := (^Multi_Host_Context)(ud)
			present_on_display_changed(c.window, session, ev)
		},
	}
	return sdlhost.run_multi(mapp, opts)
}

main :: proc() {
	// The vdeck build (vdeck.odin) shares this package's slide drawing but
	// none of the window: with the window's run out of reach here, none of
	// it is generated.
	when VDECK {
		os.exit(vdeck_main(os.args[1:]))
	} else {
		if code := run(); code != 0 {
			os.exit(code)
		}
	}
}
