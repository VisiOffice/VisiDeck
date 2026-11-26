package main

import "core:fmt"
import "core:os"
import "dagda:dagda/sdlhost"
import deck "../deck"

run :: proc() -> int {
	opts, ok := sdlhost.parse_cli_args(os.args[1:])
	if !ok {
		fmt.eprintln("usage: visideck [--size WxH] [--socket <socket-path>] [--control-stdin]")
		return 2
	}

	doc: deck.Deck
	if err := deck.init(&doc, {"Quarterly results", "Next steps"}); err != .None {
		fmt.eprintf("deck.init failed: %v\n", err)
		return 1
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
