import { runAblaThreads } from "./abla-threads.mjs";

export default async function check(host) {
    for (const profile of ["fast", "release"]) {
        const run = (fixture, write) => runAblaThreads({
            ...host,
            moduleUrl: new URL(`./${fixture}-${profile}.wasm`, import.meta.url),
            childCount: 2,
            write,
            memory: new WebAssembly.Memory({ initial: 64, maximum: 16384, shared: true }),
        });
        const code = await run("stm-threaded");
        if (code !== 42) throw new Error(`${profile} threaded STM returned ${code}, expected 42`);

        const decoder = new TextDecoder();
        let stdout = "";
        let outcome;
        try {
            outcome = await run("stm-lone-retry", (_worker, fd, bytes) => {
                if (fd === 1) stdout += decoder.decode(bytes, { stream: true });
            });
        } catch (error) {
            outcome = error;
        }
        // WASI panics trap and the threaded supervisor reports the guest failure.
        if (stdout !== "retrying with no live peer\n" ||
            !(outcome instanceof Error && outcome.message.includes("Abla guest main failed:") &&
                outcome.message.includes("unreachable"))) {
            throw new Error(`${profile} lone STM retry produced ${JSON.stringify(stdout)} and ${outcome}`);
        }
    }
}
