#!/usr/bin/env bash
# Diagnostics with a second place (docs/diagnostics.md, `note:` lines): a duplicate names where the name is first declared
# (in the same file or the same function), a name two imported modules declare names both declarations, a trusted-only use names the standard library
# declaration, a region escape names the variable that outlives the region, a change to a loop's element names the loop,
# and a stored borrow names the parameter it comes from. The command line prints each note with its `-->` place; the
# editor's analysis gives the same places as the diagnostic's `related` entries, by uri and by the UTF-8 range of the
# name or declaration there.
set -euo pipefail
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
compiler=${1:-$project_root/build/ablac}
[[ $compiler == /* ]] || compiler="$project_root/$compiler"
cd "$project_root"
cases=tests/cases/diagnostic-related
out=$project_root/build/diagnostic-related
rm -rf "$out"
mkdir -p "$out"
fail() { echo "diagnostic related: $1" >&2; exit 1; }

# The command line: each case fails to build, with the note (an extended regular expression for the whole line after
# `note: `) and its place on the lines after it (the record, then `-->`).
build() {
    local name=$1 source=$2
    set +e
    "$compiler" build "$source" -o "$out/$name" --fast > "$out/$name.log" 2>&1
    local status=$?
    set -e
    ((status != 0)) || fail "$name built: $(head -5 "$out/$name.log")"
}
expect_note() {
    local name=$1 note=$2 place=$3
    awk -v note="note: $note" -v place="  --> $place" '
        $0 ~ ("^" note "$") { at = NR }
        at && NR > at && NR <= at + 2 && $0 == place { found = 1 }
        END { exit !found }' "$out/$name.log" ||
        fail "$name: no \"note: $note\" at $place: $(grep -A2 '^note:' "$out/$name.log" | head -12)"
}
# An extension is still visible under an import alias. In particular the
# rejected Path method must not change the result type seen inside abla/fs.
cat > "$out/extensions.ab" <<'AB'
import "abla/fs"
import "abla/integer" as numbers
import "abla/csv"
import "abla/csv/file"
import "abla/http"
import "abla/http/json"
import "abla/json"
fun Path.writeTextAtomicResult(contents: string, mode: int = 0o666): bool = true
fun string.parseDigits(): int? = 0
fun CsvReader.rowLine(): int = 0
fun CsvFileReader.rowLine(): int = 0
fun HttpResponse.parseJson(limits: JsonLimits = httpJsonLimits()): JsonParseResult = jsonParse(this.body, limits)
fun main: int = 0
AB
build extensions "$out/extensions.ab"
for name in Path.writeTextAtomicResult string.parseDigits CsvReader.rowLine CsvFileReader.rowLine HttpResponse.parseJson; do
    grep -qF "symbol.duplicate:$name@" "$out/extensions.log" || fail "missing duplicate $name"
done
[[ $(grep -c '^error\[' "$out/extensions.log") == 5 ]] || fail "secondary errors: $(grep '^error' "$out/extensions.log")"
grep -q '^help: rename or remove your extension. An import alias does not hide' "$out/extensions.log" || fail "missing extension help"
if grep -q 'alias one of the imports' "$out/extensions.log"; then fail "aliases do not separate extensions"; fi
sed '/^fun .*\./s/(/Custom(/' "$out/extensions.ab" > "$out/renamed.ab"
"$compiler" --emit-llvm "$out/renamed.ab" >/dev/null

# Both modules can use their own result type while the error is reported.
printf 'fun string.score(): int = 1\nfun a(): int = "a".score()\n' > "$out/a.ab"
printf 'fun string.score(): bool = true\nfun b(): bool = "b".score()\n' > "$out/b.ab"
printf 'fun string.parseDigits(): bool = true\nfun mine(): bool = "1".parseDigits()\n' > "$out/mine.ab"
for order in 'a.ab b.ab' 'b.ab a.ab' 'mine.ab abla/integer' 'abla/integer mine.ab'; do
    printf 'import "%s"\nimport "%s"\nfun main: int = 0\n' "${order% *}" "${order#* }" > "$out/order.ab"
    build order "$out/order.ab"
    [[ $(grep '^detail: symbol.duplicate:' "$out/order.log") == 'detail: symbol.duplicate:string.'* ]] &&
        [[ $(grep -c '^error\[' "$out/order.log") == 1 ]] || fail "$order: $(grep '^error' "$out/order.log")"
    if [[ $order == *mine.ab* ]]; then
        grep -qFx "  --> $out/mine.ab:1:1" "$out/order.log" &&
            grep -qF "source[semantic]:$out/mine.ab:" "$out/order.log" || fail "$order: primary must name mine.ab"
    fi
done

build duplicates "$cases/duplicates.ab"
expect_note duplicates '`twice` is first declared here' "$cases/duplicates.ab:2:1"
expect_note duplicates 'the parameter `count` is declared here' "$cases/duplicates.ab:5:12"
expect_note duplicates '`value` is first declared here' "$cases/duplicates.ab:11:5"
build modules "$cases/modules/main.ab"
expect_note modules '`shared` is declared in `[^`]*other.ab` here' "$cases/modules/other.ab:1:1"
expect_note modules '`shared` is declared in `[^`]*again.ab` here' "$cases/modules/again.ab:1:1"
build trusted "$cases/trusted.ab"
grep -q '^note: `nativePointerAddress` is declared trusted-only here$' "$out/trusted.log" ||
    fail "trusted: no note on the declaration: $(head -8 "$out/trusted.log")"
grep -A2 '^note: `nativePointerAddress` is declared trusted-only here$' "$out/trusted.log" | grep '^  --> .*stdlib/abla/unsafe/memory/raw/' >/dev/null ||
    fail "trusted: the note's place is not in abla/unsafe/memory/raw: $(grep -A2 '^note:' "$out/trusted.log")"
build region "$cases/region.ab"
expect_note region 'stored into `escaped`, which outlives the region; it is declared here' "$cases/region.ab:3:5"
build loop "$cases/loop.ab"
expect_note loop '`row` is borrowed from the loop here' "$cases/loop.ab:3:5"
build borrow "$cases/borrow.ab"
expect_note borrow 'the value is borrowed through the parameter `ticket`, declared here' "$cases/borrow.ab:4:10"
for example in parameter default; do
    build "$example" "$cases/$example.ab"
    expect_note "$example" '`input` is a borrowed parameter; it is declared here' "$cases/$example.ab:3:5"
done

# The analysis service: the same places as `related`, each by its document's uri and a range that starts at the place.
node - "$out/requests.jsonl" "$project_root/$cases" <<'EOF'
const fs = require("node:fs");
const path = require("node:path");
const [target, cases] = process.argv.slice(2);
const lines = [{ schema: 1, id: 1, method: "initialize", params: { workspaceRoots: [], clientName: "related-test", clientVersion: "1",
  analysisMode: "graph-v1" } }];
let id = 1;
for (const name of ["duplicates.ab", "modules/main.ab", "trusted.ab", "region.ab", "loop.ab", "borrow.ab", "parameter.ab", "default.ab"]) {
  const file = path.join(cases, name);
  lines.push({ schema: 1, id: ++id, method: "document/open", params: { uri: `file://${file}`, version: 1, text: fs.readFileSync(file, "utf8") } });
  lines.push({ schema: 1, id: ++id, method: "analyze", params: { roots: [file], fields: ["diagnostics"] } });
  lines.push({ schema: 1, id: ++id, method: "document/close", params: { uri: `file://${file}` } });
}
lines.push({ schema: 1, id: ++id, method: "shutdown", params: {} });
fs.writeFileSync(target, lines.map((line) => JSON.stringify(line)).join("\n") + "\n");
EOF
"$compiler" analyze --stdio < "$out/requests.jsonl" > "$out/responses.jsonl" 2> "$out/service.stderr" ||
    fail "the analysis service failed: $(tail -3 "$out/service.stderr")"

node - "$out/responses.jsonl" "$project_root/$cases" <<'EOF'
const fs = require("node:fs");
const path = require("node:path");
const { fileURLToPath } = require("node:url");
const [responses, cases] = process.argv.slice(2);
const fail = (message) => { console.error(`diagnostic related: ${message}`); process.exit(1); };
const answers = fs.readFileSync(responses, "utf8").trim().split("\n").map((line) => JSON.parse(line)).filter((answer) => answer.result?.documents);
// Every related entry of every diagnostic of the analyzed file, with the text its range starts at.
const related = (name) => {
  const file = path.join(cases, name);
  const answer = answers.find((candidate) => candidate.result.documents.some((document) => fileURLToPath(document.uri) === file &&
    (document.diagnostics ?? []).length > 0));
  if (answer === undefined) fail(`${name}: no analysis with diagnostics`);
  const document = answer.result.documents.find((candidate) => fileURLToPath(candidate.uri) === file);
  return document.diagnostics.flatMap((diagnostic) => (diagnostic.related ?? []).map((place) => {
    const target = answer.result.documents.find((candidate) => candidate.uri === place.uri);
    const text = target !== undefined ? target.text : fs.readFileSync(fileURLToPath(place.uri), "utf8");
    if (!(place.range.start < place.range.end)) fail(`${name}: an empty related range: ${JSON.stringify(place)}`);
    return { code: diagnostic.code, message: place.message, path: fileURLToPath(place.uri),
      span: Buffer.from(text).subarray(place.range.start, place.range.end).toString(),
      at: Buffer.from(text, "utf8").subarray(place.range.start, place.range.start + 40).toString("utf8") };
  }));
};
const expect = (name, message, file, starts) => {
  const found = related(name);
  const place = found.find((candidate) => message instanceof RegExp ? message.test(candidate.message) : candidate.message === message);
  if (place === undefined) fail(`${name}: no related "${message}": ${JSON.stringify(found)}`);
  if (file !== undefined && place.path !== path.join(cases, file)) fail(`${name}: "${message}" is in ${place.path}, not ${file}`);
  if (!place.at.startsWith(starts)) fail(`${name}: "${message}" starts at ${JSON.stringify(place.at)}, not ${JSON.stringify(starts)}`);
};
expect("duplicates.ab", "`twice` is first declared here", "duplicates.ab", "fun twice(): int = 1");
expect("duplicates.ab", "the parameter `count` is declared here", "duplicates.ab", "count: int");
expect("duplicates.ab", "`value` is first declared here", "duplicates.ab", "val value = 1");
expect("modules/main.ab", /^`shared` is declared in `[^`]*other\.ab` here$/, "modules/other.ab", "fun shared(): int = 1");
expect("modules/main.ab", /^`shared` is declared in `[^`]*again\.ab` here$/, "modules/again.ab", "fun shared(): int = 2");
const trusted = related("trusted.ab").find((place) => place.message === "`nativePointerAddress` is declared trusted-only here");
if (trusted === undefined || !/stdlib\/abla\/unsafe\/memory\/raw\//.test(trusted.path)) fail(`trusted.ab: ${JSON.stringify(related("trusted.ab"))}`);
expect("region.ab", "stored into `escaped`, which outlives the region; it is declared here", "region.ab", "val escaped");
expect("loop.ab", "`row` is borrowed from the loop here", "loop.ab", "for (row in rows)");
expect("borrow.ab", "the value is borrowed through the parameter `ticket`, declared here", "borrow.ab", "ticket: Ticket");
for (const name of ["parameter.ab", "default.ab"]) {
  if (!related(name).some(p => p.span === "input")) fail(name + " note must cover exactly input");
}
console.log("diagnostic related: 11 notes on the command line and in the analysis");
EOF
