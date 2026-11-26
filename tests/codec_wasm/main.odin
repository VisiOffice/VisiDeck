// A js_wasm32 module that runs the save and load acceptance inside
// WebAssembly. scripts/test.sh builds it and tests/codec_wasm/run.mjs
// calls it.
package codec_wasm

import "base:runtime"
import scenario "../codec_scenario"

// codec_scenario returns 0 when every check passed, otherwise the
// scenario.Outcome that failed.
@(export)
codec_scenario :: proc "c" () -> i32 {
	context = runtime.default_context()
	return i32(scenario.run())
}
