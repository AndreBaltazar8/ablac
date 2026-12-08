import { loadAblaWorkers } from "./abla-worker.mjs";

function check(condition, message) {
    if (!condition) throw new Error(message);
}

function equalBytes(actual, expected) {
    return actual instanceof Uint8Array && actual.length === expected.length &&
        actual.every((byte, index) => byte === expected[index]);
}

function checksum(...buffers) {
    let hash = 0;
    for (const buffer of buffers) for (const byte of buffer) hash = (Math.imul(hash, 33) + byte) >>> 0;
    return BigInt(hash);
}

function packedMesh() {
    // Match MeshBuilder's 44-byte interleaved vertices and u32 indices.
    const side = 64;
    const stride = 44;
    const row = side + 1;
    const vertices = new DataView(new ArrayBuffer(row * row * stride + 9), 5, row * row * stride);
    const indices = new DataView(new ArrayBuffer(side * side * 6 * 4));
    let lane = 0;
    for (let z = 0; z < row; z++) for (let x = 0; x < row; x++) {
        const base = (z * row + x) * stride;
        [x, (x ^ z) / 8, z, 0, 1, 0, x / side, z / side].forEach((value, field) => {
            vertices.setFloat32(base + field * 4, value, true);
        });
        vertices.setUint32(base + 32, 0xFF80C0FF, true);
        vertices.setUint32(base + 36, 0x0000FEFF, true);
        vertices.setUint32(base + 40, 0x80F0FE00, true);
        if (x < side && z < side) {
            const a = z * row + x;
            for (const index of [a, a + row, a + 1, a + 1, a + row, a + row + 1]) {
                indices.setUint32(lane * 4, index, true);
                lane++;
            }
        }
    }
    return {
        vertices: new Uint8Array(vertices.buffer, vertices.byteOffset, vertices.byteLength),
        indices: new Uint8Array(indices.buffer),
        expand: false,
    };
}

async function rejects(action, Type, message) {
    try {
        await action();
    } catch (error) {
        if (error instanceof Type && error.message.includes(message)) return;
        throw error;
    }
    throw new Error(`expected ${Type.name} containing ${message}`);
}

export default async function checkBytes(host) {
    let corruptJob;
    let corruptResult;
    let transferred;
    const pool = await loadAblaWorkers({
        loadModule: host.loadModule,
        createWorker(url) {
            const worker = host.createWorker(url);
            return {
                addEventListener(type, listener) {
                    worker.addEventListener(type, event => {
                        if (type !== "message" || event.data.type !== "result") {
                            listener(event);
                            return;
                        }
                        transferred = corruptResult ? corruptResult(event.data.value) : event.data.value;
                        corruptResult = undefined;
                        listener({ data: { ...event.data, value: transferred } });
                    });
                },
                postMessage(message, transfer) {
                    if (message.type === "invoke" && corruptJob) {
                        const payload = corruptJob(message.args[0]);
                        corruptJob = undefined;
                        worker.postMessage({ ...message, args: [payload] }, [payload]);
                    } else worker.postMessage(message, transfer);
                },
                terminate: () => worker.terminate(),
            };
        },
    });
    let previous = new Uint8Array(0);
    async function roundTrip(job) {
        const expected = structuredClone(job);
        const snapshot = await pool.run(job, 0);
        const indices = new Uint8Array(expected.indices.length + 1);
        indices.set(expected.indices);
        indices[indices.length - 1] = 255;
        check(equalBytes(snapshot.vertices, expected.vertices), "vertex bytes changed");
        check(equalBytes(snapshot.indices, indices), "chunked index bytes changed");
        check(equalBytes(snapshot.previous, previous), "guest retained a borrowed job payload");
        check(snapshot.checksum === checksum(expected.vertices, expected.indices), "guest mesh checksum differs");
        check([snapshot.vertices, snapshot.indices, snapshot.previous].every(value => value.buffer === transferred),
            "expected byte views over the transferred packet");
        check(equalBytes(job.vertices, expected.vertices) && equalBytes(job.indices, expected.indices),
            "sending a job changed the caller's bytes");
        previous = expected.vertices;
        return snapshot.checksum;
    }

    try {
        const empty = { vertices: new Uint8Array(0), indices: new Uint8Array(0), expand: false };
        await roundTrip(empty);
        const boundary = { ...empty, vertices: Uint8Array.from({ length: 256 }, (_, i) => i),
            indices: Uint8Array.of(0xff, 0xfe, 0, 0xc0, 0x80) };
        await roundTrip(boundary);
        const meshChecksum = await roundTrip(packedMesh());
        const large = new Uint8Array(1048577);
        large[large.length - 1] = 255;
        await roundTrip({ ...empty, vertices: large });
        await roundTrip(empty);

        await rejects(() => pool.run({ ...empty, vertices: [1, 2] }, 0), TypeError, "job.vertices");
        await rejects(() => pool.run({ ...empty, vertices: new Uint8Array(16777216) }, 0),
            RangeError, "job.vertices");
        await rejects(() => pool.run({ ...empty, vertices: large, expand: true }, 0),
            TypeError, "Invalid Abla worker job or result");

        function exceedLength(payload) {
            new DataView(payload).setUint32(0, 0xffffffff, true);
            return payload;
        }
        for (const malformed of [exceedLength, payload => payload.slice(0, 3)]) {
            corruptJob = malformed;
            await rejects(() => pool.run(empty, 0), TypeError, "Invalid Abla worker job or result");
        }
        corruptResult = exceedLength;
        await rejects(() => pool.run(empty, 0), TypeError, "Truncated Abla worker result");
        corruptResult = payload => payload.slice(0, payload.byteLength - 1);
        await rejects(() => pool.run(empty, 0), TypeError, "Truncated Abla worker result");
        await roundTrip(empty);
        return { packedMeshChecksum: String(meshChecksum), largestByteField: large.length };
    } finally {
        await pool.close();
    }
}
