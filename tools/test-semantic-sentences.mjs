// Source ratchet, independent of the compiler being tested. A sentence must
// immediately precede fail on the same path. Count indirect and conditional
// renderers conservatively too: the list is a ceiling, not a bug count.
import {readFileSync, readdirSync} from 'node:fs';
import {execFileSync} from 'node:child_process';
import {strict as assert} from 'node:assert';
import {fileURLToPath} from 'node:url';

process.chdir(fileURLToPath(new URL('../', import.meta.url)));
const list = 'tools/semantic-sentence-debt.txt';
// Exact keys only. A matching prefix does not cover a new subcode.
const renderer = readFileSync('src/diagnostic_positions.ab', 'utf8');
const records = renderer.match(/private fun bootstrapRecordText\([^]*?\n\}/)?.[0] ?? '';
const explained = new Set(renderer.includes('bootstrapRecordSentence(line, bootstrapCliSentence(lines, at, ') &&
    renderer.includes('val text = bootstrapRecordText(parts)') ?
    Array.from(records.matchAll(/^        "([\w.-]+)" -> "[^"]+/gm), m => m[1]) : []);
function inventory(source) {
    const sites = [];
    // Some families set the sentence once inside BootstrapAnalyzer.fail.
    const handler = source.slice(source.indexOf('fun fail(code: string)'), source.indexOf('val sentence = this.nextSentence'));
    const central = new Set(Array.from(handler.matchAll(/code\.startsWith\("([\w.-]+):"\)\)\s*this\.headline\("/g), m => m[1]));
    // Others write their whole message there, chosen by the exact code.
    const written = new Set(Array.from(source.slice(source.indexOf('fun fail(code: string)')).split('\n    }\n')[0]
        .matchAll(/code == "([\w.-]+)"\) (?:"[A-Z]|\{\s*this\.diagnostics = this\.diagnostics \+\s*"error\[\w+\]: [A-Z])/g), m => m[1]));
    const ownership = new Set();
    if (handler.includes('val text = bootstrapOwnershipSentence(code, this)') &&
        handler.includes('if (text != "") this.headline(text)')) {
        const body = source.match(/private fun bootstrapOwnershipSentence\(code: string, analyzer: BootstrapAnalyzer\): string \{([\s\S]*?)\n\}/)?.[1] ?? '';
        for (const m of body.matchAll(/^        "(ownership\.[\w-]+)" -> (?:if .*\n +)?"[^"]+/gm)) ownership.add(m[1]);
    }
    let indent, previousIndent;
    let owner = '', previous = '', statement = '';
    // One entry per site, including repeated uses of one code in a function.
    for (const raw of source.split('\n')) {
        const line = raw.trim();
        if (!line || line.startsWith('//')) continue;
        const fn = line.match(/^(?:private )?fun\s+(\w+)\s*\(/);
        if (fn) owner = fn[1];
        if (statement) statement += ' ' + line;
        else {
            indent = raw.length - raw.trimStart().length;
            statement = line;
        }
        if (/[,(]$/.test(line) && !line.includes('//')) continue;
        for (const match of statement.matchAll(/\b(fail|failAtOffset|failScalarExpression)\s*\(\s*"([^":@]+)/g)) {
            const code = match[2];
            if (!/^[\w.${}-]*\.[\w.${}-]+$/.test(code)) continue;
            if (ownership.has(code) || explained.has(code) || written.has(code)) continue;
            if (central.has(code) && statement[match.index + match[0].length] === ":") continue;
            const receiver = statement.slice(0, match.index);
            if (indent === previousIndent && /^\w+\.$/.test(receiver) && previous.startsWith(receiver) &&
                /^(headline|\w+Sentence)\(.*\)$/.test(previous.slice(receiver.length))) continue;
            sites.push(owner + ' ' + code);
        }
        previousIndent = indent;
        previous = statement;
        statement = '';
    }
    return sites.sort();
}
const probe = 'fun check() {\n    this.fail("new.mistake:$name")';
assert.deepEqual(inventory(probe), ['check new.mistake']);
assert.deepEqual(inventory(probe.replace('this.fail', 'this.headline("Explain.")\n    this.fail')), []);
assert.deepEqual(inventory(probe.replace('this.fail', 'if (other) this.headline("Explain.")\n    this.fail')), ['check new.mistake']);

const sites = readdirSync('src', {recursive: true}).filter(name => name.endsWith('.ab')).flatMap(name =>
    inventory(readFileSync('src/' + name, 'utf8')).map(row => name + ' ' + row)).sort();
function rows(text, explain = false) {
    return text.split(/\n/).filter(Boolean).map(line => {
        if (explain) assert.match(line, / # (already covered|parser-only|unreachable): .+$/, line);
        return line.split(" # ")[0];
    });
}
function subset(left, right, reason) {
    const available = new Map();
    for (const row of right) available.set(row, (available.get(row) ?? 0) + 1);
    for (const row of left) {
        if (available.get(row)) available.set(row, available.get(row) - 1);
        else {
            console.error(reason + ': ' + row);
            process.exitCode = 1;
        }
    }
}
const exceptions = rows(readFileSync(list, 'utf8'), true);
subset(sites, exceptions, 'Explain this failure with a headline before fail');
subset(exceptions, sites, 'Remove stale entry from ' + list);
function git(...args) { return execFileSync('git', args, {encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore']}).trim(); }
let base = process.env.ABLA_PARITY_BASE;
if (!base) {
    try { base = git('merge-base', 'HEAD', 'origin/master'); } catch { /* source archive */ }
}
if (base && git('ls-tree', '--name-only', base, '--', list)) {
    subset(exceptions, rows(git('show', base + ':' + list)), list + ' must only shrink');
    console.log('Compared semantic sentence exceptions with ' + base);
}
if (!process.exitCode) console.log('Semantic sentences checked, ' + sites.length + ' exceptions');
