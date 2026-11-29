// Instantiates the delegated-locals module and checks that every form reads through its delegate (42).
import { readFileSync } from "node:fs";

const { instance } = await WebAssembly.instantiate(readFileSync(process.argv[2]), {});
const result = instance.exports.check();
if (Number(result) !== 42) {
    console.error(`delegated locals in WebAssembly: form ${result} is wrong (42 when all are right)`);
    process.exit(1);
}
console.log("delegated locals in WebAssembly: 42");
