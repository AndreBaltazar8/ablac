export function setStack(guest, slot = 0, bytes = 65_536) {
    const high = guest.__stack_high.value - slot * bytes;
    const low = high - bytes;
    if (low < guest.__stack_low.value) throw new Error("worker stack exceeds reservation");
    guest.__set_stack_limits(high, low);
    guest.__stack_pointer.value = high;
}

export function instantiate(module, memory, slot, stackBytes) {
    const wasi = {};
    for (const { module: namespace, name, kind } of WebAssembly.Module.imports(module)) {
        if (namespace === "wasi_snapshot_preview1" && kind === "function") {
            wasi[name] = () => { throw new Error(`unexpected WASI call ${name}`); };
        }
    }
    const guest = new WebAssembly.Instance(module, { env: { memory }, wasi_snapshot_preview1: wasi }).exports;
    setStack(guest, slot, stackBytes);
    return guest;
}
