import { instantiate } from "./atomic-instance.mjs";

function assertEqual(actual, expected) {
    if (actual !== expected) throw new Error(`expected ${expected}, got ${actual}`);
}

async function exercise({ createWorker, loadModule }, file) {
    const module = await loadModule(new URL(file, import.meta.url));
    const memory = new WebAssembly.Memory({ initial: 64, maximum: 64, shared: true });
    const guest = instantiate(module, memory);
    // Reserve the last page away from the test module's data and stack.
    const address = BigInt(memory.buffer.byteLength - 65_536);
    const counter = new BigInt64Array(memory.buffer, Number(address) + 8, 1);
    const waitAddress = address + 16n;

    guest.store(waitAddress, -13);
    assertEqual(guest.load(waitAddress), -13);
    assertEqual(guest.cas(waitAddress, 7, 3), -13);
    assertEqual(guest.cas(waitAddress, -13, 3), -13);
    assertEqual(guest.exchange(waitAddress, 0), 3);
    assertEqual(guest.wait(waitAddress, 9, 0n), 1);
    assertEqual(guest.wait(waitAddress, 0, 0n), 2);
    const wide = 1n << 40n;
    assertEqual(guest.wide(address + 24n, wide), wide + 1n);

    const workers = [];
    const repetitions = 20_000;
    let waiting;
    const ready = new Promise((resolve) => { waiting = resolve; });
    try {
        const all = [false, true].map((wait) => new Promise((resolve, reject) => {
            const worker = createWorker(new URL("./atomic-worker.mjs", import.meta.url));
            workers.push(worker);
            worker.addEventListener("error", (event) => reject(event.error ?? new Error(event.message)), { once: true });
            worker.addEventListener("message", ({ data }) => {
                if (data === "waiting") waiting();
                else if (data === (wait ? 0 : "done")) resolve();
                else reject(new Error(`unexpected worker result ${data}`));
            });
            worker.postMessage({ module, memory, slot: workers.length, address, repetitions, wait });
        }));
        const notify = async () => {
            await ready;
            const deadline = Date.now() + 4_000;
            while (Date.now() < deadline) {
                if (guest.notify(waitAddress, 1) === 1) return;
                await new Promise((resolve) => setTimeout(resolve, 1));
            }
            throw new Error("notify did not wake a waiter");
        };
        await Promise.all([...all, notify()]);
        assertEqual(guest.load(address), 2 * repetitions);
        assertEqual(Atomics.load(counter, 0), BigInt(2 * repetitions));
    } finally {
        await Promise.all(workers.map((worker) => worker.terminate()));
    }
}

export default async function check(host) {
    for (const file of ["atomics-fast.wasm", "atomics-release.wasm", "atomics-external.wasm", "atomics-units.wasm"]) {
        await exercise(host, file);
    }
}
