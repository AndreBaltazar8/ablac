import { instantiate } from "./atomic-instance.mjs";

self.addEventListener("message", ({ data: { module, memory, address } }) => {
    const guest = instantiate(module, memory, 1, undefined, {
        page_wait() { throw new Error("worker called the page wait import"); },
    });
    const workerWait = guest.raw_wait(address);
    self.postMessage({ workerWait, notified: guest.publish(address) });
}, { once: true });
