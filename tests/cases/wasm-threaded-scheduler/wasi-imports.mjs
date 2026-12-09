import { runAblaThreads } from "./abla-threads.mjs";

export default async function check(host) {
    function run(file, workerUrl) {
        return runAblaThreads({
            ...host,
            moduleUrl: new URL(file, import.meta.url),
            ...(workerUrl && { workerUrl }),
            childCount: 1,
            memory: new WebAssembly.Memory({ initial: 64, maximum: 16384, shared: true }),
        });
    }

    for (const profile of ["fast", "release"]) {
        const retained = await run(`./wasi-retained-${profile}.wasm`);
        if (retained !== 42) throw new Error(`${profile} threaded process returned ${retained}, expected 42`);

        const clock = `./wasi-clock-${profile}.wasm`;
        const error = await run(clock).then(() => undefined, error => error);
        const expected = "thread worker 0 failed: Unsupported WASI call wasi_snapshot_preview1.clock_time_get";
        if (!error?.message.includes(expected)) throw new Error(`${profile} unsupported WASI call: ${error}`);

        const override = await run(clock, new URL("./wasi-clock-worker.mjs", import.meta.url));
        if (override !== 42) throw new Error(`${profile} custom WASI clock returned ${override}, expected 42`);
    }
    return { profiles: ["fast", "release"], unavailableCallNamed: true, hostOverride: true };
}
