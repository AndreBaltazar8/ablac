import { serveAblaThread } from "./abla-threads.mjs";

serveAblaThread({
    createImports({ memory }) {
        return {
            wasi_snapshot_preview1: {
                clock_time_get(_clock, _precision, result) {
                    new DataView(memory.buffer).setBigUint64(result >>> 0, 42n, true);
                    return 0;
                },
            },
        };
    },
});
