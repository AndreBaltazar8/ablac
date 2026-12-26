#!/usr/bin/env bash
# The omitted end uses the previously evaluated receiver, even on a safe call.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
cd "$(dirname "$0")/.."
out=build/slice
mkdir -p "$out"

check() {
    local name=$1 expected=$2 mode
    printf '%s\n%s\n' "$expected" "$expected" >"$out/$name.expected"
    for mode in interp jit auto; do
        set -- --fast
        if [[ $mode == auto ]]; then set --; fi
        ABLA_COMPILE_EVAL=$mode ABLA_COMPILE_EVAL_TRACE=1 "$compiler" build "$@" --no-cache \
            "tests/cases/slice/$name.ab" -o "$out/$name" 2>"$out/$name.$mode.log" ||
            { cat "$out/$name.$mode.log"; exit 1; }
        "$out/$name" >"$out/$name.out"
        cmp "$out/$name.expected" "$out/$name.out"
    done
    "$compiler" build --target wasm32-wasi --fast "tests/cases/slice/$name.ab" -o "$out/$name.wasm"
    node --no-warnings --input-type=module - "$out/$name.wasm" >"$out/$name.out" <<'JS'
import { WASI } from 'node:wasi'
import { readFileSync } from 'node:fs'
const wasi = new WASI({version: 'preview1'})
const {instance} = await WebAssembly.instantiate(readFileSync(process.argv[2]), {wasi_snapshot_preview1: wasi.wasiImport})
process.exitCode = wasi.start(instance)
JS
    cmp "$out/$name.expected" "$out/$name.out"
}

trap_case() {
    local expr=$1 message=$2 status=0
    printf '%s\n' "${3:-}" "fun main: int = $expr.size" >"$out/bad.ab"
    "$compiler" build --fast "$out/bad.ab" -o "$out/bad"
    "$out/bad" 2>"$out/panic" || status=$?
    [[ $status == 101 ]]
    grep -Fx "panic: $message" "$out/panic"
}

check text 'Zoë [] none oë 122 true'
trap_case '"abc".slice(-1)' 'slice -1..3 out of bounds for string of size 3'
trap_case '"abc".slice(4)' 'slice 4..3 out of bounds for string of size 3'
