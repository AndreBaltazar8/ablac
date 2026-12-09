import { runAblaThreads } from "./abla-threads.mjs";

export default async function check(host) {
    for (const profile of ["fast", "release"]) {
        const code = await runAblaThreads({
            ...host,
            moduleUrl: new URL(`./stm-retry-parking-${profile}.wasm`, import.meta.url),
            childCount: 1,
            memory: new WebAssembly.Memory({ initial: 64, maximum: 16384, shared: true }),
        });
        if (code !== 42) {
            throw new Error(`${profile} STM retry parking returned ${code}, expected 42`);
        }
    }
}
