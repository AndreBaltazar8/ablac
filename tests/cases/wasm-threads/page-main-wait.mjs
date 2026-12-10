import { instantiate } from "./atomic-instance.mjs";

async function exercise({ createWorker, loadModule }, profile) {
    const module = await loadModule(new URL(`./page-main-wait-${profile}.wasm`, import.meta.url));
    const memory = new WebAssembly.Memory({ initial: 64, maximum: 64, shared: true });
    const address = BigInt(memory.buffer.byteLength - 65_536);
    const word = new Int32Array(memory.buffer, Number(address), 1);
    const worker = createWorker(new URL("./page-main-wait-worker.mjs", import.meta.url));
    try {
        let taskRan = false;
        const guest = instantiate(module, memory, 0, undefined, {
            page_wait: new WebAssembly.Suspending(async (pointer) => {
                if (pointer !== address) throw new Error("wrong shared wait address");
                const wait = Atomics.waitAsync(word, 0, 0, 4_000);
                if (!wait.async) throw new Error(`page did not enter the wait queue: ${wait.value}`);
                // Only a new page task can start the notifier.
                setTimeout(() => {
                    taskRan = true;
                    worker.postMessage({ module, memory, address });
                }, 0);
                return (await wait.value) === "ok" ? 0 : 2;
            }),
        });

        let rawError;
        try {
            guest.raw_wait(address);
        } catch (error) {
            rawError = error;
        }
        if (!(rawError instanceof WebAssembly.RuntimeError)) {
            throw new Error(`page raw wait did not trap: ${rawError}`);
        }

        const reply = new Promise((resolve, reject) => {
            worker.addEventListener("message", ({ data }) => resolve(data), { once: true });
            worker.addEventListener("error", event => reject(event.error ?? new Error(event.message)), { once: true });
        });
        const [result, { workerWait, notified }] = await Promise.all([
            WebAssembly.promising(guest.suspending_wait)(address),
            reply,
        ]);
        if (result !== 42 || !taskRan) throw new Error(`suspending page wait returned ${result}`);
        if (workerWait !== 2 || notified !== 1) {
            throw new Error(`worker wait/notify returned ${workerWait}/${notified}`);
        }
    } finally {
        await worker.terminate();
    }
}

export default async function check(host) {
    if (typeof WebAssembly.Suspending !== "function" || typeof WebAssembly.promising !== "function" ||
        typeof Atomics.waitAsync !== "function") {
        return { skipped: "page wait proof requires JSPI and Atomics.waitAsync" };
    }
    for (const profile of ["fast", "release"]) await exercise(host, profile);
    return { profiles: ["fast", "release"], workerNotify: true, pageTask: true };
}
