// Each failing source must get the same actionable advice in both clients.
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {writeFileSync} from 'node:fs';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';

const [, , compiler, directory] = process.argv;
function check(name, source, expected, absent, count = 1) {
    const file = resolve(directory, name + '.ab');
    writeFileSync(file, source + '\n');
    const cli = spawnSync(compiler, ['--emit-llvm', file], {encoding: 'utf8'});
    assert.equal(cli.status, 1, name + cli.stderr);
    const input = [
        ['initialize', {workspaceRoots: [resolve(directory)], clientName: 'hints', clientVersion: '1', analysisMode: 'graph-v2'}],
        ['analyze', {roots: [file], fields: ['diagnostics']}], ['shutdown', {}],
    ].map(([method, params], id) => JSON.stringify({schema: 1, id: id+1, method, params})).join('\n') + '\n';
    const editor = spawnSync(compiler, ['analyze', '--stdio'], {input, encoding: 'utf8', maxBuffer: 64 << 20});
    assert.equal(editor.status, 0, editor.stderr);
    const doc = JSON.parse(editor.stdout.split('\n')[1]).result.documents.find(d => d.uri === pathToFileURL(file).href);
    const errors = doc.diagnostics.filter(d => d.code.startsWith('E_'));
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
