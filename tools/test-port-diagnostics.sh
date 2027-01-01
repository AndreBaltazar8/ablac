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
expect 'intOrNull("limit")'
expect 'stringOrNull("name")'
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

echo 'class Two(val a: array<int>) { fun pick(q: bool): array<int> = if (q) this.a else this.a.sorted() }
fun main { val t = Two([1]); t.pick(true) }' >main.ab
reject --emit-llvm main.ab
expect "The last expression is the function's result."
expect '`: void`'
expect '`val kept = …`'
expect 'detail: ownership.managed-return-borrow-contract:function.main:nonfresh'
reject --diagnostic-format=legacy --emit-llvm main.ab
absent 'The last expression'
expect 'a returned reference must be a new value'
cat >main.ab <<'AB'
import "abla/fs"
fun main {
    Path("notes").writeTextAtomic("hello")
    Path("other").writeTextAtomicResult("ok")
}
AB
"$compiler" --emit-llvm main.ab >/dev/null 2>log
expect 'W_DISCARDED_FILE_WRITE'
expect '`writeTextAtomic` returns false on failure.'
expect '`if (!path.writeTextAtomic(text)) …`'
expect 'Check `saved.succeeded`'
expect 'val _ignored ='
# A sorted copy is new, so main may end in one. It is dropped there: someone expected it to sort in place.
echo 'fun main { val a = [2, 1]; a.sortedBy { x, y -> x < y } }' >main.ab
"$compiler" --emit-llvm main.ab >/dev/null 2>log
expect 'W_DISCARDED_ARRAY_COPY'
sed 's/fun main {/fun main: void {/' main.ab >void.ab
"$compiler" --emit-llvm void.ab >/dev/null 2>log
expect 'W_DISCARDED_ARRAY_COPY'
sed 's/a.sortedBy/val kept = a.sortedBy/' main.ab >kept.ab
"$compiler" --emit-llvm kept.ab >/dev/null 2>log
absent 'W_DISCARDED_ARRAY_COPY'
echo 'fun order(): array<int> { val a = [2, 1]; a.sortedBy { x, y -> x < y } }
fun main {}' >typed.ab
"$compiler" --emit-llvm typed.ab >/dev/null 2>log
absent 'W_DISCARDED_ARRAY_COPY'
echo 'fun pick(a: array<int>, q: bool): array<int> { val held = [a]; if (q) held[0] else [1] }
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
one 'val n = len([1])' '[1].size'
one 'val a = sorted([1])[0]' '[1].sorted()'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect 'index.receiver:unknown'
for use in 'x(1)' 'x[0]' 'x[0] = 1' 'x[0][1]' 'x()[0]'; do
    one "var x = absentName; $use" 'absentName'
done
one 'val n = sum([1])' '[1].sum()'
one 'val a = enumerate(["x"])' 'for (i, x in ["x"])'
one 'val s = " x ".strip()' '" x ".trim()'
one 'val a = "x".splitlines()' '"x".lines()'
one 'val n = sum(["hi"])' 'Check the spelling'
absent '[1].sum()'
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

one 'val d = Map<string, int>(); val qty = d.get("k", 0)' 'd.get("k") ?? 0'
one 'val d = Map<string, int>(); d["tea"] = 1' 'd.set("tea", 1)'
one 'val d = Map<string, int>(); d["tea"] += 1' '`?? 0`'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect '3 total error'
echo 'fun main { val d = Map<string, int>(); d["tea"] += missing }' >main.ab
reject --emit-llvm main.ab
expect 'missing'
expect 'Update a map with `.set`'

one 'if (1 in [1,2]) return' '.contains'
one 'val d = Map<string, int>(); if ("a" in d) return' '.has'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect '3 total error'
echo 'fun main { for (x in [1]) { if ([1].contains(x)) return } }' >main.ab
"$compiler" --emit-llvm main.ab >/dev/null

one 'val a = [1]; val b = [x * 2 for x in a if x > 0]' '.mapped'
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

