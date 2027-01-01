// Whether a function's result counts as a new object must not depend on which function the compiler looked at first. Generated functions that
// call one another (in cycles too) return their parameter, a new TVar or each other's results; `main` stores region-built text into the results
// in a random order. A store must be refused exactly when the function may return the outer value, as worked out here from the whole graph.
// Usage: node region-fresh-order.mjs <compiler> <directory> [programs] [first seed]
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const [compiler, directory, programs = '60', first = '1'] = process.argv.slice(2);
fs.mkdirSync(directory, { recursive: true });
let refused = 0;
let accepted = 0;
for (let seed = Number(first); seed < Number(first) + Number(programs); seed++) {
    let state = BigInt(seed) * 7919n + 1n;
    const below = (n) => {
        state = (state * 6364136223846793005n + 1442695040888963407n) & 0xffffffffffffffffn;
        return Number((state >> 33n) % BigInt(n));
    };
    const count = 2 + below(6);
    const call = (to) => `f${to}(node, n - 1)`;
    const lines = ['import "abla/stm"', '', 'class Holder(val size: int)', ''];
    // What each function may return: the functions whose results it hands on, and whether its own parameter.
    const calls = [];
    const outer = [];
    const bodies = [];
    for (let index = 0; index < count; index++) {
        const to = [below(count), below(count), below(count)];
        const last = below(4);
        const body = [];
        calls.push([to[0]]);
        outer.push(last === 0);
        if (below(2)) body.push(`    val held${index} = ${call(to[2])}`);
        body.push(`    if (n > 0) { return ${call(to[0])} }`);
        if (below(2)) {
            body.push(`    if (n < 0) { return ${call(to[1])} }`);
            calls[index].push(to[1]);
        }
        if (last === 0) body.push('    return node');
        else if (last === 1) {
            const next = below(count);
            body.push(`    val made${index} = ${call(next)}`, `    return made${index}`);
            calls[index].push(next);
        } else body.push('    return TVar("new")');
        bodies.push(body);
    }
    // The functions' results also through an extension method, which hands one on.
    for (let index = 0; index < count; index++) {
        lines.push(`fun Holder.m${index}(node: TVar<string>, n: int): TVar<string> {`, `    return f${index}(node, n)`, '}');
    }
    lines.push('');
    for (let index = 0; index < count; index++) {
        lines.push(`fun f${index}(node: TVar<string>, n: int): TVar<string> {`, ...bodies[index], '}');
    }
    for (let changed = true; changed;) {
        changed = false;
        for (let index = 0; index < count; index++) {
            if (!outer[index] && calls[index].some((to) => outer[to])) changed = outer[index] = true;
        }
    }
    lines.push('', 'fun main {', '    val outer = TVar("x")', '    val holder = Holder(1)');
    const expected = new Set();
    for (let site = 0; site < 12; site++) {
        const index = below(count);
        const asked = below(3) === 0 ? `holder.m${index}(outer, 1)` : `f${index}(outer, 1)`;
        lines.push(`    val n${site} = region {`, `        val node${site} = ${asked}`);
        lines.push(`        atomic { node${site}.setValue("a" + "b") }`);
        if (outer[index]) expected.add(lines.length);
        lines.push('        0', '    }');
    }
    lines.push('}', '');
    const file = path.join(directory, 'program.ab');
    fs.writeFileSync(file, lines.join('\n'));
    const run = spawnSync(compiler, ['check', file], { encoding: 'utf8', maxBuffer: 1 << 26 });
    const output = run.stdout + run.stderr;
    const found = new Set();
    for (const report of output.split(/^(?=error)/m).filter((text) => text.startsWith('error'))) {
        const line = Number(/--> .*program\.ab:(\d+):\d+/.exec(report)?.[1]);
        if (!report.includes('region.escape:setValue')) {
            console.error(`region fresh order: seed ${seed}: an unexpected report\n${report}\n${lines.join('\n')}`);
            process.exit(1);
        }
        found.add(line);
    }
    if (run.signal || (found.size === 0) !== (run.status === 0) || [...expected].some((line) => !found.has(line)) || [...found].some((line) => !expected.has(line))) {
        console.error(`region fresh order: seed ${seed}: stores refused at lines ${[...found].join(', ')}, expected ${[...expected].join(', ')} (exit ${run.status})`);
        console.error(lines.map((line, index) => `${index + 1}: ${line}`).join('\n'));
        process.exit(1);
    }
    refused += expected.size;
    accepted += 12 - expected.size;
}
if (refused === 0 || accepted === 0) throw new Error('region fresh order: the programs decide nothing');
console.log(`region fresh order: ${programs} programs, ${refused} stores refused and ${accepted} accepted whatever was asked first`);
