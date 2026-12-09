import { instantiate, setStack } from "./atomic-instance.mjs";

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
        (required && size.value === 0) || (size.value > 0 && alignment.value === 0)) {
        throw new Error(`${file}: invalid TLS exports`);
    }
    if (size.value > 0) return { size: size.value, alignment: alignment.value, initialize };
}

async function checkTlsInstances(loadModule, file) {
    const module = await loadModule(new URL(file, import.meta.url));
    const memory = new WebAssembly.Memory({ initial: 64, maximum: 16_384, shared: true });
    const first = instantiate(module, memory, 0);
    const second = instantiate(module, memory, 1);
    const bytes = new Uint8Array(memory.buffer);
    const words = new DataView(memory.buffer);

    function initialize(guest, floor) {
        const tls = checkTls(guest, file, true);
        const base = Math.ceil(floor / tls.alignment) * tls.alignment;
        tls.initialize(base);
        const addresses = [guest.tlsCell(), guest.rootCell(), guest.regionCell()].map(Number);
        if (new Set(addresses).size !== addresses.length ||
            addresses.some(cell => cell < base || cell + 4 > base + tls.size || cell % 4 !== 0)) {
            throw new Error(`${file}: invalid TLS cell addresses`);
        }
        const [cell, root, region] = addresses;
        if (bytes[cell] !== 42 || words.getInt32(root, true) !== 0 ||
            words.getInt32(region, true) !== 0 || guest.stmDescriptor() !== 0n) {
            throw new Error(`${file}: TLS initial state is wrong`);
        }
        return { next: base + tls.size, base, cell, root, region };
    }

    const a = initialize(first, first.__stack_low.value);
    bytes[a.cell] = 37;
    words.setInt32(a.root, 123, true);
    words.setInt32(a.region, 456, true);
    first.setStmDescriptor(0x1234_5678_9abcn);
    const b = initialize(second, a.next);
    if (a.cell === b.cell || bytes[a.cell] !== 37 || Number(first.tlsCell()) !== a.cell ||
        words.getInt32(a.root, true) !== 123 || words.getInt32(a.region, true) !== 456 ||
        first.stmDescriptor() !== 0x1234_5678_9abcn) {
        throw new Error(`${file}: TLS regions alias`);
    }
    initialize(first, a.base);

    const high = second.__stack_pointer.value;
    const frame = Number(second.writeFrame());
    if (frame < high - 65_536 || frame + 128 > high || words.getInt32(frame, true) !== 42) {
        throw new Error(`${file}: the leaf did not use its stack slot`);
    }
    second.__set_stack_limits(high, high - 32);
    bytes.fill(0x5a, high - 256, high - 32);
    let trapped = false;
    try {
        second.writeFrame();
    } catch (error) {
        if (!(error instanceof WebAssembly.RuntimeError)) throw error;
        trapped = true;
    }
    if (!trapped || second.__stack_pointer.value !== high ||
        bytes.subarray(high - 256, high - 32).some(byte => byte !== 0x5a)) {
        throw new Error(`${file}: stack overflow did not trap before the frame write`);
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
        setStack(instance.exports);
        const tls = checkTls(instance.exports, file, false);
        if (tls) {
            const floor = instance.exports.__stack_low.value;
            tls.initialize(Math.ceil(floor / tls.alignment) * tls.alignment);
        }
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
    for (const profile of ["fast", "release", "debug"]) {
        await checkTlsInstances(loadModule, `shared-tls-${profile}.wasm`);
    }
}
