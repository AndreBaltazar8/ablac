// Count the same primary errors in the CLI and the editor, including repeated
// missing call targets. Only the receiver depends on the failed binding.
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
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

const server = spawn(compiler, ['analyze', '--stdio'], { stdio: ['pipe', 'pipe', 'inherit'] });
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
    await request('initialize', { workspaceRoots: [dir], clientName: 'cascades', clientVersion: '1', analysisMode: 'graph-v1' });
    for (const [name, source, expected] of cases) {
        const file = dir + '/' + name + '.ab';
        writeFileSync(file, source);
        const cli = spawnSync(compiler, ['--emit-llvm', file], { encoding: 'utf8' });
        assert.equal(cli.status, 1, cli.stderr);
        const errors = cli.stderr.split('\n').filter(line => line.startsWith('error['));
        assert.deepEqual(errors.map(line => line.replace(/^error\[E_SEMANTIC\]: /, '').replace(/@\d+$/, '')).sort(),
            [...expected].sort(), name + '\n' + cli.stderr);
        assert(!cli.stderr.includes('did you mean `lines`'));
        if (expected.includes(ownedError)) {
            assert.match(cli.stderr, /help: .*when \(r\).*move\(r\.value\).*ResourceErr.*else/);
        }
        const { documents } = await request('analyze', { roots: [file] });
        const doc = documents.find(d => d.uri === pathToFileURL(file).href);
        const messages = doc.diagnostics.filter(d => d.code.startsWith('E_')).map(d => d.message);
        assert.deepEqual(messages.sort(), errors.sort(), name);
    }
    await request('shutdown', {});
} finally {
    server.stdin.end();
}
console.log('cascade counts and primary messages agree between CLI and editor');
