#!/usr/bin/env bash
# Each pair differs at one marker. The corrected twin must still compile.
set -euo pipefail
compiler=${1:-build/ablac.bin}
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
out=$root/build/beginner-typos
mkdir -p "$out"
check() {
    local name=$1 code=$2 place=$3 hint=$4 bad=$5 good=$6 source=$7
    local file=$out/$name.ab log=$out/$name.log
    printf '%s\n' "${source/@/$bad}" >"$file"
    if "$compiler" --emit-llvm "$file" >/dev/null 2>"$log" ||
        [[ $(grep -c '^error\[' "$log") != 1 ]] ||
        ! grep -Fq "error[$code]" "$log" ||
        ! grep -Fxq "  --> $file:$place" "$log" ||
        ! grep '^help: ' "$log" | grep -F "$hint" >/dev/null; then
        echo "unexpected diagnostic for $name" >&2
        head -20 "$log" >&2
        exit 1
    fi
    printf '%s\n' "${source/@/$good}" >"$file"
    "$compiler" --emit-llvm "$file" >/dev/null
}
check parameter-comma E_PARSE_PARAMETER_SEPARATOR 1:16 'insert `,`' '' ',' \
    $'fun add(a: int@ b: int): int = a + b\nfun main: int = add(1, 2)'
check field-comma E_PARSE_PARAMETER_SEPARATOR 1:23 'insert `,`' '' ',' \
    $'class Pair(val x: int@ val y: int)\nfun main: int = Pair(1, 2).x'
check parameter-close E_PARSE_EXPECTED_TOKEN 1:17 'insert `)`' '' ')' \
    $'fun twice(x: int@: int = x * 2\nfun main: int = twice(3)'
check parameter-colon E_PARSE_PARAMETER_COLON 1:13 'insert `:`' '' ':' \
    $'fun twice(x@ int): int = x * 2\nfun main: int = twice(3)'
check result-colon E_PARSE_RESULT_COLON 1:19 'insert `:`' '' ':' \
    $'fun twice(x: int)@ int = x * 2\nfun main: int = twice(3)'
check bare-value E_PARSE_INITIALIZER 2:11 'insert `=`' '' '=' \
    $'fun main: int {\n    val x@ 42\n    x\n}'
check colon-value E_PARSE_INITIALIZER 2:11 'use `=`' ':' '=' \
    $'fun main: int {\n    val x @ 42\n    x\n}'
check equal-value E_PARSE_INITIALIZER 2:11 'use `=`' '==' '=' \
    $'fun main: int {\n    val x @ 42\n    x\n}'
check compare-condition E_PARSE_CONDITION_ASSIGNMENT 3:11 'use `==`' '=' '==' \
    $'fun main: int {\n    val x = 1\n    if (x @ 1) 3 else 4\n}'

# Check both a cold and a cached build. Turning off import warnings is independent.
cat >"$out/compare.ab" <<'ABLA'
fun main: int {
    var x = 1
    x == 2
    x
}
ABLA
cache=$(mktemp -d "$out/cache.XXXXXXXX")
trap 'rm -rf "$cache"' EXIT
export ABLA_CACHE_DIR="$cache"
for pass in cold warm; do
    "$compiler" build "$out/compare.ab" --fast --no-warn-unused-imports -o "$out/compare" 2>"$out/$pass.log"
    [[ $(grep -c '^warning\[W_DISCARDED_COMPARISON\]' "$out/$pass.log") == 1 ]]
    grep -Fxq "  --> $out/compare.ab:3:5" "$out/$pass.log"
    grep -F 'use `=`' "$out/$pass.log" >/dev/null
done
grep -F 'W_DISCARDED_COMPARISON' "$cache"/native-*.unused >/dev/null
sed 's/x == 2/x = 2/' "$out/compare.ab" >"$out/update.ab"
"$compiler" --emit-llvm "$out/update.ab" >/dev/null 2>"$out/update.log"
if grep -F 'W_DISCARDED_COMPARISON' "$out/update.log"; then exit 1; fi

cat >"$out/operands.ab" <<'ABLA'
fun one: int = 1
fun equal(x: int): bool { x == 1 }
fun main: int {
    val x = 1
    one() < x
    x >= 1 + one()
    var b = false
    if (b = true) { x != 3 }
    if (equal(x)) 1 else 0
}
ABLA
"$compiler" --emit-llvm "$out/operands.ab" >/dev/null 2>"$out/operands.log"
if grep -F 'W_DISCARDED_COMPARISON' "$out/operands.log"; then exit 1; fi

sed 's/x == 2/x < 2/' "$out/compare.ab" >"$out/less.ab"
"$compiler" --emit-llvm "$out/less.ab" >/dev/null 2>"$out/less.log"
[[ $(grep -c '^warning\[W_DISCARDED_COMPARISON\]' "$out/less.log") == 1 ]]
