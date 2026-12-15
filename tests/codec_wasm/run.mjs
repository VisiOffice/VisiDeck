// Runs the engine's portable scenarios in a js_wasm32 build.
//   node tests/codec_wasm/run.mjs build/codec_scenario.wasm
import { readFile } from "node:fs/promises";

const bytes = await readFile(process.argv[2]);
const module = await WebAssembly.compile(bytes);

// The module runs no I/O. Give every import it declares a function that
// fails loudly, so an unexpected call cannot pass unnoticed.
const imports = {};
for (const { module: from, name, kind } of WebAssembly.Module.imports(module)) {
  if (kind !== "function") throw new Error(`unexpected ${kind} import ${from}.${name}`);
  (imports[from] ??= {})[name] = () => {
    throw new Error(`the engine called ${from}.${name}`);
  };
}

const { exports } = await WebAssembly.instantiate(module, imports);
exports._start?.();
const runs = [
  ["save and load acceptance", "codec_scenario", "tests/codec_scenario"],
  ["open over a live deck", "open_replaces_live_document", "tests/open_scenario"],
  ["corrupt open over a live deck", "corrupt_open_leaves_live_deck_alone", "tests/open_scenario"],
  ["add slide acceptance", "add_slide_acceptance", "tests/add_slide_scenario"],
  ["slide body acceptance", "body_acceptance", "tests/body_scenario"],
  ["six slide acceptance", "six_slide_acceptance", "tests/six_slide_scenario"],
  ["duplicate slide acceptance", "duplicate_slide_acceptance", "tests/duplicate_slide_scenario"],
  ["plan review acceptance", "plan_review_acceptance", "tests/plan_scenario"],
];
let failed = false;
for (const [what, name, where] of runs) {
  const outcome = exports[name]();
  if (outcome !== 0) {
    console.error(`js_wasm32 ${what} failed: outcome ${outcome} (see ${where})`);
    failed = true;
  } else {
    console.log(`js_wasm32 ${what} passed.`);
  }
}
if (failed) process.exit(1);
