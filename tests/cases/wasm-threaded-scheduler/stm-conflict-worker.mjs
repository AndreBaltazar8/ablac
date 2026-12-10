import { serveAblaThread } from "./abla-threads.mjs";

serveAblaThread({
    createImports({ memory, arrivals, role }) {
        let arrived = false;
        return {
            wasi_snapshot_preview1: {
                clock_time_get(_clock, _precision, result) {
                    if (role === "child" && !arrived) {
                        arrived = true;
                        if (Atomics.add(arrivals, 0, 1) === 0) {
                            if (Atomics.wait(arrivals, 0, 1, 3000) === "timed-out") {
                                throw new Error("the second STM reader did not reach the rendezvous");
                            }
                        } else {
                            Atomics.notify(arrivals, 0);
                        }
                    }
                    new DataView(memory.buffer).setBigUint64(result >>> 0, 1_000_000n, true);
                    return 0;
                },
            },
        };
    },
});
