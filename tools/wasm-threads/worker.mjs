// Run a portable scenario in a coordinator Worker. Child workers can use the
// same message API in both hosts. A scenario can also supply its own loader.
const isNode = typeof process !== "undefined" && !!process.versions?.node;
const node = isNode ? await import("node:worker_threads") : null;

if (node) {
    globalThis.self = new EventTarget();
    self.postMessage = (...args) => node.parentPort.postMessage(...args);
}

const createWorker = (url) => {
    if (!node) return new Worker(url, { type: "module" });

    const worker = new node.Worker(new URL(import.meta.url), {
        workerData: { entry: String(url) },
    });
    const adapter = new EventTarget();
    worker.on("message", (data) => adapter.dispatchEvent(new MessageEvent("message", { data })));
    worker.on("error", (error) => adapter.dispatchEvent(
        Object.assign(new Event("error"), { error, message: error.message }),
    ));
    worker.on("messageerror", () => adapter.dispatchEvent(new Event("messageerror")));
    worker.on("exit", code => adapter.dispatchEvent(Object.assign(new Event("exit"), { code })));
    adapter.postMessage = (...args) => worker.postMessage(...args);
    adapter.terminate = () => worker.terminate();
    return adapter;
};

const loadModule = async (url) => {
    if (node) {
        const { readFile } = await import("node:fs/promises");
        return WebAssembly.compile(await readFile(url));
    }
    const response = await fetch(url);
    if (!response.ok) throw new Error(`${url}: HTTP ${response.status}`);
    return WebAssembly.compileStreaming(response);
};

async function run(scenario) {
    try {
        const { default: check } = await import(scenario);
        const report = await check({ createWorker, loadModule });
        self.postMessage({ ok: true, report });
    } catch (error) {
        self.postMessage({ ok: false, error: error?.stack || String(error) });
    }
}

if (node?.workerData.entry) {
    await import(node.workerData.entry);
    node.parentPort.on("message", (data) => self.dispatchEvent(new MessageEvent("message", { data })));
} else if (node) {
    await run(node.workerData.scenario);
} else {
    self.addEventListener("message", ({ data }) => run(data.scenario), { once: true });
}
