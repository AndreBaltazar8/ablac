// Protocol-only fixtures for `ablac analyze --stdio`. Run against a built compiler; never
// executes a package's or the user's compile-time code (the standard library's subparsers are expanded). Usage: node session.mjs COMPILER
import assert from 'node:assert/strict';
import { isDeepStrictEqual } from 'node:util';
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import readline from 'node:readline';
import { fileURLToPath, pathToFileURL } from 'node:url';

// Absolute, not resolved: build/ablac is a symlink to a launcher that finds its payload
// beside the name it was run as.
const compiler = path.resolve(process.argv[2]);
const root = path.resolve('build/analysis-graph');
fs.mkdirSync(root, { recursive: true });
const uri = (file) => pathToFileURL(file).href;
const bytes = (text) => Buffer.byteLength(text);

// Keep mismatch reporting bounded to a short excerpt of each side at the first difference (assert.deepEqual of
// two large replies made node build a diff of both: it ran to 112 GB when a replay and a full typing disagreed).
function stable(value) {
    if (Array.isArray(value)) return '[' + value.map(stable).join(',') + ']';
    if (value !== null && typeof value === 'object') {
        return '{' + Object.keys(value).sort().filter((key) => value[key] !== undefined).map((key) => JSON.stringify(key) + ':' + stable(value[key])).join(',') + '}';
    }
    return JSON.stringify(value) ?? 'undefined';
}
function firstDifference(left, right, where, depth = 0) {
    if (depth > 40 || left === right) return null;
    const objects = left !== null && right !== null && typeof left === 'object' && typeof right === 'object' && Array.isArray(left) === Array.isArray(right);
    if (!objects) return stable(left) === stable(right) ? null : { where, left, right };
    const keys = [...new Set([...Object.keys(left), ...Object.keys(right)])].sort();
    for (const key of keys) {
        const found = firstDifference(left[key], right[key], where + '.' + key, depth + 1);
        if (found !== null) return found;
    }
    return null;
}
function sameReply(actual, expected, message = 'replies differ') {
    // Matching snapshots can contain thousands of symbols. Compare the parsed
    // trees directly before sorting keys and rebuilding both strings. Keep the
    // original normalization and bounded diff for every non-exact match.
    if (isDeepStrictEqual(actual, expected) || stable(actual) === stable(expected)) return;
    const found = firstDifference(actual, expected, '') ?? { where: '', left: actual, right: expected };
    const excerpt = (value) => (stable(value) ?? '').slice(0, 300);
    assert.fail(`${message}: at ${found.where || '(root)'}: actual ${excerpt(found.left)} / expected ${excerpt(found.right)}`);
}

class Session {
    constructor(project, { mode = 'graph-v1', initialize = true, env = process.env, log = 'service.stderr', unusedImports = false, redundantAnnotations = false } = {}) {
        this.id = 0;
        this.project = project;
        this.mode = mode;
        this.initialize = initialize;
        this.unusedImports = unusedImports;
        this.redundantAnnotations = redundantAnnotations;
        this.env = env;
        this.log = path.join(project, log);
    }
    async start() {
        const stderr = fs.openSync(this.log, 'w');
        this.process = spawn(compiler, ['analyze', '--stdio'], { stdio: ['pipe', 'pipe', stderr], env: this.env });
        fs.closeSync(stderr);
        this.exit = new Promise((resolve) => this.process.on('close', resolve));
        this.lines = readline.createInterface({ input: this.process.stdout })[Symbol.asyncIterator]();
        if (!this.initialize) return this;
        const params = { workspaceRoots: [this.project], clientName: 'graph-fixture', clientVersion: '1', analysisMode: this.mode, unusedImports: this.unusedImports };
        if (this.redundantAnnotations) params.redundantAnnotations = true;
        const init = (await this.rpc('initialize', params)).result;
        assert.equal(init.protocolVersion, 1);
        assert.ok(init.capabilities.includes('module-graph-analysis-v1'));
        assert.equal(init.capabilities.includes('stable-declaration-ids-v1'), this.mode === 'graph-v2');
        this.initialized = init;
        return this;
    }
    async rpc(method, params) {
        this.id += 1;
        this.process.stdin.write(JSON.stringify({ schema: 1, id: this.id, method, params }) + '\n');
        const next = await this.lines.next();
        assert.ok(!next.done, next.done ? `${method}: the service ended: ${fs.readFileSync(this.log, 'utf8')}` : undefined);
        const result = JSON.parse(next.value);
        assert.equal(result.schema, 1);
        assert.equal(result.id, this.id);
        return result;
    }
    async analyze() {
        const result = (await this.rpc('analyze', {})).result;
        assert.equal(typeof result.revision, 'string');
        assert.equal(result.analysisMode, this.mode);
        for (const document of result.documents) {
            for (const key of ['uri', 'version', 'text', 'symbols', 'occurrences', 'diagnostics']) assert.ok(key in document, key);
            for (const symbol of document.symbols) {
                for (const key of ['id', 'name', 'kind', 'uri', 'range', 'selectionRange', 'detail', 'topLevel']) assert.ok(key in symbol, key);
            }
        }
        return result;
    }
    async close() {
        await this.rpc('shutdown', {});
        this.process.stdin.end();
        assert.equal(await this.exit, 0);
    }
}

const start = (project, options) => new Session(project, options).start();

function fixture(name, files, manifest = 'name = "analysis-fixture"\nentry = "main.ab"\n') {
    const directory = path.join(root, name);
    fs.mkdirSync(directory, { recursive: true });
    fs.writeFileSync(path.join(directory, 'abla.toml'), manifest);
    for (const [file, text] of Object.entries(files)) {
        const target = path.join(directory, file);
        fs.mkdirSync(path.dirname(target), { recursive: true });
        fs.writeFileSync(target, text);
    }
    return directory;
}

const doc = (snapshot, file) => snapshot.documents.find((d) => d.uri === uri(file));
const errors = (snapshot) => snapshot.documents.flatMap((d) => d.diagnostics.map((v) => [d.uri, v.code, v.message]));
const occurrence = (d, name) => d.occurrences.filter((o) => o.name === name);
const noErrors = (snapshot) => assert.deepEqual(errors(snapshot), []);
const code = (response) => response.error.code;

async function simple() {
    const p = fixture('simple', { 'main.ab': '// café 😀\nimport "dep.ab"\nfun main: int = answer()\n', 'dep.ab': 'fun answer: int = 42\n' });
    const s = await start(p);
    const a = await s.analyze();
    noErrors(a);
    const main = doc(a, path.join(p, 'main.ab'));
    const dep = doc(a, path.join(p, 'dep.ab'));
    const target = dep.symbols.find((x) => x.name === 'answer');
    assert.equal(occurrence(main, 'answer')[0].declarationId, target.id);
    assert.ok(occurrence(main, 'answer')[0].type);
    const before = fs.readFileSync(path.join(p, 'dep.ab'));
    const opened = await s.rpc('document/open', { uri: uri(path.join(p, 'dep.ab')), version: 1, text: 'fun answer: string = "x"\n' });
    assert.ok(!('error' in opened));
    const b = await s.analyze();
    assert.ok(errors(b).length > 0, 'cross-file inferred type change was not diagnosed');
    assert.equal(doc(b, path.join(p, 'dep.ab')).version, 1);
    const stale = await s.rpc('document/change', { uri: uri(path.join(p, 'dep.ab')), version: 0, text: '' });
    assert.equal(code(stale), 'stale_document');
    await s.rpc('document/close', { uri: uri(path.join(p, 'dep.ab')) });
    noErrors(await s.analyze());
    assert.ok(fs.readFileSync(path.join(p, 'dep.ab')).equals(before));
    await s.close();
}

async function aliasPrivate() {
    const p = fixture('private', {
        'main.ab': 'import "a.ab" as a\nimport "b.ab" as b\nfun main: int = a.run() + b.run()\n',
        'a.ab': 'private fun hidden: int = 1\nfun run: int = hidden()\n',
        'b.ab': 'private fun hidden: int = 2\nfun run: int = hidden()\n',
    });
    const s = await start(p);
    const a = await s.analyze();
    noErrors(a);
    for (const module of ['a.ab', 'b.ab']) {
        const d = doc(a, path.join(p, module));
        const symbol = d.symbols.find((x) => x.name === 'hidden');
        const refs = occurrence(d, 'hidden');
        assert.equal(refs.length, 2);
        assert.ok(refs.every((x) => x.declarationId === symbol.id), module);
    }
    await s.close();
}

async function genericFields() {
    const p = fixture('generic-fields', { 'main.ab': 'class Box<T>(val item: T) { fun get(): T = item }\nfun <T> identity(value: T): T = value\nfun main: int {\n    val box = Box<int>(identity(42))\n    box.get()\n}\n' });
    const s = await start(p);
    const a = await s.analyze();
    noErrors(a);
    const d = doc(a, path.join(p, 'main.ab'));
    for (const name of ['identity', 'get', 'item']) {
        const refs = occurrence(d, name);
        assert.ok(refs.length >= 2, name);
        assert.ok(refs[refs.length - 1].declarationId, name);
    }
    await s.close();
}

async function noEval() {
    const sentinel = path.join(root, 'forbidden');
    fs.rmSync(sentinel, { force: true });
    const p = fixture('no-eval', { 'main.ab': `import "abla/compiler"\n#compilerGrant("filesystem.write")\nval wrote = #compilerWriteFile(${JSON.stringify(sentinel)}, "bad")\nfun main: int = 0\n` },
        'name = "no-eval"\nentry = "main.ab"\ncompileCapabilities = ["filesystem.write"]\n');
    const s = await start(p);
    const a = await s.analyze();
    assert.ok(!fs.existsSync(sentinel));
    assert.ok(a.pending && !a.complete);
    noErrors(a);
    const v = (await s.rpc('refactor/validate', { baseRevision: a.revision, edits: [], invariants: ['no-new-errors'] })).result;
    assert.equal(v.valid, false);
    assert.ok(v.reason.includes('incomplete'));
    await s.close();
}

async function strict() {
    const p = fixture('strict', { 'main.ab': 'import "a.ab"\nfun main: int = secret()\n', 'a.ab': 'import "b.ab"\nfun exposed: int = 1\n', 'b.ab': 'fun secret: int = 42\n' },
        'name = "strict"\nentry = "main.ab"\nvisibility = "imports"\n');
    const s = await start(p);
    const a = await s.analyze();
    assert.ok(errors(a).some((e) => e[1].includes('IMPORT') || e[1].includes('NAME')), JSON.stringify(errors(a)));
    await s.close();
}

async function symlinks() {
    const p = fixture('symlink', {
        'main.ab': 'import "app/server/main.ab"\nfun main: int = picked()\n',
        'real/app/server/main.ab': 'import "../../lib/lib.ab"\nfun picked: int = fromLexical()\n',
        'lib/lib.ab': 'fun fromLexical: int = 42\n',
        'real/lib/lib.ab': 'fun wrong: string = "wrong"\n',
    });
    const link = path.join(p, 'app/server');
    fs.mkdirSync(path.dirname(link), { recursive: true });
    if (!fs.existsSync(link)) fs.symlinkSync(path.join(p, 'real/app/server'), link, 'dir');
    const s = await start(p);
    const a = await s.analyze();
    noErrors(a);
    assert.ok(a.documents.some((d) => d.uri === uri(path.join(p, 'lib/lib.ab'))));
    await s.close();
}

async function negativeProtocol() {
    const p = fixture('bad-protocol', { 'main.ab': 'fun main: int = 0\n' });
    const s = await start(p);
    assert.equal(code(await s.rpc('document/open', { uri: 'https://invalid/main.ab', version: 1, text: 'fun main: int = 1\n' })), 'invalid_params');
    assert.equal(code(await s.rpc('initialize', { analysisMode: 'graph-v1' })), 'already_initialized');
    const r = (await s.rpc('analyze', { roots: [path.join(p, 'main.ab'), path.join(p, 'other.ab')] })).result;
    assert.ok(!r.complete && r.issues.length > 0);
    await s.close();
    // The legacy mode (an initialize without analysisMode) is gone (#832): refused, and so is anything before an
    // accepted initialize.
    const bare = await start(p, { initialize: false });
    const params = { workspaceRoots: [p], clientName: 'graph-fixture', clientVersion: '1' };
    assert.equal(code(await bare.rpc('initialize', params)), 'unsupported_analysis_mode');
    assert.equal(code(await bare.rpc('analyze', {})), 'not_initialized');
    assert.ok((await bare.rpc('initialize', { ...params, analysisMode: 'graph-v1' })).result.capabilities.includes('module-graph-analysis-v1'));
    await bare.close();
}

// An import outside the entry project resolves against the copy beside the
// importer. Both locks can be valid, yet disagree about that same package.
async function nestedPackageLocks() {
    const dir = fs.mkdtempSync(path.join(root, 'nested-locks-'));
    const repo = path.join(dir, 'upstream');
    const app = path.join(dir, 'app project');
    const tests = path.join(app, 'tests');
    const api = path.join(app, 'api.ab');
    const main = path.join(tests, 'main.ab');
    const copy = path.join(app, '.abla/packages/leaf');
    const lock = path.join(app, 'abla.lock');
    const rootLock = path.join(tests, 'abla.lock');
    const env = { ...process.env, ABLA_PACKAGE_CACHE: path.join(dir, 'cache') };
    const run = (cmd, ...args) => {
        const r = spawnSync(cmd, args, { env, encoding: 'utf8', timeout: 30000 });
        assert.equal(r.status, 0, r.error?.message ?? r.stderr);
    };
    const git = (...args) => run('git', '-C', repo, ...args);
    const update = project => run(compiler, 'package', 'update', '--project', project);
    const install = project => run(compiler, 'package', 'install', '--offline', '--project', project);
    const revision = value => {
        fs.writeFileSync(path.join(repo, 'leaf.ab'), `fun leafValue(): int = ${value}\n`);
        git('add', '--', 'leaf.ab', 'abla.toml');
        git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', 'Fixture change');
    };
    let clause = `import gitImportSource("leaf", "${repo}", "branch", "main")`;
    const check = async (fields, hint = true) => {
        const code = fields === 'missing' ? 'E_PACKAGE_IMPORT' : 'E_PACKAGE_LOCK_DISAGREEMENT';
        const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', main], { env, encoding: 'utf8', timeout: 30000, stdio: ['ignore', 'ignore', 'pipe'] });
        assert.equal(cli.status, fields ? 1 : 0, cli.stderr);
        const lines = cli.stderr.trim().split('\n');
        if (fields) {
            assert.equal(lines.filter(l => l.startsWith('error[')).length, 1, cli.stderr);
            assert.ok(lines[0].startsWith(`error[${code}]`), cli.stderr);
            assert.ok(lines.includes(`source[import]:${api}:0:${bytes(clause)}`), cli.stderr);
            assert.ok(!cli.stderr.includes(repo), cli.stderr);
            if (fields !== 'missing') {
                for (const part of ['`leaf`', rootLock, lock, `(${fields})`]) assert.ok(lines[0].includes(part), cli.stderr);
                assert.equal(cli.stderr.includes('package update'), hint, cli.stderr);
                if (hint) for (const project of [tests, app]) assert.ok(cli.stderr.includes(`ablac package update --project '${project}'`), cli.stderr);
            }
        }
        for (const mode of ['graph-v1', 'graph-v2']) {
            const s = await start(tests, { mode, env });
            try {
                const a = await s.analyze();
                assert.equal(a.complete, !fields, JSON.stringify(errors(a)));
                const ds = a.documents.flatMap(d => d.diagnostics.filter(x => x.code.startsWith('E_')));
                if (!fields) { assert.deepEqual(ds, []); continue; }
                assert.equal(ds.length, 1, JSON.stringify(ds));
                assert.equal(ds[0].code, code);
                assert.equal(ds[0].message, lines[0]);
                assert.deepEqual(ds[0].range, { start: 0, end: bytes(clause) });
                assert.ok(doc(a, api).diagnostics.includes(ds[0]));
                assert.deepEqual(ds[0].help ?? [], lines.filter(l => l.startsWith('help: ')).map(l => l.slice(6)));
            } finally { await s.close(); }
        }
    };
    try {
        fs.mkdirSync(repo);
        fs.mkdirSync(tests, { recursive: true });
        git('init', '-q', '-b', 'main');
        for (const [folder, name, entry] of [[repo, 'leaf', 'leaf.ab'], [app, 'app', 'api.ab'], [tests, 'tests', 'main.ab']]) {
            fs.writeFileSync(path.join(folder, 'abla.toml'), `name = "${name}"\nentry = "${entry}"\n`);
        }
        fs.writeFileSync(api, clause + '\nfun api(): int = leafValue()\n');
        fs.writeFileSync(main, 'import "../api.ab"\nfun main: int = api()\n');
        revision(1);
        update(app);
        const first = fs.readFileSync(lock, 'utf8');
        revision(2);
        update(tests);
        const both = 'revision, digest';
        await check(both);
        install(tests);
        await check(both);
        update(tests);
        await check(both);
        install(app);
        await check(both);
        run(compiler, 'package', 'vendor', '--project', app);
        const saved = path.join(dir, 'saved');
        fs.renameSync(copy, saved);
        await check(both);
        fs.renameSync(path.join(app, 'vendor'), path.join(dir, 'vendor'));
        fs.renameSync(saved, copy);
        for (const marker of ['revision', 'digest', 'source-url']) {
            const file = path.join(copy, marker);
            fs.renameSync(file, saved);
            await check('missing');
            fs.renameSync(saved, file);
        }
        update(app);
        await check(null);
        // Both locks name one revision and digest: the root project's own checked copy serves the nested one too.
        fs.unlinkSync(path.join(copy, 'digest'));
        await check(null);
        install(app);
        await check(null);
        const second = fs.readFileSync(lock, 'utf8');
        revision(1); // Same content as the first commit at a different revision.
        update(tests);
        fs.writeFileSync(lock, first);
        install(app);
        await check('revision');
        fs.copyFileSync(rootLock, lock);
        install(app);
        await check(null);
        // Only the importing project's digest differs. Moving the branch
        // is not a remedy for different digests at the same revision.
        const digest = second.match(/^digest = "(.*)"$/m)[1];
        fs.writeFileSync(lock, fs.readFileSync(lock, 'utf8').replace(/^digest = .*$/m, `digest = "${digest}"`));
        fs.writeFileSync(path.join(copy, 'digest'), digest);
        await check('digest', false);
        const aligned = fs.readFileSync(rootLock, 'utf8');
        fs.writeFileSync(lock, aligned.replaceAll(repo, repo + '-other'));
        const marker = field => path.join(copy, field);
        fs.writeFileSync(marker('digest'), aligned.match(/^digest = "(.*)"$/m)[1]);
        fs.writeFileSync(marker('source-url'), repo + '-other');
        await check('source', false);
        fs.writeFileSync(lock, second.replace('selector = "main"', 'selector = "other"'));
        install(app);
        await check(both, false);
        fs.writeFileSync(lock, second);
        update(app);
        fs.writeFileSync(rootLock, second);
        install(tests);
        await check(both); // Now only the tests project needs updating.
        update(app);
        await check(both);
        update(tests);
        await check(null);
        // Even identical tag selectors must never prompt an update.
        clause = clause.replace('"branch"', '"tag"');
        fs.writeFileSync(api, clause + '\nfun api(): int = leafValue()\n');
        const tag = text => text.replace('selector-kind = "branch"', 'selector-kind = "tag"');
        fs.writeFileSync(rootLock, tag(fs.readFileSync(rootLock, 'utf8')));
        fs.writeFileSync(lock, tag(second));
        install(app);
        await check(both, false);
    } finally { fs.rmSync(dir, { recursive: true, force: true }); }
}

async function manifestIssues(mode) {
    const p = fixture('manifest-issues-' + mode, { 'main.ab': 'fun main: int = 0\n' });
    const other = fixture('manifest-other-' + mode, { 'main.ab': 'fun main: int = 1\n' });
    const file = path.join(p, 'abla.toml');
    const before = '# café 🍋\r\nname = "app"\r\n';
    const line = 'entry = "main.ab';
    const s = await start(p, { mode });
    try {
        let previous;
        const next = async (root, delta = true) => {
            const params = { roots: [root] };
            if (previous && mode === 'graph-v2' && delta) params.since = previous.revision;
            previous = (await s.rpc('analyze', params)).result;
            return previous;
        };
        function refused(answer) {
            assert.equal(answer.complete, false);
            const issues = answer.issues ?? [];
            assert.equal(issues.length, 1, JSON.stringify(issues));
            assert.equal(issues[0].code, 'E_PACKAGE_MANIFEST');
            assert.equal(issues[0].uri, uri(file));
            assert.match(issues[0].message, /line 3/);
            assert.deepEqual(issues[0].range, { start: bytes(before), end: bytes(before + line) });
            assert.ok(!answer.documents.some(d => d.uri === uri(file)));
        }
        const clear = answer => assert.ok(!(answer.issues ?? []).some(i => i.uri === uri(file)), JSON.stringify(answer.issues));
        const entry = path.join(p, 'main.ab');
        clear(await next(p));
        fs.writeFileSync(file, before + line + '\r\n');
        refused(await next(p));
        await succeeded(s, 'document/open', { uri: uri(entry), version: 1, text: fs.readFileSync(entry, 'utf8') });
        refused(await next(entry));
        refused(await next(entry, false));
        clear(await next(other));
        refused(await next(entry));
        fs.writeFileSync(file, before + line + '"\r\n');
        clear(await next(entry));
        clear(await next(entry, false));
        fs.writeFileSync(file, before + line + '\r\n');
        refused(await next(entry));
        fs.unlinkSync(file);
        clear(await next(entry));
        clear(await next(entry, false));
    } finally { await s.close(); }
}

async function packages() {
    for (const mode of ['graph-v1', 'graph-v2']) await manifestIssues(mode);
    await nestedPackageLocks();
    let p = fixture('packages', { 'main.ab': 'import github("fixture/locked")\nfun main: int = answer()\n' });
    const pkg = path.join(p, '.abla/packages/locked');
    fs.mkdirSync(pkg, { recursive: true });
    const fields = { name: 'locked', provider: 'git', identity: 'github:fixture/locked', source: 'https://github.com/fixture/locked.git', 'selector-kind': 'head', selector: 'HEAD', revision: 'a'.repeat(40), digest: 'b'.repeat(40), entry: 'src/locked.ab' };
    fs.writeFileSync(path.join(p, 'abla.lock'), 'version = 2\n\n[[package]]\n' + Object.entries(fields).map(([k, v]) => `${k} = ${JSON.stringify(v)}\n`).join(''));
    for (const [name, value] of [['revision', fields.revision], ['digest', fields.digest], ['source-url', fields.source]]) fs.writeFileSync(path.join(pkg, name), value);
    fs.writeFileSync(path.join(pkg, 'entry.ab'), 'fun answer: int = 42\n');
    for (const mode of ['graph-v1', 'graph-v2']) {
        const session = await start(p, { mode });
        const lock = path.join(p, 'abla.lock');
        const valid = fs.readFileSync(lock);
        try {
            const good = await session.analyze();
            fs.unlinkSync(lock);
            const next = async previous => mode === 'graph-v2'
                ? (await session.rpc('analyze', { since: previous.revision })).result : session.analyze();
            const broken = await next(good);
            const [issue] = broken.issues ?? [];
            assert.equal(issue?.code, 'E_PACKAGE_LOCK_MISSING', JSON.stringify(errors(broken)));
            assert.equal(issue.uri, uri(path.join(p, 'abla.toml')));
            assert.deepEqual(issue.range, { start: 0, end: 0 });
            assert.ok(issue.message.includes('ablac package update --project ' + p), issue.message);
            const [diagnostic] = doc(broken, path.join(p, 'main.ab')).diagnostics;
            assert.equal(diagnostic.code, issue.code);
            assert.ok(diagnostic.range.start < 'import github("fixture/locked")'.length);
            assert.equal((await session.analyze()).issues[0].code, issue.code);
            fs.writeFileSync(lock, valid);
            const repaired = await next(broken);
            assert.deepEqual(repaired.issues ?? [], []);
            noErrors(await session.analyze());
            const file = path.join(pkg, 'entry.ab');
            const manifest = path.join(p, 'abla.toml');
            const original = fs.readFileSync(manifest, 'utf8');
            const source = fs.readFileSync(file, 'utf8');
            fs.writeFileSync(file, source + 'private trusted fun nativeCall(): int = 1\n');
            // The server runs outside this project. A manifest without a name
            // does not establish a capability root, even if a lock is beside it.
            fs.writeFileSync(manifest, 'entry = "main.ab"\n');
            const unnamed = await next(repaired);
            assert.equal(unnamed.complete, false);
            assert.equal(unnamed.issues[0].code, 'E_PACKAGE_TRUSTED_DENIED');
            assert.match(unnamed.issues[0].message, /name = "app"/);
            assert.doesNotMatch(unnamed.issues[0].message, /trusted.native/);
            fs.writeFileSync(manifest, original);
            const refused = await next(unnamed);
            assert.equal(refused.complete, false);
            const [grant] = refused.issues;
            assert.equal(grant.code, 'E_PACKAGE_TRUSTED_DENIED');
            assert.equal(grant.uri, uri(manifest));
            assert.match(grant.message, /outside Abla's safety checks/);
            assert.equal(grant.fixes, undefined);
            const lines = grant.message.split('\n').slice(1);
            assert.deepEqual(lines.map(line => line.trim()), ['[dependencyCompileCapabilities]', 'locked = ["trusted.native"]']);
            assert.deepEqual((await session.analyze()).issues, refused.issues);
            fs.writeFileSync(manifest, original + '\n' + lines.join('\n') + '\n');
            const resolved = await next(refused);
            assert.deepEqual(resolved.issues ?? [], []);
            assert.equal(resolved.complete, true);
            assert.deepEqual((await session.analyze()).issues ?? [], []);
            fs.writeFileSync(manifest, original);
            fs.writeFileSync(file, source);
        } finally { fs.writeFileSync(lock, valid); await session.close(); }
    }
    let s = await start(p);
    let a = await s.analyze();
    noErrors(a);
    assert.ok(a.documents.some((d) => d.uri === uri(path.join(pkg, 'entry.ab'))));
    fs.writeFileSync(path.join(pkg, 'revision'), 'c'.repeat(40));
    const b = await s.analyze();
    assert.ok(errors(b).some((e) => e[1].includes('PACKAGE')), JSON.stringify(errors(b)));
    assert.ok(!b.complete);
    await s.close();
    fs.rmSync(pkg, { recursive: true });
    s = await start(p);
    const unavailable = await s.analyze();
    const missingCopy = doc(unavailable, path.join(p, 'main.ab')).diagnostics.find(d => d.code === 'E_PACKAGE_IMPORT');
    assert.match(missingCopy.message, /ablac package install/);
    assert.doesNotMatch(missingCopy.message, /package update/);
    await s.close();
    p = fixture('dynamic-provider', { 'main.ab': 'compile fun dependency(): ImportSource = github("fixture/locked")\nimport dependency()\nfun main: int = 0\n' });
    s = await start(p);
    a = await s.analyze();
    assert.ok(errors(a).some((e) => e[1] === 'E_ANALYSIS_CT_REQUIRED'), JSON.stringify(errors(a)));
    assert.ok(!a.complete);
    await s.close();
    p = fixture('shadowed-provider', { 'main.ab': 'val github = (name: string) -> name\nimport github("fixture/locked")\nfun main: int = 0\n' });
    s = await start(p);
    a = await s.analyze();
    assert.ok(errors(a).some((e) => e[1] === 'E_ANALYSIS_CT_REQUIRED'), JSON.stringify(errors(a)));
    await s.close();
}

async function contractSurface() {
    const p = fixture('contract', { 'main.ab': 'import contract "api.ab" as api\nfun main: int = 0\n', 'api.ab': 'private fun implementation: int = missing()\nfun remote(value: int): int = implementation() + value\n' });
    const s = await start(p);
    const a = await s.analyze();
    noErrors(a);
    const d = doc(a, path.join(p, 'api.ab'));
    assert.ok(!d.symbols.some((x) => x.name === 'implementation'));
    assert.ok(occurrence(d, 'implementation').every((x) => !('declarationId' in x) && !('type' in x)), JSON.stringify(d.occurrences));
    // Compile-time expressions in a contract-only implementation are inert.
    const uriPath = uri(path.join(p, 'api.ab'));
    const text = 'private fun implementation: int = #42\nfun remote(value: int): int = implementation() + value\n';
    await s.rpc('document/open', { uri: uriPath, version: 1, text });
    assert.deepEqual((await s.analyze()).pending, []);
    const entry = uri(path.join(p, 'main.ab'));
    await s.rpc('document/open', { uri: entry, version: 1, text: 'import "api.ab"\nfun main: int = 0\n' });
    const edited = await s.analyze();
    assert.equal(edited.complete, false);
    assert.equal(edited.pending.length, 1);
    assert.equal(edited.pending[0].uri, uriPath);
    assert.equal(text.slice(edited.pending[0].range.start, edited.pending[0].range.end), '#42');
    await s.rpc('document/close', { uri: entry });
    assert.deepEqual((await s.analyze()).pending, []);
    await s.close();
}

async function diskRevision() {
    const p = fixture('disk-revision', { 'main.ab': 'import "dep.ab"\nfun main: int = answer()\n', 'dep.ab': 'fun answer: int = 42\n' });
    const s = await start(p);
    const a = await s.analyze();
    assert.ok(a.complete);
    fs.writeFileSync(path.join(p, 'dep.ab'), 'fun answer: int = 43\n');
    let result = (await s.rpc('refactor/validate', { baseRevision: a.revision, edits: [], invariants: ['no-new-errors'] })).result;
    assert.ok(!result.valid && result.reason.includes('revision'), JSON.stringify(result));
    const current = await s.analyze();
    const source = fs.readFileSync(path.join(p, 'main.ab'), 'utf8');
    result = (await s.rpc('refactor/validate', { baseRevision: current.revision, edits: [{ uri: uri(path.join(p, 'main.ab')), start: 0, end: bytes(source), newText: 'val pending = #42\nfun main: int = pending\n' }], invariants: ['no-new-errors'] })).result;
    assert.ok(!result.valid && result.reason.includes('incomplete'), JSON.stringify(result));
    await s.close();
}

// A query that names the held revision is answered after a check of the files the analysis read (their stat, not a reload of the graph): a
// file of the graph, not open in the editor, that changes on disk between queries makes the revision stale, whatever way it changed.
async function diskStale() {
    const p = fixture('disk-stale', { 'main.ab': 'import "dep.ab"\nfun main: int = answer()\n', 'dep.ab': 'fun answer: int = 42\n' });
    const s = await start(p, { mode: 'graph-v2' });
    let a = await s.analyze();
    const main = doc(a, path.join(p, 'main.ab'));
    const call = occurrence(main, 'answer')[0];
    const params = (revision) => ({ uri: uri(path.join(p, 'main.ab')), offset: call.range.start, revision });
    const dep = path.join(p, 'dep.ab');
    assert.equal((await s.rpc('query/hover', params(a.revision))).result.value.type, 'int');
    // Repeated queries keep the revision.
    assert.equal((await s.rpc('query/hover', params(a.revision))).result.value.type, 'int');
    // Another size.
    fs.writeFileSync(dep, 'fun answer: int = 4242\n');
    assert.equal(code(await s.rpc('query/hover', params(a.revision))), 'stale_revision');
    a = await s.analyze();
    assert.equal((await s.rpc('query/hover', params(a.revision))).result.value.type, 'int');
    // The same size, other text (the modification time is what differs).
    fs.writeFileSync(dep, 'fun answer: int = 4343\n');
    assert.equal(code(await s.rpc('query/hover', params(a.revision))), 'stale_revision');
    a = await s.analyze();
    // Replaced by another file: a new inode.
    fs.writeFileSync(dep + '.new', 'fun answer: string = "x"\n');
    fs.renameSync(dep + '.new', dep);
    assert.equal(code(await s.rpc('query/hover', params(a.revision))), 'stale_revision');
    a = await s.analyze();
    assert.equal((await s.rpc('query/hover', params(a.revision))).result.value.type, 'string');
    // A file nothing imports, created in a directory the analysis listed: the graph is as it was, and the revision stands.
    fs.writeFileSync(path.join(p, 'unrelated.ab'), 'fun unrelated: int = 1\n');
    assert.equal((await s.rpc('query/hover', params(a.revision))).result.value.type, 'string');
    await s.close();
}

// query/supertypes, query/subtypes and query/implementations (analysis-hierarchy-v1): the relationships sema sees, across modules and
// import aliases, with `extend T : I` and extension functions, not a reading of the class header.
async function hierarchy(mode) {
    const shapes = [
        'interface Shape {',
        '    fun area(): int',
        '}',
        'interface Named {',
        '    fun label(): string',
        '}',
        'class Square(val side: int) : Shape {',
        '    fun area(): int = side * side',
        '}',
        'class Box<T>(val item: T)',
        'extend Square : Named',
        '',
    ].join('\n');
    const main = [
        'import "shapes.ab" as geo',
        'import "ext.ab"',
        '',
        'interface Solid : geo.Shape {',
        '    fun volume(): int',
        '}',
        '',
        'class Cube(val side: int) : Solid {',
        '    fun area(): int = 6 * side * side',
        '    fun volume(): int = side * side * side',
        '}',
        '',
        'class Crate(val side: int) : Solid {',
        '    fun area(): int = 0',
        '    fun volume(): int = geo.Box<int>(side).item',
        '}',
        '',
        'fun main: int = geo.Square(2).area() + Cube(1).volume() + Crate(1).volume() + geo.Square(1).label().size',
        '',
    ].join('\n');
    // The extend's member, as an extension function in a third module that imports the types without an alias.
    const ext = ['import "shapes.ab"', '', 'fun Square.label(): string = "square"', ''].join('\n');
    const p = fixture(`hierarchy-${mode}`, { 'main.ab': main, 'shapes.ab': shapes, 'ext.ab': ext });
    const s = await start(p, { mode });
    const init = s.initialized;
    assert.ok(init.capabilities.includes('analysis-hierarchy-v1'));
    const a = await s.analyze();
    const main_ = doc(a, path.join(p, 'main.ab'));
    const shapes_ = doc(a, path.join(p, 'shapes.ab'));
    const symbol = (d, name, kind, container) => d.symbols.find((x) => x.name === name && (!kind || x.kind === kind) &&
        (container === undefined || x.containerId === container));
    const shape = symbol(shapes_, 'Shape', 'interface');
    const named = symbol(shapes_, 'Named', 'interface');
    const square = symbol(shapes_, 'Square', 'class');
    const solid = symbol(main_, 'Solid', 'interface');
    const cube = symbol(main_, 'Cube', 'class');
    const crate = symbol(main_, 'Crate', 'class');
    for (const x of [shape, named, square, solid, cube, crate]) assert.ok(x, 'a declaration the fixture needs');
    const at = (d, x) => ({ uri: d.uri, offset: x.selectionRange.start });
    const names = async (method, d, x) => (await s.rpc(method, at(d, x))).result.value.map((y) => y.name).sort();
    assert.deepEqual(await names('query/supertypes', shapes_, square), ['Named', 'Shape'], 'a class conforms through its header and an extend');
    assert.deepEqual(await names('query/supertypes', main_, solid), ['Shape'], 'an interface extends one through an import alias');
    assert.deepEqual(await names('query/supertypes', main_, cube), ['Solid'], 'a conformance in the same module');
    assert.deepEqual(await names('query/subtypes', shapes_, shape), ['Solid', 'Square'], 'the direct subtypes, in both modules');
    assert.deepEqual(await names('query/subtypes', main_, solid), ['Crate', 'Cube']);
    assert.deepEqual(await names('query/subtypes', shapes_, named), ['Square'], 'an extend makes a subtype');
    assert.deepEqual(await names('query/implementations', shapes_, shape), ['Crate', 'Cube', 'Solid', 'Square'], 'every type below, transitively');
    // a member's implementations: the members of its name below its owner, and an extension function of an extended type
    const area = symbol(shapes_, 'area', 'function', shape.id);
    const areas = (await s.rpc('query/implementations', at(shapes_, area))).result.value;
    assert.deepEqual(areas.map((y) => y.containerId).sort(), [cube.id, crate.id, square.id].sort());
    const label = symbol(shapes_, 'label', 'function', named.id);
    const labels = (await s.rpc('query/implementations', at(shapes_, label))).result.value;
    assert.equal(labels.length, 1);
    assert.equal(labels[0].uri, doc(a, path.join(p, 'ext.ab')).uri, 'the extension function in the third module');
    // a type argument is not a supertype, and a function has no subtypes
    assert.deepEqual(await names('query/supertypes', shapes_, symbol(shapes_, 'Box', 'class')), []);
    const mainFunction = symbol(main_, 'main', 'function');
    assert.deepEqual(await names('query/subtypes', main_, mainFunction), []);
    // from a use: the class named in another module's header
    const use = occurrence(main_, 'Solid').find((o) => o.range.start !== solid.selectionRange.start);
    assert.deepEqual((await s.rpc('query/subtypes', { uri: main_.uri, offset: use.range.start })).result.value.map((y) => y.name).sort(), ['Crate', 'Cube']);
    // a body edit replays without sema and keeps the relationships
    await s.rpc('document/open', { uri: main_.uri, version: 1, text: main.replace('fun area(): int = 0', 'fun area(): int = 1') });
    await s.analyze();
    assert.deepEqual(await names('query/subtypes', main_, solid), ['Crate', 'Cube']);
    // a header edit is seen
    const edited = main.replace('class Crate(val side: int) : Solid {', 'class Crate(val side: int) {');
    await s.rpc('document/open', { uri: main_.uri, version: 2, text: edited });
    const b = await s.analyze();
    const solid2 = symbol(doc(b, path.join(p, 'main.ab')), 'Solid', 'interface');
    assert.deepEqual((await s.rpc('query/subtypes', { uri: main_.uri, offset: solid2.selectionRange.start })).result.value.map((y) => y.name), ['Cube']);
    for (const offset of [-1, 1.5]) assert.equal(code(await s.rpc('query/subtypes', { uri: main_.uri, offset })), 'invalid_params');
    await s.close();
}

// Hover on the keyword of a `trusted("reason") { }` block gives the reason; on the rest of the block it gives what it always does.
async function trustedHover() {
    const source = 'import "abla/unsafe/memory"\nimport "abla/unsafe/memory/raw"\nfun main: int {\n    val buffer = nativeByteBuffer(8)\n    // trusted("not a block")\n    val known = trusted("the buffer is open") { nativePointerAddress(buffer.address) != 0 }\n    buffer.close()\n    return if (known) 1 else 0\n}\n';
    const p = fixture('trusted-hover', { 'main.ab': source });
    const s = await start(p);
    const a = await s.analyze();
    const params = (offset) => ({ uri: uri(path.join(p, 'main.ab')), offset, revision: a.revision });
    const keyword = source.indexOf('val known = trusted(') + 'val known = '.length;
    const hover = (await s.rpc('query/hover', params(keyword + 2))).result.value;
    assert.equal(hover.trustedReason, 'the buffer is open');
    assert.equal(hover.range.start, keyword);
    assert.equal(hover.range.end, keyword + 7);
    assert.equal(hover.type, null);
    // a comment that spells the keyword, and the middle of the reason, are not the block
    assert.equal((await s.rpc('query/hover', params(source.indexOf('// trusted') + 5))).result.value, null);
    assert.equal((await s.rpc('query/hover', params(source.indexOf('buffer is open') + 3))).result.value, null);
    // an ordinary name inside the block is hovered as before
    const name = (await s.rpc('query/hover', params(source.indexOf('nativePointerAddress(') + 2))).result.value;
    assert.equal(name.type, 'int');
    await s.close();
}

async function queries() {
    const p = fixture('queries', { 'main.ab': '// café 😀\nimport "dep.ab"\nfun main: int = answer()\n', 'dep.ab': 'fun answer: int = 42\n' });
    const s = await start(p);
    const a = await s.analyze();
    const main = doc(a, path.join(p, 'main.ab'));
    const call = occurrence(main, 'answer')[0];
    const params = { uri: uri(path.join(p, 'main.ab')), offset: call.range.start, revision: a.revision };
    const definition = (await s.rpc('query/definition', params)).result;
    assert.equal(definition.value.uri, uri(path.join(p, 'dep.ab')));
    const hover = (await s.rpc('query/hover', params)).result;
    assert.equal(hover.value.type, 'int');
    const refs = (await s.rpc('query/references', params)).result.value;
    assert.equal(refs.length, 2);
    assert.deepEqual(new Set(refs.map((x) => x.uri)), new Set([uri(path.join(p, 'main.ab')), uri(path.join(p, 'dep.ab'))]));
    const empty = (await s.rpc('query/definition', { ...params, offset: 0 })).result;
    assert.equal(empty.value, null);
    for (const offset of [-1, 1.5, bytes(main.text) + 1]) {
        assert.equal(code(await s.rpc('query/definition', { ...params, offset })), 'invalid_params');
    }
    await s.rpc('document/open', { uri: uri(path.join(p, 'dep.ab')), version: 1, text: 'fun answer: string = "changed"\n' });
    assert.equal(code(await s.rpc('query/hover', params)), 'stale_revision');
    const current = { uri: params.uri, offset: params.offset };
    const updated = (await s.rpc('query/hover', current)).result;
    assert.equal(updated.value.type, 'string');
    await s.rpc('document/close', { uri: uri(path.join(p, 'dep.ab')) });
    const restored = (await s.rpc('query/hover', current)).result;
    assert.equal(restored.value.type, 'int');
    fs.writeFileSync(path.join(p, 'dep.ab'), 'fun answer: string = "on disk"\n');
    const changed = (await s.rpc('query/hover', current)).result;
    assert.equal(changed.value.type, 'string');
    assert.notEqual(changed.revision, restored.revision);
    await s.close();
}

// A type is written as text (`s: Square`, `Square(2)`, `: Shape`) and a module imported under an alias is written as a qualifier (`geo.area`):
// both name the declaration they mean, so find-references on a class finds its uses and a rename of an aliased function is not missing its uses.
// A generic class or interface written as a type or called (`Okk<int>`, `Result2<string>`, `Okk<string>("s")`) names the generic's own declaration, whichever
// instances the program makes (generics.ab replaces the generic by them): definition, hover and rename find it.
async function genericTypeNames(mode) {
    const lib = [
        'sealed interface Result2<T>',
        'class Okk<T>(val value: T) : Result2<T>',
        'class Errr<T>(val message: string) : Result2<T>',
        '',
    ].join('\n');
    const main = [
        'import "lib.ab"',
        'fun value(r: Result2<int>): int = when (r) {',
        '    is Okk<int> -> r.value',
        '    is Errr<int> -> 0',
        '}',
        'fun main: int {',
        '    val text: Result2<string> = Okk<string>("s")',
        '    return value(Okk<int>(4)) + when (text) { is Okk<string> -> 1 else -> 0 }',
        '}',
        '',
    ].join('\n');
    const p = fixture(`generic-type-names-${mode}`, { 'main.ab': main, 'lib.ab': lib });
    const s = await start(p, { mode });
    const a = await s.analyze();
    const main_ = doc(a, path.join(p, 'main.ab'));
    const lib_ = doc(a, path.join(p, 'lib.ab'));
    const symbol = (d, name, kind) => d.symbols.find((x) => x.name === name && (!kind || x.kind === kind));
    const result = symbol(lib_, 'Result2', 'interface');
    const ok = symbol(lib_, 'Okk', 'class');
    const err = symbol(lib_, 'Errr', 'class');
    for (const x of [result, ok, err]) assert.ok(x, 'a declaration the fixture needs');
    const ids = (d, name) => occurrence(d, name).map((o) => o.declarationId);
    assert.deepEqual(ids(main_, 'Result2'), [result.id, result.id], 'Result2<int> and Result2<string>');
    assert.deepEqual(ids(main_, 'Okk'), [ok.id, ok.id, ok.id, ok.id], 'is Okk<int>, Okk<string>(...), Okk<int>(...), is Okk<string>');
    assert.deepEqual(ids(main_, 'Errr'), [err.id]);
    await s.close();
}

// A strict import of a file of the program the module does not import (`E_NAME_NOT_IMPORTED`, whose help is `add: import "./shapes/geometry.ab"`) gets the import as a fix.
async function relativeImportFix(mode) {
    const files = {
        'main.ab': 'import "helper.ab"\nfun main: int = area(Rect(2, 3)) + helper()\n',
        'helper.ab': 'import "shapes/geometry.ab"\nimport "shapes/ids.ab"\nfun helper(): int = nextId() + area(Rect(1, 1))\n',
        'shapes/geometry.ab': 'class Rect(val width: int, val height: int)\nfun area(rect: Rect): int = rect.width * rect.height\n',
        'shapes/ids.ab': 'private var issued = 0\nfun nextId(): int {\n    issued = issued + 1\n    issued\n}\n',
    };
    const p = fixture(`relative-import-fix-${mode}`, files, 'name = "analysis-fixture"\nentry = "main.ab"\nvisibility = "imports"\n');
    const s = await start(p, { mode });
    const a = await s.analyze();
    const main = doc(a, path.join(p, 'main.ab'));
    const missing = main.diagnostics.filter((d) => d.code === 'E_NAME_NOT_IMPORTED');
    assert.ok(missing.length >= 2, JSON.stringify(main.diagnostics));
    const fixes = missing.flatMap((d) => d.fixes ?? []);
    const fix = fixes.find((f) => f.title === 'Add import "./shapes/geometry.ab"');
    assert.ok(fix, `no import fix in ${JSON.stringify(main.diagnostics)}`);
    assert.equal(fix.kind, 'import');
    // The edit is a UTF-8 byte range: the import goes with the file's imports.
    const text = Buffer.from(main.text);
    const edit = fix.edits[0];
    const fixed = Buffer.concat([text.subarray(0, edit.range.start), Buffer.from(edit.newText), text.subarray(edit.range.end)]).toString();
    assert.equal(fixed, 'import "helper.ab"\nimport "./shapes/geometry.ab"\nfun main: int = area(Rect(2, 3)) + helper()\n');
    fs.writeFileSync(path.join(p, 'main.ab'), fixed);
    await s.rpc('document/open', { uri: uri(path.join(p, 'main.ab')), version: 1, text: fixed });
    const after = doc(await s.analyze(), path.join(p, 'main.ab'));
    assert.deepEqual(after.diagnostics.filter((d) => d.severity !== 'warning').map((d) => d.message), [], 'the import fixes the program');
    await s.close();
    await strictExtensionFix(mode, false);
    await strictExtensionFix(mode, true);
}

// A transitive stdlib import needs a direct import. Duplicate providers need a choice,
// even though the first help line suggests one relative path before the warning.
async function strictExtensionFix(mode, duplicate) {
    const files = duplicate ? {
        'main.ab': 'import "dep.ab"\nfun count(text: string): int = text.decorate()\nfun main: int = enabled()\n',
        'dep.ab': 'import "a.ab"\nimport "b.ab"\nfun enabled(): int = 0\n',
        'a.ab': 'fun string.decorate(): int = 1\n',
        'b.ab': 'fun string.decorate(): int = 2\n',
    } : {
        'main.ab': 'import "abla/http"\nfun count(text: string): int = text.lines().size\nfun main: int = 0\n',
    };
    const p = fixture(`strict-extension-${mode}-${duplicate}`, files, 'name = "analysis-fixture"\nentry = "main.ab"\nvisibility = "imports"\n');
    const file = path.join(p, 'main.ab');
    const s = await start(p, { mode });
    for (const version of [1, 2]) {
        const text = (version === 1 ? '' : '// 💡\n') + files['main.ab'];
        await succeeded(s, version === 1 ? 'document/open' : 'document/change', { uri: uri(file), version, text });
        const a = await s.analyze();
        const d = doc(a, file).diagnostics.find(d => d.code === 'E_NAME_NOT_IMPORTED');
        assert.ok(d);
        if (duplicate) {
            assert.ok(a.documents.some(m => m.diagnostics.some(e => e.message.includes('symbol.duplicate'))));
            assert.match(d.help.join(' '), /more than one module/);
            assert.deepEqual(d.fixes ?? [], []);
            continue;
        }
        assert.deepEqual(d.fixes?.map(f => f.title), ['Add import "abla/text"']);
        const offset = bytes(text.slice(0, text.indexOf('fun count')));
        const line = 'import "abla/text"\n';
        assert.deepEqual(d.fixes[0].edits, [{ range: { start: offset, end: offset }, newText: line }]);
        if (version === 2) {
            const [{ range, newText }] = d.fixes[0].edits;
            const source = Buffer.from(text);
            const fixed = Buffer.concat([source.subarray(0, range.start), Buffer.from(newText), source.subarray(range.end)]).toString();
            await succeeded(s, 'document/change', { uri: uri(file), version: 3, text: fixed });
            assert.deepEqual(doc(await s.analyze(), file).diagnostics.filter(e => e.code.startsWith('E_')), []);
        }
    }
    await s.close();
}

// The standard library's extension functions on built-in types need no import (the extension prelude): a strict package's module that calls `trim`
// and `removeLast` has no diagnostic and no import fix for them.
async function preludeCalls(mode) {
    const files = {
        'main.ab': 'fun main: int {\n    val xs = [1, 2, 3]\n    val last = xs.removeLast()\n    return "  x ".trim().size + last\n}\n'
    };
    const p = fixture(`prelude-calls-${mode}`, files, 'name = "analysis-fixture"\nentry = "main.ab"\nvisibility = "imports"\n');
    const s = await start(p, { mode });
    const a = await s.analyze();
    const main = doc(a, path.join(p, 'main.ab'));
    assert.deepEqual(main.diagnostics.filter((d) => d.severity !== 'warning').map((d) => d.message), [], JSON.stringify(main.diagnostics));
    assert.deepEqual(main.diagnostics.flatMap((d) => d.fixes ?? []).filter((f) => f.kind === 'import'), [], 'no import to add for a prelude name');
    await s.close();
}

async function typeNames(mode) {
    const shapes = [
        'class Square(val side: int) {',
        '    fun grow(): Square = Square(side + 1)',
        '}',
        'interface Shape { fun sides(): int }',
        'fun area(s: Square): int = s.side * s.side',
        'val unit = 1',
        'private class Twin(val v: int)',
        'fun twinShapes(): int = Twin(1).v',
        '',
    ].join('\n');
    const util = [
        'class Plain(val n: int)',
        'class Holder(val Plain: int)',
        'class Item(val n: int)',
        'fun makePlain(): Plain = Plain(1)',
        'fun usePlain(p: Plain): int = p.n',
        'fun <Item> pass(x: Item): Item = x',
        'private class Twin(val v: int)',
        'fun twinUtil(): int = Twin(2).v',
        '',
    ].join('\n');
    const main = [
        'import "shapes.ab" as geo',
        'import "util.ab"',
        'fun main: int {',
        '    val s: geo.Square = geo.Square(2)',
        '    val p: Plain = makePlain()',
        '    return geo.area(s.grow()) + geo.unit + usePlain(p) + Plain(3).n + Holder(4).Plain + pass(5) + twinShapes() + twinUtil()',
        '}',
        '',
    ].join('\n');
    const p = fixture(`type-names-${mode}`, { 'main.ab': main, 'shapes.ab': shapes, 'util.ab': util });
    const s = await start(p, { mode });
    const a = await s.analyze();
    const main_ = doc(a, path.join(p, 'main.ab'));
    const shapes_ = doc(a, path.join(p, 'shapes.ab'));
    const util_ = doc(a, path.join(p, 'util.ab'));
    const symbol = (d, name, kind) => d.symbols.find((x) => x.name === name && (!kind || x.kind === kind));
    const square = symbol(shapes_, 'Square', 'class');
    const shape = symbol(shapes_, 'Shape', 'interface');
    const area = symbol(shapes_, 'area');
    const unit = symbol(shapes_, 'unit');
    const plain = symbol(util_, 'Plain', 'class');
    const item = symbol(util_, 'Item', 'class');
    for (const x of [square, shape, area, unit, plain, item]) assert.ok(x, 'a declaration the fixture needs');
    const before = (d, o) => d.text.slice(Math.max(0, o.range.start - 1), o.range.start);
    const ids = (d, name) => occurrence(d, name).map((o) => [before(d, o), o.declarationId]);
    // the class's uses in its own module: the return type, the constructor call, the parameter type of `area`
    assert.deepEqual(ids(shapes_, 'Square').map(([, id]) => id), [square.id, square.id, square.id, square.id]);
    // from another module, through the alias: the type annotation and the constructor call
    assert.deepEqual(ids(main_, 'Square'), [['.', square.id], ['.', square.id]]);
    // a function and a value through the alias
    assert.deepEqual(ids(main_, 'area'), [['.', area.id]]);
    assert.deepEqual(ids(main_, 'unit'), [['.', unit.id]]);
    // a plain import: the annotation and the constructor call name the class; a field spelled like the class (`.Plain`) is the field's
    const plainUses = occurrence(main_, 'Plain');
    assert.equal(plainUses.length, 3);
    assert.deepEqual(plainUses.filter((o) => before(main_, o) !== '.').map((o) => o.declarationId), [plain.id, plain.id]);
    assert.notEqual(plainUses.find((o) => before(main_, o) === '.').declarationId, plain.id);
    // a type parameter (`<Item>`, `x: Item`, `: Item`) is not the class of that name
    const itemUses = occurrence(util_, 'Item');
    assert.equal(itemUses.length, 4);
    assert.equal(itemUses.filter((o) => o.declarationId === item.id).length, 1, 'only the class declaration names the class Item');
    // two modules' private classes of one name are not told apart by name: unnamed, not guessed
    for (const d of [shapes_, util_]) {
        const twins = occurrence(d, 'Twin').filter((o) => !d.symbols.some((x) => x.name === 'Twin' && x.selectionRange.start === o.range.start));
        assert.ok(twins.length > 0);
        for (const o of twins) assert.equal(o.declarationId, undefined, 'an ambiguous name is left unnamed');
    }
    // find-references on the class: its declaration and every use, in both modules
    const at = (d, o) => ({ uri: d.uri, offset: o.range.start });
    const classReferences = (await s.rpc('query/references', { ...at(shapes_, occurrence(shapes_, 'Square')[0]) })).result.value;
    const starts = (list) => list.map((r) => `${r.uri.split('/').pop()}:${r.range.start}`).sort();
    assert.equal(classReferences.length, 6, `references of Square: ${starts(classReferences)}`);
    // a rename of an aliased function is an edit of every reference of its declaration: the use through the alias is in it
    const areaReferences = (await s.rpc('query/references', at(shapes_, occurrence(shapes_, 'area')[0]))).result.value;
    assert.deepEqual(starts(areaReferences), [`main.ab:${occurrence(main_, 'area')[0].range.start}`, `shapes.ab:${occurrence(shapes_, 'area')[0].range.start}`].sort());
    // and from the use, hover and definition find the declaration
    const use = at(main_, occurrence(main_, 'area')[0]);
    assert.equal((await s.rpc('query/definition', use)).result.value.uri, shapes_.uri);
    await s.close();
}

// Extensions of another module's class: `fun geo.Square.label()` (a receiver through an import alias) declares `label` on shapes.ab's class,
// and `extend Square : Named` in a module that imports shapes.ab plainly conforms that class (it once named a `Square` of its own module).
async function qualifiedReceivers(mode) {
    const shapes = [
        'interface Named { fun name(): string }',
        'class Square(val side: int)',
        '',
    ].join('\n');
    const ext = [
        'import "shapes.ab"',
        'fun Square.name(): string = "square"',
        'extend Square : Named',
        '',
    ].join('\n');
    const main = [
        'import "shapes.ab" as geo',
        'import "ext.ab"',
        'fun geo.Square.label(): string = "label"',
        'fun named(item: geo.Named): int = item.name().size',
        'fun main: int = named(geo.Square(2)) + geo.Square(1).label().size',
        '',
    ].join('\n');
    const p = fixture(`qualified-receivers-${mode}`, { 'main.ab': main, 'shapes.ab': shapes, 'ext.ab': ext });
    const s = await start(p, { mode });
    const a = await s.analyze();
    const main_ = doc(a, path.join(p, 'main.ab'));
    const ext_ = doc(a, path.join(p, 'ext.ab'));
    const shapes_ = doc(a, path.join(p, 'shapes.ab'));
    for (const d of [main_, ext_, shapes_]) assert.deepEqual(d.diagnostics, [], `${d.uri}: ${JSON.stringify(d.diagnostics)}`);
    const square = shapes_.symbols.find((x) => x.name === 'Square' && x.kind === 'class');
    assert.ok(square);
    // the extension is named `label`, not `Square`, and its receiver token names the class through the alias
    assert.ok(main_.symbols.some((x) => x.name === 'label'), JSON.stringify(main_.symbols.map((x) => x.name)));
    assert.ok(!main_.symbols.some((x) => x.name === 'Square'));
    const receiver = occurrence(main_, 'Square')[0];
    assert.equal(receiver.range.start, main.indexOf('geo.Square.label') + 'geo.'.length);
    assert.equal(receiver.declarationId, square.id);
    assert.equal((await s.rpc('query/definition', { uri: main_.uri, offset: receiver.range.start })).result.value.uri, shapes_.uri);
    // the plainly imported module's extension receiver is shapes.ab's class too
    assert.equal(occurrence(ext_, 'Square')[0].declarationId, square.id);
    await s.close();
}

// The uses of a `var` parameter (a mutable borrow, not a field), a call of a function-typed parameter, and a method called without a receiver inside
// its class each name the declaration they mean: they once named none (the exporter called a function's `var` parameter a field, so sema's
// identity for its uses matched nothing; the call of a local and a call on `this` were not recorded as uses).
async function localNames(mode) {
    const main = [
        'class Box(var size: Int) {',
        '    fun twice(n: Int): Int = n * 2',
        '    fun use(n: Int): Int = twice(n) + size',
        '}',
        'fun fill(var out: array<Int>, var box: Box, n: Int, f: (Int) -> Int): Int {',
        '    out.append(n)',
        '    box.size = 3',
        '    val g = f(n)',
        '    return g + out.size + box.size + f(n)',
        '}',
        'fun other(var out: array<Int>): Int {',
        '    out.append(1)',
        '    return out.size',
        '}',
        'fun main: Int {',
        '    val xs: array<Int> = []',
        '    return fill(xs, Box(1), 2, { q -> q + 1 }) + Box(2).use(3) + Box(3).twice(4) + other(xs)',
        '}',
        '',
    ].join('\n').replace(/Int/g, 'int');
    const p = fixture(`local-names-${mode}`, { 'main.ab': main });
    const s = await start(p, { mode });
    const a = await s.analyze();
    const d = doc(a, path.join(p, 'main.ab'));
    const lineOf = (o) => d.text.slice(0, o.range.start).split('\n').length;
    const inFunction = (name, first, last) => occurrence(d, name).filter((o) => lineOf(o) >= first && lineOf(o) <= last);
    // `out` of fill (lines 5-9): the parameter and its two uses name one declaration; `other`'s `out` (lines 11-14) another
    const fillOut = inFunction('out', 5, 9);
    assert.equal(fillOut.length, 3);
    assert.ok(fillOut.every((o) => o.declarationId), 'every use of a var parameter names it');
    assert.equal(new Set(fillOut.map((o) => o.declarationId)).size, 1);
    const otherOut = inFunction('out', 11, 14);
    assert.equal(otherOut.length, 3);
    assert.equal(new Set(otherOut.map((o) => o.declarationId)).size, 1);
    assert.notEqual(otherOut[0].declarationId, fillOut[0].declarationId);
    const fillBox = inFunction('box', 5, 9);
    assert.ok(fillBox.length === 3 && fillBox.every((o) => o.declarationId) && new Set(fillBox.map((o) => o.declarationId)).size === 1);
    // a class's own `var` constructor parameter stays its field: `box.size` names the field, as `size` in the method does
    const fieldIds = new Set(occurrence(d, 'size').filter((o) => o.declarationId).map((o) => o.declarationId));
    assert.ok([...fieldIds].some((id) => /field/.test(id)), 'the field of Box');
    // the call of a function-typed parameter names the parameter
    const f = inFunction('f', 5, 9);
    assert.equal(f.length, 3);
    assert.ok(f.every((o) => o.declarationId) && new Set(f.map((o) => o.declarationId)).size === 1, 'f(n) names the parameter f');
    // a method called inside its class without a receiver, and with one, name the method
    const twice = occurrence(d, 'twice');
    assert.equal(twice.length, 3);
    assert.ok(twice.every((o) => o.declarationId) && new Set(twice.map((o) => o.declarationId)).size === 1, 'twice(n) names the method twice');
    // find-references on the method: its declaration, the call inside the class and the call with a receiver
    const refs = (await s.rpc('query/references', { uri: d.uri, offset: twice[0].range.start })).result.value;
    assert.equal(refs.length, 3);
    await s.close();
}

// The language's built-in types and members have no declaration in any program: the editor names them from the documentation module
// stdlib/abla/builtins/declarations.ab, which the service adds to the answer as a document that is never typed. Go-to-definition opens it, hover shows
// the declaration, and a program's own declaration of the same name wins.
async function builtins(mode) {
    const main = [
        'class Cell(val v: int)',
        'fun main: int {',
        '    val xs: array<int> = []',
        '    xs.append(1)',
        '    val m: Map<string, int> = Map()',
        '    m.set("a", 1)',
        '    val c = Cell(2)',
        '    val s = "abc"',
        '    val t = s.slice(0, 1)',
        '    val n = xs.size + m.size + s.size + c.v',
        '    if (m.has("a")) return n',
        '    return 0',
        '}',
        '',
    ].join('\n');
    const p = fixture(`builtins-${mode}`, { 'main.ab': main });
    const s = await start(p, { mode });
    const a = await s.analyze();
    noErrors(a);
    const d = doc(a, path.join(p, 'main.ab'));
    const stubUri = a.documents.map((x) => x.uri).find((u) => u.endsWith('/stdlib/abla/builtins/declarations.ab'));
    assert.ok(stubUri, 'the built-in documentation module is a document of the answer');
    const stub = a.documents.find((x) => x.uri === stubUri);
    const stubSymbol = (name, container) => stub.symbols.find((x) => x.name === name && (container === undefined || x.containerId?.endsWith(container) || x.id.includes(container)));
    const at = (name, nth = 0) => occurrence(d, name)[nth];
    const named = (o, expectName) => {
        assert.ok(o, `an occurrence of ${expectName}`);
        assert.ok(o.declarationId, `${expectName} names a declaration`);
        const symbol = stub.symbols.find((x) => x.id === o.declarationId);
        assert.ok(symbol, `${expectName} names a declaration of the documentation module (${o.declarationId})`);
        assert.equal(symbol.name, expectName);
        return symbol;
    };
    // members: the method call, the property and the call through a nullable result
    named(at('append'), 'append');
    named(at('set'), 'set');
    named(at('has'), 'has');
    named(at('slice'), 'slice');
    const sizes = occurrence(d, 'size');
    assert.equal(sizes.length, 3);
    for (const o of sizes) named(o, 'size');
    // types: written as types, as constructors and as the receiver's declared types
    for (const name of ['array', 'Map', 'string', 'int']) {
        const uses = occurrence(d, name).filter((o) => d.text[o.range.start - 1] !== '.');
        assert.ok(uses.length > 0, `a use of ${name}`);
        for (const o of uses) named(o, name);
    }
    // the program's own class named like a built-in is its own (Cell has no built-in declaration here: the program's wins)
    const own = d.symbols.find((x) => x.name === 'Cell');
    assert.ok(own);
    for (const o of occurrence(d, 'Cell').filter((x) => d.text[x.range.start - 1] !== '.')) assert.equal(o.declarationId, own.id, 'the program declares Cell');
    // go-to-definition and hover on a built-in go to the documentation module
    const params = (o) => ({ uri: d.uri, offset: o.range.start });
    const definition = (await s.rpc('query/definition', params(at('append')))).result.value;
    assert.equal(definition.uri, stubUri);
    const hover = (await s.rpc('query/hover', params(at('append')))).result.value;
    assert.equal(hover.symbol.name, 'append');
    assert.equal(hover.symbol.uri, stubUri);
    // find-references on the declaration in the documentation module finds the use in the program
    const references = (await s.rpc('query/references', { uri: stubUri, offset: stubSymbol('append').selectionRange.start })).result.value;
    assert.ok(references.some((r) => r.uri === d.uri), 'the call of append is a reference of the built-in append');
    // The stub is parsed as written, outside the project loader. Reuse its
    // parse after an edit, then reuse the unchanged project on the next request.
    const edit = { uri: d.uri, version: 1, text: '// café\n' + main };
    async function builtinHover(session) {
        const snapshot = await session.analyze();
        noErrors(snapshot);
        const use = occurrence(doc(snapshot, path.join(p, 'main.ab')), 'append')[0];
        const at = async (uri, offset) => {
            const result = await succeeded(session, 'query/hover', { uri, offset, revision: snapshot.revision });
            assert.equal(result.value.symbol.name, 'append');
            assert.equal(result.value.symbol.uri, stubUri);
            return result.value;
        };
        return [await at(d.uri, use.range.start), await at(stubUri, hover.symbol.selectionRange.start)];
    }
    await succeeded(s, 'document/open', edit);
    const cold = await start(p, { mode, log: 'cold.stderr' });
    try {
        await succeeded(cold, 'document/open', edit);
        const expected = await builtinHover(cold);
        sameReply(await builtinHover(s), expected, 'builtin hover after edit');
        sameReply(await builtinHover(s), expected, 'builtin hover on unchanged inputs');
    } finally { await cold.close(); }
    await s.close();

    const enabled = await start(p, { mode, redundantAnnotations: true, log: 'annotations.stderr' });
    try {
        const snapshot = await enabled.analyze();
        const entry = path.join(p, 'main.ab');
        const annotated = doc(snapshot, entry);
        const hints = annotated.diagnostics.filter((v) => v.code === 'W_REDUNDANT_ANNOTATION');
        assert.equal(hints.length, 2);
        assert.ok(hints.every((v) => v.severity === 'hint'));
        const edits = hints.flatMap((v) => v.fixes[0].edits.map(({ range, newText }) => ({
            uri: annotated.uri, start: range.start, end: range.end, newText,
        })));
        const result = (await enabled.rpc('refactor/validate', {
            baseRevision: snapshot.revision, edits, invariants: ['no-new-errors'],
        })).result;
        assert.equal(result.valid, true, result.reason);
        const inferred = doc(result.snapshot, entry);
        assert.equal(inferred.text, main.replace('xs: array<int>', 'xs').replace('m: Map<string, int>', 'm'));
        for (const name of ['xs', 'm']) {
            const type = occurrence(annotated, name).at(-1).type;
            assert.ok(type, `the typed collection ${name} has a resolved type`);
            assert.equal(occurrence(inferred, name).at(-1).type, type);
        }
    } finally {
        await enabled.close();
    }
}

// A field assigned inside its class (`count = count + 1`, `this.total = 2`) and through another object (`other.count = 3`) names the field, as a read of it does.
async function fieldAssign(mode) {
    const main = [
        'class Counter(var count: int, var total: int) {',
        '    fun bump(var other: Counter): int {',
        '        count = count + 1',
        '        this.total = 2',
        '        other.count = 3',
        '        return count + total',
        '    }',
        '}',
        'fun main: int {',
        '    val c = Counter(0, 0)',
        '    c.count = 5',
        '    val d = Counter(1, 1)',
        '    return c.bump(d)',
        '}',
        '',
    ].join('\n');
    const p = fixture(`field-assign-${mode}`, { 'main.ab': main });
    const s = await start(p, { mode });
    const a = await s.analyze();
    noErrors(a);
    const d = doc(a, path.join(p, 'main.ab'));
    const field = (name) => d.symbols.find((x) => x.name === name && /field/.test(x.id));
    for (const name of ['count', 'total']) {
        const id = field(name).id;
        const uses = occurrence(d, name);
        assert.ok(uses.length >= 3, `uses of ${name}`);
        for (const o of uses) assert.equal(o.declarationId, id, `every use of the field ${name} names it (${d.text.slice(0, o.range.start).split('\n').length}: ${o.declarationId})`);
    }
    // find-references on the field: its parameter, the assignments and the reads
    const refs = (await s.rpc('query/references', { uri: d.uri, offset: occurrence(d, 'count')[0].range.start })).result.value;
    assert.equal(refs.length, occurrence(d, 'count').length);
    await s.close();
}

// A destructuring's names are locals (`val (low, high) = span()`, `for ((x, y) in spans)`): an editor hovers and finds each, and nothing is reported.
async function destructuredNames(mode) {
    const main = [
        'import "abla/tuple"',
        'class Span(val begin: int, val end: int)',
        'fun span(): Pair<int, int> = Pair(1, 2)',
        'fun main: int {',
        '    val (low, high) = span()',
        '    var total = 0',
        '    for ((x, y) in [Span(1, 2)]) total += x + y',
        '    return low + high + total',
        '}',
        '',
    ].join('\n');
    const p = fixture(`destructured-names-${mode}`, { 'main.ab': main });
    const s = await start(p, { mode });
    const a = await s.analyze();
    noErrors(a);
    const d = doc(a, path.join(p, 'main.ab'));
    assert.deepEqual(d.diagnostics.filter((x) => x.severity === 'error'), []);
    assert.deepEqual(d.symbols.filter((x) => x.name.startsWith('abla ')).map((x) => x.name), [], 'the parser\'s own locals are no symbols');
    for (const name of ['low', 'high', 'x', 'y']) {
        const symbol = d.symbols.find((x) => x.name === name && /local/.test(x.id));
        assert.ok(symbol, `${name} is a local symbol`);
        const uses = occurrence(d, name).filter((o) => o.declarationId === symbol.id);
        assert.ok(uses.length >= 2, `${name} is declared and used`);
        const hover = (await s.rpc('query/hover', { uri: d.uri, offset: uses[uses.length - 1].range.start })).result.value;
        assert.equal(hover.symbol.name, name);
    }
    await s.close();
}

// The direct extension and the transitive import suggestions share the snapshot's
// signatures. Check the first overload, including the default inside its header.
async function projectHeaders(mode) {
    const main = 'import "lib.ab"\nfun main { println(bridge()) }\n// x.pro\n';
    const header = (name, arg) => `fun ${name}(\n    ${arg}: int = 1\n): int`;
    const overloads = (name, arg) => `${header(name, arg)} = ${arg}\nfun ${name}(s: string): int = s.size\n`;
    const sources = (arg) => ({
        'lib.ab': 'import "via.ab"\nfun bridge(): int = probeVia()\n' + overloads('string.probe', arg),
        'via.ab': overloads('probeVia', arg) + `fun probeBody(${arg}: int): int = ${arg} + 1\n`,
    });
    const p = fixture(`project-headers-${mode}`, { 'main.ab': main, ...sources('initial') });
    const s = await start(p, { mode });
    async function check(arg) {
        const { revision } = await s.analyze();
        const params = { uri: uri(path.join(p, 'main.ab')), revision };
        const members = await succeeded(s, 'query/members', { ...params, type: 'string', offset: bytes(main) - 1 });
        const imports = await succeeded(s, 'query/importable', { ...params, prefix: 'probe' });
        const signatures = (result, name) => result.items.filter(i => i.name === name).map(i => i.signature);
        assert.deepEqual(signatures(members, 'probe'), [header('string.probe', arg)]);
        assert.deepEqual(signatures(imports, 'probeVia'), [header('probeVia', arg)]);
        assert.deepEqual(signatures(imports, 'probeBody'), [`fun probeBody(${arg}: int): int`]);
    }
    await check('initial');
    await check('initial');
    for (const [action, arg, version] of [
        ['open', 'unsaved', 1], ['change', 'modified', 2], ['close', 'initial'],
        ['open', 'reopened', 2], ['close', 'initial'],
    ]) {
        for (const [file, text] of Object.entries(sources(arg))) {
            const params = { uri: uri(path.join(p, file)) };
            if (action !== 'close') Object.assign(params, { version, text });
            await succeeded(s, 'document/' + action, params);
        }
        await check(arg);
    }
    for (const [file, text] of Object.entries(sources('diskChange'))) fs.writeFileSync(path.join(p, file), text);
    await check('diskChange');
    await s.close();
}

async function outsideProjectHeaders(mode) {
    const header = (name, arg) => `fun ${name}(\n    ${arg}: int = 1\n): int`;
    const source = (name, arg) => `${header(name, arg)} = ${arg}\nfun ${name}(s: string): int = s.size\n`;
    const p = fixture(`outside-headers-${mode}`, {
        'main.ab': 'fun main {}\n',
        'other.ab': source('probeDisk', 'initial'),
    });
    const s = await start(p, { mode });
    const file = path.join(p, 'other.ab');
    const open = async (name, arg) => succeeded(s, 'document/open', { uri: uri(file), version: 9, text: source(name, arg) });
    const close = async () => succeeded(s, 'document/close', { uri: uri(file) });
    async function query() {
        const { revision } = await s.analyze();
        const result = await succeeded(s, 'query/importable', { uri: uri(path.join(p, 'main.ab')), revision, prefix: 'probe' });
        return result.items.filter(i => i.module === uri(file));
    }
    // No query between close and reopen. A key of just the version would
    // suggest probeOne after the new overlay has replaced it with probeTwo.
    await open('probeOne', 'first');
    assert.deepEqual((await query()).map(i => i.name), ['probeOne']);
    await close();
    await open('probeTwo', 'second');
    assert.deepEqual((await query()).map(i => i.name), ['probeTwo']);
    assert.deepEqual((await query()).map(i => i.signature), [header('probeTwo', 'second')]);
    await close();
    for (const arg of ['initial', 'changedOnDisk']) {
        if (arg !== 'initial') fs.writeFileSync(file, source('probeDisk', arg));
        for (let hit = 0; hit < 2; hit++) {
            assert.deepEqual((await query()).map(i => i.signature), [header('probeDisk', arg)]);
        }
    }
    await s.close();
}

// query/members (analysis-members-v1): after a `.`, the extension functions of the receiver's type. `xs.fil` on an array lists `filter` of
// abla/array/query with the import line that module needs (its offset and text) while main.ab does not import it, and the same name without
// an import once it does; a project module's extension is listed as imported when main.ab imports that module; a string lists the standard
// library's `trim`, which the extension prelude needs no import for. A cursor not after a `.` or after a receiver the compiler typed with no extension owner answers null. Asking builds
// nothing analyze needs: the answer is the same with or without a first query.
async function importableNames(mode) {
    await importableLimit(mode);
    await projectHeaders(mode);
    await outsideProjectHeaders(mode);
    const files = {
        'main.ab': 'import "seen.ab"\nfun main: int {\n    val a = helperSeen()\n    val b = help\n    val c = Js\n    return 0\n}\n',
        'seen.ab': 'fun helperSeen(): int = 1\n',
        'util/inline.ab': '@inline fun probePublic(): int = 1\nprivate @inline fun probeHidden(): int = 0\n' +
            '@noinline fun probeOther(): int = 2\nprivate @noinline fun probeSecret(): int = 0\n',
        'util/helper.ab': 'fun helperThing(): int = 7\nclass HelperBox(val inner: int)\nprivate fun helperHidden(): int = 0\nfun String.helperShout(): string = this\n',
    };
    const p = fixture(`importable-${mode}`, files);
    const s = await start(p, { mode });
    const a = await s.analyze();
    const main = path.join(p, 'main.ab');
    const ask = async (prefix) => (await s.rpc('query/importable', { uri: uri(main), revision: a.revision, prefix })).result;
    const help = await ask('help');
    const probes = (await ask('probe')).items.filter(x => x.module.endsWith('/util/inline.ab'));
    assert.deepEqual(probes.map(x => x.name).sort(), ['probeOther', 'probePublic']);
    const digit = (await ask('asciiIsD')).items.find(x => x.name === 'asciiIsDigit');
    assert.equal(digit?.import.newText, 'import "abla/text"\n');
    assert.ok(digit.signature.endsWith('fun asciiIsDigit(byte: int): bool'), digit.signature);
    const names = help.items.map((x) => x.name).sort();
    // The project's other module: its public names, not a private one or an extension, and not the module the document imports already.
    assert.deepEqual(names.filter((x) => x.startsWith('helper') || x.startsWith('Helper')), ['HelperBox', 'helperThing'], JSON.stringify(names));
    const thing = help.items.find((x) => x.name === 'helperThing');
    assert.equal(thing.kind, 'function');
    assert.ok(thing.signature.startsWith('fun helperThing(): int'), thing.signature);
    assert.ok(thing.module.endsWith('/util/helper.ab'), thing.module);
    assert.equal(thing.import.newText, 'import "util/helper.ab"\n');
    assert.equal(help.items.find((x) => x.name === 'HelperBox').kind, 'class');
    // The standard library's, with the import as the missing-imports fix writes it.
    const json = (await ask('Js')).items.find((x) => x.name === 'Json' && x.module === 'abla/json');
    assert.ok(json, JSON.stringify((await ask('Js')).items.map((x) => x.name + ':' + x.module)));
    assert.equal(json.import.newText, 'import "abla/json"\n');
    assert.ok(Number.isInteger(json.import.offset) && json.import.offset >= 0);
    assert.ok(json.signature.includes('Json'), json.signature);
    // Nothing without a prefix, and an import the document has is not offered again.
    assert.equal(await ask(''), null);
    assert.ok(!(await ask('helperS')).items.some((x) => x.name === 'helperSeen'), 'a name of an imported module');
    // A compile-time site the analysis has not evaluated (`#42`) does not stop the answer.
    await succeeded(s, 'document/open', { uri: uri(main), version: 1, text: files['main.ab'] + 'val pending = #42\n' });
    const pending = await s.analyze();
    assert.equal(pending.pending.length, 1);
    const during = (await s.rpc('query/importable', { uri: uri(main), revision: pending.revision, prefix: 'help' })).result;
    assert.ok(during !== null && during.items.some((x) => x.name === 'helperThing'), JSON.stringify(during));
    await s.close();
    await completionHeaders(mode);
}

// Two providers for the last available slot must not take the reply past 60.
async function importableLimit(mode) {
    const library = fixture(`cap-library-${mode}`, {
        'abla/left/entry.ab': 'fun capShared(): int = 1\n',
        'abla/right/entry.ab': 'fun capShared(): int = 2\n',
    });
    const p = fixture(`cap-project-${mode}`, {
        'main.ab': 'fun main: int = 0\n',
        'names.ab': Array.from({ length: 59 }, (_, i) => `fun capLocal${i}(): int = ${i}\n`).join(''),
    });
    const s = await start(p, { mode, env: { ...process.env, ABLA_STDLIB: library } });
    try {
        const params = { uri: uri(path.join(p, 'main.ab')), revision: (await s.analyze()).revision };
        const ask = async prefix => (await succeeded(s, 'query/importable', { ...params, prefix })).items;
        const shared = await ask('capShared');
        assert.equal(shared.length, 2);
        const capped = await ask('cap');
        assert.equal(capped.length, 60);
        assert.deepEqual(capped[59], shared[0]);
    } finally {
        await s.close();
    }
}

// Index the same shapes as both functions and extensions. The last overload
// wins, even through a re-export. An unparseable module has no safe header.
async function completionHeaders(mode) {
    const cases = [
        ['sigMulti(\n    n: int = 1,\n    label: string = "{=}"\n): int', ' { return n }'],
        ['sigBody(): int', ' = 12345'],
        ['sigEquals(): int', ' =\n    42'],
        [`sigLong(\n${Array.from({ length: 20 }, (_, i) => `    param${i}: int`).join(',\n')}\n): int`, ' = param0'],
    ];
    const library = fixture(`signature-library-${mode}`, {
        'abla/direct/entry.ab': ['', 'string.'].flatMap(owner => [
            `fun ${owner}sigBody(v: int): int = v`,
            ...cases.map(([header, body]) => `fun ${owner}${header}${body}`),
        ]).join('\n') + '\n',
        'abla/public/entry.ab': 'export import "abla/direct"\n',
        'abla/broken/entry.ab': 'fun sigBroken(): int = 99\nfun (\n',
        'abla/transient/entry.ab': 'fun transientHeader(): int = 7\n',
    });
    const text = 'fun test(s: string): int = s.sig()\nfun main: int = 0\n';
    const project = fixture(`completion-headers-${mode}`, { 'main.ab': text });
    const s = await start(project, { mode, env: { ...process.env, ABLA_STDLIB: library } });
    const params = { uri: uri(path.join(project, 'main.ab')), revision: (await s.analyze()).revision };
    const functions = await succeeded(s, 'query/importable', { ...params, prefix: 'sig' });
    // The index knows the name, but the file can disappear or lose read
    // permission before the first lazy read. Retry without restarting.
    const entry = path.join(library, 'abla/transient/entry.ab');
    const transient = async () => (await succeeded(s, 'query/importable', { ...params, prefix: 'transientHeader' }))
        .items.find(item => item.name === 'transientHeader').signature;
    fs.renameSync(entry, entry + '.saved');
    try {
        assert.equal(await transient(), '');
    } finally {
        fs.renameSync(entry + '.saved', entry);
    }
    if (process.getuid && process.getuid() !== 0) {
        const mode = fs.statSync(entry).mode;
        fs.chmodSync(entry, 0);
        try {
            assert.equal(await transient(), '');
        } finally {
            fs.chmodSync(entry, mode);
        }
    }
    assert.equal(await transient(), 'fun transientHeader(): int');
    const members = await succeeded(s, 'query/members', { ...params, offset: text.indexOf('s.sig') + 5 });
    const signatures = [];
    const expected = [];
    for (const [owner, result] of [['', functions], ['string.', members]]) {
        for (const [header] of cases) {
            const name = header.split('(')[0];
            const item = result.items.find(i => i.name === name && i.module === 'abla/public');
            assert.ok(item, name);
            signatures.push(item.signature);
            expected.push(`fun ${owner}${header}`);
        }
    }
    await s.close();
    assert.deepEqual(signatures, expected);
    assert.equal(functions.items.find(i => i.name === 'sigBroken').signature, '');
}

async function unfinishedLambdaMember(mode) {
    // The input type is known before the key type can be inferred.
    const source = 'import "abla/array/sort"\nimport "row.ab"\n' +
        'fun sort(rows: array<Row>) {\n    val result = rows.sortedByKey { row -> row. }\n}\nfun main {}\n';
    const p = fixture('lambda-dot-' + mode, { 'main.ab': source, 'row.ab': 'class Row(val date: string)\n' });
    const main = uri(path.join(p, 'main.ab'));
    const s = await start(p, { mode });
    try {
        for (const [index, field] of ['', 'da', 'date', ''].entries()) {
            const text = source.replace('row. }', 'row.' + field + ' }');
            await succeeded(s, index ? 'document/change' : 'document/open', { uri: main, text, version: index + 1 });
            const a = await s.analyze();
            if (field === 'date') noErrors(a);
            else if (field) assert.ok(errors(a).some(([, code]) => code === 'E_SEMANTIC'));
            else assert.ok(errors(a).some(([, code]) => code === 'E_PARSE_EXPECTED_TOKEN'));
            const members = await succeeded(s, 'query/members', {
                uri: main, offset: text.lastIndexOf('row.') + 4 + (field === 'da' ? 2 : 0), revision: a.revision,
            });
            assert.ok(members?.items.some(item => item.name === 'date'), JSON.stringify(members));
        }
    } finally { await s.close(); }
}

async function pendingMemberEdit() {
    const classes = 'class Book(val title: string)\nclass Card(val rank: int)\n';
    const source = 'import "types.ab"\nfun main {\n    val item = Book("abc")\n    val _seen = item.title\n}\n';
    const p = fixture('pending-dot', { 'main.ab': source, 'types.ab': classes });
    const main = uri(path.join(p, 'main.ab'));
    const s = await start(p, { mode: 'graph-v2' });
    let version = 0;
    async function check(before, after, expectHit, changeOther = false) {
        await succeeded(s, version ? 'document/change' : 'document/open', { uri: main, version: ++version, text: before });
        const base = await s.analyze();
        noErrors(base);
        if (changeOther === 'disk') fs.writeFileSync(path.join(p, 'types.ab'), classes.replace('title', 'author'));
        if (changeOther === 'tab') await succeeded(s, 'document/open', {
            uri: uri(path.join(p, 'types.ab')), version: 1, text: classes.replace('title', 'author'),
        });
        await succeeded(s, 'document/change', { uri: main, version: ++version, text: after });
        const params = { uri: main, offset: after.lastIndexOf('.') + 1, revision: base.revision };
        assert.equal(code(await s.rpc('query/members', params)), 'stale_revision');
        const result = await succeeded(s, 'query/members', { ...params, pendingVersion: version });
        if (expectHit) assert.ok(result?.items.some(i => i.name === 'title'), JSON.stringify(result));
        else assert.equal(result, null, after);
        const typed = await s.analyze();
        const current = await succeeded(s, 'query/members', { ...params, revision: typed.revision });
        const expected = changeOther ? 'author' : after.includes('Card(') ? 'rank' : 'title';
        assert.ok(current?.items.some(i => i.name === expected), JSON.stringify(current));
        if (expected !== 'title') assert.ok(!current.items.some(i => i.name === 'title'));
    }
    const dot = source.replace('.title', '.');
    try {
        await check(source, dot, true);
        await check(source.replace('.title', ''), dot, true);
        await check(source, dot.replace('Book("abc")', 'Card(12345)'), false);
        await check(source, dot.replaceAll('item', 'book'), false);
        await check(source, dot.replace('val _seen = item.', 'if (true) {\n        val item = Card(1)\n        val _seen = item.\n    }'), false);
        await check(source, dot, false, 'disk');
        fs.writeFileSync(path.join(p, 'types.ab'), classes);
        await check(source, dot, false, 'tab');
    } finally { await s.close(); }
}

async function ownMembers(mode) {
    if (mode === 'graph-v2') await pendingMemberEdit();
    await unfinishedLambdaMember(mode);
    const body = [
        'class Box<T>(val item: T) {',
        '    fun first(): T = item',
        '    fun count(): int = 1',
        '    fun wrap(by: T): Box<T> = this',
        '}',
        'class Page(val next: string?, val tag: string)',
        'fun make(): Box<Page> = Box(Page("x", "t"))',
        'fun boxes(): array<Box<int>> = [Box(1)]',
        'interface Named {',
        '    fun label(): string',
        '    fun shout(): string = this.label()',
        '}',
        'interface Loud : Named {',
        '    fun yell(): string = this.shout()',
        '}',
        'class Dog(val legs: int) : Loud {',
        '    fun label(): string = "d"',
        '    fun bark(): int = 1',
        '}',
        'fun main {',
        '    val rex = Dog(4)',
        '    val b = Box(1)',
        '    val n: Box<int>? = null',
        '    val c = b.fi',
        '    val d = n?.cou',
        '    val e = make().item.ta',
        '    val f = make().fir',
        '    val g = b.wr',
        '    val h = rex.ba',
        '    val nd: Box<int>? = null',
        '    val xs = boxes()',
        '    val word = "abc"',
        '    var total = 0',
        '    for (loopbox in xs) total += loopbox.item',
        '    val i = xs[0].fi',
        '    val j = (b).cou',
        '    val bt = word[0].ab',
        '}',
        '',
    ].join('\n');
    const p = fixture(`own-members-${mode}`, { 'main.ab': body });
    const s = await start(p, { mode });
    const a = await s.analyze();
    const main = path.join(p, 'main.ab');
    const ask = async (marker) => (await s.rpc('query/members', { uri: uri(main), offset: body.indexOf(marker) + marker.length, revision: a.revision })).result;
    const names = (answer) => answer.items.map((x) => x.name).sort();
    const own = (answer, name) => answer.items.find((x) => x.name === name && x.own === true);
    // A generic instance: its fields and methods, the type argument put in.
    const all = await ask('b.');
    assert.equal(all.receiver.owner, 'Box');
    assert.deepEqual(names(all).filter((x) => ['item', 'first', 'count', 'wrap'].includes(x)), ['count', 'first', 'item', 'wrap'], JSON.stringify(names(all)));
    assert.ok(own(all, 'first').signature.includes('first(): int'), JSON.stringify(own(all, 'first')));
    assert.ok(own(all, 'wrap').signature.includes('wrap(by: int): Box<int>'), JSON.stringify(own(all, 'wrap')));
    assert.ok(own(all, 'item').signature.includes('item') && own(all, 'item').signature.includes('int') && own(all, 'item').kind === 'property', JSON.stringify(own(all, 'item')));
    const typed = await ask('b.fi');
    assert.deepEqual(typed.items.filter((x) => x.own === true).map((x) => x.name), ['first'], 'the prefix is what is typed before the cursor');
    // Members inherited from a superclass and an interface (its default method too), each name once, the nearest declaration's.
    const dog = await ask('rex.ba');
    assert.deepEqual(dog.items.filter((x) => x.own === true).map((x) => x.name), ['bark']);
    const dogAll = await ask('val h = rex.');
    const dogNames = dogAll.items.filter((x) => x.own === true).map((x) => x.name).sort();
    assert.deepEqual(dogNames, ['bark', 'label', 'legs', 'shout', 'yell'], JSON.stringify(dogNames));
    assert.equal(dogAll.items.filter((x) => x.name === 'label').length, 1, 'an override once');
    assert.equal(own(dogAll, 'label').inheritedFrom, undefined, 'the override is the class\'s own');
    assert.equal(own(dogAll, 'yell').inheritedFrom, 'Loud');
    assert.equal(own(dogAll, 'shout').inheritedFrom, 'Named', 'an interface of an interface');
    // A local's declaration has its type, before any use: a declared one and one given by its initializer.
    const occurrences = doc(a, main).occurrences;
    const declared = occurrences.find((x) => x.name === 'nd');
    assert.ok(declared && /^(nullable:Box|Box<int>\?)/.test(declared.type ?? ''), JSON.stringify(declared));
    const initialized = occurrences.find((x) => x.name === 'rex');
    assert.ok(initialized && /^Dog/.test(initialized.type ?? ''), JSON.stringify(initialized));
    // A `for` variable's declaration has its element type, before any use of it in a member position.
    const looped = occurrences.find((x) => x.name === 'loopbox' && x.range.start < body.indexOf('loopbox.item'));
    assert.ok(looped && /^Box/.test(looped.type ?? ''), JSON.stringify(looped));
    // A string's index is an integer: its members are the integer extensions'.
    const byte = await ask('word[0].');
    assert.equal(byte.receiver.owner, 'int', JSON.stringify(byte.receiver));
    // Expression receivers: an element, a parenthesized name.
    const element = await ask('xs[0].fi');
    assert.deepEqual(element.items.filter((x) => x.own === true).map((x) => x.name), ['first'], 'an element of an array');
    assert.ok(own(await ask('(b).cou'), 'count'), 'a parenthesized receiver');
    // A nullable receiver, `?.`.
    assert.ok(own(await ask('n?.'), 'count'), 'nullable receiver');
    // A chain: a field of a call's result, a method of a call's result.
    const tag = own(await ask('make().item.'), 'tag');
    assert.ok(tag && tag.signature.includes('string'), JSON.stringify(tag));
    const first = own(await ask('make().'), 'first');
    assert.ok(first && first.signature.includes('first(): Page'), JSON.stringify(first));
    // The current receiver wins over a stale hint even on a line ending in a dot.
    const broken = body.replace('val g = b.wr', 'val g = b.');
    await succeeded(s, 'document/open', { uri: uri(main), version: 1, text: broken });
    const after = await s.analyze();
    const atDot = { uri: uri(main), offset: broken.indexOf('b.\n') + 2, revision: after.revision };
    for (const params of [atDot, { ...atDot, type: 'Dog' }]) {
        const answer = (await s.rpc('query/members', params)).result;
        assert.ok(answer && own(answer, 'first').signature.includes('first(): int'), JSON.stringify(answer));
    }
    // A second parse error still blocks typing. Only an explicit hint can answer.
    await succeeded(s, 'document/change', { uri: uri(main), version: 2, text: broken.replace('val h = rex.ba', 'val h = rex.') });
    const blocked = await s.analyze();
    const untyped = { ...atDot, revision: blocked.revision };
    assert.equal((await s.rpc('query/members', untyped)).result, null);
    const named = (await s.rpc('query/members', { ...untyped, type: 'Box__abla_generic_i64' })).result;
    assert.ok(named !== null && own(named, 'first') && own(named, 'first').signature.includes('first(): int'), JSON.stringify(named));
    const inheritedNamed = (await s.rpc('query/members', { ...untyped, type: 'Dog' })).result;
    assert.ok(inheritedNamed !== null && own(inheritedNamed, 'shout') && own(inheritedNamed, 'yell'), JSON.stringify(inheritedNamed));
    assert.equal(own(inheritedNamed, 'yell').inheritedFrom, 'Loud');
    await s.close();

    const source = 'class Rate(val cents: int)\nfun main: int {\n    val rate = Rate(7)\n    val b = rate.\n    return b.foo()\n}\n';
    const cold = fixture(`cold-dot-${mode}`, { 'main.ab': source });
    const file = path.join(cold, 'main.ab');
    const t = await start(cold, { mode });
    const check = async (text, expected, cursor) => {
        const snapshot = await t.analyze();
        const errors = doc(snapshot, file).diagnostics.filter(d => d.severity !== 'warning');
        assert.deepEqual(errors.map(d => d.code), expected, JSON.stringify(errors));
        const offset = cursor ?? (text.indexOf('.\n') < 0 ? text.length : text.indexOf('.\n') + 1);
        const answer = (await t.rpc('query/members', { uri: uri(file), offset, revision: snapshot.revision })).result;
        assert.ok(answer && own(answer, 'cents'), JSON.stringify(answer));
        return errors;
    };
    const parse = 'E_PARSE_EXPECTED_TOKEN';
    await check(source, [parse]);
    const unrelated = source.replace('b.foo()', 'missing()');
    await succeeded(t, 'document/open', { uri: uri(file), version: 1, text: unrelated });
    assert.match((await check(unrelated, [parse, 'E_SEMANTIC']))[1].message, /call.target:missing/);
    const eof = 'class Rate(val cents: int)\nfun main: int = Rate(7).';
    await succeeded(t, 'document/change', { uri: uri(file), version: 2, text: eof });
    await check(eof, [parse]);
    const call = 'class Rate(val cents: int)\nfun use(value: int): int = value\nfun main: int {\n    val rate = Rate(7)\n    return use(rate.)\n}\n';
    const cursor = call.indexOf('rate.)') + 5;
    await succeeded(t, 'document/change', { uri: uri(file), version: 3, text: call });
    await check(call, [parse], cursor);
    const complete = call.replace('rate.)', 'rate.cents)');
    await succeeded(t, 'document/change', { uri: uri(file), version: 4, text: complete });
    await check(complete, [], cursor);
    const nullable = 'class Rate(val cents: int)\nfun maybe(): Rate? = null\nfun main: int {\n    val n = maybe()\n    val m: Rate? = null\n';
    for (const [i, expr] of ['n?.', 'm?.', '(n?.)', '(m?.)'].entries()) {
        const input = nullable + '    val ignored = ' + expr + '\n    return 0\n}\n';
        await succeeded(t, 'document/change', { uri: uri(file), version: 5 + i, text: input });
        await check(input, [parse], input.indexOf('?.') + 2);
    }
    // The operator, argument list, bracket and interpolation still own their delimiters.
    let version = 9;
    for (const expr of ['rate. ?? 0', 'rate. > 0', 'use(rate., 2)', '[rate.]', 'rate.[0]',
        '"cost ${rate.} now"', 'rate.()', 'rate.(1)', 'if (rate.()) return 1', 'true || rate.(1)',
        '0 until rate.', 'rate. == 1', '!rate.', 'rate.', 'rate. += 1', 'rate. = 2']) {
        const input = call.replace('value: int', 'value: int, n: int = 0')
            .replace('return use(rate.)', expr + '\n    return 0');
        await succeeded(t, 'document/change', { uri: uri(file), version: version++, text: input });
        await check(input, [parse], input.indexOf('rate.') + 5);
    }
    // Only a statement-only keyword makes this unambiguously a missing close.
    for (const [head, following] of [
        ['use(', 'val next = 1'], ['use(1', 'var next = 2'], ['use(1,', 'return 0'],
    ]) {
        const input = call.replace('return use(rate.)', 'val x = ' + head + '\n    ' + following);
        await succeeded(t, 'document/change', { uri: uri(file), version: version++, text: input });
        const errors = doc(await t.analyze(), file).diagnostics.filter(d => d.code.startsWith('E_'));
        const start = input.indexOf('(', input.indexOf('val x'));
        assert.deepEqual(errors.map(d => [d.code, d.range]), [[parse, {start, end: start + 1}]], input);
        const later = input.replace('\n}', '\n    val later =\n}');
        await succeeded(t, 'document/change', { uri: uri(file), version: version++, text: later });
        const ds = doc(await t.analyze(), file).diagnostics.filter(d => d.code.startsWith('E_'));
        assert.deepEqual(ds.map(d => d.range.start), [start, later.lastIndexOf('}')], later);
    }
    const multiline = call.replace('use(rate.)', 'use(\n        if (true) rate.cents else 0\n    )');
    await succeeded(t, 'document/change', { uri: uri(file), version: version++, text: multiline });
    assert.deepEqual(doc(await t.analyze(), file).diagnostics.filter(d => d.code.startsWith('E_')), []);
    await t.close();
}

// A standard module contributes its canonical name only. Project folders
// named stdlib or sharing the configured root's prefix remain visible.
async function memberLibraryRoots(mode) {
    const text = 'import "abla/probe"\nimport "custom/stdlib/local.ab"\nimport "plain-extra/extra.ab"\n' +
        'fun main: int {\n    val s = "hello"\n    s.probeStd() + s.probeLocal() + s.probeExtra()\n}\n';
    const library = 'fun string.probeStd(): int = 1\n';
    const p = fixture(`member-roots-${mode}`, {
        'main.ab': text,
        'custom/stdlib/local.ab': 'fun string.probeLocal(): int = 2\n',
        'plain-extra/extra.ab': 'fun string.probeExtra(): int = 3\n',
        'stdlib/abla/probe/entry.ab': library,
        'plain/abla/probe/entry.ab': library,
        'lib #🍋%/abla/probe/entry.ab': library,
    });
    const plain = path.join(p, 'plain');
    const file = path.join(p, 'main.ab');
    const offset = bytes(text.slice(0, text.indexOf('s.probeStd') + 's.probe'.length));
    for (const root of [path.join(p, 'stdlib'), plain, path.join(p, 'lib #🍋%'),
        path.relative(process.cwd(), plain), plain + '/../plain/', plain + '/']) {
        const s = await start(p, { mode, env: { ...process.env, ABLA_STDLIB: root } });
        try {
            const snapshot = await s.analyze();
            assert.ok(snapshot.complete, root);
            noErrors(snapshot);
            const { items } = await succeeded(s, 'query/members', { uri: uri(file), offset, revision: snapshot.revision });
            assert.deepEqual(items.map(x => [x.name, x.module, x.imported]).sort(), [
                ['probeExtra', uri(path.join(p, 'plain-extra/extra.ab')), true],
                ['probeLocal', uri(path.join(p, 'custom/stdlib/local.ab')), true],
                ['probeStd', 'abla/probe', true],
            ], root);
        } finally {
            await s.close();
        }
    }
}

async function completionVisibility(mode) {
    const text = 'import "api.ab"\nfun <T: Ticket> read(x: T): int = x.cents()\n' +
        'fun <U: Ticket> total(xs: array<U>): int {\n    var sum = 0\n    for (item in xs) sum += item.cents()\n    return sum\n}\n' +
        'fun main: int = read(Single(42))\n';
    const p = fixture('completion-scope-' + mode, {
        'main.ab': text, 'api.ab': 'export import "types.ab"\nprivate fun discount(): int = 0\n',
        'types.ab': 'interface Ticket { fun cents(): int }\nclass Single(val cost: int): Ticket { fun cents(): int = this.cost }\n',
    });
    const s = await start(p, { mode });
    const a = await s.analyze();
    noErrors(a);
    for (const name of ['x.', 'item.']) {
        const members = await succeeded(s, 'query/members', {uri: uri(path.join(p, 'main.ab')),
            revision: a.revision, offset: text.indexOf(name) + name.length});
        assert.deepEqual(members?.items.map(m => m.name), ['cents'], name);
    }
    const api = a.documents.find(d => d.uri.endsWith('/api.ab'));
    assert.equal(api.imports.find(i => i.source === 'types.ab').exported, true);
    assert.equal(api.symbols.find(s => s.name === 'discount').private, true);
    await s.close();
}

async function membersQuery(mode) {
    await completionVisibility(mode);
    const yaml = 'import "abla/yaml"\nfun main {\n    val value = yamlNull()\n    value.isMapping()\n}\n';
    const project = fixture('yaml-members-' + mode, {'main.ab': yaml});
    const service = await start(project, {mode});
    try {
        const snapshot = await service.analyze();
        noErrors(snapshot);
        const answer = await succeeded(service, 'query/members', {uri: uri(path.join(project, 'main.ab')),
            revision: snapshot.revision, offset: yaml.indexOf('value.') + 'value.'.length});
        for (const name of ['isMapping', 'get', 'isString']) {
            const matches = answer.items.filter(m => m.name === name);
            assert.equal(matches.length, 1, name);
            assert.ok(matches[0].imported && !matches[0].import && matches[0].signature.includes('Yaml.' + name));
        }
    } finally { await service.close(); }
    const textWithPrelude = 'fun value(m: Map<string, int>): int {\n    return m.getOrDefault("a".trim(), 0)\n}\nfun main: int = 0\n';
    const projectWithPrelude = fixture('builtin-completion-' + mode, {'main.ab': textWithPrelude});
    const prelude = await start(projectWithPrelude, {mode});
    const program = await prelude.analyze();
    noErrors(program);
    for (const [prefix, name] of [['m.', 'getOrDefault'], ['"a".', 'trim']]) {
        const answer = await succeeded(prelude, 'query/members', {uri: uri(path.join(projectWithPrelude, 'main.ab')),
            revision: program.revision, offset: textWithPrelude.indexOf(prefix) + prefix.length});
        assert.ok(answer?.items.some(item => item.name === name && item.imported && !item.import), prefix);
    }
    await prelude.close();
    await memberLibraryRoots(mode);
    const lib = [
        'class Box(val n: int)',
        '// Box.twFake() is only a comment.',
        'fun Box.twice(): int = n * 2 // Box.twice()',
        'fun Box.twoMore(): int = n + 2',
        'fun <T> array<T>.second(): T = this[1]',
    ].join('\r\n'); // No newline after the generic extension.
    const head = 'import "abla/io"\nimport "./lib.ab"\n';
    const body = 'fun main {\n    val xs = [1, 2, 3]\n    val a = xs.fil\n    val s = "abc"\n    val b = s.tri\n    val c = xs.sec\n    val box = Box(1)\n    val d = box.tw\n    val e = 5\n}\n';
    const p = fixture(`members-${mode}`, { 'main.ab': head + body, 'lib.ab': lib });
    const s = await start(p, { mode });
    const a = await s.analyze();
    const main = path.join(p, 'main.ab');
    const text = head + body;
    const ask = async (marker, params = {}) => {
        const at = text.indexOf(marker) + marker.length;
        return (await s.rpc('query/members', { uri: uri(main), offset: at, revision: a.revision, ...params })).result;
    };
    const filter = await ask('xs.fil');
    assert.equal(filter.receiver.owner, 'array');
    const found = filter.items.find((x) => x.name === 'filter');
    assert.ok(found, JSON.stringify(filter));
    assert.equal(found.module, 'abla/array/query');
    assert.equal(found.imported, false);
    assert.equal(found.import.newText, 'import "abla/array/query"\n');
    assert.ok(Number.isInteger(found.import.offset) && found.import.offset >= 0);
    assert.ok(found.signature.includes('filter'), found.signature);
    assert.ok(filter.items.every((x) => x.name.toLowerCase().startsWith('fil')), JSON.stringify(filter.items.map((x) => x.name)));
    const append = (await ask('xs.')).items.find(item => item.name === 'appendAll');
    assert.ok(append?.imported && !append.import && append.signature.includes('array<T>.appendAll('));
    const second = (await ask('xs.sec')).items.find((x) => x.name === 'second');
    assert.ok(second && second.imported === true && second.module.endsWith('/lib.ab') && !('import' in second), JSON.stringify(second));
    const trim = (await ask('s.tri')).items.find((x) => x.name === 'trim');
    assert.ok(trim && trim.module === 'abla/text' && trim.imported === true && !('import' in trim), JSON.stringify(trim)); // (the prelude: no import)
    const box = (await ask('box.tw')).items;
    assert.deepEqual(box.map(x => x.name), ['twice', 'twoMore']);
    const twice = box.find((x) => x.name === 'twice');
    assert.ok(twice && twice.imported === true, JSON.stringify(twice));
    // After the import is written, the same name is imported (the document changes, the revision with it).
    await succeeded(s, 'document/open', { uri: uri(main), version: 1, text: head.replace('import "abla/io"\n', 'import "abla/io"\nimport "abla/array/query"\n') + body });
    const b = await s.analyze();
    const withImport = (await s.rpc('query/members', { uri: uri(main), offset: (head + 'import "abla/array/query"\n').length + body.indexOf('xs.fil') + 6, revision: (await s.analyze()).revision })).result;
    const again = withImport === null ? undefined : withImport.items.find((x) => x.name === 'filter');
    assert.ok(again && again.imported === true && !('import' in again), JSON.stringify(withImport));
    assert.ok(b.revision !== a.revision);
    // Not after a `.`: nothing to list.
    assert.equal((await s.rpc('query/members', { uri: uri(main), offset: 3, revision: (await s.analyze()).revision })).result, null);
    await s.close();
    // The prelude admits individual names. Other methods in the same modules need an import.
    for (const [module, name, prefix, call] of [
        ['text', 'lines', '.lin', 'fun count(s: string): int = s.lin().size'],
        ['text', 'getOrNull', '.getOr', 'fun byte(s: string): int? = s.getOr(0)'],
        ['array', 'getOrNull', '.getOr', 'fun hasItem(xs: array<int>): bool = xs.getOr(0) != null'],
        ['integer', 'addChecked', '.addC', 'fun inc(n: int): int? = n.addC(1)'],
    ]) {
        const source = '// 💡\nimport "abla/http"\n' + call + '\nfun main: int = 0\n';
        const project = fixture(`member-import-${mode}-${module}-${name}`, { 'main.ab': source },
            'name = "analysis-fixture"\nentry = "main.ab"\nvisibility = "imports"\n');
        const file = path.join(project, 'main.ab');
        const service = await start(project, { mode });
        const lookup = async (text) => {
            const snapshot = await service.analyze();
            const offset = bytes(text.slice(0, text.indexOf(prefix) + prefix.length));
            const result = await succeeded(service, 'query/members', { uri: uri(file), offset, revision: snapshot.revision });
            return result.items.find(item => item.name === name);
        };
        const item = await lookup(source);
        assert.equal(item.imported, false, name);
        assert.deepEqual(item.import, { offset: bytes(source.slice(0, source.indexOf('fun '))), newText: `import "abla/${module}"\n` });
        const body = Buffer.from(source.replace(prefix, '.' + item.name));
        const { offset, newText } = item.import;
        const fixed = Buffer.concat([body.subarray(0, offset), Buffer.from(newText), body.subarray(offset)]).toString();
        await succeeded(service, 'document/open', { uri: uri(file), version: 1, text: fixed });
        const visible = await lookup(fixed);
        assert.ok(visible.imported && !visible.import);
        assert.deepEqual(doc(await service.analyze(), file).diagnostics.filter(d => d.code.startsWith('E_')), []);
        await service.close();
    }
}

// An open document the entry does not import answers queries from its own analysis (the one typed on its own, graphSideIndexFor): after an idle
// analyze its answer carries the symbols and occurrences, query/definition names a declaration in another module, query/hover has the type,
// query/references the uses, query/members the extensions. A second outside document takes the held entry's place and the first is typed again
// when asked; a change to the text is typed anew.
async function outsideQueries(mode) {
    const files = {
        'main.ab': 'import "dep.ab"\nfun main: int = answer()\n',
        'dep.ab': 'fun answer: int = 42\nclass Box(val n: int)\nfun Box.twice(): int = n * 2\n',
        'other.ab': 'import "dep.ab"\nfun helper(b: Box): int = b.n + answer()\nfun total(): int {\n    val bx = Box(3)\n    return helper(Box(1)) + helper(Box(2)) + bx.tw\n}\n',
        'third.ab': 'import "dep.ab"\nfun third: int = answer()\n',
        'lone.ab': 'import "dep.ab"\nfun lone(): int = answer() + Box(1).n\n',
    };
    const p = fixture(`outside-queries-${mode}`, files);
    const s = await start(p, { mode });
    const main = await s.analyze();
    const other = uri(path.join(p, 'other.ab'));
    const third = uri(path.join(p, 'third.ab'));
    const open = async (file, text) => succeeded(s, 'document/open', { uri: uri(path.join(p, file)), version: 1, text });
    await open('other.ab', files['other.ab']);
    await open('third.ab', files['third.ab']);
    const offsetOf = (text, marker, extra = 0) => Buffer.byteLength(text.slice(0, text.indexOf(marker) + extra), 'utf8');
    const ask = async (method, file, marker, extra = 0, revision = undefined) => {
        const a = await s.analyze();
        return (await s.rpc(method, { uri: uri(path.join(p, file)), offset: offsetOf(files[file], marker, extra), revision: revision ?? a.revision })).result;
    };
    // The document the entry has no analysis of: not typed until something asks.
    assert.equal(doc(main, path.join(p, 'other.ab')), undefined, 'nothing carries other.ab before it is open');
    let definition = await ask('query/definition', 'other.ab', 'answer()', 1);
    assert.equal(definition.value.name, 'answer');
    assert.ok(definition.value.uri.endsWith('/dep.ab'), JSON.stringify(definition.value));
    definition = await ask('query/definition', 'other.ab', 'helper(Box(1))', 1);
    assert.equal(definition.value.name, 'helper');
    assert.ok(definition.value.uri.endsWith('/other.ab'));
    const hover = await ask('query/hover', 'other.ab', 'b.n', 2);
    assert.equal(hover.value.symbol.name, 'n');
    assert.ok(hover.value.type !== '');
    const refs = await ask('query/references', 'other.ab', 'helper(Box(1))', 1);
    assert.ok(refs.value.filter((l) => l.uri === other).length >= 2, JSON.stringify(refs.value));
    const members = await ask('query/members', 'other.ab', 'bx.tw', 'bx.tw'.length);
    assert.ok(members.items.some((x) => x.name === 'twice' && x.imported === true), JSON.stringify(members));
    // The answer carries the typed document's symbols and occurrences once it is typed.
    const typed = await s.analyze();
    const carried = doc(typed, path.join(p, 'other.ab'));
    assert.ok(carried.symbols.some((x) => x.name === 'helper') && carried.occurrences.length > 5, JSON.stringify(carried.symbols.length));
    // Another outside document takes the held entry's place; the first is typed again when asked.
    const second = await ask('query/definition', 'third.ab', 'answer()', 1);
    assert.ok(second.value.uri.endsWith('/dep.ab'));
    const again = await ask('query/definition', 'other.ab', 'helper(Box(2))', 1);
    assert.equal(again.value.name, 'helper');
    // A document the entry's graph has stays on the entry's analysis.
    const inGraph = await ask('query/definition', 'main.ab', 'answer()', 1);
    assert.ok(inGraph.value.uri.endsWith('/dep.ab'));
    // A change to the text is typed anew.
    const changed = files['other.ab'].replace('helper(Box(2))', 'helper(Box(4))');
    await succeeded(s, 'document/change', { uri: other, version: 2, text: changed });
    const a = await s.analyze();
    const moved = (await s.rpc('query/definition', { uri: other, offset: Buffer.byteLength(changed.slice(0, changed.indexOf('helper(Box(4))') + 1), 'utf8'), revision: a.revision })).result;
    assert.equal(moved.value.name, 'helper');
    // query/document: the analysis of one document with its symbols and occurrences, typed on its own for a workspace file that is not open
    // and the graph does not reach (lone.ab), the entry's own for one in the graph, and the open outside ones.
    const asked = async (file) => (await s.rpc('query/document', { uri: uri(path.join(p, file)), revision: (await s.analyze()).revision })).result.document;
    const lone = await asked('lone.ab');
    assert.ok(lone.symbols.some((x) => x.name === 'lone'), JSON.stringify(lone.symbols.map((x) => x.name)));
    assert.ok(lone.occurrences.some((o) => o.name === 'answer' && o.declarationId.includes('/dep.ab') && o.declarationId.includes('answer')), JSON.stringify(lone.occurrences));
    assert.ok((await asked('main.ab')).occurrences.length > 0);
    assert.ok((await asked('other.ab')).symbols.some((x) => x.name === 'total'));
    // A definition in a file nothing has open is answered too.
    const unopened = (await s.rpc('query/definition', { uri: uri(path.join(p, 'lone.ab')), offset: Buffer.byteLength(files['lone.ab'].slice(0, files['lone.ab'].indexOf('answer()') + 1), 'utf8'), revision: (await s.analyze()).revision })).result;
    assert.equal(unopened.value.name, 'answer');
    // A document that is not open has no analysis of its own.
    const closed = (await s.rpc('query/definition', { uri: uri(path.join(p, 'dep.ab')), offset: 5, revision: (await s.analyze()).revision })).result;
    assert.equal(closed.value.name, 'answer');
    await s.close();
}

async function outsideNavigationCoverage(mode) {
    const files = {
        'main.ab': 'import "./layout.ab"\nfun main: int = measure()\n',
        'layout.ab': 'fun measure(): int = 1\n',
        'paint.ab': '// café 😀\nclass Hit(val kind: string)\n',
        'layout-test.ab': 'import "./layout.ab"\nimport "./paint.ab"\nfun probe(): string {\n    val n = measure()\n    Hit("press").kind\n}\n',
    };
    const p = fixture('outside-navigation-' + mode, files);
    const s = await start(p, { mode });
    const main = path.join(p, 'main.ab');
    const other = path.join(p, 'layout-test.ab');
    const otherUri = uri(other);
    const ask = async (method, file, name, revision) => {
        const offset = bytes(files[file].slice(0, files[file].indexOf(name) + 1));
        return (await s.rpc(method, { uri: uri(path.join(p, file)), offset, revision })).result;
    };
    try {
        await s.analyze();
        await succeeded(s, 'document/open', { uri: otherUri, version: 1, text: files['layout-test.ab'] });
        const projected = (await s.rpc('analyze', { roots: [main], fields: ['diagnostics'] })).result;
        assert.equal(doc(projected, other).syntaxOnly, true);
        const snapshot = await s.analyze();
        assert.equal(doc(snapshot, other).syntaxOnly, undefined, 'deferred analysis typed the side file');

        const references = await ask('query/references', 'layout.ab', 'measure', snapshot.revision);
        assert.equal(references.referencesIncomplete, true, 'the selected entry does not include the open test caller');
        assert.ok(!references.value.some(location => location.uri === otherUri));

        const source = { uri: uri(path.join(p, 'paint.ab')), text: files['paint.ab'] };
        for (const method of ['query/definition', 'query/hover', 'query/references']) {
            const result = await ask(method, 'layout-test.ab', 'kind', snapshot.revision);
            assert.ok(result.sources.some(value => value.uri === source.uri && value.text === source.text), method);
            const target = method === 'query/definition' ? result.value : method === 'query/hover' ? result.value.symbol : null;
            if (target !== null) {
                const expected = bytes(files['paint.ab'].slice(0, files['paint.ab'].indexOf('kind')));
                assert.equal(target.selectionRange.start, expected, method);
            }
        }

        const broken = files['layout-test.ab'].replace('measure()', 'missingLayoutName');
        await succeeded(s, 'document/change', { uri: otherUri, version: 2, text: broken });
        await s.analyze();
        const checked = await s.analyze();
        const diagnostic = doc(checked, other).diagnostics.find(value => value.message.includes('identifier:missingLayoutName'));
        const start = bytes(broken.slice(0, broken.indexOf('missingLayoutName')));
        assert.deepEqual(diagnostic?.range, { start, end: start + 'missingLayoutName'.length });
    } finally {
        await s.close();
    }
}

// A field of a `resource class` is a symbol at its name, as the field of any class is: its selection range is the name (a rename edits it, a
// definition goes there, a hover names it), not the empty place at the start of the class.
async function resourceFields(mode) {
    const main = [
        'resource class Pool(',
        '    val size: int,',
        '    // the next ones',
        '    var used: int = 0,',
        ') {',
        '    fun drop(): void {',
        '        used = 0',
        '    }',
        '}',
        'fun main: int {',
        '    val pool = Pool(3)',
        '    return pool.size + pool.used',
        '}',
        '',
    ].join('\n');
    const p = fixture(`resource-fields-${mode}`, { 'main.ab': main });
    const s = await start(p, { mode });
    const a = await s.analyze();
    noErrors(a);
    const d = doc(a, path.join(p, 'main.ab'));
    const bytes = Buffer.from(d.text);
    for (const name of ['size', 'used']) {
        const symbol = d.symbols.find((x) => x.name === name && /field/.test(x.id));
        assert.ok(symbol, `${name} is a field`);
        assert.equal(bytes.subarray(symbol.selectionRange.start, symbol.selectionRange.end).toString(), name);
        assert.ok(symbol.selectionRange.start > bytes.indexOf('('), `${name} is after the class's opening bracket`);
    }
    await s.close();
}

// The names of a body the typed analysis leaves unresolved, a generic function nothing instantiates here, are resolved as the language scopes
// them: a parameter, a local, a `for` variable and a lambda parameter, and the uses of each, name their declaration (so hover, definition,
// references and a rename have an answer there). A name after a `.`, a call's name (`render(item)`) and the label of a named argument are not looked up.
async function genericBodies(mode) {
    const main = [
        'fun <T> each(items: array<T>, var render: FnMut(T) -> int): int {',
        '    var total = 0',
        '    for (item in items) total += render(item)',
        '    val twice = { n: int -> n + total }',
        '    return twice(total)',
        '}',
        'fun use(total: int): int = total',
        'fun main: int {',
        '    val total = 1',
        '    return use(total = total)',
        '}',
        '',
    ].join('\n');
    const p = fixture(`generic-bodies-${mode}`, { 'main.ab': main });
    const s = await start(p, { mode });
    const a = await s.analyze();
    noErrors(a);
    const d = doc(a, path.join(p, 'main.ab'));
    const bytes = Buffer.from(d.text);
    const occurrencesOf = (name, from, to) => d.occurrences.filter((o) => o.name === name && o.range.start >= Buffer.byteLength(d.text.slice(0, d.text.indexOf(from)), 'utf8') && o.range.start < Buffer.byteLength(d.text.slice(0, d.text.indexOf(to)), 'utf8'));
    const body = (name) => occurrencesOf(name, 'fun <T> each', 'fun use');
    const kinds = (name) => new Set(body(name).filter((o) => o.declarationId !== undefined).map((o) => o.declarationId.split('#').pop().split('/').pop()));
    // Every use inside `each` names its declaration.
    for (const [name, declared] of [['items', /(param|parameter:\d+):items$/], ['item', /for:item$/], ['n', /(lambda|parameter):n$/], ['total', /local:total$/]]) {
        const uses = body(name);
        assert.ok(uses.length >= 2, `${name} is written in each`);
        for (const o of uses) assert.ok(o.declarationId !== undefined && declared.test(o.declarationId), `${name} at ${o.range.start}: ${o.declarationId}`);
    }
    // In main, `use(total = total)`: the label names nothing, the value is the local.
    const mains = d.occurrences.filter((o) => o.name === 'total' && o.range.start > bytes.indexOf('fun main'));
    const unresolved = mains.filter((o) => o.declarationId === undefined);
    assert.equal(unresolved.length, 1, JSON.stringify(mains));
    assert.equal(bytes.subarray(unresolved[0].range.end, unresolved[0].range.end + 3).toString(), ' = ', 'the label of the named argument is the one left');
    assert.equal(mains.filter((o) => o.declarationId !== undefined && /local:total$/.test(o.declarationId)).length, 2, JSON.stringify(mains));
    await s.close();
}

// The name of a `$name` in a template is a use of that name like any other: it has an occurrence with the declaration's id, so that a find
// of references and a rename cover it (before, the `$plain` of "$plain-${plain}" was left out and the renamed program did not build).
async function templateNames(mode) {
    {
        const input = 'import "api.ab"\nfun main: int = sumFares(100)\n';
        const p = fixture('template-typo-' + mode, {
            'main.ab': input, 'api.ab': 'export import "lib.ab"\n',
            'lib.ab': 'fun <T> sumFare(n: T): T = n\n',
        });
        const s = await start(p, {mode});
        const a = await s.analyze();
        const [typo] = doc(a, path.join(p, 'main.ab')).diagnostics;
        assert.ok(typo.help?.some(line => line.includes('did you mean `sumFare`?')), JSON.stringify(typo));
        assert.ok(typo.fixes?.some(fix => fix.edits.some(edit => edit.newText === 'sumFare')), JSON.stringify(typo));
        await s.close();
    }
    const main = [
        'val scope = "g"',
        'fun main: int {',
        '    var plain = "x"',
        '    plain = "$plain-${plain}"',
        '    val key = "$scope::$plain"',
        '    return key.size',
        '}',
        '',
    ].join('\n');
    const p = fixture(`template-names-${mode}`, { 'main.ab': main });
    const s = await start(p, { mode });
    const a = await s.analyze();
    noErrors(a);
    const d = doc(a, path.join(p, 'main.ab'));
    const uses = (name) => d.occurrences.filter((o) => o.name === name && o.range.start > Buffer.byteLength('val scope = "g"\nfun main', 'utf8'));
    // plain: the declaration, the assignment target, `$plain`, `${plain}`, `$plain` again.
    const plain = uses('plain');
    assert.equal(plain.length, 5, JSON.stringify(plain.map((o) => o.range.start)));
    assert.ok(plain.every((o) => o.declarationId !== undefined && /local:plain$/.test(o.declarationId)), JSON.stringify(plain));
    const scope = d.occurrences.filter((o) => o.name === 'scope');
    assert.equal(scope.length, 2);
    assert.ok(scope.every((o) => o.declarationId !== undefined && o.declarationId.includes('scope')), JSON.stringify(scope));
    // Hover and references see the `$name` too.
    const dollar = d.text.indexOf('$plain-') + 1;
    const refs = (await s.rpc('query/references', { uri: d.uri, offset: Buffer.byteLength(d.text.slice(0, dollar), 'utf8'), revision: a.revision })).result.value;
    assert.equal(refs.length, 5, JSON.stringify(refs));
    await s.close();
}

// A module with a private function has its names rewritten with a prefix that spells the module's path relative to the file typed as the
// entry, so a file typed on its own from another directory names the module's declarations by other offsets than the entry's analysis did.
// A type of that module written in the outside file still names its declaration.
async function outsideRewrittenTypes(mode) {
    const files = {
        'main.ab': 'import "lib.ab"\nfun main: int = visible()\n',
        'lib.ab': 'private fun hidden(): int = 1\n\nfun visible(): int = hidden()\n\ninterface Svc {\n    fun a(): int\n}\nclass Impl(var next: int) : Svc {\n    fun a(): int = next\n}\nfun makeImpl(): Impl = Impl(1)\n',
        'a/b/side.ab': 'import "../../lib.ab"\nfun other(): int {\n    var s: Svc = makeImpl()\n    val r = Impl(2)\n    r.next = 3\n    return visible() + r.next + r.a()\n}\n',
    };
    const p = fixture(`outside-rewritten-${mode}`, files);
    // No manifest: the entry is named to the analysis (the rewrite's prefix is then relative to the entry's directory).
    fs.rmSync(path.join(p, 'abla.toml'));
    const s = await start(p, { mode });
    await s.rpc('analyze', { roots: [path.join(p, 'main.ab')] });
    await succeeded(s, 'document/open', { uri: uri(path.join(p, 'a/b/side.ab')), version: 1, text: files['a/b/side.ab'] });
    await s.analyze();
    const a = await s.analyze();
    const d = doc(a, path.join(p, 'a/b/side.ab'));
    assert.ok(d !== undefined && d.occurrences.length >= 10, 'the outside file is typed');
    // The type, the function, the field and the method of the module, as the entry's analysis names them.
    for (const [name, count] of [['Svc', 1], ['Impl', 1], ['makeImpl', 1], ['visible', 1], ['next', 2], ['a', 1]]) {
        const uses = d.occurrences.filter((o) => o.name === name);
        assert.equal(uses.length, count, `${name}: ${JSON.stringify(uses)}`);
        for (const o of uses) assert.ok(o.declarationId !== undefined && /lib\.ab[#:]/.test(o.declarationId), `${name}: ${JSON.stringify(o)}`);
    }
    await s.close();
}

// A delegated property (`var text: string by TVar("")`) is a field like any other for the editor: its declaration, a read, and the target of
// an assignment, `trail.text = v` (which the delegate's rewrite makes a setValue call), name the field, so a rename covers all of them.
async function inferredDetails(mode) {
    const main = [
        'fun half(x: int) = x / 2',
        'fun label(n: int) = "n$n"',
        'fun written(x: int): int = x',
        'fun flip(x: int) = x',
        'fun <T> pick(a: T, b: T) = a',
        'fun nothing() { }',
        'class Box<T>(val item: T) {',
        '    fun first() = item',
        '    fun size() = 3',
        '    fun wrap() = Box(item)',
        '}',
        'class Plain(val n: int) {',
        '    fun twice() = n * 2',
        '}',
        'fun main: int {',
        '    val b = Box(1)',
        '    val z = flip(3)',
        '    return half(8) + label(2).size + written(1) + pick(1, 2) + b.first() + b.size() + Plain(2).twice()',
        '}',
        '',
    ].join('\n');
    const p = fixture(`inferred-details-${mode}`, { 'main.ab': main });
    const s = await start(p, { mode });
    const a = await s.analyze();
    noErrors(a);
    const d = doc(a, path.join(p, 'main.ab'));
    const detail = (name) => d.symbols.filter((x) => x.name === name && x.kind === 'function').map((x) => x.detail);
    assert.deepEqual(detail('half'), ['fun int']);
    assert.deepEqual(detail('flip'), ['fun int']);
    assert.deepEqual(detail('label'), ['fun string']);
    assert.deepEqual(detail('written'), ['fun int']);
    assert.deepEqual(detail('twice'), ['fun int']);
    assert.deepEqual(detail('size'), ['fun int']);
    // A generic's own body, typed with its type parameters: the detail says `T`, not what one instance of it gave.
    assert.deepEqual(detail('first'), ['fun T']);
    assert.deepEqual(detail('pick'), ['fun T']);
    assert.deepEqual(detail('wrap'), ['fun Box<T>']);
    // An edit of a body changes what the checker infers: the detail follows it (the edit is not replayed).
    const file = path.join(p, 'main.ab');
    await succeeded(s, 'document/open', { uri: uri(file), version: 1, text: main });
    noErrors(await s.analyze());
    await succeeded(s, 'document/change', { uri: uri(file), version: 2, text: main.replace('fun flip(x: int) = x', 'fun flip(x: int) = "s"') });
    const after = await s.analyze();
    assert.deepEqual(doc(after, file).symbols.filter((x) => x.name === 'flip').map((x) => x.detail), ['fun string'], JSON.stringify(errors(after)));
    await s.close();
}

async function delegatedFields(mode) {
    const main = [
        'class Slot(var current: string) {',
        '    fun getValue(): string = current',
        '    fun setValue(next: string): void {',
        '        current = next',
        '    }',
        '}',
        'class Tally(var current: int) {',
        '    fun getValue(): int = current',
        '    fun setValue(next: int): void {',
        '        current = next',
        '    }',
        '}',
        '',
        'fun fill(value: string, var handler: FnMut(string) -> void): int {',
        '    handler(value)',
        '    return value.size',
        '}',
        '',
        'class Trail(var text: string by Slot(""), var count: int by Tally(0), var plain: int) {',
        '    fun bump(): int {',
        '        count += 1',
        '        val set = fill(text, { value -> text = value })',
        '        return count + plain + set',
        '    }',
        '}',
        '',
        'fun mark(var trail: Trail): int {',
        '    trail.text = "${trail.text}a"',
        '    trail.count += 1',
        '    trail.plain = 2',
        '    return trail.count + trail.plain + trail.text.size',
        '}',
        '',
        'fun main: int {',
        '    var trail = Trail(1)',
        '    return mark(trail) + trail.bump()',
        '}',
        '',
    ].join('\n');
    const p = fixture(`delegated-fields-${mode}`, { 'main.ab': main });
    const s = await start(p, { mode });
    const a = await s.analyze();
    noErrors(a);
    const d = doc(a, path.join(p, 'main.ab'));
    for (const [name, count] of [['text', 6], ['count', 5], ['plain', 4]]) {
        const uses = d.occurrences.filter((o) => o.name === name);
        assert.equal(uses.length, count, `${name}: ${JSON.stringify(uses.map((o) => [o.range.start, o.declarationId]))}`);
        assert.ok(uses.every((o) => o.declarationId !== undefined && /field:/.test(o.declarationId)), `${name}: ${JSON.stringify(uses)}`);
        assert.equal(new Set(uses.map((o) => o.declarationId)).size, 1, name);
    }
    await s.close();
}

// An enum's cases are symbols of its type, as a class's fields are (an editor lists them for `Button.` and finds, hovers and renames
// them): each use of `Button.Ghost` names its case, and `value`, `fromValue` and `"$b"` need no symbol of their own.
async function enumCases(mode) {
    const main = [
        'enum Button { Sm, Md = 5, Ghost }',
        'type Meters = f64',
        'fun Button.label(): string = when (this) {',
        '    Button.Sm -> "small"',
        '    Button.Md -> "medium"',
        '    Button.Ghost -> "ghost"',
        '}',
        'fun main: int {',
        '    val b = Button.Ghost',
        '    val read = Button.fromValue(5)',
        '    return b.value + (if (read == null) 0 else read.value) + "$b ${b.label()}".size',
        '}',
        '',
    ].join('\n');
    const p = fixture(`enum-cases-${mode}`, { 'main.ab': main });
    const s = await start(p, { mode });
    const a = await s.analyze();
    noErrors(a);
    const d = doc(a, path.join(p, 'main.ab'));
    for (const name of ['Sm', 'Md', 'Ghost']) {
        const symbol = d.symbols.find((x) => x.name === name && /field/.test(x.id));
        assert.ok(symbol, `${name} is a symbol of the enum`);
        const uses = occurrence(d, name).filter((o) => d.text[o.range.start - 1] === '.');
        assert.ok(uses.length >= 1, `a use of ${name}`);
        for (const o of uses) assert.equal(o.declarationId, symbol.id, `a use of ${name} names it`);
        const hover = (await s.rpc('query/hover', { uri: d.uri, offset: uses[0].range.start })).result.value;
        assert.equal(hover.symbol.name, name);
        const refs = (await s.rpc('query/references', { uri: d.uri, offset: uses[0].range.start })).result.value;
        assert.ok(refs.length >= uses.length, `references of ${name}`);
    }
    const type = d.symbols.find((x) => x.name === 'Button' && x.topLevel);
    assert.ok(type, 'the enum is a symbol');
    // An editor draws an enum as an enum: its symbol is `enum` (the parser makes it a nominal `type` with variants), a nominal scalar stays `type`.
    assert.equal(type.kind, 'enum');
    assert.equal(d.symbols.find((x) => x.name === 'Meters' && x.topLevel).kind, 'type');
    await s.close();
}

// `for (i, x in xs)`: `i` and `x` are symbols of their own with their uses, and the counter the parser makes is nobody's symbol.
async function forIndex(mode) {
    const main = [
        'fun main: int {',
        '    var t = 0',
        '    for (i, x in [3, 4]) {',
        '        t += i * x',
        '    }',
        '    for (j, y in [1]) t += j + y',
        '    for (k, z in 9 downTo 0 step 3) t += k + z',
        '    return t',
        '}',
        '',
    ].join('\n');
    const p = fixture(`for-index-${mode}`, { 'main.ab': main });
    const s = await start(p, { mode });
    const a = await s.analyze();
    noErrors(a);
    const d = doc(a, path.join(p, 'main.ab'));
    assert.ok(!d.symbols.some((x) => x.name.startsWith('abla ') || x.name.startsWith('__abla')), 'the counter is not a symbol');
    for (const name of ['i', 'x', 'j', 'y', 'k', 'z']) {
        const symbol = d.symbols.find((x) => x.name === name);
        assert.ok(symbol, `${name} is a symbol`);
        const uses = occurrence(d, name);
        assert.ok(uses.length >= 2, `${name} has its declaration and a use`);
        for (const o of uses) assert.equal(o.declarationId, symbol.id, `every ${name} names the one declared`);
    }
    const use = occurrence(d, 'i').find((o) => d.text.slice(o.range.start - 3, o.range.start) === '+= ');
    const hover = (await s.rpc('query/hover', { uri: d.uri, offset: use.range.start })).result.value;
    assert.equal(hover.symbol.name, 'i');
    const refs = (await s.rpc('query/references', { uri: d.uri, offset: use.range.start })).result.value;
    assert.equal(refs.length, occurrence(d, 'i').length);
    await s.close();
}

// A symbol carries the comment above its declaration as `documentation`: a `/** ... */` block, or a run of `//` lines with no blank line
// between it and the declaration (annotation lines in between do not end it); constructor fields too.
async function documentation(mode) {
    const main = [
        '/** Adds one.',
        ' * More text.',
        ' */',
        'fun inc(n: int): int = n + 1',
        '',
        '// A line comment',
        '// over two lines.',
        'fun dec(n: int): int = n - 1',
        '',
        '// separated by a blank line',
        '',
        'fun plain(): int = 0',
        '',
        '/** A class. */',
        'class Box(',
        '    /** The held value. */',
        '    val value: int,',
        '    val bare: int',
        ') {',
        '    /** Doubles. */',
        '    fun twice(): int = value * 2',
        '    fun same(): int = value',
        '}',
        '',
        '/** Annotated. */',
        '@noinline',
        'fun annotated(): int = 1',
        '',
        '/** Parameter example. */',
        'fun withDocs(',
        '    /** The first operand. */',
        '    left: int,',
        '    // The second operand.',
        '    right: int = 2',
        '): int = left + right',
        '',
        'fun <T> mapArgs(items: Map<string, array<T>>, transform: (T) -> T): int = 0',
        '',
        '/** A private helper. */',
        'private fun secret(): int = 3',
        '',
        'fun main: int = inc(1) + dec(2) + plain() + annotated() + Box(1, 2).twice()',
        '',
    ].join('\n');
    const p = fixture(`documentation-${mode}`, { 'main.ab': main });
    const s = await start(p, { mode });
    const a = await s.analyze();
    noErrors(a);
    const d = doc(a, path.join(p, 'main.ab'));
    const docOf = (name) => d.symbols.find((x) => x.name === name)?.documentation;
    assert.equal(docOf('inc'), 'Adds one.\nMore text.');
    assert.equal(docOf('dec'), 'A line comment\nover two lines.');
    assert.equal(docOf('plain'), undefined, 'a blank line ends the comment');
    assert.equal(docOf('Box'), 'A class.');
    assert.equal(docOf('value'), 'The held value.');
    assert.equal(docOf('bare'), undefined);
    assert.equal(docOf('twice'), 'Doubles.');
    assert.equal(docOf('same'), undefined);
    assert.equal(docOf('annotated'), 'Annotated.');
    assert.equal(docOf('main'), undefined);
    const symbolOf = (name) => d.symbols.find((x) => x.name === name);
    assert.equal(symbolOf('inc').signature, 'fun inc(n: int): int');
    assert.equal(symbolOf('secret').signature, 'private fun secret(): int');
    assert.equal(docOf('secret'), 'A private helper.');
    assert.equal(symbolOf('twice').signature, 'fun twice(): int');
    assert.equal(symbolOf('annotated').signature, '@noinline\nfun annotated(): int');
    assert.equal(symbolOf('withDocs').signature, [
        'fun withDocs(',
        '    /** The first operand. */',
        '    left: int,',
        '    // The second operand.',
        '    right: int = 2',
        '): int',
    ].join('\n'));
    assert.deepEqual(symbolOf('withDocs').parameters, [
        { name: 'left', label: 'left: int', documentation: 'The first operand.' },
        { name: 'right', label: 'right: int = 2', documentation: 'The second operand.' },
    ]);
    assert.equal(docOf('left'), 'The first operand.');
    assert.equal(docOf('right'), 'The second operand.');
    assert.equal(symbolOf('Box').parameters[0].label, 'val value: int');
    assert.equal(symbolOf('Box').parameters[0].documentation, 'The held value.');
    assert.deepEqual(symbolOf('mapArgs').parameters, [
        { name: 'items', label: 'items: Map<string, array<T>>' },
        { name: 'transform', label: 'transform: (T) -> T' },
    ]);
    // the standard library's and the built-ins' comments come with their declarations
    const stub = a.documents.find((x) => x.uri.endsWith('/stdlib/abla/builtins/declarations.ab'));
    assert.equal(stub.symbols.find((x) => x.name === 'append').documentation, 'Adds `value` at the end.');
    assert.equal(stub.symbols.find((x) => x.name === 'size' && x.kind === 'property').documentation.length > 0, true);
    // hover returns the symbol, so it carries the documentation
    const call = d.occurrences.find((o) => o.name === 'inc' && o.declarationId);
    const hover = (await s.rpc('query/hover', { uri: d.uri, offset: call.range.start })).result.value;
    assert.equal(hover.symbol.documentation, 'Adds one.\nMore text.');
    assert.equal(hover.symbol.signature, 'fun inc(n: int): int');
    assert.deepEqual(hover.symbol.parameters, [{ name: 'n', label: 'n: int' }]);
    assert.equal('documentationSpan' in hover.symbol, false);
    assert.equal('documentationSpan' in symbolOf('withDocs').parameters[0], false);

    // A diagnostics-only response projection still refreshes the text used by hover.
    // Exercise shifted UTF-8 offsets and an overlay whose docs differ from disk.
    const edited = '// café 😀\n\n' + main.replace('Adds one.', 'Adds one (overlay).');
    await s.rpc('document/open', { uri: d.uri, version: 1, text: edited });
    const projected = (await s.rpc('analyze', { fields: ['diagnostics'] })).result;
    assert.equal('symbols' in doc(projected, path.join(p, 'main.ab')), false);
    const offset = bytes(edited.slice(0, edited.indexOf('inc(1)')));
    const query = { uri: d.uri, offset, revision: projected.revision };
    const editedHover = (await s.rpc('query/hover', query)).result.value;
    assert.equal(editedHover.symbol.documentation, 'Adds one (overlay).\nMore text.');
    const symbolsOnly = (await s.rpc('analyze', { fields: ['symbols'] })).result;
    const editedSymbols = doc(symbolsOnly, path.join(p, 'main.ab')).symbols;
    assert.equal(editedSymbols.find((symbol) => symbol.name === 'inc').documentation,
        editedHover.symbol.documentation);
    await s.rpc('document/close', { uri: d.uri });
    const restored = (await s.rpc('query/hover', { uri: d.uri, offset: call.range.start })).result.value;
    assert.equal(restored.symbol.documentation, hover.symbol.documentation);
    await s.close();
}

async function projections() {
    let p = fixture('projections', { 'main.ab': '// café 😀\nimport "dep.ab"\nfun main: int = answer()\n', 'dep.ab': 'fun answer: int = 42\n' });
    let s = await start(p);
    const full = await s.analyze();
    const without = (object, drop) => Object.fromEntries(Object.entries(object).filter(([k]) => !drop.includes(k)));
    for (const fields of [[], ['diagnostics', 'symbols'], ['occurrences'], ['symbols', 'occurrences', 'diagnostics']]) {
        const result = (await s.rpc('analyze', { fields })).result;
        assert.deepEqual(result.fields, fields);
        assert.deepEqual(without(result, ['fields', 'documents']), without(full, ['documents']));
        assert.equal(result.documents.length, full.documents.length);
        full.documents.forEach((original, index) => {
            const keep = ['uri', 'version', 'text', 'imports', ...fields];
            assert.deepEqual(result.documents[index], Object.fromEntries(Object.entries(original).filter(([k]) => keep.includes(k))), JSON.stringify(fields));
        });
    }
    // Projection does not poison the full internal cache or subsequent full export.
    assert.deepEqual(await s.analyze(), full);
    const main = doc(full, path.join(p, 'main.ab'));
    const target = occurrence(main, 'answer')[0];
    const result = (await s.rpc('query/definition', { uri: uri(path.join(p, 'main.ab')), offset: target.range.start, revision: full.revision })).result;
    assert.equal(result.value.uri, uri(path.join(p, 'dep.ab')));
    for (const fields of [null, 'symbols', ['unknown'], ['symbols', 'symbols'], [1]]) {
        assert.equal(code(await s.rpc('analyze', { fields })), 'invalid_params', JSON.stringify(fields));
    }
    await s.close();
    p = fixture('projection-ct', { 'main.ab': 'val pending = #42\nfun main: int = pending\n' });
    s = await start(p);
    const a = await s.analyze();
    const b = (await s.rpc('analyze', { fields: ['diagnostics', 'symbols'] })).result;
    assert.deepEqual(b.pending, a.pending);
    assert.equal(b.complete, false);
    assert.ok(b.pending);
    await s.close();
}

// A call with named, defaulted or mixed arguments is the call it names (#814): the compiler's own temporaries
// (`__abla_named_<offset>_<n>`, ...) are not in the source and must not take its span. One of them once did when its
// name was as long as the call's, so the callee lost its declaration (and go-to-definition and hover with it): the
// callees here have every name length from 10 to 30, in named, defaulted and mixed calls and in a constructor's.
async function namedCalls() {
    const names = [];
    for (let length = 10; length <= 30; length++) names.push('f' + 'x'.repeat(length - 1));
    const dep = [
        'fun box(width: int, height: int = 2, label: string = "x"): int = width * height',
        'class Point(val x: int, val y: int = 0)',
        ...names.map((name) => `fun ${name}(): int = 3`),
        '',
    ].join('\n');
    const lines = ['import "dep.ab"', 'fun main: int {'];
    names.forEach((name, index) => {
        lines.push(`    val named${index} = box(height = 1, width = ${name}())`);
        lines.push(`    val defaulted${index} = box(${name}())`);
        lines.push(`    val mixed${index} = box(${name}(), label = "y")`);
        lines.push(`    val point${index} = Point(y = ${name}(), x = 1)`);
    });
    lines.push('    0', '}', '');
    const p = fixture('named-calls', { 'main.ab': lines.join('\n'), 'dep.ab': dep });
    const s = await start(p);
    const a = await s.analyze();
    noErrors(a);
    const document = doc(a, path.join(p, 'main.ab'));
    const dependency = doc(a, path.join(p, 'dep.ab'));
    assert.deepEqual(document.occurrences.filter((o) => o.name.startsWith('__abla_')), []);
    const check = async (name, symbol, count) => {
        const found = occurrence(document, name);
        assert.equal(found.length, count, `${name}: occurrences`);
        for (const call of found) {
            assert.equal(call.declarationId, symbol.id, `${name} at ${call.range.start}: declarationId`);
            assert.ok(call.type, `${name} at ${call.range.start}: type`);
            const params = { uri: uri(path.join(p, 'main.ab')), offset: call.range.start, revision: a.revision };
            const definition = (await s.rpc('query/definition', params)).result;
            assert.equal(definition.value.uri, uri(path.join(p, 'dep.ab')), `${name} at ${call.range.start}: definition`);
            const hover = (await s.rpc('query/hover', params)).result;
            assert.ok(hover.value.type, `${name} at ${call.range.start}: hover`);
        }
    };
    await check('box', dependency.symbols.find((x) => x.name === 'box'), names.length * 3);
    for (const name of names) await check(name, dependency.symbols.find((x) => x.name === name), 4);
    await s.close();
}

// A long-lived service keeps work between analyses; its answer must still be the answer of a service that has never seen the
// project before, whatever the edits that came in between. Each step is compared byte for byte (the revision, a counter of
// the session's own, aside) with a fresh service given the same open documents.
async function editSequence(mode = 'graph-v1') {
    const files = {
        'main.ab': 'import "util.ab"\nimport "model.ab"\nfun main: int {\n    val m = Model(1)\n    scale(m.value) + extra()\n}\n',
        'util.ab': 'import "model.ab"\nfun scale(value: int): int = value * 2\nfun extra(): int = helper(3)\nprivate fun helper(n: int): int = n + 1\n',
        'model.ab': 'class Model(val value: int) {\n    fun twice(): int = value * 2\n}\n',
    };
    const p = fixture(`edit-sequence-${mode}`, files);
    const at = (file) => path.join(p, file);
    const open = new Map();
    const comparable = (snapshot) => JSON.stringify({ ...snapshot, revision: 0 });
    const cold = async () => {
        const fresh = await start(p, { mode });
        for (const [file, { version, text }] of open) {
            assert.ok(!('error' in await fresh.rpc('document/open', { uri: uri(at(file)), version, text })));
        }
        const answer = await fresh.analyze();
        await fresh.close();
        return comparable(answer);
    };
    const s = await start(p, { mode });
    let version = 0;
    const edit = async (file, text) => {
        version += 1;
        const method = open.has(file) ? 'document/change' : 'document/open';
        assert.ok(!('error' in await s.rpc(method, { uri: uri(at(file)), version, text })), `${method} ${file}`);
        open.set(file, { version, text });
    };
    const close = async (file) => {
        await s.rpc('document/close', { uri: uri(at(file)) });
        open.delete(file);
    };
    const check = async (label) => {
        const incremental = comparable(await s.analyze());
        assert.equal(incremental, await cold(), `${label}: the edited service's answer differs from a fresh service's`);
        const again = comparable(await s.analyze());
        assert.equal(again, incremental, `${label}: a second analysis of the same state differs`);
    };
    await check('before any edit');
    await edit('util.ab', files['util.ab'].replace('value * 2', 'value * 3'));
    await check('a body edit');
    await edit('util.ab', files['util.ab'].replace('value * 2', 'value * 3').replace('(): int = helper', '(): int =\n    helper'));
    await check('a whitespace edit that moves ranges');
    await edit('model.ab', files['model.ab'].replace('Model(val value: int)', 'Model(val value: string)'));
    await check('a type change seen from two files');
    await edit('model.ab', files['model.ab']);
    await check('the type change reverted');
    await edit('main.ab', files['main.ab'].replace('scale(m.value)', 'scale(m.missing)'));
    await check('an error introduced');
    await edit('main.ab', files['main.ab'].replace('scale(m.value)', 'scale(m.twice())'));
    await check('the error fixed another way');
    await edit('util.ab', '// an edit before every range\n' + files['util.ab']);
    await check('a comment added at the top');
    await edit('main.ab', files['main.ab'].replace('import "model.ab"\n', ''));
    await check('an import removed');
    await edit('main.ab', files['main.ab']);
    await check('the import back');
    await edit('model.ab', files['model.ab'] + 'fun more(): int = 1\n');
    await check('a declaration added');
    await close('util.ab');
    await check('an overlay closed');
    fs.writeFileSync(at('model.ab'), files['model.ab'].replace('value * 2', 'value * 5'));
    await close('model.ab');
    await check('a file changed on disk');
    fs.writeFileSync(at('model.ab'), files['model.ab']);
    await s.close();
}

// graph-v2 names a declaration by its module, its container and its name (and a function by its parameter types), not by its offset: an
// edit that moves other declarations leaves their ids alone, and every id a document's occurrences name is one of a symbol's.
async function stableIds() {
    const model = [
        'class Model(val value: int, val label: string) {',
        '    fun twice(): int = value * 2',
        '    fun twice(factor: int): int = value * factor',
        '}',
        '',
    ].join('\n');
    const util = [
        'import "model.ab"',
        'fun scale(value: int): int {',
        '    val doubled = value * 2',
        '    val doubled2 = doubled + 1',
        '    return doubled2',
        '}',
        'fun scale(value: string): string = value',
        'fun total(items: array<int>): int {',
        '    var sum = 0',
        '    for (item in items) sum += item',
        '    val add = { a: int -> a + sum }',
        '    return add(1)',
        '}',
        'fun twice(m: Model): int = m.twice() + m.twice(2)',
        '',
    ].join('\n');
    const main = 'import "util.ab"\nimport "model.ab"\nfun main: int {\n    val m = Model(1, "x")\n    scale(m.value) + total([1, 2]) + twice(m)\n}\n';
    const p = fixture('stable-ids', { 'main.ab': main, 'util.ab': util, 'model.ab': model });
    const ids = (snapshot, file) => doc(snapshot, path.join(p, file)).symbols.map((x) => x.id);
    const s = await start(p, { mode: 'graph-v2' });
    const a = await s.analyze();
    noErrors(a);
    // Every symbol id is unique across the graph, every id an occurrence names is a symbol's, and none carries an offset.
    const all = new Set();
    for (const d of a.documents) for (const symbol of d.symbols) {
        assert.ok(!all.has(symbol.id), `duplicate id ${symbol.id}`);
        all.add(symbol.id);
        assert.ok(symbol.id.startsWith('abla:'), symbol.id);
        assert.ok(!/:\d+:/.test(symbol.id), `an offset in ${symbol.id}`);
    }
    for (const d of a.documents) for (const symbol of d.symbols) if ('containerId' in symbol) assert.ok(all.has(symbol.containerId), `unknown container of ${symbol.id}`);
    let named = 0;
    for (const d of a.documents) for (const o of d.occurrences) if (o.declarationId) {
        named += 1;
        assert.ok(all.has(o.declarationId), `${o.name} names ${o.declarationId}, which no symbol has`);
    }
    assert.ok(named > 20, 'few occurrences name a declaration');
    const modelPath = path.join(p, 'model.ab');
    const utilIds = ids(a, 'util.ab');
    const twice = ids(a, 'model.ab').filter((id) => /\.twice\([^)]*\)$/.test(id));
    assert.equal(twice.length, 2, 'the two overloads of twice have two ids');
    assert.notEqual(twice[0], twice[1]);
    assert.ok(utilIds.filter((id) => /#scale\([^)]*\)$/.test(id)).length === 2, 'the overloads of scale differ');
    // Locals, a loop variable and a lambda parameter are named by their declaration and their name.
    for (const part of ['/param:value', '/local:doubled', '/local:doubled2', '/for:item', '/local:sum', '/lambda:a']) {
        assert.ok(utilIds.some((id) => id.includes(part)), `no symbol with ${part}: ${utilIds.join(' ')}`);
    }
    // A name used from another file resolves to the declaration's id, and the queries answer with it.
    const mainDoc = doc(a, path.join(p, 'main.ab'));
    const scale = mainDoc.occurrences.find((o) => o.name === 'scale');
    assert.ok(scale.declarationId.includes('util.ab#scale('), scale.declarationId);
    const query = (method, offset) => s.rpc(method, { uri: uri(path.join(p, 'main.ab')), offset, revision: a.revision });
    assert.equal((await query('query/definition', scale.range.start)).result.value.id, scale.declarationId);
    assert.equal((await query('query/hover', scale.range.start)).result.value.symbol.id, scale.declarationId);
    const refs = (await query('query/references', scale.range.start)).result.value;
    assert.ok(refs.some((r) => r.uri === uri(path.join(p, 'main.ab'))));
    // Edits that move offsets keep every id: a comment on top of each file, an added declaration before the others, a longer body.
    const before = new Map(a.documents.map((d) => [d.uri, d.symbols.map((x) => x.id)]));
    const open = async (file, text, version) => assert.ok(!('error' in await s.rpc('document/open', { uri: uri(path.join(p, file)), version, text })));
    await open('util.ab', '// a comment before every offset\n' + util.replace('    val doubled = value * 2\n', '    val unused = 1\n    val doubled = value * 2\n'), 1);
    await open('model.ab', 'fun added(): int = 1\n' + model, 1);
    const b = await s.analyze();
    noErrors(b);
    for (const [uriText, was] of before) {
        const now = doc(b, fileURLToPath(uriText)).symbols.map((x) => x.id);
        for (const id of was) assert.ok(now.includes(id), `${id} is not an id after the edit`);
    }
    assert.ok(ids(b, 'util.ab').some((id) => id.includes('/local:unused')));
    // The occurrences in main.ab are those of before (nothing in it changed), so its whole export is.
    assert.equal(JSON.stringify(doc(b, path.join(p, 'main.ab')).occurrences.map((o) => o.declarationId)),
        JSON.stringify(mainDoc.occurrences.map((o) => o.declarationId)), 'main.ab names other ids after an edit that moved offsets elsewhere');
    // A graph-v1 service still names declarations by offset.
    const legacy = await start(p);
    const v1 = await legacy.analyze();
    assert.ok(ids(v1, 'util.ab').every((id) => /:\d+:/.test(id)), 'graph-v1 ids are offset-based');
    await legacy.close();
    await s.close();
}

// analyze with `since` (graph-v2) answers with what differs from the revision the client holds; applying it to the client's copy gives
// the full answer, byte for byte, whatever the edits between (a fresh service's full answer is the reference).
async function since() {
    const files = {
        'main.ab': 'import "util.ab"\nimport "model.ab"\nfun main: int {\n    val m = Model(1)\n    scale(m.value) + extra()\n}\n',
        'util.ab': 'import "model.ab"\nfun scale(value: int): int = value * 2\nfun extra(): int = helper(3)\nprivate fun helper(n: int): int = n + 1\n',
        'model.ab': 'class Model(val value: int) {\n    fun twice(): int = value * 2\n}\n',
        'lone.ab': 'fun lonely(): int = 7\n',
    };
    const p = fixture('since', files);
    const at = (file) => path.join(p, file);
    const s = await start(p, { mode: 'graph-v2' });
    const open = new Map();
    let version = 0;
    const edit = async (file, text) => {
        version += 1;
        const method = open.has(file) ? 'document/change' : 'document/open';
        assert.ok(!('error' in await s.rpc(method, { uri: uri(at(file)), version, text })));
        open.set(file, { version, text });
    };
    const full = async () => {
        const fresh = await start(p, { mode: 'graph-v2' });
        for (const [file, { version: v, text }] of open) await fresh.rpc('document/open', { uri: uri(at(file)), version: v, text });
        const answer = await fresh.analyze();
        await fresh.close();
        return answer;
    };
    // The client's copy: documents by uri, brought up to date by each reply.
    const held = new Map();
    const apply = (reply) => {
        if (reply.full) held.clear();
        for (const uriText of reply.removed ?? []) held.delete(uriText);
        for (const d of reply.documents) held.set(d.uri, d);
        for (const uriText of reply.unchanged ?? []) assert.ok(held.has(uriText), `unchanged ${uriText} is not held`);
    };
    const check = async (label, expectChanged) => {
        const reply = (await s.rpc('analyze', { since: revision })).result;
        revision = reply.revision;
        assert.equal(reply.since !== undefined, true);
        const before = held.size;
        apply(reply);
        const reference = await full();
        assert.equal(held.size, reference.documents.length, `${label}: documents held`);
        for (const d of reference.documents) assert.equal(JSON.stringify(held.get(d.uri)), JSON.stringify(d), `${label}: ${d.uri}`);
        if (expectChanged !== undefined) assert.deepEqual(reply.documents.map((d) => path.basename(fileURLToPath(d.uri))).sort(), expectChanged, `${label}: changed documents`);
        return reply;
    };
    // The first analysis: no since, the full answer, and a since the service does not hold gets the full answer again.
    const first = await s.analyze();
    let revision = first.revision;
    assert.equal(first.full, undefined);
    for (const d of first.documents) held.set(d.uri, d);
    const lost = (await s.rpc('analyze', { since: 'no-such-revision' })).result;
    assert.equal(lost.full, true);
    assert.equal(lost.documents.length, first.documents.length);
    // Nothing changed: no documents.
    const same = await check('nothing changed', []);
    assert.equal(same.full, false);
    assert.equal(same.unchanged.length, first.documents.length);
    // A body edit that moves offsets in util.ab: only util.ab changes (ids are stable, so main.ab and model.ab keep their exports).
    await edit('util.ab', files['util.ab'].replace('value * 2', 'value * 2 + 0'));
    await check('a body edit', ['util.ab']);
    // A comment on top of model.ab: only model.ab.
    await edit('model.ab', '// on top\n' + files['model.ab']);
    await check('a comment on top', ['model.ab']);
    // A signature change: the file and its callers.
    await edit('util.ab', files['util.ab'].replace('scale(value: int)', 'scale(value: int, extra: int)').replace('value * 2', 'value * extra'));
    const signature = await check('a signature change');
    assert.ok(signature.documents.some((d) => d.uri === uri(at('util.ab'))));
    assert.ok(signature.documents.some((d) => d.uri === uri(at('main.ab'))), 'the caller changes with the signature');
    // An unrelated file never changes.
    assert.ok(!signature.documents.some((d) => d.uri === uri(at('lone.ab'))));
    // An error and its fix, a change on disk, a file that leaves the graph.
    await edit('main.ab', files['main.ab'].replace('scale(m.value)', 'scale(m.missing)'));
    await check('an error');
    await edit('main.ab', files['main.ab'].replace('import "model.ab"\n', ''));
    await edit('main.ab', 'import "util.ab"\nfun main: int = extra()\n');
    await edit('util.ab', 'fun extra(): int = 3\nprivate fun helper(n: int): int = n + 1\n');
    const dropped = await check('model.ab leaves the graph');
    // It is still open, so it stays in the answer as a document the entry does not import: no symbols, parse errors only.
    const left = dropped.documents.find((d) => d.uri === uri(at('model.ab')));
    assert.ok(left && left.symbols.length === 0 && !dropped.removed.includes(uri(at('model.ab'))),
        'the open file that left the graph is an outside document');
    // since is for graph-v2 only, and a non-string is refused; fields projects the delta.
    assert.equal(code(await s.rpc('analyze', { since: 5 })), 'invalid_params');
    const projected = (await s.rpc('analyze', { since: revision, fields: ['diagnostics'] })).result;
    assert.equal(projected.full, false);
    assert.ok(projected.documents.every((d) => !('occurrences' in d)));
    await s.close();
    const legacy = await start(p);
    assert.equal(code(await legacy.rpc('analyze', { since: '1' })), 'invalid_params');
    await legacy.close();
}

// A subparser of the standard library ($json) is expanded by the analysis, so the value is typed (a bad member is an error, a good one is
// not); a subparser a program registers itself is not run in the editor: one soft note at its site and an opaque value, nothing cascading.
async function subparsers() {
    const json = fixture('subparser-stdlib', { 'main.ab': 'import "abla/io"\nimport "abla/json"\n\nfun main: int {\n    val count = 3\n    val doc = $json {"n": count, "name": "x"}\n    println(doc.get("name").asString())\n    0\n}\n' });
    let s = await start(json, { mode: 'graph-v2' });
    const used = await s.analyze();
    noErrors(used);
    assert.equal(used.complete, true, 'a stdlib subparser use leaves nothing pending: ' + JSON.stringify(used.pending));
    await s.rpc('document/open', { uri: uri(path.join(json, 'main.ab')), version: 1, text: 'import "abla/io"\nimport "abla/json"\n\nfun main: int {\n    val doc = $json {"n": 1}\n    println(doc.get("name").nosuch())\n    0\n}\n' });
    const bad = errors(await s.analyze());
    assert.equal(bad.length, 1, JSON.stringify(bad));
    assert.ok(bad[0][2].includes('method.unknown:Json.nosuch'), bad[0][2]);
    await s.close();
    const imported = fixture('subparser-import-only', { 'main.ab': 'import "abla/io"\nimport "abla/json"\n\nfun main: int {\n    println("x")\n    0\n}\n' });
    s = await start(imported, { mode: 'graph-v2' });
    const only = await s.analyze();
    noErrors(only);
    assert.equal(only.complete, true, 'importing abla/json leaves nothing pending: ' + JSON.stringify(only.pending));
    await s.close();
    const own = fixture('subparser-user', { 'main.ab': [
        'import "abla/io"', 'import "abla/text"', 'import "abla/compiler/parser"', '',
        'compile fun parseShout(cursor: ParserCursor): SyntaxExpression {',
        '    parserRawExpect(cursor, "[")', '    val text = parserRawTakeUntil(cursor, "]")', '    parserRawExpect(cursor, "]")',
        '    syntaxString(text.uppercase() + "!")', '}', '#compilerRegisterSubparser("shout", parseShout)', '',
        'fun main: int {', '    val s = $shout[hello]', '    println(s.size)', '    val t = s.foo.bar(1, 2)[3]', '    println(t)', '    val n: int = s', '    n + 1', '}', ''].join('\n') });
    s = await start(own, { mode: 'graph-v2' });
    const own_result = await s.analyze();
    const notes = errors(own_result);
    assert.equal(own_result.complete, true, 'a registration of the program is not a pending evaluation: ' + JSON.stringify(own_result.pending));
    assert.equal(notes.length, 1, JSON.stringify(notes));
    assert.equal(notes[0][1], 'W_SUBPARSER_NOT_EXPANDED');
    const pending = doc(own_result, path.join(own, 'main.ab')).diagnostics[0];
    assert.match(pending.help.join(' '), /ablac build --project .*cache.*inputs match/);

    // The editor never runs user subparsers, but must still diagnose the second registration at its call.
    const duplicate = fs.readFileSync('tests/cases/modules/subparser-registration-duplicate.ab', 'utf8');
    const main = uri(path.join(own, 'main.ab'));
    // An opaque initializer without an error must not suppress a bad call.
    const opaque = fs.readFileSync(path.join(own, 'main.ab'), 'utf8').replace('println(s.size)', 's()');
    await succeeded(s, 'document/open', { uri: main, version: 1, text: opaque });
    assert.ok(errors(await s.analyze()).some(row => row[2].includes('call.target:s')));
    await succeeded(s, 'document/change', { uri: main, version: 2, text: duplicate });
    const refused = await s.analyze();
    const diagnostics = refused.documents.find(d => d.uri === main).diagnostics;
    assert.equal(diagnostics.length, 1, JSON.stringify(errors(refused)));
    assert.match(diagnostics[0].message, /subparser\.registration/);
    assert.equal(diagnostics[0].range.start, duplicate.lastIndexOf('compilerRegisterSubparser'));
    await s.close();
}

async function sqlSubparsers() {
    const project = fixture('sql-stdlib', { 'main.ab': 'import "abla/sql"\nfun main: int { val q = $sql("SELECT ${1}::integer"); q.parameters.size }\n' });
    const s = await start(project, { mode: 'graph-v2' });
    noErrors(await s.analyze());
    await s.rpc('document/open', { uri: uri(path.join(project, 'main.ab')), version: 1,
        text: 'import "abla/sql"\nfun main: int { val q = $sql("SELECT FROM t"); 0 }\n' });
    let notes = errors(await s.analyze());
    assert.ok(notes.some(n => n[1] === 'E_SUBPARSER_FAILURE' && n[2].includes('SQL')), JSON.stringify(notes));
    await s.rpc('document/change', { uri: uri(path.join(project, 'main.ab')), version: 2,
        text: 'import "abla/sql"\nfun main: int { val q = $sql("SELECT ${true}::uuid"); 0 }\n' });
    notes = errors(await s.analyze());
    assert.ok(notes.length > 0 && !notes.some(n => n[1] === 'W_SUBPARSER_NOT_EXPANDED'), JSON.stringify(notes));
    await s.rpc('document/change', { uri: uri(path.join(project, 'main.ab')), version: 3,
        text: 'import "abla/sql"\nfun main: int {\n  val q = $sql { SELECT $json$ } " $json$ AS body, 1::integer }\n  q.parameters.size\n}\n' });
    noErrors(await s.analyze());
    await s.rpc('document/change', { uri: uri(path.join(project, 'main.ab')), version: 4,
        text: 'import "abla/sql"\nfun main: int { val q = $sql { SELECT FROM t }; 0 }\n' });
    notes = errors(await s.analyze());
    assert.ok(notes.some(n => n[1] === 'E_SUBPARSER_FAILURE' && n[2].includes('SQL')), JSON.stringify(notes));
    await s.close();
}

// refactor/validate answers with the prospective snapshot WITH its occurrences (a client that renames a symbol the edit moved needs them):
// the snapshot the service holds has them null, an answer carries them made.
async function validateOccurrences() {
    const p = fixture('validate-occurrences', { 'main.ab': 'fun helper(x: int): int = x + 1\n\nfun main: int = helper(2)\n' });
    const s = await start(p, { mode: 'graph-v2' });
    const a = await s.analyze();
    const main = doc(a, path.join(p, 'main.ab'));
    const v = (await s.rpc('refactor/validate', { baseRevision: a.revision, edits: [{ uri: main.uri, start: 0, end: 0, newText: '// note\n' }], invariants: ['no-new-errors'] })).result;
    assert.equal(v.valid, true, v.reason);
    const prospective = doc(v.snapshot, path.join(p, 'main.ab'));
    assert.ok(Array.isArray(prospective.occurrences) && prospective.occurrences.length > 0, 'the prospective document carries its occurrences');
    await s.close();
}

async function typedRegexDefinitions() {
    const text = String.raw`// λ 😀
import "abla/regex"
import "abla/array"
import "abla/process/exit"
import "other.ab"

fun main: int {
    val matcher = $regex("\\dé\u{1F600}(?<\x79ear>[0-9]+)(?:-(?<month>[0-9]+))?")
    val local = matcher.find("1é😀2026") ?? panic("local")
    val twin = $regex("(?<year>q)").find("q") ?? panic("twin")
    val remote = otherCapture() ?? panic("remote")
    val raw = $regex("""
        é
        (?<day>z)
        """
    ).find("é\nz") ?? panic("raw")
    local.year.size + (local.month ?? "").size + twin.year.size + remote.year.size + raw.day.size
}
`;
    const otherText = 'import "abla/regex"\nfun otherCapture() = $regex("(?<year>z)").find("z")\n';
    const project = fixture('typed-regex-definitions', { 'main.ab': text, 'other.ab': otherText });
    const mainPath = path.join(project, 'main.ab');
    const otherPath = path.join(project, 'other.ab');
    const s = await start(project, { mode: 'graph-v2' });
    const assertDefinition = async (snapshot, source, use, destination, name, spelling, type) => {
        const useAt = source.indexOf(use);
        assert.ok(useAt >= 0);
        const offset = bytes(source.slice(0, useAt + use.indexOf('.') + 1));
        const location = { uri: uri(mainPath), offset, revision: snapshot.revision };
        const definition = (await s.rpc('query/definition', location)).result.value;
        assert.ok(definition, use + ' needs a definition');
        const targetDoc = doc(snapshot, destination);
        const startAt = targetDoc.text.indexOf(spelling);
        assert.ok(startAt >= 0);
        const start = bytes(targetDoc.text.slice(0, startAt));
        const expected = { start, end: start + bytes(spelling) };
        assert.equal(definition.uri, targetDoc.uri, use);
        assert.equal(definition.name, name, use);
        assert.equal(definition.kind, 'property', use);
        assert.deepEqual(definition.selectionRange, expected, use);
        assert.deepEqual(definition.range, expected, use);
        assert.equal((await s.rpc('query/hover', location)).result.value.type, type, use);
        assert.ok(!targetDoc.symbols.some(symbol => symbol.id === definition.id), 'navigation-only target');
        return definition.id;
    };
    try {
        const initial = await s.analyze();
        noErrors(initial);
        assert.equal(initial.complete, true, JSON.stringify(initial.pending));
        const local = await assertDefinition(initial, text, 'local.year', mainPath, 'year', String.raw`\x79ear`, 'string');
        const twin = await assertDefinition(initial, text, 'twin.year', mainPath, 'year', 'year', 'string');
        const remote = await assertDefinition(initial, text, 'remote.year', otherPath, 'year', 'year', 'string');
        assert.notEqual(local, twin, 'same spelling in one file is distinct');
        assert.notEqual(twin, remote, 'same spelling across files is distinct');
        assert.notEqual(local, remote, 'same spelling across literals is distinct');
        await assertDefinition(initial, text, 'local.month', mainPath, 'month', 'month', 'string?');
        await assertDefinition(initial, text, 'raw.day', mainPath, 'day', 'day', 'string');
        const shifted = '// moved 😀\n' + text;
        await s.rpc('document/open', { uri: uri(mainPath), version: 1, text: shifted });
        const edited = await s.analyze();
        noErrors(edited);
        const moved = await assertDefinition(edited, shifted, 'local.year', mainPath, 'year', String.raw`\x79ear`, 'string');
        assert.equal(moved, local, 'a prefix-only overlay moves the range while preserving the field id');
    } finally {
        await s.close();
    }
}

async function inferredReplay() {
    const original = 'fun answer: int {\n    42\n}\nfun twice(x: int) = x * 2\nfun label() = "a"\n';
    const main = 'import "dep.ab"\nfun main: int = answer() + twice(1) + label().size\n';
    const p = fixture('inferred-replay', { 'main.ab': main, 'dep.ab': original });
    const env = { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1', ABLA_ANALYSIS_CHECK: '1' };
    delete env.ABLA_ANALYSIS_INCREMENTAL_TYPING;
    const replay = await start(p, { mode: 'graph-v2', env, log: 'replay.stderr' });
    const full = await start(p, { mode: 'graph-v2',
        env: { ...env, ABLA_ANALYSIS_INCREMENTAL_TYPING: '0', ABLA_ANALYSIS_CHECK: '0' }, log: 'full.stderr' });
    const sessions = [replay, full];
    let revision;
    const check = async (label) => {
        const [a, b] = await Promise.all(sessions.map(session => session.analyze()));
        sameReply(a, b, label);
        if (revision !== undefined) {
            const [actual, expected] = await Promise.all(sessions.map(s => s.rpc('analyze', { since: revision })));
            sameReply(actual, expected, label + ' delta');
        }
        revision = a.revision;
        const details = doc(a, path.join(p, 'dep.ab')).symbols.filter((x) => x.name === 'twice' || x.name === 'label').map((x) => x.detail);
        return { replayed: fs.readFileSync(replay.log, 'utf8').split('\n').filter(line => line.includes('replayed a type-inert')).length, details };
    };
    let version = 0;
    const edit = async (text) => {
        version++;
        const params = { uri: uri(path.join(p, 'dep.ab')), version, text };
        const method = version === 1 ? 'document/open' : 'document/change';
        for (const session of sessions) assert.ok(!('error' in await session.rpc(method, params)));
    };
    try {
        const first = await check('initial');
        assert.deepEqual(first.details, ['fun int', 'fun string']);
        // An edit of the body of a function that has its result type written: replayed, the inferred details stay.
        await edit(original.replace('    42\n', '    43\n'));
        const second = await check('integer result');
        assert.equal(second.replayed, 1, 'replayed');
        assert.deepEqual(second.details, ['fun int', 'fun string']);
        await edit(original.replace('    42\n', '    44\n'));
        const third = await check('integer result again');
        assert.equal(third.replayed, 2, 'replayed again');
        assert.deepEqual(third.details, ['fun int', 'fun string']);
        // An edit inside a function written without one is typed anew, and the detail follows.
        await edit(original.replace('x * 2', 'x * 2 > 1'));
        const fourth = await check('inferred body');
        assert.equal(fourth.replayed, 2, 'not replayed');
        assert.deepEqual(fourth.details, ['fun bool', 'fun string']);
    } finally {
        for (const session of sessions) await session.close();
    }
}

async function incrementalBodyReplay() {
    const original = 'fun answer: int {\n    42\n}\nfun afterAnswer: int = 7\n';
    const main = 'import "dep.ab"\nfun main: int = answer()\n';
    const p = fixture('body-replay', { 'main.ab': main, 'dep.ab': original });
    const env = { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1', ABLA_ANALYSIS_CHECK: '1' };
    delete env.ABLA_ANALYSIS_INCREMENTAL_TYPING;
    const replay = await start(p, { mode: 'graph-v2', env, log: 'replay.stderr' });
    const full = await start(p, { mode: 'graph-v2',
        env: { ...env, ABLA_ANALYSIS_INCREMENTAL_TYPING: '0', ABLA_ANALYSIS_CHECK: '0' }, log: 'full.stderr' });
    const sessions = [replay, full];
    let revision;
    const check = async (label) => {
        const [a, b] = await Promise.all(sessions.map(session => session.analyze()));
        sameReply(a, b, label);
        if (revision !== undefined) {
            const [actual, expected] = await Promise.all(sessions.map(s => s.rpc('analyze', { since: revision })));
            sameReply(actual, expected, label + ' delta');
        }
        revision = a.revision;
        const editor = { uri: uri(path.join(p, 'main.ab')), offset: bytes(main.slice(0, main.indexOf('answer()'))), revision };
        for (const method of ['query/definition', 'query/hover', 'query/references']) {
            const [actual, expected] = await Promise.all(sessions.map(s => s.rpc(method, editor)));
            sameReply(actual, expected, label + ' ' + method);
        }
        return fs.readFileSync(replay.log, 'utf8').split('\n').filter(line => line.includes('replayed a type-inert')).length;
    };
    let version = 0;
    const edit = async (text) => {
        version++;
        const params = { uri: uri(path.join(p, 'dep.ab')), version, text };
        const method = version === 1 ? 'document/open' : 'document/change';
        for (const session of sessions) assert.ok(!('error' in await session.rpc(method, params)));
    };
    try {
        assert.equal(await check('initial full check'), 0);
        let count = 0;
        let seed = 7291;
        for (let i = 0; i < 8; i++) {
            seed ^= seed << 13;
            seed ^= seed >>> 17;
            seed ^= seed << 5;
            const result = String((seed >>> 0) % (i % 2 === 0 ? 1e8 : 10));
            await edit(original.replace('    42\n', '    ' + result + '\n'));
            assert.equal(await check('changed integer result ' + i), ++count);
        }
        await edit(original);
        assert.equal(await check('restore integer result'), ++count);
        await edit(original.replace('    42\n', '    42.5\n'));
        assert.equal(await check('changed result type'), count);
        await edit(original);
        assert.equal(await check('restore after changed result type'), count);
        for (let seed of [17, 863]) {
            for (let i = 0; i < 4; i++) {
                seed ^= seed << 13;
                seed ^= seed >>> 17;
                seed ^= seed << 5;
                const inserted = '    val deliberatelyUnused' + (seed >>> 0) + ' = ' + i + '\n';
                const candidate = original.replace('    42', inserted + '    42');
                await edit(candidate);
                assert.equal(await check('unused binding ' + i), count + 1);
                count++;
                const replacement = candidate.replace(' = ' + i + '\n', ' = ' + (100 + i) + '\n');
                await edit(replacement);
                assert.equal(await check('longer initializer ' + i), count + 1);
                count++;
                const shorter = replacement.replace(' = ' + (100 + i) + '\n', ' = ' + (i + 1) + '\n');
                await edit(shorter);
                assert.equal(await check('shorter initializer ' + i), count + 1);
                count++;
                await edit(candidate.replace('    42', '    intentionallyMissing()'));
                assert.equal(await check('changed expression ' + i), count);
                await edit(original);
                assert.equal(await check('restore ' + i), count);
            }
        }
        // A non-scalar body rules out accidentally passing via the one-body checker.
        const block = [
            'fun answer: int {',
            '    val text = """',
            '        first',
            '        second',
            '        """',
            '    var total = text.size',
            '    total = total + 1',
            '    if (total > 0) {',
            '        total = total + 2',
            '        total = total + 3',
            '    }',
            '    total',
            '}',
            'fun afterAnswer: int = 7',
            '',
        ].join('\n');
        await edit(block);
        assert.equal(await check('multiple statements'), count);
        const insert = async (before, line, hit) => {
            const at = block.indexOf(before);
            assert.ok(at > 0);
            const next = block.slice(0, at) + line + '\n' + block.slice(at);
            await edit(next);
            if (hit) count++;
            assert.equal(await check(line), count, line);
            const position = { uri: uri(path.join(p, 'dep.ab')), offset: bytes(next.slice(0, next.lastIndexOf('total'))), revision };
            for (const method of ['query/definition', 'query/hover', 'query/references']) {
                const [actual, expected] = await Promise.all(sessions.map(s => s.rpc(method, position)));
                sameReply(actual, expected, method + line);
            }
            await edit(block);
            // (Taking a comment out changes no token; taking a binding out does.)
            if (hit && line.trim().startsWith('//')) count++;
            assert.equal(await check('reset ' + line), count);
        };
        for (const before of ['    total = total + 1', '    if (total', '    total\n']) {
            seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
            await insert(before, '    // café 😀 ' + seed, true);
            await insert(before, '    val scratch' + seed + ' = ' + seed % 1000, true);
        }
        await insert('        second', '        // part of the text', false);
        await insert('        second', '        val quoted = 1', false);
        await insert('    total = total + 1', '    val first = 7', false); // already present in the text
        await insert('    total = total + 1', '    val calculated = total + 7', false);
        await insert('        total = total + 3', '        val nested = 1', false);
        await insert('        total = total + 3', '        // nested', true);
        const log = fs.readFileSync(replay.log, 'utf8');
        assert.ok(!/abla-analysis-check.*(?:DIFFERENT|FAILED)/.test(log), log);
    } finally {
        await Promise.all(sessions.map(session => session.close()));
    }
}

// A project with an unevaluated compile-time site (E_ANALYSIS_CT_REQUIRED) still replays a body edit far from it, and the answer equals the
// full typing's. An edit to the site's module, to a module with compile-time code (the site's handler), or one that adds a site is typed in full.
async function pendingReplay() {
    const original = 'fun answer: int {\n    42\n}\nfun afterAnswer: int = 7\n';
    const handler = 'compile fun siteHelper: int {\n    3\n}\n';
    const site = 'import "handler.ab"\nfun other: int {\n    1\n}\nval siteValue = #siteHelper()\n';
    const main = 'import "dep.ab"\nimport "site.ab"\nfun main: int = answer() + other()\n';
    const p = fixture('pending-replay', { 'main.ab': main, 'dep.ab': original, 'site.ab': site, 'handler.ab': handler });
    const env = { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1', ABLA_ANALYSIS_CHECK: '1' };
    delete env.ABLA_ANALYSIS_INCREMENTAL_TYPING;
    const replay = await start(p, { mode: 'graph-v2', env, log: 'replay.stderr' });
    const full = await start(p, { mode: 'graph-v2',
        env: { ...env, ABLA_ANALYSIS_INCREMENTAL_TYPING: '0', ABLA_ANALYSIS_CHECK: '0' }, log: 'full.stderr' });
    const sessions = [replay, full];
    const texts = { 'dep.ab': original, 'site.ab': site, 'handler.ab': handler };
    const versions = {};
    const check = async (label) => {
        const [a, b] = await Promise.all(sessions.map(session => session.analyze()));
        sameReply(a, b, label);
        assert.ok(a.pending.length >= 1, label + ': the site is pending');
        const editor = { uri: uri(path.join(p, 'main.ab')), offset: bytes(main.slice(0, main.indexOf('answer()'))), revision: a.revision };
        for (const method of ['query/definition', 'query/hover', 'query/references']) {
            const [actual, expected] = await Promise.all(sessions.map(s => s.rpc(method, editor)));
            sameReply(actual, expected, label + ' ' + method);
        }
        return fs.readFileSync(replay.log, 'utf8').split('\n').filter(line => line.includes('replayed a type-inert')).length;
    };
    const edit = async (file, text) => {
        versions[file] = (versions[file] ?? 0) + 1;
        const params = { uri: uri(path.join(p, file)), version: versions[file], text };
        const method = versions[file] === 1 ? 'document/open' : 'document/change';
        for (const session of sessions) assert.ok(!('error' in await session.rpc(method, params)));
    };
    try {
        assert.equal(await check('initial'), 0);
        let count = 0;
        await edit('dep.ab', original.replace('    42\n', '    43\n'));
        assert.equal(await check('far from the site replays'), ++count);
        await edit('dep.ab', original);
        assert.equal(await check('restored'), ++count);
        await edit('dep.ab', original.replace('    42', '    val unusedFar = 1\n    42'));
        assert.equal(await check('an unused binding far from the site replays'), ++count);
        await edit('dep.ab', original);
        assert.equal(await check('restored again'), count);
        await edit('site.ab', site.replace('    1\n', '    2\n'));
        assert.equal(await check('the site\'s module is typed in full'), count);
        await edit('site.ab', site);
        assert.equal(await check('site module restored'), count);
        await edit('site.ab', site.replace('#siteHelper()', '#siteHelper() + 1'));
        assert.equal(await check('the site\'s text is typed in full'), count);
        await edit('site.ab', site);
        await edit('handler.ab', handler.replace('    3\n', '    4\n'));
        assert.equal(await check('the handler\'s module is typed in full'), count);
        await edit('handler.ab', handler);
        await edit('dep.ab', original + 'val another = #siteHelper()\n');
        assert.equal(await check('a new site is typed in full'), count);
        await edit('dep.ab', original);
        assert.equal(await check('back to one site'), count);
        await edit('dep.ab', original.replace('    42\n', '    44\n'));
        assert.equal(await check('replays again once the sites are as they were'), ++count);
        const log = fs.readFileSync(replay.log, 'utf8');
        assert.ok(!/abla-analysis-check.*(?:DIFFERENT|FAILED)/.test(log), log);
    } finally {
        await Promise.all(sessions.map(session => session.close()));
    }
}

// A document with W_POSITIONAL_CONSTRUCTOR and W_COPY_CALL hints doesn't stop the type-inert replay: a body edit of another document replays
// (as it does with no hints), and the answer equals the full one, hints included. The replay refuses a snapshot whose hints it can't
// rederive, so a hint missing from graphReplayBody's list would make every count below stay 0.
async function incrementalHintReplay() {
    const original = 'fun answer: int {\n    42\n}\nfun afterAnswer: int = 7\n';
    const main = [
        'import "dep.ab"',
        'class Wide(val a: int, val b: int, val c: int, val d: int, val e: int, val f: int, val g: int, val h: int, val i: int, val j: int)',
        'class Paint(val op: int, val x: int, val y: int, val w: int, val h: int, val radius: int)',
        'fun shifted(p: Paint, d: int): Paint = Paint(p.op, p.x, p.y - d, p.w, p.h, p.radius)',
        'fun build(): Wide = Wide(1, 2, 3, 4, 5, 6, 7, 8, 9, 10)',
        'fun main: int = answer() + build().a + shifted(Paint(1, 2, 3, 4, 5, 6), 1).y',
        '',
    ].join('\n');
    const p = fixture('hint-replay', { 'main.ab': main, 'dep.ab': original });
    const env = { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1', ABLA_ANALYSIS_CHECK: '1' };
    delete env.ABLA_ANALYSIS_INCREMENTAL_TYPING;
    const replay = await start(p, { mode: 'graph-v2', env, log: 'replay.stderr' });
    const full = await start(p, { mode: 'graph-v2',
        env: { ...env, ABLA_ANALYSIS_INCREMENTAL_TYPING: '0', ABLA_ANALYSIS_CHECK: '0' }, log: 'full.stderr' });
    const sessions = [replay, full];
    const check = async (label) => {
        const [a, b] = await Promise.all(sessions.map(session => session.analyze()));
        sameReply(a, b, label);
        const hints = doc(a, path.join(p, 'main.ab')).diagnostics.map((d) => d.code).filter((c) => c === 'W_POSITIONAL_CONSTRUCTOR' || c === 'W_COPY_CALL').sort();
        assert.deepEqual(hints, ['W_COPY_CALL', 'W_POSITIONAL_CONSTRUCTOR'], label);
        return fs.readFileSync(replay.log, 'utf8').split('\n').filter(line => line.includes('replayed a type-inert')).length;
    };
    let version = 0;
    const edit = async (text) => {
        version++;
        const params = { uri: uri(path.join(p, 'dep.ab')), version, text };
        const method = version === 1 ? 'document/open' : 'document/change';
        for (const session of sessions) assert.ok(!('error' in await session.rpc(method, params)));
    };
    try {
        assert.equal(await check('initial full check'), 0);
        let count = 0;
        for (const result of ['7', '19', '3']) {
            await edit(original.replace('    42\n', '    ' + result + '\n'));
            assert.equal(await check('changed integer result ' + result), ++count);
        }
        const log = fs.readFileSync(replay.log, 'utf8');
        assert.ok(!/abla-analysis-check.*(?:DIFFERENT|FAILED)/.test(log), log);
    } finally {
        await Promise.all(sessions.map(session => session.close()));
    }
}

async function incrementalUnusedImportReplay() {
    const original = 'import "factory.ab"\nimport "method.ab"\nimport "unused.ab"\nfun answer: int {\n    val positive = makeProbe().valueNow()\n    42\n}\n';
    const p = fixture('unused-import-replay', {
        'abla.toml': 'name = "unused-import-replay"\nentry = "main.ab"\nvisibility = "imports"\n',
        'main.ab': 'import "dep.ab"\nfun main: int = answer()\n',
        'dep.ab': original,
        'factory.ab': 'class Probe(val item: int)\nfun makeProbe(): Probe = Probe(1)\n',
        'method.ab': 'import "factory.ab"\nfun Probe.valueNow(): int = this.item\n',
        'unused.ab': 'fun anotherThing(): int = 0\n',
    });
    const file = path.join(p, 'dep.ab');
    const options = { mode: 'graph-v2', unusedImports: true };
    const env = { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1', ABLA_ANALYSIS_CHECK: '1' };
    delete env.ABLA_ANALYSIS_INCREMENTAL_TYPING;
    const replay = await start(p, { ...options, env, log: 'replay.stderr' });
    const full = await start(p, { ...options, env: { ...env, ABLA_ANALYSIS_INCREMENTAL_TYPING: '0', ABLA_ANALYSIS_CHECK: '0' }, log: 'full.stderr' });
    const sessions = [replay, full];
    let revision;
    const check = async (text, expectedHits, warnings) => {
        const [snapshot, reference] = await Promise.all(sessions.map(s => s.analyze()));
        assert.equal(snapshot.complete, true);
        sameReply(snapshot, reference);
        const edited = doc(snapshot, file);
        assert.deepEqual(edited.diagnostics.map(d => d.code), Array(warnings).fill('W_UNUSED_IMPORT'));
        const diagnostic = edited.diagnostics.find(d => d.message.includes('unused.ab'));
        assert.ok(diagnostic, JSON.stringify(edited.diagnostics));
        const [{ range, newText }] = diagnostic.fixes[0].edits;
        assert.equal(newText, '');
        const removed = Buffer.from(text).subarray(range.start, range.end).toString();
        assert.equal(removed, 'import "unused.ab"\n');
        if (revision !== undefined) {
            const [actual, expected] = await Promise.all(sessions.map(s => s.rpc('analyze', { since: revision })));
            sameReply(actual, expected);
        }
        revision = snapshot.revision;
        const log = fs.readFileSync(replay.log, 'utf8');
        assert.equal(log.match(/replayed a type-inert/g)?.length ?? 0, expectedHits, log);
        assert.ok(!/abla-analysis-check.*(?:DIFFERENT|FAILED)/.test(log), log);
    };
    try {
        await check(original, 0, 1);
        let version = 0;
        const edit = async text => {
            const params = { uri: uri(file), version: ++version, text };
            for (const session of sessions) {
                assert.ok(!('error' in await session.rpc(version === 1 ? 'document/open' : 'document/change', params)));
            }
        };
        const results = [765432, 9, 812, 4];
        for (const [index, value] of results.entries()) {
            const text = original.replace('    42\n', '    ' + value + '\n');
            await edit(text);
            await check(text, index + 1, 1);
        }
        let hits = results.length;
        const beforeComment = original.replace('    42\n', '    4\n');
        for (const comment of ['    // Explain the calculation.\n', '    // Shorter.\n', '']) {
            const text = beforeComment.replace('    val positive', comment + '    val positive');
            await edit(text);
            await check(text, ++hits, 1);
        }
        const outside = beforeComment.replace('fun answer: int', '// Document the public answer.\nfun answer: int');
        await edit(outside);
        await check(outside, ++hits, 1);
        await edit(beforeComment);
        await check(beforeComment, ++hits, 1);
        const text = original.replace('makeProbe().valueNow()', '0');
        await edit(text);
        await check(text, hits, 3);
    } finally {
        await Promise.all(sessions.map(session => session.close()));
    }
}

async function idiomHints(mode) {
    const source = `// café
import "abla/array"
resource class Ticket(val value: int)
var calls = 0
fun next(): int? { calls = calls + 1; 3 }
fun effect(value: int): int { calls = calls + 1; value }
fun early(input: int?): int {
    val value = input
    if (value == null) return 0
    value + 1
}
fun bare(input: int?): void {
    val value = input
    if (value == null) return
    calls = calls + value
}
fun skipped(inputs: array<int?>): int {
    var count = 0
    for (input in inputs) {
        val value = input
        if (null == value) { continue }
        count = count + value
    }
    count
}
fun afterCall(): int {
    val value = next()
    if (value == null) return 0
    value
}
fun guarded(input: int?): int {
    val value = input
    if (value == null) {
        effect(0)
        return 0
    }
    value
}
fun fallback(input: int?): int {
    val value = input
    if (value == null) return effect(0)
    value
}
fun commented(input: int?): int {
    val value = input
    // Keep this explanation with the early exit.
    if (value == null) return 0
    value
}
fun annotated(input: int?): int {
    val value: int? = input
    if (value == null) return 0
    value
}
fun mappedLoop(input: array<int>): array<int> {
    val output: array<int> = []
    for (value in input) { output.append((value + 2) * 3) }
    output
}
fun mappedText(input: array<string>): array<string> {
    val output: array<string> = []
    for (word in input) output.append("hello $word")
    output
}
fun extra(input: array<int>): array<int> {
    val output: array<int> = []
    for (value in input) {
        effect(value)
        output.append(value + 1)
    }
    output
}
fun effects(input: array<int>): array<int> {
    val output: array<int> = []
    for (value in input) output.append(effect(value))
    output
}
fun grouped(input: array<int>): array<int> {
    val output: array<int> = ([])
    for (value in input) output.append(value + 1)
    output
}
fun resources(input: array<Ticket>): array<string> {
    val output: array<string> = []
    for (value in input) output.append("ticket")
    output
}
fun tickets(input: array<int>): array<Ticket> {
    val output: array<Ticket> = []
    for (value in input) output.append(Ticket(value))
    output
}
fun main: int {
    if (early(null) != 0 || early(2) != 3 || skipped([null, 2, null, 3]) != 5) return 1
    if (afterCall() != 3 || calls != 1) return 2
    bare(null)
    bare(2)
    if (calls != 3) return 4
    if (mappedLoop([1, 2])[1] != 12 || mappedText(["world"])[0] != "hello world") return 3
    0
}
`;
    const p = fixture(`idiom-hints-${mode}`, { 'main.ab': source });
    const entry = path.join(p, 'main.ab');
    const session = await start(p, { mode });
    try {
        const snapshot = await session.analyze();
        assert.equal(snapshot.complete, true);
        const diagnostics = doc(snapshot, entry).diagnostics;
        assert.ok(diagnostics.every((d) => d.severity === 'warning'), JSON.stringify(diagnostics));
        const expected = [
            ['W_NULLABLE_EARLY_EXIT', 'val value = input ?? return 0'],
            ['W_NULLABLE_EARLY_EXIT', 'val value = input ?? return'],
            ['W_NULLABLE_EARLY_EXIT', 'val value = input ?? continue'],
            ['W_COMPOUND_ASSIGNMENT', 'count +='],
            ['W_NULLABLE_EARLY_EXIT', 'val value = next() ?? return 0'],
            ['W_ARRAY_MAPPED', 'val output: array<int> = input.mapped { value -> (value + 2) * 3 }'],
            ['W_ARRAY_MAPPED', 'val output: array<string> = input.mapped { word -> "hello $word" }'],
        ];
        assert.deepEqual(diagnostics.map((d) => [d.code, d.fixes?.[0]?.edits?.[0]?.newText]), expected);
        let edited = Buffer.from(source);
        const edits = diagnostics.flatMap((d) => d.fixes.flatMap((fix) => fix.edits));
        for (const { range, newText } of edits.reverse()) {
            edited = Buffer.concat([edited.subarray(0, range.start), Buffer.from(newText), edited.subarray(range.end)]);
        }
        await session.rpc('document/open', { uri: uri(entry), version: 1, text: edited.toString() });
        noErrors(await session.analyze());
        const output = path.join(p, 'program');
        for (const text of [source, edited]) {
            fs.writeFileSync(entry, text);
            const built = spawnSync(compiler, ['build', entry, '-o', output, '--no-cache'], { encoding: 'utf8' });
            assert.equal(built.status, 0, built.stderr);
            assert.equal(spawnSync(output, []).status, 0, 'example behavior changed');
        }
    } finally {
        await session.close();
    }
}

async function idiomMappedVisibility() {
    const loop = `fun map(input: array<int>): array<int> {
    val result: array<int> = []
    for (item in input) result.append(item + 1)
    result
}
fun main: int = map([1])[0] - 2
`;
    for (const [name, prefix] of [
        ['missing', ''],
        ['alias', 'import "abla/array" as collections\n'],
        ['overload', 'import "abla/array"\nfun array<int>.mapped(transform: (int) -> int): array<int> = [99]\n'],
        ['operator', 'import "abla/array"\nclass Counter(val value: int)\noperator fun Counter.plus(rhs: Counter): Counter = rhs\n'],
    ]) {
        const project = fixture(`idiom-mapped-${name}`, { 'main.ab': prefix + loop });
        const session = await start(project, { mode: 'graph-v2' });
        try {
            noErrors(await session.analyze());
        } finally {
            await session.close();
        }
    }
}


async function logicalAssignmentFix(mode) {
    const source = `var flag = true
class Switch(var enabled: bool)
fun tick(var counter: array<int>): bool {
    counter[0] += 1
    false
}
fun Switch.update(): void {
    this.enabled = this.enabled && true
}
fun main: int {
    val counter = [0]
    var enabled = true
    enabled = enabled && tick(counter)
    enabled = enabled || (true && true)
    enabled = enabled /* keep this */ && true
    flag = flag && tick(counter)
    val box = Switch(true)
    box.update()
    if (enabled && box.enabled && !flag && counter[0] == 2) 0 else 1
}
`;
    const project = fixture(`logical-assignment-${mode}`, { 'main.ab': source });
    const entry = path.join(project, 'main.ab');
    const session = await start(project, { mode });
    try {
        const snapshot = await session.analyze();
        assert.equal(snapshot.complete, true);
        const diagnostics = doc(snapshot, entry).diagnostics;
        assert.ok(diagnostics.every((d) => d.severity === 'warning'), JSON.stringify(diagnostics));
        assert.deepEqual(diagnostics.map((d) => d.code), ['W_LOGICAL_ASSIGNMENT', 'W_LOGICAL_ASSIGNMENT']);
        const edits = diagnostics.map((d) => d.fixes[0].edits[0]);
        assert.deepEqual(edits.map((edit) => edit.newText), ['enabled &&=', 'enabled ||=']);
        let edited = Buffer.from(source);
        for (const { range, newText } of edits.reverse()) {
            edited = Buffer.concat([edited.subarray(0, range.start), Buffer.from(newText), edited.subarray(range.end)]);
        }
        await session.rpc('document/open', { uri: uri(entry), version: 1, text: edited.toString() });
        const after = await session.analyze();
        noErrors(after);
        assert.ok(!doc(after, entry).diagnostics.some((d) => d.code === 'W_LOGICAL_ASSIGNMENT'));
        const output = path.join(project, 'program');
        for (const text of [source, edited]) {
            fs.writeFileSync(entry, text);
            const built = spawnSync(compiler, ['build', entry, '-o', output, '--no-cache'], { encoding: 'utf8' });
            assert.equal(built.status, 0, built.stderr);
            assert.equal(spawnSync(output, []).status, 0, 'Boolean assignment edit changed behavior');
        }
    } finally {
        await session.close();
    }
}

// Apply every first fix of the given codes, check the edited text analyzes cleanly with none left, and that both programs exit 0.
async function applyHintFixes(session, project, entry, source, codes, label) {
    const snapshot = await session.analyze();
    assert.equal(snapshot.complete, true);
    const diagnostics = doc(snapshot, entry).diagnostics.filter((d) => codes.includes(d.code));
    assert.ok(diagnostics.every((d) => d.severity === 'warning'), JSON.stringify(diagnostics));
    const edits = diagnostics.map((d) => d.fixes[0].edits[0]);
    let edited = Buffer.from(source);
    for (const { range, newText } of [...edits].sort((a, b) => b.range.start - a.range.start)) {
        edited = Buffer.concat([edited.subarray(0, range.start), Buffer.from(newText), edited.subarray(range.end)]);
    }
    await session.rpc('document/open', { uri: uri(entry), version: 1, text: edited.toString() });
    const after = await session.analyze();
    noErrors(after);
    assert.ok(!doc(after, entry).diagnostics.some((d) => codes.includes(d.code)), JSON.stringify(doc(after, entry).diagnostics));
    const output = path.join(project, 'program');
    for (const text of [source, edited.toString()]) {
        fs.writeFileSync(entry, text);
        const built = spawnSync(compiler, ['build', entry, '-o', output, '--no-cache'], { encoding: 'utf8' });
        assert.equal(built.status, 0, built.stderr);
        assert.equal(spawnSync(output, []).status, 0, `${label} edit changed behavior`);
    }
    return { diagnostics, edited: edited.toString() };
}

// `x = x op e` for an ordinary mutable local becomes `x op= e` (the same tree). Globals, fields, a left-nested operand
// (`x - a - b` is `(x - a) - b`), a parenthesized read, a comment and an existing compound are left alone; a shadowing local is its own.
async function compoundAssignmentFix(mode) {
    const source = `var total = 0
class Box(var count: int)
fun Box.bump(): void {
    this.count = this.count + 1
    count = count + 1
}
fun main: int {
    var n = 1
    n = n + 2
    n = n - 1
    n = n * 3
    n=n+1
    n = n / 2
    n = n % 4
    var s = "a"
    s = s + "b"
    var m = 10
    m = m - 2 - 3
    m = (m) + 1
    m = m /* keep */ + 1
    m += 1
    if (true) {
        var m = 0
        m = m + 1
        if (m != 1) return 3
    }
    total = total + 1
    val box = Box(0)
    box.bump()
    if (n != 3 || s != "ab" || m != 8 || total != 1 || box.count != 2) 1 else 0
}
`;
    const project = fixture(`compound-assignment-${mode}`, { 'main.ab': source });
    const entry = path.join(project, 'main.ab');
    const session = await start(project, { mode });
    try {
        const { diagnostics } = await applyHintFixes(session, project, entry, source, ['W_COMPOUND_ASSIGNMENT'], 'compound assignment');
        assert.deepEqual(diagnostics.map((d) => d.fixes[0].edits[0].newText),
            ['n +=', 'n -=', 'n *=', 'n += ', 'n /=', 'n %=', 's +=', 'm +=']);
    } finally {
        await session.close();
    }
}

// A bare `return` that ends a body and changes nothing is removed: after a call, an assignment, a local or a loop in a `: void` function,
// after a loop in one with no result type. An early `return`, one after a call, an assignment or a local in a function with no result type
// (it keeps it void: a local there is handed out at run time), and one with a comment before it stay.
async function redundantReturnFix(mode) {
    const source = `import "abla/array"
var total = 0
fun five(): int = 5
class Box(var count: int) {
    fun bump(): void {
        five()
        return
    }
}
fun Box.reset(): void {
    this.count = 0
    return
}
fun call(): void {
    five()
    return
}
fun assign(): void {
    total = total + 1
    return
}
fun declared(xs: array<int>): void {
    for (x in xs) {
        total += x
    }
    return
}
fun local(): void {
    val x = five()
    return
}
fun plain(xs: array<int>) {
    for (x in xs) {
        total += x
    }
    return
}
fun early(flag: bool): void {
    if (flag) return
    total += 1
    return
}
fun kept() {
    five()
    return
}
fun keptLocal() {
    val x = 1
    val y = 2
    return
}
fun assigned() {
    total = 1
    return
}
fun commented(): void {
    five()
    // done
    return
}
fun same(): void {
    five(); return
}
fun main: int {
    val box = Box(1)
    box.bump()
    box.reset()
    call()
    assign()
    declared([1, 2])
    local()
    plain([3])
    early(true)
    early(false)
    kept()
    keptLocal()
    assigned()
    commented()
    same()
    if (total == 1) 0 else 1
}
`;
    const project = fixture(`redundant-return-${mode}`, { 'main.ab': source });
    const entry = path.join(project, 'main.ab');
    const session = await start(project, { mode });
    try {
        const { diagnostics, edited } = await applyHintFixes(session, project, entry, source, ['W_REDUNDANT_RETURN'], 'redundant return');
        // bump, reset, call, assign, declared, local, plain, early: eight, each deleting its line.
        assert.equal(diagnostics.length, 8, JSON.stringify(diagnostics));
        assert.equal(source.split('\n').length - edited.split('\n').length, 8);
    } finally {
        await session.close();
    }
}

// An index loop whose index has no other use becomes `for (x in xs)`. Bodies that grow or shrink the array keep their behavior
// (both forms read the size once). A used index, a reassigned or field source, a class element, a typed binding and a label
// are left alone.
async function indexLoopFix(mode) {
    const source = `import "abla/array"
class Item(val v: int)
fun sum(xs: array<int>): int {
    var total = 0
    for (i in 0 until xs.size) {
        val x = xs[i]
        total += x
    }
    total
}
fun codes(text: string): int {
    var total = 0
    for (k in 0 until text.size) {
        val c = text[k]
        total += c
    }
    total
}
fun grow(): int {
    val a = [1, 2, 3]
    var n = 0
    for (i in 0 until a.size) {
        val x = a[i]
        if (a.size < 6) a.append(x * 10)
        n += 1
    }
    n + a.size
}
fun used(xs: array<int>): int {
    var total = 0
    for (i in 0 until xs.size) {
        val x = xs[i]
        total += x * i
    }
    total
}
fun reassigned(): int {
    var xs = [1, 2]
    var total = 0
    for (i in 0 until xs.size) {
        val x = xs[i]
        total += x
        xs = [5, 6]
    }
    total
}
fun objects(xs: array<Item>): int {
    var total = 0
    for (i in 0 until xs.size) {
        val x = xs[i]
        total += x.v
    }
    total
}
fun typed(xs: array<int>): int {
    var total = 0
    for (i in 0 until xs.size) {
        val x: int = xs[i]
        total += x
    }
    total
}
fun main: int {
    if (sum([1, 2, 3]) != 6 || codes("ab") != 195 || grow() != 9) return 1
    if (used([1, 2]) != 2 || reassigned() != 7 || objects([Item(4)]) != 4 || typed([2]) != 2) return 2
    0
}
`;
    const project = fixture(`index-loop-${mode}`, { 'main.ab': source });
    const entry = path.join(project, 'main.ab');
    const session = await start(project, { mode });
    try {
        const { diagnostics, edited } = await applyHintFixes(session, project, entry, source, ['W_INDEX_LOOP'], 'index loop');
        assert.deepEqual(diagnostics.map((d) => d.fixes[0].edits[0].newText),
            ['for (x in xs) {', 'for (c in text) {', 'for (x in a) {']);
        assert.ok(edited.includes('for (x in xs) {\n        total += x\n'), edited);
    } finally {
        await session.close();
    }
}

// A repeated analyze of an unchanged revision is answered from the held answer without reloading the project (#1132), and every change
// a reload would see without an overlay still gives a new revision: a file edited on disk (same size), a file that appears and changes
// where an import resolves (a prepared package beside the vendored one), and the manifest.
// An open document the entry does not import: editing it changes the revision but not the answer, which the service holds
// (graphHeldOutsideEdits) instead of analysing the project again; an edit to a module of the graph, or an import that
// brings the document in, is analysed.
// An open document the entry does not import gets its parse errors in the answer (graphWithOutsideDocuments): a syntax
// error shows, goes when fixed, and the document goes when it closes; a `since` answer lists it unchanged while its text is.
// Its type errors are not reported: nothing types it.
async function outsideDiagnostics(mode) {
    const name = `outside-diagnostics-${mode}`;
    fs.rmSync(path.join(root, name), { recursive: true, force: true });
    const p = fixture(name, { 'main.ab': 'fun main: int = 1\n', 'other.ab': 'fun other: int = 1\n' });
    const s = await start(p, { mode });
    const other = uri(path.join(p, 'other.ab'));
    const of = (result) => result.documents.find((d) => d.uri === other);
    const codes = (result) => of(result)?.diagnostics.map((x) => x.code);
    await s.rpc('document/open', { uri: other, version: 1, text: 'fun other: int = (\n' });
    const a = await s.analyze();
    assert.ok(codes(a)?.length >= 1 && codes(a).every((c) => c.startsWith('E_PARSE_')), JSON.stringify(of(a)));
    assert.match(of(a).diagnostics[0].message, /^error\[E_PARSE_/);
    assert.deepEqual(of(a).symbols, []);
    assert.equal(a.documents.filter((d) => d.uri !== other).flatMap((d) => d.diagnostics).length, 0);
    await s.rpc('document/change', { uri: other, version: 2, text: 'fun other: int = 2\n' });
    const b = await s.analyze();
    assert.deepEqual(codes(b), [], 'the fixed document has no errors');
    // The editor's type error is not reported (it would need the document typed on its own).
    await s.rpc('document/change', { uri: other, version: 3, text: 'fun other: int = "x"\n' });
    assert.deepEqual(codes(await s.analyze()), []);
    if (mode === 'graph-v2') {
        const c = (await s.rpc('analyze', {})).result;
        const same = (await s.rpc('analyze', { since: c.revision })).result;
        assert.equal(same.full, false);
        assert.ok(same.unchanged.includes(other), JSON.stringify(same));
        await s.rpc('document/change', { uri: other, version: 4, text: 'fun other: int = (\n' });
        const changed = (await s.rpc('analyze', { since: c.revision })).result;
        assert.match(changed.documents.find((d) => d.uri === other)?.diagnostics[0]?.code ?? '', /^E_PARSE_/);
        await s.rpc('document/close', { uri: other });
        const closed = (await s.rpc('analyze', { since: changed.revision })).result;
        assert.ok(closed.removed.includes(other), JSON.stringify(closed));
        const after = (await s.rpc('analyze', { since: closed.revision })).result;
        assert.ok(!after.removed.includes(other), 'a closed document is removed once');
    } else {
        await s.rpc('document/close', { uri: other });
        assert.equal(of(await s.analyze()), undefined, 'a closed document outside the graph is not in the answer');
    }
    await s.close();
}

// A request that must succeed, and its result.
async function succeeded(s, method, params) {
    const reply = await s.rpc(method, params);
    assert.equal(reply.error, undefined, reply.error === undefined ? undefined : `${method}: ${JSON.stringify(reply)}`);
    return reply.result;
}
// How many lines of the service's trace so far start with `prefix` (ABLA_ANALYSIS_INCREMENTAL_TRACE=1).
const traced = (s, prefix) => fs.readFileSync(s.log, 'utf8').split('\n').filter((line) => line.startsWith(prefix)).length;
const SIDE_TYPED = 'abla-analysis-side typed ';
const HELD_OUTSIDE = 'abla-analysis-typing edits outside the graph: held answer';
const SCALAR_RECHECK = 'abla-analysis-typing rechecked one scalar body';
// The hierarchy queries answer from the analysis they ask about: typing a document outside the entry's graph (which the service
// does between two analyses) leaves them as they were, in either order of opening, with every typing setting. The trace shows
// that the outside document was typed, that an answer was held and, for graph-v2 with typing 2, that a body edit of main was
// rechecked alone. The type-inert replay isn't covered, and the other settings claim no replay.
async function outsideHierarchy(mode) {
    const main = [
        'interface Shape {',
        '    fun area(): int',
        '}',
        'class Square(val side: int) : Shape {',
        '    fun area(): int = side * side',
        '}',
        'fun add(left: int, right: int): int = left + right',
        'fun main: int = Square(2).area() + add(1, 2)',
        '',
    ].join('\n');
    const unrelated = 'fun lone: int = 1\n';
    // The same names with other relationships.
    const clash = [
        'interface Shape {',
        '    fun area(): int',
        '}',
        'interface Round {',
        '    fun area(): int',
        '}',
        'class Square(val side: int) : Round {',
        '    fun area(): int = side',
        '}',
        'class Circle(val side: int) : Shape {',
        '    fun area(): int = side',
        '}',
        '',
    ].join('\n');
    for (const typing of ['0', '1', '2']) {
        for (const outsideFirst of [false, true]) {
            const name = `outside-hierarchy-${mode}-${typing}-${outsideFirst}`;
            fs.rmSync(path.join(root, name), { recursive: true, force: true });
            const p = fixture(name, { 'main.ab': main, 'other.ab': unrelated, 'clash.ab': clash });
            const s = await start(p, { mode, env: { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TYPING: typing, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1' } });
            const mainUri = uri(path.join(p, 'main.ab'));
            const other = uri(path.join(p, 'other.ab'));
            const second = uri(path.join(p, 'clash.ab'));
            const versions = new Map();
            const put = async (target, text) => {
                const version = (versions.get(target) ?? 0) + 1;
                versions.set(target, version);
                await succeeded(s, version === 1 ? 'document/open' : 'document/change', { uri: target, version, text });
            };
            // The reply to the change, then the idle analyze that types the outside document.
            const settle = async () => { await s.analyze(); return s.analyze(); };
            const at = (spelling) => bytes(main.slice(0, main.indexOf(spelling)));
            const names = async (method, offset) => (await succeeded(s, method, { uri: mainUri, offset })).value.map((y) => y.name).sort();
            const expected = [['Shape'], ['Square'], ['Square']];
            const check = async (label) => assert.deepEqual([
                await names('query/supertypes', at('Square(val')),
                await names('query/subtypes', at('Shape {')),
                await names('query/implementations', at('Shape {')),
            ], expected, `${label} (typing=${typing}, outside first: ${outsideFirst})`);
            if (outsideFirst) await put(other, unrelated);
            await settle();
            await check('first');
            await put(other, unrelated);
            await settle();
            assert.ok(traced(s, SIDE_TYPED) > 0, 'the outside document was typed');
            await check('an unrelated outside document was typed');
            await put(other, `${unrelated}// held\n`);
            const held = traced(s, HELD_OUTSIDE);
            await check('the reply that holds the answer');
            assert.ok(traced(s, HELD_OUTSIDE) > held, 'the answer was held over the outside edit');
            await settle();
            await check('after the outside document changed and was typed again');
            // A body edit of main.
            await put(mainUri, main.replace('left + right', 'right + left'));
            await check('body edit');
            await settle();
            await check('body edit, then idle');
            const typedBefore = traced(s, SIDE_TYPED);
            await put(second, clash);
            await settle();
            assert.ok(traced(s, SIDE_TYPED) > typedBefore, 'the clashing document was typed');
            await check('an outside document with the same names');
            const rechecked = traced(s, SCALAR_RECHECK);
            await put(mainUri, main.replace('left + right', 'right * left'));
            await settle();
            if (mode === 'graph-v2' && typing === '2') assert.ok(traced(s, SCALAR_RECHECK) > rechecked, 'main was rechecked as one scalar body');
            await check('body edit beside both');
            await succeeded(s, 'document/close', { uri: second });
            await settle();
            await check('the typed outside document closed');
            fs.unlinkSync(path.join(p, 'clash.ab'));
            await put(other, `${unrelated}// again\n`);
            await settle();
            await check('after it was deleted');
            await succeeded(s, 'document/close', { uri: other });
            fs.unlinkSync(path.join(p, 'other.ab'));
            await settle();
            await check('no outside documents');
            // An analysis that stops before typing returns no relationships.
            await put(mainUri, `${main}fun (\n`);
            await settle();
            for (const method of ['query/supertypes', 'query/subtypes', 'query/implementations']) {
                const result = await succeeded(s, method, { uri: mainUri, offset: at('Square(val') });
                assert.deepEqual(result.value, [], method);
            }
            await put(mainUri, main);
            await settle();
            await check('typed again after the errors');
            await s.close();
        }
    }
    // A side typing that the memory budget skips changes nothing either.
    const name = `outside-hierarchy-budget-${mode}`;
    fs.rmSync(path.join(root, name), { recursive: true, force: true });
    const p = fixture(name, { 'main.ab': main, 'other.ab': unrelated });
    const s = await start(p, { mode, env: { ...process.env, ABLA_ANALYSIS_SIDE_BUDGET_MB: '1', ABLA_ANALYSIS_INCREMENTAL_TRACE: '1' } });
    await s.analyze();
    await succeeded(s, 'document/open', { uri: uri(path.join(p, 'other.ab')), version: 1, text: unrelated });
    await s.analyze();
    await s.analyze();
    assert.ok(traced(s, 'abla-analysis-side skipped: ') > 0, 'the side typing was skipped');
    assert.equal(traced(s, SIDE_TYPED), 0, 'nothing outside was typed');
    const result = await succeeded(s, 'query/supertypes', { uri: uri(path.join(p, 'main.ab')), offset: bytes(main.slice(0, main.indexOf('Square(val'))) });
    assert.deepEqual(result.value.map((y) => y.name), ['Shape']);
    await s.close();
}

// query/missingImports answers from the analysis it asks about, after the service typed a document outside the entry's graph
// too, whether that document imports the missing modules or not. No query is sent while it is typed. The offset and lines
// are written out below. A project module is spelled relative to the importing file, so a program with the same files
// spells it the same: no case here has another program offering a different line. Which of the two places that save the
// lines (an analysis with a typed program, or one without) a case takes isn't shown by this test.
async function outsideImportFix(mode) {
    const files = {
        'main.ab': 'import "./dep.ab"\nimport "./second.ab"\nimport "./lib1.ab"\nimport "./lib2.ab"\nimport "abla/io"\n' +
            'fun main: int {\n    println("start")\n    missing() + again() + helper() + other()\n}\n',
        'dep.ab': 'import "abla/io"\nimport "./lib1.ab"\nimport "./lib2.ab"\nfun missing(): int = helper() + other()\n',
        'second.ab': 'import "./lib1.ab"\nimport "./lib2.ab"\nfun again(): int = other() + helper()\n',
        'lib1.ab': 'fun helper(): int = 1\n',
        'lib2.ab': 'fun other(): int = 2\n',
        'nothing.ab': 'fun lone: int = 1\n',
        'libs.ab': 'import "./lib1.ab"\nimport "./lib2.ab"\nfun lone: int = helper() + other()\n',
    };
    const manifest = 'name = "analysis-fixture"\nentry = "main.ab"\nvisibility = "imports"\n';
    const open = async (name, typing) => {
        fs.rmSync(path.join(root, name), { recursive: true, force: true });
        const p = fixture(name, files, manifest);
        const s = await start(p, { mode, env: { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TYPING: typing, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1' } });
        const versions = new Map();
        const put = async (file, text) => {
            const version = (versions.get(file) ?? 0) + 1;
            versions.set(file, version);
            await succeeded(s, version === 1 ? 'document/open' : 'document/change', { uri: uri(path.join(p, file)), version, text });
        };
        let revision = '';
        // (Of the replies only the revision is read.)
        const analyze = () => succeeded(s, 'analyze', { fields: ['diagnostics'] });
        const settle = async () => { await analyze(); revision = (await analyze()).revision; };
        // The reply to the last change alone, before any idle analyze.
        const reply = async () => { revision = (await s.analyze()).revision; };
        const ask = (file) => succeeded(s, 'query/missingImports', { uri: uri(path.join(p, file)), revision });
        // A document closed is opened again by its next put (a change to a closed document is refused: document_closed).
        const close = async (file) => { await succeeded(s, 'document/close', { uri: uri(path.join(p, file)) }); versions.delete(file); };
        return { p, s, put, close, settle, reply, ask };
    };
    // One document broken at a time: a fix is offered only when it leaves the whole program complete. dep.ab misses two names of
    // the project's modules (one of them used twice) and one of the standard library; second.ab, two of the project's.
    const broken = {
        'dep.ab': 'fun missing(): int {\n    println("here")\n    helper() + helper() + other()\n}\n',
        'second.ab': 'fun again(): int = other() + helper()\n',
    };
    // Neither broken file imports anything, so the lines go at offset 0, in the order the file first uses the names.
    const expected = {
        'dep.ab': { offset: 0, newText: 'import "abla/io"\nimport "./lib1.ab"\nimport "./lib2.ab"\n\n' },
        'second.ab': { offset: 0, newText: 'import "./lib2.ab"\nimport "./lib1.ab"\n\n' },
    };
    const cases = [];
    for (const typing of ['0', '1', '2']) {
        for (const outsideFirst of [false, true]) {
            for (const outside of ['nothing.ab', 'libs.ab']) cases.push({ typing, outsideFirst, outside, file: 'dep.ab' });
        }
        cases.push({ typing, outsideFirst: false, outside: 'nothing.ab', file: 'second.ab' });
    }
    for (const { typing, outsideFirst, outside, file } of cases) {
        const w = await open(`outside-imports-${mode}-${typing}-${outsideFirst}-${outside}-${file}`, typing);
        const check = async (label) => assert.deepEqual(await w.ask(file), expected[file],
            `${label}: ${file} (typing=${typing}, outside first: ${outsideFirst}, ${outside})`);
        await w.put(file, broken[file]);
        if (outsideFirst) await w.put(outside, files[outside]);
        else { await w.settle(); await w.put(outside, files[outside]); }
        await w.settle();
        assert.ok(traced(w.s, SIDE_TYPED) > 0, 'the outside document was typed');
        await check('an outside document was typed');
        // Asked again: the query's own validation loaded an edited candidate of the same program in between.
        await check('asked twice');
        await w.put(outside, `${files[outside]}// changed\n`);
        const typedBefore = traced(w.s, SIDE_TYPED);
        await w.settle();
        assert.ok(traced(w.s, SIDE_TYPED) > typedBefore, 'the changed outside document was typed');
        await check('after the outside document changed and was typed again');
        await w.close(outside);
        await w.settle();
        await check('closed');
        await w.put(outside, files[outside]);
        await w.settle();
        fs.unlinkSync(path.join(w.p, outside));
        await w.settle();
        await check('deleted while open');
        // Repaired files need no imports, also after a body edit.
        const repaired = `${broken[file].slice(0, expected[file].offset)}${expected[file].newText}${broken[file].slice(expected[file].offset)}`;
        await w.put(file, repaired);
        await w.settle();
        assert.equal(await w.ask(file), null, 'repaired');
        await w.put(file, repaired.replace('other() + helper()', 'helper() + other()').replace('helper() + helper() + other()', 'other() + helper() + helper()'));
        await w.settle();
        assert.equal(await w.ask(file), null, 'after a body edit');
        // Broken again, then a source that stops before typing.
        await w.put(file, broken[file]);
        await w.settle();
        await check('broken again');
        await w.put(file, `${broken[file]}fun (\n`);
        await w.settle();
        assert.equal(await w.ask(file), null, 'a parse error');
        await w.put(file, broken[file]);
        await w.settle();
        await check('parsed again');
        await w.s.close();
    }
    // A held answer keeps its lines: the first query comes in the reply that holds the answer, after the outside document was
    // typed. No query is sent before it.
    for (const typing of ['0', '1', '2']) {
        for (const file of Object.keys(broken)) {
            const w = await open(`outside-imports-${mode}-held-${typing}-${file}`, typing);
            await w.put(file, broken[file]);
            await w.settle();
            await w.put('nothing.ab', files['nothing.ab']);
            await w.settle();
            assert.ok(traced(w.s, SIDE_TYPED) > 0, 'the outside document was typed');
            await w.put('nothing.ab', `${files['nothing.ab']}// held\n`);
            const held = traced(w.s, HELD_OUTSIDE);
            await w.reply();
            assert.ok(traced(w.s, HELD_OUTSIDE) > held, 'the answer was held over the outside edit');
            assert.deepEqual(await w.ask(file), expected[file], `the held answer: ${file} (typing=${typing})`);
            await w.s.close();
        }
    }
}

// An open document the entry does not import is typed on its own on an idle analyze (graphTypeOutside): the answer to its edit
// says `deferred: ["outside-types"]`, and an analyze with nothing changed then carries its type errors. A client that never asks
// again (an old one) gets its parse errors only and never pays for the typing; over the memory budget nothing is typed and
// nothing is deferred.
async function outsideTypes(mode) {
    const name = `outside-types-${mode}`;
    fs.rmSync(path.join(root, name), { recursive: true, force: true });
    const p = fixture(name, { 'main.ab': 'import "dep.ab"\nfun main: int = answer()\n', 'dep.ab': 'fun answer: int = 42\n',
        'other.ab': 'fun other: int = 1\n' });
    const run = async (log, env = {}) => {
        const s = await start(p, { mode, log, env: { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1', ...env } });
        const typings = () => (fs.readFileSync(path.join(p, log), 'utf8').match(/abla-analysis-side typed/g) ?? []).length;
        return { s, typings };
    };
    const other = uri(path.join(p, 'other.ab'));
    const codes = (result) => result.documents.find((d) => d.uri === other)?.diagnostics.map((x) => x.code);
    const wrong = 'import "dep.ab"\nfun other: string = answer()\n';
    const right = 'import "dep.ab"\nfun other: int = answer() + 1\n';
    if (mode === 'graph-v2') {
        // A lost delta may be requested again from the syntax baseline. Once
        // acknowledged, the typed answer must not keep resending the file.
        const { s } = await run('outside-types-since.stderr');
        const fields = ['diagnostics', 'symbols'];
        await s.analyze();
        await succeeded(s, 'document/open', { uri: other, version: 1, text: wrong });
        const first = await succeeded(s, 'analyze', { fields });
        assert.deepEqual(first.deferred, ['outside-types']);
        let baseline;
        for (let i = 0; i < 2; i++) {
            const typed = await succeeded(s, 'analyze', { fields, since: first.revision });
            assert.ok(codes(typed)?.includes('E_SEMANTIC'), 'the delta must replace the parse-only document');
            assert.ok(!typed.unchanged?.includes(other));
            if (i) assert.equal(typed.revision, baseline);
            baseline = typed.revision;
            const same = await succeeded(s, 'analyze', { fields, since: baseline });
            assert.equal(same.full, false);
            assert.ok(same.unchanged.includes(other));
            assert.equal(codes(same), undefined);
        }
        await succeeded(s, 'document/change', { uri: other, version: 2, text: right });
        const edit = await succeeded(s, 'analyze', { fields, since: first.revision });
        assert.deepEqual(codes(edit), []);
        const repaired = await succeeded(s, 'analyze', { fields, since: edit.revision });
        assert.deepEqual(codes(repaired), []);
        const settled = await succeeded(s, 'analyze', { fields, since: repaired.revision });
        assert.ok(settled.unchanged.includes(other));
        await s.close();
    }
    {
        // A new client: it analyzes again when the answer defers.
        const { s, typings } = await run('outside-types-new.stderr');
        await s.analyze();
        await s.rpc('document/open', { uri: other, version: 1, text: wrong });
        const a = await s.analyze();
        assert.deepEqual(a.deferred, ['outside-types']);
        assert.deepEqual(codes(a), [], 'the reply to the edit has the parse errors only');
        assert.equal(typings(), 0, 'the reply to the edit typed the outside document');
        const b = await s.analyze();
        assert.equal(b.revision, a.revision);
        assert.equal(b.deferred, undefined);
        assert.ok(codes(b).includes('E_SEMANTIC'), JSON.stringify(codes(b)));
        assert.equal(typings(), 1);
        // The side load takes what the main entry holds (the runtime's modules, dep.ab): it parses other.ab alone.
        const log = fs.readFileSync(path.join(p, 'outside-types-new.stderr'), 'utf8');
        const sideLoad = log.slice(0, log.indexOf('abla-analysis-side typed')).match(/^abla-analysis-parse .*$/gm)?.at(-1) ?? '';
        const parsed = Number(/ parsed=(\d+)/.exec(sideLoad)?.[1]);
        assert.ok(parsed <= 1, `the side load parsed ${parsed} modules: ${sideLoad}`);
        noErrors({ documents: b.documents.filter((d) => d.uri !== other) });
        // Again, with nothing changed: nothing is typed.
        assert.ok(codes(await s.analyze()).includes('E_SEMANTIC'));
        assert.equal(typings(), 1);
        // Fixed: deferred again, then no errors.
        await s.rpc('document/change', { uri: other, version: 2, text: right });
        const c = await s.analyze();
        assert.deepEqual(c.deferred, ['outside-types']);
        assert.deepEqual(codes(c), []);
        const beforeTyping = fs.readFileSync(path.join(p, 'outside-types-new.stderr'), 'utf8');
        assert.deepEqual(codes(await s.analyze()), []);
        assert.equal(typings(), 2);
        const settled = fs.readFileSync(path.join(p, 'outside-types-new.stderr'), 'utf8').slice(beforeTyping.length);
        assert.equal((settled.match(/^abla-analysis-parse /gm) ?? []).length, 1,
            'only the outside entry loads when its typing advances the revision');

        // A shared dependency changing after the parse-only reply must still invalidate the main entry.
        await s.rpc('document/change', { uri: other, version: 3, text: right.replace('+ 1', '+ 2') });
        await s.analyze();
        const dep = path.join(p, 'dep.ab');
        fs.writeFileSync(dep, 'fun answer: string = "changed"\n');
        const afterDiskEdit = await s.analyze();
        assert.ok(doc(afterDiskEdit, path.join(p, 'main.ab')).diagnostics.some(d => d.code === 'E_SEMANTIC'));
        assert.ok(codes(afterDiskEdit).includes('E_SEMANTIC'));
        fs.writeFileSync(dep, 'fun answer: int = 42\n');

        await s.rpc('document/close', { uri: other });
        const d = await s.analyze();
        assert.equal(d.deferred, undefined);
        assert.equal(codes(d), undefined);
        await s.close();
    }
    {
        // An old client: one analyze per edit; the outside document is never typed.
        const { s, typings } = await run('outside-types-old.stderr');
        await s.analyze();
        await s.rpc('document/open', { uri: other, version: 1, text: wrong });
        assert.deepEqual(codes(await s.analyze()), []);
        await s.rpc('document/change', { uri: other, version: 2, text: right });
        assert.deepEqual(codes(await s.analyze()), []);
        assert.equal(typings(), 0);
        await s.close();
    }
    {
        // Over the budget: not typed, not deferred again.
        const { s, typings } = await run('outside-types-budget.stderr', { ABLA_ANALYSIS_SIDE_BUDGET_MB: '1' });
        await s.analyze();
        await s.rpc('document/open', { uri: other, version: 1, text: wrong });
        assert.deepEqual((await s.analyze()).deferred, ['outside-types']);
        const b = await s.analyze();
        assert.equal(b.deferred, undefined, 'a skipped typing is not deferred again');
        assert.deepEqual(codes(b), []);
        assert.equal(typings(), 0);
        await s.close();
    }
}

// A file the program does not import (a test), typed on its own, whose own text stays as it is while what it imports changes.
async function outsideImportEdits(mode) {
    const name = `outside-import-edits-${mode}`;
    fs.rmSync(path.join(root, name), { recursive: true, force: true });
    const right = 'fun answer(n: int): int = n\n', wrong = 'fun answer(n: string): string = n\n';
    const program = 'import "dep.ab"\nfun main { print("${answer(1)}") }\n';
    const p = fixture(name, { 'main.ab': program, 'dep.ab': right, 'check.ab': 'import "dep.ab"\nfun check: int = answer(2)\n' });
    const s = await start(p, { mode, log: 'outside-import-edits.stderr', env: { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1' } });
    const typings = () => (fs.readFileSync(s.log, 'utf8').match(/abla-analysis-side typed/g) ?? []).length;
    const file = (relative) => uri(path.join(p, relative));
    const versions = {};
    const put = (relative, text) => {
        versions[relative] = (versions[relative] ?? 0) + 1;
        return succeeded(s, 'document/' + (versions[relative] === 1 ? 'open' : 'change'), { uri: file(relative), version: versions[relative], text });
    };
    const check = (result) => result.documents.find((document) => document.uri === file('check.ab')).diagnostics;
    // The reply to the edit defers the file's own types, the idle one after it has them, and a third has nothing left to do.
    const settled = async (what, errors) => {
        const first = await s.analyze();
        assert.deepEqual(first.deferred, ['outside-types'], what);
        assert.deepEqual(check(first), [], `${what}: errors of the files as they were`);
        const second = await s.analyze();
        assert.equal(second.deferred, undefined, what);
        assert.equal(check(second).length > 0, errors, `${what}: ${JSON.stringify(check(second))}`);
        const count = typings();
        assert.deepEqual(check(await s.analyze()), check(second), what);
        assert.equal(typings(), count, `${what}: typed again`);
    };
    await put('main.ab', program);
    await put('check.ab', fs.readFileSync(path.join(p, 'check.ab'), 'utf8'));
    await settled('opened', false);
    await put('dep.ab', wrong);
    await settled('the import broken', true);
    await put('dep.ab', right);
    await settled('the import mended', false);
    await put('dep.ab', wrong);
    await settled('the import broken again', true);
    await succeeded(s, 'document/close', { uri: file('dep.ab') });
    delete versions['dep.ab'];
    await settled('the import closed unsaved', false);
    fs.writeFileSync(path.join(p, 'dep.ab'), wrong);
    await settled('the import changed on disk', true);
    fs.writeFileSync(path.join(p, 'dep.ab'), right);
    await settled('the import restored on disk', false);
    // An edit of a file it does not read leaves its answer.
    const before = typings();
    await put('main.ab', program + '\nfun more: int = 1\n');
    assert.equal((await s.analyze()).deferred, undefined, 'an edit of a file it does not read');
    await s.analyze();
    assert.equal(typings(), before);
    await s.close();
}

async function outsideEdits(mode) {
    const name = `outside-edits-${mode}`;
    fs.rmSync(path.join(root, name), { recursive: true, force: true });
    const p = fixture(name, {
        'main.ab': 'import "dep.ab"\nfun main: int = answer()\n',
        'dep.ab': 'fun answer: int = 42\n',
        'other.ab': 'fun other: int = 1\n',
    });
    const log = 'outside.stderr';
    const s = await start(p, { mode, log, env: { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1' } });
    const held = () => (fs.readFileSync(path.join(p, log), 'utf8').match(/edits outside the graph: held answer/g) ?? []).length;
    const other = uri(path.join(p, 'other.ab'));
    const dep = uri(path.join(p, 'dep.ab'));
    const texts = (result) => result.documents.filter((d) => d.uri !== other).map((d) => [d.uri, d.text]).sort();
    await s.rpc('document/open', { uri: other, version: 1, text: 'fun other: int = 1\n' });
    const a = await s.analyze();
    noErrors(a);
    // It is in the answer with its parse errors only (outsideDiagnostics).
    assert.deepEqual(a.documents.find((d) => d.uri === other)?.symbols, []);
    await s.rpc('document/change', { uri: other, version: 2, text: 'fun other: int = 2\n' });
    await s.rpc('document/change', { uri: other, version: 3, text: 'fun other: int = 3\n' });
    const b = await s.analyze();
    assert.equal(held(), 1, 'an edit outside the graph was analysed again');
    assert.notEqual(b.revision, a.revision);
    assert.deepEqual(texts(b), texts(a));
    assert.equal(b.documents.find((d) => d.uri === other)?.text, 'fun other: int = 3\n');
    // The held answer is the current revision's: a query names it.
    const hover = await s.rpc('query/hover', { uri: uri(path.join(p, 'main.ab')), offset: Buffer.byteLength('import "dep.ab"\nfun main: int = '), revision: b.revision });
    assert.equal(hover.error, undefined, JSON.stringify(hover.error));
    // An edit to a module of the graph is analysed.
    await s.rpc('document/open', { uri: dep, version: 1, text: 'fun answer: int = 43\n' });
    const c = await s.analyze();
    assert.equal(held(), 1);
    assert.equal(c.documents.find((d) => d.uri === dep).text, 'fun answer: int = 43\n');
    // So is the edit that imports the open document: it joins the graph with its open text.
    await s.rpc('document/change', { uri: other, version: 4, text: 'fun other: int = 4\n' });
    fs.writeFileSync(path.join(p, 'main.ab'), 'import "dep.ab"\nimport "other.ab"\nfun main: int = answer() + other()\n');
    const d = await s.analyze();
    assert.equal(held(), 1, 'a changed module on disk was answered from the held answer');
    assert.equal(d.documents.find((x) => x.uri === other)?.text, 'fun other: int = 4\n');
    await s.close();
}

// The editor holds each module's parse across analyses (BootstrapModuleHeldParse): an edit parses only what changed,
// the answers are the ones a new service gives, sema types a copy of a declaration with a lambda (its parameter's type
// comes from a call another module declares, so the held one must stay as parsed), and a module the graph no longer has
// is dropped.
async function heldParses(mode) {
    const lib = (type) => `fun apply(f: (${type}) -> int, x: ${type}): int = f(x)\nclass Counter(var n: int)\nfun reset(var counter: Counter): void {\n    counter.n = 3\n}\n`;
    const files = {
        'main.ab': 'import "lib.ab"\nimport "user.ab"\nfun main: int = run()\n',
        'lib.ab': lib('int'),
        'user.ab': 'import "lib.ab"\nfun run(): int = apply({ v -> v + 1 }, 2)\n',
    };
    const name = `held-parses-${mode}`;
    fs.rmSync(path.join(root, name), { recursive: true, force: true });
    const p = fixture(name, files);
    const log = 'held.stderr';
    // Every held parse is frozen: a write into one faults (ABLA_ANALYSIS_FREEZE_HELD).
    const s = await start(p, { mode, log, env: { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1', ABLA_ANALYSIS_FREEZE_HELD: '1' } });
    const trace = () => {
        const lines = fs.readFileSync(path.join(p, log), 'utf8').match(/^abla-analysis-parse .*$/gm) ?? [];
        assert.ok(lines.length > 0, 'no abla-analysis-parse trace');
        return Object.fromEntries(lines.at(-1).split(' ').slice(1).map((pair) => pair.split('=')).map(([k, v]) => [k, Number(v)]));
    };
    const shape = (result) => result.documents.filter((d) => d.uri.startsWith(uri(p)))
        .map((d) => [d.uri, d.diagnostics.map((x) => [x.code, x.message, x.range.start, x.range.end]),
            d.symbols.map((x) => [x.name, x.kind, x.detail])]).sort();
    const fresh = async () => {
        const other = await start(p, { mode, log: 'fresh.stderr' });
        const result = await other.analyze();
        await other.close();
        return shape(result);
    };
    const a = await s.analyze();
    noErrors(a);
    // Cold: a module that discovery parsed is not parsed again (BootstrapModuleState.discoveredParses): the three of the
    // project at least, and every module, the runtime's rewritten ones too (the prepare step's parse of the rewritten
    // source is the one kept).
    const cold = trace();
    assert.ok(cold.discovered >= 3, JSON.stringify(cold));
    assert.ok(cold.discovered === cold.parsed, JSON.stringify(cold));
    // A body edit in main.ab: lib.ab and user.ab are not parsed again; sema types a copy of user.ab's lambda declaration.
    fs.writeFileSync(path.join(p, 'main.ab'), 'import "lib.ab"\nimport "user.ab"\nfun main: int = run() + 0\n');
    const b = await s.analyze();
    const afterBody = trace();
    assert.ok(afterBody.reused >= 2, JSON.stringify(afterBody));
    assert.ok(afterBody.copied >= 1, JSON.stringify(afterBody));
    // Nor are the runtime modules whose private names the rewrite prefixes lexed and rewritten again (BootstrapModuleHeldPrepare).
    assert.ok(afterBody.prepared >= 1, JSON.stringify(afterBody));
    assert.deepEqual(shape(b), await fresh(), 'a body edit answers as a new service does');
    // lib.ab's apply now takes a string: user.ab, unchanged, is typed against it (the lambda's v is a string now).
    fs.writeFileSync(path.join(p, 'lib.ab'), lib('string'));
    const c = await s.analyze();
    assert.deepEqual(shape(c), await fresh(), 'an edit to the callee answers as a new service does');
    assert.notDeepEqual(shape(c), shape(b), 'the callee edit changed the answer');
    // user.ab leaves the graph: its held parse goes.
    fs.writeFileSync(path.join(p, 'main.ab'), 'import "lib.ab"\nfun main: int = apply({ v -> 1 }, "a")\n');
    const d = await s.analyze();
    assert.deepEqual(shape(d), await fresh());
    const before = trace().held;
    assert.ok(Number.isInteger(before));
    fs.writeFileSync(path.join(p, 'main.ab'), 'fun main: int = 0\n');
    await s.analyze();
    assert.ok(trace().held < before, `a module the graph no longer has stays held: ${before} -> ${trace().held}`);
    await s.close();
}

// What a client completes from (completionItem/resolve and package completion): each document's `imports` names the module of
// each import as the load resolved it (a package's entry, an alias's module), and query/resolve gives one symbol, its
// documentation, signature and module, by id, at the current revision.
async function completionSupport(mode) {
    const rev = '1'.repeat(40);
    const digest = '2'.repeat(40);
    const name = `completion-support-${mode}`;
    fs.rmSync(path.join(root, name), { recursive: true, force: true });
    const p = fixture(name, {
        'main.ab': 'import "package/pkg"\nimport "util.ab" as u\nfun main: int = pkgValue() + u.twice(1)\n',
        'util.ab': '/** Twice its value. */\nfun twice(value: int): int = value * 2\n',
        'abla.lock': `version = 2\n\n[[package]]\nname = "pkg"\nprovider = "git"\nidentity = "git:/nowhere"\nsource = "/nowhere"\nselector-kind = "branch"\nselector = "main"\nrevision = "${rev}"\ndigest = "${digest}"\nentry = "pkg.ab"\n`,
        'vendor/pkg/.abla-revision': rev,
        'vendor/pkg/.abla-digest': digest,
        'vendor/pkg/pkg.ab': '// The package\'s value.\nfun pkgValue: int = 1\n',
    });
    const s = await start(p, { mode });
    const a = await s.analyze();
    noErrors(a);
    const main = a.documents.find((d) => d.uri === uri(path.join(p, 'main.ab')));
    const pkgUri = uri(path.join(p, 'vendor/pkg/pkg.ab'));
    const utilUri = uri(path.join(p, 'util.ab'));
    assert.deepEqual(main.imports.filter((i) => !i.source.startsWith('abla/')).map((i) => [i.source, i.uri, i.alias]).sort(),
        [['package/pkg', pkgUri, ''], ['util.ab', utilUri, 'u']], JSON.stringify(main.imports));
    const projected = (await s.rpc('analyze', { fields: ['diagnostics'] })).result;
    assert.deepEqual(projected.documents.find((d) => d.uri === main.uri).imports, main.imports, 'a projection keeps the imports');
    const pkg = a.documents.find((d) => d.uri === pkgUri);
    const value = pkg.symbols.find((x) => x.name === 'pkgValue');
    const resolved = await s.rpc('query/resolve', { id: value.id, revision: a.revision });
    assert.equal(resolved.error, undefined, JSON.stringify(resolved.error));
    assert.equal(resolved.result.value.id, value.id);
    assert.equal(resolved.result.value.uri, pkgUri);
    assert.equal(resolved.result.value.documentation, 'The package\'s value.');
    assert.match(resolved.result.value.signature, /^fun pkgValue: int/);
    const twice = a.documents.find((d) => d.uri === utilUri).symbols.find((x) => x.name === 'twice');
    assert.equal((await s.rpc('query/resolve', { id: twice.id })).result.value.documentation, 'Twice its value.');
    assert.equal((await s.rpc('query/resolve', { id: 'abla:/nowhere#none()' })).result.value, null);
    assert.equal(code(await s.rpc('query/resolve', {})), 'invalid_params');
    assert.equal(code(await s.rpc('query/resolve', { id: value.id, revision: 'stale' })), 'stale_revision');
    if (mode === 'graph-v2') {
        // The imports are part of what `since` compares: an unchanged module stays unchanged.
        const same = (await s.rpc('analyze', { since: a.revision })).result;
        assert.ok(same.unchanged.includes(main.uri), JSON.stringify(same));
    }
    await s.close();

    // The provider's selected entry is a facade. Navigation must reach the
    // declaration in ops, not a homonym in an unexported import.
    const text = 'import gitImportSource("pkg", "/nowhere", "branch", "main") as meter\n' +
        'fun main: int {\n    val step = meter.Step(1)\n    meter.ticks(step.n)\n}\n';
    const app = fixture(name + '-provider', {
        'main.ab': text,
        'abla.lock': fs.readFileSync(path.join(p, 'abla.lock'), 'utf8'),
        'vendor/pkg/.abla-revision': rev,
        'vendor/pkg/.abla-digest': digest,
        'vendor/pkg/pkg.ab': 'export import "ops.ab"\nimport "hidden.ab"\n',
        'vendor/pkg/ops.ab': 'class Step(val n: int)\nfun ticks(n: int): int = n\nprivate fun internal(n: int): int = n\n',
        'vendor/pkg/hidden.ab': 'fun hidden(n: int): int = n\n',
    });
    const service = await start(app, { mode });
    const entry = uri(path.join(app, 'main.ab'));
    const ops = uri(path.join(app, 'vendor/pkg/ops.ab'));
    const snapshot = await service.analyze();
    noErrors(snapshot);
    for (const word of ['Step', 'ticks']) {
        const params = { uri: entry, offset: text.indexOf(word), revision: snapshot.revision };
        const target = await succeeded(service, 'query/definition', params);
        assert.equal(target.value?.uri, ops, word);
        const hover = await succeeded(service, 'query/hover', params);
        assert.equal(hover.value?.symbol?.name, word);
    }
    const members = await succeeded(service, 'query/members', { uri: entry,
        offset: text.indexOf('step.n') + 5, revision: snapshot.revision });
    assert.equal(members?.receiver.type, 'Step');
    assert.ok(members.items.some(item => item.name === 'n'));
    for (const [i, word] of ['internal', 'hidden'].entries()) {
        const broken = text.replace('ticks', word);
        await succeeded(service, 'document/open', { uri: entry, text: broken, version: i + 1 });
        const edited = await service.analyze();
        const target = await succeeded(service, 'query/definition', { uri: entry, offset: broken.indexOf(word), revision: edited.revision });
        assert.equal(target.value, null, word);
    }
    await service.close();
}

// The editor's quick fixes, applied and built: each case's diagnostic carries the fix, the fixed text analyzes without errors and
// `ablac build` builds it. A value that can be null gets `?.`; a name several standard-library modules declare gets one import
// fix for each; an editor hint's rewrite has kind "rewrite" (fix-all applies those); a missing import its `import` fix; a
// `main` that takes its arguments as a parameter reads them with processArgument, when every use is `.size` or `[i]`.
async function quickFixes() {
    for (const mode of ['graph-v1', 'graph-v2']) await quickFixPositions(mode);
    const name = 'quick-fixes';
    fs.rmSync(path.join(root, name), { recursive: true, force: true });
    const p = fixture(name, { 'main.ab': 'fun main: int = 0\n' });
    const s = await start(p, { mode: 'graph-v2' });
    const file = path.join(p, 'main.ab');
    let version = 0;
    const analyze = async (text) => {
        await s.rpc(version === 0 ? 'document/open' : 'document/change', { uri: uri(file), version: ++version, text });
        return (await s.analyze()).documents.find((d) => d.uri === uri(file));
    };
    // The edits are UTF-8 byte ranges.
    const apply = (text, edits) => {
        let bytes = Buffer.from(text);
        for (const edit of [...edits].sort((a, b) => b.range.start - a.range.start)) {
            bytes = Buffer.concat([bytes.subarray(0, edit.range.start), Buffer.from(edit.newText), bytes.subarray(edit.range.end)]);
        }
        return bytes.toString();
    };
    const fixedBuilds = async (text, pick, label) => {
        const before = await analyze(text);
        const fixes = before.diagnostics.flatMap((d) => d.fixes ?? []);
        const fix = pick(fixes);
        assert.ok(fix, `${label}: no fix in ${JSON.stringify(before.diagnostics)}`);
        const fixed = apply(text, fix.edits);
        const after = await analyze(fixed);
        assert.deepEqual(after.diagnostics.filter((d) => d.severity !== 'warning').map((d) => d.message), [], `${label}: ${fixed}`);
        fs.writeFileSync(file, fixed);
        const built = spawnSync(compiler, ['build', file, '-o', path.join(p, 'program'), '--fast'], { encoding: 'utf8', env: process.env });
        assert.equal(built.status, 0, `${label} does not build: ${built.stdout}${built.stderr}`);
        return { fix, fixed, after };
    };
    const nullable = await fixedBuilds('class Box(val n: int)\nfun find(): Box? = null\nfun main: int {\n    val n = find().n\n    n ?? 0\n}\n',
        (fixes) => fixes.find((f) => f.title === 'Use `?.n`'), 'nullable');
    assert.match(nullable.fixed, /find\(\)\?\.n/);
    const size = await fixedBuilds('fun name(): string? = null\nfun main: int = name().size ?? 0\n',
        (fixes) => fixes.find((f) => f.title === 'Use `?.size`'), 'nullable size');
    assert.match(size.fixed, /name\(\)\?\.size/);
    // abla/math/fast and abla/math/v8 declare `sqrt` too, for programs that choose their results: only abla/math is offered.
    const rooted = await analyze('fun main: int = if (sqrt(4.0) > 1.0) 0 else 1\n');
    const imports = rooted.diagnostics.flatMap((d) => d.fixes ?? []).filter((f) => f.kind === 'import').map((f) => f.title);
    assert.deepEqual(imports, ['Add import "abla/math"'], JSON.stringify(rooted.diagnostics));
    await fixedBuilds('fun main: int = if (sqrt(4.0) > 1.0) 0 else 1\n', (fixes) => fixes.find((f) => f.title === 'Add import "abla/math"'), 'sqrt');
    const rewrite = await fixedBuilds('fun main: int {\n    var t = 0\n    t = t + 1\n    t\n}\n', (fixes) => fixes.find((f) => f.kind === 'rewrite'), 'compound');
    assert.ok(!rewrite.after.diagnostics.some((d) => d.code === 'W_COMPOUND_ASSIGNMENT'));
    await fixedBuilds('fun main: int {\n    val v = jsonString("x")\n    0\n}\n', (fixes) => fixes.find((f) => f.kind === 'import'), 'import');
    const main = await fixedBuilds('fun main(args: array<string>): int = if (args.size > 0) args[0].size else 0\n',
        (fixes) => fixes.find((f) => f.title === 'Read the arguments with processArgument'), 'main parameters');
    assert.match(main.fixed, /import "abla\/process\/arguments"/);
    assert.match(main.fixed, /fun main: int = if \(processArgumentCount\(\) > 0\) processArgument\(0\)\.size else 0/);
    // A `when` without an arm for each variant or class: one fix adds them after the last, before its `}`, and the result builds.
    const arms = await fixedBuilds('enum Button { Sm, Md = 5, Lg }\nfun size(b: Button): int = when (b) {\n    Button.Sm -> 1\n    Button.Md -> 2\n}\nfun main: int = size(Button.Sm)\n',
        (fixes) => fixes.find((f) => f.title === 'Add the missing arms'), 'enum arms');
    assert.match(arms.fixed, /    Button\.Lg -> panic\("not handled yet"\)\n\}/);
    assert.match(arms.fixed, /import "abla\/process"/);
    const sealed = await fixedBuilds('sealed interface Shape<T>\nclass Circle<T>(val r: T) : Shape<T>\nclass Square<T>(val s: T) : Shape<T>\nfun area(s: Shape<int>): int {\n    return when (s) {\n        is Circle<int> -> s.r\n    }\n}\nfun main: int {\n    val other = Square<int>(1)\n    return area(Circle<int>(2))\n}\n',
        (fixes) => fixes.find((f) => f.title === 'Add the missing arms'), 'sealed arms');
    assert.match(sealed.fixed, /        is Square<int> -> panic\("not handled yet"\)\n    \}/);
    // A `when` of one line gets its arms on lines of their own.
    const oneLine = await fixedBuilds('enum Button { Sm, Md }\nfun size(b: Button): int = when (b) { Button.Sm -> 1 }\nfun main: int = size(Button.Sm)\n',
        (fixes) => fixes.find((f) => f.title === 'Add the missing arms'), 'one line');
    assert.match(oneLine.fixed, /Button\.Md -> panic/);
    // The new arm goes into the inner `when`, not into the one around it.
    const nested = await fixedBuilds('enum Button { Sm, Md }\nfun size(b: Button, c: Button): int = when (c) {\n    Button.Sm -> when (b) { // }\n        Button.Sm -> 1\n    }\n    Button.Md -> 2\n}\nfun main: int = size(Button.Sm, Button.Sm)\n',
        (fixes) => fixes.find((f) => f.title === 'Add the missing arms'), 'nested arms');
    assert.match(nested.fixed, /Button\.Sm -> 1\n        Button\.Md -> panic\("not handled yet"\)\n    \}\n    Button\.Md -> 2/);
    // A parameter used another way (iterated) gets no fix.
    const iterated = await analyze('fun main(args: array<string>): int {\n    var n = 0\n    for (a in args) n += a.size\n    n\n}\n');
    assert.ok(!iterated.diagnostics.some((d) => (d.fixes ?? []).some((f) => f.title === 'Read the arguments with processArgument')));
    await s.close();
}

// The BOM is three bytes of the original text. An import before it turns
// it into a parse error. Reanalyze the actual edits, including CRLF headers.
async function quickFixPositions(mode) {
    function applyEdit(text, { range, newText }) {
        const source = Buffer.from(text);
        return Buffer.concat([source.subarray(0, range.start), Buffer.from(newText), source.subarray(range.end)]).toString();
    }
    const p = fixture('quick-fix-positions-' + mode, { 'main.ab': 'fun main: int = 0\n' });
    const file = path.join(p, 'main.ab');
    const s = await start(p, { mode });
    let version = 0;
    async function analyze(text) {
        await succeeded(s, version ? 'document/change' : 'document/open', { uri: uri(file), version: ++version, text });
        return doc(await s.analyze(), file).diagnostics.filter(d => d.code.startsWith('E_'));
    }
    try {
        const typo = 'fun greeting(): string = "hello"\nfun main: int = "🍋 ${greetin()}".size\n';
        const [unknown] = await analyze(typo);
        const first = bytes(typo.slice(0, typo.indexOf('greetin()')));
        assert.match(unknown.message, /call.target:greetin/);
        assert.deepEqual(unknown.range, { start: first, end: first + 7 });
        assert.deepEqual(unknown.fixes[0].edits[0].range, unknown.range);
        const noHint = 'fun main: int = noSuchFunction()\n';
        const [missing] = await analyze(noHint);
        assert.deepEqual(missing.range, { start: 16, end: 30 });
        for (const bom of ['\uFEFF', '']) for (const eol of ['\n', '\r\n']) {
            for (const header of ['', '// header 🍋' + eol, 'import "abla/io"' + eol]) {
                const prefix = bom + header;
                const text = prefix + 'fun main: int = if ("🍋".size > 0 && sqrt(4.0) > 1.0) 0 else 1' + eol;
                const [error] = await analyze(text);
                const at = bytes(text.slice(0, text.indexOf('sqrt')));
                assert.deepEqual(error.range, { start: at, end: at + 4 });
                const fix = error.fixes.find(f => f.title === 'Add import "abla/math"');
                const offset = bytes(prefix);
                assert.deepEqual(fix.edits, [{ range: { start: offset, end: offset }, newText: 'import "abla/math"\n' }]);
                assert.deepEqual(await analyze(applyEdit(text, fix.edits[0])), []);
                if (header.startsWith('import')) continue;
                const nullable = prefix + 'fun main: int = if ("🍋".size > 0) name().size ?? 0 else 0' + eol +
                    'fun name(): string? = null' + eol;
                const [member] = await analyze(nullable);
                const start = bytes(nullable.slice(0, nullable.indexOf('name()')));
                assert.deepEqual(member.range, { start: start + 7, end: start + 11 });
                const safe = member.fixes.find(f => f.title === 'Use `?.size`');
                assert.deepEqual(safe.edits, [{ range: { start: start + 6, end: start + 7 }, newText: '?.' }]);
                assert.deepEqual(await analyze(applyEdit(nullable, safe.edits[0])), []);
            }
        }
    } finally { await s.close(); }
}

// debug/heap (ABLA_ANALYSIS_DEBUG_HEAP=1): what the service holds, holder by holder; refused without the variable.
async function debugHeap() {
    const name = 'debug-heap';
    fs.rmSync(path.join(root, name), { recursive: true, force: true });
    const p = fixture(name, { 'main.ab': 'import "dep.ab"\nfun main: int = answer()\n', 'dep.ab': 'fun answer: int = 42\n' });
    const plain = await start(p, { mode: 'graph-v2' });
    await plain.analyze();
    assert.ok((await plain.rpc('debug/heap', {})).error, 'debug/heap answered without ABLA_ANALYSIS_DEBUG_HEAP');
    await plain.close();
    const s = await start(p, { mode: 'graph-v2', env: { ...process.env, ABLA_ANALYSIS_DEBUG_HEAP: '1' } });
    await s.analyze();
    const heap = (await s.rpc('debug/heap', {})).result;
    assert.ok(heap.start.live > 0 && heap.start.bytes.length === 16, JSON.stringify(heap.start));
    const steps = heap.steps.map((step) => step.step);
    assert.deepEqual(steps.slice(0, 2), ['start', 'side entry']);
    for (const held of ['query index', 'graphParsed', 'held parses', 'module state']) assert.ok(steps.includes(held), held);
    // Each step lets something go: what is live never grows by more than a collection's noise.
    for (let i = 1; i < heap.steps.length; i++) assert.ok(heap.steps[i].live <= heap.steps[i - 1].live + 65536, JSON.stringify(heap.steps));
    assert.ok(heap.steps.at(-1).live < heap.steps[0].live, 'letting everything go freed nothing');
    await s.close();
}

// Compare the cost of the same workspace scan under short and long paths.
// Only the extra bytes count, independent of the checkout path and stdlib size.
async function importableUriCost() {
    const name = 'importable-uri';
    fs.rmSync(path.join(root, name), { recursive: true, force: true });
    const files = { 'main.ab': 'fun main: int = 0\n' };
    const folder = 'a #%🍋';
    const extra = 'x'.repeat(96);
    const count = 32;
    for (let i = 0; i < count; i++) {
        files[`${folder}/part${i}.ab`] = `fun pathProbe${i}(): int = ${i}\n`;
    }
    const p = fixture(name, files);
    const s = await start(p, { mode: 'graph-v2', env: { ...process.env, ABLA_ANALYSIS_ALLOCATION_TRACE: '1' } });
    try {
        const { revision } = await s.analyze();
        const ask = prefix => succeeded(s, 'query/importable', { uri: uri(path.join(p, 'main.ab')), revision, prefix });
        const measure = async dir => {
            const result = await ask('pathProbe');
            const item = result.items.find(i => i.name === 'pathProbe0');
            assert.equal(item?.module, uri(path.join(p, dir, 'part0.ab')));
            await ask('noSuchProbeName');
            const log = fs.readFileSync(s.log, 'utf8');
            return Number([...log.matchAll(/^abla-analysis-allocation handled (-?\d+) /gm)].at(-1)[1]);
        };
        const short = await measure(folder);
        fs.renameSync(path.join(p, folder), path.join(p, folder + extra));
        const long = await measure(folder + extra);
        // Allow several copies of the path, but no allocation per byte.
        assert.ok(short > 0 && long > 0 && long - short < 24 * count * extra.length, `warm importable bytes: ${short} -> ${long}`);
    } finally {
        await s.close();
    }
}

// The same empty reply, with a class pass and then a possible extension.
// Neither should need a second copy of all symbols or a slice of every line.
async function memberScanCost() {
    const text = 'class Plain()\nclass Probe()\n// Probe.member\n'
        + Array.from({ length: 512 }, (_, i) => `fun unrelated${i}(): int = ${i}\n`).join('')
        + 'fun main: int = 0\n// x.zzz';
    const p = fixture('member-scan', { 'main.ab': text });
    const s = await start(p, { mode: 'graph-v2', env: { ...process.env, ABLA_ANALYSIS_ALLOCATION_TRACE: '1' } });
    try {
        const { revision } = await s.analyze();
        const measure = async type => {
            const result = await succeeded(s, 'query/members', { uri: uri(path.join(p, 'main.ab')), revision, offset: bytes(text), type });
            assert.deepEqual(result.items, []);
            const log = fs.readFileSync(s.log, 'utf8');
            return Number([...log.matchAll(/^abla-analysis-allocation handled (-?\d+) /gm)].at(-1)[1]);
        };
        await measure('Other'); // Warm the standard library index.
        const absent = await measure('Other');
        const plain = await measure('Plain');
        const probe = await measure('Probe');
        assert.ok(absent > 0 && plain > 0 && probe > 0 && plain - absent < 8192 && probe - plain < 8192,
            `warm member bytes: ${absent} -> ${plain} -> ${probe}`);
    } finally {
        await s.close();
    }
}

// A miss should scan top-level names without copying all the member keys.
async function importableMemberCost(count) {
    const p = fixture('importable-members', { 'main.ab': 'fun main: int = 0\n' });
    const library = fixture('member-library', {
        'abla/sample/entry.ab': Array.from({ length: count }, (_, i) =>
            `@inline fun string.member${i}(): int = ${i}\n`).join('') + 'fun sampleName(): int = 1\n',
    });
    const s = await start(p, { mode: 'graph-v2', env: { ...process.env, ABLA_STDLIB: library, ABLA_ANALYSIS_ALLOCATION_TRACE: '1' } });
    try {
        const params = { uri: uri(path.join(p, 'main.ab')), revision: (await s.analyze()).revision };
        const ask = prefix => succeeded(s, 'query/importable', { ...params, prefix });
        assert.deepEqual((await ask('sampleN')).items.map(x => x.name), ['sampleName']);
        assert.deepEqual((await ask('member')).items, []);
        const log = fs.readFileSync(s.log, 'utf8');
        return Number([...log.matchAll(/^abla-analysis-allocation handled (-?\d+) /gm)].at(-1)[1]);
    } finally {
        await s.close();
    }
}

// ABLA_ANALYSIS_ALLOCATION_TRACE: each phase of a request with the bytes it allocated, and nothing without the variable.
async function allocationTrace() {
    const few = await importableMemberCost(0);
    const many = await importableMemberCost(2048);
    // Even a single extra array of 2,048 key references would need 16 KiB.
    assert.ok(few > 0 && many > 0 && many - few < 16384, `warm importable bytes: ${few} -> ${many}`);
    await memberScanCost();
    await importableUriCost();
    const name = 'allocation-trace';
    fs.rmSync(path.join(root, name), { recursive: true, force: true });
    const p = fixture(name, { 'main.ab': 'import "dep.ab"\nfun main: int = answer()\n', 'dep.ab': 'fun answer: int {\n    42\n}\n' });
    const lines = (session) => fs.readFileSync(session.log, 'utf8').split('\n').filter((line) => line.startsWith('abla-analysis-allocation '));
    const plain = await start(p, { mode: 'graph-v2', log: 'plain.stderr' });
    await plain.analyze();
    await plain.close();
    assert.deepEqual(lines(plain), [], 'traced without ABLA_ANALYSIS_ALLOCATION_TRACE');
    const s = await start(p, { mode: 'graph-v2', log: 'traced.stderr', env: { ...process.env, ABLA_ANALYSIS_ALLOCATION_TRACE: '1' } });
    await s.analyze();
    await s.close();
    const phases = lines(s).map((line) => {
        // The phase, the bytes it allocated less what it freed, the collections so far.
        const fields = /^abla-analysis-allocation (.+) (-?\d+) (\d+)$/.exec(line);
        assert.ok(fields, line);
        return fields[1];
    });
    for (const phase of ['request parsed', 'graph documents', 'snapshot', 'handled', 'written']) assert.ok(phases.includes(phase), phase);
    assert.ok(phases.indexOf('graph documents') < phases.indexOf('snapshot') && phases.indexOf('snapshot') < phases.lastIndexOf('handled'), phases.join());
}

// After an analysis, a quiet spell of ABLA_ANALYSIS_IDLE_RELEASE_MS gives the free memory back once (until the next analysis), and
// the service answers as before; 0 never does. A release collects first, which a loaded runner can take well past the quiet spell
// (CI took more than the 400 ms this test once waited): the test waits up to 30 s for each release it expects.
async function idleRelease() {
    const name = 'idle-release';
    fs.rmSync(path.join(root, name), { recursive: true, force: true });
    const p = fixture(name, { 'main.ab': 'import "dep.ab"\nfun main: int = answer()\n', 'dep.ab': 'fun answer: int {\n    42\n}\n' });
    const releases = (session) => fs.readFileSync(session.log, 'utf8').split('\n').filter((line) => /^abla-analysis-idle released \d+ \d+$/.test(line)).length;
    const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
    const released = async (session, count) => {
        for (const deadline = Date.now() + 30000; releases(session) < count && Date.now() < deadline;) await pause(50);
        return releases(session);
    };
    const env = { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1' };
    const never = await start(p, { mode: 'graph-v2', log: 'never.stderr', env: { ...env, ABLA_ANALYSIS_IDLE_RELEASE_MS: '0' } });
    await never.analyze();
    await pause(300);
    await never.close();
    assert.equal(releases(never), 0, 'released with ABLA_ANALYSIS_IDLE_RELEASE_MS=0');
    const s = await start(p, { mode: 'graph-v2', log: 'idle.stderr', env: { ...env, ABLA_ANALYSIS_IDLE_RELEASE_MS: '50' } });
    await pause(300);
    assert.equal(releases(s), 0, 'released before any analysis');
    const first = await s.analyze();
    assert.equal(await released(s, 1), 1, 'no release after the analysis and a quiet spell');
    await pause(300);
    assert.equal(releases(s), 1, 'released again with no analysis between');
    const again = await s.analyze();
    sameReply(again, first);
    assert.equal(await released(s, 2), 2, 'no release after the second analysis');
    await s.close();
}

// With the reply written and no request waiting, the service collects when the next analysis would not fit in the collection step, so
// that it need not stop for it (an analysis here takes 53 MB). Not in a step that holds them all, not for one that takes more than two
// steps, and not with
// ABLA_ANALYSIS_IDLE_RELEASE_MS=0. The answers stay the same.
async function collectsAhead() {
    const name = 'collects-ahead';
    fs.rmSync(path.join(root, name), { recursive: true, force: true });
    const text = (value) => `import "dep.ab"\nfun main: int = answer() + ${value}\n`;
    const p = fixture(name, { 'main.ab': text(0), 'dep.ab': 'fun answer: int {\n    42\n}\n' });
    const run = async (label, step, idle, outside = false) => {
        const s = await start(p, { mode: 'graph-v2', log: `${label}.stderr`, env: { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1',
            ABLA_ANALYSIS_ALLOCATION_TRACE: '1', ABLA_ANALYSIS_INCREMENTAL_TYPING: '0', ABLA_ANALYSIS_COLLECTION_GROWTH_MB: String(step), ABLA_ANALYSIS_IDLE_RELEASE_MS: idle } });
        const replies = [];
        for (let version = 1; version <= 8; version++) {
            await succeeded(s, version === 1 ? 'document/open' : 'document/change', { uri: uri(path.join(p, 'main.ab')), version, text: text(version) });
            // A file the program does not import, typed by the idle analyze after the reply.
            if (outside) await succeeded(s, version === 1 ? 'document/open' : 'document/change', { uri: uri(path.join(p, 'check.ab')), version, text: `import "dep.ab"\nfun check: int = answer() + ${version}\n` });
            replies.push(await s.analyze());
            if (outside) {
                assert.deepEqual(replies.at(-1).deferred, ['outside-types']);
                await s.analyze();
            }
            await new Promise((resolve) => setTimeout(resolve, 150));
        }
        await s.close();
        // The collections between two requests, and those while one was handled.
        let ahead = 0, during = 0, before = 0;
        for (const line of fs.readFileSync(s.log, 'utf8').split('\n')) {
            if (/^abla-analysis-idle collected \d+ \d+$/.test(line)) ahead++;
            const sample = /^abla-analysis-allocation (.+) -?\d+ (\d+)$/.exec(line);
            if (sample === null) continue;
            if (sample[1] === 'handled') during += Number(sample[2]) - before;
            if (sample[1] === 'handled' || sample[1] === 'request read') before = Number(sample[2]);
        }
        return { replies, ahead, during };
    };
    const off = await run('off', 128, '0');
    const on = await run('on', 128, '60000');
    const roomy = await run('roomy', 4096, '60000');
    const tight = await run('tight', 16, '60000');
    assert.ok(off.during > 1 && off.ahead === 0, `off: ${off.during} during, ${off.ahead} ahead`);
    // The second analysis sets the step, which the garbage of the first has already passed.
    assert.ok(on.during <= 1 && on.ahead > 1, `on: ${on.during} during, ${on.ahead} ahead`);
    assert.ok(roomy.during === 0 && roomy.ahead === 0, `roomy: ${roomy.during} during, ${roomy.ahead} ahead`);
    assert.ok(tight.during > 0 && tight.ahead === 0, `tight: ${tight.during} during, ${tight.ahead} ahead`);
    const outside = await run('outside', 16, '60000', true);
    assert.ok(outside.ahead > 1, `outside: ${outside.during} during, ${outside.ahead} ahead`);
    for (const other of [on, roomy, tight]) other.replies.forEach((reply, index) => sameReply(reply, off.replies[index]));
}

// With `interruptAnalysis` an edit that comes in while an analyze runs stops it: the reply is `stale_revision`, in its place, and nothing of the
// stopped analysis shows in a later answer, wherever it stopped.
async function interrupted(mode) {
    const name = `interrupted-${mode}`;
    fs.rmSync(path.join(root, name), { recursive: true, force: true });
    const main = (value, head = '', more = '') => `import "dep.ab"\n${head}fun <T> twice(x: T): array<T> = [x, x]\nfun main: int {\n    val n = answer(${value}) + twice(${value}).size${more}\n    for (b in [Box(n), Box(2)]) if (b.area() > ${value}) return b.area()\n    n\n}\n`;
    // The standard library's compile-time code ($sql, $json) runs in the analysis, and keeps its state in files of the service's private
    // directory; the project's own never runs.
    const compileTime = (value) => main(value, `import "abla/sql"\nimport "abla/json"\nimport "abla/compiler"\n#compilerGrant("filesystem.write")\nval wrote = #compilerWriteFile("${path.join(root, name, 'written')}", "bad")\n` +
        `fun query(id: int): int { val q = \$sql("SELECT \${id + ${value}}::integer"); q.parameters.size }\nfun body(id: int): string = jsonStringify(\$json { "id": id, "value": ${value} })\n`, ' + query(1) + body(2).size');
    const dep = (value) => `class Box(val w: int) {\n    fun area(): int = this.w * ${value}\n}\nfun answer(n: int): int {\n    var s = ${value}\n    for (i in 0 until n) s += i\n    s\n}\n`;
    const p = fixture(name, { 'main.ab': main(0), 'dep.ab': dep(0) },
        'name = "interrupted"\nentry = "main.ab"\ncompileCapabilities = ["filesystem.write"]\n');
    const files = { 'main.ab': main, 'dep.ab': dep };
    const writes = (label) => {
        const directory = path.join(p, `writes-${label}`);
        fs.mkdirSync(directory);
        return { ABLA_CACHE_DIR: directory, XDG_CACHE_HOME: directory, TMPDIR: directory };
    };
    // What a service has written, without the process numbers and random parts of its names, and the sizes.
    const written = (label) => fs.readdirSync(path.join(p, `writes-${label}`), { recursive: true, withFileTypes: true })
        .map((entry) => entry.name.replace(/\d+(\.[0-9a-f]+)?$/, '') + (entry.isFile() ? ` ${fs.statSync(path.join(entry.parentPath, entry.name)).size}` : '')).sort();
    const raw = async (label, params, env = {}) => {
        const s = await start(p, { mode, log: `${label}.stderr`, initialize: false, env: { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1', ...env } });
        const init = await s.rpc('initialize', { workspaceRoots: [p], analysisMode: mode, unusedImports: true, ...params });
        assert.ok(init.result.capabilities.includes('analysis-interrupt-v1'));
        // Requests written together, and their replies, which must come in the same order.
        s.together = async (...requests) => {
            const first = s.id + 1;
            s.process.stdin.write(requests.map(([method, body]) => JSON.stringify({ schema: 1, id: ++s.id, method, params: body }) + '\n').join(''));
            const replies = [];
            for (let i = 0; i < requests.length; i++) {
                const reply = JSON.parse((await s.lines.next()).value);
                assert.equal(reply.id, first + i, 'a reply out of its place');
                replies.push(reply);
            }
            return replies;
        };
        let version = 0;
        s.edit = (file, value) => [version++ === 0 ? 'document/open' : 'document/change', { uri: uri(path.join(p, file)), version, text: files[file](value) }];
        return s;
    };
    const plain = (reply) => JSON.parse(JSON.stringify(reply, (key, value) => key === 'revision' || key === 'version' ? undefined : value));
    const stale = (reply) => reply.error?.code === 'stale_revision';
    // Stopped at each place in turn (every point, and a sample of the bodies), then asked again: what a service that is never stopped says.
    const a = await raw('stepped', { interruptAnalysis: true }, { ABLA_ANALYSIS_STOP_STEP: '3000', ...writes('stepped') });
    // The service answers in a process of its own, below the one started here (ABLA_ANALYSIS_SCRATCH) and the launcher's supervisors, if
    // the compiler is started by build/ablac: that one starts nothing.
    const childrenOf = (pid) => fs.readdirSync(`/proc/${pid}/task`)
        .flatMap((task) => fs.readFileSync(`/proc/${pid}/task/${task}/children`, 'utf8').split(' ').filter((child) => child !== ''));
    const servicesBelow = (pid) => childrenOf(pid).flatMap((child) =>
        fs.readFileSync(`/proc/${child}/cmdline`, 'utf8').startsWith('/proc/self/exe\0analyze\0') ? [child] : servicesBelow(child));
    const b = await raw('whole', {}, writes('whole'));
    let stops = 0;
    for (let value = 1; ; value++) {
        assert.ok(value < 400, 'the places do not end');
        // ($sql makes an analysis slow: for the first places only, those behind the reading of the project, where it runs.)
        const edits = [['dep.ab', dep(value)], ['main.ab', value <= 6 ? compileTime(value) : main(value)]]
            .map(([file, text]) => ['document/' + (value === 1 ? 'open' : 'change'), { uri: uri(path.join(p, file)), version: value, text }]);
        const first = (await a.together(...edits, ['analyze', {}])).at(-1);
        const whole = (await b.together(...edits, ['analyze', {}])).at(-1);
        if (value === 1) noErrors(whole.result);
        if (process.platform === 'linux') {
            const services = servicesBelow(a.process.pid);
            assert.equal(services.length, 1);
            assert.deepEqual(childrenOf(services[0]), [], 'a process runs after a stop');
        }
        if (stale(first)) {
            stops++;
            const [second] = await a.together(['analyze', {}]);
            sameReply(plain(second.result), plain(whole.result), `stopped ${stops} times`);
            assert.deepEqual(written('stepped'), written('whole'), 'a stopped analysis left other files');
            if (value === 1) assert.ok(written('whole').some((entry) => / \d+$/.test(entry)), 'the compile-time code kept no state');
        } else {
            sameReply(plain(first.result), plain(whole.result));
            break;
        }
    }
    await a.close();
    await b.close();
    for (const label of ['stepped', 'whole']) assert.deepEqual(written(label), [], `files stay after the service: ${label}`);
    assert.ok(!fs.existsSync(path.join(p, 'written')), "the project's own compile-time code ran");
    const places = new Set([...fs.readFileSync(a.log, 'utf8').matchAll(/^abla-analysis-stop at ([a-z ]+) \d+ ms/gm)].map((match) => match[1]));
    for (const place of ['loaded', 'module', 'replayed', 'requests', 'arguments', 'signature', 'declaration', 'body', 'method body', 'prepared', 'typed', 'aliases', 'declarations', 'names', 'conversion', 'document', 'built']) {
        assert.ok(places.has(place), `never stopped at '${place}': ${[...places]}`);
    }
    // An edit behind the analyze: it stops. Any other request first, or half an edit: it does not. A client that did not ask for it: never.
    const s = await raw('real', { interruptAnalysis: true });
    let replies = await s.together(s.edit('main.ab', 1), ['analyze', {}], s.edit('main.ab', 2), ['analyze', {}]);
    assert.ok(stale(replies[1]), JSON.stringify(replies[1]).slice(0, 200));
    assert.equal(replies[2].error, undefined);
    assert.ok(replies[3].result.documents.some((document) => document.text === main(2)));
    replies = await s.together(s.edit('main.ab', 3), ['analyze', {}], ['cancelled/unknown', {}], s.edit('main.ab', 4));
    assert.ok(replies[1].result.documents.some((document) => document.text === main(3)));
    const late = JSON.stringify({ schema: 1, id: s.id + 2, method: 'document/change', params: s.edit('main.ab', 5)[1] }) + '\n';
    s.process.stdin.write(JSON.stringify({ schema: 1, id: s.id + 1, method: 'analyze', params: {} }) + '\n' + late.slice(0, 90));
    assert.ok(JSON.parse((await s.lines.next()).value).result.documents.some((document) => document.text === main(4)));
    s.process.stdin.write(late.slice(90));
    s.id += 2;
    assert.equal(JSON.parse((await s.lines.next()).value).result, null);
    await s.close();
    const off = await raw('off', {});
    replies = await off.together(off.edit('main.ab', 1), ['analyze', {}], off.edit('main.ab', 2), ['analyze', {}]);
    assert.ok(replies[1].result.documents.some((document) => document.text === main(1)));
    assert.ok(replies[3].result.documents.some((document) => document.text === main(2)));
    await off.close();
}

// A module's file replaced by one of the same size and modification time (as an archive with fixed times can) is read again:
// by a new file renamed over it, then by a rewrite in place whose modification time is put back, which only the change time shows.
async function replacedFiles() {
    const contents = (value) => `fun answer: int = ${value}\n`;
    const p = fixture('replaced-files', {
        'main.ab': 'import "dep.ab"\nfun main: int = answer()\n',
        'dep.ab': contents(42),
    });
    const dep = path.join(p, 'dep.ab');
    const put = (file, value) => {
        fs.writeFileSync(file, contents(value));
        fs.utimesSync(file, 1000000000, 1000000000);
    };
    put(dep, 42);
    const stamp = () => fs.statSync(dep, { bigint: true });
    const log = 'replaced.stderr';
    const s = await start(p, { mode: 'graph-v2', log, env: { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1' } });
    const held = () => (fs.readFileSync(path.join(p, log), 'utf8').match(/unchanged inputs: held answer/g) ?? []).length;
    let last = await s.analyze();
    noErrors(last);
    assert.equal(doc(last, dep).text, contents(42));
    const replace = async (value, write, sameInode) => {
        const before = stamp();
        write();
        const after = stamp();
        assert.deepEqual([after.size, after.mtimeNs], [before.size, before.mtimeNs], 'the size and modification time stay');
        assert.equal(after.ino === before.ino, sameInode);
        if (sameInode) assert.notEqual(after.ctimeNs, before.ctimeNs);
        const count = held();
        const next = await s.analyze();
        assert.notEqual(next.revision, last.revision, `${value}: a replaced file is a new revision`);
        assert.equal(doc(next, dep).text, contents(value));
        assert.equal(held(), count);
        // Nothing changed since: the held answer.
        last = await s.analyze();
        assert.equal(last.revision, next.revision);
        assert.equal(held(), count + 1, `${value}: an unchanged revision was reloaded`);
    };
    await replace(43, () => {
        put(`${dep}.new`, 43);
        fs.renameSync(`${dep}.new`, dep);
    }, false);
    await replace(44, () => put(dep, 44), true);
    await s.close();
}

async function unchangedInputs() {
    const rev = '1'.repeat(40);
    const digest = '2'.repeat(40);
    fs.rmSync(path.join(root, 'unchanged-inputs'), { recursive: true, force: true });
    const p = fixture('unchanged-inputs', {
        'main.ab': 'import "dep.ab"\nimport "package/pkg"\nfun main: int = answer() + pkgValue()\n',
        'dep.ab': 'fun answer: int = 42\n',
        'abla.lock': `version = 2\n\n[[package]]\nname = "pkg"\nprovider = "git"\nidentity = "git:/nowhere"\nsource = "/nowhere"\nselector-kind = "branch"\nselector = "main"\nrevision = "${rev}"\ndigest = "${digest}"\nentry = "pkg.ab"\n`,
        'vendor/pkg/.abla-revision': rev,
        'vendor/pkg/.abla-digest': digest,
        'vendor/pkg/pkg.ab': 'fun pkgValue: int = 1\n',
    });
    const log = 'unchanged.stderr';
    const s = await start(p, { mode: 'graph-v2', log, env: { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1' } });
    const held = () => (fs.readFileSync(path.join(p, log), 'utf8').match(/unchanged inputs: held answer/g) ?? []).length;
    const text = (result, file) => result.documents.find(d => d.uri.endsWith(file))?.text;
    const a = await s.analyze();
    assert.ok(a.complete, JSON.stringify(a.issues));
    const b = await s.analyze();
    assert.equal(b.revision, a.revision);
    assert.deepEqual(b.documents.map(d => [d.uri, d.text]), a.documents.map(d => [d.uri, d.text]));
    assert.equal(held(), 1, 'an unchanged revision was reloaded');
    // On disk, the same size: a new revision with the new text.
    fs.writeFileSync(path.join(p, 'dep.ab'), 'fun answer: int = 43\n');
    const c = await s.analyze();
    assert.notEqual(c.revision, b.revision);
    assert.equal(text(c, '/dep.ab'), 'fun answer: int = 43\n');
    assert.equal(held(), 1);
    // A prepared copy appears: `package/pkg` now resolves to it, not to vendor/. Its markers are the lock row's (revision, digest and
    // source): a copy the lock does not describe is not the package (docs/packages.md).
    fs.mkdirSync(path.join(p, '.abla/packages/pkg/source'), { recursive: true });
    fs.writeFileSync(path.join(p, '.abla/packages/pkg/revision'), rev);
    fs.writeFileSync(path.join(p, '.abla/packages/pkg/digest'), digest);
    fs.writeFileSync(path.join(p, '.abla/packages/pkg/source-url'), '/nowhere');
    fs.writeFileSync(path.join(p, '.abla/packages/pkg/entry.ab'), 'import "source/pkg.ab"\n');
    fs.writeFileSync(path.join(p, '.abla/packages/pkg/source/pkg.ab'), 'fun pkgValue: int = 2\n');
    const d = await s.analyze();
    assert.notEqual(d.revision, c.revision);
    assert.ok(d.documents.some(doc => doc.uri.includes('/.abla/packages/pkg/')), JSON.stringify(d.documents.map(doc => doc.uri)));
    assert.equal(held(), 1);
    // The manifest.
    fs.appendFileSync(path.join(p, 'abla.toml'), '# changed\n');
    const e = await s.analyze();
    assert.notEqual(e.revision, d.revision);
    assert.equal(held(), 1);
    // And unchanged again: held.
    const f = await s.analyze();
    assert.equal(f.revision, e.revision);
    assert.equal(held(), 2);
    await s.close();
}


const mapEntriesSuggestion = async (mode) => {
    const source = `fun supported(items: Map<string, int>, fallback: string): int {
    var total = 0
    for (key in items.keys()) {
        val value = items.get(key)
        total += value ?? 0
    }
    total
}

fun keepOtherKey(items: Map<string, int>, fallback: string): int {
    var total = 0
    for (key in items.keys()) {
        val value = items.get(fallback)
        total += value ?? 0
    }
    total
}

fun main: int = supported(Map<string, int>(), "")
`;
    const p = fixture('map-entries-suggestion-' + mode, { 'main.ab': source });
    const entry = path.join(p, 'main.ab');
    const session = await start(p, { mode });
    try {
        const snapshot = await session.analyze();
        assert.equal(snapshot.complete, true);
        const hints = doc(snapshot, entry).diagnostics.filter(d => d.code === 'W_MAP_ENTRIES');
        assert.equal(hints.length, 1, JSON.stringify(doc(snapshot, entry).diagnostics));
        assert.match(hints[0].message, /allocates a snapshot/);
        assert.equal(hints[0].fixes?.length ?? 0, 0);
        const mutated = source.replace('items.get(key)', 'items.get(fallback)');
        await succeeded(session, 'document/open', { uri: uri(entry), version: 1, text: mutated });
        const edited = await session.analyze();
        assert.equal(edited.complete, true);
        assert.equal(doc(edited, entry).diagnostics.filter(d => d.code === 'W_MAP_ENTRIES').length, 0);
    } finally {
        await session.close();
    }
};

const tests = { map_entries_suggestion: () => mapEntriesSuggestion('graph-v1'), map_entries_suggestion_v2: () => mapEntriesSuggestion('graph-v2'), outside_navigation: () => outsideNavigationCoverage('graph-v1'), outside_navigation_v2: () => outsideNavigationCoverage('graph-v2'), qualified_receivers: () => qualifiedReceivers('graph-v1'), qualified_receivers_v2: () => qualifiedReceivers('graph-v2'), unchanged_inputs: unchangedInputs, replaced_files: replacedFiles, debug_heap: debugHeap, allocation_trace: allocationTrace, idle_release: idleRelease, collects_ahead: collectsAhead, interrupted: () => interrupted('graph-v1'), interrupted_v2: () => interrupted('graph-v2'), quick_fixes: quickFixes, completion_support: () => completionSupport('graph-v1'), completion_support_v2: () => completionSupport('graph-v2'), outside_types: () => outsideTypes('graph-v1'), outside_types_v2: () => outsideTypes('graph-v2'), outside_diagnostics: () => outsideDiagnostics('graph-v1'), outside_diagnostics_v2: () => outsideDiagnostics('graph-v2'), held_parses: () => heldParses('graph-v1'), held_parses_v2: () => heldParses('graph-v2'), outside_import_fix: () => outsideImportFix('graph-v1'), outside_import_fix_v2: () => outsideImportFix('graph-v2'), outside_hierarchy: () => outsideHierarchy('graph-v1'), outside_hierarchy_v2: () => outsideHierarchy('graph-v2'), outside_import_edits: () => outsideImportEdits('graph-v1'), outside_import_edits_v2: () => outsideImportEdits('graph-v2'), outside_edits: () => outsideEdits('graph-v1'), outside_edits_v2: () => outsideEdits('graph-v2'), compound_assignment: () => compoundAssignmentFix('graph-v1'), compound_assignment_v2: () => compoundAssignmentFix('graph-v2'), redundant_return: () => redundantReturnFix('graph-v1'), redundant_return_v2: () => redundantReturnFix('graph-v2'), index_loop: () => indexLoopFix('graph-v1'), index_loop_v2: () => indexLoopFix('graph-v2'), logical_assignment: () => logicalAssignmentFix('graph-v1'), logical_assignment_v2: () => logicalAssignmentFix('graph-v2'), idiom_mapped_visibility: idiomMappedVisibility, idiom_hints: () => idiomHints('graph-v1'), idiom_hints_v2: () => idiomHints('graph-v2'), body_replay: incrementalBodyReplay, disk_stale: diskStale, inferred_replay: inferredReplay, hint_replay: incrementalHintReplay, unused_import_replay: incrementalUnusedImportReplay, regex_definitions: typedRegexDefinitions, validate_occurrences: validateOccurrences, sql: sqlSubparsers, subparsers, documentation: () => documentation('graph-v1'), documentation_v2: () => documentation('graph-v2'), field_assign: () => fieldAssign('graph-v1'), field_assign_v2: () => fieldAssign('graph-v2'), destructured_names: () => destructuredNames('graph-v1'), destructured_names_v2: () => destructuredNames('graph-v2'), outside_queries: () => outsideQueries('graph-v1'), outside_queries_v2: () => outsideQueries('graph-v2'), members: () => membersQuery('graph-v1'), members_v2: () => membersQuery('graph-v2'), resource_fields: () => resourceFields('graph-v1'), resource_fields_v2: () => resourceFields('graph-v2'), generic_bodies: () => genericBodies('graph-v1'), generic_bodies_v2: () => genericBodies('graph-v2'), template_names: () => templateNames('graph-v1'), template_names_v2: () => templateNames('graph-v2'), outside_rewritten: () => outsideRewrittenTypes('graph-v1'), outside_rewritten_v2: () => outsideRewrittenTypes('graph-v2'), inferred_details: () => inferredDetails('graph-v1'), inferred_details_v2: () => inferredDetails('graph-v2'), delegated_fields: () => delegatedFields('graph-v1'), delegated_fields_v2: () => delegatedFields('graph-v2'), enum_cases: () => enumCases('graph-v1'), enum_cases_v2: () => enumCases('graph-v2'), for_index: () => forIndex('graph-v1'), for_index_v2: () => forIndex('graph-v2'), builtins: () => builtins('graph-v1'), builtins_v2: () => builtins('graph-v2'), local_names: () => localNames('graph-v1'), local_names_v2: () => localNames('graph-v2'), relative_import_fix: () => relativeImportFix('graph-v1'), prelude_calls: () => preludeCalls('graph-v1'), prelude_calls_v2: () => preludeCalls('graph-v2'), relative_import_fix_v2: () => relativeImportFix('graph-v2'), generic_type_names: () => genericTypeNames('graph-v1'), generic_type_names_v2: () => genericTypeNames('graph-v2'), type_names: () => typeNames('graph-v1'), type_names_v2: () => typeNames('graph-v2'), since, edit_sequence: editSequence, edit_sequence_v2: () => editSequence('graph-v2'), stable_ids: stableIds, simple, alias_private: aliasPrivate, generic_fields: genericFields, no_eval: noEval, strict, symlinks, negative_protocol: negativeProtocol, packages, contract_surface: contractSurface, disk_revision: diskRevision, queries, trusted_hover: trustedHover, projections, named_calls: namedCalls, hierarchy: () => hierarchy('graph-v1'), hierarchy_v2: () => hierarchy('graph-v2'), pending_replay: pendingReplay, own_members: () => ownMembers('graph-v1'), own_members_v2: () => ownMembers('graph-v2'), importable: () => importableNames('graph-v1'), importable_v2: () => importableNames('graph-v2') };
async function checkedScalarBody(calls = false, operators = false, locals = false, returns = false, strings = false, fields = false, extended = false, parens = false, loops = false, imported = false, globals = false, arrays = false, importedCalls = false, constructors = false, records = false) {
    // An imported class: declared in its own module. Imported functions: of two modules of the project and the standard library.
    const head = (imported ? 'import "./point.ab"\n' : '') + (importedCalls ? 'import "./lib.ab"\nimport "./other.ab"\nimport "abla/bits"\nimport "abla/math"\n' : '') + (constructors ? 'import "./box.ab"\n' : '') + (records ? 'fun answer(left: int, right: int, ps: array<Pair>, ts: array<Tagged>): int ' : arrays ? 'fun answer(left: int, right: int, xs: array<int>, names: array<string>): int ' : locals || returns || loops ? 'fun answer(left: int, right: int): int ' : strings ? 'fun answer(left: int, right: int, text: string): int = '
        : fields ? 'fun answer(left: int, right: int, p: Point): int = ' : constructors ? 'fun answer(left: int, right: int, q: Pair): int = ' : calls ? '@noinline\nfun answer(left: int, right: int): int = ' : 'fun answer(left: int, right: int): int = ');
    // A field of another type (`tags`) is never read, but does not keep the class from the checker.
    // `inner` is of another plain class, whose fields a chain `p.inner.k` reads.
    const point = 'class Inner(val k: int, val tag: string = "i")\n' +
        'class Point(val x: int, var y: int, val label: string = "p", val tags: array<string> = [], val weights: array<int> = [], val inner: Inner = Inner(1)) {\n    fun total(): int = this.x + this.y\n    fun scaled(k: int): int = this.x * k\n    fun name(): string = this.label\n    fun prefixed(text: string): string = text + this.label\n    fun named(text: string): bool = text == this.label\n}\n';
    const block = (...lines) => '{\n' + lines.map(line => '    ' + line + '\n').join('') + '}';
    const initial = calls ? 'step(left) + right' : locals ? block('val t = left + right', 't') : returns ? block('if (left < 0) return right', 'left + right') : strings ? 'text.size + left' : fields ? 'p.x + left'
        : globals ? 'LIMIT + left' : records ? block('var s = ps.size', 'for (e in ps) s += e.a', 's + left') : constructors ? 'area(q) + left' : importedCalls ? 'twice(left) + other(right) + bitAnd(left, right)' : arrays ? block('var s = xs.size', 'for (x in xs) s += x', 's + left') : loops ? block('var s = 0', 'for (i in 0 until left) s += i', 's + right') : 'left + right';
    // A global `i`: the loop's `i` ends with the loop, so a later `i` is the global, left to full typing.
    const rest = '\nfun later(): int = 7\n' + (loops ? 'val i: int = 3\n' : '')
        // Global values after the function: their offsets move with each edit. `NAMES` is not a scalar.
        + (globals ? 'val LIMIT: int = 40\nval scale = 3\nvar counter: int = 0\nval NAMES: array<string> = []\nval SEEN: Map<int, bool> = Map()\n' : '') + (calls
        // `stepped`: a function of the module whose body is not a checked one (calls, a loop); its interface is what a caller needs.
        ? 'fun step(n: int): int = n + 1\n@noinline\nfun shift(n: int): int = n * 2\nfun stepped(n: int): int {\n    var s = step(n)\n    while (s > 100) s -= 7\n    return shift(s)\n}\n' : '') + (fields && !imported ? point : '')
        // A plain class and a function that takes it; another module's are in box.ab.
        + (constructors || records ? 'class Pair(val a: int, val b: int, val name: string = "pair")\nfun area(q: Pair): int = q.a * q.b\n' : '')
        // A class with a field of another plain class, constructed with that class's constructor as the argument.
        + (constructors || records ? 'class Tag(val k: int, val label: string)\nclass Tagged(val a: int, val tag: Tag)\nfun tagged(x: Tagged): int = x.a * x.tag.k\n' : '');
    const main = 'import "./dep.ab"\n' + (imported ? 'import "./point.ab"\n' : '') + (importedCalls ? 'import "./shadow.ab"\n' : '') + (extended ? 'import "./ext.ab"\n' : '') + 'fun main: int = answer(2, 3' + (records ? ', [Pair(4, 5)], [Tagged(1, Tag(2, "t"))]' : constructors ? ', Pair(4, 5)' : arrays ? ', [1, 2, 3], ["a", "b"]' : strings ? ', "abc"' : fields ? ', Point(4, 5)' : '') + ') + later()\n';
    const p = fixture(calls ? 'checked-calls' : operators ? 'checked-operators' : locals ? 'checked-locals' : returns ? 'checked-returns' : strings ? 'checked-strings' : extended ? 'checked-extended' : imported ? 'checked-imported' : globals ? 'checked-globals' : records ? 'checked-records' : constructors ? 'checked-constructors' : importedCalls ? 'checked-calls-imported' : arrays ? 'checked-arrays' : loops ? 'checked-loops' : parens ? 'checked-parens' : fields ? 'checked-fields' : 'checked-scalar', {
        'abla.toml': 'name = "checked-scalar"\nentry = "main.ab"\nvisibility = "imports"\n',
        'main.ab': main,
        'dep.ab': head + initial + rest,
        // An extension of the class, which no body names until `p.twice()`: a body that does is left to full typing.
        ...(imported ? { 'point.ab': point } : {}),
        ...(constructors ? { 'box.ab': 'class Box(val w: int, val h: int)\nfun volume(b: Box, d: int): int = b.w * b.h * d\n' } : {}),
        // `hidden` is private, `pair` overloaded, `withDefault` defaulted, and `bitOr` shadows the standard library's.
        ...(importedCalls ? {
            'lib.ab': 'fun twice(n: int): int = n * 2\nfun third(n: int): int = n / 3\nprivate fun hidden(n: int): int = n\n' +
                'fun pair(a: int): int = a\nfun pair(a: int, b: int): int = a + b\nfun withDefault(n: int, k: int = 1): int = n * k\n' +
                'val LIB_STEP = 4\nval LIB_NEG = -2.0\nprivate val LIB_HIDDEN = 3\n',
            'other.ab': 'fun other(n: int): int = n - 1\n',
            // Not imported by dep.ab, whose `bitOr` is the standard library's, but the project has two of that name.
            'shadow.ab': 'fun bitOr(left: int, right: int): int = left + right\n',
        } : {}),
        ...(extended ? { 'ext.ab': 'import "./dep.ab"\nfun Point.twice(): int = this.x * 2\n' } : {}),
    });
    const file = path.join(p, 'dep.ab');
    const options = { mode: 'graph-v2', unusedImports: true };
    const trace = { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1' };
    const replay = await start(p, { ...options,
        env: { ...trace, ABLA_ANALYSIS_INCREMENTAL_TYPING: '2', ABLA_ANALYSIS_CHECK: '1' }, log: 'scalar.stderr' });
    const full = await start(p, { ...options,
        env: { ...trace, ABLA_ANALYSIS_INCREMENTAL_TYPING: '0', ABLA_ANALYSIS_CHECK: '0' }, log: 'full.stderr' });
    const sessions = [replay, full];
    let revision;
    let version = 0;
    const check = async (text, expectedHits) => {
        const [actual, expected] = await Promise.all(sessions.map(s => s.analyze()));
        sameReply(actual, expected);
        if (revision !== undefined) {
            const [delta, ref] = await Promise.all(sessions.map(s => s.rpc('analyze', { since: revision })));
            sameReply(delta, ref);
        }
        revision = actual.revision;
        const expression = text.slice(head.length, -rest.length);
        const field = expression.indexOf('p.');
        const foundUse = calls ? /(?:step|shift)\(/u.exec(expression)?.index : fields && field >= 0 ? field + 2 : expression.indexOf('left');
        const use = foundUse === undefined || foundUse < 0 ? -1 : head.length + foundUse;
        const editor = use < 0
            ? { uri: uri(path.join(p, 'main.ab')), offset: bytes(main.slice(0, main.indexOf('later()'))), revision }
            : { uri: uri(file), offset: bytes(text.slice(0, use)), revision };
        for (const method of ['query/definition', 'query/hover', 'query/references']) {
            const [found, ref] = await Promise.all(sessions.map(s => s.rpc(method, editor)));
            sameReply(found, ref);
        }
        const log = fs.readFileSync(replay.log, 'utf8');
        assert.equal(log.match(/rechecked one scalar body/g)?.length ?? 0, expectedHits, log);
        assert.ok(!/abla-analysis-check.*(?:DIFFERENT|FAILED)/.test(log), log);
        if (version === 1 || version === 8) {
            const at = bytes(text.slice(0, text.lastIndexOf('7')));
            const params = { baseRevision: revision, edits: [{ uri: uri(file), start: at, end: at + 1, newText: '8' }] };
            const [found, ref] = await Promise.all(sessions.map(s => s.rpc('refactor/validate', params)));
            sameReply(found, ref);
            assert.equal(found.result.valid, true, found.result.reason);
        }
    };
    const edit = async (expression, count) => {
        const text = head + expression + rest;
        version++;
        for (const session of sessions) {
            assert.ok(!('error' in await session.rpc(version === 1 ? 'document/open' : 'document/change', { uri: uri(file), version, text })));
        }
        await check(text, count);
    };
    try {
        await check(head + initial + rest, 0);
        let seed = 7907;
        let hits = 0;
        for (let i = 0; i < 8; i++) {
            seed ^= seed << 13;
            seed ^= seed >>> 17;
            seed ^= seed << 5;
            const n = (seed >>> 0) % 1000;
            const expression = calls
                ? (i % 2 ? 'step(right + ' + n + ')' : 'shift(left) + ' + n)
                : operators
                ? (i % 2 ? '(left / (right + ' + n + ')) % 7' : 'left << 2 | right ^ ' + n + ' & 255 >> 1 >>> 0')
                : locals
                ? (i % 2 ? block('val t: int = left * ' + n, 't % 7 + right') : block('val t = (right + ' + n + ') / 2', 't - left'))
                : returns
                ? (i % 2 ? block('if (left < ' + n + ') return right', 'left - right') : block('if (right > ' + n + ') { return left * 2 }', 'return left + right'))
                : strings
                ? (i % 2 ? 'text.size + left * ' + n : 'text[left % 3] + ' + n + ' - right')
                : fields
                ? (i % 2 ? 'p.y * ' + n + ' + right' : 'p.x - p.y + left + ' + n)
                // Bodies that end in a closing parenthesis, which the parsed expression ends before.
                : parens
                ? (i % 2 ? '(left + ' + n + ')' : 'left * (right - ' + n + ')')
                // An array of a class: its size, an element's fields, iteration, an element passed to a function.
                : records
                ? (i % 2 ? block('var s = 0', 'for (e in ps) s += e.a * ' + n + ' + area(e)', 'return s + ps[left % ps.size].b')
                    : block('var s = right', 'for (e in ps) if (e.name.size > ' + n + ') s += 1', 's'))
                // Constructor calls of a plain class, and class values passed to a function of the module.
                : constructors
                ? (i % 2 ? 'area(Pair(left, right + ' + n + ', "a")) + q.a' : 'area(q) * ' + n + ' - area(Pair(right, left, q.name))')
                : importedCalls
                ? (i % 2 ? 'twice(right + ' + n + ') + other(left) + bitXor(left, ' + n + ')' : 'third(left) * ' + n + ' + other(right) - bitAnd(right, ' + n + ')')
                // An array parameter's size, elements and iteration.
                : arrays
                ? (i % 2 ? block('var s = 0', 'for (x in xs) s += x * ' + n, 'return s + xs[left % xs.size]')
                    : block('var s = right', 'for (x in xs) if (x > ' + n + ') s += 1', 's'))
                : globals
                ? (i % 2 ? 'LIMIT * ' + n + ' + right' : 'left * scale + counter + ' + n)
                // Mutable locals, assignments, loops and their control.
                : loops
                ? (i % 2 ? block('var s = left', 'for (i in 0 until ' + n + ') s += i * right', 'return s')
                    : block('var s = right', 'for (i in left..' + n + ') {', '    if (i % 3 == 0) continue', '    s = s + i', '    if (s > 1000) break',
                        '}', 'while (s > ' + n + ') s -= 7', 'do { s += 1 } while (s < left)', 's'))
                : (i % 2 ? 'right + ' + n : 'left * ' + n + ' + right');
            await edit(expression, ++hits);
        }
        // String values: a literal, compared with a string field, a string parameter or a local of written type `string`.
        if (fields) await edit('(if (p.label == "p") p.x else p.y) + left', ++hits);
        // Member chains on string and scalar-array fields: their size and elements. Another array field's size: full typing.
        if (fields) await edit('p.label.size + p.weights.size * left', ++hits);
        if (fields) await edit('p.weights[left] + p.label[0]', ++hits);
        // Through a field of another class: its scalar and string fields.
        if (fields) await edit('p.inner.k * left + p.inner.tag.size', ++hits);
        if (strings) await edit('if (text == "abc") left else right', ++hits);
        if (locals) await edit(block('val t: string = "ab"', 'if (t != "ab") left else right'), ++hits);
        // `when` over values: as an expression, and as a statement.
        if (parens) await edit('when (left % 3) {\n    0 -> right\n    1, 2 -> left * 2\n    else -> 7\n}', ++hits);
        if (locals) await edit(block('val t = left', 'when (t) {', '    1 -> return right', '    else -> {}', '}', 't + 1'), ++hits);
        // Another local: the document's symbols change, so full typing.
        if (locals) await edit(block('val t = left', 'val u = t + 1', 'u'), hits);
        // Back to one local: the symbols change again, so full typing.
        if (locals) await edit(block('val t: int = left', 't'), hits);
        // Calls of its scalar methods: rechecked alone.
        if (fields) await edit('p.total() + p.scaled(left + 1) * right', ++hits);
        if (fields) await edit('p.scaled(right) - p.x', ++hits);
        // A method of a string result, read through its size and bytes: rechecked alone.
        if (fields) await edit('p.name().size + left', ++hits);
        if (fields) await edit('p.name()[0] - left', ++hits);
        // Methods of string parameters, and a string result as a value, compared: rechecked alone.
        if (fields) await edit('if (p.prefixed("a") != "ap") left else p.x', ++hits);
        if (fields) await edit('if (p.named(p.label) && p.name() == "p") right else left', ++hits);
        // An array-of-strings field's size (after a checked body now, so rechecked alone).
        if (fields) await edit('p.tags.size + left', ++hits);
        // The class's extension (ext.ab) changes nothing the body names, until the body names it: full typing.
        if (extended) await edit('p.twice() + left', hits);
        // (A local that shadows a global: checked_loops, its global `i`.)
        // A global array or Map read through its size (and the array's elements): rechecked alone. An element's own size is not a checked
        // read: full typing, which the edit after it starts from.
        if (globals) await edit('NAMES.size + left', ++hits);
        if (globals) await edit('SEEN.size + NAMES.size * left', ++hits);
        if (globals) await edit('NAMES[0].size + left', hits);
        // A Map global's value with a default: rechecked alone, though the parser's local for `??` is named by its offset, which moves
        // (after the body above, which was not a checked one, full typing first).
        if (globals) await edit('if (SEEN.get(left) ?? false) left else right', hits);
        if (globals) await edit('(if (SEEN.get(right + 1) ?? true) 1 else 0) + left', ++hits);
        if (globals) await edit('if (SEEN.get(left * 2) ?? false) right else left + SEEN.size', ++hits);
        // Another module's function that takes a class of its module: the first use of box.ab changes the import uses, so full typing;
        // the next edit keeps it used and is rechecked alone.
        if (constructors) await edit('volume(Box(left, 1), right) + area(q)', hits);
        if (constructors) await edit('volume(Box(right, left), 2) - area(q)', ++hits);
        // A constructor call that leaves a defaulted field out: full typing. Passing every field again: rechecked alone (only the new
        // body is given to the checker).
        if (constructors) await edit('area(Pair(left, right)) + left', hits);
        if (constructors) await edit('area(Pair(right, left)) + left', hits);
        if (constructors) await edit('area(Pair(right, left, "b")) + left', ++hits);
        if (constructors) await edit('area(Pair(left, right, "b")) + left', ++hits);
        // A constructor's argument that constructs another class: rechecked alone.
        if (constructors) await edit('tagged(Tagged(left, Tag(right, "t"))) + area(q)', ++hits);
        if (constructors) await edit('tagged(Tagged(right, Tag(left + 1, "u"))) - left', ++hits);
        if (importedCalls) {
            // The last use of `other.ab` goes: the import uses change (and W_UNUSED_IMPORT with them), so full typing. Then rechecked
            // alone, and the use comes back: full typing again.
            await edit('twice(left) + bitAnd(left, right)', hits);
            await edit('twice(right) + bitAnd(left, right)', ++hits);
            await edit('twice(left) + other(right) + bitAnd(left, right)', hits);
            await edit('twice(left) + other(left) + bitAnd(left, right)', ++hits);
            // An overload of another module (lib.ab's `pair`): the checker is given every one of the name, and picks as full typing does.
            await edit('pair(left) + pair(left, right) + other(left) + bitAnd(left, right)', ++hits);
            await edit('pair(right, left) - other(left) + bitAnd(left, right)', ++hits);
            // A private function, a defaulted parameter and a name the standard library shares: full typing (and each edit after one,
            // whose old body was not checked alone).
            for (const call of ['hidden(left)', 'withDefault(left)', 'bitOr(left, right)', 'twice(right)']) {
                await edit(call + ' + other(left) + bitAnd(left, right)', hits);
            }
            await edit('twice(left) + other(left) + bitAnd(left, right)', ++hits);
            // The callee's interface changes in an unsaved buffer, then the caller's body: each answer is full typing's.
            const library = path.join(p, 'lib.ab');
            const original = fs.readFileSync(library, 'utf8');
            let libraryVersion = 0;
            const change = async text => {
                libraryVersion++;
                for (const session of sessions) {
                    assert.ok(!('error' in await session.rpc(libraryVersion === 1 ? 'document/open' : 'document/change', { uri: uri(library), version: libraryVersion, text })));
                }
                const [actual, expected] = await Promise.all(sessions.map(s => s.analyze()));
                sameReply(actual, expected);
                revision = actual.revision;
            };
            // While `twice` returns `bool`, the body is an error, which full typing reports. Once the library is back (fully typed again,
            // clean), the next body edits are rechecked alone, against the restored interface.
            await change(original.replace('fun twice(n: int): int = n * 2', 'fun twice(n: int): bool = n > 2'));
            await edit('twice(right) + other(left) + bitAnd(left, right)', hits);
            await change(original);
            await edit('twice(left) + other(left) + bitAnd(left, right)', ++hits);
            await edit('twice(left) + other(right) + bitAnd(left, right)', ++hits);
            // The standard library's overloads (`fmin` of f64 and of f32): the first use of abla/math changes the import uses (full
            // typing), the next edit is rechecked alone.
            await edit('(if (fmin(1.0, 2.0) > 0.5) left else right) + other(right) + bitAnd(left, right)', hits);
            await edit('(if (fmax(2.0, 1.0) > 0.5) right else left) + other(right) + bitAnd(left, right)', ++hits);
            // Another module's global values (a negated literal too): lib.ab's import, unused by the body before, is used again (full
            // typing); then rechecked alone. Its private one is full typing's, which reports it (and the edit after it).
            await edit('twice(left) + LIB_STEP + other(right) + bitAnd(left, right)', hits);
            await edit('twice(right) * LIB_STEP + (if (LIB_NEG < 0.0) 1 else 0) + other(right) + bitAnd(left, right)', ++hits);
            await edit('LIB_HIDDEN + twice(right) + other(right) + bitAnd(left, right)', hits);
            await edit('twice(right) + LIB_STEP + other(right) + bitAnd(left, right)', hits);
            await edit('twice(left) - LIB_STEP + other(right) + bitAnd(left, right)', ++hits);
        }
        // A call of an array's method: full typing (and again from there), then rechecked alone.
        if (arrays) await edit(block('var s = 0', 'for (x in xs) s += x', 'xs.indexOf(s) + s'), hits);
        if (arrays) await edit(block('var s = 0', 'for (x in xs) s += x', 's - xs[0]'), hits);
        if (arrays) await edit(block('var s = 0', 'for (x in xs) s += x', 's - xs[1]'), ++hits);
        // An array of strings: its size, an element compared, iteration.
        if (arrays) await edit(block('var s = names.size', 'for (x in names) if (x == "a") s += 1', 'if (names[0] != "b") s else left'), ++hits);
        // From a body that was not checked alone: full typing; then rechecked alone.
        if (globals) await edit('LIMIT - scale * counter', hits);
        if (globals) await edit('LIMIT - scale * counter + 1', ++hits);
        // After the loop, `i` is the global (the loop's ends with it): rechecked alone, the read the global's.
        if (loops) await edit(block('var s = 0', 'for (i in 0 until left) s += i', 's + i'), ++hits);
        // An assignment of a `val`, and a `for` over a call: full typing.
        if (loops) await edit(block('val s = 0', 'for (i in 0 until left) s = i', 's'), hits);
        if (loops) await edit(block('var s = 0', 'for (i in later() until left) s += i', 's'), hits);
        // Back to the first loop: rechecked alone.
        if (loops) await edit(block('var s = 1', 'for (i in 0 until right) s *= 2', 's'), ++hits);
        await edit(records ? block('var s = 0', 'for (e in ps) s += e.a + true', 's') : constructors ? 'area(Pair(true, 1, "c")) + left' : importedCalls ? 'twice(true) + other(left) + bitAnd(left, right)' : calls ? 'step(true)' : operators ? 'left / true' : loops ? block('var s = 0', 'for (i in 0 until left) s += true', 's') : globals ? 'LIMIT + true' : arrays ? block('var s = 0', 'for (x in xs) s += true', 's') : locals ? block('val t: bool = left', '1') : returns ? block('if (left) return 1', '0') : strings ? 'text[true]' : fields ? 'p.label + 1' : 'true', hits);
        await edit(initial, hits);
        await edit(records ? block('var s = 0', 'for (e in ps) s += e.missing', 's') : constructors ? 'area(missing) + left' : importedCalls ? 'twice(left) + other(left) + missing(left)' : calls ? 'missing(left)' : arrays ? block('var s = 0', 'for (x in xs) s += missing', 's') : loops ? block('var s = 0', 'for (i in 0 until left) s += missing', 's') : locals ? block('val left = 1', 'left') : returns ? block('if (left < 1) return missing', 'left') : fields ? 'p.z + left' : 'left + missing', hits);
        await edit(calls ? 'step(right)' : locals || returns || loops || arrays || records ? block('right') : 'right', hits);
        await edit(calls ? 'shift(left)' : locals || returns || loops || arrays || records ? block('return left') : 'left', ++hits);
        // A field chain through an element: an index's and a loop variable's (`ts[0].tag.k`, `t.tag.k`), rechecked alone. (The locals `s` and
        // `t` are new first: the document's symbols change, so full typing.)
        if (records) await edit(block('var s = 0', 'for (t in ts) s += t.a', 's'), hits);
        if (records) await edit(block('var s = ts[0].tag.k', 'for (t in ts) s += t.tag.k * left', 's'), ++hits);
        if (records) await edit(block('var s = right', 'for (t in ts) if (t.tag.label.size > 1) s += t.a', 's + ts[left % ts.size].tag.k'), ++hits);
        // A function of the module with any body: rechecked alone, by its interface.
        if (calls) await edit('stepped(left) + step(right)', ++hits);
        if (calls) await edit('stepped(right) - shift(left)', ++hits);
    } finally {
        await Promise.all(sessions.map(s => s.close()));
    }
}

tests.checked_scalar = checkedScalarBody;
tests.checked_calls = () => checkedScalarBody(true);
tests.checked_operators = () => checkedScalarBody(false, true);
tests.checked_locals = () => checkedScalarBody(false, false, true);
tests.checked_returns = () => checkedScalarBody(false, false, false, true);
tests.checked_strings = () => checkedScalarBody(false, false, false, false, true);
tests.checked_fields = () => checkedScalarBody(false, false, false, false, false, true);
tests.checked_parens = () => checkedScalarBody(false, false, false, false, false, false, false, true);
tests.checked_loops = () => checkedScalarBody(false, false, false, false, false, false, false, false, true);
tests.checked_arrays = () => checkedScalarBody(false, false, false, false, false, false, false, false, false, false, false, true);
tests.checked_calls_imported = () => checkedScalarBody(false, false, false, false, false, false, false, false, false, false, false, false, true);
tests.checked_constructors = () => checkedScalarBody(false, false, false, false, false, false, false, false, false, false, false, false, false, true);
tests.checked_records = () => checkedScalarBody(false, false, false, false, false, false, false, false, false, false, false, false, false, false, true);
tests.checked_globals = () => checkedScalarBody(false, false, false, false, false, false, false, false, false, false, true);
tests.checked_fields_imported = () => checkedScalarBody(false, false, false, false, false, true, false, false, false, true);
tests.checked_fields_extended = () => checkedScalarBody(false, false, false, false, false, true, true);

tests.checked_interface = async () => {
    const base = 'fun interfaceSample(): int = 2+2\n';
    const reader = 'import "./provider.ab"\nfun sameSample(): bool = interfaceSample() == interfaceSample()\n';
    const root = fixture('checked-interface', {
        'abla.toml': 'name = "checked-interface"\nentry = "main.ab"\nvisibility = "imports"\n',
        'main.ab': 'import "./reader.ab"\nfun main: int = if (sameSample()) 0 else 1\n',
        'reader.ab': reader,
        'provider.ab': base,
    });
    const provider = uri(path.join(root, 'provider.ab'));
    const dependent = uri(path.join(root, 'reader.ab'));
    const offset = bytes(reader.slice(0, reader.indexOf('interfaceSample')));
    const env = { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1' };
    const replay = await start(root, { mode: 'graph-v2', unusedImports: true,
        env: { ...env, ABLA_ANALYSIS_INCREMENTAL_TYPING: '2', ABLA_ANALYSIS_CHECK: '1' }, log: 'interface.stderr' });
    const full = await start(root, { mode: 'graph-v2', unusedImports: true,
        env: { ...env, ABLA_ANALYSIS_INCREMENTAL_TYPING: '0', ABLA_ANALYSIS_CHECK: '0' }, log: 'full.stderr' });
    const sessions = [replay, full];
    let revision;
    const check = async expected => {
        const [actual, oracle] = await Promise.all(sessions.map(s => s.analyze()));
        sameReply(actual, oracle);
        if (revision !== undefined) {
            const [delta, ref] = await Promise.all(sessions.map(s => s.rpc('analyze', { since: revision })));
            sameReply(delta, ref);
        }
        revision = actual.revision;
        for (const method of ['query/definition', 'query/hover', 'query/references']) {
            const params = { uri: dependent, offset, revision };
            const [reply, ref] = await Promise.all(sessions.map(s => s.rpc(method, params)));
            sameReply(reply, ref);
        }
        const log = fs.readFileSync(replay.log, 'utf8');
        assert.equal(log.match(/rechecked scalar interface and dependents/g)?.length ?? 0, expected, log);
        assert.doesNotMatch(log, /abla-analysis-check.*(?:DIFFERENT|FAILED)/);
    };
    try {
        await check(0);
        let seed = 8917;
        for (let i = 1; i <= 10; i++) {
            seed ^= seed << 13;
            seed ^= seed >>> 17;
            seed ^= seed << 5;
            const digit = (seed >>> 0) % 10;
            const body = i % 2 ? 'f64 = ' + digit + '.0' : 'int = ' + digit + '+1';
            for (const session of sessions) {
                const reply = await session.rpc(i === 1 ? 'document/open' : 'document/change', {
                    uri: provider, version: i, text: 'fun interfaceSample(): ' + body + '\n',
                });
                assert.ok(!('error' in reply));
            }
            await check(i);
        }
        const start = base.indexOf('int =');
        const [checked, oracle] = await Promise.all(sessions.map(s => s.rpc('refactor/validate', {
            baseRevision: revision, edits: [{ uri: provider, start, end: bytes(base) - 1, newText: 'f64 = 4.0' }],
        })));
        sameReply(checked, oracle);
        assert.equal(checked.result.valid, true, checked.result.reason);
        const extraReader = reader + 'fun anotherCondition(): bool = true\n' +
            'fun withAnotherCall(): bool = anotherCondition() && (interfaceSample() == interfaceSample())\n';
        for (const session of sessions) {
            const reply = await session.rpc('document/open', { uri: dependent, version: 1, text: extraReader });
            assert.ok(!('error' in reply));
        }
        await check(10);
        for (const session of sessions) {
            const reply = await session.rpc('document/change', {
                uri: provider, version: 11, text: 'fun interfaceSample(): f64 = 4.0\n',
            });
            assert.ok(!('error' in reply));
        }
        await check(10);
        assert.match(fs.readFileSync(replay.log, 'utf8'), /fallback: interface dependencies/);
        for (const session of sessions) {
            const reply = await session.rpc('document/change', {
                uri: provider, version: 12, text: 'fun interfaceSample(): bool = true\n',
            });
            assert.ok(!('error' in reply));
        }
        await check(10);
    } finally {
        await Promise.all(sessions.map(s => s.close()));
    }
};

tests.long_void_body = async () => {
    const original = 'fun calculation(n: int): void {\n    var result = n\n' +
        Array.from({ length: 64 }, (_, step) => `    result = (result + ${100 + step}) * (result - ${200 + step})\n`).join('') +
        '    return\n}\n';
    assert.ok(bytes(original) > 1024);
    const p = fixture('long-void-body', { 'main.ab': 'fun main: int = 0\n', 'work.ab': original });
    const outside = path.join(p, 'work.ab');
    const trace = { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1' };
    const mode = 'graph-v2';
    const incremental = await start(p, { mode, log: 'incremental.stderr', env: { ...trace, ABLA_ANALYSIS_INCREMENTAL_TYPING: '2' } });
    const full = await start(p, { mode, log: 'full.stderr', env: { ...trace, ABLA_ANALYSIS_INCREMENTAL_TYPING: '0' } });
    const sessions = [incremental, full];
    const edit = async (version, text, expectedHits) => {
        for (const session of sessions) {
            assert.ok(!('error' in await session.rpc(version === 1 ? 'document/open' : 'document/change',
                { uri: uri(outside), version, text })));
            assert.deepEqual((await session.analyze()).deferred, ['outside-types']);
        }
        const [actual, expected] = await Promise.all(sessions.map(session => session.analyze()));
        sameReply(actual, expected);
        const snapshot = doc(actual, outside);
        assert.equal(snapshot.text, text);
        assert.equal(snapshot.version, version);
        const params = { uri: uri(outside), offset: bytes(text.slice(0, text.lastIndexOf('result -'))), revision: actual.revision };
        const [found, reference] = await Promise.all(sessions.map(session => session.rpc('query/hover', params)));
        sameReply(found, reference);
        assert.ok(found.result.value);
        assert.equal(traced(incremental, SCALAR_RECHECK), expectedHits, fs.readFileSync(incremental.log, 'utf8'));
    };
    try {
        await Promise.all(sessions.map(session => session.analyze()));
        await edit(1, original, 0);
        await edit(2, original.replace('result + 131', 'result + 1301'), 1);
        await edit(3, original.replace('result - 250', 'result - 25'), 2);
        // An edited result signature is outside the procedure's body.
        await edit(4, original.replace(': void', ': int').replace('return\n', 'return result\n'), 2);
    } finally { await Promise.all(sessions.map(session => session.close())); }
};

tests.local_integer_initializer = async () => {
    const original = [
        'import "./model.ab"',
        'fun read(): int {',
        '    var count = 10',
        '    val wrapped = wrap(count)',
        '    count = count + wrapped.value',
        '    return count',
        '}',
        '',
    ].join('\n');
    const p = fixture('local-integer-initializer', {
        'main.ab': 'fun main: int = 0\n',
        'work.ab': original,
        'model.ab': 'class Box<T>(val value: T)\nfun <T> wrap(value: T): Box<T> = Box(value)\n',
    });
    const outside = path.join(p, 'work.ab');
    const env = { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1' };
    const mode = 'graph-v2';
    // The unset default rechecks eligible initializers. Explicit mode 1 retains only the original type-inert replay.
    delete env.ABLA_ANALYSIS_INCREMENTAL_TYPING;
    const incremental = await start(p, { mode, log: 'incremental.stderr', env });
    const basic = await start(p, { mode, log: 'basic.stderr', env: { ...env, ABLA_ANALYSIS_INCREMENTAL_TYPING: '1' } });
    const full = await start(p, { mode, log: 'full.stderr', env: { ...env, ABLA_ANALYSIS_INCREMENTAL_TYPING: '0' } });
    const sessions = [incremental, full, basic];
    const hit = 'abla-analysis-typing replayed a primitive local initializer';
    const edit = async (version, text, expectedHits) => {
        for (const session of sessions) {
            assert.ok(!('error' in await session.rpc(version === 1 ? 'document/open' : 'document/change',
                { uri: uri(outside), version, text })));
            assert.deepEqual((await session.analyze()).deferred, ['outside-types']);
        }
        const [actual, expected, basicAnswer] = await Promise.all(sessions.map(session => session.analyze()));
        sameReply(actual, expected);
        sameReply(basicAnswer, expected);
        const snapshot = doc(actual, outside);
        assert.equal(snapshot.text, text);
        assert.equal(snapshot.version, version);
        const params = { uri: uri(outside), offset: bytes(text.slice(0, text.lastIndexOf('count'))), revision: actual.revision };
        const [found, reference, basicHover] = await Promise.all(sessions.map(session => session.rpc('query/hover', params)));
        sameReply(found, reference);
        sameReply(basicHover, reference);
        assert.equal(traced(basic, hit), 0);
        assert.equal(traced(incremental, hit), expectedHits, fs.readFileSync(incremental.log, 'utf8'));
        return snapshot;
    };
    try {
        await Promise.all(sessions.map(session => session.analyze()));
        assert.ok((await edit(1, original, 0)).diagnostics.every(d => d.severity !== 'error'));
        assert.ok((await edit(2, original.replace('= 10', '= (12 + 19)'), 1)).diagnostics.every(d => d.severity !== 'error'));
        assert.ok((await edit(3, original.replace('= 10', '= 112 - 7'), 2)).diagnostics.every(d => d.severity !== 'error'));
        // Altering the variable's type affects the specialization of wrap and must be checked normally.
        const bad = await edit(4, original.replace('= 10', '= "wrong width"'), 2);
        assert.ok(bad.diagnostics.some(d => d.code === 'E_SEMANTIC'));
        // A correction can use the last clean snapshot, with the same proof as a direct edit.
        assert.ok((await edit(5, original.replace('= 10', '= -25'), 3)).diagnostics.every(d => d.severity !== 'error'));
        const model = path.join(p, 'model.ab');
        fs.writeFileSync(model, fs.readFileSync(model, 'utf8').replace('val value: T', 'val item: T'));
        const dependency = await edit(6, original.replace('= 10', '= 73'), 3);
        assert.ok(dependency.diagnostics.some(d => d.code === 'E_SEMANTIC'));
    } finally { await Promise.all(sessions.map(session => session.close())); }
};

tests.undo_side = async () => {
    const original = 'import "./dep.ab"\nfun read(): int = amount() + 1\n';
    const p = fixture('undo-side', {
        'main.ab': 'fun main: int = 0\n', 'work.ab': original, 'dep.ab': 'fun amount(): int = 1\n',
    });
    const outside = path.join(p, 'work.ab');
    const startMode = (mode, check) => start(p, {
        mode: 'graph-v2', unusedImports: true, log: mode + '.stderr',
        env: { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1', ABLA_ANALYSIS_INCREMENTAL_TYPING: mode, ABLA_ANALYSIS_CHECK: check },
    });
    const sessions = [await startMode('2', '1'), await startMode('0', '0')];
    const hit = 'abla-analysis-typing restored clean side entry';
    let version = 0, hits = 0, since;
    const compare = async (call) => {
        const [actual, full] = await Promise.all(sessions.map(call));
        if (JSON.stringify(actual) !== JSON.stringify(full)) sameReply(actual, full, 'side edit ' + version);
        return actual;
    };
    const edit = async (text, undo = false) => {
        version++;
        const params = { uri: uri(outside), version, text };
        await compare(s => s.rpc(version === 1 ? 'document/open' : 'document/change', params));
        const first = await compare(s => s.analyze());
        assert.deepEqual(first.deferred, ['outside-types']);
        const answer = await compare(s => s.analyze());
        const revision = answer.revision;
        if (since) await compare(s => s.rpc('analyze', { since }));
        since = revision;
        const query = { uri: uri(outside), revision };
        // analyze uses the overlay version even if the underlying side index is stale.
        const found = await compare(s => s.rpc('query/document', query));
        assert.equal(found.result.document.version, version);
        assert.equal(found.result.document.text, text);
        for (const kind of ['hover', 'definition', 'references']) {
            await compare(s => s.rpc('query/' + kind, { ...query, offset: text.indexOf('= ') + 2 }));
        }
        if (undo) hits++;
        assert.equal(traced(sessions[0], hit), hits, 'unexpected reuse at edit ' + version);
        assert.equal(traced(sessions[1], hit), 0);
        return doc(answer, outside);
    };
    try {
        await compare(s => s.analyze());
        await edit(original);
        let seed = 1132;
        const random = () => (seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0);
        const invalid = () => edit(original.replace('amount()', 'missing' + random()));
        for (let round = 0; round < 6; round++) {
            const count = 1 + random() % 3;
            for (let i = 0; i < count; i++) assert.ok((await invalid()).diagnostics.some(d => d.code === 'E_SEMANTIC'));
            assert.ok(!(await edit(original, true)).diagnostics.some(d => d.code === 'E_SEMANTIC'));
        }
        await invalid();
        await edit(original.replace('+ 1', '+ 2'));
        await invalid();
        await edit(original);
        await invalid();
        fs.appendFileSync(path.join(p, 'abla.toml'), '\n');
        await edit(original);
        await invalid();
        fs.writeFileSync(path.join(p, 'dep.ab'), 'fun amount(): string = "changed"\n');
        assert.ok((await edit(original)).diagnostics.some(d => d.code === 'E_SEMANTIC'));
        fs.writeFileSync(path.join(p, 'dep.ab'), 'fun amount(): int = 1\n');
        await edit(original.replace('+ 1', '+ 3'));
        // Eight intervening analyses retire the clean generation.
        for (let i = 0; i < 9; i++) await invalid();
        await edit(original.replace('+ 1', '+ 3'));
        assert.ok(traced(sessions[0], 'abla-analysis-check ok revision') > 0);
        assert.equal(traced(sessions[0], 'abla-analysis-check FAILED'), 0);
    } finally { await Promise.all(sessions.map(s => s.close())); }
};

tests.checked_procedures = async () => {
    const helpers = [
        'fun matchValue(x: int, label: string = ""): bool = x == label.size',
        'fun matchValue(x: string, label: string = ""): bool = x == label',
        // A local name alone does not select an extension.
        'fun array<int>.data(k: int): int = k',
        '',
    ].join('\n');
    const original = [
        'import "helpers.ab"',
        'fun numbers(x: int): array<int> = [x, x + 1]',
        'fun inspect(): void {',
        '    val text = "sample"',
        '    val data = numbers(5)',
        '    matchValue(data[0], "first")',
        '    matchValue(numbers(7).size, "length")',
        '    matchValue(text.slice(0, 2), "sa")',
        '    return',
        '}',
        'fun main: int = 0',
        '',
    ].join('\n');
    const p = fixture('checked-procedures', { 'main.ab': original, 'helpers.ab': helpers });
    const main = path.join(p, 'main.ab');
    const run = (mode, check) => start(p, { mode: 'graph-v2', unusedImports: true, log: mode + '.stderr',
        env: { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TYPING: mode, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1', ABLA_ANALYSIS_CHECK: check } });
    const sessions = [await run('2', '1'), await run('0', '0')];
    const hit = 'abla-analysis-typing rechecked one scalar body';
    let version = 0, hits = 0, since;
    const compare = async (label, call) => {
        const [actual, full] = await Promise.all(sessions.map(call));
        if (JSON.stringify(actual) !== JSON.stringify(full)) sameReply(actual, full, label);
        return actual;
    };
    const edit = async (label, text, expectHit, valid = true) => {
        const params = { uri: uri(main), version: ++version, text };
        await compare(label, s => s.rpc(version === 1 ? 'document/open' : 'document/change', params));
        const answer = await compare(label, s => s.analyze());
        if (since) await compare(label, s => s.rpc('analyze', { since }));
        since = answer.revision;
        const d = doc(answer, main);
        assert.equal(d.version, version);
        assert.equal(d.diagnostics.some(x => x.code.startsWith('E_')), !valid, label);
        if (expectHit) hits++;
        assert.equal(traced(sessions[0], hit), hits, label + '\n' + fs.readFileSync(sessions[0].log, 'utf8').slice(-1100));
        if (!expectHit) return;
        for (const token of ['numbers(5', 'matchValue(', 'data[', 'slice(', 'matchValue(text']) {
            const at = text.indexOf(token);
            if (at < 0) continue;
            const query = { uri: uri(main), revision: since, offset: bytes(text.slice(0, at)) };
            for (const method of ['definition', 'hover', 'references']) {
                await compare(label + ' ' + token, s => s.rpc('query/' + method, query));
            }
        }
    };
    try {
        await edit('initial', original, false);
        let seed = 1132;
        for (let i = 0; i < 5; i++) {
            seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
            const argument = i % 2 ? 'text' : 'data[' + (seed % 2) + ']';
            await edit('selected overload ' + i, original.replace('data[0]', argument).replace('first', 'é😀' + seed), true);
        }
        await edit('omitted default', original.replace('data[0], "first"', 'data[0]'), false);
        await edit('restore explicit arguments', original, false);
        await edit('wrong result use', original.replace('data[0]', 'data[0].size'), false, false);
        await edit('clean again', original, false);
        const shadow = original.replace('    return', '    val matchValue = 3\n    return');
        await edit('introduce shadow', shadow, false);
        await edit('local shadows the function', shadow.replace('first', 'new'), false);
        await edit('remove shadow', original, false);
        fs.appendFileSync(path.join(p, 'helpers.ab'), 'fun string.slice(n: int): string = this\n');
        const extended = original.replace('first', 'with extension');
        await edit('changed dependency', extended, false);
        await edit('competing extension', original, false);
        assert.equal(traced(sessions[1], hit), 0);
        assert.ok(traced(sessions[0], 'abla-analysis-check ok revision') > 0);
        assert.equal(traced(sessions[0], 'abla-analysis-check FAILED'), 0);
    } finally { await Promise.all(sessions.map(s => s.close())); }
};

tests.open_version = async () => {
    const original = 'import "./dep.ab"\nfun read(): int = amount() + 1\n';
    const p = fixture('open-version', {
        'main.ab': 'import "./work.ab"\nfun main: int = read()\n',
        'work.ab': original, 'dep.ab': 'fun amount(): int = 1\n',
    });
    const file = path.join(p, 'work.ab');
    const sessions = await Promise.all(['2', '0'].map(mode => start(p, {
        mode: 'graph-v2', unusedImports: true, log: mode + '.stderr',
        env: { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1', ABLA_ANALYSIS_INCREMENTAL_TYPING: mode },
    })));
    const hit = 'abla-analysis-typing replayed document version';
    let version = 0, since;
    const compare = async call => {
        const [answer, full] = await Promise.all(sessions.map(call));
        sameReply(answer, full, 'open version ' + version);
        return answer;
    };
    const edit = async text => {
        const params = { uri: uri(file), text, version: ++version };
        if (version === 1) await compare(s => s.rpc('document/open', params));
        await compare(s => s.rpc('document/change', params));
        const answer = await compare(s => s.analyze());
        const delta = await compare(s => s.rpc('analyze', { since }));
        assert.equal(doc(delta.result, file).version, version);
        since = answer.revision;
        const query = { uri: uri(file), revision: since };
        const found = await compare(s => s.rpc('query/document', query));
        assert.equal(found.result.document.version, version);
        assert.equal(found.result.document.text, text);
        for (const kind of ['hover', 'definition', 'references']) {
            await compare(s => s.rpc('query/' + kind, { ...query, offset: text.indexOf('= ') + 2 }));
        }
        return doc(answer, file);
    };
    try {
        since = (await compare(s => s.analyze())).revision;
        await edit(original);
        assert.equal(traced(sessions[0], hit), 1, 'opening an imported document with identical text');
        // Keep the import use and source length unchanged so neither can reject the edit for us.
        assert.ok((await edit(original.replace('+ 1', '+ x'))).diagnostics.some(d => d.code === 'E_SEMANTIC'));
        await edit(original);
        fs.writeFileSync(path.join(p, 'dep.ab'), 'fun amount(): string = "one"\n');
        assert.ok((await edit(original)).diagnostics.some(d => d.code === 'E_SEMANTIC'));
        assert.equal(traced(sessions[0], hit), 1);
        assert.equal(traced(sessions[1], hit), 0);
    } finally { await Promise.all(sessions.map(s => s.close())); }
};

// Named argument normalization runs between the written parse and sema. Its
// diagnostics belong to the same revision, including when a typo is undone.
async function namedArgumentDiagnostics(mode) {
    const bad = 'import "abla/csv"\n// 🍵\nfun main { val table = csvRows("id", headers = true) }\n';
    const p = fixture('named-arguments-' + mode, { 'main.ab': bad });
    const main = path.join(p, 'main.ab');
    const s = await start(p, { mode });
    let version = 0;
    async function check(text, expected) {
        const method = version ? 'document/change' : 'document/open';
        await succeeded(s, method, { uri: uri(main), version: ++version, text });
        const diagnostics = doc(await s.analyze(), main).diagnostics;
        assert.deepEqual(diagnostics.map(d => d.code), expected, text);
        return diagnostics;
    }
    try {
        const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', main], { encoding: 'utf8' });
        assert.equal(cli.status, 1, cli.stderr);
        const unknown = 'E_NAMED_ARGUMENT_UNKNOWN';
        const [typo] = await check(bad, [unknown]);
        assert.ok(cli.stderr.includes(typo.message), cli.stderr);
        const hint = 'did you mean `header`?';
        assert.deepEqual(typo.help, [hint]);
        assert.ok(cli.stderr.includes('help: ' + hint), cli.stderr);
        const start = bytes(bad.slice(0, bad.indexOf('headers')));
        assert.deepEqual(typo.range, { start, end: start + bytes('headers = true') });
        await check(bad.replace('headers', 'header'), []);
        assert.deepEqual(await check(bad, [unknown]), [typo]);
        const fn = 'fun count(header: bool): int = 1\n';
        await check(fn + 'fun main: int = count(headers = true)\n', [unknown]);
        const [, missing] = await check(fn.replace('header:', 'body: int, header:') +
            'fun main: int = count(headers = true)\n', [unknown, 'E_NAMED_ARGUMENT_REQUIRED']);
        assert.match(missing.message, /required parameter `body`/);
        await check(fn + 'fun main: int = count(true, header = false)\n', ['E_NAMED_ARGUMENT_DUPLICATE']);
        const [ctor] = await check('class Options(val header: bool = false)\nfun main { val o = Options(headers = true) }\n', [unknown]);
        assert.deepEqual(ctor.help, [hint]);
        for (const [declaration, call, help = []] of [
            ['fun count(header: int = 0, heater: int = 0): int = 1', 'count(heaxer = 2)',
                ['Available parameters include `header`, `heater`.']],
            ['fun count(header: bool = false): int = 1', 'count(true, headers = true)'],
            ['fun count(header: bool = false): int = 1', 'count(headers = true, header = false)'],
            ['fun count(header: bool = false): int = 1', 'count(missing = true)',
                ['Available parameters include `header`.']],
            ['class Store { fun getValue(): int = 0 }\nclass Options(val header: int by Store())', 'Options(headers = 1)'],
        ]) {
            const [rejected] = await check(`${declaration}\nfun main { val result = ${call} }\n`, [unknown]);
            assert.deepEqual(rejected.help ?? [], help, call);
        }
        const target = 'E_NAMED_ARGUMENT_TARGET';
        // A written Box<u8> from a factory or local must resolve like the
        // constructor. Inserting Bag's false default here used to return 22.
        const box = 'class Bag { fun get(value: u8, b: bool = false): int = int(value) }\n' +
            'class Box<T> { fun get(n: T, flag: bool = true): int = if (flag) 11 else 22 }\n' +
            'fun make(): Box<u8> = Box<u8>()\n';
        for (const receiver of ['make()', 'Box<u8>()', 'typed', 'inferred']) {
            const text = box + 'fun main: int {\n val typed: Box<u8> = make()\n val inferred = make()\n' +
                ` ${receiver}.get(value = u8(255))\n}\n`;
            const [wrong] = await check(text, [target]);
            const file = path.join(p, 'generic-foreign.ab');
            fs.writeFileSync(file, text);
            const rejected = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', file], { encoding: 'utf8' });
            assert.equal(rejected.status, 1, text + rejected.stderr);
            assert.ok(rejected.stderr.includes(wrong.message), rejected.stderr);
            await check(text.replace('value = u8(255)', '255'), []);
        }
        await check('class Parser {\n' + fn + '}\nfun main: int = Parser().count(headers = true)\n', [target]);
        const owner = 'class Parser { fun count(header: bool = false): int = 1 }\n';
        for (const other of ['class Other { fun count(headers: bool = false): int = 2 }',
            'class Other\nfun Other.count(headers: bool = false): int = 2']) {
            const text = owner + other + '\nfun main: int = Parser().count(headers = true)\n';
            const [wrong] = await check(text, [target]);
            const file = path.join(p, 'foreign.ab');
            fs.writeFileSync(file, text);
            const rejected = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', file], { encoding: 'utf8' });
            assert.equal(rejected.status, 1, rejected.stderr);
            assert.ok(rejected.stderr.includes(wrong.message), rejected.stderr);
            await check(text.replace('count(headers =', 'count(header ='), []);
            await check(text.replace('headers = true', 'header = true, header = false'),
                ['E_NAMED_ARGUMENT_DUPLICATE']);
        }
        await check('class Parser {\n fun encode(left: int, right: int): int = 1\n' +
            ' fun encode(rhs: bool, lhs: bool): int = 2\n}\n' +
            'fun main: int = Parser().encode(lhs = 3, rhs = 4)\n', [target]);
        const [ambiguous] = await check(fn + 'fun count(heater: int): int = 2\nfun main: int = count(headers = true)\n', [target, 'E_SEMANTIC']);
        assert.deepEqual(ambiguous.help ?? [], []);
        await check('class Span(val a: int, val b: int)\nfun main { val (a, b, c) = Span(1, 2) }\n', ['E_DESTRUCTURE']);
        // Other pre-semantic errors already have semantic locations. Keep exactly one.
        const [generic] = await check('fun <T> first(xs: array<T>): T = xs[0]\nfun main: int = first<int, int>([1])\n', ['E_SEMANTIC']);
        assert.match(generic.message, /generic\.arity/);
    } finally { await s.close(); }
}
tests.named_arguments = () => namedArgumentDiagnostics('graph-v1');
tests.named_arguments_v2 = () => namedArgumentDiagnostics('graph-v2');

tests.malformed_parameters = async () => {
    const model = 'class Ticket(private val title: string, val n: int)\n' +
        'fun send(x: int, body: string) {}\nfun local() { val t = Ticket("abc", 1); send(x = 1) }\n';
    const main = 'import "model.ab"\nfun main { val t = Ticket("abc", 1); send(x = 1) }\n';
    const p = fixture('malformed-parameters', { 'model.ab': model, 'main.ab': main });
    const file = path.join(p, 'model.ab'), entry = path.join(p, 'main.ab');
    const cli = spawnSync(compiler, ['--emit-llvm', entry], { encoding: 'utf8' });
    assert.equal(cli.status, 1, cli.stderr);
    assert.equal(cli.stderr.match(/^error\[/gm)?.length, 3, cli.stderr);
    assert.match(cli.stderr, /E_PARSE_PARAMETER_SEPARATOR/);
    assert.equal(cli.stderr.match(/required parameter `body`/g)?.length, 2, cli.stderr);
    for (const source of [file, entry]) assert.ok(cli.stderr.includes('source[named-argument]:' + source + ':'), cli.stderr);
    const s = await start(p, { mode: 'graph-v2' });
    try {
        await succeeded(s, 'document/open', { uri: uri(file), version: 1, text: model });
        const broken = await s.analyze();
        assert.equal(broken.complete, false);
        assert.deepEqual(errors(broken).map(e => e[1]), ['E_PARSE_PARAMETER_SEPARATOR']);
        // Both unrelated calls are still wrong after the syntax repair.
        await succeeded(s, 'document/change', { uri: uri(file), version: 2, text: model.replace('private ', '') });
        const fixed = await s.analyze();
        for (const source of [file, entry]) {
            const ds = doc(fixed, source).diagnostics;
            assert.equal(ds.length, 1);
            assert.match(ds[0].message, /required parameter `body`/);
        }
        // Until repair the editor only has syntax. Other syntax errors
        // in either file must still have their own locations.
        await succeeded(s, 'document/change', { uri: uri(file), version: 3,
            text: model + 'class A(val x: int val y: int)\n' });
        await succeeded(s, 'document/open', { uri: uri(entry), version: 1,
            text: main + 'class B(val x: int val y: int)\n' });
        const syntax = await s.analyze();
        assert.equal(syntax.complete, false);
        assert.deepEqual(errors(syntax).map(e => e[0]).sort(), [uri(file), uri(file), uri(entry)].sort());
        // A missing argument by itself must still fail with a diagnostic.
        fs.writeFileSync(file, 'fun send(x: int, body: string) {}\n');
        fs.writeFileSync(entry, 'import "model.ab"\nfun main { send(x = 1) }\n');
        const lone = spawnSync(compiler, ['--emit-llvm', entry], { encoding: 'utf8' });
        assert.equal(lone.status, 1, lone.stderr);
        assert.equal(lone.stderr.match(/^error\[/gm)?.length, 1, lone.stderr);
        assert.match(lone.stderr, /required parameter `body`/);
    } finally { await s.close(); }
};

async function namedPlaces(mode) {
    const source = fs.readFileSync('tests/cases/tour/03-arguments.ab', 'utf8');
    const p = fixture('named-places-' + mode, {
        'main.ab': 'import "pricing.ab" as user\nfun main { user.main() }\n',
        'pricing.ab': source,
    });
    const file = path.join(p, 'pricing.ab');
    const expected = [
        ['UNKNOWN', 9, 14, 'shiping = 3'],
        ['DUPLICATE', 10, 14, 'quantity = 3'],
        ['ORDER', 11, 21, '2'],
        ['REQUIRED', 12, 5, 'price(unit = 7)'],
        ['TARGET', 13, 5, 'Shop(unit = 5).total(unit = 2)'],
    ];
    const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', path.join(p, 'main.ab')], { encoding: 'utf8' });
    assert.equal(cli.status, 1, cli.stderr);
    const s = await start(p, { mode });
    try {
        const diagnostics = doc(await s.analyze(), file).diagnostics;
        assert.equal(diagnostics.length, expected.length);
        const lines = source.split(/(?<=\n)/);
        for (const [i, [kind, line, column, written]] of expected.entries()) {
            const start = bytes(lines.slice(0, line - 1).join('')) + column - 1;
            const end = start + bytes(written);
            assert.equal(source.slice(start, end), written);
            const code = 'E_NAMED_ARGUMENT_' + kind;
            assert.equal(diagnostics[i].code, code);
            assert.deepEqual(diagnostics[i].range, { start, end });
            const record = cli.stderr.split('error[' + code + ']')[1]?.split('error[')[0];
            assert.ok(record?.includes(`source[named-argument]:${file}:${start}:${end}\n  --> ${file}:${line}:${column}\n`), cli.stderr);
        }
    } finally { await s.close(); }
}
tests.named_places = () => namedPlaces('graph-v1');
tests.named_places_v2 = () => namedPlaces('graph-v2');

async function constructorArguments(mode) {
    // Both files contain non-ASCII text. A default's byte range can also
    // be a valid (but unrelated) range in the caller.
    const dep = '// 🍋\nclass Bag(val n: int, val flag: bool = true)\n' +
        'class Wrong(val count: int = "oops")\n' +
        'class Global(val active: bool = 1)\n' +
        'class Sink(val receive: (int) -> void, val limit: int = 0)\n';
    const main = 'import "dep.ab"\n// 🍵 ' + '.'.repeat(100) + '\nfun main {\n' +
        '    val a = Bag("first", true)\n' +
        '    val b = Bag(n = "named")\n' +
        '    val c = Bag(flag = 123, n = "second")\n' +
        '    val d = Wrong()\n' +
        '    val got: array<int> = []\n' +
        '    val e = Sink({ x: int -> got.append(x) })\n}\n' +
        // Global initializers have no enclosing function body to prove a default binding.
        'val fallback = Global()\n';
    const p = fixture('constructor-arguments-' + mode, { 'main.ab': main, 'dep.ab': dep });
    const file = path.join(p, 'main.ab');
    const other = path.join(p, 'dep.ab');
    const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', file], { encoding: 'utf8' });
    assert.equal(cli.status, 1, cli.stderr);
    function span(text, token) {
        const start = bytes(text.slice(0, text.indexOf(token)));
        return { start, end: start + bytes(token) };
    }
    const s = await start(p, { mode });
    try {
        const snapshot = await s.analyze();
        const diagnostics = snapshot.documents.flatMap(d => d.diagnostics.map(v => ({ ...v, uri: d.uri })))
            .filter(v => v.code === 'E_SEMANTIC');
        assert.equal(diagnostics.length, 7, JSON.stringify(diagnostics));
        for (const [token, parameter, expected, actual] of [
            ['"first"', 'n', 'int', 'string'], ['"named"', 'n', 'int', 'string'],
            ['"second"', 'n', 'int', 'string'], ['123', 'flag', 'bool', 'int'],
            ['"oops"', 'count', 'int', 'string'],
            ['Global()', 'active', 'bool', 'int'],
            ['{ x: int -> got.append(x) }', 'receive', '(int) -> void', 'FnMut(int) -> void'],
        ]) {
            const source = token === '"oops"' ? other : file;
            const range = span(source === other ? dep : main, token);
            const line = `source[semantic]:${source}:${range.start}:${range.end}`;
            assert.ok(cli.stderr.includes(line), cli.stderr);
            const error = diagnostics.find(d => d.uri === uri(source) && d.range.start === range.start);
            assert.ok(error, JSON.stringify(diagnostics));
            assert.deepEqual(error.range, range);
            const help = error.help[0];
            assert.ok(help.includes('`' + parameter + '`') && help.includes('expects `' + expected + '`, but got `' + actual + '`'), help);
            assert.ok(cli.stderr.includes('help: ' + help), cli.stderr);
        }
        const site = span(main, 'Wrong()');
        assert.ok(cli.stderr.includes(`source[site]:${file}:${site.start}:${site.end}`), cli.stderr);
    } finally { await s.close(); }
}
tests.constructor_arguments = () => constructorArguments('graph-v1');
tests.constructor_arguments_v2 = () => constructorArguments('graph-v2');

async function defaultArgumentSites(mode) {
    const fn = 'useIt(n: int = "wrong", b: bool = true): int = n';
    for (const [kind, declaration, target] of [
        ['free', 'fun ' + fn, 'useIt'],
        ['method', 'class Bag { fun ' + fn + ' }', 'Bag().useIt'],
        ['extension', 'class Bag\nfun Bag.' + fn, 'Bag().useIt'],
    ]) for (const pad of ['', '// 123456\n']) {
        const dep = pad + declaration + '\n';
        const call = target + '(b = true)';
        const main = 'import "dep.ab"\n// 🍋 ' + '.'.repeat(130) + '\nfun main: int = ' +
            target + '(b = true, n = "bad") + ' + target + '("other", true) + ' + call + '\n';
        const p = fixture('default-site-' + mode + '-' + kind + pad.length, { 'main.ab': main, 'dep.ab': dep });
        const file = path.join(p, 'main.ab');
        const other = path.join(p, 'dep.ab');
        const offset = (text, token) => bytes(text.slice(0, text.indexOf(token)));
        const original = offset(dep, '"wrong"');
        // The unpadded free function's default would split 🍋 in main.ab.
        if (kind === 'free' && !pad) assert.equal(original, offset(main, '🍋'));
        const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', file], { encoding: 'utf8' });
        assert.equal(cli.status, 1, cli.stderr);
        const s = await start(p, { mode });
        try {
            const snapshot = await s.analyze();
            const errors = snapshot.documents.flatMap(d => d.diagnostics.map(v => ({ ...v, uri: d.uri })));
            assert.equal(errors.length, 4, JSON.stringify(errors));
            const arg = kind === 'free' ? 'function.argument:useIt' : 'method.argument:Bag.useIt';
            for (const [source, start, length, message] of [
                [other, original, 1, kind === 'method' ? 'method.default:Bag.useIt' : 'function.default:useIt'],
                [file, offset(main, call), bytes(call), arg],
                [file, offset(main, '"bad"'), 1, arg],
                [file, offset(main, '"other"'), 1, arg],
            ]) {
                const end = start + length;
                const error = errors.find(e => e.uri === uri(source) && e.range.start === start);
                assert.ok(error?.message.includes(message), JSON.stringify(errors));
                assert.deepEqual(error.range, { start, end });
                assert.ok(cli.stderr.includes(error.message + '\nsource[semantic]:' + source + ':' + start + ':' + end + '\n'), cli.stderr);
            }
        } finally { await s.close(); }
    }
}
tests.default_argument_sites = () => defaultArgumentSites('graph-v1');
tests.default_argument_sites_v2 = () => defaultArgumentSites('graph-v2');

async function genericDefaultDiagnostics(mode) {
    for (const [kind, declaration, expression, expected] of [
        ['wrapper', 'class Bag<T>(val n: T = 256)', 'int(Bag<u8>().n)', 'integer.narrowing:Bag<u8>'],
        ['function', 'fun <T> pick(n: T = 256): T = n', 'int(pick<u8>())', 'function.default:pick<T>'],
    ]) {
        const dep = '// 🍋\n' + declaration + '\n';
        const main = 'import "dep.ab"\n// ' + '.'.repeat(100) + '\nfun main: int = ' + expression + '\n';
        const p = fixture('generic-default-' + mode + '-' + kind, { 'dep.ab': dep, 'main.ab': main });
        const source = path.join(p, 'dep.ab');
        const startByte = bytes(dep.slice(0, dep.indexOf('256')));
        const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', path.join(p, 'main.ab')], { encoding: 'utf8' });
        assert.equal(cli.status, 1, cli.stderr);
        const s = await start(p, { mode });
        try {
            for (const opened of [false, true]) {
                if (opened) await s.rpc('document/open', { uri: uri(source), version: 1, text: dep });
                const snapshot = await s.analyze();
                assert.ok(snapshot.complete && !snapshot.deferred);
                const diagnostics = doc(snapshot, source).diagnostics;
                if (kind === 'wrapper') assert.equal(diagnostics.length, 1, JSON.stringify(diagnostics));
                const error = diagnostics.find(d => d.message.includes(expected));
                assert.ok(error, JSON.stringify(diagnostics));
                assert.deepEqual(error.range, { start: startByte, end: startByte + 1 });
                assert.ok(cli.stderr.includes(error.message + '\nsource[semantic]:' + source + ':' +
                    startByte + ':' + (startByte + 1) + '\n'), cli.stderr);
                assert.deepEqual(doc(snapshot, path.join(p, 'main.ab')).diagnostics, []);
            }
        } finally { await s.close(); }
    }
}
tests.generic_defaults = () => genericDefaultDiagnostics('graph-v1');
tests.generic_defaults_v2 = () => genericDefaultDiagnostics('graph-v2');

tests.generic_arity_location = async () => {
    const model = 'class Page<T, K>(val items: array<T>, val key: K)\n';
    const main = 'import "model.ab"\nfun first(p: Page<int, int>, q: Page<int>) {}\nfun main {}\n';
    const p = fixture('generic-arity-location', { 'model.ab': model, 'main.ab': main });
    const file = path.join(p, 'model.ab'), entry = path.join(p, 'main.ab');
    const cli = spawnSync(compiler, ['--emit-llvm', entry], { encoding: 'utf8' });
    assert.equal(cli.status, 1, cli.stderr);
    const at = main.indexOf('Page<int>');
    assert.ok(cli.stderr.includes(`source[semantic]:${entry}:${at}:${at + 4}`), cli.stderr);
    assert.ok(cli.stderr.includes(`source[related]:${file}:0:`), cli.stderr);
    const s = await start(p, { mode: 'graph-v2' });
    try {
        await succeeded(s, 'document/open', { uri: uri(entry), version: 1, text: main });
        const [arity] = doc(await s.analyze(), entry).diagnostics;
        assert.equal(arity.range.start, at);
        assert.equal(arity.related[0].uri, uri(file));
        const both = main.replace('Page<int, int>', 'Page<string>');
        await succeeded(s, 'document/change', { uri: uri(entry), version: 2, text: both });
        const locations = doc(await s.analyze(), entry).diagnostics;
        assert.deepEqual(locations.map(e => e.range.start).sort(), [both.indexOf('Page<string>'), both.indexOf('Page<int>')].sort());
        await succeeded(s, 'document/change', { uri: uri(entry), version: 3, text: main.replace('Page<int>', 'Page<int, int>') });
        noErrors(await s.analyze());
    } finally { await s.close(); }
};

async function explicitGenericWidths(mode) {
    const text = 'fun <T> pick(n: T): T = n\nfun main: int {\n' +
        '    val a = pick<u8>(n = 255)\n    int(a) + int(pick<u8>(n = 256))\n}\n';
    const p = fixture('explicit-width-' + mode, { 'main.ab': text });
    const s = await start(p, { mode });
    try {
        const snapshot = await s.analyze();
        const errors = doc(snapshot, path.join(p, 'main.ab')).diagnostics;
        assert.equal(errors.length, 1, JSON.stringify(errors));
        assert.match(errors[0].message, /integer\.narrowing:pick<u8>@/);
        assert.equal(errors[0].range.start, text.indexOf('256'));
    } finally { await s.close(); }
}
tests.explicit_width = () => explicitGenericWidths('graph-v1');
tests.explicit_width_v2 = () => explicitGenericWidths('graph-v2');
// Checks many small programs in one service: each replaces the last and is typed in full (ABLA_ANALYSIS_INCREMENTAL_TYPING=0), and the
// reply carries only the diagnostics, which are all these cases read. Returns the analysis of `texts` (by file name, also written to disk).
async function programs(name, mode, files, run) {
    const p = fixture(name, files);
    const s = await start(p, { mode, env: { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TYPING: '0' } });
    const opened = new Map();
    let revision;
    try {
        await run(p, async (texts) => {
            const changed = Object.entries(texts).filter(([file, text]) => opened.get(file)?.text !== text);
            assert.ok(changed.length > 0, 'the program is the last one again');
            for (const [file, text] of changed) fs.writeFileSync(path.join(p, file), text);
            for (const [file, text] of changed) {
                const last = opened.get(file);
                const version = (last?.version ?? 0) + 1;
                await succeeded(s, last ? 'document/change' : 'document/open', { uri: uri(path.join(p, file)), version, text });
                opened.set(file, { version, text });
            }
            const analyze = () => succeeded(s, 'analyze', { fields: ['diagnostics'] });
            let snapshot = await analyze();
            if (snapshot.deferred) snapshot = await analyze();
            assert.ok(snapshot.complete && !snapshot.deferred);
            assert.notEqual(snapshot.revision, revision, 'the answer is the last program\'s');
            revision = snapshot.revision;
            for (const file of Object.keys(files)) assert.ok(doc(snapshot, path.join(p, file)), 'no diagnostics of ' + file);
            return snapshot;
        });
    } finally { await s.close(); }
}
// Named calls on a generic receiver must ignore an unrelated method even
// when only the omitted parameter has a different name. A real overload
// on Box still makes the shared label ambiguous.
async function genericMethodLabels(mode) {
    const receivers = [
        ['Box<u8>()', ''], ['make()', ''],
        ['box', 'val box: Box<u8> = make()'], ['box', 'val box = make()'],
    ];
    const bag = 'class Bag { fun get(n: u8, b: bool = true): int = int(n) }\n';
    const calls = ['255, true', 'n = 255', 'flag = true, n = 255', 'b = true, n = 255', 'n = u8(255)'];
    let count = 0;
    await programs('method-labels-' + mode, mode, { 'dep.ab': '', 'main.ab': 'import "dep.ab"\nfun main: int = 0\n' }, async (p, analyze) => {
        const file = path.join(p, 'main.ab');
        for (const variant of ['solo', 'first', 'last', 'same', 'overload']) {
            const second = variant === 'overload' ? '\n fun get(n: T, b: int = 0): T = n' : '';
            const box = 'class Box<T> { fun get(n: T, flag: bool = true): T = n' + second + ' }\n';
            const dep = (variant === 'first' ? bag : variant === 'same' ? bag.replace('b:', 'flag:') : '') +
                box + (variant === 'last' ? bag : '') + 'fun make(): Box<u8> = Box<u8>()\n';
            for (const [receiver, init] of receivers) for (const args of calls) {
                const call = receiver + '.get(' + args + ')';
                const main = 'import "dep.ab"\nfun main: int {\n    ' + init + '\n    int(' + call + ')\n}\n';
                count++;
                const invalid = args.startsWith('b =') || (variant === 'overload' && args.startsWith('n ='));
                const snapshot = await analyze({ 'dep.ab': dep, 'main.ab': main });
                const diagnostics = snapshot.documents.flatMap(d => d.diagnostics);
                const context = dep + main;
                if (invalid) {
                    assert.equal(diagnostics[0]?.code, 'E_NAMED_ARGUMENT_TARGET', context);
                    const start = bytes(main.slice(0, main.indexOf(call)));
                    assert.deepEqual(diagnostics[0].range, { start, end: start + bytes(call) }, context);
                } else assert.deepEqual(diagnostics, [], context);
                if (mode === 'graph-v1') {
                    const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', file], { encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'] });
                    assert.equal(cli.status, invalid ? 1 : 0, context + cli.stderr);
                    for (const d of diagnostics) assert.ok(cli.stderr.includes(d.message), context + cli.stderr);
                }
            }
        }
    });
    assert.equal(count, 100);
}
tests.generic_method_labels = () => genericMethodLabels('graph-v1');
tests.generic_method_labels_v2 = () => genericMethodLabels('graph-v2');

// The overload accepting the value by position may not own its label.
// Check both argument orders, including a T argument before the conflict.
async function overloadLabels(mode) {
    const calls = [
        ['b = true, n = 255'], ['n = 255, b = true'], ['flag = 0, n = 255'], ['n = 255, flag = 0'],
        ['b = true, n = u8(255)'], ['n = u8(255), b = true'], ['n = 255'],
        ['n = 255, b = 0', 22], ['flag = true, n = 255', 11], ['255, true', 11], ['255, 0', 22],
    ];
    const p = fixture('overload-labels-' + mode, { 'main.ab': 'fun main: int = 0\n' });
    const main = path.join(p, 'main.ab');
    const file = path.join(p, 'cli.ab');
    const s = await start(p, { mode });
    let version = 0;
    try {
        for (const [owner, instance, type] of [
            ['Box<T>', 'Box<u8>', 'T'], ['Box<T>', 'Box<int>', 'T'],
            ['Box<T>', 'Box<u8>', 'u8'], ['Box', 'Box', 'u8'],
        ]) {
            const flag = `fun get(n: ${type}, flag: bool = true): int = 11`;
            const b = `fun get(n: ${type}, b: int = 0): int = 22`;
            for (const methods of [[flag, b], [b, flag]]) for (const [args, expected] of calls) {
                const text = `class ${owner} {\n ${methods.join('\n ')}\n}\nfun main: int = ${instance}().get(${args})\n`;
                await succeeded(s, version ? 'document/change' : 'document/open', { uri: uri(main), version: ++version, text });
                const snapshot = await succeeded(s, 'analyze', { fields: ['diagnostics'] });
                assert.ok(snapshot.complete && !snapshot.deferred);
                const diagnostics = doc(snapshot, main).diagnostics;
                if (expected === undefined) assert.equal(diagnostics[0]?.code, 'E_NAMED_ARGUMENT_TARGET', text);
                else assert.deepEqual(diagnostics, [], text);
                if (mode === 'graph-v1') {
                    fs.writeFileSync(file, text);
                    const cli = spawnSync(compiler, ['--diagnostic-format=legacy', expected === undefined ? '--emit-llvm' : 'run', file],
                        { encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'] });
                    assert.equal(cli.status, expected ?? 1, text + cli.stderr);
                    if (expected === undefined) assert.ok(cli.stderr.includes(diagnostics[0].message), text + cli.stderr);
                }
            }
        }
        assert.equal(version, 88);
    } finally { await s.close(); }
}
tests.overload_labels = () => overloadLabels('graph-v1');
tests.overload_labels_v2 = () => overloadLabels('graph-v2');

// Only the receiver tells us that b: T conflicts with a Boolean. Vary
// the slot binding T, the parameter slot, the argument order and the
// spelling of the receiver. A valid positional call still selects flag.
function* ownerParameterCases() {
    const target = 'E_NAMED_ARGUMENT_TARGET';
    for (const width of ['int', 'u8']) for (const second of [false, true]) {
        const owner = second ? 'Box<U, T>' : 'Box<T, U>';
        const type = second ? `Box<bool, ${width}>` : `Box<${width}, bool>`;
        for (const last of [false, true]) {
            const params = value => last ? 'n: int, ' + value : value + ', n: int';
            const decl = `class ${owner} {
 fun get(${params('flag: bool')}): int = 11
 fun get(${params('b: T')}): int = 22
}
fun make(): ${type} = ${type}()
`;
            for (const [receiver, init] of [[type + '()', ''], ['make()', ''],
                ['box', ` val box: ${type} = make()\n`], ['box', ' val box = make()\n']]) {
                for (const [args, error] of [
                    ['b = true, n = 1', target], ['n = 1, b = true', target],
                    ['b = 255, n = 1'], ['flag = true, n = 1'], [last ? '1, true' : 'true, 1'],
                    ['other = 1, n = 1', target], ['n = 1', target],
                ]) yield [decl + `fun main: int {\n${init} ${receiver}.get(${args})\n}\n`, error];
            }
        }
    }
    const box = 'class Box<T> {\n fun get(n: int, flag: bool): int = 11\n fun get(n: int, b: T): int = 22\n}\n';
    yield [box + 'fun <U> use(x: Box<U>, v: U): int = x.get(b = v, n = 1)\nfun main: int = use<int>(Box<int>(), 1)\n'];
    yield [box + 'fun <U> use(x: Box<U>): int = x.get(b = true, n = 1)\nfun main: int = use<int>(Box<int>())\n', 'method.argument'];
    yield [box + 'fun main: int = missing().get(b = true, n = 1)\n', 'call.target'];
    yield [box.replace('fun get(n: int, b:', 'fun <T> get(n: int, b:') +
        'fun main: int = Box<int>().get<bool>(b = true, n = 1)\n', 'generic.method-shadows'];
    yield [box + 'fun main: int = Box<f32>().get(b = 1.0, n = 1)\n'];
}

async function ownerParameterLabels(mode) {
    let count = 0;
    await programs('owner-parameter-' + mode, mode, { 'main.ab': 'fun main: int = 0\n' }, async (p, analyze) => {
        const file = path.join(p, 'main.ab');
        for (const [text, error] of ownerParameterCases()) {
            count++;
            const diagnostics = doc(await analyze({ 'main.ab': text }), file).diagnostics;
            if (error) assert.ok(diagnostics[0]?.message.includes(error), text + JSON.stringify(diagnostics));
            else assert.deepEqual(diagnostics, [], text);
            if (mode === 'graph-v1') {
                const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', file], { encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'] });
                assert.equal(cli.status, error ? 1 : 0, text + cli.stderr);
                if (error) assert.ok(cli.stderr.includes(diagnostics[0].message), text + cli.stderr);
            }
        }
    });
    assert.equal(count, 229);
}
tests.owner_parameter_labels = () => ownerParameterLabels('graph-v1');
tests.owner_parameter_labels_v2 = () => ownerParameterLabels('graph-v2');

async function namedFloats(mode) {
    for (const [decl, callee] of [
        ['fun <T> pick(n: int, b: T): int = n', 'pick<f32>'],
        ['class Box { fun <T> pick(n: int, b: T): int = n }', 'Box().pick<f32>'],
    ]) {
        const text = decl + '\nfun main: int {\n val v: f64 = 1.0\n' +
            ` ${callee}(b = 1.0, n = 1) + ${callee}(b = 1.0 / 3.0, n = 1) + ${callee}(b = v, n = 1)\n}\n`;
        const p = fixture('named-float-' + mode + (callee.includes('.') ? '-method' : '-free'), { 'main.ab': text });
        const file = path.join(p, 'main.ab');
        const s = await start(p, { mode });
        try {
            const errors = doc(await s.analyze(), file).diagnostics;
            assert.equal(errors.length, 1, JSON.stringify(errors));
            assert.match(errors[0].message, /:f32:f64/);
            assert.equal(errors[0].range.start, text.lastIndexOf('v,'));
            const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', file], { encoding: 'utf8' });
            assert.equal(cli.status, 1, cli.stderr);
            assert.equal(cli.stderr.match(/^error\[/gm)?.length, 1, cli.stderr);
            assert.ok(cli.stderr.includes(errors[0].message), cli.stderr);
        } finally { await s.close(); }
    }
}
tests.named_floats = () => namedFloats('graph-v1');
tests.named_floats_v2 = () => namedFloats('graph-v2');

function* receiverFloatCases() {
    const receivers = [['Box<f32>()', ''], ['make()', ''],
        ['box', ' val box: Box<f32> = make()\n'], ['box', ' val box = make()\n']];
    const box = 'class Box<T> {\n fun pick(n: int, b: T): int = 22\n';
    const other = 'class Bag { fun pick(n: int, b: f64): int = 11 }\n';
    for (const [variant, rival] of [
        ['solo', ''], ['other', ''], ['bool', 'flag: bool'], ['same', 'b: f64'], ['different', 'flag: f64'],
    ]) {
        const decl = (variant === 'other' ? other : '') + box +
            (rival ? ` fun pick(n: int, ${rival}): int = 11\n` : '') + '}\nfun make(): Box<f32> = Box<f32>()\n';
        for (const [receiver, init] of receivers) {
            // With flag: f64, positional 1.0 picks 11. Only the T method
            // owns b, so both named literal forms must return 22 instead.
            const named = variant === 'same' ? 11 : 22;
            for (const [args, expected] of [
                ['b = 1.0, n = 1', named], ['b = 1.0 / 3.0, n = 1', named],
                ['b = f32(1.0), n = 1', 22], ['b = v, n = 1', variant === 'same' ? 11 : 1],
                ['1, 1.0', rival.endsWith('f64') ? 11 : 22],
            ]) {
                const local = args.includes('= v') ? ' val v: f64 = 1.0\n' : '';
                yield [decl + `fun main: int {\n${init}${local} ${receiver}.pick(${args})\n}\n`, expected];
            }
        }
    }
    const single = box + '}\n';
    yield [single + 'class Box__abla_generic_f32 { fun pick(n: int, b: f64): int = 11 }\n' +
        'fun main: int = Box__abla_generic_f32().pick(b = 1.0, n = 1)\n', 11];
    yield [single + 'fun main: int = missing().pick(b = 1.0, n = 1)\n', 1, /call.target:missing/];
    yield [single + 'fun <U> raw(x: Box<U>): int = x.pick(b = 1.0, n = 1)\n' +
        'fun main: int = raw<f64>(Box<f64>())\n', 1, /:U:f64/];
    yield [single + 'fun <U> raw(x: Box<U>, v: U): int = x.pick(b = v, n = 1)\n' +
        'fun main: int = raw<f64>(Box<f64>(), 1.0)\n', 22];
}

async function receiverFloats(mode) {
    const p = fixture('receiver-floats-' + mode, { 'main.ab': 'fun main: int = 0\n' });
    const main = path.join(p, 'main.ab');
    const file = path.join(p, 'cli.ab');
    const s = await start(p, { mode });
    let version = 0;
    try {
        for (const [text, expected, error] of receiverFloatCases()) {
            await succeeded(s, version ? 'document/change' : 'document/open', { uri: uri(main), version: ++version, text });
            const snapshot = await succeeded(s, 'analyze', { fields: ['diagnostics'] });
            assert.ok(snapshot.complete && !snapshot.deferred);
            const errors = doc(snapshot, main).diagnostics;
            if (expected === 1) assert.match(errors[0]?.message ?? '', error ?? /E_NAMED_ARGUMENT_TARGET|:f32:f64/, text);
            else assert.deepEqual(errors, [], text);
            if (mode === 'graph-v1') {
                fs.writeFileSync(file, text);
                const cli = spawnSync(compiler, ['--diagnostic-format=legacy', 'run', file], { encoding: 'utf8' });
                assert.equal(cli.status, expected, text + cli.stderr);
                if (expected === 1) assert.ok(cli.stderr.includes(errors[0].message), text + cli.stderr);
            }
        }
        assert.equal(version, 104);
    } finally { await s.close(); }
}
tests.receiver_floats = () => receiverFloats('graph-v1');
tests.receiver_floats_v2 = () => receiverFloats('graph-v2');

async function typeNamesAsValues(mode) {
    const decl = '// 🍋\nenum Button { Sm, Md }\ntype Count = int\ninterface Shape {}\n';
    const cases = [
        ['fun main: int = if (Button.Sm == Button) 1 else 0', 'Button', 'enum', 'enum variant'],
        ['fun main { val x = Button }', 'Button', 'enum', 'fromValue'],
        ['fun main { val x = Count }', 'Count', 'type', 'Count(1)'],
        ['fun main { val x = Shape }', 'Shape', 'interface', 'implements the interface'],
        ['fun main { val b = Button.Sm\n val x = Button.fromValue(0)\n val n = Count(1) }'],
        ['fun main: int {\n val Button = 1\n val Count = 2\n val Shape = 3\n Button + Count + Shape\n}'],
    ];
    for (const [i, [body, name, kind, hint]] of cases.entries()) {
        const text = decl + body + '\n';
        const p = fixture('type-value-' + mode + '-' + i, { 'main.ab': text });
        const file = path.join(p, 'main.ab');
        const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', file], { encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'] });
        const s = await start(p, { mode });
        try {
            const snapshot = await s.analyze();
            assert.ok(snapshot.complete && !snapshot.deferred);
            const errors = doc(snapshot, file).diagnostics;
            assert.equal(cli.status, name ? 1 : 0, cli.stderr);
            assert.equal(errors.length, name ? 1 : 0, text + JSON.stringify(errors));
            if (!name) continue;
            const start = bytes(text.slice(0, text.lastIndexOf(name)));
            const end = start + bytes(name);
            assert.deepEqual(errors[0].range, { start, end });
            assert.ok(errors[0].message.includes(`${kind}.as-value:${name}@${start}`), errors[0].message);
            assert.ok(errors[0].help.some(line => line.includes(hint)));
            assert.equal(cli.stderr.match(/^error\[/gm)?.length, 1, cli.stderr);
            assert.ok(cli.stderr.includes(errors[0].message + `\nsource[semantic]:${file}:${start}:${end}\n`), cli.stderr);
            assert.ok(cli.stderr.includes(hint), cli.stderr);
        } finally { await s.close(); }
    }
}
tests.type_names_as_values = () => typeNamesAsValues('graph-v1');
tests.type_names_as_values_v2 = () => typeNamesAsValues('graph-v2');

async function mapKeyDiagnostics(mode) {
    const helper = 'fun <K> checkKey(key: K): int {\n val m = Map<K, int>()\n m.set(key, (m.get(key) ?? 0) + 1)\n m.size\n}\n';
    const prefix = 'import "abla/array/count"\nfun main {\n val xs = [1, 2]\n';
    const bad = 'xs.countBy { x -> x == 1 }';
    const wide = 'xs.countBy { x -> 1.0 }';
    const cases = [
        ['local', 'fun main { val m = Map<bool, int>()\n m.set(true, (m.get(true) ?? 0) + 1)\n m.clear() }', ['bool']],
        ['inferred', 'fun main { val m = Map()\n m.set(true, 1)\n m.get(false) }', ['bool']],
        ['scopes', 'fun main {\n if (true) { val m = Map<bool, int>()\n m.set(true, 1) }\n if (true) { val m = Map<bool, int>()\n m.set(false, 2) }\n}', ['bool', 'bool']],
        ['independent', 'fun main { val m = Map<bool, int>()\n m.set(true, 1)\n m.set(false, missingValue)\n val n = Map<bool, int>()\n n.set(true, 2) }', ['bool', 'bool']],
        ['unused', 'fun main { val m = Map<bool, int>() }', []],
        ['helper', 'import "dep.ab"\nfun main: int = checkKey(true) + checkKey(false)', ['bool'], ['checkKey(true)']],
        ['nested', helper + 'fun <K> outer(k: K): int = checkKey(k)\nfun main: int = outer(true)', ['bool'], ['outer(true)']],
        ['shared', prefix + ' val a = ' + bad + '\n val b = xs.countBy { x -> x == 2 }\n}', ['bool'], [bad]],
        ['distinct', prefix + ' val a = ' + bad + '\n val b = ' + wide + '\n}', ['bool', 'f64'], [bad, wide]],
        ['neighbours', prefix + ' val a = xs.countBy { x -> x }\n val b = ' + bad + '\n val c = xs.countBy { x -> "$x" }\n}', ['bool'], [bad]],
    ];
    for (const [id, body, keys, callers = []] of cases) {
        const text = '// 🍋\n' + body + '\n';
        const files = { 'main.ab': text };
        if (id === 'helper') files['dep.ab'] = helper;
        const p = fixture('map-key-' + mode + '-' + id, files);
        const file = path.join(p, 'main.ab');
        const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', file], { encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'] });
        const s = await start(p, { mode });
        try {
            const snapshot = await s.analyze();
            assert.ok(snapshot.complete && !snapshot.deferred);
            const errors = snapshot.documents.flatMap(d => d.diagnostics.map(e => ({ ...e, uri: d.uri })));
            const expected = keys.length + Number(id === 'independent');
            const detail = id + JSON.stringify(errors) + cli.stderr;
            assert.equal(cli.status, expected ? 1 : 0, detail);
            assert.equal(cli.stderr.match(/^error\[/gm)?.length ?? 0, expected, detail);
            assert.equal(errors.length, expected, detail);
            if (expected) assert.ok(cli.stderr.includes(expected + ' total error(s)'), detail);
            if (id === 'independent') assert.ok(errors.some(e => e.message.includes('identifier:missingValue')), detail);
            const invalid = errors.filter(e => e.message.includes('map.key-type:'));
            assert.deepEqual(invalid.map(e => e.message.split('map.key-type:')[1]), keys, detail);
            for (const [i, error] of invalid.entries()) {
                assert.ok(cli.stderr.includes(error.message), detail);
                assert.ok(error.help.includes('Map keys must be string, int or an enum'), detail);
                assert.ok(cli.stderr.includes('help: Map keys must be string, int or an enum'), detail);
                if (!callers[i]) {
                    if (id === 'inferred') {
                        assert.equal(error.related?.length ?? 0, 0, detail);
                        continue;
                    }
                    const key = [...text.matchAll(/val (\w+) = Map<(bool),/g)][i];
                    const start = bytes(text.slice(0, key.index + key[0].indexOf(key[2])));
                    const message = 'the key type of `' + key[1] + '` is written here';
                    assert.deepEqual(error.related, [{ message, uri: uri(file),
                        range: { start, end: start + bytes(key[2]) } }], detail);
                    assert.ok(!cli.stderr.includes('note: ' + message), detail);
                    continue;
                }
                if (id === 'helper') assert.equal(error.uri, uri(path.join(p, 'dep.ab')), detail);
                if (callers[i].startsWith('xs.')) assert.ok(error.uri.endsWith('/abla/array/count/entry.ab'), detail);
                const start = bytes(text.slice(0, text.indexOf(callers[i])));
                // A parsed call can extend to the next token, including trailing whitespace.
                const end = error.related?.[0]?.range.end;
                assert.equal(Buffer.from(text).subarray(start, end).toString().trimEnd(), callers[i], detail);
                const message = id === 'helper' || id === 'shared'
                    ? 'this call and 1 other call site instantiate the generic helper'
                    : 'this call instantiates the generic helper';
                assert.deepEqual(error.related, [{ message, uri: uri(file), range: { start, end } }], detail);
                assert.ok(cli.stderr.includes('note: ' + message + '\nsource[related]:' + file + ':' + start + ':' + end), detail);
            }
        } finally { await s.close(); }
    }
}
tests.map_key = () => mapKeyDiagnostics('graph-v1');
tests.map_key_v2 = () => mapKeyDiagnostics('graph-v2');

async function explicitGenericCalls(mode) {
    const text = [
        'fun <T> choose(left: T, right: T): T = left',
        'fun twice(text: string): string = text + text',
        'class Box<T>(val item: T, val count: int)',
        'fun twice(x: int): int = x + x',
        'fun shadow(): int { val choose = 42\n    choose }',
        'fun main {',
        '    choose(1, 2)',
        '    choose<int>(1, 2)',
        '    choose<array<int>>([1], [2])',
        '    choose<int>(right = 2, left = 1)',
        '    twice(choose<int>(3, 4))',
        '    twice("text")',
        '    Box(1, 2)',
        '    Box<int>(1, 2)',
        '    Box<array<int>>([1], 2)',
        '}', '',
    ].join('\n');
    const p = fixture('explicit-generic-calls-' + mode, { 'main.ab': text });
    const s = await start(p, { mode });
    try {
        const a = await s.analyze();
        noErrors(a);
        const d = doc(a, path.join(p, 'main.ab'));
        async function check(use, declaration, type) {
            const offset = text.indexOf(use);
            const symbol = d.symbols.find(x => x.selectionRange.start === text.indexOf(declaration));
            const call = d.occurrences.find(o => o.range.start === offset);
            assert.ok(symbol && call, use);
            assert.equal(call.declarationId, symbol.id, use);
            assert.equal(call.type, type, use);
            const params = { uri: d.uri, offset, revision: a.revision };
            assert.equal((await s.rpc('query/definition', params)).result.value?.id, symbol.id, use);
            assert.equal((await s.rpc('query/hover', params)).result.value?.type, type, use);
        }
        await check('choose }', 'choose = 42', 'int');
        await check('twice("text")', 'twice(text:', 'string');
        await check('twice(choose', 'twice(x:', 'int');
        await check('choose(1, 2)', 'choose(left:', 'int');
        await check('choose<int>(1', 'choose(left:', 'int');
        await check('choose<array', 'choose(left:', 'array<int>');
        await check('choose<int>(right', 'choose(left:', 'int');
        await check('choose<int>(3', 'choose(left:', 'int');
        await check('Box(1', 'Box<T>', 'Box<int>');
        await check('Box<int>', 'Box<T>', 'Box<int>');
        await check('Box<array', 'Box<T>', 'Box<array<int>>');
    } finally { await s.close(); }
}
async function bulkImportOffsets(mode) {
    const p = fixture('bulk-' + mode, { 'main.ab': 'fun main: int = 0\n' });
    const s = await start(p, { mode });
    const file = uri(path.join(p, 'main.ab'));
    let version = 0;
    try {
        for (const bom of ['', '\uFEFF']) for (const eol of ['\n', '\r\n']) {
            for (const header of ['', '// 🍋' + eol]) for (const first of ['', 'import "abla/text"' + eol]) {
                const prefix = bom + header + first;
                const text = prefix + 'fun main { println("a"); println("b") }' + eol;
                await succeeded(s, version ? 'document/change' : 'document/open', { uri: file, version: ++version, text });
                const { revision } = await s.analyze();
                const edit = await succeeded(s, 'query/missingImports', { uri: file, revision });
                assert.deepEqual(edit, { offset: bytes(prefix), newText: 'import "abla/io"\n' + (first ? '' : '\n') });
            }
        }
    } finally { await s.close(); }
}
async function unusedImportOffsets(mode) {
    const p = fixture('remove-' + mode, { 'main.ab': 'fun main: int = 0\n' });
    const file = path.join(p, 'main.ab');
    const s = await start(p, { mode, unusedImports: true });
    let version = 0;
    try {
        const statement = 'import "abla/text"';
        for (const bom of ['', '\uFEFF']) for (const eol of ['\n', '\r\n']) {
            for (const header of ['', '// 🍋' + eol]) for (const tail of ['', ' // keep', '; fun helper: int = 1']) {
                const prefix = bom + header;
                const line = '\t' + statement + '  ' + tail + eol;
                const text = prefix + line + 'fun main: int = 0' + eol;
                await succeeded(s, version ? 'document/change' : 'document/open', { uri: uri(file), version: ++version, text });
                const warning = doc(await s.analyze(), file).diagnostics.find(d => d.code === 'W_UNUSED_IMPORT');
                const start = bytes(prefix) + (tail ? 1 : 0);
                const end = start + bytes(tail ? statement : line);
                assert.deepEqual(warning?.fixes[0].edits, [{ range: { start, end }, newText: '' }], JSON.stringify(text));
            }
        }
    } finally { await s.close(); }
}
async function sourcePathLineFeed(mode) {
    const text = 'fun main: int = noSuchVariable\n';
    const p = fixture('source-path-' + mode, { 'main.ab': text });
    const s = await start(p, { mode });
    const message = 'file names containing a newline are not supported';
    try {
        for (const name of ['line\nname.ab', 'line\ndir/main.ab']) {
            const file = path.join(p, name);
            fs.mkdirSync(path.dirname(file), { recursive: true });
            fs.writeFileSync(file, text);
            for (const method of ['document/open', 'document/change']) {
                const reply = await s.rpc(method, { uri: uri(file), version: 1, text });
                assert.equal(reply.error?.code, 'invalid_params');
                assert.equal(reply.error.message, message + ': ' + JSON.stringify(file));
            }
            for (const root of [file, uri(file)]) {
                const result = await succeeded(s, 'analyze', { roots: [root] });
                assert.equal(result.complete, false);
                assert.deepEqual(result.issues, [{ code: 'E_ANALYSIS_SCOPE', message: message + ': ' + JSON.stringify(file) }]);
            }
        }
        // A normal entry can still name such a dependency in a raw import.
        const importer = path.join(p, 'importer.ab');
        fs.writeFileSync(importer, 'import """\n./line\nname.ab\n"""\nfun other: int = 0\n');
        const rejected = await succeeded(s, 'analyze', { roots: [importer] });
        assert.equal(rejected.complete, false);
        assert.deepEqual(rejected.issues, [{ code: 'E_ANALYSIS_SCOPE',
            message: message + ': ' + JSON.stringify(path.join(p, 'line\nname.ab')) + ' at ' + importer + ':1:8' }]);
        // A literal %0A is encoded as %250A in a file URI. Decode exactly once.
        for (const name of ['main.ab', 'line%0Aname.ab', 'line\rname.ab', 'line\tname.ab']) {
            const file = path.join(p, name);
            fs.writeFileSync(file, text);
            await succeeded(s, 'document/open', { uri: uri(file), version: 1, text });
            const result = await succeeded(s, 'analyze', { roots: [file] });
            assert.ok(doc(result, file).diagnostics.some(d => d.code === 'E_SEMANTIC'));
            await succeeded(s, 'document/close', { uri: uri(file) });
        }
    } finally { await s.close(); }
}
// Exercise the callback in valid programs. Leave it unused in invalid ones
// so that a call.target error inside take cannot mask a wrongly accepted lambda.
async function nestedCallbacks(mode) {
    const p = fixture('nested-callbacks-' + mode, { 'main.ab': 'fun main: int = 0\n' });
    const file = path.join(p, 'main.ab');
    const s = await start(p, { mode });
    let version = 0;
    async function check(text, valid) {
        fs.writeFileSync(file, text);
        const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', file], { encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'] });
        const errors = cli.stderr.split('\n').filter(line => line.startsWith('error['));
        assert.equal(cli.status, valid ? 0 : 1, text + cli.stderr);
        assert.equal(errors.length, valid ? 0 : 1, text + cli.stderr);
        if (!valid) assert.match(errors[0], /function\.argument:take/);
        await succeeded(s, version ? 'document/change' : 'document/open', { uri: uri(file), version: ++version, text });
        const snapshot = await succeeded(s, 'analyze', { roots: [file], fields: ['diagnostics'] });
        assert.equal(snapshot.complete, true, text);
        const ds = doc(snapshot, file).diagnostics.filter(d => d.code.startsWith('E_'));
        assert.deepEqual(ds.map(d => d.message), errors, text);
    }
    try {
        for (const [type, arg, body] of [
            ['(int) -> int', '{ n -> n + 1 }', 'g(x)'],
            ['((int) -> int, int) -> int', '{ h, y -> h(y) }', 'g({ n -> n + 1 }, x)'],
            ['((int) -> int)?', '{ n -> n + 1 }', 'if (g != null) g(x) else 0'],
            ['array<(int) -> int>', '[{ n: int -> n + 1 }]', 'g[0](x)'],
            ['(T) -> T', '{ n -> n }', 'g(x)'],
        ]) for (const reverse of [false, true]) {
            const pair = (a, b) => reverse ? b + ', ' + a : a + ', ' + b;
            const generic = type === '(T) -> T';
            const scalar = generic ? 'T' : 'int';
            const value = generic ? 'value' : '41';
            const signature = '(' + pair(type, scalar) + ') -> ' + scalar;
            const head = 'fun ' + (generic ? '<T> ' : '') + 'take(f: ' + signature +
                (generic ? ', value: T' : '') + '): ' + scalar + ' = ';
            const main = '\nfun main: int = take' + (generic ? '<int>' : '') + '({ ';
            const tail = ' }' + (generic ? ', 42' : '') + ')\n';
            await check(head + value + main + 'ignored -> 42' + tail, false);
            await check(head + 'f(' + pair(arg, value) + ')' + main + pair('g', 'x') + ' -> ' + body + tail, true);
        }
    } finally { await s.close(); }
}

async function namedLambdaContext(mode) {
    const p = fixture('named-lambda-' + mode, { 'main.ab': 'fun main {}\n' });
    const file = path.join(p, 'main.ab');
    const s = await start(p, { mode });
    let version = 0;
    async function check(source, codes = [], arity = false, probes) {
        fs.writeFileSync(file, source);
        const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', file], {
            encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'],
            env: probes === undefined ? process.env : { ...process.env, ABLA_NAMED_PROBE_TRACE: '1' },
        });
        if (probes !== undefined) assert.equal((cli.stderr.match(/^named\.probe:1 /gm) ?? []).length, probes, source + cli.stderr);
        const errors = cli.stderr.split('\n').filter(line => line.startsWith('error['));
        const help = [...cli.stderr.matchAll(/^help: (.*)$/gm)].map(m => m[1]);
        assert.equal(cli.status, codes.length ? 1 : 0, source + cli.stderr);
        assert.equal(errors.length, codes.length, source + cli.stderr);
        for (const code of codes) assert.ok(errors.some(e => e.includes(code)), source + cli.stderr);
        assert.equal(help.includes('expected a lambda with 2 parameters, but this one declares 1'), arity, source + cli.stderr);
        await succeeded(s, version ? 'document/change' : 'document/open', { uri: uri(file), version: ++version, text: source });
        const snapshot = await succeeded(s, 'analyze', { roots: [file], fields: ['diagnostics'] });
        assert.equal(snapshot.complete, true, source);
        const ds = doc(snapshot, file).diagnostics.filter(d => d.code.startsWith('E_'));
        // Only legacy adds a condition error when the ambiguous call already failed.
        if (codes.at(-1) === 'if.condition') {
            assert.equal(errors.pop(), 'error[E_SEMANTIC]: if.condition', source);
            assert.equal(help.pop(), 'an `if` condition must be `bool`.', source);
            const build = spawnSync(compiler, ['build', file, '-o', path.join(p, 'ambiguous')], { encoding: 'utf8' });
            assert.equal(build.status, 1, build.stderr);
            const headlines = build.stderr.split('\n').filter(line => line.startsWith('error['));
            assert.deepEqual(headlines, ds.map(d => d.display?.sentence
                ? `error[${d.code}]: ${d.display.sentence}` : d.message), build.stderr);
        }
        assert.deepEqual(ds.map(d => d.message), errors, source);
        assert.deepEqual(ds.flatMap(d => d.help ?? []), help, source);
        return help;
    }
    const take = 'fun take(n: int, f: (int,int) -> bool): bool = f(n,2)\n';
    const method = 'class Box { ' + take + '}\n';
    const generic = 'fun <T> take(n: T, f: (T,T) -> bool): bool = f(n,n)\n';
    const main = call => 'fun main: int = if (' + call + ') 42 else 1\n';
    const args = '(f = { x,y -> x <= y }, n = 1)';
    try {
        for (const [head, call, error] of [
            [take, 'take', 'function.argument:take'],
            [method, 'Box().take', 'method.argument:Box.take'],
            ['class Box\n' + take.replace('take', 'Box.take'), 'Box().take', 'method.argument:Box.take'],
            [generic, 'take<int>', 'function.argument:take'],
            [take + 'fun take(s: string, f: (string,string) -> bool): bool = false\n', 'take', 'function.argument:take@'],
        ]) {
            await check(head + main(call + args));
            await check(head + main(call + '(n = 1, f = { x,y -> x <= y })'));
            await check(head + main(call + '(f = { x -> true }, n = 1)'), [error], true);
        }
        // A selected overload's diagnostic must use its callee spelling, even
        // when a real declaration occupies the generated name in either graph.
        const declare = name => take.replace('take', name);
        const overloaded = name => declare(name) + 'fun ' + name + '(s: string, f: (string,string) -> bool): bool = false\n';
        const fake = '__abla_named_selected_take_0';
        const occupied = overloaded('take') + declare(fake) + declare('__abla_named_selected_take_1117');
        for (const [head, name, nested] of [
            [occupied, 'take', false], [occupied, fake, false],
            [overloaded(fake), fake, false], [overloaded('take_0_1'), 'take_0_1', false],
            [overloaded('outer') + overloaded('take'), 'take', true],
            [overloaded('outer') + declare(fake), fake, true],
        ]) {
            const bad = name + '(f = { a,b -> a+b }, n = 1)';
            const source = head + main(nested ? 'outer(f = { x,y -> ' + bad + ' }, n = 1)' : bad);
            const help = await check(source, ['function.argument:' + name + '@']);
            assert.deepEqual(help, ['`' + name + '` takes `(int, int) -> bool` there, and this argument is `(int, int) -> int`'], source);
        }
        await check('val x = "outside"\n' + take + main('take' + args));
        await check(take + main('take(f = { x: int,y -> x < y }, n = 1)'));
        await check(take + main('take(f = { x,y -> x < missing }, n = 1)'), ['identifier:missing']);
        await check(take + main('take(f = { x -> x.foo + missing }, n = 1)'), ['identifier:missing', 'function.argument:take'], true);
        for (const lambda of ['{ x,y -> x + y }', '{ x: string,y: int -> true }', 'move { x,y -> x < y }']) {
            await check(take + main('take(f = ' + lambda + ', n = 1)'), ['function.argument:take']);
        }
        // No callback type can be borrowed from an arbitrary owner or from an inferred T.
        const other = 'class Other { fun take(n: int, f: (string,string) -> bool): bool = false }\n';
        const untyped = ['lambda.parameter-type:x', 'lambda.parameter-type:y'];
        const ext = 'class Box\n' + take.replace('take', 'Box.take');
        for (const owner of [method, ext]) {
            await check(owner + main('Box().take' + args), [], false, 0);
            for (const rival of [other, other.replaceAll('string', 'int')]) {
                for (const head of [rival + owner, owner + rival]) {
                    await check(head + main('Box().take' + args), [], false, 1);
                }
            }
        }
        const both = other + method;
        await check(both + main('Box().take' + args.replace('x,y', 'x: int,y: int')));
        await check(both + 'fun make(): Box = Box()\n' + main('make().take' + args), [], false, 1);
        await check('val x = "outside"\n' + both + 'fun main { val b = Box()\n val ok = b.take(n = 1, f = { x,y -> x <= y }) }\n', [], false, 1);
        await check(both + main('Box().take(1, { x,y -> x <= y })'), [], false, 0);
        await check(both + main('Box().take' + args.replace('{', 'move {')), ['method.argument:Box.take'], false, 1);
        // Two signatures on Box itself remain ambiguous. Do not select by declaration order.
        const ambiguous = method.replace('}\n', other.slice(other.indexOf('fun ')));
        await check(ambiguous + main('Box().take' + args),
            ['call.overload-no-match:Box.take', ...untyped, 'if.condition'], false, 1);
        await check('class A { fun id(n: int): int = n }\nclass B { fun id(n: int): int = n }\nfun main: int = A().id(n = 1)\n', [], false, 0);
        await check(both + 'fun less(a: int,b: int): bool = a < b\n' + main('Box().take(n = 1, f = less)'), [], false, 0);
        await check(take + main('take' + args), [], false, 0);
        await check(generic + main('take' + args), [...untyped, 'function.argument:take']);
        const bag = 'class Bag(val f: (int,int) -> bool)\n';
        const store = value => 'fun main { val b = Bag(f = ' + value + ') }\n';
        await check(bag + store('{ x,y -> x < y }'));
        await check('val x = "outside"\n' + bag.replace('val f', 'var f') + store('{ x,y -> x < y }'));
        for (const bad of ['{ x -> true }', '{ x,y -> x + y }', 'move { x,y -> x < y }']) {
            await check(bag + store(bad), ['constructor.argument:Bag']);
        }
        await check(bag + store('{ x,y -> absent }'), ['identifier:absent', 'constructor.argument:Bag']);
        const local = 'fun factory(f: (int,int) -> bool): Bag = Bag(f)\n';
        await check(bag + local + 'fun main { val Bag = factory\n val b = Bag(f = { x,y -> true }) }\n',
            ['E_NAMED_ARGUMENT_TARGET']);
        for (const [head, name] of [
            ['class Holder(val a: int, val f: (int) -> int, val b: int = a)\n', 'Holder'],
            ['class Holder<T>(val a: T, val f: (T) -> T, val b: T = a)\n', 'Holder<int>'],
        ]) {
            // Omitting b lifts even a positional callback into a temporary.
            for (const args of ['1, { x -> x + 1 }', 'f = { x -> x + 1 }, a = 1', 'a = 1, f = { x -> x + 1 }, b = 2']) {
                await check(head + 'fun main { val h = ' + name + '(' + args + ') }\n');
            }
        }
        await check('class Holder<T>(val a: T, val f: (T) -> T)\nfun main { val h = Holder(a = 1, f = { x -> x + 1 }) }\n',
            ['lambda.parameter-type:x', 'constructor.argument:Holder']);
        // The exact generated spelling alone cannot prove this is a lambda argument.
        const forged = take + 'fun main { val __abla_named_000_0 = { x: int -> true }\n val r = take(1, __abla_named_000_0) }\n';
        await check(forged.replaceAll('000', String(forged.lastIndexOf('take('))), ['function.argument:take']);
    } finally { await s.close(); }
}

async function lambdaArityHelp(mode) {
    const p = fixture('lambda-arity-help-' + mode, { 'main.ab': 'fun main {}\n' });
    const file = path.join(p, 'main.ab');
    const s = await start(p, { mode });
    let version = 0;
    async function check(text, code, count, given) {
        fs.writeFileSync(file, text);
        const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', file], { encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'] });
        const errors = cli.stderr.split('\n').filter(line => line.startsWith('error['));
        const help = [...cli.stderr.matchAll(/^help: (.*)$/gm)].map(m => m[1]);
        assert.equal(cli.status, code ? 1 : 0, text + cli.stderr);
        assert.equal(errors.length, code ? 1 : 0, text + cli.stderr);
        if (code) assert.ok(errors[0].includes(code), text + cli.stderr);
        if (count !== undefined) {
            const unit = count === 1 ? 'parameter' : 'parameters';
            assert.deepEqual(help, [`expected a lambda with ${count} ${unit}, but this one declares ${given}`], text);
        } else assert.ok(!help.some(h => h.includes('expected a lambda')), text);
        await succeeded(s, version ? 'document/change' : 'document/open', { uri: uri(file), version: ++version, text });
        const snapshot = await succeeded(s, 'analyze', { roots: [file], fields: ['diagnostics'] });
        assert.equal(snapshot.complete, true, text);
        const ds = doc(snapshot, file).diagnostics.filter(d => d.code.startsWith('E_'));
        assert.deepEqual(ds.map(d => d.message), errors, text);
        assert.deepEqual(ds.flatMap(d => d.help ?? []), help, text);
    }
    const take = 'fun take(f: (int, int) -> bool): bool = f(1, 2)\n';
    const call = expr => 'fun main { val result = ' + expr + ' }\n';
    const single = '{ x -> true }';
    try {
        for (const [value, given] of [['{ -> true }', 0], [single, 1], ['move ' + single, 1], ['{ x,y,z -> true }', 3]]) {
            await check(take + call('take(' + value + ')'), 'function.argument:take', 2, given);
        }
        await check('class Box { ' + take + '}\n' + call('Box().take(' + single + ')'), 'method.argument:Box.take', 2, 1);
        await check('import "abla/array"\n' + call('[1,2].sortedBy ' + single), 'method.argument:', 2, 1);
        await check('fun make(): (int,int) -> bool { return (' + single + ') }\nfun main {}\n', 'return.type', 2, 1);
        for (const type of ['(int,int) -> bool', '((int,int) -> bool)?', '((int) -> int, int) -> bool']) {
            await check('fun main { val f: ' + type + ' = ' + single + ' }\n', 'local.initializer:f', 2, 1);
        }
        await check('fun main { val f: (int) -> bool = { x,y -> true } }\n', 'local.initializer:f', 1, 2);
        await check('fun main { val f: () -> bool = ' + single + ' }\n', 'local.initializer:f', 0, 1);
        await check('fun main { val f: int = { x: int -> true } }\n', 'local.initializer:f');
        await check('fun main { val f: (int,int) -> bool = if (true) ({ x: int -> true }) else ({ y: int -> true }) }\n', 'local.initializer:f');
        await check('fun array<int>.fake__abla_on_array_cT(f: (int,int) -> bool): bool = true\n' +
            call('[1,2].fake__abla_on_array_cT ' + single), 'method.argument:', 2, 1);
        await check(take + call('take({ x,y -> 1 })'), 'function.argument:take');
        await check(take + call('take({ x: string,y: int -> true })'), 'function.argument:take');
        await check(take + 'fun key(x: int): bool = true\n' + call('take(key)'), 'function.argument:take');
        await check(take + 'fun take(f: (string,string) -> bool): bool = true\n' + call('take(' + single + ')'), 'call.overload-no-match');
        await check(take + call('take({ x,y -> x < y })'));
    } finally { await s.close(); }
}

async function sortByHelp(mode) {
    const p = fixture('sort-by-' + mode, { 'main.ab': 'fun main: int = 0\n' });
    const file = path.join(p, 'main.ab');
    const s = await start(p, { mode });
    let version = 0;
    const hint = '`sortedBy` returns a copy and compares two elements, for example `xs.sortedBy { a, b -> key(a) < key(b) }`';
    const ints = 'fun key(x: int): int = x % 2';
    const items = 'class Item(val id: int)\nfun key(x: Item): int = x.id';
    async function check(prefix, input, call, expected) {
        const text = prefix + '\nfun main: int {\n    val xs = ' + input + '\n    val ys = xs.' + call + '\n    0\n}\n';
        fs.writeFileSync(file, text);
        const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', file], { encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'] });
        assert.equal(cli.status, expected === 'valid' ? 0 : 1, text + cli.stderr);
        await succeeded(s, version ? 'document/change' : 'document/open', { uri: uri(file), version: ++version, text });
        const snapshot = await succeeded(s, 'analyze', { roots: [file], fields: ['diagnostics'] });
        const errors = doc(snapshot, file).diagnostics.filter(d => d.code.startsWith('E_'));
        const help = [...cli.stderr.matchAll(/^help: (.*)$/gm)].map(m => m[1]);
        assert.equal(errors.length, expected === 'valid' ? 0 : 1, text + JSON.stringify(errors));
        if (errors.length) {
            assert.match(errors[0].message, /method\.unknown:/);
            assert.ok(cli.stderr.includes(errors[0].message), text + cli.stderr);
            assert.deepEqual(errors[0].help ?? [], help, text);
        }
        if (expected === 'hint') {
            assert.deepEqual(help, [hint], text);
            assert.deepEqual(errors[0].fixes ?? [], [], text);
        } else assert.ok(!help.includes(hint), text);
    }
    try {
        for (const [prefix, input] of [[ints, '[2, 1]'], [items, '[Item(2), Item(1)]']]) {
            await check(prefix, input, 'sortBy(key)', 'hint');
            await check(prefix, input, 'sortBy { x -> key(x) }', 'hint');
            await check(prefix, input, 'sortedBy { a, b -> key(a) < key(b) }', 'valid');
        }
        // Even with a nearby sorted() in scope, it cannot take the key argument.
        await check('import "abla/array"\nimport "abla/array/query"\n' + ints, '[1]', 'sortBy(key)', 'hint');
        await check(ints, '[1]', 'sortBy()', 'other');
        await check(ints, '[1]', 'sortBy(1, 2)', 'other');
        await check(ints, '"abc"', 'sortBy(key)', 'other');
        await check('fun array<int>.sortBy(n: int): int = n', '[1]', 'sortBy(2)', 'valid');
    } finally { await s.close(); }
}

async function parseIntHelp(mode) {
    const p = fixture('parse-int-' + mode, { 'main.ab': 'fun main: int = 0\n' });
    const file = path.join(p, 'main.ab');
    const s = await start(p, { mode });
    let version = 0;
    async function check(expr, expected, prefix = '', local = '') {
        const text = [prefix, 'fun main: int {', '    val text = "42"', local,
            '    val value = ' + expr, '    0', '}'].filter(Boolean).join('\n') + '\n';
        fs.writeFileSync(file, text);
        const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', file], { encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'] });
        assert.equal(cli.status, 1, text + cli.stderr);
        await succeeded(s, version ? 'document/change' : 'document/open', { uri: uri(file), version: ++version, text });
        const snapshot = await succeeded(s, 'analyze', { roots: [file], fields: ['diagnostics'] });
        const errors = doc(snapshot, file).diagnostics.filter(d => d.code === 'E_SEMANTIC');
        assert.equal(errors.length, 1, text + JSON.stringify(errors));
        const [error] = errors;
        assert.ok(cli.stderr.includes(error.message), text + cli.stderr);
        const help = [...cli.stderr.matchAll(/^help: (.*)$/gm)].map(m => m[1]);
        assert.deepEqual(error.help ?? [], help, text);
        if (expected) assert.match(help.join('\n'), expected, text);
        else {
            // A shadow or a different call must not suggest the library conversion.
            // Keep the hint for the actual error, including a bad conversion or an extra argument.
            const fallback = error.message.includes('method.unknown:') ? /has no method .* in scope/
                : error.message.includes('call.target:') ? /no function or class called/
                : error.message.includes('method.arity:string.parseInt@') ? /^`string\.parseInt` expects 0 arguments, but this call gives 1$/
                : error.message.includes('type.constructor-argument:int') ? /cannot turn `string` into `int`/
                : error.message.includes('identifier:') ? /no value called/ : null;
            if (fallback) {
                assert.equal(help.length, 1, text);
                assert.match(help[0], fallback, text);
                assert.doesNotMatch(help[0], /text\.parseInt\(\)|abla\/integer/, text);
            } else assert.deepEqual(help, [], text);
        }
        if (expected === hint) assert.deepEqual(error.fixes ?? [], [], text);
    }
    const hint = /text\.parseInt\(\).*int\?.*null.*invalid text or overflow.*text\.parseInt\(\) \?\? 0/;
    try {
        for (const expr of ['text.toInt()', 'text.toIntOrNull()', 'parseInt(text)', 'int(text)']) {
            await check(expr, hint);
            await check(expr, hint, 'import "abla/integer"');
            await check(expr, null, 'fun string.parseInt(): int = 8');
            await check(expr, null, 'fun string.parseInt(): int = 8\nfun string.parseInt(base: int): int = base');
            await check(expr, null, '', '    val parseInt = 5');
        }
        await check('text.toInt()', /did you mean `toInts`/, 'fun string.toInts(): int = 5');
        await check('parseInt(text)', /did you mean `parseInts`/, 'fun parseInts(t: string): int = 5');
        await check('text.parseIn()', /did you mean `parseInt`/, 'import "abla/integer"');
        await check('text.parseDigits()', /add `import "abla\/integer"`/);
        for (const expr of ['Int.parse(text)', 'Number(text)', 'text.toInt(10)', 'parseInt(text, 10)',
            'parseInt(1)', '1.toInt()', 'text.parseInt(10)']) await check(expr, null);
    } finally { await s.close(); }
}
// Only the overload probe can say that the failure of this exact call has
// already been reported. Extension overloads and user names can share a prefix.
async function freeCallFailures(mode) {
    const p = fixture('free-call-' + mode, { 'main.ab': 'fun main: int = 0\n' });
    const file = path.join(p, 'main.ab');
    const s = await start(p, { mode });
    let version = 0;
    const extensions = 'fun string.readX(): int = 0\nfun string.readX(base: int): int = base';
    const overloaded = 'fun readX(a: int): int = a\nfun readX(b: bool): int = 1';
    async function check(prefix, expr = 'readX("42")', expected = ['call.target:readX']) {
        const text = prefix + '\nfun main: int {\n    val value = ' + expr + '\n    0\n}\n';
        fs.writeFileSync(file, text);
        const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', file], { encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'] });
        assert.equal(cli.status, expected.length ? 1 : 0, text + cli.stderr);
        const errors = Array.from(cli.stderr.matchAll(/^error\[.*$/gm), m => m[0]);
        assert.deepEqual(errors, expected.map(e => 'error[E_SEMANTIC]: ' + e), text + cli.stderr);
        await succeeded(s, version ? 'document/change' : 'document/open', { uri: uri(file), version: ++version, text });
        const snapshot = await succeeded(s, 'analyze', { roots: [file], fields: ['diagnostics'] });
        assert.equal(snapshot.complete, true, text);
        const ds = doc(snapshot, file).diagnostics.filter(d => d.code.startsWith('E_'));
        assert.deepEqual(ds.map(d => d.message), errors, text);
    }
    try {
        await check(extensions);
        await check('fun string.readX(): int = 0');
        await check('fun int.readX(a: string): int = 0\nfun int.readX(b: int): int = b');
        await check('class A {\n fun readX(a: int): int = a\n fun readX(b: string): int = 0\n}');
        await check('fun readX__fake(): int = 1');
        await check('fun readX__string(a: string): int = 1');
        await check(overloaded.replaceAll('readX', 'readY'));
        await check(overloaded, 'readX(1)', []);
        await check(overloaded, 'readX("42")', ['call.overload-no-match:readX(string)']);
        await check(extensions, '"42".readX(1)', []);
        await check(extensions.replaceAll('readX', 'parseInt'), 'parseInt("42")', ['call.target:parseInt']);
        await check('class P(val v: int)\nclass Q(val v: int)\nfun pick(p: P, q: any): int = 1\nfun pick(p: any, q: Q): int = 2',
            'pick(P(1), Q(2))', ['call.overload-ambiguous:pick(P,Q)']);
    } finally { await s.close(); }
}
async function memberCallFailures(mode) {
    const source = name => fs.readFileSync(path.resolve('tests/cases/semantic-help', name), 'utf8');
    const p = fixture('member-call-' + mode, {
        'main.ab': source('overload-member.ab'), 'overload-lib.ab': source('overload-lib.ab'),
    });
    const file = path.join(p, 'main.ab');
    const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', file], { encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'] });
    assert.equal(cli.status, 1);
    const errors = Array.from(cli.stderr.matchAll(/^error\[.*$/gm), m => m[0]);
    assert.match(cli.stderr, /9 semantic, 0 IR, 9 total/);
    assert.equal(errors.length, 9);
    assert.equal(errors.filter(e => e.includes('call.overload-no-match:')).length, 5);
    for (const part of ['call.overload-ambiguous:A.pick', 'identifier:noSuchReceiver', 'identifier:noSuchArg', 'method.unknown:P.readX']) {
        assert.ok(errors.some(e => e.includes(part)), part);
    }
    const s = await start(p, { mode });
    try {
        const snapshot = await s.analyze();
        const ds = doc(snapshot, file).diagnostics.filter(d => d.code.startsWith('E_'));
        assert.deepEqual(ds.map(d => d.message).sort(), errors.sort());
    } finally { await s.close(); }
}
tests.member_call_failures = () => memberCallFailures('graph-v1');
tests.member_call_failures_v2 = () => memberCallFailures('graph-v2');

tests.unresolved_receiver = async () => {
    const reader = 'fun read(t: Ticket) { t.broken(missingArg); val field = t.title; localOops() }\n';
    const main = 'import "model.ab"\nfun other(t: Ticket) { t.ship(); otherOops() }\nfun main {}\n';
    const p = fixture('unresolved-receiver', { 'model.ab': reader, 'main.ab': main });
    const file = path.join(p, 'model.ab'), entry = path.join(p, 'main.ab');
    const s = await start(p, { mode: 'graph-v2' });
    async function check(markers) {
        const cli = spawnSync(compiler, ['--emit-llvm', entry], { encoding: 'utf8' });
        assert.equal(cli.status, 1, cli.stderr);
        assert.equal(cli.stderr.match(/^error\[/gm)?.length, markers.length, cli.stderr);
        const ds = errors(await s.analyze());
        assert.equal(ds.length, markers.length, JSON.stringify(ds));
        for (const marker of markers) {
            assert.ok(cli.stderr.includes(marker), cli.stderr);
            assert.ok(ds.some(e => e[2].includes(marker)), JSON.stringify(ds));
        }
    }
    try {
        await succeeded(s, 'document/open', { uri: uri(file), version: 1, text: reader });
        const independent = ['identifier:missingArg', 'call.target:localOops', 'call.target:otherOops'];
        await check(['type.unknown:Ticket', ...independent]);
        const text = 'class Ticket(val n: int)\n' + reader;
        await succeeded(s, 'document/change', { uri: uri(file), version: 2, text });
        fs.writeFileSync(file, text);
        await check(['member:Ticket.title', 'method.unknown:Ticket.broken', 'method.unknown:Ticket.ship', ...independent]);
        // A missing member can itself be the only cause of failure.
        const bad = 'import "model.ab"\nfun read(t: Ticket): int = t.nothing\nfun main {}\n';
        await succeeded(s, 'document/change', { uri: uri(file), version: 3, text: 'class Ticket(val n: int)\n' });
        await succeeded(s, 'document/open', { uri: uri(entry), version: 1, text: bad });
        fs.writeFileSync(file, 'class Ticket(val n: int)\n');
        fs.writeFileSync(entry, bad);
        await check(['member:Ticket.nothing']);
    } finally { await s.close(); }
};
tests.free_call_failures = () => freeCallFailures('graph-v1');
tests.free_call_failures_v2 = () => freeCallFailures('graph-v2');
tests.parse_int_help = () => parseIntHelp('graph-v1');
tests.parse_int_help_v2 = () => parseIntHelp('graph-v2');
tests.source_path_lf = () => sourcePathLineFeed('graph-v1');
tests.source_path_lf_v2 = () => sourcePathLineFeed('graph-v2');
tests.unused_import_offsets = () => unusedImportOffsets('graph-v1');
tests.unused_import_offsets_v2 = () => unusedImportOffsets('graph-v2');
tests.bulk_import_offsets = () => bulkImportOffsets('graph-v1');
tests.bulk_import_offsets_v2 = () => bulkImportOffsets('graph-v2');
tests.explicit_generic_calls = () => explicitGenericCalls('graph-v1');
tests.explicit_generic_calls_v2 = () => explicitGenericCalls('graph-v2');
tests.sort_by_help = () => sortByHelp('graph-v1');
tests.sort_by_help_v2 = () => sortByHelp('graph-v2');
tests.nested_callbacks = () => nestedCallbacks('graph-v1');
tests.nested_callbacks_v2 = () => nestedCallbacks('graph-v2');
tests.lambda_arity_help = () => lambdaArityHelp('graph-v1');
tests.lambda_arity_help_v2 = () => lambdaArityHelp('graph-v2');
tests.named_lambda_context = () => namedLambdaContext('graph-v1');
tests.named_lambda_context_v2 = () => namedLambdaContext('graph-v2');

// What a Mutex owns has one name: the saved file's functions are checked together; what an imported one does is left to the build.
async function sharedPayloadOnSave(mode) {
    const source = [
        'import "dep.ab"',
        'class Row(var n: int)',
        'resource class Box(var rows: array<Row>, var ids: array<int>)',
        'class Kept(var rows: array<Row>, var ids: array<int>)',
        'val kept = Kept([], [])',
        'val limit = 1',
        'fun save(var b: Box): int { kept.rows = b.rows; if (limit > 0) return 1; b.rows = []; return 0 }',
        'fun swap(var b: Box): int { kept.rows = b.rows; b.rows = []; return limit }',
        'fun count(var b: Box): int { return both(b.ids, kept.ids) }',
        'fun main { val m = Mutex(Box([Row(1)], [])); m.with(count); m.with(swap); m.with(save) }', '',
    ].join('\n');
    const p = fixture('shared-payload-' + mode, { 'main.ab': source, 'dep.ab': 'fun both(a: array<int>, b: array<int>): int = a.size + b.size\n' });
    const file = path.join(p, 'main.ab'), target = uri(file);
    const s = await start(p, { mode, initialize: false, env: process.env });
    try {
        await succeeded(s, 'initialize', { workspaceRoots: [p], clientName: 'save', clientVersion: '1', analysisMode: mode, ownershipOnSave: true });
        const checked = async (version, text) => {
            fs.writeFileSync(file, text);
            if (version === 1) await succeeded(s, 'document/open', { uri: target, version, text });
            else await succeeded(s, 'document/change', { uri: target, version, text });
            const revision = (await s.analyze()).revision;
            return succeeded(s, 'query/ownership', { uri: target, version, revision });
        };
        const refused = await checked(1, source);
        assert.equal(refused.checked, true);
        assert.equal(refused.diagnostics.length, 1, JSON.stringify(refused.diagnostics));
        const [finding] = refused.diagnostics;
        assert.match(finding.message, /ownership.shared-escape:kept/);
        assert.match(finding.display.sentence, /can be reached through the global `kept` after the lock/);
        assert.equal(finding.related[0].range.start, Buffer.from(source).indexOf('return 1'));
        assert(finding.help.length > 0);
        const fixed = await checked(2, source.replace('if (limit > 0) return 1; ', ''));
        assert.deepEqual(fixed.diagnostics, []);
    } finally { await s.close(); }
}

async function ownershipOnSave(mode) {
    const source = [
        'import "abla/io"',
        'import "dep.ab" as library',
        'resource class Item(val n: int)',
        'fun main: int {',
        '    // 🍋',
        '    val item = Item(library.answer())',
        '    val other = move(item)',
        '    item.n',
        '}', '',
    ].join('\r\n');
    // The dependency has an ownership error too. Only the saved file's
    // findings belong in its reply, even for an aliased source.
    const dep = 'fun answer(): int = 42\nfun twice(own cb: FnOnce() -> int): int = cb() + cb()\n';
    const p = fixture('ownership-' + mode, { 'main.ab': source, 'dep.ab': dep });
    const file = path.join(p, 'main.ab'), target = uri(file);
    const plain = await start(p, { mode });
    try {
        assert(!plain.initialized.capabilities.includes('analysis-ownership-v1'));
        assert.equal(code(await plain.rpc('query/ownership', {})), 'method_not_found');
    } finally { await plain.close(); }
    const s = await start(p, { mode, initialize: false, env: { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TYPING: '2' } });
    try {
        const init = await succeeded(s, 'initialize', { workspaceRoots: [p], clientName: 'save', clientVersion: '1',
            analysisMode: mode, ownershipOnSave: true, unusedImports: true });
        assert(init.capabilities.includes('analysis-ownership-v1'));
        const save = params => succeeded(s, 'query/ownership', params);
        const skipped = async params => assert.deepEqual(await save(params), { ...params, phase: 'ownership',
            checked: false, message: 'ownership not checked yet' });
        const request = async version => {
            const snapshot = await s.analyze();
            return { uri: target, version, revision: snapshot.revision };
        };
        await succeeded(s, 'document/open', { uri: target, version: 1, text: source });
        const before = await s.analyze();
        const params = { uri: target, version: 1, revision: before.revision };
        assert(doc(before, file).diagnostics.some(d => d.code === 'W_UNUSED_IMPORT'));
        assert(!doc(before, file).diagnostics.some(d => d.code === 'E_OWNERSHIP'));
        fs.writeFileSync(file, source); // Save touches the file after the overlay was typed.
        const result = await save(params);
        const [finding] = result.diagnostics;
        assert.deepEqual(result, { ...params, phase: 'ownership', checked: true, diagnostics: [finding] });
        assert.equal(finding.code, 'E_OWNERSHIP');
        assert.match(finding.message, /ownership.use-after-move:item/);
        assert.match(finding.display.sentence, /^In `main`, `item` is used after it was moved\.$/);
        assert.equal(finding.range.start, Buffer.from(source).indexOf('item.n'));
        assert.equal(finding.related[0].range.start, Buffer.from(source).indexOf('move(item)'));
        assert.equal(finding.related[0].uri, target);
        assert(finding.help.length > 0);
        sameReply(await s.analyze(), before);
        for (const change of [{ revision: '0' }, { version: 0 }])
            assert.equal(code(await s.rpc('query/ownership', { ...params, ...change })), 'stale_revision');
        assert.equal(code(await s.rpc('query/ownership', { ...params, version: '1' })), 'invalid_params');
        sameReply(await save(params), result);
        fs.writeFileSync(path.join(p, 'dep.ab'), dep.replace('42', '43'));
        assert.equal(code(await s.rpc('query/ownership', params)), 'stale_revision');
        const refreshed = await request(1);
        assert.notEqual(refreshed.revision, params.revision);
        assert.equal((await save(refreshed)).diagnostics.length, 1);
        const clean = source.replace('item.n', 'other.n');
        await succeeded(s, 'document/change', { uri: target, version: 2, text: clean });
        assert.equal(code(await s.rpc('query/ownership', refreshed)), 'stale_revision');
        const fixed = await request(2);
        assert.deepEqual(await save(fixed), { ...fixed, phase: 'ownership', checked: true, diagnostics: [] });
        await succeeded(s, 'document/change', { uri: target, version: 3, text: 'fun main: int = noSuchName\n' });
        await skipped(await request(3));
        await succeeded(s, 'document/change', { uri: target, version: 4, text: 'fun divide(n: int): int = 1 / n\nfun main: int = #divide(0)\n' });
        const partial = await request(4);
        assert.deepEqual(await save(partial), { ...partial, phase: "ownership", checked: true, diagnostics: [], skipped: 1 });
        await succeeded(s, 'document/change', { uri: target, version: 5, text: 'fun main: int = 42\n' });
        assert.equal((await save(await request(5))).checked, true);
        await succeeded(s, 'document/change', { uri: target, version: 6, text: 'fun main: int = 42\n' });
        const replay = await request(6);
        if (mode === 'graph-v2') await skipped(replay);
        else assert.equal((await save(replay)).checked, true);
        const dependency = uri(path.join(p, 'dep.ab'));
        const changed = dep.replace('42', '43');
        await succeeded(s, 'document/open', { uri: dependency, version: 1, text: changed });
        await succeeded(s, 'document/change', { uri: target, version: 7, text: source });
        const current = await request(7);
        const other = await save({ ...current, uri: dependency, version: 1 });
        assert.equal(other.diagnostics.length, 1);
        assert.match(other.diagnostics[0].message, /ownership.once-called-again/);
        assert.match(other.diagnostics[0].display.sentence, /`cb` can run only once/);
        assert.equal(other.diagnostics[0].range.start, bytes(changed.slice(0, changed.lastIndexOf('cb()'))));
        assert.equal((await save(current)).diagnostics.length, 1);
        // Even a function the executable prunes is useful to check while writing it.
        const borrow = [
            'resource class Ticket(val value: int)', 'fun unused: int {',
            '    var owner = Shared(Ticket(41))', '    val view = owner.get()',
            '    owner = Shared(Ticket(42))', '    view.value', '}',
            'fun main: int = 0', '',
        ].join('\n');
        const check = async (version, text) => {
            await succeeded(s, 'document/change', { uri: target, version, text });
            const params = await request(version);
            const result = await save(params);
            assert.equal(result.checked, true);
            return result;
        };
        const conflict = await check(8, borrow);
        // Dropping the old owner and storing the new one are two steps at one place: one error.
        assert.equal(conflict.diagnostics.length, 1);
        const first = conflict.diagnostics[0];
        assert.equal(first.code, 'E_BORROW_CONFLICT');
        assert.equal(first.range.start, borrow.indexOf('owner = Shared(Ticket(42))'));
        assert.equal(first.related[0].range.start, borrow.indexOf('val view'));
        const assigned = await check(9, 'fun main: int { var n: int; n }\n');
        assert.equal(assigned.diagnostics[0].code, 'E_DEFINITE_ASSIGNMENT');
        const generic = await check(10, borrow.replace('fun unused', 'fun <T> unused(arg: T)'));
        assert.equal(generic.skipped, 1);
        assert.deepEqual(generic.diagnostics, []);
        const mixed = await check(11, borrow + 'fun later: int = #unused()\n');
        assert.equal(mixed.skipped, 1);
        assert.equal(mixed.diagnostics[0].code, 'E_BORROW_CONFLICT');
        // Put both requests in one write so the edit is already waiting,
        // even on a host where a poll of stdin cannot detect new input.
        const next = { uri: target, version: 12, text: 'fun main: int = 0\n' };
        const atSave = { uri: target, version: 11, revision: mixed.revision };
        const jobs = [
            { schema: 1, id: ++s.id, method: 'query/ownership', params: atSave },
            { schema: 1, id: ++s.id, method: 'document/change', params: next },
        ];
        s.process.stdin.write(jobs.map(j => JSON.stringify(j) + '\n').join(''));
        const aborted = JSON.parse((await s.lines.next()).value);
        assert.equal(aborted.id, jobs[0].id);
        assert.equal(aborted.result.checked, false);
        assert.equal(aborted.result.cancelled, true);
        assert(!('diagnostics' in aborted.result));
        const edit = JSON.parse((await s.lines.next()).value);
        assert.equal(edit.id, jobs[1].id);
        assert.equal(edit.error, undefined);
        assert.equal(code(await s.rpc('query/ownership', jobs[0].params)), 'stale_revision');
        await succeeded(s, 'document/close', { uri: target });
        assert.equal(code(await s.rpc('query/ownership', current)), 'stale_revision');
    } finally { await s.close(); }
}
// An unclosed parameter list takes the next line's names as parameters. A name written twice was found at its second
// place, after the end of the first one's default, and slicing the label ended the service.
async function unclosedParameters(mode) {
    const texts = ['fun f(a b = 8\n    g(b)', 'fun f(var a b = [8]\n    g(b, 1)', 'fun f(a b = 8 g(b)',
        '}\nfun f(a b = 8\n    g(b)\n    g(b)\n}\n'];
    for (const [i, text] of texts.entries()) {
        const p = fixture('unclosed-parameters-' + mode + '-' + i, { 'main.ab': text });
        const s = await start(p, { mode });
        try {
            const target = uri(path.join(p, 'main.ab'));
            await succeeded(s, 'document/open', { uri: target, version: 1, text });
            const snapshot = await s.analyze();
            assert.ok(errors(snapshot).some((item) => /PARAMETER_SEPARATOR/.test(JSON.stringify(item))), text);
            const closed = 'fun f(a: int, b: int = 8): int = a + b\nfun main: int = f(1)\n';
            await succeeded(s, 'document/change', { uri: target, version: 2, text: closed });
            noErrors(await s.analyze());
        } finally { await s.close(); }
    }
}
tests.unclosed_parameters = () => unclosedParameters('graph-v1');
tests.unclosed_parameters_v2 = () => unclosedParameters('graph-v2');
tests.shared_payload_save = () => sharedPayloadOnSave('graph-v1');
tests.ownership_save = () => ownershipOnSave('graph-v1');
tests.ownership_save_v2 = () => ownershipOnSave('graph-v2');

async function ownershipLabels(mode) {
    // A linker name joins owner and member with "_". Neither that separator
    // nor an extension_ prefix proves where an identifier starts or ends.
    const body = '\n    val item = Item(42)\n    val other = move(item)\n    item.n\n';
    const cases = [
        ['Box<i64>.readIt', 'class Box<T> { fun readIt(x: T): int {' + body + '} }', 'Box<int>().readIt(1)'],
        ['Box.readIt', 'class Box { fun <T> readIt(x: T): int {' + body + '} }', 'Box().readIt<int>(1)'],
        ['Box<i64>.runIt.lambda', 'fun take(f: (int) -> int): int = f(1)\n' +
            'class Box<T> { fun runIt(): int = take({ x: int ->' + body + '}) }', 'Box<int>().runIt()'],
        ['My_Box.read_it', 'class My_Box\nfun My_Box.read_it(): int {' + body + '}', 'My_Box().read_it()'],
        // Preserve the recorded overload suffix. A user identifier can end the same way.
        ['Box<i64>.pick__i64', 'class Box<T> {\n fun pick(x: int): int {' + body +
            '}\n fun pick(x: bool): int = 0\n}', 'Box<int>().pick(1)'],
        ['extension_Box_readIt', 'fun extension_Box_readIt(): int {' + body + '}', 'extension_Box_readIt()'],
        ['readIt__i64', 'fun readIt__i64(): int {' + body + '}', 'readIt__i64()'],
    ];
    for (const [i, [label, declaration, call]] of cases.entries()) {
        const source = 'resource class Item(val n: int)\n' + declaration + '\n';
        const alias = i < 5;
        const main = (alias ? 'import "dep.ab" as lib\n' : source) + 'fun main: int = ' + (alias ? 'lib.' : '') + call + '\n';
        const p = fixture('ownership-labels-' + mode + '-' + i, alias ? { 'main.ab': main, 'dep.ab': source } : { 'main.ab': main });
        const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', path.join(p, 'main.ab')], { encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'] });
        assert.equal(cli.status, 1, cli.stderr);
        const s = await start(p, { mode, initialize: false });
        try {
            await succeeded(s, 'initialize', { workspaceRoots: [p], clientName: 'labels', clientVersion: '1',
                analysisMode: mode, ownershipOnSave: true });
            const target = uri(path.join(p, alias ? 'dep.ab' : 'main.ab'));
            await succeeded(s, 'document/open', { uri: target, version: 1, text: alias ? source : main });
            const snapshot = await s.analyze();
            noErrors(snapshot);
            const result = await succeeded(s, 'query/ownership', { uri: target, version: 1, revision: snapshot.revision });
            assert.equal(result.checked, true);
            assert.equal(result.diagnostics.length, 1);
            const [finding] = result.diagnostics;
            assert.equal(finding.code, 'E_OWNERSHIP');
            assert.equal(finding.range.start, bytes(source.slice(0, source.indexOf('item.n'))));
            assert.ok(finding.message.includes('in `' + label + '`,'), finding.message);
            assert.deepEqual(cli.stderr.split('\n').filter(line => line.startsWith('error[')), [finding.message]);
        } finally { await s.close(); }
    }
}
tests.ownership_labels = () => ownershipLabels('graph-v1');
tests.ownership_labels_v2 = () => ownershipLabels('graph-v2');

async function ownershipCounts(mode) {
    // A closure's error belongs to its own IR function. Charging it to
    // the parent too used to exhaust the CLI total before the next body.
    const header = 'resource class R(val n: int)\nfun call(f: (int) -> int): int = f(1)\n';
    const bad = '\n    val a = R(1)\n    val b = move(a)\n    a.n\n';
    const closure = 'call({ x: int ->' + bad + '})';
    const first = 'fun first(): int = ' + closure + '\n';
    const last = 'fun last(): int {' + bad + '}\n';
    const cases = [
        [first + last, 'first() + last()', 2],
        [last + first, 'first() + last()', 2],
        [first + first.replace('first', 'last'), 'first() + last()', 2],
        ['fun first(): int = call({ y: int -> ' + closure + ' })\n' + last, 'first() + last()', 2],
        ['class Box {\n' + first + '}\n' + last, 'Box().first() + last()', 2],
        ['fun first(): int {\n    val result = ' + closure + bad + '}\n' + last, 'first() + last()', 3],
        [first.replace('a.n', 'b.n') + last, 'first() + last()', 1],
    ];
    for (const [i, [declarations, call, count]] of cases.entries()) {
        const text = header + declarations + 'fun main: int = ' + call + '\n';
        const p = fixture('ownership-count-' + mode + '-' + i, { 'main.ab': text });
        const file = path.join(p, 'main.ab');
        const cli = spawnSync(compiler, ['--diagnostic-format=legacy', '--emit-llvm', file], { encoding: 'utf8', stdio: ['ignore', 'ignore', 'pipe'] });
        assert.equal(cli.status, 1, cli.stderr);
        assert.ok(cli.stderr.includes(`, ${count} IR, ${count} total error(s)`), cli.stderr);
        const s = await start(p, { mode, initialize: false });
        try {
            await succeeded(s, 'initialize', { workspaceRoots: [p], clientName: 'counts', clientVersion: '1',
                analysisMode: mode, ownershipOnSave: true });
            await succeeded(s, 'document/open', { uri: uri(file), version: 1, text });
            const snapshot = await s.analyze();
            noErrors(snapshot);
            const result = await succeeded(s, 'query/ownership', { uri: uri(file), version: 1, revision: snapshot.revision });
            assert.equal(result.checked, true);
            assert.equal(result.diagnostics.length, count);
            assert.ok(result.diagnostics.every(d => d.code === 'E_OWNERSHIP'));
            assert.deepEqual(cli.stderr.split('\n').filter(line => line.startsWith('error[')).sort(),
                result.diagnostics.map(d => d.message).sort(), text);
        } finally { await s.close(); }
    }
}
tests.ownership_counts = () => ownershipCounts('graph-v1');
tests.ownership_counts_v2 = () => ownershipCounts('graph-v2');

async function checkBridgeEdit(s, version, text) {
    const params = { uri: uri(path.join(s.project, 'bridge.ab')), version, text };
    await succeeded(s, version === 1 ? 'document/open' : 'document/change', params);
    const warm = await s.analyze();
    const cold = await start(s.project, { mode: s.mode, log: 'cold.stderr' });
    try {
        await succeeded(cold, 'document/open', params);
        sameReply(warm.documents, (await cold.analyze()).documents, 'plain/export flip');
    } finally { await cold.close(); }
    return warm;
}

// An aliased facade passes on the other pick only when it re-exports its
// import. That changes which declarations need prefixes in unchanged files.
async function ordinaryFlip(mode) {
    const plain = 'import "other.ab"\n';
    const p = fixture('ordinary-flip-' + mode, {
        'main.ab': 'import "bridge.ab" as lib\nfun pick(x: int): int = x\nfun main(): int = pick(11)\n',
        'bridge.ab': plain,
        'other.ab': 'fun pick(x: int): int = 0\n'
    });
    const s = await start(p, { mode });
    try {
        noErrors(await s.analyze());
        for (const [version, text] of [[1, 'export ' + plain], [2, plain]]) {
            noErrors(await checkBridgeEdit(s, version, text));
        }
    } finally { await s.close(); }
}
tests.ordinary_shadow_flip = () => ordinaryFlip('graph-v1');
tests.ordinary_shadow_flip_v2 = () => ordinaryFlip('graph-v2');

// The ordinary function is prepared under its module prefix only while
// the template is hidden. Edits and queries always use the source spelling.
async function hiddenTemplate(mode) {
    const source = '// café 👋\nimport "bridge.ab"\nfun pick(x: int, y: int): int = x + y\nfun main(): int = pick(3, 5)\n';
    const plain = 'import "generic.ab"\n';
    const p = fixture('hidden-template-' + mode, {
        'main.ab': source, 'bridge.ab': plain,
        'generic.ab': 'fun <T> pick(x: T): T = x\nfun probe(): int = pick(11)\n'
    });
    const main = path.join(p, 'main.ab');
    const s = await start(p, { mode });
    const spans = [source.indexOf('pick'), source.lastIndexOf('pick')].map(i => {
        const start = bytes(source.slice(0, i));
        return { uri: uri(main), range: { start, end: start + 4 } };
    });
    const clean = value => assert.doesNotMatch(JSON.stringify(value), /__abla_module_/);
    async function check(a) {
        clean(a);
        noErrors(a);
        const at = { uri: uri(main), offset: spans[0].range.start, revision: a.revision };
        const hover = (await s.rpc('query/hover', at)).result;
        clean(hover);
        assert.equal(hover.value.symbol.signature, 'fun pick(x: int, y: int): int');
        const refs = (await s.rpc('query/references', at)).result;
        clean(refs);
        assert.deepEqual(refs.value, spans);
        return refs.value;
    }
    try {
        await check(await s.analyze());
        for (const [version, text] of [[1, 'export ' + plain], [2, plain]]) {
            const warm = await checkBridgeEdit(s, version, text);
            clean(warm);
            if (version === 1) assert.ok(errors(warm).some(([, , message]) => message.includes('generic.overload:pick')));
            else await check(warm);
        }
        // Clients rename by editing the returned references, in reverse byte order.
        const refs = await check(await s.analyze());
        let next = Buffer.from(source);
        for (const { range } of refs.reverse()) {
            next = Buffer.concat([next.subarray(0, range.start), Buffer.from('total'), next.subarray(range.end)]);
        }
        await s.rpc('document/open', { uri: uri(main), version: 1, text: next.toString() });
        const renamed = await s.analyze();
        clean(renamed);
        noErrors(renamed);
        const d = doc(renamed, main);
        assert.equal(d.text, source.replaceAll('pick', 'total'));
        const id = d.symbols.find(symbol => symbol.name === 'total').id;
        assert.deepEqual(occurrence(d, 'total').map(o => o.declarationId), [id, id]);
    } finally { await s.close(); }
}
tests.hidden_template = () => hiddenTemplate('graph-v1');
tests.hidden_template_v2 = () => hiddenTemplate('graph-v2');


// Recovery advances the parser, but keeps the original editor identity, even
// where the command line points to the prefix or reports a missing ']'.
async function portRecovery() {
    const prefix = '// café\nfun main {\n    val a = [1]\n    ';
    const wrap = body => prefix + body + '\n}\n';
    const good = wrap('val b = a[0]');
    const p = fixture('port-recovery', { 'main.ab': good });
    const main = path.join(p, 'main.ab');
    // No imports here. Keep the repeated cold starts independent of the installed prelude.
    const library = fixture('port-recovery-lib', {});
    const options = { mode: 'graph-v2', env: { ...process.env, ABLA_STDLIB: library } };
    const s = await start(p, options);
    let version = 0;
    let previous = await s.analyze();
    async function check(text) {
        const params = { text, uri: uri(main), version: ++version };
        await succeeded(s, version === 1 ? 'document/open' : 'document/change', params);
        const delta = await succeeded(s, 'analyze', { since: previous.revision });
        assert.equal(delta.since, previous.revision);
        assert.equal(delta.full, false);
        previous = await s.analyze();
        const ds = doc(previous, main).diagnostics;
        sameReply(doc(delta, main).diagnostics, ds, 'delta');
        const cold = await start(p, { ...options, log: 'cold.log' });
        try {
            await succeeded(cold, 'document/open', params);
            sameReply(doc(await cold.analyze(), main).diagnostics, ds, 'cold');
        } finally { await cold.close(); }
        return ds;
    }
    try {
        const boxSource = 'class Box(val count: int)\nfun Box.doubleCount(): int = this.count * 2\n' +
            'fun main { val b = Box(1)\n    ';
        for (const [wrong, right, suffix] of [['doubleCont', 'doubleCount', '()'], ['cont', 'count', '']]) {
            const input = boxSource + 'b.' + wrong + suffix + '\n}\n';
            const ds = await check(input);
            assert.equal(ds.length, 1, JSON.stringify(ds));
            const start = input.lastIndexOf(wrong);
            assert.deepEqual(ds[0].range, {start, end: start + wrong.length}, wrong);
            assert.deepEqual(ds[0].fixes[0].edits, [{ range: ds[0].range, newText: right }]);
            assert.deepEqual(await check(input.replace(wrong, right)), []);
        }
        for (const [member, suffix, replacement] of [['count', '()', ''], ['doubleCount', '', '()']]) {
            const input = boxSource + 'b.' + member + suffix + '\n}\n';
            const [d] = await check(input);
            const start = input.lastIndexOf(member) + member.length;
            const end = start + suffix.length;
            assert.deepEqual(d.fixes?.[0]?.edits, [{ range: {start, end}, newText: replacement }], JSON.stringify(d));
            assert.deepEqual(await check(input.slice(0, start) + replacement + input.slice(end)), []);
        }
        for (const args of ['(1)', '(/* keep */)']) {
            const [d] = await check(boxSource + 'b.count' + args + '\n}\n');
            assert.equal(d.fixes, undefined);
        }
        // A failed binding has one cause, but a bad argument or index still matters.
        for (const use of ['x(0)', 'x[0]', 'x[0] = 1', 'x[0][1]', 'x()[0]', 'x(other)', 'x[other]']) {
            const input = wrap('var x = missing\n    ' + use);
            const errors = (await check(input)).filter(d => d.code.startsWith('E_'));
            const names = use.includes('other') ? ['missing', 'other'] : ['missing'];
            assert.deepEqual(errors.map(d => d.message.split('@')[0]),
                names.map(name => 'error[E_SEMANTIC]: identifier:' + name), use);
        }
        for (const use of ['x(0)', 'x[0] = 1', 'x[0]()']) {
            const ds = await check(wrap('var x = missing + 1\n    ' + use));
            assert.deepEqual(ds.map(d => d.message.split('@')[0]), ['error[E_SEMANTIC]: identifier:missing'], use);
        }
        const shadow = await check(wrap('val x = missing\n    if (true) { val x = 1\n        x[0] }'));
        assert.ok(shadow.some(d => d.message.includes('index.receiver:i64')), JSON.stringify(shadow));
        const typo = await check(wrap('val total = 1\n    val b = totl'));
        assert.ok(typo.some(d => d.fixes?.length));
        for (const [body, at, code, sentence] of [
            ['val b = f"hi"', '"', 'STATEMENT_SEPARATOR', /prefix/],
            ['print(f"hi")', '"', 'ARGUMENT_SEPARATOR', /prefix/],
            ['val b = [f"hi"]', '"', 'ARRAY_SEPARATOR', /prefix/],
            ['val b = "${a:<12}"', ':', 'EXPECTED_TOKEN', /format specifier/],
            ['val b = [x for x in a]', 'for', 'ARRAY_SEPARATOR', /comprehension/],
            ['if (1 in a) {}', 'in', 'EXPECTED_TOKEN', /membership/],
            ['if (a is not None) {}', 'None', 'EXPECTED_TOKEN', /!= null/],
            ['val b = a[1:3]', ':', 'EXPECTED_TOKEN', /slice/],
            ['val b = a[:1]', ':', 'EXPRESSION', /slice/],
        ]) {
            const ds = await check(wrap(body));
            assert.equal(ds.length, 1, body);
            const start = bytes(prefix + body.slice(0, body.indexOf(at)));
            assert.equal(ds[0].code, 'E_PARSE_' + code);
            assert.deepEqual(ds[0].range, { start, end: start + bytes(at) });
            assert.match(ds[0].display?.sentence ?? '', sentence);
            if (at !== 'None') assert.ok(ds[0].display.help.length, body);
            assert.equal(ds[0].fixes, undefined);
            assert.deepEqual(await check(good), []);
        }
        const named = wrap('take(x = a[:1], y = )');
        const args = await check(named);
        assert.deepEqual(args.map(d => d.range.start), [bytes(named.split(':')[0]), bytes(named.split(')')[0])]);
        assert.match(args[0].display.sentence, /slice/);
        assert.equal(args[0].fixes, undefined);
        assert.doesNotMatch(args[1].display?.sentence ?? '', /slice/);
        const later = wrap('val b = a[:1]\n    val c = ');
        const ds = await check(later);
        assert.deepEqual(ds.map(d => d.range.start), [bytes(later.split(':')[0]), bytes(later.split('}')[0])]);
        assert.equal(ds[1].code, 'E_PARSE_EXPRESSION');
        for (const body of ['take(box.)', 'a[box.]', 'box. * 60', 'box. + 2', 'box?. * 60']) {
            const box = body.includes('?.') ? 'val box: Box? = Box(1)' : 'val box = Box(1)';
            const text = 'class Box(val count: int)\nfun main {\n    ' + box + '\n    val a = [1]\n    ' + body + '\n}\n';
            const errors = (await check(text)).filter(d => d.code.startsWith('E_PARSE_'));
            const offset = bytes(text.slice(0, text.lastIndexOf('.') + 1));
            const start = offset + (body.includes(' ') ? 1 : 0);
            assert.deepEqual(errors.map(d => [d.code, d.range]), [
                ['E_PARSE_EXPECTED_TOKEN', { start, end: start + 1 }],
            ]);
            const answer = await succeeded(s, 'query/members', { uri: uri(main), offset, revision: previous.revision });
            assert.ok(answer?.items.some(item => item.name === 'count'), body);
        }
    } finally { await s.close(); }
}
tests.port_recovery = portRecovery;

async function badAlias(name, files, expected, span) {
    const p = fixture(name, files);
    const file = path.join(p, 'main.ab');
    const text = files['main.ab'];
    const begin = bytes(text.slice(0, text.indexOf(span)));
    for (const mode of ['graph-v1', 'graph-v2']) {
        const s = await start(p, {mode});
        try {
            const snapshot = await s.analyze();
            assert.equal(snapshot.complete, false);
            const diagnostics = doc(snapshot, file).diagnostics;
            assert.deepEqual(diagnostics.map(d => d.code), [expected]);
            assert.deepEqual(diagnostics[0].range, {start: begin, end: begin + bytes(span)});
        } finally { await s.close(); }
    }
}
tests.invalid_import_alias = () => badAlias('invalid-alias', {
    'main.ab': '// 🍋\nimport "dep.ab" as 9dep\nfun main {}',
    'dep.ab': 'fun f = 1',
}, 'E_IMPORT_ALIAS_INVALID', 'import "dep.ab" as 9dep');

tests.ambiguous_import_alias = () => badAlias('ambiguous-alias', {
    'main.ab': '// 🍋\nimport "facade.ab" as c\nfun main: int = c.shared()',
    'facade.ab': 'export import "left.ab"\nexport import "right.ab"',
    'left.ab': 'fun shared(): int = 1',
    'right.ab': 'fun shared(): int = 2',
}, 'E_IMPORT_ALIAS_MEMBER_AMBIGUOUS', 'c.shared');

async function finalCallNavigation(mode) {
    const dep = 'class Grid { fun dark(x: int): bool = x == 0 }\nclass Other { fun dark(x: int): int = x }\n';
    const base = 'import "dep.ab"\nimport "abla/io"\nfun main {\n    val r = Grid()\n    println("${r.dark(1)}")\n    println(\n}\n';
    const p = fixture('final-call-' + mode, { 'main.ab': base, 'dep.ab': dep });
    const target = uri(path.join(p, 'main.ab'));
    const s = await start(p, { mode });
    let version = 0;
    const change = text => succeeded(s, version ? 'document/change' : 'document/open', { uri: target, version: ++version, text });
    async function check(text) {
        await change(text);
        const before = await s.analyze();
        assert.equal(before.complete, false);
        const clean = await start(p, { mode, log: 'clean.log' });
        try {
            await succeeded(clean, 'document/open', { uri: target, version: 1, text: text.replace('println(\n}', '        \n}') });
            const full = await clean.analyze();
            assert.equal(full.complete, true, JSON.stringify(errors(full)));
            const at = { uri: target, offset: bytes(text.slice(0, text.indexOf('dark('))) };
            for (const method of ['query/definition', 'query/hover']) {
                const expected = await succeeded(clean, method, at);
                assert.ok(expected.value);
                const actual = await succeeded(s, method, { ...at, revision: before.revision });
                assert.equal(actual.complete, false);
                sameReply(actual.value, expected.value);
            }
            assert.equal((await succeeded(s, 'query/definition', { uri: target, offset: text.lastIndexOf('println(') })).value, null);
            assert.deepEqual((await succeeded(s, 'query/references', at)).value, []);
            sameReply(await s.analyze(), before);
            const validation = await succeeded(s, 'refactor/validate', { baseRevision: before.revision,
                edits: [{ uri: target, start: at.offset, end: at.offset + 4, newText: 'isDark' }] });
            assert.equal(validation.valid, false);
            assert.match(validation.reason, /incomplete/);
        } finally { await clean.close(); }
    }
    try {
        await check(base);
        if (mode === 'graph-v1') return;
        await check(base.replace('fun main {', 'fun main { render() }\nfun render(): void {').replace('val r', '// café\n    val r'));
        const entry = path.join(p, 'dep.ab');
        const clean = base.replace('println(\n}', 'println(2)\n}');
        await change(clean);
        assert.equal((await s.analyze()).complete, true);
        await check(base.replace('Grid()', 'Other()'));
        await check(base.replace('"dep.ab"', '"dep.ab" as alias').replace('Grid()', 'alias.Grid()'));
        await check(base.replace('    println("', '    if (true) {\n        val r = Other()\n        println("')
            .replace('    println(\n}', '    }\n    println(\n}'));
        const revision = (await s.analyze()).revision;
        fs.writeFileSync(entry, dep.replace('class Grid {', 'class Grid { fun dark(x: string): int = x.size\n'));
        assert.equal(code(await s.rpc('query/hover', { uri: target, revision, offset: 1 })), 'stale_revision');
        await check(base.replace('dark(1)', 'dark("hello")'));
        const repaired = base.replace('println(\n}', 'println(1)\n}');
        await change(repaired);
        const ok = await s.analyze();
        assert.equal(ok.complete, true);
        assert.ok((await succeeded(s, 'query/definition', { uri: target, offset: repaired.indexOf('dark') })).value);
        for (const broken of [
            base.replace('println(\n}', 'println(2,\n}'),
            base.replace('println(\n}', 'val n = println(\n}'),
            base.replace('Grid()', 'Absent()'),
            base.replace('Grid()', 'Grid('),
            base.replace('fun main', 'fun ct: int = 1\nfun main').replace('    val r', '    val n = #ct()\n    val r'),
        ]) {
            await change(broken);
            assert.equal((await s.analyze()).complete, false);
            const query = await succeeded(s, 'query/definition', { uri: target, offset: broken.indexOf('dark') });
            assert.equal(query.value, null, broken);
        }
    } finally { await s.close(); }
}
tests.final_call = () => finalCallNavigation('graph-v1');
tests.final_call_v2 = () => finalCallNavigation('graph-v2');

// Both sessions start with the same broken overlay. Only the first gets to
// finish its probe. Use its definition as the control, not a timing bound.
async function finalCallState(mode) {
    const source = 'import "dep.ab"\nfun main {\n    val r = Grid()\n    val b = r.dark()\n    val c = label()\n    print(\n}\n';
    const dep = 'class Grid { fun dark(): bool = true }\nfun label() = "value"\n';
    const p = fixture('final-call-state-' + mode, { 'main.ab': source, 'dep.ab': dep });
    const main = path.join(p, 'main.ab'), file = path.join(p, 'dep.ab');
    const target = uri(main);
    const options = { mode, unusedImports: true };
    const env = { ...process.env, ABLA_ANALYSIS_ALLOCATION_TRACE: '1', ABLA_ANALYSIS_CHECK: '1' };
    const params = { uri: target, offset: source.indexOf('r.dark') + 2 };
    const edit = { uri: target, version: 2, text: source.replace('val b', 'val changed') };
    const dependency = { uri: uri(file), version: 1, text: dep.replace('"value"', '42') };
    for (const cancel of [false, true]) {
        const s = await start(p, { ...options, env });
        async function compare(overlay, changed = false) {
            const actual = await s.analyze();
            const fresh = await start(p, { ...options, log: 'fresh.stderr' });
            try {
                await succeeded(fresh, 'document/open', overlay);
                if (changed) await succeeded(fresh, 'document/open', dependency);
                const expected = await fresh.analyze();
                sameReply(doc(actual, file).symbols, doc(expected, file).symbols);
                sameReply(doc(actual, main).symbols, doc(expected, main).symbols);
                const at = { uri: target, offset: overlay.text.indexOf('label()') };
                const hover = await succeeded(s, 'query/hover', at);
                sameReply(hover.value, (await succeeded(fresh, 'query/hover', at)).value);
                assert.equal(actual.complete, expected.complete);
                if (actual.complete) assert.equal(hover.value.type, 'int');
                assert.ok(traced(s, 'abla-analysis-check ok revision ' + actual.revision + ' '));
            } finally { await fresh.close(); }
        }
        try {
            const initial = { uri: target, version: 1, text: source };
            await succeeded(s, 'document/open', initial);
            const before = await s.analyze();
            assert.equal(before.complete, false);
            const probe = s.rpc('query/definition', { ...params, revision: before.revision });
            if (cancel) {
                while (!traced(s, 'abla-analysis-allocation navigation probe ')) {
                    await Promise.race([probe.then(() => assert.fail('probe ended before cancellation')),
                        new Promise(resolve => setTimeout(resolve, 2))]);
                }
                const id = s.id + 1;
                s.process.stdin.write(JSON.stringify({ schema: 1, id, method: 'document/change', params: edit }) + '\n');
                assert.equal((await probe).result.value, null);
                const reply = JSON.parse((await s.lines.next()).value);
                s.id = id;
                assert.equal(reply.id, id);
                assert.equal(reply.error, undefined);
            } else {
                assert.equal((await probe).result.value.name, 'dark');
                await compare(initial);
                await succeeded(s, 'document/change', edit);
            }
            assert.equal(code(await s.rpc('query/definition', { ...params, revision: before.revision })), 'stale_revision');
            await compare(edit);
            await succeeded(s, 'document/open', dependency);
            await compare(edit, true);
            const repair = { uri: target, version: 3, text: edit.text.replace('print(\n}', 'r.dark()\n}') };
            await succeeded(s, 'document/change', repair);
            await compare(repair, true);
            assert.equal((await s.analyze()).complete, true);
        } finally { await s.close(); }
    }
}
tests.final_call_cancel = () => finalCallState('graph-v1');
tests.final_call_cancel_v2 = () => finalCallState('graph-v2');
// The prefix for project/lib.ab is 44 bytes. Line the functions up so a
// rewritten binder and a different original binder have the very same id.
async function aliasOffsets(mode) {
    const lib = ['a', 'b', 'c'].map(name =>
        `fun ${name}(word: int): int { val n = word; n }`.padEnd(43) + '\n').join('');
    const p = fixture(`alias-offsets-${mode}`, {
        'lib.ab': lib,
        'other.ab': 'import "lib.ab" as zz\n',
        'main.ab': 'import "other.ab"\nimport "lib.ab"\nfun main: int = a(1) + b(2) + c(3)\n',
    });
    const s = await start(p, { mode });
    try {
        const answer = await s.analyze();
        noErrors(answer);
        const d = doc(answer, path.join(p, 'lib.ab'));
        for (const name of ['n', 'word']) {
            const found = occurrence(d, name);
            assert.equal(found.length, 6);
            const ids = d.symbols.filter(symbol => symbol.name === name).map(symbol => symbol.id);
            assert.equal(new Set(ids).size, 3);
            assert.deepEqual(found.map(value => value.declarationId), ids.flatMap(id => [id, id]));
        }
    } finally { await s.close(); }
}
tests.alias_offsets = () => aliasOffsets('graph-v1');
tests.alias_offsets_v2 = () => aliasOffsets('graph-v2');
// The matching parameters have the same range in different files. Each parameter's
// range also equals its selection range. Changing the first file must leave the
// second symbol and the published snapshot intact.
tests.shared_symbol_ranges = async () => {
    const left = 'fun first(x: int): int {\n    42\n}\nfun answer: int {\n    42\n}\n';
    const right = left.replace('first', 'other').replace('answer', 'second');
    const main = 'import "left.ab"\nimport "right.ab"\nfun main: int = answer() + second()\n';
    const p = fixture('shared-symbol-ranges', { 'main.ab': main, 'left.ab': left, 'right.ab': right });
    const file = path.join(p, 'left.ab');
    const peer = path.join(p, 'right.ab');
    const env = { ...process.env, ABLA_ANALYSIS_INCREMENTAL_TRACE: '1' };
    delete env.ABLA_ANALYSIS_INCREMENTAL_TYPING;
    const s = await start(p, { mode: 'graph-v2', env });
    const parameter = (snapshot, filePath) => doc(snapshot, filePath).symbols.find(x => x.kind === 'parameter');
    try {
        const original = await s.analyze();
        noErrors(original);
        const other = parameter(original, peer);
        assert.deepEqual(parameter(original, file).range, other.range);
        assert.deepEqual(other.range, other.selectionRange);
        const startOffset = left.indexOf('x:');
        const edits = [{ uri: uri(file), start: startOffset, end: startOffset + 1, newText: 'renamed' }];
        const rename = (await s.rpc('refactor/validate', {
            baseRevision: original.revision, edits, invariants: ['no-new-errors']
        })).result;
        assert.equal(rename.valid, true, rename.reason);
        assert.equal(parameter(rename.snapshot, file).name, 'renamed');
        assert.deepEqual(parameter(rename.snapshot, peer), other);
        assert.deepEqual(parameter(await s.analyze(), file), parameter(original, file));
        await succeeded(s, 'document/open', { uri: uri(file), version: 1, text: left.replace('42', '43') });
        const replay = await s.analyze();
        assert.match(fs.readFileSync(s.log, 'utf8'), /replayed a type-inert/);
        assert.deepEqual(parameter(replay, peer), other);
        await succeeded(s, 'document/change', { uri: uri(file), version: 2, text: left.replace(': int {\n    42\n}', ' = x > 0') });
        const inferred = await s.analyze();
        noErrors(inferred);
        assert.equal(doc(inferred, file).symbols.find(x => x.name === 'first').detail, 'fun bool');
        assert.deepEqual(doc(inferred, peer).symbols, doc(original, peer).symbols);
    } finally { await s.close(); }
};

// The editor generates no code: whatever a program starts, its runtime comes with the short forms of the files that only
// threads use (src/frontend.ab), and an opened full one is still checked, as a file outside the program.
async function runtimeForms(mode) {
    const p = fixture('runtime-forms-' + mode, { 'main.ab': 'fun work(n: int): int = n + 1\nfun main: int {\n    val job = thread { work(1) }\n    await job\n}\n' });
    const s = await start(p, { mode });
    try {
        const answer = await s.analyze();
        noErrors(answer);
        const loaded = answer.documents.map(document => document.uri.split('/abla/runtime/platform/')[1]).filter(Boolean);
        for (const name of ['thread-blocks', 'waits', 'region-scan', 'background']) {
            assert.ok(loaded.includes(name + '-idle.ab') && !loaded.includes(name + '.ab'), loaded.join(' '));
        }
        const full = answer.documents.find(document => document.uri.endsWith('/platform/host.ab')).uri.replace('host.ab', 'waits.ab');
        await succeeded(s, 'document/open', { uri: full, version: 1, text: fs.readFileSync(fileURLToPath(full), 'utf8') });
        await s.analyze();
        // (Typed on its own once the editor is idle.)
        const opened = await s.analyze();
        noErrors(opened);
        assert.ok(opened.documents.find(document => document.uri === full)?.symbols.length > 10);
    } finally { await s.close(); }
}
tests.runtime_forms = () => runtimeForms('graph-v1');
tests.runtime_forms_v2 = () => runtimeForms('graph-v2');


const filter = process.env.ANALYSIS_TEST_FILTER ? process.env.ANALYSIS_TEST_FILTER.split(',') : null;
// ANALYSIS_TEST_SHARD=i/n (tools/test-analysis-graph.sh COMPILER i/n): the i-th of n parts that take about the same time. The tests go, longest first, to
// the part with the least to do so far, by case-times.tsv; a test it doesn't list counts as 3 s, so each test is in exactly one part and a new one
// lands in one of them without anyone listing it. ANALYSIS_TEST_LIST=1 prints the names of the part instead of running it.
const shard = process.env.ANALYSIS_TEST_SHARD ? process.env.ANALYSIS_TEST_SHARD.split('/').map(Number) : null;
if (shard && !(shard.length === 2 && shard[0] >= 1 && shard[1] >= 1 && shard[0] <= shard[1])) throw new Error('ANALYSIS_TEST_SHARD is i/n');
const chosen = new Set(Object.keys(tests));
if (shard) {
    const times = new Map(fs.readFileSync(new URL('case-times.tsv', import.meta.url), 'utf8').split('\n').filter(line => line && !line.startsWith('#'))
        .map(line => line.split('\t')).map(([name, seconds]) => [name, Number(seconds)]));
    for (const [name, seconds] of times) if (!(name in tests) && name !== 'quiet' || !(seconds > 0)) throw new Error(`case-times.tsv: ${name} is no test, or has no time`);
    const cost = (name) => times.get(name) ?? 3;
    const load = Array(shard[1]).fill(0);
    load[0] = times.get('quiet') ?? 0;
    for (const name of Object.keys(tests).sort((a, b) => cost(b) - cost(a))) {
        const lightest = load.indexOf(Math.min(...load));
        load[lightest] += cost(name);
        if (lightest !== shard[0] - 1) chosen.delete(name);
    }
}
for (const [name, test] of Object.entries(tests)) {
    if (!chosen.has(name) || filter && !filter.includes(name)) continue;
    if (process.env.ANALYSIS_TEST_LIST) { console.log(name); continue; }
    const started = performance.now();
    await test();
    console.log('ok', name, ((performance.now() - started) / 1000).toFixed(1), 's');
}
if (!process.env.ANALYSIS_TEST_LIST) console.log('analysis graph: protocol fixtures passed');
