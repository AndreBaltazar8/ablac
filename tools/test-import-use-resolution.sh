#!/usr/bin/env bash
# Resolve unqualified imports at each use, using the same candidates at run and build time.
set -euo pipefail
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
compiler=${1:-build/ablac}
case $compiler in /*) ;; *) compiler=$project_root/$compiler ;; esac
cases=$project_root/tests/cases/import-use-resolution
mkdir -p "$project_root/build"
output=$(mktemp -d "$project_root/build/import-use-resolution.XXXXXX")
trap 'rm -rf "$output"' EXIT

expect_status_42() {
    local status=0
    "$@" > "$output/run.log" 2>&1 || status=$?
    if [[ $status != 42 ]]; then
        cat "$output/run.log" >&2
        printf 'Expected exit 42, got %s: %s\n' "$status" "$*" >&2
        exit 1
    fi
}

for fixture in unused disjoint disjoint-reversed mixed named shadow reexports aliased constructor type-and-value generic generic-bound; do
    for engine in interp jit auto; do
        ABLA_COMPILE_EVAL=$engine "$compiler" build "$cases/$fixture.ab" -o "$output/$fixture" --no-cache
        expect_status_42 "$output/$fixture"
    done
    expect_status_42 "$compiler" run --jit "$cases/$fixture.ab"
done

reject() {
    local fixture=$1 name=$2
    shift 2
    if "$compiler" build "$cases/$fixture.ab" -o "$output/rejected" --no-cache "$@" > "$output/error.log" 2>&1; then
        printf '%s unexpectedly built\n' "$fixture" >&2
        exit 1
    fi
    if ! grep -Fq 'E_IMPORT_UNQUALIFIED_AMBIGUOUS' "$output/error.log" ||
        ! grep -Fq "$(printf 'unqualified declaration `%s`' "$name")" "$output/error.log" ||
        ! grep -Fq 'left.ab' "$output/error.log" ||
        ! grep -Fq 'right.ab' "$output/error.log"; then
        cat "$output/error.log" >&2
        printf 'Missing ambiguity details for %s\n' "$fixture" >&2
        exit 1
    fi
    if grep -Fq "__abla_import_choice_" "$output/error.log"; then
        cat "$output/error.log" >&2
        exit 1
    fi
    if (($# == 0)); then
        local note_count=2
        if [[ $fixture == ambiguous-named ]]; then
            note_count=3
            grep -q '^note: .*third.ab` here$' "$output/error.log" ||
                { cat "$output/error.log" >&2; exit 1; }
        fi
        if [[ $(grep -c '^note: .* is declared in .* here$' "$output/error.log") != "$note_count" ]]; then
            cat "$output/error.log" >&2
            printf 'Expected %s declaration notes for %s\n' "$note_count" "$fixture" >&2
            exit 1
        fi
    fi
}

if "$compiler" build "$cases/generic-bound-ambiguous.ab" -o "$output/rejected" --no-cache > "$output/error.log" 2>&1; then
    echo 'Two equally good imports were accepted in a generic body' >&2
    exit 1
fi
grep -Fq 'E_IMPORT_UNQUALIFIED_AMBIGUOUS' "$output/error.log"
grep -Eq '^note: .*generic-bound-left.ab` here$' "$output/error.log"
grep -Eq '^note: .*generic-bound-right.ab` here$' "$output/error.log"

reject ambiguous-call tied
reject ambiguous-named tied
reject ambiguous-value shared
reject ambiguous-type Shape
reject ambiguous-reexport shared
reject unused shared --strict-imports=error
if "$compiler" build "$cases/own-hides-overload.ab" -o "$output/rejected" --no-cache > "$output/error.log" 2>&1; then
    echo 'An imported overload bypassed the importing module declaration' >&2
    exit 1
fi
grep -Fq 'E_SEMANTIC' "$output/error.log" || { cat "$output/error.log" >&2; exit 1; }
# The same when another file imports that module under an alias, which gives its names a prefix.
mkdir -p "$output/hides"
cp "$cases/right.ab" "$output/hides/"
printf '%s\n' 'import "./right.ab" as other' > "$output/hides/side.ab"
for argument in '"inapplicable"' 42; do
    { echo 'import "./side.ab"'; sed "s/\"inapplicable\"/$argument/" "$cases/own-hides-overload.ab"; } > "$output/hides/main.ab"
    status=0
    "$compiler" run --fast "$output/hides/main.ab" > "$output/error.log" 2>&1 || status=$?
    if [[ $argument == 42 ]]; then [[ $status -eq 42 ]]; else [[ $status -eq 1 ]] && grep -Fq 'E_SEMANTIC' "$output/error.log"; fi ||
        { echo "own-hides-overload beside an alias, pick($argument): status $status" >&2; cat "$output/error.log" >&2; exit 1; }
done

# Keep the real failures, including one in an argument and a user name with
# the internal prefix. Only the missing target for the import choice is extra.
cp "$cases/left.ab" "$cases/right.ab" "$output/"
cat > "$output/user.ab" <<'ABLA'
import "./left.ab"
import "./right.ab"

fun main: int {
    tied(missing())
    tied("wrong")
    return __abla_import_choice_missing()
}
ABLA
if "$compiler" --diagnostic-format=legacy --emit-llvm "$output/user.ab" > /dev/null 2> "$output/user.err"; then exit 1; fi
grep -F 'E_IMPORT_UNQUALIFIED_AMBIGUOUS' "$output/user.err"
grep -F 'call.target:missing' "$output/user.err"
grep -F 'call.overload-no-match:tied(string)' "$output/user.err"
grep -F 'call.target:__abla_import_choice_missing' "$output/user.err"
[[ $(grep -c '^error\[' "$output/user.err") == 4 ]]
grep -F '4 semantic, 0 IR, 4 total error(s)' "$output/user.err"

node - "$compiler" "$cases" "$output" <<'JS'
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { spawn } = require("node:child_process");
const { once } = require("node:events");
const { createInterface } = require("node:readline");
const { pathToFileURL } = require("node:url");

const [compiler, fixtures, output] = process.argv.slice(2);
const mixed = path.join(output, "user.ab");
const entry = path.join(fixtures, "editor.ab");
const uri = pathToFileURL(entry).href;
const source = fs.readFileSync(entry, "utf8");
const position = (needle) => Buffer.byteLength(source.slice(0, source.indexOf(needle)));
const calls = [["pick(20)", "left.ab"], ['pick("abc', "right.ab"]];
const changed = source.replace("pick(20)", "tied(20)");
const requests = [
  ["initialize", { workspaceRoots: [fixtures, output], clientName: "import-use-resolution", clientVersion: "1", analysisMode: "graph-v2" }],
  ["analyze", { roots: [entry] }],
  ...calls.flatMap(([needle]) => ["query/definition", "query/hover"].map(method =>
    [method, { uri, offset: position(needle) }])),
  ["document/open", { uri, version: 1, text: changed }],
  ["analyze", { roots: [entry] }],
  ["query/definition", { uri, offset: position("pick(20)") }],
  ["document/change", { uri, version: 2, text: source }],
  ["analyze", { roots: [entry] }],
  ["query/definition", { uri, offset: position("pick(20)") }],
  ["analyze", { roots: [mixed] }],
  ["shutdown", {}],
];
async function checkEditor() {
  const child = spawn(compiler, ["analyze", "--stdio"]);
  const closed = once(child, "close");
  const lines = createInterface({ input: child.stdout })[Symbol.asyncIterator]();
  let diagnostics = "";
  child.stderr.setEncoding("utf8").on("data", chunk => { diagnostics += chunk; });
  const responses = [];
  try {
    for (const [index, [method, params]] of requests.entries()) {
      const id = index + 1;
      child.stdin.write(JSON.stringify({ schema: 1, id, method, params }) + "\n");
      const reply = await lines.next();
      assert.ok(!reply.done, `${method} closed analysis: ${diagnostics}`);
      const response = JSON.parse(reply.value);
      assert.equal(response.id, id, reply.value);
      responses.push(response);
    }
  } finally {
    child.stdin.end();
  }
  const [status, signal] = await closed;
  assert.equal(status, 0, diagnostics || signal);
  for (const [i, [, module]] of calls.entries()) {
    const definition = responses.find(response => response.id === 3 + i * 2)?.result?.value;
    const hover = responses.find(response => response.id === 4 + i * 2)?.result?.value;
    assert.equal(definition?.uri, pathToFileURL(path.join(fixtures, module)).href);
    assert.equal(hover?.symbol?.uri, definition.uri);
    assert.equal(hover?.type, "int");
  }
  const result = id => responses.find(response => response.id === id)?.result;
  for (const [, module] of calls) {
    const declaration = result(2).documents.find(document =>
      document.uri === pathToFileURL(path.join(fixtures, module)).href);
    assert.ok(declaration?.symbols.some(symbol => symbol.name === "pick"));
  }
  const ambiguous = result(8).documents.find(document => document.uri === uri);
  assert.ok(ambiguous.diagnostics.some(diagnostic =>
    diagnostic.code === "E_IMPORT_UNQUALIFIED_AMBIGUOUS"));
  assert.equal(result(9)?.value, null);
  assert.equal(result(12)?.value?.uri, pathToFileURL(path.join(fixtures, "left.ab")).href);
  // Match each primary against the CLI, excluding declaration notes and help.
  const cli = fs.readFileSync(path.join(output, "user.err"), "utf8").split("\n")
    .filter(line => line.startsWith("error["));
  const doc = result(13).documents.find(document => document.uri === pathToFileURL(mixed).href);
  const editor = doc.diagnostics.filter(d => d.severity !== "warning").map(d => d.message);
  assert.deepEqual(editor.sort(), cli.sort());
}

checkEditor().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
JS
echo 'import use resolution: overloads, shadowing, ambiguity and eager checking'
