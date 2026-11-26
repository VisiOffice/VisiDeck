package main

import "core:fmt"
import "core:os"
import "dagda:dagda/sdlhost"
import deck "../deck"

// TEST_ADD_SLIDE is set only for the acceptance executable that
// scripts/native.sh test builds (-define:VISIDECK_TEST_ADD_SLIDE=true).
// Without it there is no --test-add-slide flag and none of the code in
// test_add_slide.odin: the flag is an unknown argument like any other.
TEST_ADD_SLIDE :: #config(VISIDECK_TEST_ADD_SLIDE, false)

when TEST_ADD_SLIDE {
	USAGE :: "usage: visideck [--open <document>] [--test-add-slide <file>] [--test-save-as <file>] [--size WxH] [--socket <socket-path>] [--control-stdin]"
} else {
	USAGE :: "usage: visideck [--open <document>] [--size WxH] [--socket <socket-path>] [--control-stdin]"
}

run :: proc() -> int {
	// --open is VisiDeck's; everything else is the host's, which
	// refuses what it does not know.
	document := ""
	add_file := ""
	save_as_file := ""
	host_args := make([dynamic]string, 0, len(os.args))
	defer delete(host_args)
	for i := 1; i < len(os.args); i += 1 {
		value: ^string
		if os.args[i] == "--open" {
			value = &document
		}
		when TEST_ADD_SLIDE {
			if os.args[i] == ADD_SLIDE_FLAG {
				value = &add_file
			}
			if os.args[i] == SAVE_AS_FLAG {
				value = &save_as_file
			}
		}
		if value == nil {
			append(&host_args, os.args[i])
			continue
		}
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
	// An untitled deck has no path yet: Save As gives it one.
	if !window_set_document(&window, document, save_document) {
		fmt.eprintf("the path %q is too long\n", document)
		return 1
	}
	app := window_app(&window)
	choose: Choose_Proc = choose_with_dialog
	when TEST_ADD_SLIDE {
		if save_as_file != "" {
			test_chooser_file = save_as_file
			choose = choose_from_test_file
		}
	}
	save_as_attach(&app, rawptr(&window), choose)
	defer save_as_detach()
	when TEST_ADD_SLIDE {
		if add_file != "" {
			return run_with_add_trigger(app, opts, &window, add_file)
		}
	}
	return sdlhost.run(app, opts)
}

main :: proc() {
	if code := run(); code != 0 {
		os.exit(code)
	}
}
