#!/usr/bin/env bash
set -euo pipefail
compiler=${1:-build/ablac}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
reject() {
    "$compiler" --emit-llvm "$out/main.ab" > /dev/null 2>"$out/error" && exit 1
    [[ $(grep -c '^error' "$out/error") == 1 ]] || { cat "$out/error"; exit 1; }
}
for name in lines readLines; do
    cat >"$out/main.ab" <<EOF
import "abla/fs"
import "abla/io"
fun main {
    for (line in Path("input").$name()) println(line)
}
EOF
    reject
    grep -F 'use `fileLines` on the path' "$out/error" >/dev/null
    grep -F 'abla/io/lines' "$out/error" >/dev/null
    sed -i '1cclass Path(val name: string)' "$out/main.ab"
    reject
    if grep -F 'fileLines' "$out/error"; then exit 1; fi
done
echo 'fun main { for (x in 123) {} }' >"$out/main.ab"
reject
grep -F 'for.source' "$out/error" >/dev/null
