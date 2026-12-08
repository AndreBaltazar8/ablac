import { runAblaThreadedPage } from "./abla-thread-page.mjs";
import { publish } from "./mock-module.mjs";
import {
    wasiModule, READY, START, DONE, PARKED, ENTERED, LEFT, FAILED, ACTUAL, DESTINATION, SENTINEL,
} from "./wasi-module.mjs";

function check(condition, message) {
    if (!condition) throw new Error(message);
}

async function fixture(host, failGuard) {
    const memory = new WebAssembly.Memory({ initial: 2, maximum: 3, shared: true });
    const state = new Int32Array(memory.buffer, 0, 7);
    const writes = [];
    let reads = 0;
    let failure;
    let status;
    try {
        status = await runAblaThreadedPage({
            moduleUrl: new URL("./wasi.wasm", import.meta.url),
            workerUrl: new URL("./wasi-entry.mjs", import.meta.url),
            loadModule: () => WebAssembly.compile(wasiModule),
            createWorker: host.createWorker,
            childCount: 1,
            createCohort() {
                return {
                    bootstrap(index) {
                        return { role: index === 0 ? "main" : "child", memory, failGuard };
                    },
                    releaseStart() {
                        check(Atomics.load(state, READY) === 2, "early WASI startup");
                        publish(state, START, 1);
                    },
                    onWorkerFailure({ index, error }) {
                        publish(state, FAILED, index + 1);
                        publish(state, DONE, -1);
                        return error;
                    },
                };
            },
            write(index, fd, bytes) {
                writes.push([index, fd, ...bytes]);
            },
            async read(index, length) {
                check(index === 1, "wrong worker requested WASI input");
                // Even an immediate host reply is legal. For this fixture only,
                // hold it until the guest's wait hook has really parked.
                for (let attempt = 0; Atomics.load(state, PARKED) === 0 && attempt < 100; attempt++) {
                    await new Promise(resolve => setTimeout(resolve, 0));
                }
                check(Atomics.load(state, PARKED) !== 0, "worker did not park for page input");
                const request = ++reads;
                check(length === [6, 1, 1, 65536][request - 1], "wrong WASI read request size");
                if (request === 1) return Uint8Array.of(255, 128, 0);
                if (request === 2) return new Uint8Array(0);
                if (request === 3) throw new Error("fixture page read failed");
                return Uint8Array.of(33);
            },
        });
    } catch (error) {
        failure = error;
    }

    check(Atomics.load(state, PARKED) === 0 && Atomics.load(state, ENTERED) === Atomics.load(state, LEFT),
        "parked import did not leave its guard");
    if (failGuard) {
        const view = new DataView(memory.buffer);
        check(failure?.message === "fatal parked-host guard" && Atomics.load(state, FAILED) === 2,
            `guard failure was not terminal: ${failure}`);
        check(view.getUint32(ACTUAL, true) === SENTINEL && view.getUint8(DESTINATION) === 0x55,
            "guard failure copied the reply");
        return;
    }
    if (failure) throw failure;
    check(status === 0 && reads === 4 && Atomics.load(state, ENTERED) >= reads,
        "missing WASI page reads");
    check(JSON.stringify(writes) === "[[1,1,8,7,3,0,255]]",
        "invalid/empty writes reached the page or the vectored write changed");
}

export default async function checkWasi(host) {
    await fixture(host, false);
    await fixture(host, true);
    return { wasiVectors: "read/write", shortReadAndEof: true, guardFailure: true };
}
