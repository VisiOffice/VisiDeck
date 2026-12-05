// Headless CLI PDF exporter for VisiDeck documents.
// Usage: export-pdf <input.visideck> <output.pdf> [--font <path.ttf>]
package main

import "core:fmt"
import "core:os"
import deck "../../deck"
import exporter "../../export"

main :: proc() {
	args := os.args[1:]
	if len(args) < 2 {
		fmt.eprintln("usage: export-pdf <input.visideck> <output.pdf> [--font <path.ttf>]")
		os.exit(2)
	}
	input_path := args[0]
	output_path := args[1]
	opts: exporter.Options
	for i := 2; i < len(args); i += 1 {
		if args[i] == "--font" && i + 1 < len(args) {
			i += 1
			opts.font_path = args[i]
		} else {
			fmt.eprintf("unknown argument: %s\n", args[i])
			os.exit(2)
		}
	}

	raw, read_err := os.read_entire_file(input_path, context.allocator)
	if read_err != nil {
		fmt.eprintf("cannot read %s: %v\n", input_path, read_err)
		os.exit(1)
	}
	defer delete(raw)

	d: deck.Deck
	if load_err := deck.load(&d, raw); load_err != .None {
		fmt.eprintf("cannot load %s: %v\n", input_path, load_err)
		os.exit(1)
	}
	defer deck.destroy(&d)

	if exp_err := exporter.export_pdf_file(&d, output_path, opts); exp_err != .None {
		fmt.eprintf("cannot export %s: %v\n", output_path, exp_err)
		os.exit(1)
	}
}
