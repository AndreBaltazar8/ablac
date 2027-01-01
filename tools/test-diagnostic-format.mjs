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
for (const prefix of ['source[', '  --> ', 'note: '])
    assert.deepEqual(payloads(human, prefix), payloads(legacy, prefix));
assert.deepEqual(payloads(human, 'Build failed: '), payloads(legacy, 'LLVM compilation failed: '));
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
const summary = 'Build failed: 0 parser, 0 extension, 1 semantic, 0 IR, 1 total error(s)\n';
assert.equal(invoke(1, emit, bad), error + 'No function or class called `foo` is visible here.\n' +
    location + 'help: Check the spelling and imports.\ndetail: call.target:foo\n' + summary);
assert.equal(invoke(1, old, emit, bad), error + 'call.target:foo\n' + location +
    'help: no function or class called `foo` is visible here. Check its spelling and imports.\n' + summary.replace('Build', 'LLVM compilation'));
assert.ok(invoke(1, 'check', bad).endsWith(summary.replace('Build', 'Check')));
assert.match(invoke(1, 'test', bad, '--fast'), /^detail: call.target:foo$/m);
assert.match(invoke(1, old, 'test', bad, '--fast'), /^error\[E_SEMANTIC\]: call.target:foo$/m);
assert.match(invoke(2, '--diagnostic-format=bad', emit, bad), /usage: .*--diagnostic-format=human\|legacy/);

const repeated = invoke(1, emit, 'tests/cases/semantic-help/repeated.ab');
assert.equal(payloads(repeated, 'detail: call.target:println').length, 5);
assert.equal(payloads(repeated, 'help: `println`').length, 1);
const mixed = fixture('mixed', 'fun take(x: u8) {}\nfun main: int {\n    foo()\n    take(256)\n    0\n}\n');
const output = invoke(1, emit, mixed);
assert.match(output, /detail: call.target:foo\nerror\[E_SEMANTIC\]: This value is an `int`, but `u8` is required here\./);
const original = invoke(1, old, emit, mixed);
assert.match(original, /error\[E_SEMANTIC\]: integer.narrowing:take@\d+:u8:i64/);
assert.ok(output.includes('detail: ' + original.match(/integer\.narrowing:take@\d+:u8:i64/)[0]));
assert.deepEqual(payloads(output, 'source[semantic]:'), payloads(original, 'source[semantic]:'));

const extra = fixture('extra', `class Item(val price: int) {
    fun total(): int = price
}
fun printLine(n: int, b: int = 0): int = n + b
fun explicit: int { return "a" }
fun conditions {
    var count = 0
    if (count) {}
    if (count = 3) {}
    while (count) {}
}
fun calls {
    val f: (int) -> string = 1
    printLine()
    printLin(2)
}
fun names(item: Item, width: int) {
    val x = widht
    val y = item.prcie
    val z = item.totl()
}
fun main {
    val item = Item(1)
    item.price = 3
}
`);
const more = invoke(1, emit, extra);
const previous = invoke(1, old, emit, extra);
assert.deepEqual(payloads(more, 'detail: '), payloads(previous, error));
for (const part of [
    'This `return` must provide `int`, but the value is `string`.',
    'A `while` condition must be `bool`, but this one is `int`.',
    'The field `Item.price` is a `val` and cannot be reassigned.',
    '`f` is declared as `(int) -> string`, but its initial value is `int`.',
    '`printLine` expects 1 or 2 arguments, but this call supplies none.',
]) assert.ok(more.includes(error + part), more);
for (const name of ['printLine', 'width', 'price', 'total'])
    assert.ok(more.includes('help: Did you mean `' + name + '`?\n'), more);
assert.match(more, /help: Use `==` to compare values\./);
assert.doesNotMatch(human, /Use `==`/);
const compound = fixture('compound', 'fun main {\n    var count = 0\n    if (count += 1) {}\n}\n');
const compoundError = invoke(1, emit, compound);
assert.match(compoundError, /detail: if.condition/);
assert.doesNotMatch(compoundError, /Use `==`/);
assert.match(previous, /; did you mean `printLine`\?/);
assert.match(previous, /1 to 2 arguments/);
const functions = fixture('functions', `fun f(x: int): int = x
fun bad(): (int) -> string { return f }
fun main {
    val g: (int) -> string = f
    val nullable: ((int) -> string)? = 42
    val a: array<(int) -> string> = 1
}
`);
const rendered = payloads(invoke(1, emit, functions), error).join('\n');
assert.doesNotMatch(rendered, /function:|\bi64\b/);
for (const type of ['(int) -> string', '(int) -> int', '((int) -> string)?', 'array<(int) -> string>'])
    assert.ok(rendered.includes('`' + type + '`'), rendered);
