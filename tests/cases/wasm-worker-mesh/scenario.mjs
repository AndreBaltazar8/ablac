import { loadAblaWorkers } from "./abla-worker.mjs";
import { serialChecksumBits, serialChunkBits, serialMilliseconds } from "./serial.mjs";

const float = new DataView(new ArrayBuffer(8));
function bits(value) {
    float.setFloat64(0, value);
    return float.getBigInt64(0);
}

function checkResults(results, includeMesh) {
    let total = 0;
    for (let index = 0; index < results.length; index++) {
        const { vertices, indices, checksum } = results[index];
        if (bits(checksum) !== serialChunkBits[index]) throw new Error(`native checksum differs at chunk ${index}`);
        if (includeMesh) {
            if (!(vertices instanceof Float64Array) || vertices.length !== 65 * 65 * 3 ||
                !(indices instanceof BigInt64Array) || indices.length !== 64 * 64 * 6) {
                throw new Error(`mesh shape differs at chunk ${index}`);
            }
            // Recompute the original probe's checksum from the bytes that crossed the channel.
            let meshChecksum = 0;
            for (let k = 0; k < vertices.length; k++) meshChecksum += vertices[k] * (k % 7 + 1);
            for (let k = 0; k < indices.length; k++) meshChecksum += Number(indices[k]) % 13;
            if (bits(meshChecksum) !== serialChunkBits[index]) throw new Error(`received mesh differs at chunk ${index}`);
        } else if (vertices.length !== 0 || indices.length !== 0) {
            throw new Error("the checksum-only pass sent a mesh");
        }
        total += checksum;
    }
    if (bits(total) !== serialChecksumBits) throw new Error("aggregate native checksum differs");
    return total;
}

async function measure(pool, includeMesh) {
    const results = new Array(serialChunkBits.length);
    let next = 0;
    async function consume(workerIndex) {
        while (next < results.length) {
            const index = next++;
            results[index] = await pool.run({ index: BigInt(index), includeMesh }, workerIndex);
        }
    }

    const started = performance.now();
    await Promise.all(Array.from({ length: pool.size }, (_, index) => consume(index)));
    const milliseconds = performance.now() - started;
    // Keep host-side verification outside the measured job interval.
    return { milliseconds, checksum: checkResults(results, includeMesh) };
}

export default async function checkMesh(host) {
    const timings = [];
    let checksum;
    for (const workers of [1, 4, 12]) {
        const starting = performance.now();
        const pool = await loadAblaWorkers({
            createWorker: host.createWorker,
            loadModule: host.loadModule,
            size: workers,
            maxQueued: 0,
        });
        const startupMs = performance.now() - starting;
        try {
            // Warm each instance and the JS codec with one full mesh before measuring.
            await Promise.all(Array.from({ length: workers }, (_, index) =>
                pool.run({ index: 0n, includeMesh: true }, index)));
            const full = await measure(pool, true);
            const checksumOnly = await measure(pool, false);
            checksum = full.checksum;
            timings.push({ workers, startupMs, fullMeshMs: full.milliseconds, checksumOnlyMs: checksumOnly.milliseconds });
        } finally {
            await pool.close();
        }
    }
    return { chunks: serialChunkBits.length, checksum, serialMs: serialMilliseconds, timings };
}
