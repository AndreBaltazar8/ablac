// A file saved in a one-byte encoding (an accent in a comment is enough) must not stop the editor service or reach a
// client without text, and a long comment is cut before a character, not inside one.
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {writeFileSync} from 'node:fs';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';

const [, , compiler, directory] = process.argv;
const latin1 = text => Buffer.from(text, 'latin1');
const helper = 'fun helper(a: int): int = a\n';

function analyze(name, library) {
    const file = resolve(directory, `${name}.ab`), main = resolve(directory, `${name}-main.ab`);
    writeFileSync(file, library);
    const source = `import "./${name}.ab"\nfun main: int = helper(0)\n`;
    writeFileSync(main, source);
    const uri = pathToFileURL(file).href;
    let answer;
    for (const fields of [undefined, ['diagnostics', 'symbols']]) {
        const input = [
            ['initialize', {workspaceRoots: [resolve(directory)], clientName: 'utf8', clientVersion: '1', analysisMode: 'graph-v2'}],
            ['analyze', {roots: [main], ...fields && {fields}}],
            ['query/hover', {uri: pathToFileURL(main).href, offset: source.indexOf('helper(') + 2}],
            ['query/document', {uri}], ['shutdown', {}],
        ].map(([method, params], id) => JSON.stringify({schema: 1, id: id + 1, method, params})).join('\n') + '\n';
        const run = spawnSync(compiler, ['analyze', '--stdio'], {input, encoding: 'utf8', maxBuffer: 64 << 20});
        assert.equal(run.status, 0, `${name}: ${run.stderr}`);
        const replies = run.stdout.trimEnd().split('\n').map(line => JSON.parse(line));
        assert.equal(replies.length, 5, name);
        for (const reply of replies) assert.ok(!reply.error, `${name}: ${JSON.stringify(reply.error)}`);
        const document = replies[1].result.documents.find(d => d.uri === uri);
        // The same length, so that every offset in the answer still names its place.
        assert.equal(Buffer.byteLength(document.text), Buffer.byteLength(library), name);
        (function noNull(value, path) {
            assert.notEqual(value, null, `${name}: null at ${path}`);
            if (typeof value === 'object') for (const key in value) noNull(value[key], `${path}.${key}`);
        })(document.symbols, 'symbols');
        answer = document;
    }
    return answer;
}

const symbol = (document, name) => document.symbols.find(s => s.name === name);
assert.equal(symbol(analyze('utf8-doc', latin1(`/// Pre\xe7o\n${helper}`)), 'helper').documentation, 'Pre?o');
const later = analyze('utf8-later', latin1(`/// Fine\n${helper}// caf\xe9\n`));
assert.equal(symbol(later, 'helper').documentation, 'Fine');
assert.equal(later.text, `/// Fine\n${helper}// caf?\n`);
const parameter = symbol(analyze('utf8-parameter', latin1(`class C(\n    /// \xe9\n    val a: int)\n${helper}`)), 'C');
assert.equal(parameter.parameters[0].documentation, '?');
assert.ok(parameter.signature.includes('/// ?'), parameter.signature);
const literal = analyze('utf8-literal', latin1('fun helper(a: int, s: string = "\xe9"): int = a\n'));
assert.equal(symbol(literal, 'helper').parameters[1].label, 's: string = "?"');
assert.deepEqual([...new Set(literal.diagnostics.map(d => d.code))], ['E_PARSE_INVALID_UTF8']);
const cut = symbol(analyze('utf8-cut', Buffer.from(`/// ${'a'.repeat(4095)}\u00e9 tail\n${helper}`)), 'helper');
assert.equal(cut.documentation, 'a'.repeat(4095));
