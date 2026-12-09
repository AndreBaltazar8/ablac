import { serveAblaThread } from "./abla-threads.mjs";

serveAblaThread({
    createImports({ fixture, slot }) {
        const words = new Int32Array(fixture);
        function publish(index, value) {
            Atomics.store(words, index, value);
            Atomics.notify(words, index);
        }
        function wait(index) {
            while (Atomics.load(words, index) === 0) Atomics.wait(words, index, 0);
        }
        return {
            abla_host: {
                a4_heap_event(phase, lockAddress) {
                    if (lockAddress !== 0) Atomics.store(words, 3, lockAddress);
                    if (phase === 0) wait(0);
                    if (phase === 2) {
                        wait(1);
                        Atomics.add(words, 2, 1);
                    }
                    if (phase === 3) publish(0, 1);
                },
                a4_hold_heap_lock() {
                    publish(1, slot + 1);
                    wait(4);
                },
            },
        };
    },
});
