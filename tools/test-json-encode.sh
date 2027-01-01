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
for mode in release fast; do
    flags=(--no-cache)
    [[ $mode == fast ]] && flags+=(--fast)
    "$compiler" build tests/cases/json-encode/writer.ab -o "$out/writer" "${flags[@]}"
    [[ $(tools/run-limited.sh "$out/writer") == "writer ok" ]]
done
ABLA_COMPILE_EVAL=interp "$compiler" build tests/cases/json-encode/writer.ab -o "$out/writer" --no-cache
[[ $(tools/run-limited.sh "$out/writer") == "writer ok" ]]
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
# Substitution must precede validation on both sides.
for kind in 'secretU64?' Handle; do
    cat >"$out/bad.ab" <<AB
import "abla/json/records"
import "abla/result"
resource class Handle(val id: int) { fun drop(): void {} }
class Page<T>(val items: array<T>)
fun send(p: Page<$kind>): Result<string> = jsonEncodeAs(p)
fun main { val read = jsonDecodeAs<Page<$kind>>("{}") }
AB
    if [[ $kind == Handle ]]; then
        refuse '$.items[]: a record cannot be a resource' 4
        grep -Fq 'jsonDecodeAs: a record cannot be a resource' "$out/err"
    else
        refuse '$.items[]: a secret cannot be written' 4
        grep -Fq 'jsonDecodeAs: a secret cannot be read' "$out/err"
    fi
done

generic=tests/cases/json-encode/generic.ab
[[ $("$compiler" run "$generic") == 'generic records ok' ]]
[[ $("$compiler" run --fast "$generic") == 'generic records ok' ]]
for tier in interp jit; do
    ABLA_COMPILE_EVAL=$tier "$compiler" build "$generic" --no-cache -o "$out/generic"
    [[ $(tools/run-limited.sh "$out/generic") == 'generic records ok' ]]
done
if command -v wasmtime >/dev/null; then
    "$compiler" build "$generic" --target wasm32-wasi --no-cache -o "$out/generic.wasm"
    [[ $(wasmtime "$out/generic.wasm") == 'generic records ok' ]]
fi
echo "ok   jsonEncodeAs: field order, round trips, generic records, limits, paths and refused schemas"
