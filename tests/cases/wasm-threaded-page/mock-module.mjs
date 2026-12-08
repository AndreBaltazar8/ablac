const text = new TextEncoder();
const name = value => [value.length, ...text.encode(value)];
const section = (kind, bytes) => [kind, bytes.length, ...bytes];

// The mock imports shared memory and re-exports two distinct guest entries.
// The callbacks exercise the page adapter against the agreed A4 host hooks.
export const mockModule = new Uint8Array([
    0, 97, 115, 109, 1, 0, 0, 0,
    ...section(1, [1, 0x60, 0, 0]),
    ...section(2, [
        3,
        ...name("env"), ...name("memory"), 2, 3, 1, 2,
        ...name("mock"), ...name("main"), 0, 0,
        ...name("mock"), ...name("child"), 0, 0,
    ]),
    ...section(7, [
        2,
        ...name("_start"), 0, 0,
        ...name("child"), 0, 1,
    ]),
]);

export const READY = 0;
export const START = 1;
export const MAIN_ENTRIES = 2;
export const MAIN_WAITING = 3;
export const CHILD_DONE = 4;
export const CHILD_WAITING = 5;
export const FATAL = 6;
export const IO_SUM = 7;
export const PAGE_READ_PENDING = 8;

export function waitFor(state, index, predicate) {
    for (;;) {
        const current = Atomics.load(state, index);
        if (predicate(current)) return;
        Atomics.wait(state, index, current);
    }
}

export function publish(state, index, value) {
    Atomics.store(state, index, value);
    Atomics.notify(state, index);
}
