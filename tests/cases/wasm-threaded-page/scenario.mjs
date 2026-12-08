import { runAblaThreadedPage } from "./abla-thread-page.mjs";
import {
    mockModule, READY, START, MAIN_ENTRIES, MAIN_WAITING, CHILD_DONE, CHILD_WAITING,
    FATAL, IO_SUM, PAGE_READ_PENDING, publish,
} from "./mock-module.mjs";

function check(condition, message) {
    if (!condition) throw new Error(message);
}

async function fixture(host, mode) {
    const childCount = mode === "normal" ? 12 : 2;
    const memory = new WebAssembly.Memory({ initial: 1, maximum: 2, shared: true });
    const state = new Int32Array(memory.buffer, 0, 9);
    const endpoints = [];
    const failures = [];
    const output = [];
    let loads = 0;
    let reads = 0;
    let compiled;
    let pendingRead;
    let readSignal;
    let error;
    let canonicalFailure;
    let result;
    try {
        result = await runAblaThreadedPage({
            moduleUrl: new URL("./mock.wasm", import.meta.url),
            workerUrl: new URL("./mock-entry.mjs", import.meta.url),
            childCount,
            async loadModule() {
                loads++;
                compiled = await WebAssembly.compile(mockModule);
                return compiled;
            },
            createWorker(url) {
                const worker = host.createWorker(url);
                const index = endpoints.length;
                const endpoint = { terminations: 0 };
                endpoints.push(endpoint);
                return {
                    addEventListener: (...args) => worker.addEventListener(...args),
                    postMessage(message, transfer) {
                        if (message.type === "bootstrap") {
                            check(message.module === compiled && message.memory === memory, "module or memory differs");
                            check(message.label === `fixture-${index}` && message.stackHigh === 1024 * (index + 2),
                                "the page changed A4 bootstrap metadata");
                            endpoint.pageIO = message.pageIO;
                        }
                        worker.postMessage(message, transfer);
                    },
                    terminate() {
                        endpoint.terminations++;
                        return worker.terminate();
                    },
                };
            },
            createCohort(module, size) {
                check(module === compiled && size === childCount, "wrong module or child pool size");
                return {
                    bootstrap(index) {
                        return {
                            role: index === 0 ? "main" : "child",
                            slot: index - 1,
                            label: `fixture-${index}`,
                            memory, poolAddress: 0,
                            stackLow: 1024 * (index + 1), stackHigh: 1024 * (index + 2),
                            mode, childCount,
                        };
                    },
                    releaseStart() {
                        check(Atomics.load(state, READY) === childCount + 1, "released before all instances were ready");
                        publish(state, START, 1);
                    },
                    onWorkerFailure(failure) {
                        failures.push(failure);
                        publish(state, FATAL, failure.index + 1);
                        publish(state, CHILD_DONE, -1);
                        canonicalFailure = new Error(`fixture-${failure.index}: ${failure.error.message}`);
                        return canonicalFailure;
                    },
                };
            },
            write(index, fd, bytes) {
                output.push([index, fd, ...bytes]);
            },
            read(index, length, signal) {
                check(index === 1 && length === 3 && Atomics.load(state, MAIN_WAITING) === 1,
                    "page read did not arrive from a child while main was parked");
                reads++;
                publish(state, PAGE_READ_PENDING, reads);
                return new Promise(resolve => {
                    if (mode === "fatal") {
                        readSignal = signal;
                        pendingRead = resolve;
                        return;
                    }
                    setTimeout(() => {
                        check(Atomics.load(state, CHILD_DONE) < childCount, "child completed before page event");
                        resolve(Uint8Array.of(reads, 8, 9));
                    }, 0);
                });
            },
        });
    } catch (failure) {
        error = failure;
    }

    if (mode === "normal" && error) throw error;
    check(loads === 1 && endpoints.length === childCount + 1, "wrong compile or cohort size");
    check(endpoints.every(endpoint => endpoint.terminations === 1), "cohort did not terminate each worker exactly once");
    check(endpoints.every(endpoint => Atomics.load(new Int32Array(endpoint.pageIO), 1) === 1),
        "cohort left an I/O mailbox open");
    if (mode === "bootstrap-error") {
        check(error === canonicalFailure && error?.message === "fixture-2: Invalid Abla guest-main exit",
            `wrong bootstrap failure: ${error}`);
        check(Atomics.load(state, START) === 0 && failures.length === 1 && failures[0].phase === "bootstrap",
            "bootstrap failure was not reported before startup");
        return;
    }
    check(Atomics.load(state, MAIN_ENTRIES) === 1, "guest startup did not run exactly once");
    check(JSON.stringify(output) === "[[1,1,4,5,6]]", "worker write did not preserve the bytes");
    if (mode === "fatal") {
        check(error === canonicalFailure && error?.message.startsWith("fixture-2: ") &&
            error.message.includes("fixture child died with a peer in page I/O"), `wrong fatal error: ${error}`);
        check(failures.length === 1 && failures[0].index === 2 && failures[0].phase === "running",
            "wrong terminal worker attribution");
        check(reads === 1 && pendingRead && readSignal?.aborted, "shutdown did not cancel the pending read");
        pendingRead(Uint8Array.of(42));
        await Promise.resolve();
        const words = new Int32Array(endpoints[1].pageIO);
        check(Atomics.load(words, 2) === 0 && Atomics.load(state, IO_SUM) === 0,
            "a late page reply was published after fatal shutdown");
        return;
    }
    check(result === 27 && failures.length === 0, "deliberate main exit was reported as a failure");
    check(Atomics.load(state, CHILD_DONE) === childCount && reads === 2 && Atomics.load(state, IO_SUM) === 37,
        "workers did not finish their jobs through the page bridge");
}

export default async function checkPage(host) {
    if (globalThis.crossOriginIsolated === false) {
        try {
            await runAblaThreadedPage({ moduleUrl: new URL("./mock.wasm", import.meta.url) });
        } catch (error) {
            check(error.message.includes("COOP/COEP"), `wrong isolation failure: ${error}`);
            return { isolationRejected: true };
        }
        throw new Error("threaded program launched without cross-origin isolation");
    }
    check(typeof process !== "undefined" || globalThis.document,
        "the browser supervisor is not running on the page");
    for (const mode of ["normal", "fatal", "bootstrap-error"]) await fixture(host, mode);
    return { children: 12, startup: "once", pageReads: 2, fatalAndBootstrapTeardown: true };
}
