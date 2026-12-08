const text = new TextEncoder();
const name = value => [value.length, ...text.encode(value)];
const section = (kind, bytes) => [kind, bytes.length, ...bytes];
const call = index => [12, 0, 0x20, 0, 0x20, 1, 0x20, 2, 0x20, 3, 0x10, index, 0x0b];

// Two Wasm functions forward their four i32 arguments to the real WASI
// imports. The shared memory also holds the stand-in A4 start and join words.
export const wasiModule = new Uint8Array([
    0, 97, 115, 109, 1, 0, 0, 0,
    ...section(1, [1, 0x60, 4, 0x7f, 0x7f, 0x7f, 0x7f, 1, 0x7f]),
    ...section(2, [
        3,
        ...name("env"), ...name("memory"), 2, 3, 2, 3,
        ...name("wasi_snapshot_preview1"), ...name("fd_read"), 0, 0,
        ...name("wasi_snapshot_preview1"), ...name("fd_write"), 0, 0,
    ]),
    ...section(3, [2, 0, 0]),
    ...section(7, [2, ...name("read"), 0, 2, ...name("write"), 0, 3]),
    ...section(10, [2, ...call(0), ...call(1)]),
]);

export const READY = 0;
export const START = 1;
export const DONE = 2;
export const PARKED = 3;
export const ENTERED = 4;
export const LEFT = 5;
export const FAILED = 6;
export const IOVS = 64;
export const ACTUAL = 96;
export const DESTINATION = 512;
export const SENTINEL = 0xdecafbad;
