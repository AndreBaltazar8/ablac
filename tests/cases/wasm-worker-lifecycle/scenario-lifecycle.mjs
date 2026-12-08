import { loadAblaWorkers } from "./abla-worker.mjs";

function check(condition, message) {
    if (!condition) throw new Error(message);
}

async function rejects(promise, message, exitCode) {
    try {
        await promise;
    } catch (error) {
        check(error instanceof Error && error.message.includes(message), `unexpected failure: ${error}`);
        if (exitCode !== undefined) check(error.exitCode === exitCode, "guest exit code was lost");
        return error;
    }
    throw new Error(`expected failure containing ${message}`);
}

function observe(host, entry) {
    const workers = [];
    function createWorker(url) {
        const worker = host.createWorker(entry ?? url);
        const messages = new EventTarget();
        const held = [];
        const record = {
            calls: [],
            paused: false,
            rejectBootstrap: false,
            rejectPost: false,
            terminated: 0,
            post(message) { worker.postMessage(message); },
            inject(data) { messages.dispatchEvent(new MessageEvent("message", { data })); },
            release() {
                record.paused = false;
                for (const data of held.splice(0)) record.inject(data);
            },
        };
        workers.push(record);
        worker.addEventListener("message", ({ data }) => {
            if (record.paused && (data.type === "result" || data.type === "rejected")) held.push(data);
            else record.inject(data);
        });
        return {
            addEventListener(type, listener) {
                if (type === "message") messages.addEventListener(type, listener);
                else worker.addEventListener(type, listener);
            },
            postMessage(message, transfer) {
                if (message.type === "bootstrap" && record.rejectBootstrap) {
                    throw new Error("test bootstrap post failed");
                }
                if (message.type === "invoke") {
                    if (record.rejectPost) throw new Error("test transport post failed");
                    record.calls.push(message);
                }
                worker.postMessage(message, transfer);
            },
            terminate() {
                record.terminated++;
                return worker.terminate();
            },
        };
    }
    return { workers, createWorker };
}

const lifecycleModule = new URL("./lifecycle.wasm", import.meta.url);

async function schedulingAndGuestFailures(host) {
    const observed = observe(host);
    const failures = [];
    const pool = await loadAblaWorkers({
        createWorker: observed.createWorker,
        loadModule: () => host.loadModule(lifecycleModule),
        size: 2,
        maxQueued: 1,
        onWorkerFailure(event) {
            failures.push({ ...event, terminated: observed.workers[event.index].terminated });
        },
    });
    try {
        const [left, right] = observed.workers;
        left.paused = true;
        const first = pool.run(3n, 0);
        const queued = pool.run(4n, 0);
        const concurrent = pool.run(5n);
        // Keep cleanup rejections from masking an earlier scheduling assertion.
        for (const job of [first, queued, concurrent]) void job.catch(() => {});
        check(left.calls.length === 1 && right.calls.length === 1, "the supervisor posted queued work early");
        await Promise.race([
            rejects(pool.run(6n, 0), "queue is full"),
            new Promise((_, reject) => {
                setTimeout(() => reject(new Error("queue overflow did not reject immediately")), 0);
            }),
        ]);

        const firstId = left.calls[0].id;
        left.inject({ type: "result", id: firstId + 1, value: 999n });
        check(left.calls.length === 1, "a reply for a queued job advanced the queue");
        check(await concurrent === 50n, "an idle worker did not finish independently");
        left.release();
        check(await first === 30n, "the first worker returned the wrong reply");
        left.inject({ type: "result", id: firstId, value: 999n });
        check(await queued === 40n, "a stale reply replaced the queued job's result");

        const trapped = pool.run(-1n, 0);
        const behindTrap = pool.run(7n, 0);
        await Promise.all([
            rejects(trapped, "panic: worker lifecycle trap"),
            rejects(behindTrap, "panic: worker lifecycle trap"),
        ]);
        check(left.calls.length === 3, "a trapped worker received its queued job");
        check(failures.length === 1 && failures[0].index === 0 &&
            failures[0].phase === "running" && failures[0].terminated === 0,
            "trap failure was not reported once before termination");
        check(await pool.run(8n) === 80n, "the healthy worker stopped accepting jobs");

        await Promise.all([
            rejects(pool.run(-2n, 1), "worker exited (0)", 0),
            rejects(pool.run(9n, 1), "worker exited (0)", 0),
        ]);
        check(failures.length === 2 && failures[1].index === 1 &&
            failures[1].phase === "running" && failures[1].terminated === 0,
            "the guest exit was not reported once before termination");
        await rejects(pool.run(10n), "panic: worker lifecycle trap");
    } finally {
        await pool.close();
    }
    check(observed.workers.every(worker => worker.terminated === 1),
        "a failed worker was not disposed exactly once");
}

