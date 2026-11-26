package main

import "core:fmt"
import "core:os"
import "dagda:dagda/sdlhost"
import deck "../deck"

USAGE :: "usage: visideck [--open <document>] [--size WxH] [--socket <socket-path>] [--control-stdin]"

run :: proc() -> int {
	// --open is VisiDeck's; everything else is the host's.
	document := ""
	host_args := make([dynamic]string, 0, len(os.args))
	defer delete(host_args)
	for i := 1; i < len(os.args); i += 1 {
		if os.args[i] != "--open" {
			append(&host_args, os.args[i])
			continue
		}
		if i + 1 >= len(os.args) || document != "" {
			fmt.eprintln(USAGE)
			return 2
		}
		document = os.args[i + 1]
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
	return sdlhost.run(window_app(&window), opts)
}

main :: proc() {
	if code := run(); code != 0 {
		os.exit(code)
	}
}
