#!/usr/bin/env bash
# A library, its tests and a caller using the public entry.
set -euo pipefail
cc=${1:-build/ablac}
[[ $cc == /* ]] || cc=$PWD/$cc
export ABLA_SYSROOT=$PWD
dir=$(mktemp -d "$PWD/build/author.XXXXXXXX")
trap 'rm -rf -- "$dir"' EXIT
cd "$dir"
refuse() {
    local want=$1 status=0
    shift
    "$cc" "$@" >log 2>&1 || status=$?
    [[ $status == "$want" ]] || { cat log; echo "expected exit $want, got $status"; exit 1; }
}
has() { grep -F -- "$1" log >/dev/null || { cat log; echo "missing $1"; exit 1; }; }
lacks() { if grep -F -- "$1" log >/dev/null; then cat log; exit 1; fi; }

mkdir -p kit/src kit/tests
(
    cd kit
    printf 'name = "kit"\nentry = "src/index.ab"\n' >abla.toml
    echo 'fun boxes(n: int): int = n' >src/math.ab
    echo 'import "math.ab"' >src/index.ab
    echo 'import "../src/index.ab"
fun main: int = boxes(0)' >tests/check.test.ab
    refuse 1 --emit-llvm tests/check.test.ab
    has 'use `export import` in src/index.ab'
    has 'help: add: import "../src/math.ab"'
    echo 'export import "math.ab"' >src/index.ab
    "$cc" --emit-llvm tests/check.test.ab >/dev/null
    echo 'import "math.ab"' >src/other.ab
    sed 's/index/other/' tests/check.test.ab >other
    mv other tests/check.test.ab
    refuse 1 --emit-llvm tests/check.test.ab
    lacks 'use `export import`'
)
