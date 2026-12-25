#!/usr/bin/env bash
# Messages for common mistakes when porting JavaScript.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
export ABLA_SYSROOT=$PWD
dir=$(mktemp -d "$PWD/build/port-diagnostics.XXXXXXXX")
trap 'rm -rf -- "$dir"' EXIT
cd "$dir"
reject() {
    if "$compiler" "$@" >log 2>&1; then echo "unexpected success: $*"; exit 1; fi
}
expect() { grep -F -- "$1" log >/dev/null || { cat log; echo "missing $1"; exit 1; }; }
absent() { if grep -F -- "$1" log >/dev/null; then cat log; exit 1; fi; }

cat >main.ab <<'AB'
import "abla/json"
fun main {
    val config = jsonParse("{}").value
    val limit = config.getInt("limit") ?? 5
    val name = config.getString("name") ?? "untitled"
}
AB
reject --emit-llvm main.ab
expect 'intOrNull(key)'
expect 'stringOrNull(key)'
absent 'Remove `??`'
sed -i 's/getInt/intOrNull/;s/getString/stringOrNull/' main.ab
"$compiler" --emit-llvm main.ab >/dev/null
echo 'class Json { fun getInt(k: string): int = 0 }
fun main { val config = Json(); val n = config.getInt("x") ?? 5 }' >main.ab
reject --emit-llvm main.ab
expect 'Remove `??`'
absent 'intOrNull'

echo 'fun show(name: string?) { if (name) { val s: string = name } }
fun main { show("a") }' >main.ab
reject --emit-llvm main.ab
expect 'name != null && name != ""'
expect '1 total error'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect '2 total error'
echo 'fun main {
    val items = [1]
    val counts: Map<string, int> = Map()
    val key = "hi"
    val n = 2
    if (items) return
    if (counts) return
    if (key) return
    if (n) return
}' >main.ab
reject --emit-llvm main.ab
expect 'items.size > 0'
expect 'counts.size > 0'
expect 'key != ""'
expect 'n != 0'
echo 'import "abla/regex"
fun main { val p = $regex("(a)"); val m = p.find("a"); if (m) { val s = m.group(1) } }' >main.ab
reject --emit-llvm main.ab
expect 'm != null'
expect '1 total error'
sed -i 's/if (m)/if (m != null)/' main.ab
"$compiler" --emit-llvm main.ab >/dev/null

echo 'fun main { val a = [10, 2].sortedBy { x, y -> x - y } }' >main.ab
reject --emit-llvm main.ab
expect 'returns `bool`'
expect 'x < y'
if grep -E '^(error|help).*__abla_' log; then exit 1; fi
sed -i 's/x - y/x < y/' main.ab
"$compiler" --emit-llvm main.ab >/dev/null
echo 'fun main {
    val a = [10, 2]
    val n = a.length
    a.push(3)
    a.sort()
    a.shift()
    a.includes(3)
    a.indexOf(3)
    a.map()
    a.forEach()
    "ab".toUpperCase()
    "ab".trimLeft()
    "ab".charAt(1)
}' >main.ab
reject --emit-llvm main.ab
for hint in .size append 'val sorted = a.sortedBy' removeAt contains indexOfFirst mapped 'for (x in a)' uppercase trimStart codePointSlice; do
    expect "$hint"
done
echo 'class X(val length: int) { fun push(n: int): int = n }
fun main { val a = X(1); a.push(a.length) }' >main.ab
"$compiler" --emit-llvm main.ab >/dev/null

echo 'fun walk(steps: int = 2, cost: int = 3): int = cost
fun main { val n = walk(cost: 4) }' >main.ab
reject --emit-llvm main.ab
expect 'cost ='
expect '1 total error'
sed -i 's/cost: 4/cost = 4/' main.ab
"$compiler" --emit-llvm main.ab >/dev/null

echo 'class Item(val n: int)
fun main { val i = new Item(4) }' >main.ab
reject --emit-llvm main.ab
expect 'Item(…)'
expect '1 total error'
echo 'class Item(val n: int)
class Lot extends Item {}
fun main {}' >main.ab
reject --emit-llvm main.ab
expect 'interface with default methods'
expect '1 total error'
echo 'class Item(val n: int)
class Lot(val item: Item)
fun new(extends: int): Lot = Lot(Item(extends))
fun main { val l = new(1) }' >main.ab
"$compiler" --emit-llvm main.ab >/dev/null

echo 'fun main {
    try { val n = 1 }
    catch (err) { val m = 2 }
}' >main.ab
reject --emit-llvm main.ab
expect '1 total error'
expect 'Result'
expect '?? return'
echo 'fun main { throw Error("missing") }' >main.ab
reject --emit-llvm main.ab
expect '1 total error'
expect 'failed'
echo 'fun try(f: () -> int): int = f()
fun catch(n: int, f: () -> int): int = n + f()
fun throw(n: int): int = n
fun main { val err = 1; try { 2 }; catch(err) { throw(1) } }' >main.ab
"$compiler" --emit-llvm main.ab >/dev/null

