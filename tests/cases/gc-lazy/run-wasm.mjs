// Two instances of tests/cases/gc-lazy/wasm.ab: one collects under pressure (sweeping lazily), the other never collects.
// Every round's result must agree; the collecting one must have swept lazily and stayed small.
import { readFileSync } from "node:fs";

const module = new WebAssembly.Module(readFileSync(process.argv[2]));
const rounds = Number(process.argv[3] ?? 400);
const collecting = new WebAssembly.Instance(module, {}).exports;
const reference = new WebAssembly.Instance(module, {}).exports;
collecting.setup(1);
reference.setup(0);
for (let round = 0; round < rounds; round++) {
    const a = collecting.churn(round), b = reference.churn(round);
    if (a !== b) throw new Error(`round ${round}: ${a} collecting, ${b} never collecting`);
}
const lazy = Number(collecting.lazySweeps()), collections = Number(collecting.collections());
const memory = collecting.memory.buffer.byteLength, referenceMemory = reference.memory.buffer.byteLength;
if (lazy < 5) throw new Error(`${lazy} lazy sweeps in ${collections} collections`);
if (memory * 2 > referenceMemory) throw new Error(`collecting memory ${memory} not well below ${referenceMemory}`);
console.log(`gc lazy wasm: ${rounds} rounds agree, ${lazy} lazy sweeps in ${collections} collections, memory ${(memory / 1e6).toFixed(1)} MB vs ${(referenceMemory / 1e6).toFixed(1)} MB`);
