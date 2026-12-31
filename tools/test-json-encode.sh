#!/usr/bin/env bash
# jsonStringify's string path (abla/json: the plainness test of a string eight bytes at a time) against an independent escaper written in the test: every length up to 70 with a quote, a
# backslash, a control character, DEL, multi-byte UTF-8 or an invalid byte at every place in an eight-byte word, and random strings; release and --fast.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out=$root/build/json-encode
rm -rf "$out"
mkdir -p "$out"
cd "$root"
for mode in release fast; do
    flags=(--no-cache)
    [[ $mode == fast ]] && flags+=(--fast)
    "$compiler" build tests/cases/json-encode/main.ab -o "$out/test.$mode" "${flags[@]}"
    result=$("$root/tools/run-limited.sh" "$out/test.$mode" | tail -1) || { echo "json-encode ($mode) failed" >&2; exit 1; }
    [[ $result == 'json-encode ok' ]] || { echo "json-encode ($mode): $result" >&2; exit 1; }
done
echo "ok   jsonStringify's string path against an independent escaper, release and --fast"
# Check the lowering too. Both the literal writer and the ordinary method
# (dynamic names and invalid UTF-8) must be reachable in this program.
"$compiler" --emit-llvm tests/cases/json-encode/main.ab >"$out/keys.ll"
grep -Eq '"abla.source"="[^"]*__jsonWriteLiteralKey"' "$out/keys.ll"
grep -Fq '"abla.source"="extension_JsonEncoder_key"' "$out/keys.ll"

for mode in release fast; do
    flags=(--no-cache)
    [[ $mode == fast ]] && flags+=(--fast)
    "$compiler" build tests/cases/json-encode/records.ab -o "$out/records" "${flags[@]}"
    [[ $(tools/run-limited.sh "$out/records") == "records ok" ]]
done
"$compiler" build tests/cases/json-encode/fields.ab -o "$out/fields" --no-cache
[[ $(tools/run-limited.sh "$out/fields") == "field pairs ok" ]]
node tests/cases/json-encode/shapes.mjs "$compiler" "$out"

refuse() {
    if "$compiler" --emit-llvm "$out/bad.ab" >/dev/null 2>"$out/err" ||
       ! grep -Fq "jsonEncodeAs: $1" "$out/err" || ! grep -Fq "bad.ab:$2:" "$out/err"; then
        cat "$out/err" >&2
        echo "expected refusal at $1 on line $2" >&2
        exit 1
    fi
}
for type in 'array<secretU64?>' 'array<Inner>' 'array<Leaf>' 'array<u64>'; do
    cat >"$out/bad.ab" <<AB
import "abla/json/records"
import "abla/result"
class Inner(val token: secretU8)
class Leaf(val values: $type)
class Wrapper(val nested: array<Leaf?>)
fun main: int = if (jsonEncodeAs(Wrapper([])).isOk()) 1 else 0
AB
    case "$type" in
        'array<secretU64?>') refuse '$.nested[].values[]: a secret' 4 ;;
        'array<Inner>') refuse '$.nested[].values[].token: a secret' 3 ;;
        'array<Leaf>') refuse '$.nested[].values[]: a record cannot' 4 ;;
        *) refuse '$.nested[].values[]: expected a plain class' 4 ;;
    esac
done
cat >"$out/bad.ab" <<'AB'
import "abla/json/records"
import "abla/result"
class Hidden(id: int)
fun main: int = if (jsonEncodeAs(Hidden(1)).isOk()) 1 else 0
AB
refuse '$.id: expected a public' 3
cat >"$out/bad.ab" <<'AB'
import "abla/json/records"
import "abla/result"
fun main: int {
    val ok = jsonEncodeAs(2)
    val map = Map<string,int>()
    if (jsonEncodeAs(map).isErr() && ok.isOk()) 0 else 1
}
AB
refuse '$: expected a plain class' 6
echo "ok   jsonEncodeAs: field order, round trips, limits, paths and refused schemas"
cat >"$out/bad.ab" <<'AB'
import "abla/json/records"
import "abla/result"
class Page<T>(val items: array<T>)
fun send(p: Page<int>): string {
    val text = jsonEncodeAs(p)
    if (text is Err) return "error"
    text.value
}
fun main {}
AB
refuse '$: `Page<int>` is a generic class. Use a class without type parameters' 5
[[ $(grep -c '^error\[' "$out/err") == 1 ]] || { cat "$out/err"; exit 1; }
