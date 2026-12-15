// A js_wasm32 module that runs the save and load acceptance, and the
// open-over-a-live-deck regression, inside WebAssembly. scripts/test.sh builds it and tests/codec_wasm/run.mjs
// calls it.
package codec_wasm

import "base:runtime"
import scenario "../codec_scenario"
import open_scenario "../open_scenario"
import add_slide_scenario "../add_slide_scenario"
import body_scenario "../body_scenario"
import six_slide_scenario "../six_slide_scenario"
import duplicate_slide_scenario "../duplicate_slide_scenario"
import plan_scenario "../plan_scenario"

// codec_scenario returns 0 when every check passed, otherwise the
// scenario.Outcome that failed.
@(export)
codec_scenario :: proc "c" () -> i32 {
	context = runtime.default_context()
	return i32(scenario.run())
}

// open_replaces_live_document and corrupt_open_leaves_live_deck_alone
// return 0 when every check passed, otherwise the open_scenario.Outcome
// that failed.
@(export)
open_replaces_live_document :: proc "c" () -> i32 {
	context = runtime.default_context()
	return i32(open_scenario.open_replaces_live_document())
}

@(export)
corrupt_open_leaves_live_deck_alone :: proc "c" () -> i32 {
	context = runtime.default_context()
	return i32(open_scenario.corrupt_open_leaves_live_deck_alone())
}

// add_slide_acceptance returns 0 when every check passed, otherwise the
// add_slide_scenario.Outcome that failed.
@(export)
add_slide_acceptance :: proc "c" () -> i32 {
	context = runtime.default_context()
	return i32(add_slide_scenario.run())
}

// body_acceptance returns 0 when every check passed, otherwise the
// body_scenario.Outcome that failed.
@(export)
body_acceptance :: proc "c" () -> i32 {
	context = runtime.default_context()
	return i32(body_scenario.run())
}

// six_slide_acceptance returns 0 when every check passed, otherwise the
// six_slide_scenario.Outcome that failed.
@(export)
six_slide_acceptance :: proc "c" () -> i32 {
	context = runtime.default_context()
	return i32(six_slide_scenario.run())
}

// duplicate_slide_acceptance returns 0 when every check passed,
// otherwise the duplicate_slide_scenario.Outcome that failed.
@(export)
duplicate_slide_acceptance :: proc "c" () -> i32 {
	context = runtime.default_context()
	return i32(duplicate_slide_scenario.run())
}

// plan_review_acceptance returns 0 when every check passed, otherwise the
// plan_scenario.Outcome that failed.
@(export)
plan_review_acceptance :: proc "c" () -> i32 {
	context = runtime.default_context()
	return i32(plan_scenario.run())
}
