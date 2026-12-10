import { prepareAblaPageMain } from "./abla-thread-page-main.mjs";

async function expectBootstrapFailure(options, expected) {
    let calls = 0;
    try {
        const boot = await prepareAblaPageMain({
            ...options,
            createWorker() {
                calls++;
                throw new Error("worker created before capability check");
            },
        });
        await boot.close();
    } catch (error) {
        if (calls === 0 && expected.test(error.message)) return;
        throw error;
    }
    throw new Error(`page main booted without ${expected}`);
}

async function withoutFeature(object, key, run) {
    const descriptor = Object.getOwnPropertyDescriptor(object, key);
    Object.defineProperty(object, key, { configurable: true, value: undefined });
    try {
        await run();
    } finally {
        if (descriptor) Object.defineProperty(object, key, descriptor);
        else delete object[key];
    }
}

async function waitForChildren(words, index, expected = 2) {
    const deadline = performance.now() + 4000;
    for (;;) {
        const seen = Atomics.load(words, index);
        if (seen === expected) return;
        const remaining = deadline - performance.now();
        if (remaining <= 0) throw new Error(`only ${seen} child reports at word ${index}`);
        await Atomics.waitAsync(words, index, seen, remaining).value;
    }
}

async function checkStartupFailure(options) {
    const workers = [];
    try {
        const page = await prepareAblaPageMain({
            ...options,
            imports: {
                env: {
                    fixture_page_init() { throw new Error("guest initialized before its children were ready"); },
                    fixture_page_step() { throw new Error("guest started after a bootstrap failure"); },
                    fixture_child() { throw new Error("child work ran on page"); },
                },
            },
            childImportsUrl: new URL("./child-imports.mjs?fail=1", import.meta.url),
            createWorker(url) {
                const worker = options.createWorker(url);
                const endpoint = { terminations: 0 };
                workers.push(endpoint);
                return {
                    addEventListener: (...args) => worker.addEventListener(...args),
                    postMessage: (...args) => worker.postMessage(...args),
                    terminate() {
                        endpoint.terminations++;
                        return worker.terminate();
                    },
                };
            },
        });
        await page.close();
    } catch (error) {
        if (error.message.includes("fixture startup failure") && workers.length > 0 &&
            workers.every(worker => worker.terminations === 1)) return;
        throw error;
    }
    throw new Error("page main booted after a child startup failure");
}

