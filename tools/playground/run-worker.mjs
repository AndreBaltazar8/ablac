import { runLimits } from "./run.mjs";
import { withBoundedMemory } from "./wasm-memory.mjs";
import { wasiHost } from "./wasi-preview1.mjs";

async function runThreads(wasm, limits, post) {
    const { runAblaThreads } = await import("./abla-threads.mjs");
    // Match the bundle's link settings. Only its fixed two-child example uses this runner.
    const memory = new WebAssembly.Memory({ initial: 64, maximum: limits.memoryPages, shared: true });
    const decoders = { 1: new TextDecoder(), 2: new TextDecoder() };
    let remaining = limits.outputBytes;
    const emit = (fd, text) => {
        if (text) post({ type: fd === 1 ? "stdout" : "stderr", text });
    };
    const code = await runAblaThreads({
        memory, childCount: 2,
        loadModule: () => WebAssembly.compile(wasm),
        write(_worker, fd, bytes) {
            if (!Object.hasOwn(decoders, fd)) return;
            const chunk = bytes.subarray(0, remaining);
            remaining -= chunk.length;
            emit(fd, decoders[fd].decode(chunk, { stream: true }));
            if (chunk.length < bytes.length) throw new Error("output-limit");
        },
    });
    for (const [fd, decoder] of Object.entries(decoders)) emit(Number(fd), decoder.decode());
    return { type: "exit", code };
}

async function run(request, post) {
    let host;
    let result;
    try {
        const limits = runLimits(request.limits);
        if (!(request.wasm instanceof ArrayBuffer)) throw new Error("Expected Wasm bytes");
        if (request.runtime === "threads") {
            post(await runThreads(request.wasm, limits, post));
            return;
        }
        // Bundled bare modules use the compiler worker's isolated syscall adapter.
        // They receive only the run's initial files, never the compiler's stdlib or source tree.
        if (request.runtime === "virtual-files") {
            const { boundedCompiler, compile } = await import("./host.mjs");
            const module = await boundedCompiler(request.wasm, limits.memoryPages);
            const files = new Map(Object.entries(request.files ?? {}));
            const input = new TextEncoder().encode(request.stdin ?? "");
            const result = await compile(module, new Map(), files, { root: "/", stdin: input, outputLimit: limits.outputBytes });
            if (result.stdout) post({ type: "stdout", text: result.stdout });
            if (result.stderr) post({ type: "stderr", text: result.stderr });
            const trap = result.outputTruncated ? "output-limit" : result.memoryLimit ? "memory-limit" : null;
            post(trap ? { type: "exit", trap } : { type: "exit", code: result.status ?? 0 });
            return;
        }
        const capped = withBoundedMemory(request.wasm, limits.memoryPages);
        const module = await WebAssembly.compile(capped.binary);
        if (!WebAssembly.Module.exports(module).some(({ name, kind }) =>
            name === "_start" && kind === "function")) throw new Error("Missing WASI _start");
        const imports = WebAssembly.Module.imports(module);
        const memories = imports.filter(({ kind }) => kind === "memory");
        if (memories.length !== 1 || memories[0].module !== "env" || memories[0].name !== "memory") {
            throw new Error("Expected only the playground memory import");
        }
        const memory = new WebAssembly.Memory({ initial: capped.initial, maximum: capped.maximum });
        host = wasiHost(memory, request, limits, post);
        for (const entry of imports) {
            if (entry.kind === "memory") continue;
            if (entry.kind !== "function" || entry.module !== "wasi_snapshot_preview1" ||
                !Object.hasOwn(host.imports, entry.name)) {
                throw new Error(`Unsupported import: ${entry.module}.${entry.name}`);
            }
        }
        const instance = await WebAssembly.instantiate(module, {
            env: { memory }, wasi_snapshot_preview1: host.imports,
        });
        instance.exports._start();
        result = { type: "exit", code: 0 };
    } catch (error) {
        result = host?.exit(error) ?? { type: "exit", trap: error.message || String(error) };
    }
    host?.flush();
    post(result);
}

let started = false;
globalThis.addEventListener("message", ({ data }) => {
    if (started || data?.type !== "run") return;
    started = true;
    void run(data, (message) => globalThis.postMessage(message));
});