one 'val d = Map<string, int>(); for ((k,v) in d.items()) { }' 'loop over `.entries()`'
absent 'E_DESTRUCTURE'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect 'E_DESTRUCTURE'
one 'val d = Map<string, int>(); for (k,v in d) { }' '.keys()'
one 'for ((a,b) in [1]) { }' 'E_DESTRUCTURE'
echo 'import "abla/map"
fun main { val d = Map<string, int>(); for ((k,v) in d.entries()) { } }' >main.ab
"$compiler" --emit-llvm main.ab >/dev/null

one 'val s = "hello"; val x = s[1:3]' 'codePointSlice'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect 'expected token `]`, found `:`'
one 'val a = [1,2]; val x = a[1:]' 'import `abla/array/slice`'
one 'val a = [1,2]; val x = a[:1]' 'import `abla/array/slice`'

one 'val n: int? = null; if (n is None) return' '== null'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect 'interface.cast@'
one 'val n: int? = null; if (n is not None) return' '!= null'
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
expect 'xs.sameElements(ys)'
expect 'sameElementsBy'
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
one 'val x: int? = null; val n = x!!' 'supply a default with `??`'
one 'val x = [1]; val ok = x === x' 'Abla has no `===`. Use `==`.'
one 'try { val n = 1 } catch (e: Exception) { if (true) { val m = 2 } }' 'recoverable errors'
one 'val ys = [1,2].mapped { it + 1 }' 'Name the lambda parameter'
one 'val name: string? = null; name?.let { 1 }' 'if (name != null)'
one 'val xs = [1]; xs.add(2)' 'xs.append(2)'
one 'val xs = [1]; val ys = xs.sortedByDescending { n -> n }' 'xs.sortedBy'
one 'val xs = [1]; val ys = xs.groupBy { n -> n }' 'Map'
one 'val joined = ["x"].joinToString(",")' '["x"].join'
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
expect 'Abla has no `===`. Use `==`.'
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

# Rust ports. Failed syntax should not consume a later, independent error.
one 'for (i in 0..=4) { val n = i }' 'already includes both ends'
expect 'a until b'
one 'val p = ("blue", 1)' 'instead of a tuple literal'
one 'val t = thread move { 2 }' 'clone a mutex handle'
one 'match (n) { 1 -> 2
    2 -> 3 }' 'when (n)'
one 'val n = 1; match (n) { 1 => 2, 2 => 3 }' 'when (n)'
one 'val n = 1; match (n) {}' 'when (n)'
one 'val m = HashMap<string, int>()' 'for a hash map'
one 'val xs = Vec<int>()' 'growable array'
one 'val a = [1]; a.iter().collect()' 'Loop directly'
one 'val a = [1]; a.collect()' 'already an array'
one 'val n: int? = null; n.unwrap()' 'Check for `null`'
one 'val n: int? = null; n.unwrapOr(5)' 'n ?? 5'
one 'val m = Map<string, int>(); m.entry("x")' '`.set` with the key'
one 'val a = [1]; a.sortByKey { x -> x }' 'comparing the keys with `<`'
one 'val a = [1]; a.map { x -> x }' 'runs now for every element'
echo 'resource class Jobs(var n: int)
fun main { val q = Mutex(Jobs(1)); q.lock().unwrap() }' >main.ab
reject --emit-llvm main.ab
expect 'q.with { var j ->'
expect '1 total error'
echo 'import "abla/array"
resource class Jobs(var pending: array<int>)
fun main {
    val q = Mutex(Jobs([1]))
    val x = q.with { var j -> j.pending.removeLastOrNull() }
}' >main.ab
# What a callback takes out of the Mutex may leave it, an optional value too.
"$compiler" --emit-llvm main.ab >/dev/null
for body in 'val n = parse()?
    Ok<int>(n)' 'Ok<int>(parse()?)'; do
    echo "import \"abla/result\"
fun parse(): Result<int> = Ok<int>(1)
fun next(): Result<int> { $body }
fun main {}" >main.ab
    reject --emit-llvm main.ab
    expect 'val n = parse() ?? return'
    expect '1 total error'
done
for code in 'fun parse(): Result<int, string> = Ok<int>(1)
fun main {}' 'fun main { val x: Result<int, string> = Ok<int>(1) }'; do
    echo "import \"abla/result\"
