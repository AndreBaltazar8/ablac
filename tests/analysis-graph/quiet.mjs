// Edits that change no token (a comment, a blank line, spacing) keep the earlier check with its places moved; an edit that changes one, and any
// edit of a file with compile-time code or a `$name` literal, is checked in full. ABLA_ANALYSIS_CHECK=1 compares every answer with a cold one,
// and hover must give the doc comment of the new text. Usage: node quiet.mjs <compiler> <directory>
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { createInterface } from 'node:readline';
import { pathToFileURL } from 'node:url';

const compiler = path.resolve(process.argv[2]);
const root = path.resolve(process.argv[3]);
fs.rmSync(root, { recursive: true, force: true });
fs.mkdirSync(root, { recursive: true });

const base = `import "dep.ab"

/** Doubles it. */
fun twice(value: int): int = value * 2

// The name of a thing.
fun label(value: string?): string {
    val text = value ?? "none // not a comment"
    val more = "a\${twice(
        3
    )}b"
    return text +
        more
}

interface Shape { fun area(): int }
class Square(val side: int) : Shape {
    fun area(): int = this.side * this.side
}

fun main: int {
    val s = Square(3)
    val m = """
    // raw text
    """
    if (label(null).size > s.area()) { return answer() }
    else { return m.size }
}
`;

