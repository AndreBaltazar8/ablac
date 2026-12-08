import { instantiate } from "./atomic-instance.mjs";

const slotsPerWorker = 8;
const sizes = [8, 41, 96, 512, 923, 4096, 32_768, 73_125, 196_608, 1_100_000];

function withRanges(ranges, body) {
    while (Atomics.compareExchange(ranges, 0, 0, 1) !== 0) {
        Atomics.wait(ranges, 0, 1);
    }
    try {
        body();
    } finally {
        Atomics.store(ranges, 0, 0);
        Atomics.notify(ranges, 0, 1);
    }
}

self.addEventListener("message", ({ data: { module, memory, rangesBuffer, barrier, id, count } }) => {
    const guest = instantiate(module, memory);
    const stackBytes = 262_144;
    const stackTop = guest.__stack_high.value - stackBytes * (id + 1);
    if (stackTop - stackBytes < guest.__stack_low.value) throw new Error("worker stack exceeds reservation");
    guest.__stack_pointer.value = stackTop;
    const ranges = new Int32Array(rangesBuffer);
    const start = new Int32Array(barrier);
    Atomics.add(start, 0, 1);
    Atomics.notify(start, 0);
    while (Atomics.load(start, 1) === 0) Atomics.wait(start, 1, 0);

    for (let round = 0; round < 120; round++) {
        const batch = [];
        for (let item = 0; item < slotsPerWorker; item++) {
            const size = sizes[(round + item * 7 + id) % sizes.length];
            const raw = (round + item + id) % 4 === 0;
            const pointer = raw ? guest.raw_allocate(BigInt(size)) : guest.allocate(BigInt(size));
            const begin = Number(pointer);
            const end = begin + size;
            if (begin < guest.__heap_base.value || end > memory.buffer.byteLength || begin % 16) {
                throw new Error(`invalid block [${begin}, ${end})`);
            }
            const rangeIndex = 1 + (id * slotsPerWorker + item) * 2;
            withRanges(ranges, () => {
                for (let other = 1; other < ranges.length; other += 2) {
                    if (ranges[other] !== 0 && begin < ranges[other + 1] && ranges[other] < end) {
                        throw new Error(`overlap in worker ${id}: [${begin}, ${end}) with [${ranges[other]}, ${ranges[other + 1]})`);
                    }
                }
                ranges[rangeIndex] = begin;
                ranges[rangeIndex + 1] = end;
            });
            const bytes = new Uint8Array(memory.buffer);
            const sentinel = ((id + round + item) % 254) + 1;
            bytes[begin] = sentinel;
            bytes[end - 1] = 255 - sentinel;
            batch.push({ pointer, begin, end, raw, rangeIndex, sentinel });
        }
        if (round % 3 === 0) batch.reverse();
        for (const { pointer, begin, end, raw, rangeIndex, sentinel } of batch) {
            const bytes = new Uint8Array(memory.buffer);
            if (bytes[begin] !== sentinel || bytes[end - 1] !== 255 - sentinel) {
                throw new Error(`overwritten payload in worker ${id} of ${count}`);
            }
            withRanges(ranges, () => { ranges[rangeIndex] = 0; });
            if (raw) guest.raw_release(pointer);
            else guest.release(pointer);
        }
    }
    self.postMessage("done");
}, { once: true });
