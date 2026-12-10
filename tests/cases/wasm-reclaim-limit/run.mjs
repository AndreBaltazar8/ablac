// A limit below the default reclaim floor of 1 MiB parked.
// The runtime lowers the floor to limit/16, so parked blocks can be merged
// even on this small heap. The program finishes with the right results, its live bytes
// within the limit. The limit bounds live bytes, not linear memory, which also
// holds what is parked; that isn't asserted beyond a generous sanity bound.
import { readFileSync } from "node:fs";

const module = readFileSync(process.argv[2]);
const sizes = [48n, 80n, 112n, 176n, 240n, 368n, 496n, 752n, 1008n, 1520n, 2032n, 3056n, 4080n, 6128n, 8176n];

for (const limit of [1048576n, 2097152n]) {
    const { instance } = await WebAssembly.instantiate(module, {});
    const exports = instance.exports;
    const absolute = exports.set_limit(limit);
    const baseline = exports.memory.buffer.byteLength;
    let peakLive = 0n;
    for (let round = 0; round < 3; round++) {
        for (const size of sizes) {
            const bytes = limit * 2n;
            // Each string is the slice plus one byte, made until `bytes` are counted.
            const expected = (size + 1n) * ((bytes + size - 1n) / size);
            const result = exports.phase(size, bytes);
            if (result !== expected) throw new Error(`size ${size}: ${result}, expected ${expected}`);
            const live = exports.live();
            if (live > peakLive) peakLive = live;
            if (live > absolute) throw new Error(`size ${size}: ${live} live bytes over the limit ${absolute}`);
        }
    }
    const grown = BigInt(exports.memory.buffer.byteLength - baseline);
    const reclaims = exports.stat(7n);
    const work = exports.stat(13n);
    console.log(JSON.stringify({
        limit: Number(limit), peakLive: Number(peakLive), memoryGrown: Number(grown),
        collections: Number(exports.stat(5n)), reclaims: Number(reclaims), peakBlocksPerBoundedReclaim: Number(work)
    }));
    if (exports.stat(5n) < 2n) throw new Error(`limit ${limit}: the garbage was never collected`);
    if (reclaims < 1n) throw new Error(`limit ${limit}: reclaim did not follow the limit`);
    if (reclaims > 1024n) throw new Error(`limit ${limit}: reclaim ran ${reclaims} times despite available spans`);
    if (work <= 0n || work > 2048n || exports.stat(11n) !== 0n) {
        throw new Error(`limit ${limit}: reclaim visited ${work} free blocks`);
    }
    if (grown > limit * 5n) throw new Error(`limit ${limit}: memory grew ${grown} bytes`);
}

for (const lazy of [0, 1]) {
    const { instance: { exports } } = await WebAssembly.instantiate(module, {});
    if (exports.seed_reclaim(lazy) !== 4096n * 16000n) throw new Error("failed to seed swept blocks");
    const passes = exports.stat(7n);
    if (exports.force_miss(100_663_296n) !== 131n) throw new Error("large allocation was corrupted");
    const work = exports.stat(13n);
    if (exports.stat(7n) <= passes) throw new Error("fixture did not force a reclaim");
    if (work !== 2048n || exports.stat(11n) !== 0n) {
        throw new Error(`reclaim in lazy mode ${lazy} visited ${work} free blocks`);
    }
    if (exports.stat(2n) + exports.stat(3n) !== exports.stat(9n)) {
        throw new Error("a bounded pass lost parked bytes");
    }
    console.log(JSON.stringify({ lazy: Boolean(lazy), peakBlocksPerBoundedReclaim: Number(work) }));
}

for (const lazy of [0, 1]) {
    const { instance: { exports: fit } } = await WebAssembly.instantiate(module, {});
    if (!fit.reuse_large_fit(lazy)) throw new Error("allocation split a large block despite a closer fit");
}

const { instance: { exports: repeated } } = await WebAssembly.instantiate(module, {});
if (repeated.seed_reclaim(1) !== 4096n * 16000n) throw new Error("failed to seed swept blocks");
if (repeated.second_miss_reclaims() !== 1n) throw new Error("growth skipped available bounded reclaim work");

const { instance: { exports: run } } = await WebAssembly.instantiate(module, {});
if (!run.reuse_sweep_run()) throw new Error("lazy sweep did not preserve and reuse its unfinished run");

for (const [lazy, resident, expected] of [[0, 268435456n, 16777216n],
    [1, 134217728n, 16777216n], [1, 268435456n, 4194304n]]) {
    const { instance: { exports: growth } } = await WebAssembly.instantiate(module, {});
    if (growth.grow_step(lazy, resident) !== expected) {
        throw new Error(`unexpected growth step in lazy mode ${lazy} with ${resident} resident bytes`);
    }
}

const { instance: { exports: eagerRun } } = await WebAssembly.instantiate(module, {});
if (!eagerRun.reuse_eager_run()) throw new Error("large eager sweep did not publish reusable adjacent blocks");
