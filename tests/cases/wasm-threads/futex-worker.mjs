import { instantiate } from "./atomic-instance.mjs";

self.addEventListener("message", ({ data: { module, memory, slot, address, operation, argument } }) => {
    const guest = instantiate(module, memory, slot);
    guest[operation](address, argument);
    self.postMessage("done");
}, { once: true });
