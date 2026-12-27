// A broken initializer can feed many conditions and range bounds. Exercise
// the same edits on a warm graph, including a repair and a second failure.
import assert from 'node:assert/strict';
import {spawn, spawnSync} from 'node:child_process';
import {writeFileSync} from 'node:fs';
import {createInterface} from 'node:readline';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';

const [compiler, dir] = process.argv.slice(2);
const file = resolve(dir, 'operand.ab');
const uri = pathToFileURL(file).href;
const qr = `class Matrix(val size: int) {
    fun dark(x: int, y: int): bool = x == y
}
class Result(val matrix: Matrix?)
fun main {
    val result = Result(Matrix(3))
    val matrix = result.
    if (matrix == null) return
    for (y in 0 until matrix.size) {
        for (x in 0 until matrix.size) if (matrix.dark(x, y)) return
    }
}
`;
const digits = 'fun main: int { val n = "42".parseDigits() ?? return 2; if (n < 1 || 99 < n) return 1; 0 }';
const cases = [
    [digits, ['method.unknown:string.parseDigits']],
    ['import "abla/integer"\n' + digits, []],
    [digits.replace('0 }', 'if (true < 2) return 3; 0 }'),
        ['method.unknown:string.parseDigits', 'comparison.type:bool:i64']],
    [digits.replace('n < 1 || 99 < n', 'n < true && true < false'),
        ['method.unknown:string.parseDigits', 'comparison.type:never:bool', 'comparison.type:bool:bool']],
    ['import "abla/process/exit"\nfun stop(): never = panic("stop")\nfun main { missing(); val n = stop(); if (n < 1) return }',
        ['call.target:missing', 'comparison.type:never:i64']],
    [qr, ['expected token \`identifier\`']],
    [qr.replace('result.\n', 'result.matrix\n'), []],
    ['fun main { val m = missing(); for (x in m until 3) {}; if (m) return; while (m) break }', ['call.target:missing']],
    ['fun main { if (missing()) return; while (typo()) break; for (x in 0 until wrong()) {} }',
        ['call.target:missing', 'call.target:typo', 'call.target:wrong']],
    ['fun main { val m = missing(); if (m.dark(typo)) return }', ['call.target:missing', 'identifier:typo']],
    ['fun main { val m = missing(); for (x in "bad" until m.size) {} }', ['call.target:missing', 'range.bound-type']],
    ['fun main { val m = missing(); for (x in m.size until true) {} }', ['call.target:missing', 'range.bound-type']],
    ['fun main { if (1) return; while (3) break; for (x in 0 until "bad") {} }',
        ['if.condition', 'while.condition', 'range.bound-type']],
    ['fun main { val m = missing(); if (1) return; while (3) break }',
        ['call.target:missing', 'if.condition', 'while.condition']],
    [qr, ['expected token \`identifier\`']],
];
const child = spawn(compiler, ['analyze', '--stdio'], {stdio: ['pipe', 'pipe', 'inherit']});
const replies = createInterface({input: child.stdout})[Symbol.asyncIterator]();
let id = 0;
async function request(method, params) {
    child.stdin.write(JSON.stringify({schema: 1, id: ++id, method, params}) + '\n');
    const reply = JSON.parse((await replies.next()).value);
    assert.equal(reply.id, id);
    assert(!reply.error, JSON.stringify(reply.error));
    return reply.result;
}

try {
    await request('initialize', {workspaceRoots: [resolve(dir)], clientName: 'operands', clientVersion: '1', analysisMode: 'graph-v2'});
    for (const [source, expected] of cases) {
        writeFileSync(file, source);
        const cli = spawnSync(compiler, ['--emit-llvm', file], {stdio: ['ignore', 'ignore', 'pipe'], encoding: 'utf8'});
        assert.equal(cli.status, expected.length ? 1 : 0, cli.stderr);
        assert.equal(cli.stderr.match(/^error\[/gm)?.length ?? 0, expected.length, cli.stderr);
        const {documents} = await request('analyze', {roots: [file], fields: ['diagnostics']});
        const errors = documents.find(d => d.uri === uri).diagnostics.filter(d => d.code.startsWith('E_'));
        assert.equal(errors.length, expected.length, JSON.stringify(errors));
        if (source === qr) {
            const start = qr.indexOf('\n', qr.indexOf('result.'));
            assert.equal(errors[0].code, 'E_PARSE_EXPECTED_TOKEN');
            assert.deepEqual(errors[0].range, {start, end: start + 1});
            assert(cli.stderr.includes(`source[parser]:${file}:${start}:${start + 1}`), cli.stderr);
        }
        for (const [i, code] of expected.entries()) {
            assert(cli.stderr.includes(code), cli.stderr);
            assert(errors[i].message.includes(code), JSON.stringify(errors));
        }
    }
    await request('shutdown', {});
} finally {
    child.stdin.end();
}
console.log('failed operands: independent range and condition errors preserved');
