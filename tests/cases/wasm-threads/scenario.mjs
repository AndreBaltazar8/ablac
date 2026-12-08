// Until a threaded target is available, check the harness with a regular
// Abla module and a memory shared by the hosts of its two instances.
export default async function check({ createWorker, loadModule }) {
    const module = await loadModule(new URL("./harness.wasm", import.meta.url));
    const memory = new WebAssembly.Memory({ initial: 1, maximum: 1, shared: true });
    if (!(memory.buffer instanceof SharedArrayBuffer)) throw new Error("expected shared memory");
    const results = new Int32Array(memory.buffer, 0, 3);
    const workers = [];
    try {
        const all = [1, 2].map((index) => new Promise((resolve, reject) => {
            const worker = createWorker(new URL("./calculate.mjs", import.meta.url));
            workers.push(worker);
            worker.addEventListener("error", (error) => reject(error.error ?? new Error(error.message)), { once: true });
            worker.addEventListener("message", ({ data }) => {
                if (data === index) resolve();
                else reject(new Error(`worker ${index} reported ${data}`));
            }, { once: true });
            worker.postMessage({ module, memory, index });
        }));
        await Promise.all(all);
        if (Atomics.load(results, 0) !== 2 ||
            Atomics.load(results, 1) !== 11 || Atomics.load(results, 2) !== 14) {
            throw new Error(`unexpected shared results: ${Array.from(results)}`);
        }
    } finally {
        await Promise.all(workers.map((worker) => worker.terminate()));
    }
}
