self.addEventListener("message", ({ data: { module, memory, index } }) => {
    const instance = new WebAssembly.Instance(module);
    const results = new Int32Array(memory.buffer, 0, 3);
    Atomics.store(results, index, Number(instance.exports.calculate(BigInt(index))));
    Atomics.add(results, 0, 1);
    self.postMessage(index);
}, { once: true });
