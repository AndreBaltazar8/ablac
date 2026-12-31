// Count the same primary errors in the CLI and the editor, including repeated
// missing call targets. Only the receiver depends on the failed binding.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { writeFileSync } from 'node:fs';
import { createInterface } from 'node:readline';
import { pathToFileURL } from 'node:url';

const [compiler, dir] = process.argv.slice(2);
const http = `import "abla/http"
import "abla/json"

fun greet(request: HttpRequest): HttpResponse {
    val parsed = request.parseJson()
    if (!parsed.succeeded) {
        val status = if (parsed.error.code == "unsupported_media_type") 415 else 400
        return httpJsonValue(jsonString(parsed.error.message), status)
    }
    val name = parsed.value.get("name")
    if (!name.isString()) return httpJsonValue(jsonString("name required"), 422)
    httpJsonValue(jsonObject(["hello"], [name]))
}
fun main: int = 0
`;
// Use a deliberately missing method even when abla/text supplies lines().
const csv = `import "abla/fs"
import "abla/text"

fun main {
    val lines = path("sales.csv").readText().missingLines()
    for (line in lines) {
        if (line == "" || line == "name,units") continue
        val fields = line.split(",")
    }
}
`;
const target = 'call.target:httpJsonValue';
const httpErrors = ['method.unknown:HttpRequest.parseJson', target, target, target];
const csvErrors = ['method.unknown:string.missingLines'];
const extra = 'local.initializer:independent';
// The generated Ok cast for "?? return" must report the owned result once.
// Both later calls still type-check against the recovered reader.
const owned = `import "abla/csv/file"
import "abla/fs"
import "abla/result"

fun rows(path: Path): Result<int> {
    var reader = csvFile(path) ?? return
    val header = reader.readHeader() ?? return
    val next = reader.nextRow() ?? return
    Ok(header.size)
}
fun main: int = 0
`;
const ownedError = 'result.propagate-type:ResourceResult<CsvFileReader>';
// A valid plain Result propagation still needs ownership validation when
// the receiving binding is incorrectly annotated with a resource type.
const plain = `import "abla/result"
resource class Ticket(val number: int)
fun check(r: Result<int>): Result<int> {
    val independent: int = "wrong"
    val t: Ticket = r ?? return
    Ok(t.number)
}
fun main: int = 0
`;
const cases = [
    ['plain-after-error', plain, [extra, 'local.initializer:t', 'ownership.place-move-required:local.t']],
    ['plain-after-refusal', owned.replace('fun rows(path: Path)', 'resource class Ticket(val number: int)\nfun rows(path: Path, r: Result<int>)')
        .replace('    Ok(header', '    val t: Ticket = r ?? return\n    Ok(header'), [ownedError, 'local.initializer:t', 'ownership.place-move-required:local.t']],
    ['owned', owned, [ownedError]],
    ['owned-extra', owned.replace('    Ok(header', '    val independent: int = "wrong"\n    Ok(header'), [ownedError, extra]],
    ['owned-place', owned.replace('fun rows', 'resource class Ticket(val id: int)\nclass Holder(val ticket: Ticket)\nfun rows')
        .replace('    Ok(header', '    val holder = Holder(Ticket(1))\n    val other = holder.ticket\n    Ok(header'), [ownedError, 'ownership.place-move-required:local.other']],
    ['http', http, httpErrors],
    ['shadow', http.replace('fun greet', 'val parsed = 7\nfun greet'), httpErrors],
    ['csv', csv, csvErrors],
    ['http-extra', http.replace('    if (!name', '    val independent: int = "wrong"\n    if (!name'), [...httpErrors, extra]],
    ['csv-extra', csv.replace('        if', '        val independent: int = "wrong"\n        if'), [...csvErrors, extra]],
    ['argument', csv.replace('split(",")', 'split(typoSeparator)'), [...csvErrors, 'identifier:typoSeparator']],
    ['scope', 'fun main { if (true) { val x = missing(); val y = x }; val z = x }\n', ['call.target:missing', 'identifier:x']],
    ['typed', 'fun main { val n: int = "wrong"; if (!n) return }\n', ['local.initializer:n', 'unary.boolean']],
];

