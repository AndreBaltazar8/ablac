#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
cd "$root"
export ABLA_SYSROOT="$root"
cases="$root/tests/cases/subparser-raw-isolation"
out="$root/build/subparser-raw-isolation"
mkdir -p "$out"

"$compiler" build "$cases/valid.ab" --fast -o "$out/valid"
"$out/valid"
"$compiler" build "$cases/valid.ab" --fast -o "$out/valid"
"$out/valid"

for case in local preview-local transitive/main tag-next-line cycle/main \
    names/long-first names/short-first names/local names/helper names/sql \
    names/alias-direct-main names/alias-through-main names/alias-named-main names/alias-user-main; do
    output="$out/${case//\//-}"
    "$compiler" build "$cases/$case.ab" --fast -o "$output"
    "$output"
done

# A boundary's lookups go through an index of the declarations: it must have the ones of files collected after the provider registered.
for case in valid local preview-local transitive/main cycle/main names/long-first names/short-first names/local names/helper names/sql \
    names/alias-direct-main names/alias-through-main names/alias-named-main names/alias-user-main; do
    log="$out/index-${case//\//-}.log"
    ABLA_EVAL_INDEX_CHECK=1 "$compiler" build "$cases/$case.ab" --fast --no-cache -o "$out/indexed" >"$log" 2>&1 || { cat "$log" >&2; exit 1; }
    if grep -F 'eval.index-check' "$log" >&2; then
        echo "raw isolation: the index of $case.ab's declarations is out of date" >&2
        exit 1
    fi
done

# (Preparing a provider's files for an alias costs a few percent of a small program's build, so only those that need it are.)
"$compiler" build "$cases/uses-alias.ab" --fast -o "$out/uses-alias" >"$out/uses-alias.log" 2>&1 || { cat "$out/uses-alias.log" >&2; exit 1; }
"$out/uses-alias" >"$out/uses-alias.txt" || { cat "$out/uses-alias.txt" >&2; exit 1; }
[[ $(grep -c '^ok: ' "$out/uses-alias.txt") == 5 ]]

check_failure() {
    local case=$1 expected=$2 log="$out/$1.log"
    if "$compiler" --diagnostic-format=legacy build "$cases/$case.ab" --fast -o "$out/$case" >"$log" 2>&1; then
        echo "raw isolation: $case compiled" >&2
        return 1
    fi
    local errors
    errors=$(grep '^error\[' "$log" || true)
    if [[ $errors != "$expected" ]]; then
        cat "$log" >&2
        return 1
    fi
    grep -qF "source[extension-expression]:$cases/$case.ab:" "$log"
}
check_failure malformed 'error[E_SUBPARSER_FAILURE]: invalid raw test literal'
check_failure unterminated 'error[E_SUBPARSER_FAILURE]: unterminated raw test literal'
sema_arity=$'\nerror[E_SEMANTIC]: function.arity:parserExpect'
for tier in interp bridge; do
    ABLA_COMPILE_EVAL=$tier check_failure arity-missing \
        'error[E_EVAL_INTRINSIC_ARITY]: parserExpect expects 2 arguments, got 1'"$sema_arity"
    ABLA_COMPILE_EVAL=$tier check_failure arity-extra \
        'error[E_EVAL_INTRINSIC_ARITY]: parserExpect expects 2 arguments, got 3'"$sema_arity"
    ABLA_COMPILE_EVAL=$tier check_failure arity-syntax \
        'error[E_EVAL_INTRINSIC_ARITY]: syntaxBinary expects 3 arguments, got 2'$'\nerror[E_SEMANTIC]: function.arity:syntaxBinary'
done
echo 'raw isolation: opaque text, local and transitive discovery, nested holes, and bounded recovery'

stdlib="$out/stdlib"
mkdir -p "$stdlib/abla/raw-isolation-test"
for entry in "$root"/stdlib/*; do
    [[ ${entry##*/} == abla ]] || ln -sfn "$entry" "$stdlib/${entry##*/}"
done
for entry in "$root"/stdlib/abla/*; do
    ln -sfn "$entry" "$stdlib/abla/${entry##*/}"
done
cp "$cases/provider.ab" "$stdlib/abla/raw-isolation-test/entry.ab"

ABLA_STDLIB="$stdlib" node --input-type=module - "$compiler" "$cases" <<'JS'
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { pathToFileURL } from 'node:url';

