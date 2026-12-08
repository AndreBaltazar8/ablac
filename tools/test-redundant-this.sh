#!/usr/bin/env bash
# W_REDUNDANT_THIS (editor analysis, initialize `redundantThis`; `ablac fix` with `--only`): tests/cases/redundant-this/main.ab has the `this.x` written
# in its class's methods where `x` alone names the field (reads, writes, a compound assignment, an index assignment, a chain; another object's field
# of the same name beside them) and the ones that keep it (a parameter, local, loop variable, lambda parameter or named argument of the field's name,
# `this` alone, a call on `this`, a generic class). Without the setting there is no hint. Each hint has one fix of kind "rewrite" that
# removes `this.`; applying them keeps the program's result (42), clears the hints, and the parser's tree of the fixed source is the original's apart
# from the `this.` removed (ast_equal.ab). `ablac fix` leaves the file alone by default and, with `--only W_REDUNDANT_THIS --write`, writes the same text.
set -euo pipefail
compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler == /* ]] || compiler="$project_root/$compiler"
output_directory="$project_root/build/redundant-this"
rm -rf "$output_directory"; mkdir -p "$output_directory/work" "$output_directory/off" "$output_directory/fixcmd"
fail() { echo "redundant-this: $1"; [[ -f ${2:-} ]] && cat "$2"; exit 1; }
cp "$project_root/tests/cases/redundant-this/main.ab" "$output_directory/work/main.ab"
cp "$project_root/tests/cases/redundant-this/main.ab" "$output_directory/off/main.ab"
cp "$project_root/tests/cases/redundant-this/main.ab" "$output_directory/fixcmd/main.ab"
analyze() { # <directory> <name> <setting: true|false>
    node -e '
const fs = require("fs");
const [dir, out, on] = process.argv.slice(1);
const params = { workspaceRoots: [dir], clientName: "redundant-this", clientVersion: "1", analysisMode: "graph-v2" };
if (on === "true") params.redundantThis = true;
const lines = [{ schema: 1, id: 1, method: "initialize", params },
  { schema: 1, id: 2, method: "analyze", params: { roots: [dir + "/main.ab"] } },
  { schema: 1, id: 3, method: "shutdown", params: {} }];
fs.writeFileSync(out, lines.map((l) => JSON.stringify(l)).join("\n") + "\n");
' "$1" "$output_directory/$2.jsonl" "$3"
    "$compiler" analyze --stdio < "$output_directory/$2.jsonl" > "$output_directory/$2.out" 2> "$output_directory/$2.err" || fail "the editor service failed" "$output_directory/$2.err"
}
analyze "$output_directory/off" off false
! grep -q '"W_REDUNDANT_THIS"' "$output_directory/off.out" || fail "a hint without the setting" "$output_directory/off.out"
analyze "$output_directory/work" before true
node -e '
const fs = require("fs");
const answers = fs.readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse);
const fail = (message) => { console.error("editor: " + message); process.exit(1); };
const document = answers.find((a) => a.id === 2).result.documents.find((d) => d.uri.endsWith("/main.ab"));
const hints = document.diagnostics.filter((d) => d.code === "W_REDUNDANT_THIS");
const expected = Number(process.argv[3]);
if (hints.length !== expected) fail("not " + expected + " hints: " + hints.map((d) => document.text.slice(d.range.start, d.range.end)).join(" | "));
const bytes = Buffer.from(document.text);
const edits = [];
for (const d of hints) {
  if (d.severity !== "warning") fail("severity: " + JSON.stringify(d));
  const fix = (d.fixes || [])[0];
  if (!fix || fix.kind !== "rewrite" || d.fixes.length !== 1 || fix.edits.length !== 1) fail("fix: " + JSON.stringify(d.fixes));
  const e = fix.edits[0];
  if (e.newText !== "" || bytes.subarray(e.range.start, e.range.end).toString() !== "this.") fail("an edit that is not the removal of this.: " + JSON.stringify(e));
  edits.push(e);
}
edits.sort((a, b) => b.range.start - a.range.start);
let edited = bytes;
for (const e of edits) edited = Buffer.concat([edited.subarray(0, e.range.start), edited.subarray(e.range.end)]);
fs.writeFileSync(process.argv[2], edited);
' "$output_directory/before.out" "$output_directory/fixed.ab" 22 || fail "the editor's redundant-this hints differ"
for name in main fixed; do
    source="$output_directory/work/main.ab"; [[ $name == fixed ]] && source="$output_directory/fixed.ab"
    "$compiler" build "$source" -o "$output_directory/$name" --no-cache > "$output_directory/$name.log" 2>&1 || fail "$name did not build" "$output_directory/$name.log"
    set +e; "$output_directory/$name" > "$output_directory/$name.out" 2>&1; status=$?; set -e
    [[ $status -eq 42 && $(cat "$output_directory/$name.out") == "total 1111" ]] || fail "$name exited $status and printed $(cat "$output_directory/$name.out")"
done
mkdir -p "$output_directory/after"; cp "$output_directory/fixed.ab" "$output_directory/after/main.ab"
analyze "$output_directory/after" after true
! grep -q '"W_REDUNDANT_THIS"' "$output_directory/after.out" || fail "the fixed source still has a hint" "$output_directory/after.out"
(cd "$project_root/tests/cases/redundant-this" && "$compiler" build ast_equal.ab -o "$output_directory/ast_equal" --no-cache) > "$output_directory/ast.log" 2>&1 || fail "ast_equal did not build" "$output_directory/ast.log"
result=$("$output_directory/ast_equal" "$output_directory/work/main.ab" "$output_directory/fixed.ab") || fail "the trees differ: $result"
[[ $result == "same 24" ]] || fail "expected 24 removals, got: $result"
# `ablac fix`: nothing by default, the same text with --only.
"$compiler" fix "$output_directory/fixcmd/main.ab" --write > "$output_directory/fix-default.out" 2>&1 || fail "ablac fix failed" "$output_directory/fix-default.out"
cmp -s "$output_directory/fixcmd/main.ab" "$project_root/tests/cases/redundant-this/main.ab" || fail "ablac fix without --only changed the file"
"$compiler" fix "$output_directory/fixcmd/main.ab" --only W_REDUNDANT_THIS --write > "$output_directory/fix-only.out" 2>&1 || fail "ablac fix --only failed" "$output_directory/fix-only.out"
cmp -s "$output_directory/fixcmd/main.ab" "$output_directory/fixed.ab" || fail "ablac fix --only W_REDUNDANT_THIS wrote another text" "$output_directory/fix-only.out"
echo "redundant-this: 22 fields written this.x where x names the same field are hinted with a rewrite that removes this. (the tree is the same, the result too, the hint gone), only with the setting; a parameter, local, loop variable, lambda parameter, named argument, this alone, a call, a generic class keep theirs; ablac fix applies it only with --only"
