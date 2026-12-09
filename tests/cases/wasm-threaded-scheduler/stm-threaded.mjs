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
        let stderr = "";
        const lone = await run("stm-lone-retry", (_worker, fd, bytes) => {
            if (fd === 2) stderr += decoder.decode(bytes, { stream: true });
        });
        if (lone !== 101 || !stderr.includes("retry can never wake: no other thread can change what the transaction read")) {
            throw new Error(`${profile} lone STM retry returned ${lone}: ${stderr}`);
        }
    }
}
