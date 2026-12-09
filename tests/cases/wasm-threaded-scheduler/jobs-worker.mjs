import { serveAblaThread } from "./abla-threads.mjs";

serveAblaThread({
    createImports({ fixture, mode }) {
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
                fixture_mode: () => mode,
                fixture_hold() {
                    publish(0, 1);
                    wait(1);
                },
                fixture_wait_for_hold: () => wait(0),
                fixture_release: () => publish(1, 1),
                fixture_done: value => publish(2, value),
            },
        };
    },
});
