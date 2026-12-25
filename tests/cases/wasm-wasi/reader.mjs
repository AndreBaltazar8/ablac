import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { wasiHost } from "../../../tools/playground/wasi-preview1.mjs";

const module = new WebAssembly.Module(readFileSync(process.argv[2]));
for (const deny of ["", "path_open", "fd_filestat_get"]) {
    let instance;
    const memory = { get buffer() { return instance.exports.memory.buffer; } };
    const host = wasiHost(memory, { files: { "input.csv": "one,two\n" } },
        { memoryPages: 32, outputBytes: 4096 }, () => {});
    const calls = [];
    for (const name of ["path_open", "fd_filestat_get", "fd_close"]) {
        const original = host.imports[name];
        host.imports[name] = (...args) => {
            calls.push(name);
            return name === deny ? 76 : original(...args);
        };
    }
    instance = new WebAssembly.Instance(module, { wasi_snapshot_preview1: host.imports });
    let result = { type: "exit", code: 0 };
    try { instance.exports._start(); } catch (error) { result = host.exit(error); }
    assert.deepEqual(result, { type: "exit", code: deny ? 13 : 0 }, deny);
    assert.deepEqual(calls, deny === "path_open" ? ["path_open"] :
        ["path_open", "fd_filestat_get", "fd_close"]);
}
