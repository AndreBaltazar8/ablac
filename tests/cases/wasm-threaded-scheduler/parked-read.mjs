import { runAblaThreads } from "./abla-threads.mjs";

export default async function check(host) {
    for (const profile of ["fast", "release"]) {
        // Workers can post in either order. Each write releases one read.
        const release = [];
        const replies = [0, 1].map(() => new Promise(resolve => release.push(resolve)));
        const code = await runAblaThreads({
            ...host,
            moduleUrl: new URL(`./parked-read-${profile}.wasm`, import.meta.url),
            childCount: 1,
            memory: new WebAssembly.Memory({ initial: 64, maximum: 16384, shared: true }),
            read() { return replies.shift(); },
            write() { release.shift()(Uint8Array.of(1)); },
        });
        if (code !== 42 || replies.length || release.length) {
            throw new Error(`${profile} parked read returned ${code}, expected 42`);
        }
    }
}
