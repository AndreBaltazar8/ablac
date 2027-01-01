#!/usr/bin/env bash
# jsonDecode / jsonDecodeDocument (abla/json, the typed outcome of decoding): the three cases (JsonParsed, JsonMalformed, JsonLimitExceeded), every error code in
# the right one, the same answers as jsonParse and jsonDocument, and a `when` that leaves a case out is an error (when.non-exhaustive). Release and --fast.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out=$root/build/json-decode
rm -rf "${out:?}"
mkdir -p "$out"
cd "$root"
for mode in release fast; do
    flags=(--no-cache)
    [[ $mode == fast ]] && flags+=(--fast)
    "$compiler" build tests/cases/json-decode/main.ab -o "$out/test.$mode" "${flags[@]}"
    result=$("$root/tools/run-limited.sh" "$out/test.$mode") || { echo "json-decode ($mode): $result" >&2; exit 1; }
    [[ $result == 'json-decode ok' ]] || { echo "json-decode ($mode): $result" >&2; exit 1; }
done
if "$compiler" build tests/cases/json-decode/invalid-missing-case.ab -o "$out/invalid" --no-cache --fast > "$out/invalid.out" 2>&1; then
    echo "json-decode: a when that leaves JsonLimitExceeded out compiled" >&2; exit 1
fi
grep -F 'when.non-exhaustive:JsonDecoded' "$out/invalid.out" > /dev/null || { echo "json-decode: the refusal is not when.non-exhaustive" >&2; cat "$out/invalid.out" >&2; exit 1; }
echo "ok   jsonDecode: three cases, every code in its case, same answers as jsonParse, a missing case is an error, release and --fast"

# Use the complete guide program unchanged. Check invalid schemas
# at their declarations, before a reader runs.
awk '/^## Read an array of records/ { section=1 }
     section && /^```abla/ { example=1; next }
     example && /^```/ { exit }
     example' docs/json.md >"$out/guide.ab"
[[ $("$compiler" run --fast "$out/guide.ab") == 'tea 250' ]]
cat >"$out/bad.ab" <<'AB'
import "abla/json/records"
import "abla/result"
class Row(val id: int = newId())
fun newId(): int = 1
fun main: int = if (jsonDecodeAs<Row>("{}").isOk()) 0 else 1
AB
refuse() {
    if "$compiler" build --fast "$out/bad.ab" -o "$out/bad" >"$out/log" 2>&1 ||
        ! grep -Fq "$1" "$out/log" || ! grep -Fq "bad.ab:$2:" "$out/log"; then
        cat "$out/log" >&2
        echo "jsonDecodeAs: expected '$1' on line $2" >&2
        exit 1
    fi
}
refuse "use a literal default for id" 3
sed 's/val id: int = newId()/val item: Row?/' "$out/bad.ab" >"$out/cycle.ab"
mv "$out/cycle.ab" "$out/bad.ab"
refuse "contain itself" 3
cat >"$out/bad.ab" <<'AB'
import "abla/json/records"
import "abla/result"
class Order(val id: int)
fun main: int {
    val a = jsonDecodeAs<Order>("{}")
    val b = jsonDecodeAs<Map<string,int>>("{}")
    if (b.isOk() && a.isOk()) return 1
    0
}
AB
refuse "expected a plain class" 6
# Neither repeating the same instance nor growing a new one at every
# field describes a finite schema. Check the field, not a backend error.
cat >"$out/bad.ab" <<'AB'
import "abla/json/records"
import "abla/result"
class Page<T>(val items: array<T>)
class Grow<T>(val next: Grow<Page<T>>?)
fun write(g: Grow<int>): bool = jsonEncodeAs(g).isOk()
fun main { val g = jsonDecodeAs<Grow<int>>("{}") }
AB
refuse 'jsonDecodeAs: generic record `Grow` is nested too deeply' 4
grep -F 'jsonEncodeAs:' "$out/log" | grep -F 'generic record `Grow` is nested too deeply' >/dev/null
cat >"$out/bad.ab" <<'AB'
import "abla/json/records"
class Ring<T>(val next: Ring<T>?)
fun main { val g = jsonDecodeAs<Ring<int>>("{}") }
AB
refuse 'contain itself' 2
cat >"$out/bad.ab" <<'AB'
@__abla_json_records
fun <T> fake(x: T): T = x
fun main: int = fake(0)
AB
refuse "annotation.reserved" 1
echo 'ok   jsonDecodeAs: guide, field diagnostics, cycles and reserved annotation'

# Compare the same late error just below the root and at the depth limit.
# Take the fastest of three to tolerate scheduling stalls. Re-skipping the
# subtree at each level costs over 100 times as much on the deep input.
cat >"$out/depth.ab" <<'AB'
import "abla/io"
import "abla/json"
import "abla/json/records"
import "abla/process/exit"
import "abla/process/time"
import "abla/result"

class Row(val id: int)

fun cost(depth: int, payload: string): int {
    var prefix = "{\"x\":"
    for (i in 0 until depth) prefix += "["
    val text = prefix + "\"" + payload + "\\q\""
    val limits = JsonLimits(1048576, 256, 1000, 1048576, 100, false)
    var best = 0
    for (i in 0 until 3) {
        val begin = monotonicNanoseconds()
        val decoded = jsonDecodeAs<Row>(text, limits)
        val elapsed = monotonicNanoseconds() - begin
        if (decoded.failureOrNull()?.code != "json.syntax") panic("expected a syntax error")
        if (i == 0 || elapsed < best) best = elapsed
    }
    best
}

fun main: int {
    var payload = "a"
    for (i in 0 until 15) payload = payload + payload
    val shallow = cost(1, payload)
    val deep = cost(254, payload)
    println("jsonDecodeAs failed skip, shallow $shallow ns, deep $deep ns")
    if (deep > 12 * shallow) 1 else 0
}
AB
"$compiler" build "$out/depth.ab" -o "$out/depth" --fast
"$out/depth"

# An empty array is a literal default, and every object read gets an array of its own.
cat >"$out/empty.ab" <<'AB'
import "abla/json/records"
import "abla/result"
class Tagged(val id: int, val tags: array<string> = [])
fun tags(): Result<int> {
    val rows = jsonDecodeAs<array<Tagged>>("[{\"id\":1},{\"id\":2},{\"id\":3,\"tags\":[\"x\"]}]") ?? return
    rows[0].tags.append("a")
    val again = jsonDecodeAs<Tagged>("{\"id\":4}") ?? return
    Ok(rows[0].tags.size * 1000 + rows[1].tags.size * 100 + rows[2].tags.size * 10 + again.tags.size)
}
fun main: int {
    val read = tags()
    if (read is Ok && read.value == 1010) 0 else 1
}
AB
"$compiler" run --fast "$out/empty.ab"
cat >"$out/bad.ab" <<'AB'
import "abla/json/records"
import "abla/result"
class Row(val tags: array<string> = ["a"])
fun main: int = if (jsonDecodeAs<Row>("{}").isOk()) 0 else 1
AB
refuse "use a literal default for tags" 3
