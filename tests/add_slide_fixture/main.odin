// Writes the document the Add Slide acceptance run saves, natively:
//
//	add_slide_fixture <path>
//
// The result is checked in as tests/fixtures/four-slides-v1.visideck,
// and tests/add_slide_scenario requires every target to produce it.
package add_slide_fixture

import "core:fmt"
import "core:os"
import scenario "../add_slide_scenario"

main :: proc() {
	if len(os.args) != 2 {
		fmt.eprintln("usage: add_slide_fixture <path>")
		os.exit(2)
	}
	doc: [scenario.MAX_DOCUMENT]u8
	n, outcome := scenario.build(doc[:])
	if outcome != .Passed {
		fmt.eprintf("the scenario failed before saving: %v\n", outcome)
		os.exit(1)
	}
	if err := os.write_entire_file(os.args[1], doc[:n]); err != nil {
		fmt.eprintf("could not write %q: %v\n", os.args[1], err)
		os.exit(1)
	}
	fmt.printf("%d bytes written to %s\n", n, os.args[1])
}