// Missing targets leave inferred lambda parameters without a type. They
// still bind, while unknown captures and calls in the body remain errors.
const query = 'import "abla/array/query"\n';
const missingMethod = 'method.unknown:array:i64.firstOrNull';
const missingCall = 'call.target:noSuch';
function lambda(name, expression, expected, head = '') {
    cases.push(['lambda-' + name, head + 'fun main {\n    val values = [1, 2]\n    val result = ' + expression + '\n}\n', expected]);
}
for (const [kind, target, head, errors] of [
    ['import', 'values.firstOrNull', '', [missingMethod]],
    ['typo', 'values.firstOrNul', query, ['method.unknown:array:i64.firstOrNul']],
    ['free', 'noSuch', '', [missingCall]],
    ['valid', 'values.firstOrNull', query, []],
]) {
    for (const typed of [false, true]) for (const capture of [false, true]) {
        lambda(`${kind}-${typed}-${capture}`, `${target} { n${typed ? ': int' : ''} -> n > ${capture ? 'noThreshold' : '0'} }`,
            capture ? [...errors, 'identifier:noThreshold'] : errors, head);
    }
}
lambda('global', 'values.firstOrNull { n -> n + 1 > 0 }', [missingMethod, 'comparison.type:opaque:i64'], 'val n = "outer"\n');
lambda('nested', 'noSuch { n -> values.any { x -> x > n && x > missing } }', [missingCall, 'identifier:missing']);
lambda('inner', 'noSuch { n -> noInner { x -> x > n && x > missing } }', [missingCall, 'call.target:noInner', 'identifier:missing']);
lambda('shadow', 'values.firstOrNull { n -> values.any { n -> n > missing } }', [missingMethod, 'identifier:missing']);
lambda('body', 'values.firstOrNull { n -> otherMissing(n) }', [missingMethod, 'call.target:otherMissing']);
lambda('two', 'noSuch { x, y -> x > y && missing }', [missingCall, 'identifier:missing', 'logical.type']);
const arithmetic = [missingCall, 'identifier:missing', 'comparison.type:opaque:unknown'];
lambda('sum', 'noSuch { x, y -> x + y > missing }', arithmetic);
lambda('independent', `noSuch { x, y ->
        val combined = x + y
        val wrong = "bad" + 1
        combined > missing
    }`, [...arithmetic, 'arithmetic.type:string:i64']);
const missingType = 'lambda.parameter-type:n';
lambda('standalone', '{ n -> n > 0 }', [missingType]);
lambda('unused', '{ n -> 7 }', [missingType]);
lambda('twice', '{ n -> n + n }', [missingType]);
lambda('mixed', '{ n: int, k -> n + k }', ['lambda.parameter-type:k']);
lambda('capture', '{ n -> n > missing }', [missingType, 'identifier:missing']);
lambda('nested-standalone', '{ x: int -> val f = { n -> n > x }; f(1) }', [missingType]);
// A field or global once supplied the body's type while the callable
// signature still accepted any argument, even a string compared with 0.
for (const [scope, value] of [['none', ''], ['global', '42'], ['global', '"outer"'],
    ['local', '42'], ['local', '"outer"'], ['field', '42'], ['field', '"outer"']]) {
    const binding = `val n = ${value}\n`;
    const field = scope === 'field';
    const head = field ? `class Box(val n: ${value === '42' ? 'int' : 'string'}) { fun test(): int` :
        (scope === 'global' ? binding : '') + 'fun main: int';
    const tail = field ? ` }\nfun main: int = Box(${value}).test()` : '';
    for (const [kind, decl] of [['untyped', 'f = { n'], ['typed', 'f = { n: int'], ['context', 'f: (int) -> bool = { n']]) {
        for (const [use, body] of [['idle', '0'], ['called', 'if (f(-1)) 11 else if (f(1)) 22 else 33'],
            ['mismatch', 'if (f("hi")) 11 else 22']]) {
            const source = `${head} {\n${scope === 'local' ? binding : ''}val ${decl} -> n > 0 }\n${body}\n}${tail}\n`;
            const expected = kind === 'untyped' ? [missingType] :
                use === 'mismatch' ? [`function.argument:f@${source.indexOf('"hi"')}:i64:string`] : [];
            cases.push([`lambda-${scope}-${value.length}-${kind}-${use}`, source, expected]);
        }
    }
}
// A wrong arity leaves parameters untyped, but they still shadow outer names.
// The argument mismatch is reported after checking the body.
lambda('arity', 'values.firstOrNull { x, y -> x > y }', ['method.argument'], query);
lambda('arity-globals', 'values.firstOrNull { x, y -> x > y }', ['method.argument'],
    query + 'val x = 1\nval y = 2\n');
