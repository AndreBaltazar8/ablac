#!/usr/bin/env bash
# A JIT panic ends the compiler process. No wrapper process or status
# heuristic, and no advice in a binary that can also run independently.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
out="$PWD/build/run-panic"
rm -rf "$out"
mkdir -p "$out"
cd "$out"
unset ABLA_DEBUG
export ABLA_CACHE_DIR="$out/cache"
cat >"bad index.ab" <<'AB'
fun pick(index: int): int {
    val items = [1]
    items[index]
}
fun main: int = pick(2)
AB
cat >explicit.ab <<'AB'
import "abla/process/exit"
fun main { panic("expected") }
AB
echo 'fun main: int = 101' >ordinary.ab

check() {
    local status=0
    "$@" >out 2>err || status=$?
    [[ $status == 101 && ! -s out ]] || { cat out err; exit 1; }
}
advice() {
    [[ $(grep -c '^help:' err) == 1 && $(wc -l <err) == 5 ]] || { cat err; exit 1; }
    grep -Fx "  ablac build $1 --fast -g -o build/panic-debug" err
    grep -Fx '  build/panic-debug 2> build/panic.log' err
    grep -Fx '  ablac symbolize build/panic-debug build/panic.log' err
}
for mode in --fast --fast --no-live; do
    check "$compiler" run "$mode" 'bad index.ab'
    [[ $(head -1 err) == 'panic: index 2 out of bounds for array of size 1' ]]
    advice "'bad index.ab'"
done
# Execute the checked lines verbatim, including quoting, in a clean
# directory. The debug executable itself panics, so expect status 101.
if command -v llvm-symbolizer >/dev/null || [[ $(uname) == Darwin ]]; then
    mkdir fresh
    cp 'bad index.ab' fresh/
    (
        cd fresh
        [[ ! -e build ]]
        ablac() { "$compiler" "$@"; }
        eval "$(sed -n '3p' ../err)"
        status=0
        eval "$(sed -n '4p' ../err)" || status=$?
        [[ $status == 101 ]]
        eval "$(sed -n '5p' ../err)" >frames
        grep -F 'bad index.ab:3' frames || { cat frames >&2; exit 1; }
    )
fi
check "$compiler" run explicit.ab
[[ $(head -1 err) == 'panic: expected' ]]
advice explicit.ab
check "$compiler" run ordinary.ab
[[ ! -s err ]]
check "$compiler" run --built explicit.ab
[[ $(cat err) == 'panic: expected' ]]
"$compiler" build explicit.ab -o built --fast
check ./built
if grep -F 'help:' err; then exit 1; fi
grep -Fx 'panic: expected' err
# The same cached program with and without arguments. Never echo their values.
check "$compiler" run --fast 'bad index.ab' -- 'private value'
grep -Fx '  Repeat your program arguments after build/panic-debug in the second command.' err
if grep -F 'private value' err; then exit 1; fi
check "$compiler" run --fast 'bad index.ab'
advice "'bad index.ab'"
