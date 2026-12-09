import { instantiate } from "./atomic-instance.mjs";

function assertEqual(actual, expected) {
    if (actual !== expected) throw new Error(`expected ${expected}, got ${actual}`);
}

async function wakeWaiter(words, index) {
    const deadline = Date.now() + 2_000;
    while (Date.now() < deadline) {
        if (Atomics.notify(words, index, 1) === 1) return;
        await new Promise((resolve) => setTimeout(resolve, 1));
    }
    throw new Error(`no waiter rechecked and waited on futex word ${index}`);
}

async function exercise({ createWorker, loadModule }, file) {
    const module = await loadModule(new URL(file, import.meta.url));
    const memory = new WebAssembly.Memory({ initial: 64, maximum: 64, shared: true });
    const guest = instantiate(module, memory);
    const address = BigInt(memory.buffer.byteLength - 65_536);
    const words = new Int32Array(memory.buffer, Number(address), 21);
    const mutex = 0;
    const condition = 16;
    const counter = 18;
    const turn = 19;
    const exchanges = 20;
    const workers = [];

    function run(operation, argument) {
        return new Promise((resolve, reject) => {
            const worker = createWorker(new URL("./futex-worker.mjs", import.meta.url));
            workers.push(worker);
            worker.addEventListener("error", (event) => reject(event.error ?? new Error(event.message)), { once: true });
            worker.addEventListener("message", ({ data }) => {
                if (data === "done") resolve();
                else reject(new Error(`unexpected worker result ${data}`));
            }, { once: true });
            worker.postMessage({ module, memory, slot: workers.length, address, operation, argument });
        });
    }

    try {
        Atomics.store(words, mutex, -1);
        Atomics.store(words, condition, -1);
        guest.initialize(address);
        assertEqual(Atomics.load(words, mutex), 0);
        assertEqual(Atomics.load(words, condition), 0);

        // waitAsync registers before returning. The contended unlock must
        // wake it even if no other operation touches this word afterward.
        guest.lock(address);
        assertEqual(Atomics.exchange(words, mutex, 2), 1);
        const wake = Atomics.waitAsync(words, mutex, 2);
        assertEqual(wake.async, true);
        guest.unlock(address);
        let timer;
        try {
            const timeout = new Promise((resolve) => {
                timer = setTimeout(() => resolve("timed-out"), 2_000);
            });
            assertEqual(await Promise.race([wake.value, timeout]), "ok");
        } finally {
            clearTimeout(timer);
        }
        assertEqual(Atomics.load(words, mutex), 0);

        // Wake a real Wasm waiter without unlocking. It has to try again
        // and go back to sleep before it can enter the critical section.
        guest.lock(address);
        const increment = run("increment", 1);
        await Promise.all([increment, (async () => {
            await wakeWaiter(words, mutex);
            await wakeWaiter(words, mutex);
            assertEqual(Atomics.load(words, counter), 0);
            guest.unlock(address);
        })()]);
        assertEqual(Atomics.load(words, counter), 1);

        await Promise.all(Array.from({ length: 4 }, () => run("increment", 10_000)));
        assertEqual(Atomics.load(words, counter), 40_001);

        // A notification alone must not finish the condition wait.
        const waiting = run("wait");
        await Promise.all([waiting, (async () => {
            await wakeWaiter(words, condition);
            await wakeWaiter(words, condition);
            guest.broadcast(address);
        })()]);
        assertEqual(Atomics.load(words, condition), 1);

        await Promise.all([run("pingPong", 0), run("pingPong", 1)]);
        assertEqual(Atomics.load(words, turn), 0);
        assertEqual(Atomics.load(words, exchanges), 4000);
    } finally {
        await Promise.all(workers.map((worker) => worker.terminate()));
    }
}

export default async function check(host) {
    for (const file of ["futex-fast.wasm", "futex-release.wasm"]) {
        await exercise(host, file);
    }
}
