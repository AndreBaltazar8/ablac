// Runs the two modules: the timed one imports abla_host.clock_ns and nothing else, the plain one imports nothing; each
// returns 0 when its phases agree (work.ab, phasesCheck).
import { readFileSync } from "node:fs";

for (const [name, timed] of [["timed", true], ["plain", false]]) {
    const module = new WebAssembly.Module(readFileSync(`${process.argv[2]}/${name}.wasm`));
    const imports = WebAssembly.Module.imports(module).map(i => `${i.module}.${i.name}`);
    const expected = timed ? ["abla_host.clock_ns"] : [];
    if (JSON.stringify(imports) !== JSON.stringify(expected)) {
        throw new Error(`${name}: imports ${JSON.stringify(imports)}, expected ${JSON.stringify(expected)}`);
    }
    const host = { abla_host: { clock_ns: () => process.hrtime.bigint() } };
    const instance = new WebAssembly.Instance(module, timed ? host : {});
    const result = Number(instance.exports.run());
    if (result !== 0) throw new Error(`${name}: phase check failed at selector ${result}`);
}
console.log("gc phases wasm: the timed module imports the clock and fills its phases, the plain one imports nothing");
