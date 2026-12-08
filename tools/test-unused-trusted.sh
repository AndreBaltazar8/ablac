#!/usr/bin/env bash
# W_TRUSTED_UNUSED, opt-in (--warn-unused-trusted): a `trusted fun` (or method) whose body uses nothing that needs trust is named; one that
# calls a trusted-only function or a trusted extern, writes a trusted-only class's field is not, and a
# call of another trusted function needs no trust. Without the flag nothing is reported.
set -euo pipefail
compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/unused-trusted"
mkdir -p "$output_directory"
fail() { echo "unused-trusted: $1"; [[ -f ${2:-} ]] && cat "$2"; exit 1; }
log="$output_directory/warn.log"
"$compiler" build "$project_root/tests/cases/unused-trusted/main.ab" -o "$output_directory/program" --no-cache --warn-unused-trusted > "$log" 2>&1 ||
    fail "the case did not build" "$log"
count=$(grep -c 'warning\[W_TRUSTED_UNUSED\]' "$log" || true)
[[ $count == 4 ]] || fail "$count warnings, not 4" "$log"
# (`hidden` is private to tests/cases/unused-trusted/private.ab: named as written, never by its module-qualified name.)
! grep -q "__abla_module_" "$log" || fail "a warning shows a module-qualified name" "$log"
for name in 'Probe.size' 'plain' 'callsTrusted' 'hidden'; do
    grep -qF -- "\`$name\` is \`trusted\` but uses nothing that needs trust" "$log" || fail "no warning for $name" "$log"
done
for name in addressOf firstByte markClosed 'Probe.peek'; do
    ! grep -qF -- "\`$name\` is \`trusted\`" "$log" || fail "$name is named but needs trust" "$log"
done
plain="$output_directory/plain.log"
"$compiler" build "$project_root/tests/cases/unused-trusted/main.ab" -o "$output_directory/program" --no-cache > "$plain" 2>&1 || fail "the case did not build" "$plain"
! grep -q W_TRUSTED_UNUSED "$plain" || fail "a warning without --warn-unused-trusted" "$plain"
set +e
"$output_directory/program"
status=$?
set -e
[[ $status -eq 22 ]] || fail "the program exited with $status, not 22"
# The editor's analysis (initialize `unusedTrusted`): the same four, as warnings (named as written), and none without the option.
editor="$output_directory/editor"
rm -rf "$editor.d"; mkdir -p "$editor.d"
cp "$project_root/tests/cases/unused-trusted/main.ab" "$project_root/tests/cases/unused-trusted/private.ab" "$editor.d/"
for on in true false; do
    node -e '
const fs = require("fs");
const [dir, out, on] = process.argv.slice(1);
const params = { workspaceRoots: [dir], clientName: "unused-trusted", clientVersion: "1", analysisMode: "graph-v2" };
if (on === "true") params.unusedTrusted = true;
const lines = [{ schema: 1, id: 1, method: "initialize", params },
  { schema: 1, id: 2, method: "analyze", params: { roots: [dir + "/main.ab"] } },
  { schema: 1, id: 3, method: "shutdown", params: {} }];
fs.writeFileSync(out, lines.map((l) => JSON.stringify(l)).join("\n") + "\n");
' "$editor.d" "$editor-$on.jsonl" "$on"
    "$compiler" analyze --stdio < "$editor-$on.jsonl" > "$editor-$on.out" 2> "$editor-$on.err" || fail "the editor service failed" "$editor-$on.err"
done
node -e '
const fs = require("fs");
const answers = fs.readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse);
const documents = answers.find((a) => a.id === 2).result.documents;
const warned = documents.flatMap((d) => d.diagnostics).filter((d) => d.code === "W_TRUSTED_UNUSED");
if (warned.length !== 4 || warned.some((d) => d.severity !== "warning" || d.message.includes("__abla_module_"))) { console.error("editor: " + JSON.stringify(warned)); process.exit(1); }
' "$editor-true.out" || fail "the editor's unused-trusted warnings differ" "$editor-true.out"
! grep -q '"W_TRUSTED_UNUSED"' "$editor-false.out" || fail "the editor warned without the option" "$editor-false.out"
echo "unused-trusted: a trusted function that needs no trust is named (also in the editor's analysis, with unusedTrusted), one that does is not"
