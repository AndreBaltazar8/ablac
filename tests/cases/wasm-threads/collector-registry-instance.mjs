import { setStack } from "./atomic-instance.mjs";

export function instantiateRegistry(module, memory, slot) {
    const wasi = {};
    for (const { module: namespace, name, kind } of WebAssembly.Module.imports(module)) {
        if (namespace === "wasi_snapshot_preview1" && kind === "function") {
            wasi[name] = () => { throw new Error(`unexpected WASI call ${name}`); };
        }
    }
    wasi.clock_time_get = (clock, _precision, address) => {
        if (clock !== 1) throw new Error("the registry must use a monotonic clock");
        new DataView(memory.buffer).setBigUint64(address >>> 0, BigInt(Math.floor(performance.now() * 1e6)), true);
        return 0;
    };
    const guest = new WebAssembly.Instance(module, { env: { memory }, wasi_snapshot_preview1: wasi }).exports;
    if (guest.__tls_size.value < 8) throw new Error("registry fixture needs root and region TLS");
    setStack(guest, slot, 262_144);
    return guest;
}