const rows = 'class Row(val id: int) { fun read(): int = id }\nval x = "outer"\n';
for (const [name, body, errors] of [
    ['field', 'x.id', []],
    ['method', 'x.read()', []],
    ['arguments', 'x.read(miss).read(other)', ['identifier:miss', 'identifier:other']],
    ['arithmetic', 'x.read("bad" + 1)', ['arithmetic.type:string:i64']],
    ['known-field', 'x.read(Row(1).bad)', ['member:Row.bad']],
    ['known-method', 'x.id == Row(1).bad()', ['method.unknown:Row.bad']],
]) {
    lambda('arity-' + name, '[Row(1)].sortedBy { x -> ' + body + ' }', [...errors, 'method.argument'], rows);
}
lambda('arity-typed', '[Row(1)].sortedBy { x: Row -> x.bad }', ['member:Row.bad', 'method.argument'], rows);
lambda('arity-valid', '[Row(1)].sortedBy { x, y -> x.id < y.read() }', [], rows);
cases.push(['lambda-arity-local', rows + 'fun main { val result: (Row, Row) -> bool = { x -> x.id } }\n',
    ['local.initializer:result']]);
const arityCall = 'fun take(f: (int, int) -> bool): bool = f(1, 2)\nfun main { val result = take({ x -> x == 1 }) }\n';
cases.push(['lambda-arity-call', arityCall,
    [`function.argument:take@${arityCall.indexOf('{ x')}:function:(i64,i64)->bool:function:(unknown)->bool`]]);

// Missing types must be caught where the function value originates, even
// if the parameter is unused and the value reaches its caller through id.
const functionType = '(int) -> int';
const identity = 'fun <T> id(x: T): T = x\n';
const cannotInfer = ['generic.cannot-infer:id:T', 'call.target:f'];
function returned(name, head, setup, value, arg, errors) {
    const source = `${head}fun main: int {\n${setup}val f${value}\nf(${arg})\n}\n`;
    cases.push(['returned-' + name, source, errors ??
        (arg === '"hi"' ? [`function.argument:f@${source.indexOf(arg)}:i64:string`] : [])]);
}
for (const mode of ['unused', 'used', 'shadow', 'typed', 'context', 'contextbad']) {
    const contextual = mode.startsWith('context');
    const annotation = contextual ? ': ' + functionType : '';
    const body = mode === 'used' || mode === 'shadow' ? 'n + 1' : '23';
    const fn = `{ n${mode === 'typed' ? ': int' : ''} -> ${body} }`;
    const head = mode === 'shadow' ? 'val n = 42\n' : '';
    const arg = mode === 'context' || mode === 'typed' ? '7' : '"hi"';
    const single = contextual || mode === 'typed' ? undefined : [missingType];
    const both = single && [missingType, missingType];
    returned('direct-' + mode, head, '', `${annotation} = ${fn}`, arg, single);
    returned('if-' + mode, head, '', `${annotation} = if (true) (${fn}) else (${fn})`, arg, both);
    returned('block-' + mode, head, '', `${annotation} = if (true) { val t = 1; ${fn} } else { ${fn} }`, arg, both);
    returned('array-' + mode, head, `val fs${contextual ? ': array<' + functionType + '>' : ''} = [${fn}]\n`, ' = fs[0]', arg, single);
    returned('expression-' + mode, head + `fun make()${annotation} = ${fn}\n`, '', ' = make()', arg, single);
    returned('tail-' + mode, head + `fun make()${annotation} { val t = 1; ${fn} }\n`, '', ' = make()', arg, single);
    returned('method-' + mode, head + `class Box { fun make()${annotation} = ${fn} }\n`, '', ' = Box().make()', arg, single);
    returned('id-' + mode, head + identity, '', ` = id${contextual ? '<' + functionType + '>' : ''}(${fn})`,
        arg, contextual ? undefined : cannotInfer);
    returned('callback-' + mode, head + 'fun accept(x: (int) -> int): (int) -> int = x\n', '', ` = accept(${fn})`, arg);
}
for (const arg of ['7', '"hi"']) {
    const suffix = arg === '7' ? '' : '-bad';
    returned('typed-value' + suffix, identity, 'val g = { n: int -> 23 }\n', ' = id(g)', arg);
    returned('result-context' + suffix, identity, '', ': (int) -> int = id({ n -> 23 })', arg);
    returned('explicit-body' + suffix, identity, '', ' = id({ n: int -> n + 1 })', arg, cannotInfer);
}
returned('inferred-value', identity, 'val g = if (true) ({ n -> 23 }) else ({ n -> 23 })\n',
    ' = id(g)', '"hi"', [missingType, missingType]);
