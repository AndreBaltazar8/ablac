#!/usr/bin/env bash
# W_WHEN_LADDER (editor analysis): tests/cases/when-ladder/main.ab has `if (x == literal) ... else if ...` chains of three or more tests of one
# name or field chain (string, integer and character literals; an expression, a statement with no `else`, an `else` that is another `if`, a chain
# in a chain) and the chains that must not be hinted (two tests, a name that changes, a literal twice, a call, `||`, the literal on the left, `<`,
# a comment, a nullable subject). Each hint has one fix of kind "rewrite"; applying the hints, and the one the first round leaves (the chain
# inside a chain), keeps the program's result (42), clears the hints, and the parser's tree of the fixed source is the original's except that each
# chain is a `when` with the same subject, literals, bodies and `else` (ast_equal.ab).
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
apply "$output_directory/before.out" 7 "$output_directory/fixed1.ab" "else -> {}" || fail "the editor's when-ladder hints differ"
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
[[ $result == "same 7" ]] || fail "expected 7 chains, got: $result"
result=$("$output_directory/ast_equal" "$output_directory/work/main.ab" "$output_directory/fixed2.ab") || fail "the trees of the second round differ: $result"
[[ $result == "same 8" ]] || fail "expected 8 chains, got: $result"
echo "when-ladder: seven chains of three or more literal tests are hinted with a rewrite to a when (the tree is the same but for the chain, the result too, the hint gone after a second round for the chain in a chain); the short, mixed, repeated, call, ||, flipped, ordered, commented and nullable chains are not"
