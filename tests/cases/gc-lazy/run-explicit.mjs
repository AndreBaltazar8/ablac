import { readFileSync } from "node:fs";

const module = new WebAssembly.Module(readFileSync(process.argv[2]));
const collecting = new WebAssembly.Instance(module, {}).exports;
const reference = new WebAssembly.Instance(module, {}).exports;
const actual = collecting.runLazy(1);
const expected = reference.runLazy(0);
if (actual <= 0n || actual !== expected) {
    throw new Error(`explicit lazy sweep: ${actual} collecting, ${expected} never collecting`);
}
console.log(`explicit lazy sweep: ${actual} in both instances`);
const pacing = collecting.pacing();
if (pacing !== 1n) throw new Error(`lazy pacing: pinned payload accounting failed at ${pacing}`);
console.log("lazy pacing: kept bytes match eager and freed uploads drop out");