for (const [code, source, sentence] of [
    ['type.unknown', 'fun f(x: Foo): int = 0\nfun main: int = 0', 'No type called `Foo`'],
    ['method.argument', 'class A { fun f(x: int): int = x }\nfun main: int = A().f("a")', 'The first argument to `A.f` must be `int`'],
    ['method.arity', 'class A { fun f(x: int): int = x }\nfun f() { A().f() }\nfun main: int = 0', '`A.f` expects one argument'],
    ['string.interpolation', 'fun main: int { val x: int? = 1\nval s = "$x"\n0 }', 'This template includes an `int?`'],
    ['constructor.argument', 'class A(val x: int)\nfun main: int = A("x").x', 'The constructor parameter `x` of `A` needs an `int`'],
    ['constructor.arity', 'class A(val x: int)\nval a = A(1,2)\nfun main: int = 0', 'The constructor for `A` expects one argument'],
    ['array.element-type', 'fun main: int = [1,"x"][0]', 'This array contains both `int` and `string`'],
    ['index.type', 'fun main: int = [1]["a"]', 'An array index must be `int`'],
    ['null-default.type', 'fun main: int { val x: int? = 1\nx ?? "a" }', 'The value before `??` is an `int`'],
    ['safe-call.non-null', 'class A(val n: int)\nfun f(a: A) { a?.n }\nfun main: int = 0', 'The value before `?.` has type `A`'],
    ['local.duplicate', 'fun main: int { val x = 1\nval x = 2\n0 }', '`x` is already declared'],
    ['append.value', 'fun main: int { val x = [1]\nx.append(true)\n0 }', 'This array holds `int`'],
    ['for.source', 'fun main: int { for (x in 1) {}\n0 }', 'A `for` loop cannot iterate over `int`'],
    ['index.receiver', 'fun main: int = 1[0]', 'You cannot index `int`'],
    ['member.assign', 'class A(var x: int)\nfun f() { val a = A(1)\na.x = "a" }\nfun main: int = 0', '`A.x` holds an `int`'],
    ['type.missing', 'fun twice(x: int):  = x * 2\nfun main: int = twice(3)', 'The result type of `twice` is missing']
]) {
    const file = fixture(code, source + '\n');
    const now = invoke(1, emit, file);
    const raw = invoke(1, old, emit, file);
    assert.ok(now.startsWith(error + sentence), now);
    assert.ok(raw.startsWith(error + code), raw);
    assert.deepEqual(payloads(now, 'detail: '), payloads(raw, error));
    assert.deepEqual(payloads(now, 'source['), payloads(raw, 'source['));
    assert.doesNotMatch(now.split('\n')[0], /nullable:|\bi64\b|__abla_/);
}
const multiple = fixture('elements', 'fun main { val xs = [1, "s", true] }\n');
assert.deepEqual(payloads(invoke(1, emit, multiple), error), [
    'This array contains both `int` and `string` values.',
    'This array contains both `int` and `bool` values.'
]);
for (const [name, source, headline] of [
    ['typed', 'fun main { val xs: array<int> = ["x"] }', 'This array needs `int` elements'],
    ['string', 'fun main { val x = "str"[true] }', 'A string index must be `int`'],
    ['defaults', 'class A { fun f(x: int, y: string = "") {} }\nfun main { A().f() }', '`A.f` expects 1 or 2 arguments'],
    ['field', 'class A(val x: )\nfun main {}', 'The type of field `x` is missing'],
    ['parameter', 'fun f(x: ) {}\nfun main {}', 'The type of parameter `x` is missing']
]) {
    const message = invoke(1, emit, fixture(name, source + '\n'));
    assert.ok(message.startsWith(error + headline), message);
}
// A list made by an empty `[]` that nothing has typed: each use names the list and a type that makes that use valid.
for (const [name, keyword, use, type, code] of [
    ['index', 'var', 'println("${rows[0][1]}")', 'array<array<int>>', 'index.receiver:unknown'],
    ['assign', 'var', 'rows[0][1] = 3', 'array<array<int>>', 'index.assign-value'],
    ['loop', 'val', 'for (row in rows) println("$row")', 'array<int>', 'for.source'],
    ['field', 'var', 'println("${rows[0].size}")', 'array<int>', 'member:unknown.size'],
    ['method', 'var', 'rows[0].trim()', 'array<int>', 'method.unknown:unknown.trim']
]) {
    const program = (declared) => `import "abla/io"\nfun main {\n    ${keyword} ${declared} = []\n    ${use}\n}\n`;
    const file = fixture('untyped-' + name, program('rows'));
    const message = invoke(1, emit, file);
    assert.ok(message.startsWith(error + 'The type of the items in `rows` is unknown, because it starts as an empty `[]`.\n'), message);
    assert.deepEqual(payloads(message, 'help: '), [`Give it a type where it is declared, for example \`${keyword} rows: ${type} = []\`.`]);
    assert.ok(payloads(message, 'detail: ')[0].startsWith(code), message);
    assert.ok(invoke(1, old, emit, file).startsWith(error + code));
    if (type !== 'array<int>' || name === 'loop') invoke(0, 'check', fixture('typed-' + name, program('rows: ' + type)));
}
// The first value appended gives the list its type.
invoke(0, 'check', fixture('appended', 'import "abla/io"\nfun main {\n    val rows = []\n    rows.append([1])\n    println("${rows[0][0]}")\n}\n'));
const interpolation = invoke(1, emit, 'tests/cases/semantic-help/class-print.ab');
assert.match(interpolation, /This template cannot turn `Point` into text\./);
assert.match(interpolation, /implements `Text`/);
const map = fixture('map-print', 'fun main {\n    val counts: Map<string, int> = Map()\n    val s = "$counts"\n}\n');
const mapMessage = invoke(1, emit, map);
assert.match(mapMessage, /This template cannot turn `Map<string, int>` into text\./);
assert.match(mapMessage, /^help: .*for \(key in counts\.keys\(\)\).*counts\.get\(key\)/m);
assert.match(mapMessage, /^detail: string\.interpolation:map:string:i64$/m);
assert.doesNotMatch(invoke(1, old, emit, map), /counts\.keys/);
invoke(0, 'build', '--fast', '-o', dir + '/map-loop', fixture('map-loop', 'import "abla/io"\nfun main {\n    val counts: Map<string, int> = Map()\n    for (key in counts.keys()) println("$key=${counts.get(key) ?? 0}")\n}\n'));
// Parser records already have codes. Change the human headline only.
for (const [name, source, headline, original] of [
    ['operator', 'fun main: int = 2 +', 'The `+` operator needs a value on its right.', 'expected an expression'],
    ['value', 'fun main { val x = }', 'Give `x` a value after `=`.', 'expected an expression'],
    ['empty', 'fun main: int = if () 1 else 0', 'Write a condition between the parentheses after `if`.', 'expected an expression'],
    ['paren', 'fun main: int = if true 1 else 0', 'Put parentheses around the `if` condition.', 'expected token'],
    ['name', 'fun main { val = 1 }', 'Give this `val` a name before `=`.', 'expected token'],
    ['bindings', 'fun main { val x = 1 val y = 2 }', 'A second declaration starts on the same line.', 'expected a newline'],
    ['comma', 'fun main: int = 1,', 'This comma follows a complete declaration.', 'expected a newline'],
    ['outside', 'println(2)', 'This call is outside a function.', 'expected a top-level declaration']
]) {
    const file = fixture(name, source + '\n');
    const now = invoke(1, emit, file);
    const raw = invoke(1, old, emit, file);
    assert.ok(now.split('\n')[0].endsWith(': ' + headline), now);
    assert.ok(raw.split('\n')[0].includes(': ' + original), raw);
    assert.doesNotMatch(now, /^detail:/m);
    assert.deepEqual(payloads(now, 'source['), payloads(raw, 'source['));
    if (name === 'comma') {
        assert.deepEqual(payloads(now, 'help: '), ['Remove the trailing comma.']);
        assert.match(raw, /insert `;`/);
    }
}
// A grouped expression has no argument list, even when it ends in ']'.
const group = fixture('wrong-group', 'fun main: int = (2]\n');
assert.equal(invoke(1, emit, group), invoke(1, old, emit, group).replace('LLVM compilation failed:', 'Build failed:'));
const target = fixture('unknown-target', 'fun main { let = 3 }\n');
assert.doesNotMatch(invoke(1, emit, target), /declared type/);
assert.match(invoke(1, old, emit, target), /declared type/);
const cannot = 'tests/cases/generics/errors/cannot-infer.ab';
const generic = invoke(1, emit, cannot);
assert.match(generic, /This call to `make` does not give enough information to infer the type of `T`\./);
assert.deepEqual(payloads(generic, 'detail: '), ['generic.cannot-infer:make:T']);
assert.deepEqual(payloads(invoke(1, old, emit, cannot), error), ['generic.cannot-infer:make:T']);
const ownership = 'tests/cases/generics/errors/instance-ownership.ab';
const context = invoke(1, emit, ownership);
const rawContext = invoke(1, old, emit, ownership);
assert.match(context, /context\[generic-instance\]/);
assert.deepEqual(payloads(context, error), [
    'This operation takes ownership of `box`. Pass `move(box)` to give it up.',
    'This generic helper lets a borrowed value escape its owner.',
    'This generic helper lets a borrowed value escape its owner.',
]);
assert.deepEqual(payloads(context, 'detail: '), payloads(rawContext, error));
for (const prefix of ['source[', '  --> ', 'note: ', 'context['])
    assert.deepEqual(payloads(context, prefix), payloads(rawContext, prefix));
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
console.log('diagnostic format: parser and semantic sentences, legacy records, positions, notes, context, child and program arguments');