class Session {
    constructor(file) {
        this.uri = pathToFileURL(file).href;
        this.version = 0;
        this.id = 0;
        this.errors = '';
        this.process = spawn(compiler, ['analyze', '--stdio'], {
            stdio: ['pipe', 'pipe', 'pipe'],
            env: { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1', ABLA_ANALYSIS_CHECK: '1' },
        });
        this.process.stderr.on('data', (chunk) => { this.errors += chunk; });
        this.exit = new Promise((resolve) => this.process.on('close', resolve));
        this.lines = createInterface({ input: this.process.stdout })[Symbol.asyncIterator]();
    }
    async rpc(method, params) {
        this.process.stdin.write(JSON.stringify({ schema: 1, id: ++this.id, method, params }) + '\n');
        const next = await this.lines.next();
        assert.ok(!next.done, `${method}: the service ended\n${this.errors.slice(-2000)}`);
        return JSON.parse(next.value);
    }
    /** Analyses `text` as the entry, and says whether the earlier check was kept. */
    async set(text, name) {
        const seen = this.errors.length;
        this.version += 1;
        const changed = await this.rpc(this.version === 1 ? 'document/open' : 'document/change', { uri: this.uri, version: this.version, text });
        assert.ok(!('error' in changed), `${name}: ${JSON.stringify(changed.error)}`);
        const answer = await this.rpc('analyze', {});
        assert.ok(answer.result?.documents, `${name}: ${JSON.stringify(answer).slice(0, 300)}`);
        this.revision = answer.result.revision;
        // The trace is written before the answer, on another pipe.
        for (let tries = 0; tries < 200 && !/abla-analysis-check /.test(this.errors.slice(seen)); tries++) await new Promise((resolve) => setTimeout(resolve, 10));
        const log = this.errors.slice(seen);
        assert.match(log, /abla-analysis-check ok/, `${name}: the answer is not a cold analysis's\n${log.slice(-1500)}`);
        assert.doesNotMatch(log, /DIFFERENT|FAILED/, name);
        return { kept: log.includes('typing replayed a type-inert'), answer: answer.result, log };
    }
    async documentation(text, name) {
        const at = text.indexOf(`fun ${name}`) + 4;
        const hover = await this.rpc('query/hover', { uri: this.uri, offset: Buffer.byteLength(text.slice(0, at)), revision: this.revision });
        assert.ok(!('error' in hover), JSON.stringify(hover.error));
        const found = JSON.stringify(hover.result).match(/"documentation":("(?:[^"\\]|\\.)*")/);
        return found ? JSON.parse(found[1]) : undefined;
    }
    async close() {
        await this.rpc('shutdown', {});
        this.process.stdin.end();
        assert.equal(await this.exit, 0);
    }
}

const swap = (text, from, to) => {
    assert.equal(text.split(from).length, 2, `one place to edit: ${from}`);
    return text.split(from).join(to);
};
const edit = (from, to) => swap(base, from, to);

const doubles = 'Doubles it.';
const names = 'The name of a thing.';
// name, text, the documentation hover gives for `twice` and for `label`
const kept = [
    ['a comment before the first token', '// top\n' + base, doubles, names],
    ['blank lines at the top', '\n\n' + base, doubles, names],
    ['spaces and a comment at the top', '   \n\n// a\n\n' + base, doubles, names],
    ['a comment between the import and the code', edit('import "dep.ab"\n', 'import "dep.ab"\n// why\n'), doubles, names],
    ['a comment after the last token', base + '// end\n', doubles, names],
    ['a comment at the end without a line break', base + '// end', doubles, names],
    ['no line break at the end', base.slice(0, -1), doubles, names],
    ['a doc comment changed', edit(doubles, 'Twice the value.'), 'Twice the value.', names],
    ['a doc comment changed to one as long', edit(doubles, 'Doubles me.'), 'Doubles me.', names],
    ['a doc comment removed', edit('/** Doubles it. */\n', ''), undefined, names],
    ['a doc comment detached by a blank line', edit('/** Doubles it. */\n', '/** Doubles it. */\n\n'), undefined, names],
    ['a line doc comment changed', edit(names, 'Le café 😀 nommé.'), doubles, 'Le café 😀 nommé.'],
    ['a comment inside an expression', edit('return text +\n', 'return text + // the rest\n'), doubles, names],
    ['a comment line inside an expression', edit('return text +\n', 'return text +\n        // the rest\n'), doubles, names],
    ['a block comment inside an expression', edit('value * 2', 'value /* by */ * 2'), doubles, names],
    ['a comment inside an interpolation', edit('        3\n', '        3 // three\n'), doubles, names],
    ['a tab for spaces', edit('    val s =', '\tval s ='), doubles, names],
    ['trailing spaces', edit('val s = Square(3)', 'val s = Square(3)   '), doubles, names],
    ['one CRLF line', edit('val s = Square(3)\n', 'val s = Square(3)\r\n'), doubles, names],
    ['a blank line before else', edit('}\n    else', '}\n\n    else'), doubles, names],
];
const full = [
    ['every line CRLF', base.replaceAll('\n', '\r\n')],
    ['text after // in a string', edit('none // not a comment', 'none // still not')],
    ['text after // in a raw string', edit('// raw text', '// raw words')],
    ['a space in a string', edit('"none //', '"none  //')],
    ['a line break where there was none', edit('val s = Square(3)', 'val s =\n        Square(3)')],
    ['two lines joined', edit('fun area(): int = this.side * this.side\n}', 'fun area(): int = this.side * this.side }')],
    ['a name split', edit('val more', 'v al more')],
    ['a statement commented out', edit('    val s = Square(3)\n', '    // val s = Square(3)\n')],
    ['a comment left open', edit('value * 2', 'value /* * 2')],
];

fs.writeFileSync(path.join(root, 'dep.ab'), 'fun answer(): int = 42\n');
fs.writeFileSync(path.join(root, 'main.ab'), base);
const session = new Session(path.join(root, 'main.ab'));
await session.rpc('initialize', { workspaceRoots: [root], clientName: 'quiet', clientVersion: '1', analysisMode: 'graph-v2', unusedImports: true });
await session.set(base, 'the start');
for (const [name, text, twice, label] of kept) {
    // There and back: the edit and its undoing.
    for (const [step, now, first, second] of [[name, text, twice, label], [`${name}, undone`, base, doubles, names]]) {
        const { kept: same, log } = await session.set(now, step);
        assert.ok(same, `${step}: checked in full\n${log}`);
        assert.equal(await session.documentation(now, 'twice'), first, step);
        assert.equal(await session.documentation(now, 'label'), second, step);
    }
}
for (const [name, text] of full) {
    assert.ok(!(await session.set(text, name)).kept, `${name}: the earlier check was kept`);
    await session.set(base, `${name}, undone`);
}
await session.close();

// A binding of an integer, an integer result and a comment in a method keep the check as they do in a function. Not in a generic class or
// method, a method with an inferred result, or a block inside the body.
const classes = `class Meter(val start: int) {
    fun read(): int {
        val low = start + 1
        low * 2
    }
    fun limit(): int {
        val low = start
        100
    }
    fun guess() {
        val first = start
        val second = first
    }
    fun <T> pick(item: T): T {
        val spare = start
        item
    }
    fun nested(): int {
        if (start > 3) {
            val deep = start
            return deep
        }
        start
    }
}
class Box<T>(val item: T) {
    fun size(): int {
        val one = 1
        one
    }
}
fun main: int = Meter(20).read() + Meter(1).limit() + Meter(2).pick(3) + Meter(4).nested() + Box("a").size()
`;
const methodEdits = [
    ['an integer binding in a method', '        val low = start + 1\n', '        val low = start + 1\n        val fresh = 7\n', true],
    ['an integer binding first in a method', 'fun read(): int {\n', 'fun read(): int {\n        val fresh = 7\n', true],
    ['a method\'s integer result', '        100\n', '        2500\n', true],
    ['an integer binding in a method with an inferred result', '        val first = start\n', '        val first = start\n        val fresh = 7\n', false],
    ['an integer binding in a generic method', '        val spare = start\n', '        val spare = start\n        val fresh = 7\n', false],
    ['an integer binding in a method of a generic class', '        val one = 1\n', '        val one = 1\n        val fresh = 7\n', false],
    ['an integer binding in a block inside a method', '            val deep = start\n', '            val deep = start\n            val fresh = 7\n', false],
    ['a binding used after it', '        val low = start + 1\n        low * 2\n', '        val low = start + 1\n        val fresh = 7\n        fresh * 2\n', false],
];
const classFile = path.join(root, 'classes.ab');
fs.writeFileSync(classFile, classes);
const methods = new Session(classFile);
await methods.rpc('initialize', { workspaceRoots: [root], clientName: 'quiet', clientVersion: '1', analysisMode: 'graph-v2' });
await methods.rpc('analyze', { roots: [classFile] });
for (const [name, from, to, keeps] of methodEdits) {
    const before = await methods.set(classes, `${name}, before`);
    assert.ok(before.answer.complete && !before.answer.documents.some((d) => d.diagnostics.some((x) => x.code.startsWith('E_'))), `${name}: the program has errors`);
    const now = swap(classes, from, to);
    const edited = await methods.set(now, name);
    assert.equal(edited.kept, keeps, `${name}: ${keeps ? 'checked again' : 'the earlier check was kept'}\n${edited.log}`);
    // Changing the number afterwards: only where the binding is the body's first statement.
    if (keeps && now.includes('{\n        val fresh = 7')) {
        const changed = await methods.set(now.replace('fresh = 7', 'fresh = 12'), `${name}, changed`);
        assert.ok(changed.kept, `${name}, changed: checked again\n${changed.log}`);
    }
}
await methods.close();

// A file that a parser of its own or a compile-time run reads: always in full, though the edited comment is outside that code.
const readers = {
    json: 'import "abla/json"\n\n// Note.\nfun main: int = ($json { "a": 1 }).getInt("a")\n',
    site: 'fun three(): int = 3\n\n// Note.\nfun main: int = #three()\n',
    compile: 'compile fun three(): int = 3\n\n// Note.\nfun main: int = 3\n',
};
for (const [name, text] of Object.entries(readers)) {
    const file = path.join(root, `${name}.ab`);
    fs.writeFileSync(file, text);
    const reader = new Session(file);
    await reader.rpc('initialize', { workspaceRoots: [root], clientName: 'quiet', clientVersion: '1', analysisMode: 'graph-v2' });
    await reader.rpc('analyze', { roots: [file] });
    await reader.set(text, name);
    assert.ok(!(await reader.set(swap(text, 'Note.', 'Another note.'), name)).kept, `${name}: the earlier check was kept`);
    await reader.close();
}
console.log(`analysis quiet: ${kept.length} edits and their undoing keep the check, ${full.length + Object.keys(readers).length} do not; ${methodEdits.length} edits in methods`);
