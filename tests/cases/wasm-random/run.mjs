// node run.mjs probe.wasm wasi.wasm: the bare module against abla_host hosts (good, failing, no progress, short) and the WASI module against a good and a failing random_get.
import { readFileSync } from "node:fs";
import { randomFillSync } from "node:crypto";
import assert from "node:assert/strict";
const fail = (m) => { console.error(`wasm-random: ${m}`); process.exit(1); };
const bare = new WebAssembly.Module(readFileSync(process.argv[2]));
function host(mode) {
    let memory;
    const abla_host = {
        write: (fd, data, length) => length, exit: (c) => { throw new Error("exit " + c); }, clock_ns: () => 0n,
        random: (data, length) => {
            if (typeof mode === "function") return mode(memory, data, length);
            if (mode === "good") { randomFillSync(new Uint8Array(memory.buffer, data, length)); return length; }
            if (mode === "error") return -5;
            if (mode === "zero") return 0;
            if (mode === "short") { randomFillSync(new Uint8Array(memory.buffer, data, 1)); return 1; }
        }
    };
    const instance = new WebAssembly.Instance(bare, { abla_host });
    memory = instance.exports.memory;
    return instance.exports;
}
for (const mode of ["good", "short"]) {
    const e = host(mode);
    const die = e.roll(1n, 6n);
    assert.ok(die >= 1n && die <= 6n);
    if (e.draw(32n) !== 32n || e.secure(32n) !== 32n || e.keygen() !== 32n) fail(`${mode} host: no 32 random bytes`);
}
for (const mode of ["error", "zero"]) {
    const e = host(mode);
    assert.equal(e.roll(1n, 6n), -2n);
    if (e.draw(32n) !== 0n || e.secure(32n) >= 0n || e.keygen() !== -1n) fail(`${mode} host: a failing host's call gave bytes or a key`);
}
// Inject through the real host ABI. No test hooks in the library.
const script = [];
const fixedHost = host((memory, data, length) => {
    assert.equal(length, 8);
    assert.ok(script.length, 'unexpected draw');
    const word = script.shift();
    if (word === null) return -5;
    new DataView(memory.buffer).setBigUint64(data, word);
    return length;
});
function fixed(first, last, words, expected) {
    script.push(...words);
    assert.equal(fixedHost.roll(first, last), expected, `range ${first}..${last}, first word ${words[0]}`);
    assert.equal(script.length, 0, 'too few draws');
}
assert.equal(host((memory, data, length) => length === 8 ? 1 : -5).roll(1n, 6n), -2n);
const domain = 1n << 64n;
const min = -(domain >> 1n), max = ~min;
fixed(max, min, [], -1n);
fixed(min, min, [], min);
fixed(max, max, [], max);
fixed(1n, 6n, [null], -2n);
fixed(1n, 6n, [0n, null], -2n);
fixed(1n, 6n, Array(128).fill(0n), -3n);
fixed(1n, 6n, [...Array(127).fill(0n), 4n], 5n);
for (const [first, last] of [[min,max], [min,max-1n], [min,0n], [min,-1n], [-7n,7n], [-6n,-1n], [max-1n,max]]) {
    const width = last - first + 1n, threshold = domain % width;
    for (const word of [threshold, width - 1n, domain - 1n])
        fixed(first, last, [word], first + word % width);
    if (threshold) fixed(first, last, [threshold - 1n, threshold], first + threshold);
}
// Exhaust a byte-sized model, then check the actual 64-bit cutoff for every width.
for (let width = 1; width <= 256; width++) {
    const counts = Array(width).fill(0);
    for (let word = 256 % width; word < 256; word++) counts[word % width]++;
    assert.ok(counts.every(n => n === Math.floor(256 / width)));
    if (width === 1) continue;
    const w = BigInt(width), t = domain % w;
    fixed(1n, w, t ? [t - 1n, t] : [0n], 1n + t);
}
// A WASI host of its own (node's WASI does not run these modules): random_get fills or fails, environ and args are empty, proc_exit ends the run with its code.
class Exit extends Error { constructor(code) { super("exit"); this.code = code; } }
function wasi(stub) {
    const module = new WebAssembly.Module(readFileSync(process.argv[3]));
    let memory;
    const calls = {
        proc_exit: (code) => { throw new Exit(code); },
        random_get: (data, length) => {
            if (stub) return 29; // EIO
            randomFillSync(new Uint8Array(memory.buffer, data, length));
            return 0;
        }
    };
    const imports = {};
    for (const entry of WebAssembly.Module.imports(module)) imports[entry.name] = calls[entry.name] ?? (() => 0);
    const instance = new WebAssembly.Instance(module, { wasi_snapshot_preview1: imports });
    memory = instance.exports.memory;
    try { instance.exports._start(); } catch (error) { if (error instanceof Exit) return error.code; throw error; }
    return 0;
}
if (wasi(false) !== 0) fail("WASI: random_get did not give 32 random bytes");
if (wasi(true) !== 7) fail("WASI: a failing random_get did not fail the call");
console.log("wasm-random: abla_host.random and WASI random_get are the source with no cryptoSetRandom; a failing host fails the call");