$code" >main.ab
    reject --emit-llvm main.ab
    expect 'takes one type argument'
    expect 'failed<int>("code", "message")'
    reject --diagnostic-format=legacy --emit-llvm main.ab
    expect 'generic.arity:Result:1:2'
    absent 'failed<int>'
done
echo 'class Result<T>(val x: T)
fun main { val n: Result<int, string> = Result<int>(1) }' >main.ab
reject --emit-llvm main.ab
absent 'failed<int>'
echo 'fun main {
    match (n) { 1 -> 2 }
    val later =
}' >main.ab
reject --emit-llvm main.ab
expect '2 total error'
cat >main.ab <<'AB'
import "abla/result"
class HashMap(val n: int)
class Vec(val n: int) {
    fun iter(): int = n
    fun unwrap(): int = n
    fun unwrapOr(value: int): int = value
}
fun match(n: int, block: (int) -> int): int = block(n)
fun parse(): Result<int> = Ok<int>(2)
fun run(): Result<int> {
    val n = parse() ?? return
    Ok<int>(n)
}
fun main {
    val m = HashMap(match(1) { x -> x + 1 })
    val v = Vec(m.n)
    val a = v.iter() + v.unwrapOr(2) + v.unwrap()
    val b = run().unwrap()
    val c = (a + b)
    for (i in 0..4) { val n = i }
    for (i in 0 until 4) { val n = i }
}
AB
"$compiler" --emit-llvm main.ab >/dev/null

# Coming from C#. Each failure has one actionable message.
csharp() {
    printf '%s\n' 'import "abla/io"' 'import "abla/array"' 'import "abla/json"' "fun main { $1 }" >main.ab
    reject --emit-llvm main.ab
    expect "$2"
    [[ $(grep -c '^error\[' log) == 1 ]] || { cat log; exit 1; }
}
csharp 'val name = "Ada"; println($"Hi {name}")' 'Hi $name'
csharp 'val a = [1]; val b = a.mapped { x => x+1 }' '{ x -> x + 1 }'
csharp 'val a = [1]; val b = a.OrderByDescending(x => x)' 'sortedBy'
csharp 'foreach (var n in [1,2]) println("$n")' 'for (n in'
csharp 'var n = 0; n++' 'n += 1'
csharp 'val x = Task.Run { 42 }' 'task {'
csharp 'await Task.Delay(1)' 'sleep'
csharp 'val jobs = [task { 1 }]; val x = await Task.WhenAll(jobs)' 'one by one'
csharp 'val job = task { 1 }; val x = job.Result' 'await'
csharp 'val x = File.ReadAllText("x")' 'readTextResult'
csharp 'val x = File.ReadLines("x")' 'fileLines'
csharp 'val x = Json.parse("{}")' 'jsonParse("{}")'
expect "jsonArrayReader"
csharp 'val x = jsonParse("{}").get("id")' 'call `.get` on `.value`'
expect "jsonArrayReader"
csharp 'val rows = jsonParse("[]").value; for (row in rows) row' 'jsonArrayReader'
csharp 'val x = jsonParse("{}").value.keys()' 'Use `.keys` to read the field'
csharp 'val x = jsonParse("{}").value.keyAt(0)' 'JsonNode'
csharp 'val x = Dictionary<string,int>()' 'Map<string, int>()'
csharp 'val x = List<int>()' 'array<int> = []'
csharp 'val x = [1]; x.Add(2)' 'append'
csharp 'val x = [1].Count' '.size'
csharp 'val x = [1].Count()' '.size'
csharp 'val x = "é".Length' 'bytes'
csharp 'val m = Map<string,int>(); val keys = m.Keys' 'keys()'
csharp 'val m = Map<string,int>(); val v = m.GetValueOrDefault("a")' 'supply a default with `??`'
csharp 'val x = [1].Sum()' 'abla/array/query'
csharp 'val x = Int32.Parse("1")' 'parseInt()'
csharp 'val x = int.Parse("1")' 'parseInt()'
printf '%s\n' 'async fun run(): int = 1' 'fun main {}' >main.ab
reject --emit-llvm main.ab
expect 'Task<int>'
printf '%s\n' 'fun main {' 'foreach (var n in [1,2]) { val x = n }' 'val other = ' '}' >main.ab
reject --emit-llvm main.ab
expect 'for (n in'
expect 'other'
cat >main.ab <<'AB'
class Values(val Length: int) {
    fun Add(n: int): int = n
    fun Run(): int = 1
    fun ReadAllText(): int = 1
    fun parse(): int = 1
}
fun foreach(n: int): int = n
fun async(): int = 2
fun Dictionary(): int = 3
fun List(): int = 4
fun main {
    val Task = Values(1)
    val File = Values(2)
    val Json = Values(3)
    val total = Task.Run() + File.ReadAllText() + Json.parse() + File.Length + Task.Add(1)
    val x = foreach(async()) + Dictionary() + List()
}
AB
"$compiler" --emit-llvm main.ab >/dev/null