returned('generic-name', identity + 'fun positive(n: int): int = n + 1\n', '', ' = id(positive)', '7');
returned('inferred-return', identity + 'fun make() = { n -> 23 }\n', '', ' = id(make())', '"hi"', [missingType]);

// A return and a when arm can both bypass the ordinary block-tail check.
// Check each source of the value, including branches never taken at runtime.
for (const mode of ['unused', 'used', 'typed', 'context', 'contextbad']) {
    const contextual = mode.startsWith('context');
    const annotation = contextual ? ': ' + functionType : '';
    const body = mode === 'used' || mode === 'context' ? 'n + 1' : '23';
    const fn = `{ n${mode === 'typed' ? ': int' : ''} -> ${body} }`;
    const arg = mode === 'context' || mode === 'typed' ? '7' : '"hi"';
    const missing = !contextual && mode !== 'typed';
    const one = missing ? [missingType] : [];
    const two = [...one, ...one];
    function check(route, setup, expected, head = '') {
        const source = `${head}fun main: int {\n${setup}\nf(${arg})\n}\n`;
        const errors = [...expected];
        if (arg === '"hi"' && (mode === 'contextbad' || route === 'late' || route === 'overwrite') && route !== 'elvis') {
            errors.push(`function.argument:f@${source.indexOf(arg)}:i64:string`);
        }
        cases.push([`result-${route}-${mode}`, source, errors]);
    }
    for (const early of [false, true]) {
        const head = `fun make()${annotation} { ${early ? `if (true) return (${fn}); ` : ''}return (${fn}) }\n`;
        check(early ? 'early' : 'return', 'val f = make()', early ? two : one, head);
    }
    for (const block of [false, true]) {
        const arm = block ? `{ val a = 1; ${fn} }` : `(${fn})`;
        check(block ? 'whenblock' : 'when', `val f${annotation} = when (1) {\n1 -> ${arm}\nelse -> ${arm}\n}`, two);
    }
    const make = `val make${contextual ? ': () -> (int) -> int' : ''} = { -> `;
    check('nested', make + `(${fn}) }\nval f = make()`, one);
    check('nestedreturn', make + `return (${fn}) }\nval f = make()`, one);
    check('var', `var f${annotation} = ${fn}\nf = ${fn}`, mode === 'used' ? [missingType, 'identifier:n'] : one);
    check('overwrite', `var f${annotation} = { x: int -> x }\nf = ${fn}`, []);
    check('late', `var f: (int) -> int\nf = ${fn}`, []);
    const maybe = 'fun maybe(): ((int) -> int)? = null\n';
    check('coalesce', `val f${annotation} = maybe() ?? (${fn})`, missing ? [missingType,
        `null-default.type:function:(i64)->i64:function:(unknown)->${mode === 'used' ? 'opaque' : 'i64'}`, 'call.target:f'] : [], maybe);
    check('elvis', `val f${annotation} = maybe() ?: (${fn})`, ["error[E_PARSE_ELVIS]: Abla writes Kotlin's `?:` as `??`: `x ?? fallback`"], maybe);
    check('nullleft', `val f${annotation} = null ?? (${fn})`, contextual ? ['local.initializer:f'] : [...one, 'call.target:f']);
}

