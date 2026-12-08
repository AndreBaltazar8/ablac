import { instantiate } from "./atomic-instance.mjs";

self.addEventListener("message", ({ data: { module, memory, address, operation, argument } }) => {
    const guest = instantiate(module, memory);
    guest[operation](address, argument);
    self.postMessage("done");
}, { once: true });
