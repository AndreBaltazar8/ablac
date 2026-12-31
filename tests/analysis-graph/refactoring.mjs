// Check the first call sites a change of signature leaves behind.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { writeFileSync } from 'node:fs';

const [compiler, dir] = process.argv.slice(2);
function rejected(name, source, expected, absent = []) {
    const file = dir + '/refactor-' + name + '.ab';
    writeFileSync(file, source + '\nfun main: int = 0\n');
    const { status, stderr } = spawnSync(compiler, ['check', file], { encoding: 'utf8' });
    assert.equal(status, 1, stderr);
    for (const text of expected) assert.ok(stderr.includes(text), stderr);
    for (const text of absent) assert.ok(!stderr.includes(text), stderr);
}

const result = 'import "abla/result"\nclass Row(val id: int)\n';
for (const [site, expr] of Object.entries({
    safe: 'r?.id == 1', null: 'null == r', field: 'r.error.code == ""', argument: 'use(r)'
})) {
    rejected(site, result + 'fun use(x: Row): bool = true\nfun read(r: Result<Row>): bool = ' + expr,
        ['Check the result with `is Ok`'], ['Use `.` here']);
}
rejected('failed', result + 'fun didFail(r: Result<void>): bool = !r', ['Test for failure with `is Err`']);
rejected('own', 'class Result<T>(val data: T)\nfun read(r: Result<int>): bool = r == null',
    ['comparison.type:'], ['is Ok', 'is Err']);

for (const [site, expr] of Object.entries({ lower: 'x < 0', upper: '10 >= x' }))
    rejected(site, 'fun invalid(x: int?): bool = ' + expr, ['Check for `null` before comparing']);
rejected('different', 'fun invalid(x: int?): bool = x < "bad"', ['comparison.type:'], ['Check for `null`']);

rejected('arity', 'fun report(n: int, limit: int): int = n\nfun runReport(): int = report(1)',
    ['The last parameter of this function is `limit: int`']);
rejected('defaults', 'fun read(n: int, fallback: int = 0): int = n\nfun runRead(): int = read()',
    ['function.arity:'], ['The last parameter']);

rejected('arm', 'fun describe(b: bool): int =\n    when (b) {\n        true -> 1\n    }',
    ['when.non-exhaustive:bool', 'refactor-arm.ab:2:5']);

// The extension is already loaded via a sibling, but missing here.
writeFileSync(dir + '/refactor-sibling.ab', 'import "abla/array"\nfun other(xs: array<string>): string? = xs.getOrNull(1)\n');
rejected('array-import', 'import "./refactor-sibling.ab"\nfun first(xs: array<string>): string? = xs.getOrNull(0)',
    ['`array<string>.getOrNull`', 'import "abla/array"'], ['array:string']);

rejected('map', 'fun collect() {\n    val rows: Map<int, string> = Map()\n    rows.append("item")\n    for (row in rows) {}\n}',
    ['Use `.set(key, value)`', 'Loop over `.values()`']);

rejected('inner', 'fun <T> encode(x: T): int = 0\nfun runPage(): int = encode(OldPage(1))',
    ['Check the call to `OldPage` first', 'generic.cannot-infer:encode:T']);
rejected('binding', result + 'fun <T> encode(x: T): Result<int> = Ok(0)\nfun runPage(): int {\n    val answer = encode(OldPage(1))\n    if (answer is Err) return 1\n    answer.value\n}',
    ['generic.cannot-infer:encode:T'], ['No value called `answer`']);