const [compiler, root] = process.argv.slice(2);
const uri = pathToFileURL(path.join(root, 'valid.ab')).href;
const standard = fs.readFileSync(path.join(root, 'valid.ab'), 'utf8')
    .replace('import "provider.ab"', 'import "abla/raw-isolation-test"');
const opaque = 'import "provider.ab"\nfun main(): int { val value = $rawTest {plain}; 0 }\n';
const projection = { fields: ['diagnostics', 'symbols'] };
const requests = [
    ['initialize', { workspaceRoots: [root], analysisMode: 'graph-v2' }],
    ['document/open', { uri, version: 1, text: standard }],
    ['analyze', projection],
    ['document/change', { uri, version: 2, text: standard.replace('tailAnswer() ==', 'tailAnswer() + 0 ==') }],
    ['analyze', projection],
    ['document/change', { uri, version: 3, text: opaque }],
    ['analyze', projection],
    ['shutdown', {}],
];
const input = requests.map(([method, params], index) =>
    JSON.stringify({ schema: 1, id: index + 1, method, params })).join('\n') + '\n';
const analysis = spawnSync(compiler, ['analyze', '--stdio'], {
    input, encoding: 'utf8', maxBuffer: 32 * 1024 * 1024,
});
assert.ifError(analysis.error);
assert.equal(analysis.status, 0, analysis.stderr || analysis.signal);
const responses = analysis.stdout.trim().split('\n').map(JSON.parse);
const document = id => {
    const response = responses.find(row => row.id === id);
    assert.ok(response?.result, JSON.stringify(response));
    const doc = response.result.documents.find(entry => entry.uri === uri);
    assert.ok(doc, JSON.stringify(response.result.documents.map(entry => entry.uri)));
    return doc;
};
for (const id of [3, 5]) {
    const doc = document(id);
    assert.deepEqual(doc.diagnostics, []);
    assert.ok(doc.symbols.some(symbol => symbol.name === 'main'));
}
const denied = document(7).diagnostics;
assert.equal(denied.length, 1, JSON.stringify(denied));
assert.equal(denied[0].code, 'W_SUBPARSER_NOT_EXPANDED');
JS
for tier in interp bridge; do
    ABLA_COMPILE_EVAL=$tier check_failure arity-missing \
        'error[E_EVAL_INTRINSIC_ARITY]: parserExpect expects 2 arguments, got 1'"$sema_arity"
    ABLA_COMPILE_EVAL=$tier check_failure arity-extra \
        'error[E_EVAL_INTRINSIC_ARITY]: parserExpect expects 2 arguments, got 3'"$sema_arity"
done
echo 'raw isolation: trusted editor expansion, overlay edit, and opaque local provider'

# A local token provider is not evaluated by the editor. Its next-line tag
# still belongs to the opaque invocation, so unrelated declarations parse.
node --input-type=module - "$compiler" "$cases" <<'JS'
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { pathToFileURL } from 'node:url';

const [compiler, root] = process.argv.slice(2);
const file = path.join(root, 'tag-next-line.ab');
const uri = pathToFileURL(file).href;
const text = fs.readFileSync(file, 'utf8');
const projection = { fields: ['diagnostics', 'symbols'] };
const requests = [
    ['initialize', { workspaceRoots: [root], analysisMode: 'graph-v2' }],
    ['document/open', { uri, version: 1, text }],
    ['analyze', projection],
    ['document/change', { uri, version: 2, text: text.replace('<Number>', '< Number>') }],
    ['analyze', projection],
    ['shutdown', {}],
];
const analysis = spawnSync(compiler, ['analyze', '--stdio'], {
    input: requests.map(([method, params], index) =>
        JSON.stringify({ schema: 1, id: index + 1, method, params })).join('\n') + '\n',
    encoding: 'utf8',
    maxBuffer: 32 * 1024 * 1024,
});
assert.ifError(analysis.error);
assert.equal(analysis.status, 0, analysis.stderr || analysis.signal);
const responses = analysis.stdout.trim().split('\n').map(JSON.parse);
function document(id) {
    const response = responses.find(row => row.id === id);
    const doc = response?.result?.documents.find(entry => entry.uri === uri);
    assert.ok(doc, JSON.stringify(response));
    return doc;
}
const valid = document(3);
assert.ok(!valid.diagnostics.some(d => d.code.startsWith('E_PARSE_')), JSON.stringify(valid.diagnostics));
assert.ok(valid.symbols.some(symbol => symbol.name === 'main'));
const malformed = document(5);
assert.ok(malformed.diagnostics.some(d => d.code === 'E_PARSE_EXPRESSION'), JSON.stringify(malformed.diagnostics));
JS
echo 'raw isolation: a deferred tag can start on the next line, but a bare less-than token is refused'