# Node and TypeScript. Keep the error on the actual use, even after recovery.
node_case() {
    printf 'fun main { %s }\n' "$1" >main.ab
    reject --emit-llvm main.ab
    expect "$2"
    expect '1 total error(s)'
}
node_case 'val items = [1]; val copy = [...items]' 'Array literals do not support'
node_case 'val t = undefined' 'Use `null` with a nullable type'
node_case 'val rows = JSON.parse("[]")' 'use `jsonArrayReader`'
node_case 'val d = Date.parse("1970-01-01T00:00:00Z")' 'use `rfc3339Parse`'
node_case 'val n = 0; val stamp = n.toISOString()' 'use `utcIso8601`'
node_case 'val mean = 3.125; val text = mean.toFixed(1)' 'Use `f64Fixed`'
node_case 'val tail = "abc".slice()' 'optionally an exclusive end offset'
node_case 'val tail = "abc".slice(1, "2")' 'Each byte offset'
node_case 'val response = await fetch("http://localhost/jobs")' 'The call blocks.'
node_case 'val jobs = [task { 1 }]; val rows = await Promise.all(jobs)' 'start each `thread'
node_case 'val jobs = [task { 1 }]; val rows = await jobs' 'await each task'
node_case 'val jobs = [thread { 1 }]; val rows = await jobs' 'await each thread'
echo 'class Job(val team?: string, val count: int)' >main.ab
reject --emit-llvm main.ab
expect '1 total error(s)'
expect 'Move `?` after the type'
reject --diagnostic-format=legacy --emit-llvm main.ab
absent 'Move `?`'
echo 'class Other(val title?: string)' >>main.ab
reject --emit-llvm main.ab
expect '2 total error(s)'
cat >main.ab <<'AB'
class Api {
    fun all(n: int): int = n
    fun parse(n: int): int = n
}
fun fetch(s: string): int = s.size
fun main {
    val Promise = Api()
    val JSON = Api()
    val Date = Api()
    val undefined = fetch("abc")
    val n = Promise.all(undefined) + JSON.parse(1) + Date.parse(2)
}
AB
"$compiler" --emit-llvm main.ab >/dev/null
node_case 'val label = new Date(0).toISOString()' 'For an ISO string from UTC milliseconds'
cat >main.ab <<'AB'
class Group(var count: int)
fun grouped(): array<Group> {
    val groups = Map<string, Group>()
    groups.set("qa", Group(1))
    groups.values()
}
fun main {}
AB
reject --emit-llvm main.ab
expect 'array from `.values()`'
expect 'before the map goes out of scope'

# Everyday tools. Keep these cases independent so the first refusal can't mask the next.
cat >main.ab <<'AB'
import "abla/json"
fun main {
    val parsed = parseJson("{}")
    val cfg = jsonParse("{}").value
    val port = cfg.get("port").intOrNull() ?? 80
}
AB
reject --emit-llvm main.ab
expect 'Use `jsonParse` from `abla/json`'
expect 'cfg.intOrNull("port")'

cat >main.ab <<'AB'
import "abla/io/lines"
fun main {
    val input = fileLines("log").unwrap()
}
AB
reject --emit-llvm main.ab
expect 'wrap the file name in `Path(...)`'
expect 'in the `ResourceOk` arm'

