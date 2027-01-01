// Each failing source must get the same actionable advice in both clients.
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {mkdirSync, writeFileSync} from 'node:fs';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';

const [, , compiler, directory] = process.argv;
function check(name, source, expected, absent, count = 1) {
    const file = resolve(directory, name + '.ab');
    writeFileSync(file, source + '\n');
    const cli = spawnSync(compiler, ['--emit-llvm', file], {encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe']});
    assert.equal(cli.status, count ? 1 : 0, name + cli.stderr);
    const input = [
        ['initialize', {workspaceRoots: [resolve(directory)], clientName: 'hints', clientVersion: '1', analysisMode: 'graph-v2'}],
        ['analyze', {roots: [file], fields: ['diagnostics']}], ['shutdown', {}],
    ].map(([method, params], id) => JSON.stringify({schema: 1, id: id+1, method, params})).join('\n') + '\n';
    const editor = spawnSync(compiler, ['analyze', '--stdio'], {input, encoding: 'utf8', maxBuffer: 64 << 20});
    assert.equal(editor.status, 0, editor.stderr);
    const doc = JSON.parse(editor.stdout.split('\n')[1]).result.documents.find(d => d.uri === pathToFileURL(file).href);
    if (absent === 'thread.capture-mutation') assert.ok(!JSON.stringify(doc.diagnostics).includes(absent));
    const errors = doc.diagnostics.filter(d => d.code.startsWith('E_'));
    if (name === 'port-alias') {
        assert.match(cli.stderr, /port-alias\.ab:3:1/);
        assert.equal(errors[0].range.start, source.indexOf('type Expr'));
    }
    for (const error of errors) {
        const advice = error.display?.help ?? error.help ?? [];
        for (const line of advice) {
            if (expected.some(part => line.includes(part)))
                assert.ok(cli.stderr.includes(line), name + ' differs in the editor: ' + line);
        }
    }
    for (const [text, n] of [[cli.stderr, (cli.stderr.match(/^error\[/gm) ?? []).length],
        [errors.flatMap(d => [d.display?.sentence ?? d.message, ...d.display?.help ?? d.help ?? []]).join('\n'), errors.length]]) {
        assert.equal(n, count, name + '\n' + text);
        for (const part of expected) assert.ok(text.includes(part), name + ' missing ' + part + '\n' + text);
        if (absent) assert.ok(!text.includes(absent), name + '\n' + text);
    }
}

const http = 'import "abla/http"\nfun main { val c = httpIpv4Client("localhost", "127.0.0.1", 80)\n';
check('http-get', http + 'c.get("/x?q=2") }', ['c.send(httpGet("/x?q=2"))']);
check('http-get-number', http + 'c.get(2) }', [], 'httpGet');

const print = 'import "abla/io"\nclass Problem(val reason: string, val message: string)\nfun main { val p = Problem("a", "b")\n';
check('print-field', print + 'println(p) }', ['${p.message}', 'Text'], 'p.reason');
check('template-field', print + 'println("${p}") }', ['${p.message}', 'Text']);
check('json-failure', 'import "abla/io"\nimport "abla/json"\nfun main { val parsed = jsonParse("{"); println("${parsed.error}") }', ['${parsed.error.message}', 'Text']);
check('reason-first', 'import "abla/io"\nclass Fault(val reason: string, val error: string)\nfun f(p: Fault) { println(p) }\nfun main {}', ['${p.reason}'], 'p.error');
check('error-last', 'import "abla/io"\nclass Fault(val message: int, val error: string)\nfun f(p: Fault) { println(p) }\nfun main {}', ['${p.error}'], 'p.message');
check('template-number', 'import "abla/io"\nclass Code(val message: int)\nfun main { val p = Code(2); println("$p") }', [], 'p.message');

const reader = 'import "abla/csv/file"\nimport "abla/fs"\nfun main { val input = csvFile(Path("x"))\n';
check('wrapped-reader', reader + 'val row = input.nextRow() }', ['is ResourceOk<CsvFileReader> -> move(input.value)', 'ResourceErr']);
check('wrapped-miss', reader + 'input.unknown() }', [], 'move(input.value)');
check('wrapped-result', 'import "abla/result"\nclass Box(val count: int)\nfun f(r: Result<Box>) { val n = r.count }\nfun main {}', ['r is Err', 'r.value']);
check('wrapped-null', 'fun f(s: string?) { val x = s.slice(1) }\nfun main {}', ['?.slice']);

check('send-timeout', http + 'c.send(httpGet("/"), timeoutMilliseconds = 20) }', ['each wait', 'httpIpv4Client']);
check('send-deadline', http + 'c.send(httpGet("/"), deadlineMilliseconds = 20)\nmissing() }', ['whole exchange', 'missing'], null, 2);
check('send-other', http + 'c.send(httpGet("/"), nonsense = 20) }', [], 'each wait', 2);

for (const exit of ['return', 'continue', 'break', 'panic("bad")'])
    check('chain-' + exit.slice(0, 3), 'import "abla/process/exit"\nfun main { while (true) { val a: int? = null; val n = a ?? ' + exit + ' ?? 1 } }', ['two statements']);
check('single-exit', 'fun main { val a = 1; val b = a ?? return }', [], 'two statements');

check('nested-http', http + 'val r = c.send(httpGet("/")); val s = r.body }', ['r.succeeded && r.complete', 'r.response.body']);
const nested = 'class P(val count: int) { fun done(): bool = true }\nclass Pair(val first: P, val last: P)\n';
check('nested-choice', nested + 'fun f(r: Pair) { r.done() }\nfun main {}', ['r.first.done', 'r.last.done'], 'succeeded');
check('nested-depth', nested + 'class Box(val pair: Pair)\nfun f(r: Box) { val c = r.count }\nfun main {}', [], 'r.pair.first');

check('nested-message', 'class FailureInfo(val message: string)\nclass Errors(val error: FailureInfo, val cause: FailureInfo)\nfun f(r: Errors) { val m = r.message }\nfun main {}', ['r.error.message', 'r.cause.message']);

writeFileSync(resolve(directory, 'port-lib.ab'), 'fun portValue(): int = 1\n');
check('port-import', 'import "./port-lib"\nfun main {}', ['import "./port-lib.ab"']);
check('port-missing', 'import "./port-absent"\nfun main {}', [], 'Include the file extension');
mkdirSync(resolve(directory, 'port-sub'), {recursive: true});
writeFileSync(resolve(directory, 'port-sub/part.ab'), 'fun nested(): int = 2\n');
check('port-dir', 'import "port-sub/part"\nfun main {}', ['import "port-sub/part.ab"']);

check('port-byte', 'fun f(s: string): bool = s[0] == "4"\nfun main {}', ['UTF-8 byte', "'4'"]);
check('port-multibyte', 'fun f(s: string): bool = "é" != s[0]\nfun main {}', ['UTF-8 byte'], "'é'");
check('port-number', 'fun f(n: int): bool = n == "4"\nfun main {}', [], 'UTF-8 byte');
check('port-digit', 'fun f(s: string): bool = s[0].isDigit()\nfun main {}', ['UTF-8 byte', 'ASCII digit']);
check('port-int-digit', 'fun f(n: int): bool = n.isDigit()\nfun main {}', [], 'ASCII digit');

for (const [name, arg] of [['setdefault','"a", []'],['getOrPut','"a", { [] }'],['computeIfAbsent','"a", { k -> [] }']])
    check('port-' + name, 'fun main { val m = Map<string,array<int>>(); m.' + name + '(' + arg + ') }', ['m.get("a") ?? m.set("a", ' + (name == 'setdefault' ? '[]' : '…') + ')']);
check('port-not-map', 'class M\nfun main { val m = M(); m.setdefault("a", 1) }', [], 'insert on a miss');

check('port-dict', 'fun main { val vars = {"a": 5, "b": 3} }', ['Map<string,int>()', 'vars.set("a", 5)']);
check('port-mixed', 'fun main { val vars = {"a": 5, "b": true} }', ['.set(key, value)'], 'Map<string,int>');
check('port-unknown', 'fun main { val vars = {"a": x} }', ['.set(key, value)'], 'Map<string');
check('port-other', 'fun main { val x = 1 2 }', [], 'create a map');

const pathStart = 'import "abla/fs"\nfun main { val root = Path("."); val files = root.';
check('port-glob', pathStart + 'rglob("*") }', ['abla/fs/walk', 'root.walk()', 'next()']);
check('port-glob-other', 'class Root\nfun main { Root().rglob("*") }', [], 'abla/fs/walk');

check('port-read', pathStart + 'readBytes() }', ['root.readTextResult()', '.succeeded']);
check('port-suffix', pathStart + 'suffix }', ['root.extension()', 'without the dot']);
check('port-read-other', 'class Root\nfun main { Root().readBytes() }', [], 'readTextResult');
check('port-suffix-other', 'class Root\nfun main { val s = Root().suffix }', [], 'extension()');

const mapThread = 'fun main { val m = Map<int,int>(); var stop = false; val t = thread { ';
check('port-capture', mapThread + 'm.set(1,2) }; await t }', ['cannot capture', 'Mutex'], 'thread.capture-mutation');
check('port-index', mapThread + 'm[0] = 2 }; await t }', ['cannot capture', 'm.set(0, 2)'], 'thread.capture-mutation', 2);
check('port-write', mapThread + 'm.set(1,2); stop = true }; await t }', ['cannot assign', 'cannot capture'], '', 2);

// Ownership after loop backedges is checked in IR, after editor analysis.
const moveFile = resolve(directory, 'port-move.ab');
for (const [type, action] of [['Mutex(Box())', 'm.with { var b -> b.n = i }'], ['thread { 1 }', 'await m']]) {
    writeFileSync(moveFile, 'resource class Box(var n: int = 0)\nfun main { val m = ' + type + '; for (i in 1..3) { val t = thread { ' + action + ' }; await t } }\n');
    const move = spawnSync(compiler, ['--emit-llvm', moveFile], {encoding:'utf8'});
    assert.equal(move.status, 1, move.stderr);
    assert.equal(move.stderr.includes('val other = m.clone()'), type.startsWith('Mutex'), move.stderr);
}

for (const type of ['Lit | Name', 'Lit']) {
    check('port-alias', 'class Lit(val n: int)\nclass Name(val s: string)\ntype Expr = ' + type + '\nfun main {}',
        type === 'Lit' ? ['scalar underlying'] : ['sealed interface', '`when`'], type === 'Lit' ? 'sealed interface' : '');
}

check('port-close', 'import "abla/channel"\nfun main { val jobs = Channel<int>(4); close(jobs) }', ['jobs.close()', 'drain', 'discards']);
check('port-close-other', 'fun main { close(1) }', [], 'drain');

check('port-inc', 'fun main { var i = 1; while (i < 9) i++ }', ['i += 1']);
check('port-inc-value', 'fun main { var i = 1; val n = i++ }', [], 'i += 1');

check('port-received', 'import "abla/process/signal"\nfun main { val signals = watchSignals([signalInterrupt]); if (signals.received(0)) return }', ['signals.received(0) != 0']);
check('port-received-other', 'class S { fun received(): int = 0 }\nfun main { if (S().received()) return }', [], 'signal number');

check('port-buffer', 'import "abla/bytes"\nfun main { val m = Map<int,ByteBuffer>(); (m.get(1) ?? byteBuffer()).appendText("a") }', ['fallback buffer', '.set']);
check('port-buffer-existing', 'import "abla/bytes"\nfun main { val m = Map<int,ByteBuffer>(); val buf = byteBuffer(); (m.get(1) ?? buf).appendText("a") }', [], 'fallback buffer');

const boxThread = 'class B(var n: int)\nfun main { val b = B(0); var stop = false; val t = thread { ';
check('class-capture', boxThread + 'b.n = 2 }; await t }', ['cannot capture `b` of type `B`', 'Mutex'], 'thread.capture-mutation');
check('class-other-write', boxThread + 'b.n = 2; stop = true }; await t }', ['cannot assign', 'cannot capture'], '', 2);
check('raw-borrow', "fun f(xs: array<int>) { xs.append(1) }\nfun main {}", ["parameter `xs` is borrowed for reading"]);
check('near-borrow', "fun f(var xs: array<int>) { xs.append(1) }\nfun main {}", [], "parameter `xs` is borrowed for reading", 0);
check('raw-move', "resource class Box\nfun take(own b: Box) {}\nfun main { val b = Box(); take(b) }", ["takes ownership of `b`","move(b)"]);
check('raw-default-move', 'resource class Ticket(val n: int)\nclass Pair<T>(val a: T, val b: T = a)\nfun main { val pair = Pair(Ticket(1)) }', ['generic call would copy'], 'move(__abla_default_arg');
check('near-move', "resource class Box\nfun take(own b: Box) {}\nfun main { val b = Box(); take(move(b)) }", [], "takes ownership of `b`", 0);
check('raw-escape', "resource class Ticket(val n: int)\nfun f(t: Ticket): Ticket = t\nfun main {}", ["`t` is borrowed here"]);
check('raw-generic-escape', 'resource class Ticket(val n: int)\nclass Box<T>(val value: T)\nfun <T> box(value: T): Box<T> = Box(value)\nfun main { val b = box(Ticket(1)) }', ['generic helper lets a borrowed value escape']);
check('near-escape', "resource class Ticket(val n: int)\nfun f(t: Ticket): Ticket = Ticket(t.n)\nfun main {}", [], "`t` is borrowed here", 0);
check('raw-map-constructor', 'fun main { val m = Map("id",1) }', ['no initial entries']);
check('raw-map', "fun main { val m = Map<string,int>(); m.set(\"x\") }", ["`Map.set` expects 2 arguments"]);
check('near-map', "fun main { val m = Map<string,int>(); m.set(\"x\", 1) }", [], "`Map.set` expects 2 arguments", 0);
for (const [call, text] of [['takeAt()', 'needs the index'], ['takeAt("a")', 'index passed'], ['clear(1)', 'takes no arguments'], ['truncate()', 'needs the number'], ['truncate("a")', 'number of elements']])
    check('raw-array-' + call.split('(')[0], 'fun main { val a = [1]; a.' + call + ' }', [text]);
check('raw-append', "fun main { val a = [1]; a.append(2, 3) }", ["`append` expects one argument"]);
check('near-append', "fun main { val a = [1]; a.append(2); a.truncate(1); a.clear() }", [], "`append` expects one argument", 0);
check('raw-global', 'val x = 1\nval x = 2\nfun main {}', ['`x` is already declared']);
check('raw-duplicate', "class A\nclass A\nfun main {}", ["`A` is already declared"]);
check('near-duplicate', "class A\nclass B\nfun main {}", [], "`A` is already declared", 0);
check('raw-match', "fun main { val x = when (1) { \"a\" -> 0; else -> 1 } }", ["matches `int`","type `string`"]);
check('near-match', "fun main { val x = when (1) { 1 -> 0; else -> 1 } }", [], "matches `int`", 0);
check('raw-duplicate-arm', "fun main { val x = when (1) { 1 -> 1; 1 -> 2; else -> 0 } }", ["already matches this value"]);
check('near-duplicate-arm', "fun main { val x = when (1) { 1 -> 1; 2 -> 2; else -> 0 } }", [], "already matches this value", 0);
check('raw-continue', 'fun main { continue }', ['`continue` inside a loop']);
check('raw-break', "fun main { break }", ["`break` inside a loop"]);
check('near-break', "fun main { while (true) break }", [], "`break` inside a loop", 0);
check('raw-remainder', 'fun main { val x = 1 % 0 }', ['divisor of `%` is always zero']);
check('raw-division', "fun main { val x = 10 / (2 - 2) }", ["divisor of `/` is always zero"]);
check('near-division', "fun main { val x = 10 / 2 }", [], "divisor of `/` is always zero", 0);

check('move-count', 'fun main { move() }', ['`move` expects one argument']);
check('move-expression', 'fun main { move(2) }', ['`move` needs a local']);
check('move-binding', 'resource class Token(val id: int)\nfun consume(own token: Token): int = token.id\nfun main { val tokens: Map<string, Token> = Map()\n for (token in tokens.values()) consume(move(token)) }', ['is not a local you can move from'], 'needs a local');
check('store-borrow', 'class Name(var text: string)\nclass Couple(val a: Name, val b: Name)\nfun main { val out: array<Couple> = []\n val a = Name("x")\n for (i in 0 until 2) out.append(Couple(a, Name("y"))) }', ['Storing this borrowed value']);

check('call-shadow', 'val double = { n: int -> n * 2 }\nfun main: int { val double = 40\n double(1) + double }', ['`double` does not name a function here']);
check('call-result', 'fun main { val a = 1\n val x = (a+2)(4) }', ['an `int`, which cannot be called']);
check('fill-count', 'fun main { val a = filledArray("a",1) }', ['an `int` count'], 'fill value');
check('fill-arity', 'fun main { val a = filledArray(1) }', ['`filledArray` expects 2 arguments']);
check('fill-element', 'fun main { val a = filledArray(0, []) }', ['needs a fill value'], 'count.');

check('bare-class', 'class Point(val x: int)\nfun main { val a = Point }', ['Call its constructor'], 'enum name');
const enumA = 'enum A { X, Y }\nfun main { val a = ';
check('bare-enum', enumA + 'A }', ['Choose one of its variants'], 'class name');
check('enum-call', enumA + 'A(1) }', ['`A` is an enum. Choose a case such as `A.X`.']);
check('enum-empty-call', enumA + 'A() }', ['`A` is an enum. Choose a case such as `A.X`.']);
check('enum-extra-args', 'enum Color { Red = 3, Green }\nfun main { val c = Color(1, 2) }',
    ['`Color` is an enum. Choose a case such as `Color.Red`.']);
check('enum-independent', enumA + 'A(); val i = int() }', ['`A` is an enum.', 'does not accept that number'], undefined, 2);
check('enum-number', enumA + 'A.fromValue() }', ['`A.fromValue` expects one argument']);
check('enum-order', enumA + 'A.X < A.Y }', ['no implicit order'], 'Equality requires');
check('enum-compare', enumA + 'A.X == 1 }', ['variants of the same enum'], 'implicit order');
check('parent-interface', 'interface I: Missing\nfun main {}', ['No interface named `Missing`'], 'more than once');
check('repeat-interface', 'interface I\ninterface J: I, I\nfun main {}', ['interface `I` more than once'], 'No interface');

check('defer-return', 'fun main { defer { return } }', ['A deferred block cannot use']);
check('do-test', 'fun main { do { break } while (1) }', ['The condition after `do` must be a `bool`']);
check('logical-value', 'fun main { var x = true\n x &&= 1 }', ['needs boolean values'], 'This target');
check('logical-storage', 'var flag = true\nfun main { flag &&= true }', ['This target cannot be updated'], 'needs boolean');
check('bitwise-bool', 'fun main { val a = 1 & true }', ['compatible integer operands'], 'complement');
check('bitwise-unary', 'fun main { val a = ~true }', ['Bitwise complement'], 'compatible integer');

check('infer-map', 'fun main { val m = Map()\n m.set("a", []) }', ['does not determine both map types'], 'not known yet');
check('infer-recursive', 'fun f(n: int) = f(n)\nfun main {}', ['result type of `f` depends on a recursive call']);
check('init-loop', 'val a: int = b\nval b: int = a\nfun main {}', ['Top-level values depend on each other in a cycle']);
