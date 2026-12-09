import { runAblaThreads } from "./abla-threads.mjs";

export default async function checkThread(host) {
    const code = await runAblaThreads({
        ...host,
        moduleUrl: new URL("./thread.wasm", import.meta.url),
        childCount: 1,
        memory: new WebAssembly.Memory({ initial: 64, maximum: 16384, shared: true }),
    });
    if (code !== 42) throw new Error(`Expected guest thread result 42, got ${code}`);
    return { exitCode: code };
}