echo 'fun main { val a = [2, 1]; a.sortedBy { x, y -> x < y } }' >main.ab
reject --emit-llvm main.ab
expect "The last expression is the function's result."
expect '`: void`'
expect '`val kept = …`'
expect 'detail: ownership.managed-return-borrow-contract:function.main:nonfresh'
reject --diagnostic-format=legacy --emit-llvm main.ab
absent 'The last expression'
expect 'a returned reference must be a new value'
sed 's/fun main {/fun main: void {/' main.ab >void.ab
"$compiler" --emit-llvm void.ab >/dev/null 2>log
expect 'W_DISCARDED_ARRAY_COPY'
sed 's/a.sortedBy/val kept = a.sortedBy/' main.ab >kept.ab
"$compiler" --emit-llvm kept.ab >/dev/null 2>log
absent 'W_DISCARDED_ARRAY_COPY'
echo 'fun order(): array<int> { val a = [2, 1]; a.sortedBy { x, y -> x < y } }
fun main {}' >typed.ab
reject --emit-llvm typed.ab
expect 'ownership.managed-return-borrow-contract'
absent 'The last expression'

# Python ports. Keep the legacy diagnostics for scripts.
one() {
    printf '%s\n' "fun main { $1 }" >main.ab
    reject --emit-llvm main.ab
    expect "$2"
    expect '1 total error'
}
one 'val n = len([1])' 'values.size'
one 'val a = sorted([1])[0]' 'values.sorted()'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect 'index.receiver:unknown'
one 'val n = sum([1])' 'values.sum()'
one 'val a = enumerate(["x"])' 'for (i, x in values)'
one 'val s = " x ".strip()' 'text.trim()'
one 'val a = "x".splitlines()' 'text.lines()'
one 'val n = sum(["hi"])' 'Check the spelling'
absent 'values.sum()'
echo 'fun len(x: int): int = x
fun string.strip(): string = this
fun main { val n = len(1); val s = "a".strip() }' >main.ab
"$compiler" --emit-llvm main.ab >/dev/null

one 'val s = f"{x}"' 'without an `f` prefix'
one 'println(f"{x:<8}")' 'padEnd'
one 'val x = "a"; val s = "${x:<12}"' 'without a format specifier'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect '4 total error'
echo 'fun f(s: string): string = s
fun main { val s = f("hello") }' >main.ab
"$compiler" --emit-llvm main.ab >/dev/null

one 'val d = Map<string, int>(); val qty = d.get("k", 0)' 'map.get(key) ?? fallback'
one 'val d = Map<string, int>(); d["tea"] = 1' 'map.set(key, value)'
one 'val d = Map<string, int>(); d["tea"] += 1' 'map.get(key) ?? 0'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect '3 total error'
echo 'fun main { val d = Map<string, int>(); d["tea"] += missing }' >main.ab
reject --emit-llvm main.ab
expect 'missing'
expect 'map.set(key, value)'

one 'if (1 in [1,2]) return' 'values.contains(x)'
one 'val d = Map<string, int>(); if ("a" in d) return' 'map.has(key)'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect '3 total error'
echo 'fun main { for (x in [1]) { if ([1].contains(x)) return } }' >main.ab
"$compiler" --emit-llvm main.ab >/dev/null

one 'val a = [1]; val b = [x * 2 for x in a if x > 0]' 'values.mapped'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect 'insert `,`'
echo 'fun main {
    val b = [x for x in [[1], [2]]]
    val later =
}' >main.ab
reject --emit-llvm main.ab
expect 'comprehension'
expect 'main.ab:4:'
expect '2 total error'

one 'val d = Map<string, int>(); for ((k,v) in d.items()) { }' 'in map.entries()'
absent 'E_DESTRUCTURE'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect 'E_DESTRUCTURE'
one 'val d = Map<string, int>(); for (k,v in d) { }' 'map.keys()'
one 'for ((a,b) in [1]) { }' 'E_DESTRUCTURE'
echo 'import "abla/map"
fun main { val d = Map<string, int>(); for ((k,v) in d.entries()) { } }' >main.ab
"$compiler" --emit-llvm main.ab >/dev/null

one 'val s = "hello"; val x = s[1:3]' 'codePointSlice'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect 'expected token `]`, found `:`'
one 'val a = [1,2]; val x = a[1:]' 'begin until end'
one 'val a = [1,2]; val x = a[:1]' 'begin until end'

