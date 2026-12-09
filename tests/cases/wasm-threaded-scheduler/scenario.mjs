import { runAblaThreads } from "./abla-threads.mjs";

function check(condition, message) {
    if (!condition) throw new Error(message);
}

async function fixture(host, mode) {
    const memory = new WebAssembly.Memory({ initial: 64, maximum: 16384, shared: true });
    const fixture = new SharedArrayBuffer(12);
    const endpoints = [];
    let metadata;
    const run = runAblaThreads({
        ...host,
        moduleUrl: new URL("./jobs.wasm", import.meta.url),
        workerUrl: new URL("./jobs-worker.mjs", import.meta.url),
        memory, stackBytes: 65536, queueCapacity: 2, childCount: 1,
        createWorker(url) {
            const worker = host.createWorker(url);
            const endpoint = { terminations: 0 };
            endpoints.push(endpoint);
            return {
                addEventListener: (...args) => worker.addEventListener(...args),
                postMessage(message, transfer) {
                    if (message.type === "bootstrap") {
                        metadata = message.metadata;
                        message = { ...message, fixture, mode };
                    }
                    worker.postMessage(message, transfer);
                },
                terminate() {
                    endpoint.terminations++;
                    return worker.terminate();
                },
            };
        },
    });
    let outcome;
    try {
        outcome = await run;
    } catch (error) {
        outcome = error;
    }
    check(endpoints.length === 2 && endpoints.every(item => item.terminations === 1),
        "thread pool did not terminate each worker exactly once");
    const address = Atomics.load(new Int32Array(metadata), 0) >>> 0;
    const words = new Int32Array(memory.buffer, address);
    if (mode === 0) {
        if (outcome instanceof Error) throw outcome;
        check(outcome === 0 && Atomics.load(new Int32Array(fixture), 2) === 39,
            "scheduled jobs missed or changed results");
        check(Atomics.load(words, 8) === 0, "deliberate main exit was published as a failure");
    } else {
        const [reason, detail] = mode === 1 ? [3, "thread pool exhausted"] :
            [1, "stack overflow or invalid memory access"];
        check(outcome instanceof Error && outcome.message.includes(`thread worker 0 failed: ${detail}`),
            `wrong worker failure: ${outcome}`);
        check(Atomics.load(words, 8) === reason && Atomics.load(words, 9) === 0,
            "worker failure was not published through the fatal ABI");
    }
}

export default async function checkScheduler(host) {
    await fixture(host, 0);
    await fixture(host, 1);
    await fixture(host, 2);
    return { queueCapacity: 2, resultSum: 39, exhausted: true, tlsReset: true, namedTrap: true };
}