// Only an arm's value receives the type. Explicit returns use the nearest
// function or lambda's result, even if an enclosing function has another one.
const arms = 'when (1) {\n1 -> ({ n -> n + 1 })\nelse -> ({ n -> n + 2 })\n}';
function declared(name, source, errors = []) {
    cases.push(['declared-' + name, source + '\n', errors]);
}
function maker(name, body, errors = []) {
    declared(name, `fun make(): (int) -> int ${body}\nfun main: int { val f = make(); f(7) }`, errors);
}
declared('method', 'class Maker { fun make(): (int) -> int { return ({ n -> n + 1 }) } }\n' +
    'fun main: int { val f = Maker().make(); f(7) }');
maker('when-return', `{ return ${arms} }`);
maker('when-fun', '= ' + arms);
maker('when-if', `= if (true) { ${arms} } else { { x -> x } }`);
declared('when-callback', `fun first(f: (int) -> int): int = f(7)\nfun main: int = first(${arms})`);
declared('when-assignment', `fun main: int { var f: (int) -> int = { x -> x }; f = ${arms}; f(7) }`);
declared('when-nullable', `fun main: int { val f: ((int) -> int)? = ${arms}; if (f != null) return f(7); 0 }`);
declared('nullable-return', 'fun make(): ((int) -> int)? { return ({ n -> n + 1 }) }\n' +
    'fun main: int { val f = make(); if (f != null) return f(7); 0 }');
declared('nested-early', 'fun main: int { val make: () -> (int) -> int = ' +
    '{ -> if (true) return ({ n -> n + 1 }); { n -> n + 2 } }; val f = make(); f(7) }');
maker('nested-untyped', '{ val g = { -> return ({ n -> 23 }) }; return ({ n: int -> n + 1 }) }', [missingType]);
maker('different', '{ val g: () -> (string) -> int = { -> return ({ n -> n.size }) }; return ({ n -> n + 1 }) }');
const wrongReturn = 'return.type@27:function:(i64)->i64:function:';
maker('explicit-bad', '{ return ({ n: string -> n.size }) }', [wrongReturn + '(string)->i64']);
maker('arity', '{ return ({ x, y -> x + y }) }', [wrongReturn + '(unknown,unknown)->opaque']);
maker('bad-body', '{ return ({ x -> "bad" }) }', [wrongReturn + '(i64)->string']);
maker('when-bad-body', '= ' + arms.replace('n + 2', '"bad"'), ['function.result:make:function:(i64)->i64:void']);
maker('capture', '{ return ({ n -> n + missing }) }', ['identifier:missing', wrongReturn + '(i64)->opaque']);
declared('match', `fun main: int { val f: (int) -> int = ${arms.replace('1 ->', 'missing ->')}; f(7) }`,
    ['identifier:missing']);

function compile(file, legacy = true) {
    return new Promise((resolve, reject) => {
        const child = spawn(compiler, [...(legacy ? ['--diagnostic-format=legacy'] : []), '--emit-llvm', file], { stdio: ['ignore', 'ignore', 'pipe'] });
        let stderr = '';
        child.stderr.setEncoding('utf8').on('data', text => { stderr += text; });
        child.on('error', reject);
        child.on('close', status => resolve({ status, stderr }));
    });
}

