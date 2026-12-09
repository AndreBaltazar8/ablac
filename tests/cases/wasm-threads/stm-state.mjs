import { instantiate } from "./atomic-instance.mjs";

function request(worker, message) {
    return new Promise((resolve, reject) => {
        worker.addEventListener("error", event => reject(event.error ?? new Error(event.message)), { once: true });
        worker.addEventListener("message", ({ data }) => resolve(data), { once: true });
        worker.postMessage(message);
    });
}

async function exercise({ createWorker, loadModule }, file) {
    const module = await loadModule(new URL(file, import.meta.url));
    const memory = new WebAssembly.Memory({ initial: 80, maximum: 2048, shared: true });
    const main = instantiate(module, memory, 0, 262_144);
    main.share();
    const barrier = new Int32Array(new SharedArrayBuffer(8));
    const workers = [];
    try {
        const firstUse = [1, 2].map(slot => {
            const worker = createWorker(new URL("./stm-state-worker.mjs", import.meta.url));
            workers.push(worker);
            return request(worker, { action: "start", module, memory, barrier: barrier.buffer, slot });
        });
        const release = async () => {
            while (Atomics.load(barrier, 0) !== workers.length) {
                await new Promise(resolve => setTimeout(resolve, 1));
            }
            Atomics.store(barrier, 1, 1);
            Atomics.notify(barrier, 1);
        };
        const [left, right] = await Promise.all([...firstUse, release()]);
        if (left.state !== right.state || left.state !== main.state() ||
            left.descriptor === right.descriptor) {
            throw new Error("workers did not publish one STM state and distinct descriptors");
        }

        const words = new DataView(memory.buffer);
        const descriptors = new Set([left.descriptor, right.descriptor]);
        // Both workers have returned to their event loops; the list is stable.
        let link = words.getBigUint64(Number(left.state) + 152, true);
        while (link !== 0n) {
            if (!descriptors.delete(link)) throw new Error("unexpected STM descriptor in the shared list");
            link = words.getBigUint64(Number(link) + 144, true);
        }
        if (descriptors.size) throw new Error("a worker was missing from the shared STM list");

        const retired = await Promise.all(workers.map(worker => request(worker, { action: "retire" })));
        if (retired.some(message => message !== "retired") ||
            new DataView(memory.buffer).getBigUint64(Number(left.state) + 152, true) !== 0n) {
            throw new Error("worker exit did not empty the STM descriptor list");
        }
    } finally {
        await Promise.all(workers.map(worker => worker.terminate()));
    }
}

export default async function check(host) {
    for (const profile of ["fast", "release"]) {
        await exercise(host, `stm-state-${profile}.wasm`);
    }
}
