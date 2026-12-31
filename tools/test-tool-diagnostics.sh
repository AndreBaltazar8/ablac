#!/usr/bin/env bash
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

reject() {
    cat >"$tmp/main.ab"
    status=0
    "$compiler" --emit-llvm "$tmp/main.ab" >/dev/null 2>"$tmp/errors" || status=$?
    if [[ $status != 1 || $(grep -c '^error\[' "$tmp/errors") != "$1" ]]; then
        cat "$tmp/errors" >&2
        exit 1
    fi
}
has() { grep -F -- "$1" "$tmp/errors" >/dev/null || { cat "$tmp/errors" >&2; exit 1; }; }
accept() {
    cat >"$tmp/main.ab"
    "$compiler" --emit-llvm "$tmp/main.ab" >/dev/null
}

reject 1 <<'AB'
import "abla/bytes"
fun main { val b = byteBuffer(); b.appendByte(255) }
AB
has 'Use `appendByteValue(255)`'
accept <<'AB'
import "abla/bytes"
fun main { val b = byteBuffer(); b.appendByteValue(255) }
AB
reject 1 <<'AB'
class ByteBuffer { fun appendByte(value: string) {} }
fun main { ByteBuffer().appendByte(255) }
AB
has 'to make text of it'
reject 1 <<'AB'
import "abla/yaml"
fun numeric(x: Yaml): bool = x.isNumber
fun main {}
AB
has 'Use `.isNumber()`'
reject 1 <<'AB'
import "abla/yaml"
fun count(x: Yaml): int = x.keys().size
fun main {}
AB
has 'Use `.keys`'
accept <<'AB'
import "abla/yaml"
fun numeric(x: Yaml): bool = x.isNumber()
fun count(x: Yaml): int = x.keys.size
fun main {}
AB
reject 1 <<'AB'
class Counter { fun plus(n: int): int = n }
fun main { val n = Counter().plus }
AB
if grep -F 'Use `.plus()`' "$tmp/errors"; then exit 1; fi
reject 1 <<'AB'
class Change(apply: bool)
fun enabled(c: Change): int = if (c.apply) 1 else 0
fun main {}
AB
has 'val apply: bool'
accept <<'AB'
class Change(val apply: bool)
fun enabled(c: Change): int = if (c.apply) 1 else 0
fun main {}
AB
reject 1 <<'AB'
import "abla/bytes"
fun add(b: ByteBuffer) { b.appendText("ok") }
fun main {}
AB
has 'var b: ByteBuffer'
accept <<'AB'
import "abla/bytes"
fun add(var b: ByteBuffer) { b.appendText("ok") }
fun main { val b = byteBuffer()
    add(b) }
AB
reject 1 <<'AB'
import "abla/yaml"
fun main { val l = YamlLimits(maxBytes = 512) }
AB
has 'Available parameters include'
has '`maximumBytes`'
reject 1 <<'AB'
import "abla/yaml"
fun main { val l = yamlDefaultLimits().copy(maxBytes = 512) }
AB
has '`YamlLimits` has no field called `maxBytes`'
has '`maximumBytes`'
accept <<'AB'
import "abla/yaml"
fun main { val l = YamlLimits(maximumBytes = 512) }
AB
reject 1 <<'AB'
import "abla/process"
fun main: int = command("true").run(timeoutMilliseconds = 1)
AB
has 'E_NAMED_ARGUMENT_TARGET'

