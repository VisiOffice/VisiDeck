// Runs the save and load acceptance in a js_wasm32 build.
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
    throw new Error(`the codec called ${from}.${name}`);
  };
}

const { exports } = await WebAssembly.instantiate(module, imports);
exports._start?.();
const outcome = exports.codec_scenario();
if (outcome !== 0) {
  console.error(`js_wasm32 save and load acceptance failed: outcome ${outcome} (see tests/codec_scenario)`);
  process.exit(1);
}
console.log("js_wasm32 save and load acceptance passed.");
