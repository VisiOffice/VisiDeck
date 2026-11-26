// Prints the painted width of each argument after the first, one per
// line, at the pixel height given first. The acceptance test uses it to
// aim clicks at known insertion points with the painter's own metrics,
// without asking the hit test where they are.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "dagda:dagda/sdlhost"

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintln("usage: measure <px> [text ...]")
		os.exit(2)
	}
	px, ok := strconv.parse_f32(os.args[1])
	if !ok {
		os.exit(2)
	}
	font: sdlhost.Font
	if !sdlhost.font_init(&font) {
		os.exit(1)
	}
	defer sdlhost.font_destroy(&font)
	for text in os.args[2:] {
		fmt.printf("%.4f\n", sdlhost.font_measure_width(&font, text, px))
	}
}
