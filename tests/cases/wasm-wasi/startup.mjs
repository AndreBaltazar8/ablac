import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { WASI } from "node:wasi";

const module = new WebAssembly.Module(readFileSync(process.argv[2]));
const args = ["app", "two"];
const env = { ITEM: "yes" };

function check(name, options, expected, fail) {
    const wasi = new WASI({ version: "preview1", returnOnExit: true, ...options });
    const host = { ...wasi.wasiImport };
    const calls = [];
    for (const getter of ["args_get", "environ_get"]) {
        host[getter] = (...params) => {
            calls.push(getter);
            return getter === fail ? 28 : wasi.wasiImport[getter](...params);
        };
    }
    const instance = new WebAssembly.Instance(module, { wasi_snapshot_preview1: host });
    assert.equal(wasi.start(instance), expected, name);
    const wanted = [];
    if (options.args?.length) wanted.push("args_get");
    if (fail !== "args_get" && options.env?.ITEM) wanted.push("environ_get");
    assert.deepEqual(calls, wanted, name);
}

check("Node defaults", {}, 8);
check("explicit empty vectors", { args: [], env: {} }, 8);
check("argv only", { args }, 11);
check("environment only", { env }, 12);
check("both", { args, env }, 15);
check("argv failure", { args, env }, 1, "args_get");
check("environment failure", { args, env }, 1, "environ_get");
