#!/usr/bin/env bash
# Check the values from the array, text and checked integer parity probes.
# Run checked arithmetic and frequency counts under WASI when available.
# Usage: tools/test-stdlib-helpers.sh [compiler]
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/stdlib-helpers
rm -rf "$out"
mkdir -p "$out"
run() {
    local name=$1 expected=$2
    { echo 'import "abla/io"'; cat "tests/cases/parity/$name.ab"; echo 'fun main { println(parityValue()) }'; } > "$out/$name.ab"
    "$compiler" build "$out/$name.ab" --fast --no-cache -o "$out/$name" > "$out/$name.log" 2>&1 || { cat "$out/$name.log" >&2; echo "stdlib helpers: $name did not build" >&2; exit 1; }
    local got
    got=$("$out/$name")
    [[ $got == "$expected" ]] || { echo "got: $got" >&2; echo "stdlib helpers: $name printed something else than: $expected" >&2; exit 1; }
}
run checked-int checked
run array-count 0
run array-equality equal
run string-sort sorted
run array-sort stable
cat > "$out/key-panic.ab" <<'ABLA'
import "abla/array/sort"
import "abla/process/exit"
fun main {
    val result = [1, 2, 3].sortedByKey { n ->
        if (n == 2) panic("key stopped at 2")
        n
    }
}
ABLA
"$compiler" build "$out/key-panic.ab" --fast -o "$out/key-panic"
if "$out/key-panic" > "$out/key-panic.log" 2>&1; then exit 1; fi
grep -F 'key stopped at 2' "$out/key-panic.log" >/dev/null || { cat "$out/key-panic.log"; exit 1; }
cat > "$out/objects.ab" <<'EOF'
import "abla/array/equality"
class Item(val id: int)
fun main { val same = [Item(1)].sameElements([Item(1)]) }
EOF
if "$compiler" --emit-llvm "$out/objects.ab" >/dev/null 2>"$out/objects.log"; then exit 1; fi
grep -F "sameElementsBy" "$out/objects.log" >/dev/null || { cat "$out/objects.log"; exit 1; }
echo 'fun main { val same = [1].sameElements([1]) }' > "$out/opt-in.ab"
if "$compiler" --emit-llvm "$out/opt-in.ab" >/dev/null 2>"$out/opt-in.log"; then exit 1; fi
grep -F 'import "abla/array/equality"' "$out/opt-in.log" >/dev/null || { cat "$out/opt-in.log"; exit 1; }
if command -v wasmtime >/dev/null; then
    "$compiler" build "$out/checked-int.ab" --target wasm32-wasi --fast -o "$out/checked-int.wasm"
    "$compiler" build "$out/array-count.ab" --target wasm32-wasi --fast --no-cache -o "$out/array-count.wasm"
    counts=$(wasmtime "$out/array-count.wasm")
    [[ $counts == 0 ]] || { echo "array count under WASI: $counts" >&2; exit 1; }
    checked=$(wasmtime "$out/checked-int.wasm")
    [[ $checked == checked ]] || { echo "checked int under WASI: $checked" >&2; exit 1; }
fi
run array-helpers '2 b 2 b 2 -1 18 4 6 8 4 -1 -1 0'
run text-helpers 'int abc file k v=w k=v w none name ada=lovelace true'
echo 'stdlib helpers: checked int arithmetic, countBy, frequencies, filter, count, firstOrNull, indexOfFirst, sum, sumOf, maxOf, minOf, removePrefix, substringBefore and splitOnce give the expected values'
