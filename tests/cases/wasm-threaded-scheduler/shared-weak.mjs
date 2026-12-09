import { runAblaThreads } from "./abla-threads.mjs";

export default async function check(host) {
    for (const profile of ["fast", "release"]) {
        const code = await runAblaThreads({
            ...host,
            moduleUrl: new URL(`./shared-weak-${profile}.wasm`, import.meta.url),
            childCount: 2,
            memory: new WebAssembly.Memory({ initial: 64, maximum: 16384, shared: true }),
        });
        if (code !== 42) throw new Error(`${profile} shared ownership returned ${code}, expected 42`);
    }
}
