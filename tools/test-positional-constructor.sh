#!/usr/bin/env bash
# W_POSITIONAL_CONSTRUCTOR (editor analysis): tests/cases/positional-constructor/main.ab has four constructor calls with ten positional
# arguments (one on a line, one over several lines, a wide call in a wide call) and the calls that must not be hinted (nine arguments, named
# arguments, a function, a generic class, a comment between the arguments). Each hint has one fix of kind "rewrite" that only inserts the
# parameter names; applying them keeps the program's result (42), clears the hint, and the parser's tree of the fixed source is the
# original's except for the inserted names (ast_equal.ab).
set -euo pipefail
compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler == /* ]] || compiler="$project_root/$compiler"
output_directory="$project_root/build/positional-constructor"
rm -rf "$output_directory"; mkdir -p "$output_directory/work"
fail() { echo "positional-constructor: $1"; [[ -f ${2:-} ]] && cat "$2"; exit 1; }
cp "$project_root/tests/cases/positional-constructor/main.ab" "$output_directory/work/main.ab"
analyze() { # <jsonl out> <answers out> <directory>
    node -e '
const fs = require("fs");
const [dir, out] = process.argv.slice(1);
const lines = [{ schema: 1, id: 1, method: "initialize", params: { workspaceRoots: [dir], clientName: "positional-constructor", clientVersion: "1", analysisMode: "graph-v2" } },
  { schema: 1, id: 2, method: "analyze", params: { roots: [dir + "/main.ab"] } },
  { schema: 1, id: 3, method: "shutdown", params: {} }];
fs.writeFileSync(out, lines.map((l) => JSON.stringify(l)).join("\n") + "\n");
' "$3" "$1"
    "$compiler" analyze --stdio < "$1" > "$2" 2> "$2.err" || fail "the editor service failed" "$2.err"
}
analyze "$output_directory/before.jsonl" "$output_directory/before.out" "$output_directory/work"
node -e '
const fs = require("fs");
const answers = fs.readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse);
const fail = (message) => { console.error("editor: " + message); process.exit(1); };
const document = answers.find((a) => a.id === 2).result.documents.find((d) => d.uri.endsWith("/main.ab"));
const hints = document.diagnostics.filter((d) => d.code === "W_POSITIONAL_CONSTRUCTOR");
if (hints.length !== 4) fail("not four hints: " + JSON.stringify(document.diagnostics.map((d) => d.code)));
const bytes = Buffer.from(document.text);
const edits = [];
for (const d of hints) {
  if (d.severity !== "warning") fail("severity: " + JSON.stringify(d));
  const fix = (d.fixes || [])[0];
  if (!fix || fix.kind !== "rewrite") fail("fix: " + JSON.stringify(d.fixes));
  if (fix.edits.length !== 10) fail("the fix of " + d.message + " has " + fix.edits.length + " edits, not 10");
  for (const e of fix.edits) { if (e.range.start !== e.range.end || !/^[a-z]+ = $/.test(e.newText)) fail("an edit that is not an inserted name: " + JSON.stringify(e)); edits.push(e); }
}
edits.sort((a, b) => b.range.start - a.range.start);
let edited = bytes;
for (const e of edits) edited = Buffer.concat([edited.subarray(0, e.range.start), Buffer.from(e.newText), edited.subarray(e.range.end)]);
fs.writeFileSync(process.argv[2], edited);
' "$output_directory/before.out" "$output_directory/fixed.ab" || fail "the editor's positional-constructor hints differ"
for name in main fixed; do
    source="$output_directory/work/main.ab"; [[ $name == fixed ]] && source="$output_directory/fixed.ab"
    "$compiler" build "$source" -o "$output_directory/$name" --no-cache > "$output_directory/$name.log" 2>&1 || fail "$name did not build" "$output_directory/$name.log"
    set +e; "$output_directory/$name" > "$output_directory/$name.out" 2>&1; status=$?; set -e
    [[ $status -eq 42 && $(cat "$output_directory/$name.out") == "total 287" ]] || fail "$name exited $status and printed $(cat "$output_directory/$name.out")"
done
# The fixed source has no hint left.
mkdir -p "$output_directory/after"; cp "$output_directory/fixed.ab" "$output_directory/after/main.ab"
analyze "$output_directory/after.jsonl" "$output_directory/after.out" "$output_directory/after"
! grep -q '"W_POSITIONAL_CONSTRUCTOR"' "$output_directory/after.out" || fail "the fixed source still has a hint" "$output_directory/after.out"
# The hint is also there in a module another file imports under an alias.
mkdir -p "$output_directory/alias"
printf '%s\n' 'class Wide(val a: int, b: int, c: int, d: int, e: int, f: int, g: int, h: int, i: int, j: int)' '' \
    'fun make(): Wide = Wide(1, 2, 3, 4, 5, 6, 7, 8, 9, 10)' > "$output_directory/alias/wide.ab"
for import in 'import "wide.ab"' 'import "wide.ab" as box'; do
    call='make()'; [[ $import == *' as box' ]] && call='box.make()'
    printf '%s\n' "$import" '' "fun main: int = $call.a" > "$output_directory/alias/main.ab"
    analyze "$output_directory/alias.jsonl" "$output_directory/alias.out" "$output_directory/alias"
    node -e '
const answer = require("fs").readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse).find((a) => a.id === 2).result;
const hints = answer.documents.find((d) => d.uri.endsWith("/wide.ab")).diagnostics.filter((d) => d.code === "W_POSITIONAL_CONSTRUCTOR");
if (hints.length !== 1 || hints[0].fixes[0].edits.length !== 10) { console.error(JSON.stringify(hints)); process.exit(1); }
' "$output_directory/alias.out" || fail "the hint in a module imported with: $import"
done
# The tree of the fixed source is the original's apart from the inserted names.
(cd "$project_root/tests/cases/positional-constructor" && "$compiler" build ast_equal.ab -o "$output_directory/ast_equal" --no-cache) > "$output_directory/ast.log" 2>&1 || fail "ast_equal did not build" "$output_directory/ast.log"
result=$("$output_directory/ast_equal" "$output_directory/work/main.ab" "$output_directory/fixed.ab") || fail "the trees differ: $result"
[[ $result == "same 40" ]] || fail "expected 40 inserted names, got: $result"
echo "positional-constructor: four wide constructor calls are hinted with a rewrite that only inserts the parameter names (the tree is the same, the result too, the hint gone); the narrow, named, function, generic and commented calls are not"
