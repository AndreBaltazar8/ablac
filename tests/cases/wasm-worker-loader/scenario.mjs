import { loadAblaWorkers } from "./abla-worker.mjs";

async function startPool({ createWorker, loadModule }, wasmUrl) {
    let compilations = 0;
    let instances = 0;
    const pool = await loadAblaWorkers({
        createWorker(url) {
            instances++;
            return createWorker(url);
        },
        loadModule(url) {
            compilations++;
            return loadModule(wasmUrl ?? url);
        },
    });
    if (pool.size !== 4 || compilations !== 1 || instances !== 4) {
        await pool.close();
        throw new Error("expected four prestarted workers from one module compilation");
    }
    return pool;
}

export default async function check(host) {
    const jobs = [19n, -5n, 12345678901234567n, 0n];
    const compute = await startPool(host);
    try {
        const results = await Promise.all(jobs.map(job => compute.run(job)));
        if (results.some((result, index) => result !== jobs[index] + 23n)) {
            throw new Error("the selected Abla worker handler returned the wrong result");
        }
    } finally {
        await compute.close();
    }

    const stateful = await startPool(host, new URL("./stateful.wasm", import.meta.url));
    try {
        await Promise.all(jobs.map(async (first, index) => {
            if (await stateful.run(first, index) !== first ||
                await stateful.run(23n, index) !== first + 23n) {
                throw new Error(`worker ${index} did not retain its own counter`);
            }
        }));
    } finally {
        await stateful.close();
    }
}
