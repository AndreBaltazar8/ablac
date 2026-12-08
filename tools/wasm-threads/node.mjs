import { resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { Worker } from "node:worker_threads";

const scenario = pathToFileURL(resolve(process.argv[2])).href;
const worker = new Worker(new URL("./worker.mjs", import.meta.url), {
    workerData: { scenario },
});

try {
    const result = await new Promise((resolve, reject) => {
        worker.once("message", resolve);
        worker.once("error", reject);
        worker.once("exit", (code) => reject(new Error(`coordinator exited before reporting (${code})`)));
        const timer = setTimeout(() => reject(new Error("coordinator timed out")), 30_000);
        worker.once("exit", () => clearTimeout(timer));
    });
    if (!result.ok) throw new Error(result.error);
    console.log("wasm threads: Node scenario passed");
    if (result.report !== undefined) console.log(JSON.stringify(result.report));
} finally {
    await worker.terminate();
}
