#!/usr/bin/env bash
# The analysis service's `format` method (capability format-v1), which abla-lsp's Format Document calls, gives exactly what
# `ablac fmt` gives: both call bootstrapFormat. For the formatter's corpus and a few real standard library files, at the
# default width and at 60, the service's text equals `ablac fmt -`'s output byte for byte, by `text` and by an open
# document's `uri`. Text that does not parse is refused by both (fmt with a failure status, the service with
# format_refused), never formatted in part; formatted text comes back unchanged with `changed` false; a width outside
# 40..240 and a request with neither text nor an open document's uri are invalid_params.
set -euo pipefail
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
compiler=${1:-$project_root/build/ablac}
[[ $compiler == /* ]] || compiler="$project_root/$compiler"
cd "$project_root"
out=$project_root/build/analysis-format
rm -rf "$out"
mkdir -p "$out"
fail() { echo "analysis format: $1" >&2; exit 1; }

files=(tests/cases/formatter/*.input.ab stdlib/abla/text/entry.ab stdlib/abla/json/entry.ab src/formatter_cli.ab)
broken=$out/broken.ab
printf 'fun broken(: int = 1\n' > "$broken"
# The expected outputs: ablac fmt, at each width.
for width in 100 60; do
    for file in "${files[@]}"; do
        name=$(tr '/' '_' <<< "$file")
        "$compiler" fmt --width "$width" - < "$file" > "$out/$name.$width" ||
            fail "ablac fmt --width $width refused $file"
    done
done
status=0
"$compiler" fmt - < "$broken" > /dev/null 2> "$out/broken.stderr" || status=$?
((status != 0)) || fail "ablac fmt formatted text that does not parse"

# The requests: one session, every file by text at both widths, the first by an open document's uri, then the refusals.
node - "$out/requests.jsonl" "$broken" "${files[@]}" <<'EOF'
const fs = require("node:fs");
const [target, broken, ...files] = process.argv.slice(2);
const lines = [{ schema: 1, id: 1, method: "initialize", params: { workspaceRoots: [], clientName: "format-test", clientVersion: "1",
  analysisMode: "graph-v1" } }];
let id = 1;
for (const width of [100, 60]) {
  for (const file of files) lines.push({ schema: 1, id: ++id, method: "format", params: { text: fs.readFileSync(file, "utf8"), width } });
}
lines.push({ schema: 1, id: ++id, method: "document/open", params: { uri: "file:///tmp/abla-format-open.ab", version: 1,
  text: fs.readFileSync(files[0], "utf8") } });
lines.push({ schema: 1, id: ++id, method: "format", params: { uri: "file:///tmp/abla-format-open.ab" } });
lines.push({ schema: 1, id: ++id, method: "format", params: { text: fs.readFileSync(broken, "utf8") } });
lines.push({ schema: 1, id: ++id, method: "format", params: { text: "fun main: int = 0\n", width: 30 } });
lines.push({ schema: 1, id: ++id, method: "format", params: { uri: "file:///tmp/abla-format-not-open.ab" } });
lines.push({ schema: 1, id: ++id, method: "format", params: {} });
lines.push({ schema: 1, id: ++id, method: "shutdown", params: {} });
fs.writeFileSync(target, lines.map((line) => JSON.stringify(line)).join("\n") + "\n");
EOF
"$compiler" analyze --stdio < "$out/requests.jsonl" > "$out/responses.jsonl" 2> "$out/service.stderr" ||
    fail "the analysis service failed: $(tail -3 "$out/service.stderr")"

node - "$out" "${files[@]}" <<'EOF'
const fs = require("node:fs");
const [out, ...files] = process.argv.slice(2);
const responses = fs.readFileSync(`${out}/responses.jsonl`, "utf8").trim().split("\n").map((line) => JSON.parse(line));
const byId = new Map(responses.map((response) => [response.id, response]));
const fail = (message) => { console.error(`analysis format: ${message}`); process.exit(1); };
if (!byId.get(1)?.result?.capabilities?.includes("format-v1")) fail("initialize does not offer format-v1");
let id = 1;
let changed = 0;
for (const width of [100, 60]) {
  for (const file of files) {
    const response = byId.get(++id);
    if (response?.result === undefined) fail(`${file} at width ${width}: ${JSON.stringify(response?.error)}`);
    const expected = fs.readFileSync(`${out}/${file.replaceAll("/", "_")}.${width}`, "utf8");
    if (response.result.text !== expected) fail(`${file} at width ${width}: the service's text differs from ablac fmt's`);
    const source = fs.readFileSync(file, "utf8");
    if (response.result.changed !== (expected !== source)) fail(`${file} at width ${width}: changed is ${response.result.changed}`);
    if (response.result.changed) changed += 1;
  }
}
if (changed === 0) fail("no file needed formatting: the comparison shows nothing");
id += 1; // document/open
const opened = byId.get(++id);
if (opened?.result?.text !== fs.readFileSync(`${out}/${files[0].replaceAll("/", "_")}.100`, "utf8")) {
  fail(`formatting the open document by uri: ${JSON.stringify(opened?.error)}`);
}
const refused = byId.get(++id);
if (refused?.error?.code !== "format_refused" || !/syntax errors/.test(refused.error.message) || refused.result !== undefined) {
  fail(`text that does not parse was not refused: ${JSON.stringify(refused)}`);
}
for (const what of ["a width of 30", "a uri that is not open", "no text and no uri"]) {
  const response = byId.get(++id);
  if (response?.error?.code !== "invalid_params") fail(`${what} is not invalid_params: ${JSON.stringify(response)}`);
}
console.log(`analysis format: ${files.length} files at widths 100 and 60 match ablac fmt (${changed} reformatted), by text and by uri; ` +
  "text that does not parse is refused by both, bad widths and missing documents are invalid_params");
EOF
