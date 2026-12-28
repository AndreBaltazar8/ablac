#!/usr/bin/env bash
# The doc-example suite runs the tour's Abla blocks. This checks that their real source files match,
# including helper modules, then compiles and executes the documented REPL session.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler=$PWD/$compiler
out=$root/build/tour-check
mkdir -p "$out"
count=0
for doc in docs/tour/*.md; do
    blocks=$out/$(basename "$doc" .md)
    mkdir -p "$blocks"
    : > "$blocks/index"
    awk -v out="$blocks" '
        !inside && /^```/ {
            inside=1; info=substr($0,4); abla=(info ~ /^abla / && info !~ /(^| )fragment( |$)/); n++
            if (abla) {
                source=""; split(info, words, " ")
                for (i in words) if (words[i] ~ /^source=/) source=substr(words[i],8)
                print n " " source > (out "/index")
                file=out "/" n; printf "" > file
            }
            next
        }
        inside && /^```[[:space:]]*$/ {inside=0; if (abla) close(file); next}
        inside && abla {print > file}
    ' "$doc"
    while read -r number source; do
        [[ -n $source ]] || { echo "tour: $doc has an Abla block without source=" >&2; exit 1; }
        cmp "$blocks/$number" "$(dirname "$doc")/$source" || { echo "tour: $doc differs from $source" >&2; exit 1; }
        count=$((count + 1))
    done < "$blocks/index"
done
[[ $count == 41 ]] || { echo "tour: expected 41 source blocks, got $count" >&2; exit 1; }
# The tour promises a runnable cancellation example. Race the cancellation
# request against workers taking the job and going back to sleep.
grep -Fq 'concurrency.md#cooperative-cancellation' docs/tour/11-concurrency.md
awk '/^### Stopping workers in a transaction$/ { section=1; next }
     /^##/ { section=0 }
     section && /^```abla$/ { code=1; next }
     code && /^```$/ { exit }
     code { print }' docs/concurrency.md > "$out/cancellation.ab"
[[ -s $out/cancellation.ab ]] || { echo 'tour: missing cooperative cancellation example' >&2; exit 1; }
"$compiler" build "$out/cancellation.ab" --fast -o "$out/cancellation"
for _ in {1..10}; do
    ABLA_MAX_SECONDS=15 "$root/tools/run-limited.sh" "$out/cancellation" > "$out/cancellation.out"
    grep -Fxq 'total 49' "$out/cancellation.out"
done

# Keep the visible transcript tied to the actual REPL input as well.
awk '/^```text$/ {inside=1; next} inside && /^```$/ {inside=0; next} inside {print}' docs/tour/13-repl.md > "$out/repl.input"
cmp "$out/repl.input" tests/cases/tour/repl.in
ABLA_MAX_MEMORY_MB=3072 ABLA_MAX_SECONDS=180 "$root/tools/run-limited.sh" "$compiler" repl \
    < tests/cases/tour/repl.in > "$out/repl.stdout" 2> "$out/repl.stderr"
printf 'abla> defined\nabla> 42\nabla> ' > "$out/repl.expected"
cmp "$out/repl.expected" "$out/repl.stdout"
[[ ! -s $out/repl.stderr ]] || { cat "$out/repl.stderr" >&2; exit 1; }
echo "tour: $count source blocks match; REPL stdout and successful exit checked"
awk '/^```text source=repl-load.in$/ {inside=1; next} inside && /^```$/ {inside=0; next} inside {print}' \
    docs/tour/13-repl.md > "$out/repl-load.input"
cmp "$out/repl-load.input" tests/cases/tour/repl-load.in
case "$(uname -s)-$(uname -m)" in
    Linux-x86_64|Darwin-arm64|Darwin-x86_64)
        ABLA_MAX_MEMORY_MB=3072 ABLA_MAX_SECONDS=180 "$root/tools/run-limited.sh" "$compiler" repl \
            < "$out/repl-load.input" > "$out/repl-load.stdout" 2> "$out/repl-load.stderr"
        printf 'abla> loaded 1 declarations from tests/cases/tour/pricing.ab\nabla> 240\nabla> ' > "$out/repl-load.expected"
        cmp "$out/repl-load.expected" "$out/repl-load.stdout"
        [[ ! -s $out/repl-load.stderr ]] || { cat "$out/repl-load.stderr" >&2; exit 1; }
        echo 'tour: live REPL load and output checked'
        ;;
esac

# Exercise the exact UTF-8 bridge in the browser guide, including on machines
# without a browser. Use a fresh directory so a missing module can't pass.
badge="$out/badge"
rm -rf "$badge"
mkdir -p "$badge"
for file in badge.ab build.ab score.json index.html page.js check.mjs; do
    awk -v file="$file" '
        inside && /^```$/ {exit}
        inside {print}
        $2 == "file=" file || (file=="build.ab" && $1=="```abla" && $2=="run") {inside=1}
    ' docs/browser.md >"$badge/$file"
done
(
    cd "$badge"
    echo '{"type":"module"}' >package.json
    "$compiler" build build.ab --fast -o build-badge --wasm-imports
    node check.mjs >actual
    printf 'Zoë 🎈: 41\n42\nZoë 🎈\n' >expected
    cmp expected actual
)

# Serve the exact HTML from both guides on loopback.
for name in google-chrome google-chrome-stable chromium chromium-browser; do
    if chrome=$(command -v "$name"); then
        page="$out/browser"
        mkdir -p "$page"
        rm -f "$page/split.wasm"
        cp tests/cases/tour/share{,-build}.ab "$page/"
        awk '/^```html file=index.html$/ {inside=1; next} inside && /^```$/ {exit} inside' \
            docs/tour/12-targets.md > "$page/index.html"
        (cd "$page" && "$compiler" build share-build.ab --fast -o split-build)
        cp tests/cases/tour/share.mjs "$page/"
        node tools/wasm-threads/browser.mjs "$chrome" "$page" share.mjs --page-host --no-isolation
        cp tests/cases/tour/check-badge.mjs "$badge/"
        node tools/wasm-threads/browser.mjs "$chrome" "$badge" check-badge.mjs --page-host --no-isolation
        break
    fi
done

# Build the extra exports from the guide, keeping the first page unchanged.
extra="$out/browser-data"
rm -rf "$extra"
mkdir -p "$extra"
cp "$badge"/{package.json,build.ab} "$extra/"
{
    printf 'import "abla/json"\nimport "abla/memory"\n'
    cat "$badge/badge.ab"
    awk '/^@export\("(labels|used)"\)/ {copy=1} /^```$/ {copy=0} copy' docs/browser.md
} >"$extra/badge.ab"
awk '/^@wasmImport\("page"\)/ {copy=1} /^```$/ {copy=0} copy' docs/browser.md >"$extra/callback.ab"
(
    cd "$extra"
    "$compiler" build build.ab --fast -o driver
    node --input-type=module <<'JS'
import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
import {load} from "./badge.js";
const guest = await load(await readFile("badge.wasm"));
guest.badge("Zoë 🎈", 41);
for (const names of [[], ["Zoë", "A, B", "🎈", "one\ntwo"]])
    assert.deepEqual(JSON.parse(guest.labels(JSON.stringify(names))), names.map(n => "Hi " + n));
assert.equal(guest.labels('[1]'), "null");
assert.ok(guest.used() >= 0);
assert.equal(guest.lastPlayer(), "Zoë 🎈");
JS
    mv callback.ab badge.ab
    sed 's/, javascript = true//' build.ab >raw.ab
    "$compiler" build raw.ab --fast --wasm-imports -o driver >imports 2>&1
    grep -F 'page.bonus' imports >/dev/null
    node --input-type=module <<'JS'
import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
const module = await WebAssembly.compile(await readFile("badge.wasm"));
assert.deepEqual(WebAssembly.Module.imports(module), [{module:"page", name:"bonus", kind:"function"}]);
const instance = await WebAssembly.instantiate(module, {page: {bonus: n => n + 2n}});
assert.equal(instance.exports.adjust(39n), 42n);
JS
)
