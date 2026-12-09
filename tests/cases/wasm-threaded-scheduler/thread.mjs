import { runAblaThreads } from "./abla-threads.mjs";

export default async function checkThread(host) {
    const warnings = [];
    let workers = 0;
    let compilations = 0;
    const code = await runAblaThreads({
        ...host,
        moduleUrl: new URL("./thread.wasm", import.meta.url),
        childCount: 4,
        memory: new WebAssembly.Memory({ initial: 64, maximum: 16384, shared: true }),
        warn: message => warnings.push(message),
        createWorker(url) {
            workers++;
            return host.createWorker(url);
        },
        loadModule(url) {
            compilations++;
            return host.loadModule(url);
        },
    });
    if (code !== 42) throw new Error(`Expected guest thread result 42, got ${code}`);
    if (workers !== 3 || compilations !== 1) {
        throw new Error(`Expected one compilation and two children plus main, got ${compilations}/${workers}`);
    }
    const warning = warnings[0];
    if (warnings.length !== 1 || !warning.includes("from 4 to 2") ||
        !warning.includes("393296 bytes") || !warning.includes("262192 bytes") ||
        !warning.includes("wasmThreadStackSlots")) {
        throw new Error(`Wrong Wasm pool cap warning: ${warnings.join(" | ")}`);
    }
    return { exitCode: code, requestedChildren: 4, children: workers - 1 };
}
