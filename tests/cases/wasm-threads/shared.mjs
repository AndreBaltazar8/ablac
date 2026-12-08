import { instantiate } from "./atomic-instance.mjs";

function mustReject(module, memory, imports, label) {
    try {
        new WebAssembly.Instance(module, { ...imports, env: { memory } });
    } catch (error) {
        if (error instanceof WebAssembly.LinkError) return;
        throw error;
    }
    throw new Error(`module accepted ${label}`);
}

function checkStack(guest, file) {
    const { __stack_pointer: stack, __stack_low: low, __stack_high: high, __heap_base: heap } = guest;
    if (![stack, low, high, heap].every(value => value instanceof WebAssembly.Global)) {
        throw new Error(`${file}: missing stack or heap export`);
    }
    if (stack.value !== high.value || low.value < 0 || low.value >= high.value ||
        high.value > heap.value || low.value % 16 !== 0 || high.value % 16 !== 0) {
        throw new Error(`${file}: invalid stack bounds or initial pointer`);
    }
    stack.value = high.value - 16;
    stack.value = high.value;
    if ("__tls_base" in guest) throw new Error(`${file}: __tls_base must be private`);
}

function checkTls(guest, file, required) {
    const { __tls_size: size, __tls_align: alignment, __wasm_init_tls: initialize } = guest;
    if (!required && size === undefined && alignment === undefined && initialize === undefined) return;
    if (!(size instanceof WebAssembly.Global) || !(alignment instanceof WebAssembly.Global) ||
        typeof initialize !== "function" || size.value < 0 || alignment.value < 0 ||
        required !== (size.value > 0) || (required && alignment.value === 0)) {
        throw new Error(`${file}: invalid TLS exports`);
    }
    if (required) return { size: size.value, alignment: alignment.value, initialize };
}

async function checkTlsInstances(loadModule, file) {
    const module = await loadModule(new URL(file, import.meta.url));
    const memory = new WebAssembly.Memory({ initial: 64, maximum: 16_384, shared: true });
    const first = instantiate(module, memory);
    const second = instantiate(module, memory);
    const bytes = new Uint8Array(memory.buffer);

    function initialize(guest, floor) {
        checkStack(guest, file);
        const tls = checkTls(guest, file, true);
        const base = Math.ceil(floor / tls.alignment) * tls.alignment;
        tls.initialize(base);
        const cell = Number(guest.tlsCell());
        if (cell < base || cell >= base + tls.size || bytes[cell] !== 42) {
            throw new Error(`${file}: invalid initialized TLS cell`);
        }
        return { next: base + tls.size, cell };
    }

    const a = initialize(first, first.__heap_base.value);
    bytes[a.cell] = 37;
    const b = initialize(second, a.next);
    if (a.cell === b.cell || bytes[a.cell] !== 37 || Number(first.tlsCell()) !== a.cell) {
        throw new Error(`${file}: TLS regions alias`);
    }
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
        checkStack(instance.exports, file);
        checkTls(instance.exports, file, false);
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
    for (const profile of ["fast", "release"]) {
        await checkTlsInstances(loadModule, `shared-tls-${profile}.wasm`);
    }
}
