import { runAblaThreads } from "./abla-threads.mjs";

function check(condition, message) {
    if (!condition) throw new Error(message);
}

async function until(predicate, message) {
    const end = performance.now() + 5000;
    while (!predicate()) {
        if (performance.now() > end) throw new Error(message);
        await new Promise(resolve => setTimeout(resolve, 1));
    }
}

export default async function checkHeapLoss(host) {
    const memory = new WebAssembly.Memory({ initial: 64, maximum: 16384, shared: true });
    const fixture = new SharedArrayBuffer(20);
    const events = new Int32Array(fixture);
    const endpoints = [];
    let metadata;
    const run = runAblaThreads({
        ...host,
        moduleUrl: new URL("./a4-heap-lock.wasm", import.meta.url),
        workerUrl: new URL("./heap-worker.mjs", import.meta.url),
        memory, stackBytes: 65536, queueCapacity: 8, childCount: 3,
        createWorker(url) {
            const worker = host.createWorker(url);
            const endpoint = { terminations: 0 };
            let closing;
            endpoint.kill = () => { closing ??= worker.terminate(); return closing; };
            endpoints.push(endpoint);
            return {
                addEventListener: (...args) => worker.addEventListener(...args),
                postMessage(message, transfer) {
                    if (message.type === "bootstrap") {
                        metadata = message.metadata;
                        message = { ...message, fixture };
                    }
                    worker.postMessage(message, transfer);
                },
                terminate() {
                    endpoint.terminations++;
                    return endpoint.kill();
                },
            };
        },
    }).then(code => ({ code }), error => ({ error }));

    try {
        await until(() => Atomics.load(events, 2) === 2 && Atomics.load(events, 3) !== 0,
            "allocator peers did not reach the heap-lock paths");
        const owner = Atomics.load(events, 1);
        const lock = new Int32Array(memory.buffer, Atomics.load(events, 3) >>> 0, 1);
        // Notify is only a waiter-count probe. The real A6 lock remains held.
        await until(() => Atomics.notify(lock, 0, 2) === 2,
            "two allocator peers did not park in the real A6 heap futex");
        const held = Atomics.load(lock, 0);
        check(held !== 0 && owner > 0 && owner < endpoints.length, "fixture did not hold the A6 lock");
        await endpoints[owner].kill();
        let timer;
        const { error } = await Promise.race([
            run,
            new Promise((_, reject) => {
                timer = setTimeout(() => reject(new Error("worker loss did not settle the cohort")), 5000);
            }),
        ]).finally(() => clearTimeout(timer));
        check(error?.message.includes(`Abla thread worker ${owner - 1} failed`),
            `worker loss did not name the held owner: ${error}`);
        check(endpoints.length === 4 && endpoints.every(item => item.terminations === 1),
            "worker loss did not terminate each parked peer");
        check(Atomics.load(lock, 0) === held, "supervisor released the abandoned heap lock");
        const address = Atomics.load(new Int32Array(metadata), 0) >>> 0;
        const words = new Int32Array(memory.buffer, address);
        check(Atomics.load(words, 8) === 2 && Atomics.load(words, 9) === owner - 1,
            "worker loss did not publish the raw cohort failure");
        return { owner: owner - 1, heapWaiters: 2, abandonedLock: held };
    } finally {
        await Promise.allSettled(endpoints.map(endpoint => endpoint.kill()));
    }
}
