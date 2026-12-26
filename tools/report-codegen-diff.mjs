// Failure path of test-repeat-codegen.sh. Compare the bytes of each ELF
// function by symbol and section. A spill can move every following symbol
// without changing their instructions, so comparing addresses is misleading.
import { readFileSync } from 'node:fs';

const attrs = new Map(), symbols = new Map();
for (const line of readFileSync(process.argv[2], 'utf8').split('\n')) {
    const attr = /^attributes #(\d+) = .*"abla\.source"="([^"]+)"/.exec(line);
    if (attr) attrs.set(attr[1], attr[2]);
    const def = /^define .*?@(abla_fn_\d+_\d+)_direct\(.*\) #(\d+)/.exec(line);
    if (def) symbols.set(def[1], def[2]);
}

function functions(file) {
    const data = readFileSync(file);
    const table = readFileSync(file + '.symbols', 'utf8');
    const sections = new Map(), bodies = new Map();
    for (const line of table.split('\n')) {
        const section = /^\s*\[\s*(\d+)\]\s+\S+\s+PROGBITS\s+\S+\s+(\S+)/.exec(line);
        if (section) sections.set(section[1], parseInt(section[2], 16));
        const fn = /^\s*\d+:\s+(\S+)\s+(0x[\da-fA-F]+|\d+)\s+FUNC\s+\S+\s+\S+\s+(\d+)\s+(\S+)/.exec(line);
        if (!fn) continue;
        const [, value, size, index, name] = fn;
        const start = sections.get(index) + parseInt(value, 16);
        if (!Number.isInteger(start) || start + Number(size) > data.length)
            throw new Error(`invalid ELF range for ${name} in ${file}`);
        bodies.set(name, data.subarray(start, start + Number(size)));
    }
    return bodies;
}

for (let i = 3; i < process.argv.length; i += 2) {
    const first = functions(process.argv[i]), next = functions(process.argv[i + 1]);
    let found = false;
    for (const name of new Set([...first.keys(), ...next.keys()])) {
        if (first.has(name) && next.has(name) && first.get(name).equals(next.get(name))) continue;
        const symbol = /abla_fn_\d+_\d+/.exec(name)?.[0];
        const source = attrs.get(symbols.get(symbol))?.replace(/^([A-Z][a-zA-Z0-9]*)_([a-z])/, '$1.$2');
        console.log('  changed function:', source ? `${source} (${name})` : name);
        found = true;
    }
    if (!found) console.log('  object differs outside the bytes of named functions');
}
