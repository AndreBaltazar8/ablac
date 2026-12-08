#!/usr/bin/env bash
# W_COPY_CALL (editor analysis): tests/cases/copy-call/main.ab has four constructor calls that take all but one or two fields from one value
# (and calls that must not be hinted: three fields changed, a call among the changed values, a comment in the call). Each hint has one fix of kind "rewrite" that writes `value.copy(field = ...)`; applying them keeps the program's result (42) and clears the hints.
set -euo pipefail
compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler == /* ]] || compiler="$project_root/$compiler"
output_directory="$project_root/build/copy-call"
rm -rf "$output_directory"; mkdir -p "$output_directory/work"
fail() { echo "copy-call: $1"; [[ -f ${2:-} ]] && cat "$2"; exit 1; }
cp "$project_root/tests/cases/copy-call/main.ab" "$output_directory/work/main.ab"
analyze() { # <jsonl out> <answers out> <directory>
    node -e '
const fs = require("fs");
const [dir, out] = process.argv.slice(1);
const lines = [{ schema: 1, id: 1, method: "initialize", params: { workspaceRoots: [dir], clientName: "copy-call", clientVersion: "1", analysisMode: "graph-v2" } },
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
const hints = document.diagnostics.filter((d) => d.code === "W_COPY_CALL");
if (hints.length !== 4) fail("not four hints: " + JSON.stringify(document.diagnostics.map((d) => d.code)));
if (false) fail("not four hints: " + JSON.stringify(document.diagnostics.map((d) => d.code)));
const bytes = Buffer.from(document.text);
const edits = [];
for (const d of hints) {
  if (d.severity !== "warning") fail("severity: " + JSON.stringify(d));
  const fix = (d.fixes || [])[0];
  if (!fix || fix.kind !== "rewrite") fail("fix: " + JSON.stringify(d.fixes));
  if (fix.edits.length !== 1 || !/^p\.copy\(/.test(fix.edits[0].newText)) fail("the fix of " + d.message + ": " + JSON.stringify(fix.edits));
  edits.push(fix.edits[0]);
}
edits.sort((a, b) => b.range.start - a.range.start);
let edited = bytes;
for (const e of edits) edited = Buffer.concat([edited.subarray(0, e.range.start), Buffer.from(e.newText), edited.subarray(e.range.end)]);
fs.writeFileSync(process.argv[2], edited);
' "$output_directory/before.out" "$output_directory/fixed.ab" || fail "the editor's copy-call hints differ"
for name in main fixed; do
    source="$output_directory/work/main.ab"; [[ $name == fixed ]] && source="$output_directory/fixed.ab"
    "$compiler" build "$source" -o "$output_directory/$name" --no-cache > "$output_directory/$name.log" 2>&1 || fail "$name did not build" "$output_directory/$name.log"
    set +e; "$output_directory/$name" > "$output_directory/$name.out" 2>&1; status=$?; set -e
    [[ $status -eq 42 && $(cat "$output_directory/$name.out") == "sum 4631677" ]] || fail "$name exited $status and printed $(cat "$output_directory/$name.out")"
done
# The fixed source has no hint left.
mkdir -p "$output_directory/after"; cp "$output_directory/fixed.ab" "$output_directory/after/main.ab"
analyze "$output_directory/after.jsonl" "$output_directory/after.out" "$output_directory/after"
! grep -q '"W_COPY_CALL"' "$output_directory/after.out" || fail "the fixed source still has a hint" "$output_directory/after.out"
echo "copy-call: the four constructor calls that rebuild a value are hinted with the rewrite to its copy (the result is the same, the hints gone); three fields changed, a call among them and a comment are not"
