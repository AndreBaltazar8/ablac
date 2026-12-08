import { serveAblaWorker } from "./abla-worker.mjs";
import { createAblaPageIO } from "./abla-thread-page.mjs";
import {
    READY, START, MAIN_ENTRIES, MAIN_WAITING, CHILD_DONE, CHILD_WAITING, FATAL, IO_SUM, PAGE_READ_PENDING,
    publish, waitFor,
} from "./mock-module.mjs";

serveAblaWorker({
    createImports(bootstrap) {
        const { role, slot, memory, childCount, mode } = bootstrap;
        const state = new Int32Array(memory.buffer, 0, 9);
        const io = createAblaPageIO(bootstrap);
        return {
            env: { memory },
            mock: {
                main() {
                    if (role !== "main") throw new Error("child ran guest startup");
                    Atomics.add(state, MAIN_ENTRIES, 1);
                    publish(state, MAIN_WAITING, 1);
                    waitFor(state, CHILD_DONE, count =>
                        count === childCount || Atomics.load(state, FATAL) !== 0);
                },
                child() {
                    if (role !== "child") throw new Error("guest main ran child entry");
                    waitFor(state, MAIN_WAITING, value => value !== 0);
                    if (slot === 0) {
                        const payload = new Uint8Array(memory.buffer, 64, 3);
                        payload.set([4, 5, 6]);
                        if (io.write(1, payload) !== 3) throw new Error("wrong copied write size");
                        payload.fill(0);
                        publish(state, CHILD_WAITING, 1);
                        for (let request = 0; request < 2; request++) {
                            io.read(3, bytes => {
                                for (const byte of bytes) Atomics.add(state, IO_SUM, byte);
                            });
                        }
                    } else if (mode === "fatal" && slot === 1) {
                        waitFor(state, PAGE_READ_PENDING, value => value !== 0);
                        throw new Error("fixture child died with a peer in page I/O");
                    }
                    Atomics.add(state, CHILD_DONE, 1);
                    Atomics.notify(state, CHILD_DONE);
                },
            },
        };
    },
    async prepare(instance, bootstrap) {
        const { role, slot, memory, mode, childCount } = bootstrap;
        const state = new Int32Array(memory.buffer, 0, 9);
        if (mode === "bootstrap-error" && slot === 0) return new Promise(() => {});
        if (mode === "bootstrap-error" && slot === 1) {
            self.postMessage({ type: "abla-main-exit", code: 0 });
            return new Promise(() => {});
        }
        if (slot === childCount - 1) await new Promise(resolve => setTimeout(resolve, 5));
        Atomics.add(state, READY, 1);
        setTimeout(() => {
            try {
                waitFor(state, START, value => value !== 0);
                if (role === "main") {
                    instance.exports._start();
                    self.postMessage({ type: "abla-main-exit", code: 27 });
                } else {
                    instance.exports.child();
                }
            } catch (error) {
                if (mode === "fatal" && slot === 1) throw error;
                self.postMessage({ type: "failure", message: error.message });
            }
        }, 0);
    },
});
