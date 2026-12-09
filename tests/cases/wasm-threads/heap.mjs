import { instantiate } from "./atomic-instance.mjs";

function equal(actual, expected) {
    if (actual !== expected) throw new Error(`expected ${expected}, got ${actual}`);
}

async function churn({ createWorker }, module, memory, count) {
    const rangesBuffer = new SharedArrayBuffer((1 + count * 8 * 2) * Int32Array.BYTES_PER_ELEMENT);
    const barrier = new SharedArrayBuffer(2 * Int32Array.BYTES_PER_ELEMENT);
    const start = new Int32Array(barrier);
    const workers = [];
    try {
        const completions = [];
        for (let id = 0; id < count; id++) {
            const worker = createWorker(new URL("./heap-worker.mjs", import.meta.url));
            workers.push(worker);
            completions.push(new Promise((resolve, reject) => {
                worker.addEventListener("error", (event) => reject(event.error ?? new Error(event.message)), { once: true });
                worker.addEventListener("message", ({ data }) => {
                    if (data === "done") resolve();
                    else reject(new Error(`unexpected worker result ${data}`));
                }, { once: true });
                worker.postMessage({ module, memory, rangesBuffer, barrier, id, count });
            }));
        }
        const ready = async () => {
            while (Atomics.load(start, 0) < count) await new Promise((resolve) => setTimeout(resolve, 1));
            Atomics.store(start, 1, 1);
            Atomics.notify(start, 1);
        };
        await Promise.all([...completions, ready()]);
    } finally {
        await Promise.all(workers.map((worker) => worker.terminate()));
    }
}

function mustTrap(operation) {
    try {
        operation();
    } catch (error) {
        if (error instanceof WebAssembly.RuntimeError) return;
        throw error;
    }
    throw new Error("guest accepted an allocation exceeding its limit");
}

export default async function check(host) {
    const module = await host.loadModule(new URL("heap.wasm", import.meta.url));
    const memory = new WebAssembly.Memory({ initial: 80, maximum: 2048, shared: true });
    const guest = instantiate(module, memory, 0, 262_144);
    const baseline = guest.live();
    // Before publication, the ordinary single-mutator collection still works.
    guest.allocate(128n);
    if (guest.collect() < 128n) throw new Error("single-mutator collection did not reclaim a block");
    equal(guest.live(), baseline);
    const collections = guest.collections();
    guest.share();

    await churn(host, module, memory, 12);
    equal(guest.live(), baseline);
    if (memory.buffer.byteLength <= 80 * 65_536) throw new Error("workers never exercised memory.grow");

    // In the interim runtime, even explicit and low-threshold requests cannot sweep.
    const beforePressure = memory.buffer.byteLength;
    guest.growth(1n);
    const sizes = Array(4).fill(BigInt(Math.floor(beforePressure / 2) + 65_536));
    const garbage = [];
    for (const bytes of sizes) {
        garbage.push(guest.allocate(bytes));
        guest.pressure();
        if (guest.collections() !== collections) throw new Error("shared pressure sweep ran");
        if (guest.collect() !== 0n || guest.collections() !== collections) {
            throw new Error("shared manual sweep ran");
        }
    }
    equal(guest.collections(), collections);
    equal(guest.live(), baseline + sizes.reduce((sum, size) => sum + size, 0n));
    if (memory.buffer.byteLength <= beforePressure) throw new Error("shared mode did not grow under pressure");
    for (const pointer of garbage) guest.release(pointer);
    const beforeReuse = memory.buffer.byteLength;
    const reused = guest.allocate(sizes[0]);
    guest.release(reused);
    equal(memory.buffer.byteLength, beforeReuse);
    equal(guest.live(), baseline);

    const objects = guest.census();
    const uninitializedObject = guest.object_block();
    // In shared mode census must never look at the new object's descriptor.
    new DataView(memory.buffer).setBigUint64(Number(uninitializedObject), 0xffff_ffffn, true);
    equal(guest.census(), objects + 1n);
    guest.release(uninitializedObject);

    guest.limit(baseline + 16n);
    mustTrap(() => guest.allocate(17n));
    const pointer = guest.allocate(16n);
    guest.release(pointer);
    equal(guest.live(), baseline);

    const capped = new WebAssembly.Memory({ initial: 80, maximum: 80, shared: true });
    const isolated = instantiate(module, capped);
    isolated.share();
    mustTrap(() => isolated.raw_allocate(6_000_000n));
}
