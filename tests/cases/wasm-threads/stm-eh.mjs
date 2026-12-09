import { instantiate } from "./atomic-instance.mjs";

function equal(actual, expected) {
    if (actual !== expected) throw new Error(`expected ${expected}, got ${actual}`);
}

async function start(loadModule, fixture, profile) {
    const module = await loadModule(new URL(`${fixture}-${profile}.wasm`, import.meta.url));
    const memory = new WebAssembly.Memory({ initial: 64, maximum: 16_384, shared: true });
    const guest = instantiate(module, memory);
    equal(guest.memory, memory);
    equal(memory.buffer instanceof SharedArrayBuffer, true);
    const counters = new BigInt64Array(memory.buffer, guest.__stack_low.value + 64, 1);
    return { guest, counters, address: BigInt(counters.byteOffset) };
}

export default async function check({ loadModule }) {
    for (const profile of ["fast", "release"]) {
        const plain = await start(loadModule, "stm-plain-eh", profile);
        equal(plain.guest.transact(plain.address, 3n), 7n);
        equal(plain.guest.transact(plain.address, 2n), 5n);
        equal(Atomics.load(plain.counters, 0), 2n);

        const nested = await start(loadModule, "stm-nested-unwind", profile);
        const initialStack = nested.guest.__stack_pointer.value;
        for (let round = 1n; round <= 4n; ++round) {
            equal(nested.guest.unwind(nested.address), 96n * 7n);
            equal(nested.guest.__stack_pointer.value, initialStack);
            equal(Atomics.load(nested.counters, 0), round);
        }
    }
}
