#!/usr/bin/env bash
set -euo pipefail
unset ABLA_TEST_FAST_BUILDS
cd "$(dirname "$0")/.."
compiler=${1:-build/ablac}
cases=tests/cases/map-add-to
out=build/map-add-to
mkdir -p "$out"
fail() { echo "map.addTo: $*" >&2; exit 1; }
for name in main other; do
    expected='42 42 42'
    if [[ $name == other ]]; then expected='118 118'; fi
    src="$cases/$name.ab"
    for mode in interp jit auto; do
        ABLA_COMPILE_EVAL=$mode "$compiler" build --fast --no-cache "$src" -o "$out/$name"
        [[ $("$out/$name") == "$expected" ]] || fail "$name ($mode)"
    done
    [[ $("$compiler" run "$src") == "$expected" ]] || fail "$name (run)"
    "$compiler" build "$src" -o "$out/$name"
    [[ $(ABLA_GC_STRESS=1 ABLA_GC_POISON=1 "$out/$name") == "$expected" ]] || fail "$name (release)"
    "$compiler" build --target wasm32-wasi "$src" -o "$out/$name.wasm"
    [[ $(wasmtime "$out/$name.wasm") == "$expected" ]] || fail "$name (Wasm)"
done
# What `set` gives back in each instance of a generic (the other instances once read a missing value): every way a program runs.
for name in map-set-generic map-set-generic-nested; do
    src="tests/cases/modules/$name.ab"
    expected=$(cat "$cases/$name.out")
    [[ $("$compiler" run "$src") == "$expected" ]] || fail "$name (run)"
    "$compiler" build --fast --no-cache "$src" -o "$out/$name"
    [[ $("$out/$name") == "$expected" ]] || fail "$name (--fast)"
    "$compiler" build --no-cache "$src" -o "$out/$name"
    [[ $(ABLA_GC_STRESS=1 ABLA_GC_POISON=1 "$out/$name") == "$expected" ]] || fail "$name (release)"
    "$compiler" build --no-cache --target wasm32-wasi "$src" -o "$out/$name.wasm"
    [[ $(wasmtime "$out/$name.wasm") == "$expected" ]] || fail "$name (Wasm)"
done
"$compiler" build --fast "$cases/threads.ab" -o "$out/threads"
"$out/threads" || fail threads
refuse() {
    local src=$1
    shift
    if "$compiler" check "$src" >"$out/error" 2>&1; then fail "accepted $src"; fi
    for message in "$@"; do
        grep -Fq "$message" "$out/error" || { cat "$out/error"; fail "missing $message"; }
    done
}
refuse "$cases/wrong.ab" 'requires a map with `int` values' map.addTo.delta:string map.addTo.key:i64:string map.addTo.arity
refuse "$cases/borrowed.ab" ownership.borrow-mutation:map.addTo:m
refuse "$cases/region.ab" region.escape:map.addTo.key
refuse "$cases/save.ab" region.call-retention:save
refuse "$cases/extension.ab" map.addTo-extension 'Choose another name'
for method in set addTo; do
    sed "s/\.addTo(/.$method(/g" "$cases/keys.ab" >"$out/keys.ab"
    refuse "$out/keys.ab" map.key-type:Color map.key-type:User map.key-type:Hashed
    if [[ $(uname -s) == Linux ]]; then
        sed "s/f\.addTo(/f.$method(/" "$cases/frozen.ab" >"$out/frozen.ab"
        "$compiler" build --fast "$out/frozen.ab" -o "$out/frozen"
        status=0
        tools/run-limited.sh "$out/frozen" >"$out/$method.log" 2>&1 || status=$?
        [[ $status != 0 ]] && grep -qx before "$out/$method.log" && ! grep -qx after "$out/$method.log" ||
            fail "$method on a frozen map"
        if [[ $method == set ]]; then reference=$status; else [[ $reference == "$status" ]] || fail 'frozen status'; fi
    fi
done
echo 'map.addTo: counts, order, extensions and mutation checks pass'
