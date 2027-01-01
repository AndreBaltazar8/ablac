#!/usr/bin/env bash
set -euo pipefail
compiler=${1:-build/ablac}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
reject() {
    "$compiler" --emit-llvm "$out/main.ab" > /dev/null 2>"$out/error" && exit 1
    [[ $(grep -c '^error' "$out/error") == 1 ]] || { cat "$out/error"; exit 1; }
    "$compiler" --diagnostic-format=legacy --emit-llvm "$out/main.ab" >/dev/null 2>"$out/legacy" && exit 1
    grep -F "error[E_SEMANTIC]: $1" "$out/legacy" >/dev/null
}
cat >"$out/main.ab" <<'AB'
import "abla/array"
class Row(val key: string, var count: int)
fun main {
    val items = [Row("a", 1), Row("b", 2)]
    val sorted = items.sortedBy { a, b -> a.key < b.key }
}
AB
reject ownership.borrow-store:index.assign
grep -F '`sortedBy` cannot sort elements that have mutable fields' "$out/error" >/dev/null
grep -F 'use `sortedByKey`' "$out/error" >/dev/null
grep -F 'main.ab:5:18' "$out/error" >/dev/null
if grep -F '__abla' "$out/error"; then exit 1; fi
sed 's/sortedBy { a, b -> a.key < b.key }/sortedByKey { a -> a.key }/; 1a import "abla/array/sort"' "$out/main.ab" >"$out/by-key.ab"
"$compiler" --emit-llvm "$out/by-key.ab" >/dev/null
sed -i 's/var count/val count/' "$out/main.ab"
"$compiler" --emit-llvm "$out/main.ab" >/dev/null

for binding in 'val sums = Map<Key, int>()' 'var sums: Map<Key, int> = Map()'; do
    cat >"$out/main.ab" <<AB
class Key(val day: string)
fun main {
    $binding
    sums.set(Key("Saturday"), 1)
}
AB
    reject map.key-type:Key
    grep -F 'the key type of `sums` is written here' "$out/error" >/dev/null
    column=20
    [[ $binding == val* ]] || column=19
    grep -F "main.ab:3:$column" "$out/error" >/dev/null
    if grep 'source\[related\]' "$out/legacy"; then exit 1; fi
done

cat >"$out/main.ab" <<'AB'
import "abla/csv/file"
import "abla/fs"
import "abla/result"
fun main {
    val opened = csvFile(Path("input.csv"))
    if (opened is ResourceErr<CsvFileReader>) return
}
AB
reject interface.cast-resource
grep -F 'Use a `when` arm' "$out/error" >/dev/null
grep -F 'ResourceResult<CsvFileReader>' "$out/error" >/dev/null
grep -F 'move(r.value)' "$out/error" | grep -F 'else' >/dev/null