cat >main.ab <<'AB'
fun main {
    val items = ["a"]
    items.remove("a")
}
AB
reject --emit-llvm main.ab
expect 'Check for `-1` before removing'

cat >main.ab <<'AB'
fun main {
    var score = 0
    when (score) {
        0 -> score++
        else -> score--
    }
}
AB
reject --emit-llvm main.ab
expect 'score += 1'
expect 'score -= 1'

cat >main.ab <<'AB'
class Reply(val status: int)
fun main {
    val reply = Reply(200)
    if (reply.ok && reply.status == 200) {}
    if (false || reply.ready) {}
    if (true && 3) {}
}
AB
reject --emit-llvm main.ab
expect 'member:Reply.ok'
expect 'member:Reply.ready'
expect 'right operand is `int`'
[[ $(grep -c '^detail: logical.type' log) == 1 ]] || { cat log; exit 1; }

cat >main.ab <<'AB'
fun main {
    var used = 0
    used++
    used += 1
    used--;
    used += 2
    val error =
}
AB
reject --emit-llvm main.ab
expect 'used += 1'
expect 'used -= 1'
expect 'Give `error` a value'
absent 'E_PARSE_STATEMENT_SEPARATOR'

# A method named get can return a Json without being a JSON field lookup.
cat >main.ab <<'AB'
import "abla/json"
class Box() {
    fun get(key: string): Json = jsonParse("0").value
}
fun main {
    val box = Box()
    val number = box.get("n").intOrNull()
}
AB
reject --emit-llvm main.ab
expect 'Json.intOrNull'
absent 'box.intOrNull'

# First repairs for familiar spellings. Keep unrelated names in scope and
# run the repairs together, including a quotient with a fractional part.
cat >main.ab <<'AB'
import "abla/io/terminal"
fun count(names: List<string>): int = names.size
fun fetch(): Promise<string> = task { "ok" }
fun invert(value: boolean): boolean = !value
fun ratio(n: int): f64 = n / 2
fun toCount(n: int): i32 = n
fun width(): int = terminalColumns(1)
fun main: int {
    val answer = task { 42 }
    return answer
}
AB
reject --emit-llvm main.ab
expect 'use `array<T>`'
expect 'produces a `Task<T>`'
expect 'Use `bool`'
expect '`f64(n) / f64(2)`'
expect 'converting with `i32(…)`'
absent 'u8(value)'
expect 'add `?? 80`'
expect 'Use `await answer`'

echo 'fun main { for i := range 3 {} }' >main.ab
reject --emit-llvm main.ab
expect 'for (i in 0 until 3)'
echo 'fun main { for (;;) { break } }' >main.ab
reject --emit-llvm main.ab
expect 'while (true)'
echo 'fun main { val queue = Channel<int>() }' >main.ab
reject --emit-llvm main.ab
expect 'import "abla/channel"'
expect 'Channel<int>(1)'
absent 'TVar'

cat >main.ab <<'AB'
import "abla/channel"
import "abla/io/terminal"
fun count(names: array<string>): int = names.size
fun banner(s: string): string = s
fun printName(s: string?): string = banner(s ?? "")
fun tax(base: int): f64 = f64(base) + 1.5
fun scale(price: int): f64 = f64(price) * 0.25
fun discount(count: int): f64 = 10.5 - f64(count)
fun average(days: int): f64 = 9.0 / f64(days)
fun missing(name: string?): bool = name == null
fun fetch(): Task<string> = task { "ok" }
fun invert(value: bool): bool = !value
fun ratio(n: int): f64 = f64(n) / f64(2)
fun toCount(n: int): i32 = i32(n)
fun width(): int = terminalColumns(1) ?? 80
fun main: int {
    val answer = task { 42 }
    val queue = Channel<int>(1)
    val items = ["a", "b"]
    var sum = 0
    for (i in 0 until 3) sum += i
    for (i, item in items) sum += i
    while (true) { break }
    if (sum != 4 || width() < 1 || ratio(3) != 1.5 || int(toCount(300)) != 300) return 1
    if (scale(7) != 1.75 || discount(1) != 9.5 || average(2) != 4.5) return 4
    if (await answer != 42 || await fetch() != "ok") return 2
    val label: string? = null
    if (!missing(label) || printName(label) != "" || printName("ok") != "ok" || tax(2) != 3.5) return 3
    return 0
}
AB
"$compiler" build --fast main.ab -o repairs
./repairs >out

