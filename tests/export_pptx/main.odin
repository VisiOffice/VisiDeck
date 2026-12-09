// Headless CLI PowerPoint (.pptx) exporter for VisiDeck documents.
// Usage: export-pptx <input.vdeck or input.pptx> <output.pptx>
package main

import "core:fmt"
import "core:os"
import "core:strings"
import deck "../../deck"
import exporter "../../export"

main :: proc() {
	args := os.args[1:]
	if len(args) != 2 {
		fmt.eprintln("usage: export-pptx <input.vdeck> <output.pptx>")
		os.exit(2)
	}
	input_path := args[0]
	output_path := args[1]

	raw, read_err := os.read_entire_file(input_path, context.allocator)
	if read_err != nil {
		fmt.eprintf("cannot read %s: %v\n", input_path, read_err)
		os.exit(1)
	}
	defer delete(raw)

	// A PowerPoint file is imported, so its template can be exported again.
	d: deck.Deck
	if strings.has_suffix(input_path, ".pptx") {
		if !exporter.import_pptx(&d, raw) {
			fmt.eprintf("cannot import %s\n", input_path)
			os.exit(1)
		}
	} else if load_err := deck.load(&d, raw); load_err != .None {
		fmt.eprintf("cannot load %s: %v\n", input_path, load_err)
		os.exit(1)
	}
	defer deck.destroy(&d)

	if exp_err := exporter.export_pptx_file(&d, output_path); exp_err != .None {
		fmt.eprintf("cannot export %s: %v\n", output_path, exp_err)
		os.exit(1)
	}
}
