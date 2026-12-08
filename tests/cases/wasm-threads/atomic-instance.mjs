export function instantiate(module, memory) {
    const wasi = {};
    for (const { module: namespace, name, kind } of WebAssembly.Module.imports(module)) {
        if (namespace === "wasi_snapshot_preview1" && kind === "function") {
            wasi[name] = () => { throw new Error(`unexpected WASI call ${name}`); };
        }
    }
    return new WebAssembly.Instance(module, { env: { memory }, wasi_snapshot_preview1: wasi }).exports;
}