async function exercise(options) {
    let initializations = 0;
    let memory;
    let started;
    const frameStarted = new Promise(resolve => { started = resolve; });
    const shim = document.createElement("canvas");
    const page = await prepareAblaPageMain({
        ...options,
        onMemory(sharedMemory) { memory = sharedMemory; },
        imports: {
            env: {
                fixture_child() { throw new Error("child work ran on page"); },
                fixture_page_init() {
                    if (!(memory?.buffer instanceof SharedArrayBuffer)) {
                        throw new Error("the page import could not see shared memory during global initialization");
                    }
                    initializations++;
                    shim.dataset.initialized = "yes";
                    return 11n;
                },
                fixture_page_step: new WebAssembly.Suspending(async (value) => {
                    if (shim.dataset.initialized !== "yes") throw new Error("page import ran before init");
                    const nested = await page.invoke("engine_tls").then(() => undefined, error => error);
                    if (!nested?.message.includes("already running or suspended")) {
                        throw new Error(`page import was allowed to re-enter its own guest: ${nested}`);
                    }
                    started();
                    await new Promise(resolve => setTimeout(resolve, 10));
                    shim.dataset.frame = String(value);
                    return value;
                }),
            },
        },
    });
    try {
        if (page.memory !== memory) throw new Error("the loader replaced the import memory");
        const address = Number(await page.invoke("engine_init"));
        const firstFrame = page.invoke("engine_frame");
        await Promise.race([frameStarted, firstFrame]);
        const reentry = await page.invoke("engine_frame").then(() => undefined, error => error);
        const frame = await firstFrame;
        if (!reentry?.message.includes("already running or suspended")) {
            throw new Error(`page re-entry did not fail while the first frame was suspended: ${reentry}`);
        }
        if (initializations !== 1 || frame !== 57n || shim.dataset.frame !== "57") {
            throw new Error(`page init or engine shim failed: ${initializations}/${frame}/${shim.dataset.frame}`);
        }
        const mainStack = Number(await page.invoke("engine_stack"));
        const mainTls = Number(await page.invoke("engine_tls"));
        const earlyCollection = await page.invoke("engine_collect_before_launch");
        const words = new Int32Array(page.memory.buffer, address, 16);
        const clocks = new BigInt64Array(page.memory.buffer, address + 48, 2);
        const before = await page.invoke("engine_clock");
        if (await page.invoke("engine_launch", 0n) !== 1n) throw new Error("page could not enqueue first thread");
        await waitForChildren(words, 8, 1);
        if (await page.invoke("engine_launch", 1n) !== 2n) throw new Error("page could not enqueue second thread");
        await waitForChildren(words, 8);
        if (await page.invoke("engine_collect") !== 0n) {
            throw new Error("collection swept while opaque child callbacks were active");
        }
        const after = await page.invoke("engine_clock");
        const clockTolerance = 5_000_000n;
        if (before <= 0n || [0, 1].some(index => {
            const clock = Atomics.load(clocks, index);
            return clock < before - clockTolerance || clock > after + clockTolerance;
        })) throw new Error("page and child clocks do not use the same time reference");
        const childSlots = new Set([Atomics.load(words, 0), Atomics.load(words, 4)]);
        const stacks = [mainStack, Atomics.load(words, 1), Atomics.load(words, 5)].sort((a, b) => a - b);
        const tls = new Set([mainTls, Atomics.load(words, 2), Atomics.load(words, 6)]);
        if (!childSlots.has(1) || !childSlots.has(2) || tls.has(0) || tls.size !== 3 ||
            stacks[0] <= 0 || stacks[1] - stacks[0] < 32_768 || stacks[2] - stacks[1] < 32_768) {
            throw new Error(`overlapping main/child reservations: stack ${stacks}, TLS ${[...tls]}, slots ${[...childSlots]}`);
        }
        const maxPages = 128;
        page.memory.grow(maxPages - page.memory.buffer.byteLength / 65_536);
        const expectedBytes = maxPages * 65_536;
        let growthError;
        try {
            page.memory.grow(1);
        } catch (error) {
            growthError = error;
        }
        if (!(growthError instanceof RangeError)) throw new Error("shared memory exceeded the linked maximum");
        Atomics.store(words, 9, 1);
        Atomics.notify(words, 9);
        await waitForChildren(words, 10);
        if (Atomics.load(words, 3) !== expectedBytes || Atomics.load(words, 7) !== expectedBytes) {
            throw new Error("child import did not observe shared memory growth");
        }
        if (earlyCollection <= 0n) {
            throw new Error(`maintenance did not reclaim memory before the first job: ${earlyCollection}`);
        }
        if (await page.invoke("join_contender") !== 42n || await page.invoke("join_contender") !== 42n) {
            throw new Error("the children did not complete after the deferred collection");
        }
        if (await page.invoke("engine_collect_before_launch") <= 0n) {
            throw new Error("maintenance did not collect after the deferred stop");
        }
    } finally {
        await page.close();
    }
}

export default async function check(host) {
    const options = {
        module: await host.loadModule(new URL("./engine-fast.wasm", import.meta.url)),
        childCount: 2,
        createWorker: host.createWorker,
        childImportsUrl: new URL("./child-imports.mjs", import.meta.url),
    };
    if (!crossOriginIsolated) {
        await expectBootstrapFailure(options, /isolation|cross.origin/i);
        return { isolationRejected: true };
    }
    await withoutFeature(WebAssembly, "Suspending", () => expectBootstrapFailure(options, /JSPI/i));
    await withoutFeature(WebAssembly, "promising", () => expectBootstrapFailure(options, /JSPI/i));
    await withoutFeature(Atomics, "waitAsync", () => expectBootstrapFailure(options, /waitAsync/i));
    if (typeof WebAssembly.Suspending !== "function" || typeof WebAssembly.promising !== "function" ||
        typeof Atomics.waitAsync !== "function") {
        return { skipped: "page-main capability requires JSPI and Atomics.waitAsync", capabilityRejected: true };
    }
    await exercise(options);
    await checkStartupFailure(options);
    options.module = await host.loadModule(new URL("./engine-release.wasm", import.meta.url));
    await exercise(options);
    return { profiles: ["fast", "release"], pageInit: true, childStackTls: true, sharedGrowth: true };
}
