import { loadAblaWorkers } from "./abla-worker.mjs";

function same(actual, expected) {
    if (Object.is(actual, expected)) return true;
    if (actual === null || expected === null || typeof actual !== "object" || typeof expected !== "object") return false;
    if (Object.getPrototypeOf(actual) !== Object.getPrototypeOf(expected)) return false;
    const keys = Object.keys(expected);
    return Object.keys(actual).length === keys.length &&
        keys.every(key => Object.hasOwn(actual, key) && same(actual[key], expected[key]));
}

function fixtures() {
    let seed = 0x20261208;
    function random() {
        seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
        return seed;
    }

    const words = ["", "café", "熊猫 🐾\0", "\uFEFFvisible BOM", "line\nbreak", "a\u0301"];
    const jobs = Array.from({ length: 64 }, (_, index) => {
        const sample = () => ({
            small: (random() & 255) - 128,
            byte: random() & 255,
            short: (random() & 65535) - 32768,
            ushort: random() & 65535,
            word: random() | 0,
            uword: random(),
            stamp: (BigInt(random()) << 32n) | BigInt(random()),
            height: Math.fround((random() | 0) / 37),
        });
        const lanes = (Type, length, next) => Type.from({ length: length + 4 }, next).subarray(2, length + 2);
        return {
            enabled: index % 2 === 0,
            title: words[index % words.length],
            marker: BigInt.asIntN(64, (BigInt(random()) << 32n) | BigInt(random())),
            locations: Float64Array.from({ length: index % 15 }, () => (random() | 0) / 91),
            history: Array.from({ length: index % 4 }, sample),
            labels: [["α", "\0"], [], words.slice(0, index % words.length)],
            numbers: {
                signedBytes: lanes(Int8Array, 19, random),
                bytes: lanes(Uint8Array, 19, random),
                signedShorts: lanes(Int16Array, 11, random),
                shorts: lanes(Uint16Array, 11, random),
                signedWords: lanes(Int32Array, 7, random),
                words: lanes(Uint32Array, 7, random),
                signedLongs: lanes(BigInt64Array, 7, () => BigInt(random()) << 35n),
                longs: lanes(BigUint64Array, 7, () => (BigInt(random()) << 32n) | BigInt(random())),
                floats: lanes(Float32Array, 7, () => (random() | 0) / 37),
            },
        };
    });
    jobs[0].marker = -(1n << 63n);
    jobs[1].marker = (1n << 63n) - 1n;
    jobs[1].history[0].stamp = (1n << 64n) - 1n;
    jobs[2].locations = new Float64Array([-0, NaN, Infinity, -Infinity, Number.MIN_VALUE]);
    jobs[2].numbers.floats.set([-0, NaN, Infinity, -Infinity, -(2 ** -149)]);
    jobs[2].numbers.signedWords[4] = -(2 ** 31);
    jobs[2].numbers.signedShorts[8] = -(2 ** 15);
    jobs[2].numbers.signedBytes[7] = -128;
    jobs[3].locations = Float64Array.from({ length: 16384 }, (_, index) => index / 8);
    return jobs;
}

function reference(job) {
    const n = job.numbers;
    return structuredClone({
        recorded: job,
        marker: job.marker ^ 562681n,
        category: job.enabled ? job.title + " ✓" : "disabled",
        numericSample: {
            small: n.signedBytes[7], byte: n.bytes[16], short: n.signedShorts[8],
            ushort: n.shorts[7], word: n.signedWords[4], uword: n.words[3],
            stamp: n.longs[2], height: n.floats[4],
        },
    });
}

async function rejects(action, message) {
    try {
        await action();
    } catch (error) {
        if (error instanceof TypeError && error.message.includes(message)) return;
        throw error;
    }
    throw new Error(`expected TypeError containing ${message}`);
}

export default async function check(host) {
    if (globalThis.crossOriginIsolated === true) throw new Error("expected an ordinary browser worker");
    let corrupt;
    let corruptReply;
    const pool = await loadAblaWorkers({
        loadModule: host.loadModule,
        createWorker(url) {
            const worker = host.createWorker(url);
            return {
                addEventListener(type, listener) {
                    worker.addEventListener(type, event => {
                        if (corruptReply && type === "message" && event.data.type === "result") {
                            const value = corruptReply(event.data.value);
                            corruptReply = undefined;
                            listener({ data: { ...event.data, value } });
                        } else listener(event);
                    });
                },
                postMessage(message, transfer) {
                    if (message.type === "invoke" && corrupt) {
                        const payload = corrupt(message.args[0]);
                        corrupt = undefined;
                        worker.postMessage({ ...message, args: [payload] }, [payload]);
                    } else worker.postMessage(message, transfer);
                },
                terminate: () => worker.terminate(),
            };
        },
    });
    const jobs = fixtures();
    function checkResult(result, job, index) {
        if (!same(result, reference(job))) throw new Error(`structuredClone differential mismatch at job ${index}`);
        const { locations, numbers } = result.recorded;
        if (Object.values(numbers).some(array => array.buffer !== locations.buffer)) {
            throw new Error("expected numeric result views over one transferred buffer");
        }
    }

    try {
        // Check a few concurrent jobs and then repeated growth, allocation, and reuse.
        for (let index = 0; index < jobs.length; index += 8) {
            await Promise.all(jobs.slice(index, index + 8).map(async (job, part) => {
                checkResult(await pool.run(job), job, index + part);
            }));
        }

        const job = jobs[2];
        await rejects(() => pool.run({ ...job, history: [{ ...job.history[0], stamp: -1n }] }), "job.history[0].stamp");
        await rejects(() => pool.run({ ...job, title: "\uD800" }), "job.title");

        // The first numeric array follows a bool, a UTF-8 string and an i64.
        // This fixture requires padding after its length.
        function corruptPadding(payload) {
            const view = new DataView(payload);
            const end = 1 + 4 + view.getUint32(1, true) + 8 + 4;
            if (end % 8 === 0 || view.getUint8(end) !== 0) throw new Error("expected array padding");
            view.setUint8(end, 1);
            return payload;
        }
        checkResult(await pool.run({
            ...job, locations: Array.from(job.locations),
        }, 0), job, "plain numeric array");
        const malformed = [
            corruptPadding,
            payload => payload.slice(0, payload.byteLength - 1),
            payload => {
                const longer = new Uint8Array(payload.byteLength + 1);
                longer.set(new Uint8Array(payload));
                return longer.buffer;
            },
            payload => {
                new Uint8Array(payload)[0] = 2;
                return payload;
            },
            payload => {
                new Uint8Array(payload)[5] = 255;
                return payload;
            },
            payload => {
                new DataView(payload).setUint32(1, 0xFFFFFFFF, true);
                return payload;
            },
            payload => {
                const view = new DataView(payload);
                const offset = 1 + 4 + view.getUint32(1, true) + 8;
                view.setUint32(offset, 0xFFFFFFFF, true);
                return payload;
            },
        ];
        for (const mutate of malformed) {
            corrupt = mutate;
            await rejects(() => pool.run(job, 0), "Invalid Abla worker job or result");
            checkResult(await pool.run(job, 0), job, "after invalid input");
        }

        corruptReply = payload => payload.slice(0, 1);
        await rejects(() => pool.run(job, 0), "Truncated Abla worker result");
        corruptReply = corruptPadding;
        await rejects(() => pool.run(job, 0), "Invalid Abla worker array padding");
        checkResult(await pool.run(job, 0), job, "after invalid reply");
    } finally {
        await pool.close();
    }
}
