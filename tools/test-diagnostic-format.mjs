// The CLI can show a sentence without changing the records analysis clients consume.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, writeFileSync } from 'node:fs';

const compiler = process.argv[2] ?? 'build/ablac';
const dir = 'build/diagnostic-format';
mkdirSync(dir, { recursive: true });
function fixture(name, text) {
    const file = dir + '/' + name + '.ab';
    writeFileSync(file, text);
    return file;
}
function invoke(status, ...args) {
    const r = spawnSync(compiler, args, { encoding: 'utf8' });
    assert.ifError(r.error);
    assert.equal(r.status, status, args.join(' ') + '\n' + r.stderr);
    return r.stderr;
}
const old = '--diagnostic-format=legacy';
const emit = '--emit-llvm';
const all = fixture('all', `class Box<T>(val value: T)
fun f(n: int): int = n
fun id1: int = missingValue
fun id2: int = missingFunc()
fun id3: int = Box(1).oops()
fun id4: int = f("a")
fun id5: int = f()
fun id6: int = Box(1).typo
fun id7 { val x: int = "s" }
fun id8 {
    val n = 1
    n = 2
}
fun id9 {
    var n = 1
    n = "s"
}
fun id10: int = "s"
fun id11: int = 2 + "a"
fun id12(x: int?): bool = x == "a"
fun id13: int = if (7) 1 else 2
fun id14: bool = 1 && true
fun id15: int = 3 ?? 4
fun main: int = 0
`);
const human = invoke(1, emit, all);
const legacy = invoke(1, old, emit, all);
assert.equal(invoke(1, '--diagnostic-format=human', emit, all), human);
const payloads = (text, prefix) => text.split('\n').filter(l => l.startsWith(prefix)).map(l => l.slice(prefix.length));
const error = 'error[E_SEMANTIC]: ';
assert.deepEqual(payloads(human, error), [
    'No value called `missingValue` is visible here.',
    'No function or class called `missingFunc` is visible here.',
    'No method called `oops` is visible on `Box<int>`.',
    'The first argument to `f` must be `int`, but this value is `string`.',
    '`f` expects one argument, but this call supplies none.',
    '`Box<int>` has no visible field called `typo`.',
    '`x` is declared as `int`, but its initial value is `string`.',
    '`n` was declared with `val` and cannot be reassigned.',
    '`n` holds an `int`, but this assignment gives it a `string`.',
    '`id10` must return `int`, but its result is `string`.',
    '`+` cannot add an `int` and a `string`.',
    '`==` cannot compare an `int?` with a `string`.',
    'An `if` condition must be `bool`, but this one is `int`.',
    '`&&` needs two `bool` values, but the left operand is `int`.',
    'The left side of `??` is an `int` and cannot be null, so the fallback is never used.',
]);
assert.deepEqual(payloads(human, 'detail: '), payloads(legacy, error));
for (const prefix of ['source[', '  --> ', 'note: ', 'LLVM compilation failed: '])
    assert.deepEqual(payloads(human, prefix), payloads(legacy, prefix));
assert.match(human, /15 semantic, 0 IR, 15 total error\(s\)\n$/);
assert.doesNotMatch(legacy, /^detail:/m);
assert.ok(human.includes([
    'help: Declare `var n` if you need to reassign it.',
    'note: `n` is declared here with `val`',
    'source[related]:' + all + ':247:248',
    '  --> ' + all + ':11:5',
    'detail: assignment.immutable:n',
].join('\n')));

const bad = fixture('bad', 'fun main: int = foo()\n');
const location = 'source[semantic]:' + bad + ':16:17\n  --> ' + bad + ':1:17\n';
const summary = 'LLVM compilation failed: 0 parser, 0 extension, 1 semantic, 0 IR, 1 total error(s)\n';
assert.equal(invoke(1, emit, bad), error + 'No function or class called `foo` is visible here.\n' +
    location + 'help: Check the spelling and imports.\ndetail: call.target:foo\n' + summary);
assert.equal(invoke(1, old, emit, bad), error + 'call.target:foo\n' + location +
    'help: no function or class called `foo` is visible here. Check its spelling and imports.\n' + summary);
assert.match(invoke(1, 'test', bad, '--fast'), /^detail: call.target:foo$/m);
assert.match(invoke(1, old, 'test', bad, '--fast'), /^error\[E_SEMANTIC\]: call.target:foo$/m);
assert.match(invoke(2, '--diagnostic-format=bad', emit, bad), /usage: .*--diagnostic-format=human\|legacy/);

const repeated = invoke(1, emit, 'tests/cases/semantic-help/repeated.ab');
assert.equal(payloads(repeated, 'detail: call.target:println').length, 5);
assert.equal(payloads(repeated, 'help: `println`').length, 1);
const mixed = fixture('mixed', 'fun main: int {\n    foo()\n    return "a"\n}\n');
const output = invoke(1, emit, mixed);
assert.match(output, /detail: call.target:foo\nerror\[E_SEMANTIC\]: return.type@/);
const original = invoke(1, old, emit, mixed);
assert.equal(output.slice(output.indexOf('return.type@')), original.slice(original.indexOf('return.type@')));
const unchanged = 'tests/cases/generics/errors/instance-ownership.ab';
const context = invoke(1, emit, unchanged);
assert.match(context, /context\[generic-instance\]/);
assert.equal(context, invoke(1, old, emit, unchanged));
const warn = fixture('warn', 'fun main: int {\n    var x = 1\n    x == 2\n    x\n}\n');
const build = ['build', warn, '--fast', '--no-cache', '-o', dir + '/warn'];
const warning = invoke(0, ...build);
assert.match(warning, /^warning\[W_DISCARDED_COMPARISON\]/m);
assert.equal(invoke(0, old, ...build), warning);
fixture('lib', 'private fun helper(x: int): int = x\nfun example: int = helper("oops")\n');
const imported = fixture('imported', 'import "./lib.ab" as lib\nfun main: int = lib.example()\n');
const hidden = invoke(1, emit, imported);
assert.match(hidden, /The first argument to `helper` must be `int`/);
assert.doesNotMatch(hidden, /__abla_/);
const args = fixture('args', 'import "abla/process"\nfun main: int = if (processArgument(0) == "--diagnostic-format=legacy") 0 else 1\n');
invoke(0, old, 'run', args, '--', old);
console.log('diagnostic format: fifteen sentences, legacy records, positions, notes, context, child and program arguments');
