export function setStack(guest, slot = 0, bytes = 65_536) {
    const high = guest.__stack_high.value - slot * bytes;
    let low = high - bytes;
    if (low < guest.__stack_low.value) throw new Error("worker stack exceeds reservation");
    const tlsSize = guest.__tls_size?.value ?? 0;
    let tlsBase = 0;
    if (tlsSize > 0) {
        const tlsAlignment = guest.__tls_align.value;
        if (tlsAlignment <= 0) throw new Error("worker TLS has invalid alignment");
        tlsBase = Math.ceil(low / tlsAlignment) * tlsAlignment;
        low = Math.ceil((tlsBase + tlsSize) / 16) * 16;
        if (low >= high) throw new Error("worker TLS exceeds reservation");
    }
    guest.__stack_pointer.value = high;
    guest.__set_stack_limits(high, low);
    if (tlsSize > 0) guest.__wasm_init_tls(tlsBase);
}

export function instantiate(module, memory, slot, stackBytes, extraEnv = {}) {
    const wasi = {};
    for (const { module: namespace, name, kind } of WebAssembly.Module.imports(module)) {
        if (namespace === "wasi_snapshot_preview1" && kind === "function") {
            wasi[name] = () => { throw new Error(`unexpected WASI call ${name}`); };
        }
    }
    const guest = new WebAssembly.Instance(module, { env: { ...extraEnv, memory }, wasi_snapshot_preview1: wasi }).exports;
    setStack(guest, slot, stackBytes);
    return guest;
}
