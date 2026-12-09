import { setStack } from "./atomic-instance.mjs";

export function instantiateRegistry(module, memory, slot) {
    const wasi = {};
    for (const { module: namespace, name, kind } of WebAssembly.Module.imports(module)) {
        if (namespace === "wasi_snapshot_preview1" && kind === "function") {
            wasi[name] = () => { throw new Error(`unexpected WASI call ${name}`); };
        }
    }
    const guest = new WebAssembly.Instance(module, {
        env: { memory },
        wasi_snapshot_preview1: wasi,
        abla_host: { gc_monotonic_ns: () => BigInt(Math.floor(performance.now() * 1_000_000)) },
    }).exports;
    if (guest.__tls_size.value < 8) throw new Error("registry fixture needs root and region TLS");
    setStack(guest, slot, 262_144);
    return guest;
}
