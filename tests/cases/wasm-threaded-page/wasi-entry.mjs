import { serveAblaWorker } from "./abla-worker.mjs";
import { createAblaPageWasiIO } from "./abla-thread-page.mjs";
import { publish, waitFor } from "./mock-module.mjs";
import {
    READY, START, DONE, PARKED, ENTERED, LEFT, FAILED, IOVS, ACTUAL, DESTINATION, SENTINEL,
} from "./wasi-module.mjs";

function check(condition, message) {
    if (!condition) throw new Error(message);
}

function exerciseWasi({ read, write }, memory, failGuard) {
    const view = new DataView(memory.buffer);
    const bytes = new Uint8Array(memory.buffer);
    function iovec(index, address, length) {
        view.setUint32(IOVS + index * 8, address, true);
        view.setUint32(IOVS + index * 8 + 4, length, true);
    }
    function actual() { return view.getUint32(ACTUAL, true); }

    view.setUint32(ACTUAL, SENTINEL, true);
    bytes.fill(0x55, DESTINATION, DESTINATION + 4);
    if (!failGuard) {
        check(read(1, IOVS, 0, ACTUAL) === 8 && write(0, IOVS, 0, ACTUAL) === 8, "wrong EBADF");
        check(read(0, -1, 1, ACTUAL) === 21 && read(0, IOVS, -1, ACTUAL) === 21,
            "wrong bad-table errno");
        check(write(1, IOVS, 0, bytes.length - 3) === 21 && actual() === SENTINEL,
            "an invalid count pointer changed the result");
        check(read(0, bytes.length, 0, ACTUAL) === 0 && actual() === 0, "empty read failed");
        check(write(2, bytes.length, 0, ACTUAL) === 0 && actual() === 0, "empty write failed");

        bytes.set([8, 7], 128);
        bytes.set([3, 0, 255], 160);
        iovec(0, 128, 2);
        iovec(1, bytes.length, 0);
        iovec(2, 160, 3);
        check(write(1, IOVS, 3, ACTUAL) === 0 && actual() === 5, "vectored write failed");
        bytes.fill(0, 128, 163);
        iovec(1, bytes.length, 1);
        view.setUint32(ACTUAL, SENTINEL, true);
        check(write(2, IOVS, 3, ACTUAL) === 21 && actual() === SENTINEL, "partial bad write");
        check(read(0, IOVS, 3, ACTUAL) === 21 && actual() === SENTINEL, "partial bad read");
    }

    // Reading into a later descriptor tests that all destinations are captured
    // before copying the reply.
    iovec(0, IOVS + 8, 2);
    iovec(1, DESTINATION, 4);
    check(read(0, IOVS, 2, ACTUAL) === 0 && actual() === 3, "short read failed");
    check(bytes[IOVS + 8] === 255 && bytes[IOVS + 9] === 128 &&
        bytes[DESTINATION] === 0 && bytes[DESTINATION + 1] === 0x55, "bad short-read scatter");

    iovec(0, DESTINATION, 1);
    view.setUint32(ACTUAL, SENTINEL, true);
    check(read(0, IOVS, 1, ACTUAL) === 0 && actual() === 0, "EOF did not clear nread");
    view.setUint32(ACTUAL, SENTINEL, true);
    check(read(0, IOVS, 1, ACTUAL) === 29 && actual() === SENTINEL, "read error changed nread");

    iovec(0, DESTINATION, 70000);
    check(read(0, IOVS, 1, ACTUAL) === 0 && actual() === 1 && bytes[DESTINATION] === 33,
        "oversized read was not bounded to the page mailbox");
}

serveAblaWorker({
    createImports(bootstrap) {
        const { memory, failGuard } = bootstrap;
        const state = new Int32Array(memory.buffer, 0, 7);
        const view = new DataView(memory.buffer);
        return {
            env: { memory },
            wasi_snapshot_preview1: createAblaPageWasiIO(bootstrap, {
                enterHostWait() {
                    const token = Atomics.add(state, ENTERED, 1) + 1;
                    check(Atomics.compareExchange(state, PARKED, 0, token) === 0, "nested host wait");
                    return { token, count: view.getUint32(ACTUAL, true), first: view.getUint8(DESTINATION) };
                },
                leaveHostWait({ token, count, first }) {
                    check(Atomics.compareExchange(state, PARKED, token, 0) === token, "unbalanced host wait");
                    Atomics.add(state, LEFT, 1);
                    check(view.getUint32(ACTUAL, true) === count && view.getUint8(DESTINATION) === first,
                        "guest memory changed while parked");
                    if (failGuard) throw new Error("fatal parked-host guard");
                },
            }),
        };
    },
    prepare(instance, { memory, role, failGuard }) {
        const state = new Int32Array(memory.buffer, 0, 7);
        Atomics.add(state, READY, 1);
        setTimeout(() => {
            try {
                waitFor(state, START, value => value !== 0);
                if (role === "main") {
                    waitFor(state, DONE, value => value !== 0);
                    self.postMessage({ type: "abla-main-exit", code: 0 });
                } else {
                    exerciseWasi(instance.exports, memory, failGuard);
                    publish(state, DONE, 1);
                }
            } catch (error) {
                self.postMessage({ type: "failure", message: error.message });
            }
        }, 0);
    },
});