cat >main.ab <<'AB'
import "abla/date"
fun next(d: UtcDate) { d.plusMonths(1) }
fun local(d: UtcDate) { d.inZone("Europe/Lisbon") }
fun main { val amount = 2.5.round() }
AB
reject --emit-llvm main.ab
expect 'cap the day at `dateDaysInMonth(year, month)`'
expect 'cannot look up daylight saving rules'
expect 'ties to even, use `roundEven`'
cat >main.ab <<'AB'
class UtcDate()
fun next(d: UtcDate) { d.plusMonths(1) }
fun local(d: UtcDate) { d.inZone("Europe/Lisbon") }
fun main { val amount = 2.round() }
AB
reject --emit-llvm main.ab
absent 'dateDaysInMonth'
absent 'daylight saving'
absent 'roundEven'

# A fallback is optional. Don't turn an ambiguous comparison into a conversion.
cat >main.ab <<'AB'
fun banner(s: string): string = s
fun printName(s: string?): string = banner(s)
fun tax(base: int): f64 = base + 1.5
fun reverse(n: int): f64 = 1.5 + n
fun scale(price: int): f64 = price * 0.25
fun discount(count: int): f64 = 10.5 - count
fun average(days: int): f64 = 9.0 / days
fun missing(name: string): bool = name == null
fun main { val label: string = null }
AB
reject --emit-llvm main.ab
expect 'Check `s` for null first, or use `s ?? ""`'
expect 'Convert the integer with `f64(base)`'
expect 'Convert the integer with `f64(n)`'
expect 'convert the integer with `f64(price)`'
expect 'convert the integer with `f64(count)`'
expect 'convert the integer with `f64(days)`'
expect 'write `string?` instead of `string` in its declaration'
expect 'use `string?` in its declaration'

# Identical help lines are printed only once per invocation.
echo 'fun present(other: string): bool = null != other
fun main {}' >main.ab
reject --emit-llvm main.ab
expect 'use `string?` in its declaration'

echo 'fun matchId(id: string): bool = id == 42
fun main {}' >main.ab
reject --emit-llvm main.ab
absent 'string?'
absent 'f64('

for module in abla/io/termnal abla/it abla/unknown-module; do
    echo "import \"$module\"
fun main {}" >main.ab
    reject --emit-llvm main.ab
    expect 'E_IMPORT_NOT_FOUND'
    if [[ $module == abla/io/termnal ]]; then
        expect 'Did you mean `import "abla/io/terminal"`?'
    else
        # abla/it is one edit from both abla/ct and abla/io.
        absent 'Did you mean'
    fi
done
# A generic used in another file has changed its type parameters.
cat >page.ab <<'AB'
class Page<T, K>(val items: array<T>, val key: K)
AB
cat >main.ab <<'AB'
import "page.ab"
fun read(page: Page<int>) {}
fun main {}
AB
reject --emit-llvm main.ab
expect '`Page` takes 2 type arguments. A use of it supplies 1.'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect 'generic.arity:Page:2:1'
absent 'type arguments'
sed 's/Page<int>/Page<int, string>/' main.ab >fixed.ab
"$compiler" --emit-llvm fixed.ab >/dev/null
reject --emit-llvm ../../tests/cases/generics/errors/method-arity.ab
expect '`Sack.remap` takes 1 type argument. A use of it supplies 3.'
cat >ticket.ab <<'AB'
class Ticket(val title: string, val owner: string)
AB
cat >main.ab <<'AB'
import "ticket.ab"
fun main { val issue = Ticket("Late") }
AB
reject --emit-llvm main.ab
expect 'required parameter `owner` is missing from `Ticket`: supply a value of type `string`'
reject --diagnostic-format=legacy --emit-llvm main.ab
expect 'required parameter `owner` is missing from `Ticket`'
absent 'supply a value of type'
sed 's/Ticket("Late")/Ticket("Late", owner = "Sam")/' main.ab >fixed.ab
"$compiler" --emit-llvm fixed.ab >/dev/null

