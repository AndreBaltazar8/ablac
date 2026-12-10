#!/usr/bin/env bash
# W_WHEN_LADDER rewrites chains of at least three literal tests of one name or field chain, including disjunctions of distinct literals.
# Both editor rounds and the CLI must preserve the syntax tree apart from the rewritten chains, and the original and edited programs
# must print the same total and exit 42. The fixture also covers short and mixed chains, repeated literals, calls, reversed and ordered
# comparisons, inline comments and nullable subjects.
set -euo pipefail
compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler == /* ]] || compiler="$project_root/$compiler"
output_directory="$project_root/build/when-ladder"
rm -rf "$output_directory"; mkdir -p "$output_directory/work"
fail() { echo "when-ladder: $1"; [[ -f ${2:-} ]] && cat "$2"; exit 1; }
cp "$project_root/tests/cases/when-ladder/main.ab" "$output_directory/work/main.ab"
analyze() { # <directory> <name>: the answers of the editor's service for <directory>/main.ab, in <output>/<name>.out
    node -e '
const fs = require("fs");
const [dir, out] = process.argv.slice(1);
const lines = [{ schema: 1, id: 1, method: "initialize", params: { workspaceRoots: [dir], clientName: "when-ladder", clientVersion: "1", analysisMode: "graph-v2" } },
  { schema: 1, id: 2, method: "analyze", params: { roots: [dir + "/main.ab"] } },
  { schema: 1, id: 3, method: "shutdown", params: {} }];
fs.writeFileSync(out, lines.map((l) => JSON.stringify(l)).join("\n") + "\n");
' "$1" "$output_directory/$2.jsonl"
    "$compiler" analyze --stdio < "$output_directory/$2.jsonl" > "$output_directory/$2.out" 2> "$output_directory/$2.err" || fail "the editor service failed" "$output_directory/$2.err"
}
apply() { # <answers> <expected hints> <source out> <must mention>: apply every W_WHEN_LADDER fix
    node -e '
const fs = require("fs");
const [answers, count, out, mention] = process.argv.slice(1);
const fail = (message) => { console.error("editor: " + message); process.exit(1); };
const all = fs.readFileSync(answers, "utf8").trim().split("\n").map(JSON.parse);
const document = all.find((a) => a.id === 2).result.documents.find((d) => d.uri.endsWith("/main.ab"));
const hints = document.diagnostics.filter((d) => d.code === "W_WHEN_LADDER");
if (hints.length !== Number(count)) fail("not " + count + " hints: " + JSON.stringify(document.diagnostics.map((d) => d.code + "@" + d.range.start)));
const bytes = Buffer.from(document.text);
const edits = [];
for (const d of hints) {
  if (d.severity !== "warning") fail("severity: " + JSON.stringify(d));
  const fix = (d.fixes || [])[0];
  if (!fix || fix.kind !== "rewrite" || d.fixes.length !== 1 || fix.edits.length !== 1) fail("fix: " + JSON.stringify(d.fixes));
  edits.push(fix.edits[0]);
}
if (mention && !edits.some((e) => e.newText.includes(mention))) fail("no fix has " + mention);
edits.sort((a, b) => b.range.start - a.range.start);
for (let i = 1; i < edits.length; i++) if (edits[i].range.end > edits[i - 1].range.start) fail("two fixes overlap");
let edited = bytes;
for (const e of edits) edited = Buffer.concat([edited.subarray(0, e.range.start), Buffer.from(e.newText), edited.subarray(e.range.end)]);
fs.writeFileSync(out, edited);
' "$1" "$2" "$3" "${4:-}"
}
analyze "$output_directory/work" before
apply "$output_directory/before.out" 8 "$output_directory/fixed1.ab" "else -> {}" || fail "the editor's when-ladder hints differ"
grep -qF '    "a", "b" -> 1' "$output_directory/fixed1.ab" &&
    grep -qF '    "c", "d" -> 2' "$output_directory/fixed1.ab" ||
    fail "the disjunctions did not become comma-separated arms" "$output_directory/fixed1.ab"
# The first round leaves the chain inside the chain.
mkdir -p "$output_directory/round2"; cp "$output_directory/fixed1.ab" "$output_directory/round2/main.ab"
analyze "$output_directory/round2" after1
apply "$output_directory/after1.out" 1 "$output_directory/fixed2.ab" "" || fail "the hints of the first fixed source differ"
mkdir -p "$output_directory/round3"; cp "$output_directory/fixed2.ab" "$output_directory/round3/main.ab"
analyze "$output_directory/round3" after2
! grep -q '"W_WHEN_LADDER"' "$output_directory/after2.out" || fail "the fixed source still has a hint" "$output_directory/after2.out"
for name in main fixed1 fixed2; do
    source="$output_directory/work/main.ab"; [[ $name != main ]] && source="$output_directory/$name.ab"
    "$compiler" build "$source" -o "$output_directory/$name" --no-cache > "$output_directory/$name.log" 2>&1 || fail "$name did not build" "$output_directory/$name.log"
    set +e; "$output_directory/$name" > "$output_directory/$name.out" 2>&1; status=$?; set -e
    [[ $status -eq 42 && $(cat "$output_directory/$name.out") == "total 191" ]] || fail "$name exited $status and printed $(cat "$output_directory/$name.out")"
done
# The tree of the fixed source is the original's apart from the chains written as a `when`.
(cd "$project_root/tests/cases/when-ladder" && "$compiler" build ast_equal.ab -o "$output_directory/ast_equal" --no-cache) > "$output_directory/ast.log" 2>&1 || fail "ast_equal did not build" "$output_directory/ast.log"
result=$("$output_directory/ast_equal" "$output_directory/work/main.ab" "$output_directory/fixed1.ab") || fail "the trees differ: $result"
[[ $result == "same 8" ]] || fail "expected 8 chains, got: $result"
result=$("$output_directory/ast_equal" "$output_directory/work/main.ab" "$output_directory/fixed2.ab") || fail "the trees of the second round differ: $result"
[[ $result == "same 9" ]] || fail "expected 9 chains, got: $result"
mkdir -p "$output_directory/cli"
cp "$output_directory/work/main.ab" "$output_directory/cli/main.ab"
"$compiler" fix "$output_directory/cli/main.ab" --only W_WHEN_LADDER --write > "$output_directory/cli.log" 2>&1 ||
    fail "the CLI when-ladder fix failed" "$output_directory/cli.log"
grep -qF 'W_WHEN_LADDER 9' "$output_directory/cli.log" &&
    cmp -s "$output_directory/cli/main.ab" "$output_directory/fixed2.ab" ||
    fail "the CLI did not rewrite all nine ladders to the editor result" "$output_directory/cli.log"
echo "when-ladder: eight editor hints, one nested rewrite in the second round, and nine matching CLI rewrites preserve the branches and program result"
