function mustReject(module, memory, imports, label) {
    try {
        new WebAssembly.Instance(module, { ...imports, env: { memory } });
    } catch (error) {
        if (error instanceof WebAssembly.LinkError) return;
        throw error;
    }
    throw new Error(`module accepted ${label}`);
}

export default async function check({ loadModule }) {
    for (const [file, maximum] of [
        ["shared-fast.wasm", 16_384],
        ["shared-release.wasm", 16_384],
        ["shared-custom.wasm", 128],
        ["shared-eh-fast.wasm", 16_384],
        ["shared-eh-release.wasm", 16_384],
    ]) {
        const module = await loadModule(new URL(file, import.meta.url));
        const imports = { wasi_snapshot_preview1: {} };
        let hasMemory = false;
        for (const { module: namespace, name, kind } of WebAssembly.Module.imports(module)) {
            if (namespace === "env" && name === "memory" && kind === "memory") {
                hasMemory = true;
            } else if (namespace === "wasi_snapshot_preview1" && kind === "function") {
                imports[namespace][name] = () => { throw new Error(`unexpected WASI call ${name}`); };
            } else {
                throw new Error(`unexpected import ${namespace}.${name} (${kind})`);
            }
        }
        if (!hasMemory) throw new Error(`${file} must import env.memory`);
        const initial = 64;
        mustReject(module, new WebAssembly.Memory({ initial, maximum }), imports, "unshared memory");
        mustReject(module, new WebAssembly.Memory({ initial, maximum: maximum + 1, shared: true }), imports,
            "a maximum above the declared limit");
        const memory = new WebAssembly.Memory({ initial, maximum, shared: true });
        const instance = new WebAssembly.Instance(module, { ...imports, env: { memory } });
        if (instance.exports.memory !== memory) throw new Error(`${file}: wrong memory export`);
        if (file.startsWith("shared-eh-")) {
            const counter = new BigInt64Array(memory.buffer, memory.buffer.byteLength - 8, 1);
            const address = BigInt(counter.byteOffset);
            const retry = instance.exports.retryCase;
            if (retry(address, 11n) !== -1n || retry(address, 3n) !== 3n ||
                retry(address, 8n) !== -1n || Atomics.load(counter, 0) !== 3n) {
                throw new Error(`${file}: wrong retry, stock, or counter result`);
            }
        } else if (instance.exports.calculate(4n) !== 26n) {
            throw new Error(`${file}: wrong result`);
        }
    }
}
