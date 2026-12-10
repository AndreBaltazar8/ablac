import { prepareAblaPageMain } from "./abla-thread-page-main.mjs";

async function observe(words, index) {
    const deadline = performance.now() + 4500;
    for (;;) {
        const value = Atomics.load(words, index);
        if (value !== 0) return value;
        const remaining = deadline - performance.now();
        if (remaining <= 0) throw new Error(`no collector fixture progress at word ${index}`);
        await Atomics.waitAsync(words, index, 0, remaining).value;
    }
}

function release(words, index) {
    Atomics.store(words, index, 1);
    Atomics.notify(words, index);
}

async function withPage(host, module, run) {
    let workers = 0;
    const page = await prepareAblaPageMain({
        module,
        childCount: 2,
        createWorker(url) {
            workers++;
            return host.createWorker(url);
        },
        childImportsUrl: new URL("./collector-child-imports.mjs", import.meta.url),
        imports: {
            env: {
                fixture_arm_clock() { throw new Error("the page armed the worker-only clock barrier"); },
            },
        },
    });
    try {
        if (workers !== 3) throw new Error(`expected 2 job workers and a maintenance worker, got ${workers}`);
        const address = Number(await page.invoke("collector_address"));
        await run(page, new Int32Array(page.memory.buffer, address, 8));
    } finally {
        await page.close();
    }
}

async function pressureWithPageIdle(page, words, keepRoot) {
    if (await page.invoke("launch_gc_worker", 1) !== 1n) throw new Error("missing pressure worker");
    if (await observe(words, 0) !== 1) throw new Error("pressure worker did not park");
    let pageResult;
    if (keepRoot) {
        pageResult = page.invoke("page_root_wait");
        void pageResult.catch(() => {});
        if (await observe(words, 3) !== 1) throw new Error("page did not publish its suspended roots");
    }
    // When each case releases the worker, the page is already idle or suspended.
    release(words, 1);
    const reclaimed = await observe(words, 2);
    if (reclaimed <= 0) throw new Error("pressure did not reclaim memory while the page was parked");
    if (keepRoot) {
        release(words, 4);
        const sum = await pageResult;
        if (sum !== 35200n) throw new Error(`suspended page lost its roots: checksum ${sum}`);
    }
    if (await page.invoke("join_gc_worker") !== BigInt(reclaimed)) {
        throw new Error("pressure worker did not complete");
    }
}

async function saturatedPressure(page, words) {
    if (await page.invoke("launch_gc_worker", 0) !== 1n ||
        await page.invoke("launch_gc_worker", 0) !== 2n) throw new Error("job pool did not saturate");
    const deadline = performance.now() + 4000;
    while (Atomics.load(words, 0) !== 2) {
        const remaining = deadline - performance.now();
        if (remaining <= 0) throw new Error("both ordinary children did not park");
        const seen = Atomics.load(words, 0);
        if (seen !== 2) await Atomics.waitAsync(words, 0, seen, remaining).value;
    }
    const reclaimed = await page.invoke("test_pressure");
    if (reclaimed <= 0n) throw new Error("saturated pool left no worker for pressure");
    release(words, 1);
    if (await page.invoke("join_gc_worker") !== 42n || await page.invoke("join_gc_worker") !== 42n) {
        throw new Error("ordinary workers did not finish");
    }
}

async function pressureDuringRetry(page) {
    if (await page.invoke("launch_retry_collector") !== 1n) throw new Error("missing retry collector worker");
    if (await page.invoke("page_tvar_wait") !== 35242n ||
        await page.invoke("join_gc_worker") <= 0n) {
        throw new Error("STM retry did not retain page roots through a shared sweep");
    }
}

async function forceConflict(page, words) {
    const previous = await page.invoke("abandoned");
    if (await page.invoke("launch_conflict") !== 1n ||
        await observe(words, 5) !== 1) throw new Error("worker did not read the initial TVar");
    if (await page.invoke("page_commit") !== 1n) throw new Error("page did not commit the first increment");
    release(words, 6);
    if (await page.invoke("join_gc_worker") !== 1n ||
        await page.invoke("page_commit") !== 3n ||
        await page.invoke("abandoned") <= previous) {
        throw new Error("worker did not abandon and rerun its conflicting attempt");
    }
}

export default async function check(host) {
    if (typeof WebAssembly.Suspending !== "function" || typeof WebAssembly.promising !== "function" ||
        typeof Atomics.waitAsync !== "function") {
        return { skipped: "page-main collector requires JSPI and Atomics.waitAsync" };
    }
    for (const profile of ["fast", "release"]) {
        const module = await host.loadModule(new URL(`./collector-${profile}.wasm`, import.meta.url));
        await withPage(host, module, (page, words) => pressureWithPageIdle(page, words, false));
        await withPage(host, module, (page, words) => pressureWithPageIdle(page, words, true));
        await withPage(host, module, async page => {
            if (await page.invoke("page_collect_kept") < 1024n) {
                throw new Error("page lazy-collection request did not return kept bytes from an eager sweep");
            }
        });
        await withPage(host, module, saturatedPressure);
        await withPage(host, module, forceConflict);
        await withPage(host, module, pressureDuringRetry);
    }
    return { profiles: ["fast", "release"], idlePressure: true, suspendedRoots: true, saturatedPressure: true, forcedConflict: true, retryPressure: true };
}