const checked = [];
async function check(index) {
    const [name, source, expected] = cases[index];
    const file = dir + '/' + name + '.ab';
    writeFileSync(file, source);
    const cli = await compile(file);
    assert.equal(cli.status, expected.length ? 1 : 0, name + '\n' + cli.stderr);
    const errors = cli.stderr.split('\n').filter(line => line.startsWith('error['));
    const codes = errors.map(line => line.replace(/^error\[E_SEMANTIC\]: /, '').replace(/@\d+$/, '')
        .replace(/^arithmetic\.type@\d+:/, 'arithmetic.type:').replace(/^method\.argument:.*$/, 'method.argument'));
    assert.deepEqual(codes.sort(),
        [...expected].sort(), name + '\n' + cli.stderr);
    assert(!cli.stderr.includes('did you mean `lines`'));
    if (expected.includes(missingType)) {
        const count = expected.filter(code => code === missingType).length;
        const parameters = [...source.matchAll(/\{ n ->/g)].slice(0, count);
        assert.equal(parameters.length, count, name);
        for (const match of parameters) {
            const start = match.index + 2;
            assert(cli.stderr.includes(`source[semantic]:${file}:${start}:${start + 1}\n`), cli.stderr);
        }
        assert(cli.stderr.includes('help: give the parameter a type: `{ n: int -> … }`'), cli.stderr);
    }
    if (expected.includes(ownedError)) {
        assert.match(cli.stderr, /help: .*when \(r\).*move\(r\.value\).*ResourceErr.*else/);
    }
    // Legacy includes the call through f even when its initializer failed.
    // In the default CLI and the editor only the initializer errors remain.
    // Likewise the operand of && or a comparison that has no type because its name is unknown.
    const followOn = name === 'result-coalesce-used' || name === 'result-coalesce-unused' ? 'call.target:f'
        : name === 'lambda-two' ? 'logical.type'
        : name === 'lambda-sum' || name === 'lambda-independent' ? 'comparison.type:opaque:unknown' : '';
    if (followOn) {
        const follow = errors.indexOf(`error[E_SEMANTIC]: ${followOn}`);
        assert.notEqual(follow, -1, name);
        errors.splice(follow, 1);
        const plain = await compile(file, false);
        assert.equal(plain.status, 1, name);
        assert.equal(plain.stderr.match(/^error\[/gm)?.length, errors.length, plain.stderr);
        assert(!new RegExp(followOn.replace('.', '\\.') + '\\b').test(plain.stderr), plain.stderr);
        for (const error of errors) assert.ok(plain.stderr.includes(error.split(']: ')[1]), plain.stderr);
    }
    checked[index] = { file, name, errors };
}
// Each case compiles its own file, so a few can run at once.
assert.equal(new Set(cases.map(([name]) => name)).size, cases.length, 'case names repeat');
let next = 0;
await Promise.all(Array.from({ length: 4 }, async () => { while (next < cases.length) await check(next++); }));
assert.equal(checked.filter(Boolean).length, cases.length);

// Preserve each session's alternating sequence of roots. Only diagnostics
// enter the comparison. Don't serialize symbols and occurrences for every
// dependency or hold four copies of the HTTP graph at the same time.
for (const analysisMode of ['graph-v1', 'graph-v2']) for (const half of [0, 1]) {
    const server = spawn(compiler, ['analyze', '--stdio'], { stdio: ['pipe', 'pipe', 'inherit'] });
    const closed = new Promise(resolve => server.once('close', resolve));
    const replies = createInterface({ input: server.stdout })[Symbol.asyncIterator]();
    let id = 0;
    async function request(method, params) {
        server.stdin.write(JSON.stringify({ schema: 1, id: ++id, method, params }) + '\n');
        const reply = JSON.parse((await replies.next()).value);
        assert.equal(reply.id, id);
        assert(!reply.error, JSON.stringify(reply.error));
        return reply.result;
    }

    try {
        await request('initialize', { workspaceRoots: [dir], clientName: 'cascades', clientVersion: '1', analysisMode });
        for (const { file, name, errors } of checked.filter((_, index) => index % 2 === half)) {
            const { documents } = await request('analyze', { roots: [file], fields: ['diagnostics'] });
            const doc = documents.find(d => d.uri === pathToFileURL(file).href);
            const messages = doc.diagnostics.filter(d => d.code.startsWith('E_')).map(d => d.message);
            assert.deepEqual(messages.sort(), [...errors].sort(), name);
        }
        await request('shutdown', {});
    } finally {
        server.stdin.end();
        await closed;
    }
}
console.log('cascade counts and primary messages agree between CLI and editor');
