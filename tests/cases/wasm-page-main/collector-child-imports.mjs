export default function createChildImports({ memory, role }) {
    let armed;
    if (role === "child") {
        // Only this fixture replaces the clock import. Its first clock read
        // inside STM occurs after reading the shared balance.
        const instantiate = WebAssembly.instantiate;
        WebAssembly.instantiate = (module, imports) => {
            WebAssembly.instantiate = instantiate;
            const clock = imports.abla_host.clock_ns;
            return instantiate(module, {
                ...imports,
                abla_host: {
                    ...imports.abla_host,
                    clock_ns(id) {
                        if (armed !== undefined) {
                            const state = new Int32Array(memory.buffer, armed, 8);
                            armed = undefined;
                            Atomics.store(state, 5, 1);
                            Atomics.notify(state, 5);
                            if (Atomics.wait(state, 6, 0, 4000) === "timed-out") {
                                throw new Error("page did not commit while the worker transaction was held");
                            }
                        }
                        return clock(id);
                    },
                },
            });
        };
    }
    return {
        env: {
            fixture_arm_clock(address) { armed = Number(address); },
        },
    };
}
