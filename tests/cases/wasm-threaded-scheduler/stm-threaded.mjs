import { runAblaThreads } from "./abla-threads.mjs";

const noConflict = 2;
const failures = {
    1: "both transactions did not start",
    [noConflict]: "no conflict observed",
    3: "wrong final balance",
    4: "wrong checksum",
    5: "retrying transaction did not park",
    6: "an abandoned write escaped",
    7: "retry returned the wrong value",
};

export default async function check(host) {
    for (const profile of ["fast", "release"]) {
        const run = (fixture, options = {}) => runAblaThreads({
            ...host,
            moduleUrl: new URL(`./${fixture}-${profile}.wasm`, import.meta.url),
            childCount: 2,
            memory: new WebAssembly.Memory({ initial: 64, maximum: 16384, shared: true }),
            ...options,
        });
        const arrivals = new Int32Array(new SharedArrayBuffer(4));
        const code = await run("stm-threaded", {
            workerUrl: new URL("./stm-conflict-worker.mjs", import.meta.url),
            createWorker(url) {
                const worker = host.createWorker(url);
                return {
                    addEventListener: (...args) => worker.addEventListener(...args),
                    postMessage(message, transfer) {
                        if (message.type === "bootstrap") message = { ...message, arrivals };
                        worker.postMessage(message, transfer);
                    },
                    terminate: () => worker.terminate(),
                };
            },
        });
        if (code !== 42 || Atomics.load(arrivals, 0) !== 2) {
            throw new Error(`${profile} forced STM conflict: ${failures[code] ?? code}, arrivals ${Atomics.load(arrivals, 0)}`);
        }

        for (let attempt = 1; attempt <= 8; attempt++) {
            const status = await run("stm-threaded");
            if (status !== 42 && status !== noConflict) {
                throw new Error(`${profile} threaded STM run ${attempt}: ${failures[status] ?? status}`);
            }
        }

        const decoder = new TextDecoder();
        let stdout = "";
        let outcome;
        try {
            outcome = await run("stm-lone-retry", {
                write(_worker, fd, bytes) {
                    if (fd === 1) stdout += decoder.decode(bytes, { stream: true });
                },
            });
        } catch (error) {
            outcome = error;
        }
        // WASI panics trap and the threaded supervisor reports the guest failure.
        if (stdout !== "retrying with no live peer\n" ||
            !(outcome instanceof Error && outcome.message.includes("Abla guest main failed:") &&
                outcome.message.includes("unreachable"))) {
            throw new Error(`${profile} lone STM retry produced ${JSON.stringify(stdout)} and ${outcome}`);
        }
    }
}
