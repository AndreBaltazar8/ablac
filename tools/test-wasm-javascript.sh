#!/usr/bin/env bash
# The opt-in guest ABI keeps multiple results live, and reports a trap
# separately from stderr. No JS generator is needed to exercise this layer.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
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
    # Same input, cache and output path. Never allow the JS target to
    # satisfy the default build's capability check.
    if build ''; then echo 'ordinary Wasm accepted string exports' >&2; exit 1; fi
    grep -F 'E_EXPORT_TARGET_CAPABILITY' "$dir/log" >/dev/null || { cat "$dir/log"; exit 1; }
done
if build ', javascript = true, threads = true'; then echo 'threaded bindings accepted' >&2; exit 1; fi
grep -F 'require a single-threaded Wasm module' "$dir/log" >/dev/null || { cat "$dir/log"; exit 1; }
echo 'wasm javascript: owned string results, panic callback and target isolation ok'
