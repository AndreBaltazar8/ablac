// A whole editor session with `ablac analyze --stdio` on Windows' paths (tools/test-windows-compiler.sh, under Wine): started as an
// editor does, with no scratch directory given; documents opened under the spellings editors send, edited, closed.
// Usage: node session.mjs PROJECT COMMAND... (PROJECT: the directory main.ab and lib/util.ab are written to, seen as drive Z:)
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import readline from 'node:readline';
import { spawn } from 'node:child_process';

const project = path.resolve(process.argv[2]);
const escaped = project.split('/').map(encodeURIComponent).join('/');
const main = 'import "lib/util.ab"\nfun main: int {\n    val answer = twice(21)\n    answer\n}\n';
const util = 'fun twice(value: int): int = value * 2\n';
fs.mkdirSync(path.join(project, 'lib'), { recursive: true });
fs.writeFileSync(path.join(project, 'main.ab'), main);
fs.writeFileSync(path.join(project, 'lib/util.ab'), util);

const service = spawn(process.argv[3], process.argv.slice(4), { stdio: ['pipe', 'pipe', 'inherit'] });
const ended = new Promise((resolve) => service.on('close', resolve));
const lines = readline.createInterface({ input: service.stdout })[Symbol.asyncIterator]();
let id = 0;
async function rpc(method, params) {
    id += 1;
    service.stdin.write(JSON.stringify({ schema: 1, id, method, params }) + '\n');
    const next = await lines.next();
    assert.ok(!next.done, `${method}: the service ended`);
    const reply = JSON.parse(next.value);
    assert.equal(reply.id, id, `${method}: ${next.value.slice(0, 300)}`);
    return reply;
}
const ok = async (method, params) => {
    const reply = await rpc(method, params);
    assert.ok(reply.error === undefined || reply.error === null, `${method}: ${JSON.stringify(reply.error)}`);
    return reply.result;
};
const codes = (answer) => answer.documents.flatMap((document) => (document.diagnostics ?? []).map((found) => found.code));

await ok('initialize', { workspaceRoots: [`Z:${project.replaceAll('/', '\\')}`], clientName: 'windows', clientVersion: '1', analysisMode: 'graph-v2' });
// Each spelling in turn names the project's own files: the edit replaces the file's text, and nothing is analyzed twice.
const spellings = ['file:///z%3A' + escaped, 'file:///Z%3a' + escaped, 'file:///z:' + escaped, 'file:///Z:' + escaped,
    'file:///z%3A' + escaped.replaceAll('/', '%5C'), 'file:///z:' + escaped.replaceAll('/', '\\')];
let version = 0;
for (const base of spellings) {
    const slash = base.includes('%5C') ? '%5C' : base.includes('\\') ? '\\' : '/';
    const entry = `${base}${slash}main.ab`, library = `${base}${slash}lib${slash}util.ab`;
    version += 1;
    await ok('document/open', { uri: entry, version, text: main });
    await ok('document/open', { uri: library, version, text: util });
    const roots = [`z:${project}/main.ab`];
    const clean = await ok('analyze', { roots });
    assert.deepEqual(codes(clean), [], `${base}: ${JSON.stringify(clean).slice(0, 600)}`);
    for (const uri of [entry, library]) {
        assert.equal(clean.documents.filter((document) => document.uri === uri).length, 1, `${uri} is not in the analysis: ${clean.documents.map((d) => d.uri)}`);
    }
    assert.equal(clean.documents.filter((document) => /(main|util)\.ab$/.test(document.uri)).length, 2, `a file is analyzed twice: ${clean.documents.map((d) => d.uri)}`);
    const offset = main.indexOf('answer = ');
    const hover = await ok('query/hover', { uri: entry, offset, revision: clean.revision });
    assert.equal(hover.value?.type, 'int', `${base}: hover ${JSON.stringify(hover)}`);

    version += 1;
    await ok('document/change', { uri: library, version, text: util.replace('twice', 'thrice') });
    const broken = await ok('analyze', { roots });
    assert.ok(codes(broken).length > 0, `${base}: the edit of lib/util.ab is not seen`);
    const second = await rpc('document/open', { uri: `file:///Z:${escaped}/lib/./util.ab`, version: 1, text: '' });
    assert.equal(second.error?.code, 'duplicate_document_path', `${base}: the same file opened twice: ${JSON.stringify(second)}`);

    version += 1;
    await ok('document/change', { uri: library, version, text: util });
    assert.deepEqual(codes(await ok('analyze', { roots })), [], `${base}: fixed again`);
    await ok('document/close', { uri: library });
    await ok('document/close', { uri: entry });
}
const closed = await ok('analyze', { roots: [`Z:${project}/main.ab`] });
assert.ok(closed.documents.some((document) => document.uri === `file:///Z:${escaped}/main.ab`), `closed: ${closed.documents.map((d) => d.uri)}`);
await ok('shutdown', {});
service.stdin.end();
assert.equal(await ended, 0, 'the service\'s exit status');
console.log('windows editor session: ok');
