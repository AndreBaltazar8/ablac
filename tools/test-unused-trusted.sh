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
for name in addressOf firstByte defaultAddress pointerIdentity markClosed 'Probe.peek' passthrough; do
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
# The editor shows opt-in hints and exact keyword removals. A real trusted-only use silences the hint.
editor="$output_directory/editor"
rm -rf "$editor.d"; mkdir -p "$editor.d"
cp "$project_root/tests/cases/unused-trusted/main.ab" "$project_root/tests/cases/unused-trusted/private.ab" "$editor.d/"
for on in true false mutant opaque; do
    node -e '
const fs = require("fs");
const [dir, out, on] = process.argv.slice(1);
const params = { workspaceRoots: [dir], clientName: "unused-trusted", clientVersion: "1", analysisMode: "graph-v2" };
if (on !== "false") params.unusedTrusted = true;
const main = dir + "/main.ab";
const lines = [{ schema: 1, id: 1, method: "initialize", params }];
if (on === "mutant" || on === "opaque") {
    const source = fs.readFileSync(main, "utf8");
    const text = on === "mutant"
        ? source.replace("trusted fun plain(x: int): int = x + 1",
            "trusted fun plain(x: int): int = nativePointerAddress(nativePointerFromAddress(x))")
        : source + "\ntrusted fun unexpanded(): int = $nothing[42]\n";
    if (text === source) throw new Error("test overlay did not change");
    lines.push({ schema: 1, id: 4, method: "document/open",
        params: { uri: "file://" + main, version: 1, text } });
}
lines.push({ schema: 1, id: 2, method: "analyze", params: { roots: [main] } },
    { schema: 1, id: 3, method: "shutdown", params: {} });
fs.writeFileSync(out, lines.map((l) => JSON.stringify(l)).join("\n") + "\n");
' "$editor.d" "$editor-$on.jsonl" "$on"
    "$compiler" analyze --stdio < "$editor-$on.jsonl" > "$editor-$on.out" 2> "$editor-$on.err" || fail "the editor service failed" "$editor-$on.err"
done
node -e '
const assert = require("node:assert/strict");
const fs = require("fs");
const { fileURLToPath } = require("node:url");
function documents(path) {
    return fs.readFileSync(path, "utf8").trim().split("\n").map(JSON.parse)
        .find((a) => a.id === 2).result.documents;
}
function hints(document) {
    return document.diagnostics.filter((d) => d.code === "W_TRUSTED_UNUSED");
}
const ordinary = documents(process.argv[1]);
assert.equal(ordinary.flatMap(hints).length, 4);
for (const document of ordinary) {
    for (const hint of hints(document)) {
        const source = Buffer.from(fs.readFileSync(fileURLToPath(document.uri)));
        assert.equal(hint.severity, "hint");
        assert.ok(!hint.message.includes("__abla_module_"), hint.message);
        assert.equal(source.subarray(hint.range.start, hint.range.end).toString(), "trusted");
        assert.equal(hint.fixes.length, 1);
        const [edit] = hint.fixes[0].edits;
        assert.equal(edit.range.start, hint.range.start);
        assert.match(source.subarray(edit.range.start, edit.range.end).toString(), /^trusted[ \t]*$/);
        assert.equal(edit.newText, "");
    }
}
const opaque = documents(process.argv[3]);
assert.equal(opaque.flatMap(hints).length, 4);
assert.ok(opaque.flatMap((document) => document.diagnostics).some((diagnostic) =>
    diagnostic.code === "W_SUBPARSER_NOT_EXPANDED"), "test did not include opaque syntax");
const mutant = documents(process.argv[2]);
assert.equal(mutant.flatMap(hints).length, 3);
assert.ok(mutant.flatMap(hints).every((hint) => !hint.message.includes("`plain`")));
assert.ok(mutant.flatMap((document) => document.diagnostics).every((diagnostic) =>
    diagnostic.severity === "hint" || diagnostic.severity === "warning"), JSON.stringify(mutant));
' "$editor-true.out" "$editor-mutant.out" "$editor-opaque.out" || fail "the editor hints, fix ranges or mutant differ" "$editor-true.out"
! grep -q '"W_TRUSTED_UNUSED"' "$editor-false.out" || fail "the editor warned without the option" "$editor-false.out"

"$compiler" fix --only W_TRUSTED_UNUSED --write "$editor.d/main.ab" "$editor.d/private.ab" > "$editor-fix.out" 2>&1 ||
    fail "the explicit quick fix failed" "$editor-fix.out"
grep -qF 'private @inline /* audit note */ fun hidden' "$editor.d/private.ab" ||
    fail "the fix changed the visibility, annotation or comment" "$editor.d/private.ab"
for name in plain callsTrusted size; do
    ! grep -qF "trusted fun $name" "$editor.d/main.ab" || fail "the fix missed $name" "$editor-fix.out"
done
"$compiler" build "$editor.d/main.ab" -o "$output_directory/fixed" --no-cache > "$editor-build.out" 2>&1 ||
    fail "the edited sources did not build" "$editor-build.out"
echo "unused-trusted: opt-in compiler warning, editor hint, exact removals and real-use mutant"
