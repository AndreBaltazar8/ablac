import { runAblaThreads } from "./abla-threads.mjs";
import { createAblaPageWasiIO } from "./abla-thread-page.mjs";

export default async function check(host) {
    function run(file, { workerUrl, write } = {}) {
        return runAblaThreads({
            ...host,
            moduleUrl: new URL(file, import.meta.url),
            ...(workerUrl && { workerUrl }),
            write,
            childCount: 1,
            memory: new WebAssembly.Memory({ initial: 64, maximum: 16384, shared: true }),
        });
    }

    const memory = new WebAssembly.Memory({ initial: 1, maximum: 2, shared: true });
    const wasi = createAblaPageWasiIO({ memory, pageIO: new SharedArrayBuffer(16) });
    new DataView(memory.buffer).setBigUint64(0, 42n, true);
    if (wasi.clock_time_get(2, 0n, 0) !== 28 ||
        new DataView(memory.buffer).getBigUint64(0, true) !== 42n ||
        wasi.clock_time_get(0, 0n, -1) !== 21 ||
        wasi.clock_time_get(1, 0n, 65529) !== 21) {
        throw new Error("WASI clock did not validate the clock id and result address");
    }
    memory.grow(1);
    if (wasi.clock_time_get(0, 0n, 131064) !== 0 ||
        new DataView(memory.buffer).getBigUint64(131064, true) === 0n) {
        throw new Error("WASI clock used a stale memory view after growth");
    }

    for (const profile of ["fast", "release"]) {
        const retained = await run(`./wasi-retained-${profile}.wasm`);
        if (retained !== 42) throw new Error(`${profile} threaded process returned ${retained}, expected 42`);

        const error = await run(`./wasi-unsupported-${profile}.wasm`).then(() => undefined, error => error);
        const expected = "guest main failed: Unsupported WASI call wasi_snapshot_preview1.fd_prestat_get";
        if (!error?.message.includes(expected)) throw new Error(`${profile} unsupported WASI call: ${error}`);

        const override = await run(`./wasi-clock-${profile}.wasm`, {
            workerUrl: new URL("./wasi-clock-worker.mjs", import.meta.url),
        });
        if (override !== 42) throw new Error(`${profile} custom WASI clock returned ${override}, expected 42`);

        const output = new Map();
        const before = Date.now();
        const status = await run(`./wasi-time-${profile}.wasm`, {
            write(worker, _fd, bytes) {
                const text = output.get(worker) ?? "";
                output.set(worker, text + new TextDecoder().decode(bytes));
            },
        });
        if (status !== 42) {
            throw new Error(`${profile} threaded sleep returned ${status}: ${[...output.values()].join("")}`);
        }
        const after = Date.now();
        for (const [worker, role] of [[0, "main"], [1, "child"]]) {
            const match = output.get(worker)?.trim().match(new RegExp(`^${role} ([0-9]+)$`));
            if (!match) throw new Error(`${profile} missing ${role} clock sample: ${output.get(worker)}`);
            const millis = Number(BigInt(match[1]) / 1000000n);
            if (millis < before - 100 || millis > after + 100) {
                throw new Error(`${profile} ${role} realtime clock outside host window: ${millis}`);
            }
        }
    }
    return { profiles: ["fast", "release"], clocks: true, sleep: true, unavailableCallNamed: true, hostOverride: true };
}
