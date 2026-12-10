export default function createChildImports({ memory, slot }) {
    if (new URL(import.meta.url).searchParams.has("fail")) throw new Error("fixture startup failure");
    return {
        env: {
            fixture_child(address, index, stack, tls) {
                const state = new Int32Array(memory.buffer, Number(address), 16);
                const record = Number(index) * 4;
                Atomics.store(state, record, slot + 1);
                Atomics.store(state, record + 1, Number(stack));
                Atomics.store(state, record + 2, Number(tls));
                Atomics.add(state, 8, 1);
                Atomics.notify(state, 8);
                if (Atomics.wait(state, 9, 0, 4000) === "timed-out") {
                    throw new Error("page did not release the child");
                }
                Atomics.store(state, record + 3, memory.buffer.byteLength);
                Atomics.add(state, 10, 1);
                Atomics.notify(state, 10);
                return 42n;
            },
        },
    };
}
