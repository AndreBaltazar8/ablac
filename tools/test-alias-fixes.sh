#!/usr/bin/env bash
# Editor quick fixes for names two imports share (editor analysis): tests/cases/alias-fixes/main.ab imports a.ab and b.ab unaliased, and both
# declare `pick` (E_IMPORT_UNQUALIFIED_AMBIGUOUS). The diagnostic has two fixes of kind "replace", one for each import (`import "./b.ab" as b`,
# keeping `pick` from a.ab, and the other way round). Applying one leaves the names its module declares written bare, which the analysis
# reports; each of those has a fix that writes `b.name`. Both ways end with a program that builds and prints which `pick` it took (a's:
# total 67, b's: total 68), the first round's errors are the ambiguity and a "not imported" per name, the later rounds' fixes are only the
# qualifying ones, and the parser's tree of the fixed main.ab is the original's apart from the qualified names (ast_equal.ab).
set -euo pipefail
compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler == /* ]] || compiler="$project_root/$compiler"
output_directory="$project_root/build/alias-fixes"
rm -rf "$output_directory"; mkdir -p "$output_directory"
fail() { echo "alias-fixes: $1" >&2; [[ -f ${2:-} ]] && cat "$2" >&2; exit 1; }
(cd "$project_root/tests/cases/alias-fixes" && "$compiler" build ast_equal.ab -o "$output_directory/ast_equal" --no-cache) > "$output_directory/ast.log" 2>&1 || fail "ast_equal did not build" "$output_directory/ast.log"
# The fixes of one round: the analysis of <dir>/main.ab, applied by `node` as the scenario says (printing what it applied).
round() { # <dir> <scenario: b|a> <round>
    node -e '
const fs = require("fs");
const cp = require("child_process");
const [dir, compiler, scenario, round] = process.argv.slice(1);
const lines = [{ schema: 1, id: 1, method: "initialize", params: { workspaceRoots: [dir], clientName: "alias-fixes", clientVersion: "1", analysisMode: "graph-v2" } },
  { schema: 1, id: 2, method: "analyze", params: { roots: [dir + "/main.ab"] } },
  { schema: 1, id: 3, method: "shutdown", params: {} }];
const run = cp.spawnSync(compiler, ["analyze", "--stdio"], { input: lines.map((l) => JSON.stringify(l)).join("\n") + "\n", encoding: "utf8", maxBuffer: 1 << 28 });
if (run.status !== 0) { console.error("service: " + run.stderr); process.exit(1); }
const answers = run.stdout.trim().split("\n").map(JSON.parse);
const document = answers.find((a) => a.id === 2).result.documents.find((d) => d.uri.endsWith("/main.ab"));
const fail = (message) => { console.error("editor: " + message); process.exit(1); };
const errors = document.diagnostics.filter((d) => d.severity !== "warning" && !(d.code || "").startsWith("W_"));
if (errors.length === 0) { console.log("clean"); process.exit(0); }
const edits = [];
if (round === "1") {
  const ambiguous = errors.filter((d) => d.code === "E_IMPORT_UNQUALIFIED_AMBIGUOUS");
  if (ambiguous.length !== 1) fail("not one ambiguity in round 1: " + JSON.stringify(errors.map((d) => d.code)));
  const fixes = ambiguous[0].fixes || [];
  if (fixes.length !== 2 || fixes.some((f) => f.kind !== "replace" || f.edits.length !== 1 || !/^ as [a-z]+$/.test(f.edits[0].newText))) fail("fixes: " + JSON.stringify(fixes));
  const wanted = fixes.find((f) => f.title.includes(scenario === "b" ? "\"./b.ab\" as b" : "\"./a.ab\" as a"));
  if (!wanted) fail("no fix for scenario " + scenario + ": " + JSON.stringify(fixes.map((f) => f.title)));
  if (!wanted.title.includes("`pick` stays " + (scenario === "b" ? "a.ab" : "b.ab"))) fail("title: " + wanted.title);
  edits.push(wanted.edits[0]);
} else {
  const alias = scenario;
  for (const d of errors) {
    const fix = (d.fixes || []).find((f) => f.title.startsWith("Write " + alias + "."));
    if (!fix || fix.kind !== "replace" || fix.edits.length !== 1 || fix.edits[0].newText !== alias + ".") fail("an error with no qualifying fix: " + d.code + " " + d.message + " " + JSON.stringify(d.fixes));
    edits.push(fix.edits[0]);
  }
}
edits.sort((a, b) => b.range.start - a.range.start);
let bytes = Buffer.from(document.text);
for (const e of edits) bytes = Buffer.concat([bytes.subarray(0, e.range.start), Buffer.from(e.newText), bytes.subarray(e.range.end)]);
fs.writeFileSync(dir + "/main.ab", bytes);
console.log("applied " + edits.length);
' "$1" "$compiler" "$2" "$3"
}
check() { # <alias bound: b|a> <expected total>
    local dir="$output_directory/$1"
    mkdir -p "$dir"; cp "$project_root"/tests/cases/alias-fixes/{a,b,main}.ab "$dir/"
    local result
    result=$(round "$dir" "$1" 1) || fail "round 1 of $1: $result"
    [[ $result == applied\ 1 ]] || fail "round 1 of $1 applied: $result"
    result=$(round "$dir" "$1" 2) || fail "round 2 of $1: $result"
    [[ $result == applied\ [1-9]* ]] || fail "round 2 of $1 applied: $result"
    result=$(round "$dir" "$1" 3) || fail "round 3 of $1: $result"
    [[ $result == clean ]] || fail "round 3 of $1 is not clean: $result"
    "$compiler" build "$dir/main.ab" -o "$dir/program" --no-cache > "$dir/build.log" 2>&1 || fail "the fixed program ($1) did not build" "$dir/build.log"
    set +e; "$dir/program" > "$dir/out.txt" 2>&1; local status=$?; set -e
    [[ $status -eq 42 && $(cat "$dir/out.txt") == "total $2" ]] || fail "the fixed program ($1) exited $status and printed $(cat "$dir/out.txt")"
    grep -q "import \"./$([[ $1 == b ]] && echo b || echo a).ab\" as $1" "$dir/main.ab" || fail "no alias import in $1's main.ab"
    result=$("$output_directory/ast_equal" "$project_root/tests/cases/alias-fixes/main.ab" "$dir/main.ab") || fail "the trees differ ($1): $result"
    echo "$1: $result"
}
first=$(check b 67); echo "$first"; [[ $first == *"same 3" ]] || fail "expected 3 qualified names with b aliased: $first"
second=$(check a 68); echo "$second"; [[ $second == *"same 1" ]] || fail "expected 1 qualified name with a aliased: $second"
echo "alias-fixes: the ambiguity between two imports has a fix for each (an alias on that import), and the names left bare get a fix that writes alias.name; both ways build and run (the tree is the original's but for the qualified names)"
