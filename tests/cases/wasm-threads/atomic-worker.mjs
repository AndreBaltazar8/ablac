import { instantiate } from "./atomic-instance.mjs";

self.addEventListener("message", ({ data: { module, memory, slot, address, repetitions, wait } }) => {
    const guest = instantiate(module, memory, slot);
    guest.increment(address, repetitions);
    if (wait) {
        self.postMessage("waiting");
        self.postMessage(guest.wait(address + 16n, 0, 5_000_000_000n));
    } else {
        self.postMessage("done");
    }
}, { once: true });
