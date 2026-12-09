import { instantiate, setStack } from "./atomic-instance.mjs";

let guest;
let slot;
const bytes = 262_144;
self.addEventListener("message", ({ data }) => {
    if (data.action === "retire") {
        if (!guest.retire()) throw new Error("descriptor still installed after exit");
        setStack(guest, slot, bytes);
        if (!guest.prepare(0n)) throw new Error("reused worker did not reset its TLS");
        self.postMessage("retired");
        return;
    }

    slot = data.slot;
    guest = instantiate(data.module, data.memory, slot, bytes);
    const start = new Int32Array(data.barrier);
    const marker = BigInt(slot) * 100n;
    if (!guest.prepare(marker)) throw new Error("new worker did not start with empty STM and generator TLS");
    Atomics.add(start, 0, 1);
    while (Atomics.load(start, 1) === 0) Atomics.wait(start, 1, 0);
    const descriptor = guest.start(marker);
    if (descriptor === 0n) throw new Error("the transaction saved another worker's active generator");
    if (!guest.unwind(marker)) throw new Error("unwind did not restore worker-local roots and region");
    self.postMessage({ descriptor, state: guest.state() });
});
