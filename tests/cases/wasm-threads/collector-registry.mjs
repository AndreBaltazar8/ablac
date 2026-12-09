import { instantiateRegistry } from "./collector-registry-instance.mjs";

function equal(actual, expected) {
    if (actual !== expected) throw new Error(`expected ${expected}, got ${actual}`);
}

async function started(state) {
    while (Atomics.load(state, 0) === 0) {
        if (await Atomics.waitAsync(state, 0, 0, 2_000).value === "timed-out") {
            throw new Error("peer did not start its command");
        }
    }
}

export default async function check(host) {
    const module = await host.loadModule(new URL("./collector-registry.wasm", import.meta.url));
    const memory = new WebAssembly.Memory({ initial: 80, maximum: 2048, shared: true });
    const guest = instantiateRegistry(module, memory, 0);
    guest.registry_init();
    guest.registry_register(0n);
    const state = new Int32Array(new SharedArrayBuffer(4));
    const worker = host.createWorker(new URL("./collector-registry-worker.mjs", import.meta.url));
    const timeout = 2_000_000_000n;
    let rejectWorker;
    const failed = new Promise((_, reject) => { rejectWorker = reject; });
    worker.addEventListener("error", event => rejectWorker(event.error ?? new Error(event.message)));
    const command = (action, data = {}) => {
        Atomics.store(state, 0, 0);
        const reply = new Promise(resolve => worker.addEventListener("message", event => resolve(event.data), { once: true }));
        worker.postMessage({ action, ...data });
        return Promise.race([reply, failed]);
    };
    const stop = () => {
        const epoch = guest.registry_stop(timeout);
        if ((epoch & 1n) !== 1n) throw new Error("cohort did not stop");
        return epoch;
    };
    try {
        equal(await command("init", { module, memory, state: state.buffer }), "init");
        equal(guest.registry_stop(5_000_000n), 0n);
        equal(Boolean(guest.registry_requested()), false);

        let previous = 0n;
        for (let round = 0; round < 2; round++) {
            const peer = command("poll");
            await started(state);
            const epoch = stop();
            if (epoch === previous) throw new Error("two collections used the same epoch");
            equal(guest.registry_root(0n), 100n);
            equal(guest.registry_root(1n), 101n);
            guest.registry_resume(epoch);
            previous = epoch;
            equal(await peer, "poll");
        }

        equal(Boolean(guest.registry_blocked(1n)), false);
        equal(await command("block"), "block");
        equal(Boolean(guest.registry_blocked(1n)), true);
        const blockedEpoch = stop();
        const leaving = command("unblock");
        await started(state);
        await Atomics.waitAsync(state, 0, 1, 25).value;
        equal(Atomics.load(state, 0), 1);
        equal(guest.registry_root(1n), 101n);
        guest.registry_resume(blockedEpoch);
        equal(await leaving, "unblock");
        equal(Atomics.load(state, 0), 2);
        equal(Boolean(guest.registry_blocked(1n)), false);

        guest.registry_region_enter(0n);
        equal(guest.registry_stop(timeout), 0n);
        equal(Boolean(guest.registry_requested()), false);
        guest.registry_region_leave(0n);

        equal(await command("unregister"), "unregister");
        equal(Boolean(guest.registry_blocked(1n)), false);
        const emptyEpoch = stop();
        const joining = command("register");
        await started(state);
        equal(Atomics.load(state, 0), 1);
        equal(guest.registry_root(1n), 0n);
        guest.registry_resume(emptyEpoch);
        equal(await joining, "register");
        equal(Atomics.load(state, 0), 2);

        const region = guest.registry_open_region();
        equal(Boolean(guest.registry_region_active()), true);
        equal(await command("region-idle"), "region-idle");
        guest.registry_close_region(region);
        equal(Boolean(guest.registry_region_active()), false);

        guest.registry_share();
        guest.registry_set_global(4321n);
        guest.registry_graph(0n, 123n);
        guest.registry_graph(2n, 321n);
        guest.registry_graph(3n, 456n);
        for (let round = 0n; round < 4n; round++) {
            equal(await command("graph", { checksum: 999n + round, count: 4000n }), "graph");
            guest.registry_garbage(6000n);
            const epoch = stop();
            // Each scan must keep all four graphs and reclaim the previous peer graph.
            equal(guest.registry_collect(), 640000n + (round === 0n ? 0n : 80n));
            guest.registry_resume(epoch);
            equal(await command("unblock"), "unblock");
            equal(guest.registry_checksum(0n), 123n);
            equal(guest.registry_checksum(1n), 999n + round);
            equal(guest.registry_checksum(2n), 321n);
            equal(guest.registry_checksum(3n), 456n);
            equal(guest.registry_global_checksum(), 4321n);
        }
        equal(await command("unregister"), "unregister");
        guest.registry_unregister(0n);
    } finally {
        await worker.terminate();
    }
}
