import { readFileSync } from "node:fs";

// nativeCString measures its text with C's strlen, which a bare module imports.
let bytes;
const strlen = (address) => bytes().indexOf(0, Number(address)) - Number(address);
const { instance } = await WebAssembly.instantiate(readFileSync(process.argv[2]), { env: { strlen } });
const { fill, size, memory } = instance.exports;
bytes = () => new Uint8Array(memory.buffer);
fill();
let total = 0n;
for (let round = 0; round < 100000; round++) total += size();
console.log(`${total} ${memory.buffer.byteLength < 100000000}`);
