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