# Apply the snippets from the actual diagnostics. A compilable replacement
# that captures one of the decoys here must still fail on output.
reject 10 <<'AB'
import "abla/io"
import "abla/csv"
import "abla/integer"
fun number(): int = 2
fun show(text: string) { println(text) }
fun main {
    val value = 999
    val x = 33
    val y = 44
    val count = 2
    val text = "99"
    val raw = "17"
    val a = [0]
    val xs = [1]
    println(csvRecord(["units", count]))
    println("units " + count)
    show((count+1)*2)
    show(count + number())
    println(2 + " guests")
    val price: int = raw
    val units: int = 1.5
    xs.push(count)
    val d = Map<string, int>()
    d["tea"] = count
    val total = d.get("tea", 0)
    println("$price/$units/${xs.size}/$total")
}
AB
has 'to make text of it: `"$count"`'
has 'Use `"$count"` for the right operand'
has 'Use `"${2}"` for the left operand'
has 'int(1.5)'
has 'raw.parseInt()'
has 'xs.append(count)'
has 'd.set("tea", count)'
has 'd.get("tea") ?? 0'
has '`"${(count+1)*2}"`'
has '`"${count + number()}"`'
sed -i '
    s/"units", count/"units", "$count"/
    s/"units " + count/"units " + "$count"/
    s/show((count+1)\*2)/show("${(count+1)*2}")/
    s/show(count + number())/show("${count + number()}")/
    s/println(2 +/println("${2}" +/
    s/= raw$/= raw.parseInt() ?? 0/
    s/= 1.5$/= int(1.5)/
    s/xs.push(count)/xs.append(count)/
    s/d\["tea"\] = count/d.set("tea", count)/
    s/d.get("tea", 0)/d.get("tea") ?? 0/
' "$tmp/main.ab"
"$compiler" build --fast "$tmp/main.ab" -o "$tmp/repaired"
"$tmp/repaired" >"$tmp/out"
printf 'units,2\nunits 2\n6\n4\n2 guests\n17/1/2/2\n' | diff -u - "$tmp/out"

# A class needs a real comparison key. Apply the emitted statement verbatim
# with decoy locals in scope, including the names bound by the comparator.
reject 1 <<'AB'
import "abla/io"
class Row(val seen: bool, val name: string)
fun main {
    val value = 999
    val x = Row(true, "z")
    val y = Row(false, "w")
    val a = [x, y]
    val rows = [Row(true, "b"), Row(false, "a")]
    rows.sort()
}
AB
repair=$(awk -F'`' '/^help: Compare a field/ {print $2}' "$tmp/errors")
[[ "$repair" == 'val sorted = rows.sortedBy { x, y -> x.name < y.name }' ]] || { cat "$tmp/errors"; exit 1; }
sed -i "s/rows.sort()/$repair/" "$tmp/main.ab"
sed -i '/val sorted =/a\    println("${sorted[0].name} ${sorted[1].name} ${x.name} ${y.name} $value")' "$tmp/main.ab"
"$compiler" build --fast "$tmp/main.ab" -o "$tmp/reordered"
[[ $("$tmp/reordered") == 'a b z w 999' ]]

reject 1 <<'AB'
class Flag(val enabled: bool)
fun main { val flags = [Flag(true)]; flags.sort() }
AB
has 'compares an orderable field or a derived key'
reject 1 <<'AB'
fun main { val words = ["b", "a"]; words.sort() }
AB
has 'val sorted = words.sortedBy { x, y -> x < y }'

# A nullable payload has two independent exits, failure and EOF.
reject 1 <<'AB'
import "abla/csv"
import "abla/result"
fun rows(): Result<int> {
    var r = csvReader("a,b") ?? return
    while (true) {
        val row = r.nextRow() ?? break
        val s = row[0] + row[1]
    }
    Ok(0)
}
fun main {}
AB
has 'result.propagate-type:Result<array<string>?>'
has 'val next = r.nextRow() ?? return'
has 'val row = next ?? break'
if grep -F 'valueOrNull' "$tmp/errors"; then exit 1; fi
sed 's/val row = r.nextRow() ?? break/val next = r.nextRow() ?? return; val row = next ?? break/' "$tmp/main.ab" >"$tmp/fixed.ab"
"$compiler" --emit-llvm "$tmp/fixed.ab" >/dev/null
reject 2 <<'AB'
import "abla/csv"
import "abla/result"
fun main {
    var r = csvReader("a,b").unwrap()
    while (true) {
        val row = r.nextRow() ?? break
        val s = row[0]
        val other = missing
    }
}
AB
has 'does not declare a `Result`'
has 'if (next is Err)'
has 'identifier:missing'

reject 1 <<'AB'
fun first(row: array<string>?): string = row[0]
fun main {}
AB
has '`row` is `array<string>?` and may be null'
has 'Handle `null` before indexing'
has 'index.receiver:nullable:array:string'
accept <<'AB'
fun first(row: array<string>?): string {
    if (row == null) return ""
    row[0]
}
fun main {}
AB

reject 1 <<'AB'
import "abla/csv"
import "abla/result"
fun main {
    var r = csvReader("a,b").unwrap()
    for (row in r) { val first = row[0] }
}
AB
has 'Call `r.nextRow()` in a `while` loop'
has 'Handle an error first'
has 'end of file'
reject 1 <<'AB'
import "abla/io/lines"
fun read(var lines: LineReader) { for (line in lines) {} }
fun main {}
AB
has 'Call `lines.readLine` with a byte limit'
reject 1 <<'AB'
class CsvReader(val n: int)
fun main { for (row in CsvReader(1)) {} }
AB
has 'Use an array, a string, a generator or a range'

reject 1 <<'AB'
import "abla/fs"
import "abla/io"
fun main {
    val saved = Path("x").writeTextAtomic("hello")
    if (!saved.succeeded) println("${saved.operation} ${saved.errorCode}")
}
AB
has '`writeTextAtomic` returns a `bool`'
has 'writeTextAtomicResult'
has 'member:bool.succeeded'
reject 3 <<'AB'
import "abla/fs"
fun main {
    val a = Path("x").writeText("one")
    val b = Path("y").writeText("two")
    if (!a.succeeded) return
    if (!b.succeeded) return
    val x = b.unrelated
}
AB
has '`writeText` returns a `bool`'
has 'member:bool.unrelated'
reject 1 <<'AB'
class Mock { fun writeText(s: string): bool = true }
fun main { val saved = Mock().writeText("x"); if (!saved.succeeded) return }
AB
has 'member:bool.succeeded'
if grep -F 'writeTextAtomicResult' "$tmp/errors"; then exit 1; fi

reject 1 <<'AB'
import "abla/text"
fun main { val fields = "one,two".split(',') }
AB
has 'Single quotes give the byte value `44`. For text, use `","`.'
reject 1 <<'AB'
fun main { val text = "abc" + '"' }
AB
has 'For text, use `"\""`.'
accept <<'AB'
import "abla/text"
fun main { val fields = "one,two".split(",") }
AB

reject 1 <<'AB'
import "abla/io"
fun main { val file = readFile("notes") }
AB
has 'use `Path("notes")`'
if grep -F 'readLine' "$tmp/errors"; then exit 1; fi
reject 1 <<'AB'
fun main { val file = File("notes") }
AB
has 'call `.readTextResult()`'
accept <<'AB'
fun readFile(n: int): int = n
fun main { val n = readFile(42) }
AB

reject 2 <<'AB'
fun main {
    val counts = Map<string, int>()
    counts.put("a", 1)
    if (counts.containsKey("a")) return
}
AB
has 'Use `.has(key)`'
has 'Use `.set(key, value)`'
accept <<'AB'
fun main {
    val counts = Map<string, int>()
    counts.set("a", 1)
    if (counts.has("a")) return
}
AB

reject 1 <<'AB'
fun main { val total = 3; println(total) }
AB
has 'Import `abla/io`.'
reject 1 <<'AB'
fun main { println(',') }
AB
has 'For text, use `","`.'
accept <<'AB'
import "abla/io"
fun main { val total = 3; println(total) }
AB

reject 2 <<'AB'
fun main {
    val parsed = "{}".parseJson()
    val text = JSON.stringify([1])
}
AB
has 'use `jsonParse("{}")`'
has 'jsonStringify(jsonArray([jsonInteger(1)]))'
accept <<'AB'
import "abla/json"
fun main {
    val parsed = jsonParse("{}")
    val text = jsonStringify(jsonArray([jsonInteger(1)]))
}
AB

reject 2 <<'AB'
import "abla/test"
fun main { assertEquals(3, 1 + 2); assertTrue(true, "works") }
AB
has 'use `expectEqual` with the actual value first'
has 'use `expect` with the condition'
reject 1 <<'AB'
fun main { assertEquals([1], [1]) }
AB
if grep -F 'expectEqual' "$tmp/errors"; then exit 1; fi
accept <<'AB'
import "abla/test"
fun main: int { expectEqual(1 + 2, 3); expect(true, "works"); testsPassed() }
AB

reject 3 <<'AB'
fun main {
    val a = Date.now()
    val b = LocalDate.parse("2026-03-04")
    val c = now()
}
AB
has 'Use `realtimeMilliseconds()`'
has 'For YYYY-MM-DD, use `utcIso8601Parse`'
has 'Use `utcNow()`'
reject 1 <<'AB'
import "abla/date"
fun main { val y = utcIso8601Parse("2026-03-04").year }
AB
has 'pass the time to `utcDate` before reading `.year`'
reject 1 <<'AB'
fun main { val a = Date.now(1) }
AB
if grep -F realtimeMilliseconds "$tmp/errors"; then exit 1; fi
accept <<'AB'
import "abla/date"
import "abla/process/time"
fun main {
    val ms = utcIso8601Parse("2026-03-04") ?? return
    val year = utcDate(ms).year
    val now = realtimeMilliseconds()
    val today = utcNow()
}
AB

reject 1 <<'AB'
import "abla/http/client"
fun main {}
AB
has 'Import `abla/http` for `HttpClient`'
reject 1 <<'AB'
fun main { val r = http.get("/") }
AB
has 'pass the path to `httpGet`'
reject 1 <<'AB'
import "abla/http"
fun main { val r = httpGet("/"); val status = r.statusCode }
AB
has '`httpGet` builds a request'
reject 1 <<'AB'
import "abla/http"
fun main { val r = httpGet("/"); val body = r.text() }
AB
has 'before reading `.response.status` or `.response.body`'
reject 1 <<'AB'
class HttpRequest(val path: string)
fun main { val status = HttpRequest("/").statusCode }
AB
if grep -F 'httpGet' "$tmp/errors"; then exit 1; fi
accept <<'AB'
import "abla/http"
fun read(client: HttpClient): string {
    val result = client.send(httpGet("/"))
    if (result.succeeded && result.complete && result.response.status == 200) return result.response.body
    ""
}
fun main {}
AB

reject 2 <<'AB'
class Row(val n: int)
fun main {
    val counts = Map<string, int>()
    counts.put("a", 1)
    val n = Row(1).number
}
AB
has 'main.ab:4:12'
has 'main.ab:5:20'

reject 1 <<'AB'
import "abla/fs"
fun main { val log = Path("app.log"); val bytes = log.size }
AB
has 'call `log.info()`'
has '`log.text.size` counts bytes in the path itself'
accept <<'AB'
import "abla/fs"
fun main { val info = Path("app.log").info(); if (info.isFile()) { val bytes = info.size } }
AB
reject 1 <<'AB'
class Path(val text: string)
fun main { val bytes = Path("x").size }
AB
if grep -F 'file size in bytes' "$tmp/errors"; then exit 1; fi

reject 1 <<'AB'
import "abla/json"
fun main { val data = jsonArray([]); data.append(jsonInteger(2)) }
AB
has 'to an `array<Json>` first'
reject 1 <<'AB'
import "abla/json"
fun main { val data = jsonArray([]); val s = data.stringify() }
AB
has 'Use `jsonStringify(data)`'
accept <<'AB'
import "abla/json"
fun main { val rows: array<Json> = []; rows.append(jsonInteger(2)); val s = jsonStringify(jsonArray(rows)) }
AB
reject 2 <<'AB'
class Json(val id: int)
fun main { val data = Json(2); data.append(2); val s = data.stringify() }
AB
if grep -F 'abla/json' "$tmp/errors"; then exit 1; fi

reject 1 <<'AB'
import "abla/http"
fun handle(req: HttpRequest) { val body = req.json() }
fun main {}
AB
has 'import "abla/http/json" and call `req.parseJson()`'
reject 1 <<'AB'
import "abla/http"
fun handle(req: HttpRequest) { val book = req.params.get("code") }
fun main {}
AB
has 'read the raw path segment'
reject 1 <<'AB'
import "abla/http"
fun handle(req: HttpRequest) { val body = req.text() }
fun main {}
AB
has 'request text from `.body`'
accept <<'AB'
import "abla/http"
import "abla/http/json"
fun handle(req: HttpRequest) {
    val book = req.routeParameter("code")
    val body = req.parseJson()
    if (body.succeeded) { val data = body.value }
}
fun main {}
AB
reject 2 <<'AB'
class HttpRequest(val data: string)
fun main { val req = HttpRequest(""); val a = req.params; val b = req.json() }
AB
if grep -E 'routeParameter|parseJson' "$tmp/errors"; then exit 1; fi

reject 1 <<'AB'
import "abla/csv"
fun find(table: CsvTable) { val units = table.columnIndex("units") }
fun main {}
AB
has 'Use `csvColumnIndex(table.header, "units")`'
accept <<'AB'
import "abla/csv"
import "abla/result"
fun find(table: CsvTable): Result<int> = csvColumnIndex(table.header, "units")
fun main {}
AB
reject 1 <<'AB'
class CsvTable(val id: int)
fun main { val units = CsvTable(0).columnIndex("units") }
AB
if grep -F 'csvColumnIndex' "$tmp/errors"; then exit 1; fi

reject 1 <<'AB'
import "abla/json"
fun main { val items = jsonArray() }
AB
has 'For an empty JSON array use `jsonArray([])`'
accept <<'AB'
import "abla/json"
fun main { val items = jsonArray([]) }
AB
reject 1 <<'AB'
fun jsonArray(n: int): int = n
fun main { val items = jsonArray() }
AB
if grep -F 'array<Json>' "$tmp/errors"; then exit 1; fi

reject 1 <<'AB'
import "abla/csv"
fun find(table: CsvTable) { val units = table.header.indexOf("units") }
fun main {}
AB
has 'Use `csvColumnIndex(table.header, "units")`'
reject 1 <<'AB'
import "abla/csv"
class Other(val header: array<string>?)
fun find(table: Other) { val units = table.header.indexOf("units") }
fun main {}
AB
if grep -F 'csvColumnIndex' "$tmp/errors"; then exit 1; fi

reject 1 <<'AB'
import "abla/io"
fun main { while (true) { val line = readLine() ?? break; println(line) } }
AB
has 'Use `readInputLine()` from `abla/io`. Check `.errorCode` first, then `.available`'
accept <<'AB'
import "abla/io"
fun main: int {
    while (true) {
        val line = readInputLine()
        if (line.errorCode != 0) return 1
        if (!line.available) break
        println(line.text)
    }
    0
}
AB
reject 1 <<'AB'
fun readLine(): string = ""
fun main { val line = readLine() ?? "none" }
AB
has 'Remove `??` and the fallback.'

reject 1 <<'AB'
import "abla/csv"
fun main { for (row in csvRows("1,a")) {} }
AB
has 'then loop over `.value.rows`'
reject 1 <<'AB'
import "abla/csv"
import "abla/result"
fun main { for (row in csvRows("1,a").unwrap()) {} }
AB
has 'Loop over the table'
accept <<'AB'
import "abla/csv"
import "abla/result"
fun main {
    val parsed = csvRows("1,a")
    if (parsed is Err) return
    for (row in parsed.value.rows) {}
}
AB
reject 1 <<'AB'
import "abla/result"
class CsvTable(val id: int)
fun show(t: Result<CsvTable>) { for (row in t) {} }
fun main {}
AB
if grep -F '.rows' "$tmp/errors"; then exit 1; fi

for name in rename renameTo; do
    reject 1 <<AB
import "abla/fs"
fun main { Path("in").$name(Path("out")) }
AB
    has 'Use `.moveTo` with a destination `Path`'
done
accept <<'AB'
import "abla/fs"
fun rename(p: Path, newName: string): bool = p.moveTo(p.parent().child(newName))
fun main {}
AB
reject 1 <<'AB'
class Path(val name: string)
fun main { Path("in").renameTo(Path("out")) }
AB
if grep -F '.moveTo' "$tmp/errors"; then exit 1; fi

reject 1 <<'AB'
import "abla/process/arguments"
fun main { val name = processArgument(0) ?? "guest" }
AB
has 'Check `processArgumentCount()` first'
accept <<'AB'
import "abla/process/arguments"
fun main { val name = if (processArgumentCount() == 0) "guest" else processArgument(0) }
AB
reject 1 <<'AB'
fun processArgument(i: int): string = ""
fun main { val name = processArgument(0) ?? "guest" }
AB
has 'Remove `??` and the fallback.'

reject 1 <<'AB'
import "abla/fs"
fun main { val file = Path("notes"); file.isFile() }
AB
has 'Call `file.info().isFile()`'
reject 1 <<'AB'
import "abla/fs"
fun folder(p: Path): bool = p.isDirectory()
fun main {}
AB
has 'Call `p.info().isDirectory()`'
accept <<'AB'
import "abla/fs"
fun folder(p: Path): bool = p.info().isDirectory()
fun main { val file = Path("notes"); file.info().isFile() }
AB
reject 1 <<'AB'
class Path(val name: string)
fun main { Path("notes").isFile() }
AB
if grep -F '.info()' "$tmp/errors"; then exit 1; fi

reject 1 <<'AB'
class Runner(val seconds: int)
fun main { val times = [Runner(42)].sortedBy { r -> r.seconds } }
AB
has 'import "abla/array/sort" and use `sortedByKey`'
has 'expected a lambda with 2 parameters, but this one declares 1'
accept <<'AB'
import "abla/array/sort"
class Runner(val seconds: int)
fun main { val times = [Runner(42)].sortedByKey { r -> r.seconds } }
AB
reject 1 <<'AB'
class Runner(val seconds: int)
fun main { val times = [Runner(42)].sortedBy { a, b -> a.seconds - b.seconds } }
AB
has 'a comparison that returns `bool`'