# A field in the class body, and names and operators of other languages.
echo 'class Counter(val name: string) {
    var hits = 0
    val seen: Map<string, int> = Map()
    private var on = true
}
fun main { missing() }' >main.ab
reject --emit-llvm main.ab
expect '`var hits: int = 0`'
expect '`val seen: Map<string, int> = Map()`'
expect '`var on: bool = true`'
expect '3 parser'
cat >main.ab <<'AB'
fun digits(text: string): string {
    var out = ""
    for (c in text) out += c
    out
}
fun main {
    val stack = Stack<int>()
    val names = Set<string>()
    val half = float(3) / 2.0
    val text = str(3)
    val more = 5.toString()
    var xs = [1]
    xs = xs + [2]
    xs += 3
    val none = xs.size != null
}
AB
reject --emit-llvm main.ab
expect 'Use an array as a stack'
expect '`set<string>()`'
expect '`f64(3)`'
expect 'Use `"${3}"` to convert'
expect 'Use `"${5}"` to convert'
expect '`xs.appendAll([2])`'
expect '`xs.append(3)`'
expect 'This value is never null'
expect 'gives each byte as an `int`'
absent '"$c"'
cat >main.ab <<'AB'
class Stack<T>(val items: array<T>)
fun size(rows: array<string>): int = 1
fun main {
    val a = Stack<int>()
    val names = ["a"].filterBy { x -> true }
}
AB
reject --emit-llvm main.ab
absent 'Use an array as a stack'
cat >main.ab <<'AB'
class Names(val items: array<string>) {
    fun values(name: string): array<string> = items
    fun single(name: string): string? = null
}
fun due(date: LocalDate): int = 1
fun half(x: double): int = 1
fun main { val a = Names([]).first("x") }
AB
reject --emit-llvm main.ab
expect 'Its methods are `values`, `single`.'
expect '`utcIso8601Parse` reads `YYYY-MM-DD`'
expect 'Use `f64` for a floating-point number.'
printf 'class C(val n: int) {\n    private fun hidden(): int = n\n}\nfun main {}\n' >main.ab
reject --emit-llvm main.ab
expect '`private fun C.method() { … }`'
# A borrowed value is shown as the type it borrows.
cat >main.ab <<'AB'
import "abla/channel"
class Words(val values: array<string>)
fun send(words: Words, out: Channel<string>) {
    val list = words.values
    val t = thread { for (n in list) out.send(n) }
    await t
}
fun main { send(Words(["a"]), Channel<string>(4)) }
AB
reject --emit-llvm main.ab
expect 'A thread cannot capture `list` of type `array<string>`.'
# A function written with `=` returns what `set` stored. With a declared `void` or braces it returns nothing.
cat >main.ab <<'AB'
class Stats(val name: string, var hits: int = 0)
class Cache(val m: Map<string, Stats>) { fun put(k: string) = m.set(k, Stats(k)) }
fun put(var m: Map<string, Stats>, k: string) = if (k == "") m.clear() else m.set(k, Stats(k))
fun pick(var m: Map<string, Stats>, k: string) = when (k) { "" -> { m.set("a", Stats(k)) } else -> m.set(k, Stats(k)) }
fun main {}
AB
reject --emit-llvm main.ab
expect 'If the function returns nothing, declare it `: void` or write its body in braces: `{ … }`.'
[[ $(grep -cF 'This function returns the value `set` stored, which belongs to the map.' log) == 2 ]] || { cat log; exit 1; }
cat >main.ab <<'AB'
class Stats(val name: string, var hits: int = 0)
class Cache(val m: Map<string, Stats>) { fun put(k: string) { m.set(k, Stats(k)) } }
fun put(var m: Map<string, Stats>, k: string): void = if (k == "") m.clear() else m.set(k, Stats(k))
fun main {}
AB
"$compiler" check main.ab
echo 'port diagnostics: ok'
