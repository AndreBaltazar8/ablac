import { instantiateRegistry } from "./collector-registry-instance.mjs";

let guest;
let state;
self.addEventListener("message", ({ data }) => {
    switch (data.action) {
        case "init":
            guest = instantiateRegistry(data.module, data.memory, 1);
            state = new Int32Array(data.state);
            guest.registry_register(1n);
            break;
        case "poll":
            Atomics.store(state, 0, 1);
            Atomics.notify(state, 0);
            while (!guest.registry_requested()) Atomics.wait(state, 0, 1, 1);
            guest.registry_poll(1n);
            break;
        case "graph":
            guest.registry_graph(1n, data.checksum);
            guest.registry_garbage(data.count);
            guest.registry_block(1n);
            break;
        case "region-idle":
            if (guest.registry_region_active()) throw new Error("peer saw the main worker's region");
            break;
        case "block":
            guest.registry_block(1n);
            guest.registry_block(1n);
            guest.registry_unblock(1n);
            break;
        case "unblock":
            Atomics.store(state, 0, 1);
            Atomics.notify(state, 0);
            guest.registry_unblock(1n);
            Atomics.store(state, 0, 2);
            break;
        case "unregister":
            guest.registry_unregister(1n);
            break;
        case "register":
            Atomics.store(state, 0, 1);
            Atomics.notify(state, 0);
            guest.registry_register(1n);
            Atomics.store(state, 0, 2);
            break;
        default:
            throw new Error(`unexpected registry command ${data.action}`);
    }
    self.postMessage(data.action);
});