bad_tag="$out/bad-tag"
mkdir -p "$bad_tag"
cp "$cases/tag-provider.ab" "$bad_tag/"
sed 's/Number/Wrong/g' "$cases/tag-next-line.ab" > "$bad_tag/main.ab"
if "$compiler" build "$bad_tag/main.ab" --fast -o "$bad_tag/program" > "$bad_tag/build.log" 2>&1; then
    echo 'raw isolation: the provider accepted a wrong tag' >&2
    exit 1
fi
errors=$(grep '^error\[' "$bad_tag/build.log" || true)
if [[ $errors != 'error[E_SUBPARSER_FAILURE]: expected a Number tag' ]]; then
    cat "$bad_tag/build.log" >&2
    exit 1
fi

# A module the program imports, edited on disk between two analyses of one session (the editor's re-analysis, watch mode): its
# imports are read again, so the raw provider it stops importing no longer bounds the program's `$rawTest` site, and the one it
# imports again does.
rescan="$out/rescan"
rm -rf "$rescan"
mkdir -p "$rescan"
printf '%s\n' 'import "mid.ab"' '' 'fun main(): int {' '    val text = $rawTest {`a } b`}' \
    '    return if (text == "a } b" && midValue() == 1) 0 else 1' '}' > "$rescan/main.ab"
ABLA_STDLIB="$stdlib" node --input-type=module - "$compiler" "$rescan" <<'JS'
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import readline from 'node:readline';
import { spawn } from 'node:child_process';
import { pathToFileURL } from 'node:url';

const [compiler, root] = process.argv.slice(2);
const mid = path.join(root, 'mid.ab');
const importing = 'import "abla/raw-isolation-test"\n\nfun midValue(): int = 1\n';
const plain = 'fun midValue(): int = 1\n';
fs.writeFileSync(mid, importing);
const main = pathToFileURL(path.join(root, 'main.ab')).href;
const child = spawn(compiler, ['analyze', '--stdio'], { stdio: ['pipe', 'pipe', 'inherit'] });
const lines = readline.createInterface({ input: child.stdout })[Symbol.asyncIterator]();
let id = 0;
const ask = async (method, params) => {
    id += 1;
    child.stdin.write(JSON.stringify({ schema: 1, id, method, params }) + '\n');
    for (;;) {
        const { value, done } = await lines.next();
        assert.ok(!done, `no answer to ${method}`);
        const answer = JSON.parse(value);
        if (answer.id === id) return answer;
    }
};
const codes = async () => {
    const answer = await ask('analyze', { roots: [path.join(root, 'main.ab')], fields: ['diagnostics'] });
    const document = answer.result.documents.find(entry => entry.uri === main);
    assert.ok(document, JSON.stringify(answer).slice(0, 400));
    return document.diagnostics.map(diagnostic => diagnostic.code).sort().join(',');
};
await ask('initialize', { workspaceRoots: [root], analysisMode: 'graph-v2' });
const bounded = await codes();
assert.equal(bounded, '', `with the provider imported: ${bounded}`);
// (A new mtime even on a fast file system: the edit is a later revision.)
fs.writeFileSync(mid, plain);
fs.utimesSync(mid, new Date(), new Date(Date.now() + 2000));
// (No provider bounds `$rawTest {`a } b`}` now: the text after its first `}` is no declaration. A stale read of mid.ab's
// imports still bounds it, and the site is only W_SUBPARSER_NOT_EXPANDED.)
const unbounded = await codes();
assert.ok(unbounded.split(',').includes('E_PARSE_TOP_LEVEL_DECLARATION'),
    `the provider mid.ab no longer imports still bounds the site: ${unbounded}`);
fs.writeFileSync(mid, importing);
fs.utimesSync(mid, new Date(), new Date(Date.now() + 4000));
assert.equal(await codes(), '', 'the provider mid.ab imports again does not bound the site');
await ask('shutdown', {});
child.stdin.end();
JS
echo 'raw isolation: an imported module edited between analyses has its imports read again'