async function closeWithPendingWork(host) {
    const observed = observe(host);
    const failures = [];
    const pool = await loadAblaWorkers({
        createWorker: observed.createWorker,
        loadModule: () => host.loadModule(lifecycleModule),
        size: 1,
        maxQueued: 1,
        onWorkerFailure: event => failures.push(event),
    });
    const [worker] = observed.workers;
    worker.paused = true;
    const pending = Promise.all([
        rejects(pool.run(1n), "pool is closed"),
        rejects(pool.run(2n), "pool is closed"),
    ]);
    check(worker.calls.length === 1, "the queue did not retain the second job");
    const closing = pool.close();
    check(pool.close() === closing, "close was not idempotent");
    await Promise.all([pending, closing]);
    check(worker.terminated === 1 && failures.length === 0, "deliberate close reported or repeated termination");
}

async function startupAndPostFailures(host) {
    const observed = observe(host);
    const failures = [];
    let created = 0;
    await rejects(loadAblaWorkers({
        size: 2,
        createWorker(url) {
            if (created++ === 1) throw new Error("test worker creation failed");
            return observed.createWorker(url);
        },
        loadModule: () => host.loadModule(lifecycleModule),
        onWorkerFailure: event => failures.push(event),
    }), "test worker creation failed");
    check(observed.workers[0].terminated === 1 && failures.length === 1 && failures[0].index === 1 &&
        failures[0].phase === "bootstrap", "bootstrap failure did not dispose the partial pool");

    await rejects(loadAblaWorkers({
        size: 1,
        createWorker(url) {
            const endpoint = observed.createWorker(url);
            observed.workers.at(-1).rejectBootstrap = true;
            return endpoint;
        },
        loadModule: () => host.loadModule(lifecycleModule),
        onWorkerFailure: event => failures.push(event),
    }), "test bootstrap post failed");
    check(observed.workers[1].terminated === 1 && failures.length === 2 &&
        failures[1].phase === "bootstrap", "bootstrap post failure did not retire the worker");

    const pool = await loadAblaWorkers({
        size: 1,
        createWorker: observed.createWorker,
        loadModule: () => host.loadModule(lifecycleModule),
        onWorkerFailure: event => failures.push(event),
    });
    const worker = observed.workers[2];
    try {
        worker.rejectPost = true;
        await rejects(pool.run(1n), "test transport post failed");
        await rejects(pool.run(2n), "test transport post failed");
        check(failures.length === 3 && failures[2].phase === "running", "post failure was not terminal");
    } finally {
        await pool.close();
    }
    check(worker.terminated === 1, "post failure did not dispose the worker");
}

async function nodeHostExit(host) {
    const observed = observe(host, new URL("./host-exit.mjs", import.meta.url));
    const failures = [];
    let signalIdle;
    const idle = new Promise(resolve => { signalIdle = resolve; });
    const pool = await loadAblaWorkers({
        size: 2,
        createWorker: observed.createWorker,
        loadModule: () => host.loadModule(lifecycleModule),
        onWorkerFailure(event) {
            failures.push(event);
            if (event.index === 1) signalIdle(event);
        },
    });
    try {
        const pending = Promise.all([
            rejects(pool.run(1n, 0), "worker exited (0)", 0),
            rejects(pool.run(2n, 0), "worker exited (0)", 0),
        ]);
        observed.workers[1].post({ type: "test-exit" });
        check((await idle).error.exitCode === 0, "an idle worker exit was lost");
        await pending;
        check(failures.length === 2 && failures.every(event => event.phase === "running"),
            "host exits did not report both terminal failures");
    } finally {
        await pool.close();
    }
}

export default async function checkLifecycle(host) {
    await schedulingAndGuestFailures(host);
    await closeWithPendingWork(host);
    await startupAndPostFailures(host);
    if (typeof process !== "undefined" && process.versions?.node) await nodeHostExit(host);
}
