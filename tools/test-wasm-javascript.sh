#!/usr/bin/env bash
# Exercise both the raw module ABI and its generated JavaScript and TypeScript.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
cd "$(dirname "$0")/.."
mkdir -p build
dir=$(mktemp -d build/wasm-javascript.XXXXXX)
trap 'rm -rf "$dir"' EXIT
cases=tests/cases/wasm-javascript
cp "$cases/guest.ab" "$dir/guest.ab"

build() {
    cat > "$dir/build.ab" <<AB
import "abla/wasm/build"
val built = #wasmBuildModule("badge", "guest.ab", "badge.wasm", fast = $fast, cache = true$1)
fun main: int = if (built) 0 else 1
AB
    "$compiler" build "$dir/build.ab" --fast --cache-dir "$dir/cache" -o "$dir/driver" > "$dir/log" 2>&1
}

for fast in true false; do
    build ', javascript = true' || { cat "$dir/log"; exit 1; }
    node "$cases/check.mjs" "$dir/badge.wasm"
    node "$cases/bindings.mjs" "$dir/badge"
    for suffix in js d.ts; do mv "$dir/badge.$suffix" "$dir/saved.$suffix"; done
    build ', javascript = true' || { cat "$dir/log"; exit 1; }
    for suffix in js d.ts; do cmp "$dir/saved.$suffix" "$dir/badge.$suffix"; done
    # Same input, cache and output path. Never allow the JS target to
    # satisfy the default build's capability check.
    if build ''; then echo 'ordinary Wasm accepted string exports' >&2; exit 1; fi
    grep -F 'E_EXPORT_TARGET_CAPABILITY' "$dir/log" >/dev/null || { cat "$dir/log"; exit 1; }
done
if command -v tsc >/dev/null; then
    cp "$cases/sample.ts" "$dir/"
    tsc --strict --noEmit --target es2020 --module node16 --moduleResolution node16 "$dir/sample.ts"
else
    echo "wasm javascript: TypeScript check skipped (tsc unavailable)"
fi
if build ', javascript = true, threads = true'; then echo 'threaded bindings accepted' >&2; exit 1; fi
grep -F 'require a single-threaded Wasm module' "$dir/log" >/dev/null || { cat "$dir/log"; exit 1; }

fast=true
refuse() {
    rm -f "$dir"/badge.{wasm,js,d.ts}
    if build ', javascript = true'; then echo "accepted $1" >&2; exit 1; fi
    grep -F "$1" "$dir/log" >/dev/null || { cat "$dir/log"; exit 1; }
    [[ ! -e $dir/badge.wasm && ! -e $dir/badge.js && ! -e $dir/badge.d.ts ]]
}
printf '@export("then")\nfun thenExport(): int = 1\n' >"$dir/guest.ab"
refuse "export 'then' conflicts with Promise resolution"
printf '@export("not-valid")\nfun badName(): int = 1\n' >"$dir/guest.ab"
refuse 'E_EXPORT_ANNOTATION'
cat >"$dir/guest.ab" <<'AB'
@wasmImport(["page", "score"])
trusted noescape extern:"c" fun score(): int
@export("current")
fun current(): int = trusted("The host returns a score") { score() }
AB
refuse "unsupported host import 'page.score'"
grep -F 'omit `javascript = true` from `wasmBuildModule` and supply `page.score`' "$dir/log" >/dev/null
build '' || { cat "$dir/log"; exit 1; }
node --input-type=module - "$dir/badge.wasm" <<'JS'
import {readFile} from 'node:fs/promises'
const {instance} = await WebAssembly.instantiate(await readFile(process.argv[2]), {page: {score: () => 42n}})
if (instance.exports.current() !== 42n) throw Error('missing score')
JS
printf '@export("reset")\nfun reset() {}\n' >"$dir/guest.ab"
refuse 'Write the return type after the parameter list. Use `: void`'
printf '@export("reset")\nfun reset(): void {}\n' >"$dir/guest.ab"
build ', javascript = true' || { cat "$dir/log"; exit 1; }
echo 'wasm javascript: string lifetime, panic, bindings, cache and refusals passed'
