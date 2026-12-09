#!/usr/bin/env bash
# A class in a string template (editor analysis): tests/cases/text-fixes/main.ab has `${p}` of three classes (P twice, Item with a secret-free
# mix of fields, Vault with a secret field). Each `string.interpolation:<class>` error has a help line and one fix of kind "replace" that makes the
# class a Text: `: Text` on it, `fun text(): string = "<class>(field=${field}, ...)"` in it (the fields a template can insert: not a secret one, an array)
# and the import of abla/text/render. Applying them builds a program that prints each text, and the parser's tree of the fixed source is the
# original's apart from the conformance and the method of each class (ast_equal.ab). skipped.ab has the classes that get no method: a generic
# class, a resource, an array and a nullable get no fix, and a class that has a `text` (an extension) gets only `: Text` and the import.
set -euo pipefail
compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler == /* ]] || compiler="$project_root/$compiler"
output_directory="$project_root/build/text-fixes"
rm -rf "$output_directory"; mkdir -p "$output_directory/work"
fail() { echo "text-fixes: $1" >&2; [[ -f ${2:-} ]] && cat "$2" >&2; exit 1; }
cp "$project_root/tests/cases/text-fixes/main.ab" "$project_root/tests/cases/text-fixes/skipped.ab" "$output_directory/work/"
analyze() { # <file name> <name>
    node -e '
const fs = require("fs");
const [dir, file, out] = process.argv.slice(1);
const lines = [{ schema: 1, id: 1, method: "initialize", params: { workspaceRoots: [dir], clientName: "text-fixes", clientVersion: "1", analysisMode: "graph-v2" } },
  { schema: 1, id: 2, method: "analyze", params: { roots: [dir + "/" + file] } },
  { schema: 1, id: 3, method: "shutdown", params: {} }];
fs.writeFileSync(out, lines.map((l) => JSON.stringify(l)).join("\n") + "\n");
' "$output_directory/work" "$1" "$output_directory/$2.jsonl"
    "$compiler" analyze --stdio < "$output_directory/$2.jsonl" > "$output_directory/$2.out" 2> "$output_directory/$2.err" || fail "the editor service failed" "$output_directory/$2.err"
}
analyze main.ab main
node -e '
const fs = require("fs");
const answers = fs.readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse);
const fail = (message) => { console.error("editor: " + message); process.exit(1); };
const document = answers.find((a) => a.id === 2).result.documents.find((d) => d.uri.endsWith("/main.ab"));
const errors = document.diagnostics.filter((d) => (d.code || "").startsWith("E_"));
if (errors.length !== 4 || errors.some((d) => !d.message.includes("string.interpolation:"))) fail("not four template errors: " + JSON.stringify(errors.map((d) => d.message)));
if (errors.some((d) => !(d.help || []).some((h) => h.includes("implements `Text`")))) fail("an error without the help: " + JSON.stringify(errors.map((d) => d.help)));
const seen = new Set();
const edits = [];
for (const d of errors) {
  const fixes = d.fixes || [];
  if (fixes.length !== 1 || fixes[0].kind !== "replace" || !fixes[0].title.startsWith("Implement Text for ")) fail("fix: " + JSON.stringify(fixes));
  for (const e of fixes[0].edits) {
    const key = e.range.start + ":" + e.newText;
    if (seen.has(key)) continue;
    seen.add(key);
    edits.push(e);
  }
}
const methods = edits.filter((e) => e.newText.includes("fun text(): string = "));
const wanted = [
  "fun text(): string = \"P(x=${x}, y=${y})\"",
  "fun text(): string = \"Item(name=${name}, count=${count}, color=${color}, ok=${ok})\"",
  "fun text(): string = \"Vault(label=${label})\"",
];
if (methods.length !== 3 || !wanted.every((w) => methods.some((e) => e.newText.includes(w)))) fail("methods: " + JSON.stringify(methods.map((e) => e.newText)));
if (edits.filter((e) => e.newText.startsWith(" : Text")).length !== 3 || edits.filter((e) => e.newText.startsWith(" : Text {")).length !== 3) fail("not three conformances: " + JSON.stringify(edits.map((e) => e.newText)));
if (edits.filter((e) => e.newText === "import \"abla/text/render\"\n").length !== 1) fail("not one import");
edits.sort((a, b) => b.range.start - a.range.start);
let edited = Buffer.from(document.text);
for (const e of edits) edited = Buffer.concat([edited.subarray(0, e.range.start), Buffer.from(e.newText), edited.subarray(e.range.end)]);
fs.writeFileSync(process.argv[2], edited);
' "$output_directory/main.out" "$output_directory/fixed.ab" || fail "the editor's text fixes differ"
"$compiler" build "$output_directory/fixed.ab" -o "$output_directory/fixed" --no-cache > "$output_directory/fixed.log" 2>&1 || fail "the fixed program did not build" "$output_directory/fixed.log"
set +e; "$output_directory/fixed" > "$output_directory/fixed.txt" 2>&1; status=$?; set -e
expected=$'P(x=1, y=2) and P(x=3, y=4)\nitem: Item(name=pen, count=3, color=Green, ok=true)\nVault(label=v)'
[[ $status -eq 42 && $(cat "$output_directory/fixed.txt") == "$expected" ]] || fail "the fixed program exited $status and printed $(cat "$output_directory/fixed.txt")"
(cd "$project_root/tests/cases/text-fixes" && "$compiler" build ast_equal.ab -o "$output_directory/ast_equal" --no-cache) > "$output_directory/ast.log" 2>&1 || fail "ast_equal did not build" "$output_directory/ast.log"
result=$("$output_directory/ast_equal" "$output_directory/work/main.ab" "$output_directory/fixed.ab") || fail "the trees differ: $result"
[[ $result == "same 3 0" ]] || fail "expected 3 classes made Text, got: $result"
analyze skipped.ab skipped
node -e '
const fs = require("fs");
const answers = fs.readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse);
const fail = (message) => { console.error("skipped: " + message); process.exit(1); };
const document = answers.find((a) => a.id === 2).result.documents.find((d) => d.uri.endsWith("/skipped.ab"));
const errors = document.diagnostics.filter((d) => (d.code || "").startsWith("E_") && d.message.includes("string.interpolation:"));
const fixes = errors.flatMap((d) => (d.fixes || []).map((f) => f.title));
if (errors.length !== 5) fail("not five template errors: " + JSON.stringify(errors.map((d) => d.message)));
if (fixes.length !== 1 || fixes[0] !== "Declare Texted : Text") fail("fixes: " + JSON.stringify(fixes));
' "$output_directory/skipped.out" || fail "the skipped classes differ"
echo "text-fixes: a class in a template has the help and a fix that makes it a Text (the fields a template can insert) with the import; a generic class, a resource, an array and a nullable get none; one with a text gets only `: Text`"
