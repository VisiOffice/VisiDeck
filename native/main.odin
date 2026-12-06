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
	USAGE :: "usage: visideck [<document>] [--open <document>] [--test-add-slide <file>] [--test-save-as <file>] [--test-drop <file>] [--test-url-log <file>] [--size WxH] [--socket <socket-path>] [--control-stdin]"
} else {
	USAGE :: "usage: visideck [<document>] [--open <document>] [--size WxH] [--socket <socket-path>] [--control-stdin]"
}

// parse_visideck_args takes VisiDeck's own arguments out of args:
// --open <document>, a positional <document>, and (in the acceptance
// build) the test flags. Everything else is the host's, in order.
parse_visideck_args :: proc(args: []string) -> (document, add_file, save_as_file: string, host_args: [dynamic]string, ok: bool) {
	host_args = make([dynamic]string, 0, len(args))
	when TEST_ADD_SLIDE {
		test_drop_file = ""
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
			if args[i] == DROP_FLAG {
				value = &test_drop_file
			}
			if args[i] == URL_LOG_FLAG {
				value = &test_url_log_file
			}
		}
		if value == nil && (args[i] == "--size" || args[i] == "--socket") && i + 1 < len(args) {
			// The host's value-taking flags: their values are not
			// positional documents.
			append(&host_args, args[i])
			append(&host_args, args[i + 1])
			i += 1
			continue
		}
		if value == nil && len(args[i]) > 0 && args[i][0] != '-' {
			// A positional document: visideck <file>.
			if document != "" {
				return document, add_file, save_as_file, host_args, false
			}
			document = args[i]
			continue
		}
		if value == nil {
			append(&host_args, args[i])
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
	defer { for spans in storage.box_spans { delete(spans) } }
	defer release_picture_views(&storage.picture_views)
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
	defer bullet_layout_destroy(&window.present.bullets)
	defer present_timer_cancel()
	window_set_pdf_exporter(&window, export_pdf_document)
	window_set_pptx_exporter(&window, export_pptx_document)
	dir := recovery_directory()
	defer delete(dir)
	recovery: Recovery
	recovery_init(&recovery, &window, dir, offer = !is_pptx(document))
	defer recovery_destroy(&window)
	app := window_app(&window)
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
	when TEST_ADD_SLIDE {
		if add_file != "" || test_drop_file != "" {
			return run_with_add_trigger(app, opts, &window, add_file, test_drop_file)
		}
	}
	return sdlhost.run(app, opts)
}

main :: proc() {
	if code := run(); code != 0 {
		os.exit(code)
	}
}
