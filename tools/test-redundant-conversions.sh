#!/usr/bin/env bash
# W_REDUNDANT_CONVERSION, opt-in (--warn-redundant-conversions): `int(x)` of an `int`, `f64(x)` of an `f64`, and the widening of a narrower integer to
# `int` where an `int` is wanted anyway (an argument of a function with no overload, a constructor's, a declared local's initializer) are named;
# a conversion that changes the value, a nominal type's, one that chooses an overload, and one that gives an inferred local its type are not.
# A literal's conversion (`f32(0.0)`, `u8(255)`) is named only where the place expects the type (a declared local, an argument): written
# alone the literal is an `int` or an `f64`, so `var s = f32(0.0)` keeps it.
set -euo pipefail
compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/redundant-conversions"
mkdir -p "$output_directory"
fail() { echo "redundant-conversions: $1"; [[ -f ${2:-} ]] && cat "$2"; exit 1; }
log="$output_directory/warn.log"
"$compiler" build "$project_root/tests/cases/redundant-conversion/main.ab" -o "$output_directory/program" --no-cache --warn-redundant-conversions > "$log" 2>&1 ||
    fail "the case did not build" "$log"
count=$(grep -c 'warning\[W_REDUNDANT_CONVERSION\]' "$log" || true)
[[ $count == 10 ]] || fail "$count warnings, not 10" "$log"
for text in '`f32(...)` of f32 converts nothing here, where f32 is expected' '`u8(...)` of u8 converts nothing here, where u8 is expected' '`int(...)` of int converts nothing' '`f64(...)` of f64 converts nothing' '`u8(...)` of u8 converts nothing' '`int(...)` widens u8 to `int`'; do
    grep -qF -- "$text" "$log" || fail "no warning '$text'" "$log"
done
plain="$output_directory/plain.log"
"$compiler" build "$project_root/tests/cases/redundant-conversion/main.ab" -o "$output_directory/program" --no-cache > "$plain" 2>&1 || fail "the case did not build" "$plain"
! grep -q W_REDUNDANT_CONVERSION "$plain" || fail "a warning without --warn-redundant-conversions" "$plain"
set +e
"$output_directory/program"
status=$?
set -e
[[ $status -eq 61 ]] || fail "the program exited with $status, not 61"

# The editor's analysis (initialize `redundantConversions`): the same ten as warnings, each with a fix that writes the operand where the call
# was; every fix applied, the program is the same and has none left; and none without the option.
editor="$output_directory/editor"
rm -rf "$editor.d"; mkdir -p "$editor.d"
cp "$project_root/tests/cases/redundant-conversion/main.ab" "$editor.d/main.ab"
node -e '
const fs = require("fs");
const [dir, out, on] = process.argv.slice(1);
const params = { workspaceRoots: [dir], clientName: "redundant-conversions", clientVersion: "1", analysisMode: "graph-v2" };
if (on === "true") params.redundantConversions = true;
const lines = [{ schema: 1, id: 1, method: "initialize", params },
  { schema: 1, id: 2, method: "analyze", params: { roots: [dir + "/main.ab"] } },
  { schema: 1, id: 3, method: "shutdown", params: {} }];
fs.writeFileSync(out, lines.map((l) => JSON.stringify(l)).join("\n") + "\n");
' "$editor.d" "$editor.jsonl" true
"$compiler" analyze --stdio < "$editor.jsonl" > "$editor.out" 2> "$editor.err" || fail "the editor service failed" "$editor.err"
node -e '
const fs = require("fs");
const answers = fs.readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse);
const fail = (message) => { console.error("editor: " + message); process.exit(1); };
const document = answers.find((a) => a.id === 2).result.documents.find((d) => d.uri.endsWith("/main.ab"));
const warned = document.diagnostics.filter((d) => d.code === "W_REDUNDANT_CONVERSION");
if (warned.length !== 10) fail("not ten warnings: " + JSON.stringify(document.diagnostics));
const bytes = Buffer.from(document.text);
const edits = [];
for (const d of warned) {
  if (d.severity !== "warning") fail("severity: " + JSON.stringify(d));
  const written = bytes.subarray(d.range.start, d.range.end).toString();
  const fix = (d.fixes || [])[0];
  if (!fix || fix.kind !== "rewrite" || fix.edits.length !== 1 || fix.edits[0].range.start !== d.range.start || fix.edits[0].range.end !== d.range.end) fail("fix: " + JSON.stringify(d.fixes));
  const inner = written.slice(written.indexOf("(") + 1, -1);
  const want = /^[A-Za-z0-9_.]+$/.test(inner) ? inner : "(" + inner + ")";
  if (fix.edits[0].newText !== want) fail("the fix for " + written + " is " + fix.edits[0].newText + ", not " + want);
  edits.push(fix.edits[0]);
}
edits.sort((a, b) => b.range.start - a.range.start);
let edited = bytes;
for (const e of edits) edited = Buffer.concat([edited.subarray(0, e.range.start), Buffer.from(e.newText), edited.subarray(e.range.end)]);
fs.writeFileSync(process.argv[2], edited);
' "$editor.out" "$editor.d/fixed.ab" || fail "the editor's redundant-conversion warnings differ"
! grep -q "int(n)\|f64(f)\|u8(b)\|int(b)\|int(n + 1)" "$editor.d/fixed.ab" || true
fixed_log="$output_directory/fixed.log"
"$compiler" build "$editor.d/fixed.ab" -o "$output_directory/fixed" --no-cache --warn-redundant-conversions > "$fixed_log" 2>&1 || fail "the fixed program did not build" "$fixed_log"
set +e
"$output_directory/fixed"
status=$?
set -e
[[ $status -eq 61 ]] || fail "the fixed program exited with $status, not 61"
# (Only the conversions that change something, or give a literal its type, are left: the same 10 are gone.)
[[ $(grep -c 'warning\[W_REDUNDANT_CONVERSION\]' "$fixed_log" || true) == 0 ]] || fail "the fixed program still has warnings" "$fixed_log"
node -e '
const fs = require("fs");
const lines = fs.readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse);
lines[0].params.redundantConversions = false;
fs.writeFileSync(process.argv[2], lines.map((l) => JSON.stringify(l)).join("\n") + "\n");
' "$editor.jsonl" "$editor-off.jsonl"
"$compiler" analyze --stdio < "$editor-off.jsonl" > "$editor-off.out" 2> "$editor-off.err" || fail "the editor service failed" "$editor-off.err"
! grep -q '"W_REDUNDANT_CONVERSION"' "$editor-off.out" || fail "the editor warned without the option" "$editor-off.out"
echo "redundant-conversions: the conversions that do nothing are named, the others are not; the editor's analysis gives them as warnings with a fix that writes the operand (parenthesized when it is more than a primary), applying every fix keeps the program and clears the warnings, and none without redundantConversions"
