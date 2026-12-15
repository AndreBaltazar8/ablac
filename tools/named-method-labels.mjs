// Named arguments must survive receiver and overload selection. A signature
// from another owner must never supply a default, even one with side effects.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { writeFileSync } from 'node:fs';

const [compiler, out] = process.argv.slice(2);
const method = 'encode(left: int = 1, right: int = 2): int = left * 10 + right';
const other = 'encode(rhs: int = 8, lhs: int = 9): int = 99';
const parser = `class Parser { fun ${method} }`;
const extension = `class Parser\nfun Parser.${method}`;
const foreign = `class Other { fun ${other} }`;
const foreignExtension = `class Other\nfun Other.${other}`;
const cases = [
    // Test each invalid call both with and without the unrelated declaration.
    [parser, foreign],
    [extension, foreignExtension],
    [extension, foreign],
    [`class Parser<T>(val value: T) { fun ${method} }`, foreign, 'Parser<int>(1).encode'],
    ['class Parser(val left: int = 1, val right: int = 2) { fun encode(): int = left * 10 + right }',
        'class Other(val rhs: int = 8, val lhs: int = 9)', 'Parser'],
    [`class Parser { fun ${method}\n fun encode(flag: bool): int = 88 }`, foreign],
];
const controls = [
    [parser, foreign.replace('= 8', '= mark(8)')],
    [`class Parser { fun ${method}\n fun encode(rhs: bool = true, lhs: bool = false): int = 99 }`, ''],
    [parser, foreignExtension],
    [parser, 'class Other { fun encode(right: int = 8, left: int = 9): int = 99 }'],
];
const calls = [
    ['right = mark(4), left = mark(3)', 'arg 4\narg 3\nresult 34\n'],
    ['left = mark(3)', 'arg 3\nresult 32\n'],
    ['lhs = mark(3)'],
    ['lhs = mark(3), rhs = mark(4)'],
    ['mark(5), lhs = mark(3)'],
];
const file = out + '/labels.ab';
const app = out + '/labels';
let count = 0;
for (const fixture of [...cases, ...controls]) {
    const [declaration, competitor, receiver = 'Parser().encode'] = fixture;
    for (const [args, expected] of calls) {
        for (const extra of (!expected && cases.includes(fixture) ? ['', competitor] : [competitor])) {
            const source = `import "abla/io"
${declaration}
${extra}
fun mark(n: int): int {
    println("arg $n")
    n
}
fun main {
    val result = ${receiver}(${args})${receiver === 'Parser' ? '.encode()' : ''}
    println("result $result")
}
`;
            writeFileSync(file, source);
            const result = spawnSync(compiler, expected ? ['build', file, '--fast', '-o', app] :
                ['--emit-llvm', file], { encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'] });
            assert.equal(result.status, expected ? 0 : 1, source + result.stderr);
            if (expected) {
                const run = spawnSync(app, { encoding: 'utf8' });
                assert.equal(run.status, 0, source + run.stderr);
                assert.equal(run.stdout, expected, source);
            } else {
                const code = receiver === 'Parser' ? 'UNKNOWN' : 'TARGET';
                assert.ok(result.stderr.includes(`error[E_NAMED_ARGUMENT_${code}]`), source + result.stderr);
            }
            count++;
        }
    }
}
assert.equal(count, 68);