one 'val n: int? = null; if (n is None) return' 'value == null'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect 'interface.cast@'
one 'val n: int? = null; if (n is not None) return' 'value != null'
one 'val n: int? = None' 'Use `null`'
echo 'class None(val n: int)
fun main { val n: None? = None(1); if (n is None) return }' >main.ab
"$compiler" --emit-llvm main.ab >/dev/null

one 'val row = ["N"]; val name = row["region"]' 'An array index'
absent 'parseInt'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect 'parseInt'
one 'val row = ["N"]; val name = row["0"]' 'parseInt'
one 'val row = ["N"]; val key = "0"; val name = row[key]' 'parseInt'

# A fresh value has its own identity. A written copy, factory or local callable can return its input.
cat >main.ab <<'AB'
import "abla/io"
class P(val x: int, val y: int)
class Keep(val x: int) {
    fun copy(): Keep = this
}
enum Color { Red, Blue }
fun same(p: P): P = p
fun shadow(p: P): bool {
    val P: (P) -> P = { item -> item }
    p == P(p)
}
fun main {
    val p = P(1, 2)
    val xs = [1, 2]
    val k = Keep(1)
    val first = p == p.copy()
    val second = p == P(1, 2)
    val third = [1, 2] != xs
    val fourth = p.copy(x = 3) != p
    val fifth = xs == [1, 2]
    val empty = xs == []
    val nonempty = [] != xs
    val negatives = empty == xs.isEmpty() && nonempty == !xs.isEmpty() && k == k.copy() && p == same(p) && shadow(p) && xs == xs &&
        Color.Red != Color.Blue && "a" == "a" && 1 == 1
    val maybe: P? = p
    val present = maybe != null
    println("$first $second $third $fourth $fifth $negatives $present")
}
AB
"$compiler" --emit-llvm main.ab >/dev/null 2>log
[[ $(grep -c '^warning\[W_FRESH_IDENTITY\]' log) == 7 ]] || { cat log; exit 1; }
expect 'newly created object is always `false`'
expect 'newly created array is always `true`'
expect 'Compare the fields'
expect 'Compare the lengths'
expect 'Use `xs.isEmpty()`'
expect 'Use `!xs.isEmpty()`'
"$compiler" build main.ab -o check >log 2>&1
[[ $(grep -c '^warning\[W_FRESH_IDENTITY\]' log) == 7 ]]
[[ $(./check) == 'false false true true false true true' ]]

# Kotlin ports. Keep the primary errors actionable and leave resolved names alone.
echo 'data class Item(val n: int)
fun main {}' >main.ab
reject --emit-llvm main.ab
expect 'named `copy` arguments and destructuring'
expect 'compares object identity'
expect '1 total error'
one 'val x = when (3) { in 1..5 -> 1 else -> 0 }' 'if (x >= 1 && x <= 5)'
one 'val x: int? = null; val n = x!!' 'value ?? fallback'
one 'val x = [1]; val ok = x === x' 'use `==` to compare object identity'
one 'try { val n = 1 } catch (e: Exception) { if (true) { val m = 2 } }' 'recoverable errors'
one 'val ys = [1,2].mapped { it + 1 }' 'Name the lambda parameter'
one 'val name: string? = null; name?.let { 1 }' 'if (name != null)'
one 'val xs = [1]; xs.add(2)' 'append(value)'
one 'val xs = [1]; val ys = xs.sortedByDescending { n -> n }' 'a.sortedBy'
one 'val xs = [1]; val ys = xs.groupBy { n -> n }' 'Map'
one 'val joined = ["x"].joinToString(",")' 'parts.join'
one 'val xs = [1]; val alias = xs; alias.append(2)' 'original binding'
absent 'declare the parameter'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect 'declare the parameter'
echo 'fun inc(f: (int) -> int): int = f(1)
fun main { val v = inc { it + 1 } }' >main.ab
reject --emit-llvm main.ab
expect 'Name the lambda parameter'
echo 'fun main { val it = 9; val v = [1].mapped { it + 1 } }' >main.ab
reject --emit-llvm main.ab
absent 'Name the lambda parameter'
echo 'fun main { val a = [1]; val b = a === a
    val later =
}' >main.ab
reject --emit-llvm main.ab
expect 'identity'
expect '2 total error'
cat >main.ab <<'AB'
import "abla/text"
class Item(val n: int) {
    fun let(f: () -> int): int = f()
    fun add(value: int): int = this.n + value
}
fun try(): int = 0
fun catch(): int = 1
fun main {
    val data = Item(1)
    val it = data.add(2)
    val m: Item? = data
    val r = m?.let { it }
    val b = !!true
    val xs = [1, 2]
    xs.append(3)
    val ys = xs.sortedBy { x, y -> x > y }
    val joined = ["a","b"].join(",")
    val v = try() + catch()
}
AB
"$compiler" --emit-llvm main.ab >/dev/null
