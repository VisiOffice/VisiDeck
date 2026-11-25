package main

import "core:fmt"
import "core:os"
import deck "../deck"
import sdl "vendor:sdl3"

WINDOW_WIDTH :: 1180
WINDOW_HEIGHT :: 540

run :: proc() -> int {
	doc: deck.Deck
	if err := deck.init(&doc, {"Quarterly results", "Next steps"}); err != .None {
		fmt.eprintf("deck.init failed: %v\n", err)
		return 1
	}
	defer deck.destroy(&doc)

	app: App
	if !app_init(&app, &doc, WINDOW_WIDTH, WINDOW_HEIGHT) {
		return 1
	}
	defer app_destroy(&app)

	for app_pump(&app) {
		// Sleep until SDL has an event, leaving it queued for app_pump.
		_ = sdl.WaitEventTimeout(nil, 100)
	}
	return 0
}

main :: proc() {
	if code := run(); code != 0 {
		os.exit(code)
	}
}
