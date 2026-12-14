import { prepareAblaPageMain } from "./abla-thread-page-main.mjs";

const task = () => new Promise(resolve => setTimeout(resolve, 0));

async function openPage(host, module) {
    return prepareAblaPageMain({
        module,
        childCount: 2,
        createWorker: host.createWorker,
        childImportsUrl: new URL("./child-imports.mjs", import.meta.url),
        imports: {
            env: {
                fixture_page_init: () => 11n,
                fixture_page_step: value => value,
                fixture_child() { throw new Error("child work ran on page"); },
            },
        },
    });
}

async function observeChildren(words, expected) {
    const deadline = performance.now() + 4000;
    for (;;) {
        const ready = Atomics.load(words, 8);
        if (ready === expected) return;
        const remaining = deadline - performance.now();
        if (remaining <= 0) throw new Error(`expected ${expected} held children, got ${ready}`);
        await Atomics.waitAsync(words, 8, ready, remaining).value;
    }
}

async function whileSuspended(page, entry, release) {
    let settled = false;
    const outcome = page.invoke(entry).then(
        value => { settled = true; return { value }; },
        error => { settled = true; return { error }; },
    );
    await task();
    if (settled) {
        const { value, error } = await outcome;
        throw new Error(`${entry} settled before the page could release contention: ${error ?? value}`);
    }
    release();
    return outcome;
}

async function waitForHeapRelease(page, entry, release) {
    const waitAsync = Atomics.waitAsync;
    let onWait;
    let registered = false;
    const waitStarted = new Promise(resolve => { onWait = resolve; });
    Atomics.waitAsync = (words, index, expected, timeout) => {
        // Leave the waiter registered long enough for an actual notification.
        const wait = waitAsync(words, index, expected, registered ? timeout : 4000);
        if (!registered && wait.async) {
            registered = true;
            onWait({ wake: wait.value });
        }
        return wait;
    };
    let timer;
    const deadline = new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error("page heap waiter did not register for notification")), 1500);
    });
    try {
        const outcome = page.invoke(entry).then(value => ({ value }), error => ({ error }));
        const { wake } = await Promise.race([
            waitStarted,
            deadline,
            outcome.then(({ value, error }) => {
                throw new Error(`page heap wait settled before unlock: ${error ?? value}`);
            }),
        ]);
        release();
        if (await wake !== "ok") throw new Error("heap unlock did not notify the suspended page");
        return await outcome;
    } finally {
        clearTimeout(timer);
        Atomics.waitAsync = waitAsync;
    }
}

async function withHeldScheduler(run) {
    const compareExchange = Atomics.compareExchange;
    const waitAsync = Atomics.waitAsync;
    let held;
    let timer;
    let released = false;
    Atomics.compareExchange = (words, index, from, to) => {
        const before = compareExchange(words, index, from, to);
        if (held === undefined && from === 0 && to === 1 && before === 0) {
            // The test takes the real scheduler lock just before the page would acquire it.
            held = { words, index };
            return 1;
        }
        return before;
    };
    Atomics.waitAsync = (words, index, expected, timeout) => {
        if (held?.words === words && timer === undefined) {
            timer = setTimeout(() => {
                Atomics.store(held.words, held.index, 0);
                Atomics.add(words, index, 1);
                Atomics.notify(words, index);
                released = true;
            }, 0);
        }
        return waitAsync(words, index, expected, timeout);
    };
    try {
        const result = await run();
        if (!released) throw new Error("page scheduler did not suspend on the held lock");
        return result;
    } finally {
        Atomics.compareExchange = compareExchange;
        Atomics.waitAsync = waitAsync;
        clearTimeout(timer);
        if (held !== undefined && !released) Atomics.store(held.words, held.index, 0);
    }
}

async function contention(host, module, mode, entry, expected, fail = false) {
    const page = await openPage(host, module);
    try {
        const address = Number(await page.invoke("engine_init"));
        const words = new Int32Array(page.memory.buffer, address, 16);
        const release = () => {
            Atomics.store(words, 9, fail ? 2 : 1);
            Atomics.notify(words, 9);
        };
        if (mode === "queue") {
            if (await withHeldScheduler(() => page.invoke("engine_launch", 0n)) !== 1n) {
                throw new Error("contended scheduler did not enqueue a child");
            }
            await observeChildren(words, 1);
            if (await page.invoke("engine_launch", 1n) !== 2n) throw new Error("missing second child");
            await observeChildren(words, 2);
            if (await page.invoke("launch_after_busy_children") !== 3n) throw new Error("missing queued child");
        } else {
            if (await page.invoke("launch_contender", mode) !== 1n) throw new Error("missing contender");
            if (mode === 2n) {
                // Allow holdHeap to lock only after the page has stored the job.
                Atomics.store(words, 11, 1);
                Atomics.notify(words, 11);
            }
            await observeChildren(words, 1);
        }
        const { value, error } = await (mode === 2n && !fail
            ? waitForHeapRelease(page, entry, release)
            : whileSuspended(page, entry, release));
        if (fail) {
            if (!error?.message.includes("fixture lock owner failed")) {
                throw new Error(`page heap wait did not report the failed owner: ${error ?? value}`);
            }
        } else {
            if (error) throw error;
            if (value !== expected) throw new Error(`${entry} returned ${value}, expected ${expected}`);
            if (entry !== "join_contender" && await page.invoke("join_contender") !== 42n) {
                throw new Error("contending child did not finish");
            }
        }
    } finally {
        await page.close();
    }
}

export default async function check(host) {
    if (typeof WebAssembly.Suspending !== "function" || typeof WebAssembly.promising !== "function" ||
        typeof Atomics.waitAsync !== "function") {
        return { skipped: "page-main waits require JSPI and Atomics.waitAsync" };
    }
    for (const profile of ["fast", "release"]) {
        const module = await host.loadModule(new URL(`./engine-${profile}.wasm`, import.meta.url));
        await contention(host, module, 0n, "join_contender", 42n);
        await contention(host, module, "queue", "join_contender", 73n);
        await contention(host, module, 1n, "take_contended_mutex", 2n);
        await contention(host, module, 2n, "allocate_while_contended", 8192n);
        await contention(host, module, 3n, "retry_until_published", 42n);
        await contention(host, module, 2n, "allocate_while_contended", undefined, true);
        const page = await openPage(host, module);
        try {
            const { value, error } = await whileSuspended(page, "sleep_on_page", () => {});
            if (error) throw error;
            if (value !== 42n) throw new Error(`page sleep returned ${value}`);
        } finally {
            await page.close();
        }
    }
    return { profiles: ["fast", "release"], queuedJoin: true, mutex: true, heap: true, retry: true, ownerLoss: true, sleep: true };
}
