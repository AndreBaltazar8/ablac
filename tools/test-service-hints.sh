#!/usr/bin/env bash
# Success flags on library result records and named arguments to automatic copy.
set -euo pipefail
compiler=${1:-build/ablac}
out=build/service-hints
mkdir -p "$out"
refuse() {
    local file=$out/$1.ab
    cat > "$file"
    if "$compiler" --emit-llvm "$file" >/dev/null 2>"$out/$1.log"; then
        echo "accepted $file" >&2
        exit 1
    fi
}
refuse read <<'AB'
import "abla/fs"
fun main: bool = Path("x").readTextResult() is Err
AB
refuse write <<'AB'
import "abla/fs"
fun main: bool = Path("x").writeTextAtomicResult("a") is Ok
AB
refuse json <<'AB'
import "abla/http"
import "abla/http/json"
fun main: int {
    val parsed = httpGet("/").parseJson() ?? return 1
    0
}
AB
refuse propagate <<'AB'
import "abla/http"
import "abla/http/json"
import "abla/result"
fun parse(): Result<int> {
    val parsed = httpGet("/").parseJson() ?? return
    Ok(1)
}
fun main {}
AB
for f in read write; do
    { echo 'import "abla/result"'; cat "$out/$f.ab"; } | refuse "$f-imported"
done
refuse copy <<'AB'
import "abla/http/event"
fun main {
    val options = httpEventServerOptions().copy(maximumRequestBytes = 10)
}
AB
refuse typo <<'AB'
class Point(val left: int, val right: int)
fun main: int = Point(0, 0).copy(rigth = 1).left
AB
refuse local <<'AB'
class FileReadResult(val succeeded: bool, val errorCode: int)
fun main: bool = FileReadResult(true, 0) is Err
AB
refuse written <<'AB'
class User(val age: int) {
    fun copy(n: int): int = n
}
fun main: int = User(3).copy(age = 5)
AB
for f in read write read-imported write-imported; do
    grep -F '.succeeded' "$out/$f.log"
    grep -F '.errorCode' "$out/$f.log"
done
grep -F '.succeeded' "$out/propagate.log"
grep -F 'parsed.succeeded' "$out/json.log"
grep -F 'parsed.value' "$out/json.log"
grep -F 'HttpEventServerOptions' "$out/copy.log"
grep -F 'maximumBodyBytes' "$out/copy.log"
grep -F 'Point' "$out/typo.log"
grep -F 'did you mean `right`' "$out/typo.log"
if grep -F '`.succeeded`' "$out/local.log" || grep -F 'field called' "$out/written.log"; then exit 1; fi

# A failed lookup can flow through ?? return as never. The JSON conversion
# must not outrank the lookup, including when it happened in an earlier local.
for init in 'req.parseJson().value' 'parsed.value'; do
    binding=''
    if [[ $init == parsed.value ]]; then binding='val parsed = req.parseJson()'; fi
    refuse missing-json <<AB
import "abla/http"
import "abla/json"
fun serve(req: HttpRequest): Json {
    $binding
    val n = $init.intOrNull("n") ?? return jsonNull()
    \$json {"n": n}
}
fun main {}
AB
    grep -F 'add `import "abla/http/json"`' "$out/missing-json.log"
    if grep -F ablaJsonValue "$out/missing-json.log"; then exit 1; fi
    { echo 'import "abla/http/json"'; cat "$out/missing-json.ab"; } >"$out/with-json.ab"
    "$compiler" --emit-llvm "$out/with-json.ab" >/dev/null
done
# An unrelated error does not turn a genuine never into a failed lookup.
refuse genuine-never <<'AB'
import "abla/json"
import "abla/process/exit"
fun stop(): never = panic("stop")
fun serve(): Json {
    val bad = missing()
    val n = stop()
    $json {"n": n}
}
fun main {}
AB
grep -F 'call.overload-ambiguous:ablaJsonValue(never)' "$out/genuine-never.log"

# The context router takes a function, not a response or a plain handler.
for arg in 'httpText("no", 404)' miss; do
    refuse fallback <<AB
import "abla/http"
class Desk(val n: int)
fun miss(req: HttpRequest): HttpResponse = httpText("no", 404)
fun main {
    val r = httpContextRouter<Desk>()
    r.notFound($arg)
}
AB
    signature='fun missing(req: HttpRequest, var context: Desk): HttpResponse = httpText("not found", 404)'
    grep -F "$signature" "$out/fallback.log"
    { sed 's/r.notFound(.*)/r.notFound(missing)/' "$out/fallback.ab"; echo "$signature"; } >"$out/repaired.ab"
    "$compiler" --emit-llvm "$out/repaired.ab" >/dev/null
done
refuse extension <<'AB'
class Box<T>(val x: T)
fun <T> Box<T>.label(text: string): string = text
fun main {
    val b = Box<int>(2)
    b.label(1)
    b.label()
}
AB
grep -F 'Box<int>.label' "$out/extension.log"
if grep -E '^(help|error).*__abla_on_' "$out"/{fallback,extension}.log; then exit 1; fi

# Check the suggested edit against the real constructor, including its
# default options. A context of the wrong type or a shadowed name must
# leave the ordinary argument diagnostics alone.
event_call() {
    refuse "$1" <<AB
import "abla/http"
import "abla/http/event"
import "abla/net"
class Desk(val n: int)
fun main {
    val r = httpContextRouter<Desk>()
    $3
    val s = httpEventServer(r, $2)
}
AB
}
for opts in '' ', httpEventServerOptions()'; do
    event_call event "Desk(0), ipv4Loopback(0)$opts" ''
    grep -F 'Use `httpEventServerContext`' "$out/event.log"
    sed 's/httpEventServer(/httpEventServerContext(/' "$out/event.ab" >"$out/context.ab"
    "$compiler" --emit-llvm "$out/context.ab" >/dev/null
done
event_call context-type '1, ipv4Loopback(0)' ''
event_call context-address 'Desk(0), 0' ''
event_call context-options 'Desk(0), ipv4Loopback(0), true' ''
event_call context-local 'Desk(0), ipv4Loopback(0)' 'val httpEventServerContext = 1'
if grep -F 'Use `httpEventServerContext`' "$out"/context-{type,address,options,local}.log; then exit 1; fi

# The copyable dispatcher puts a context behind a plain interface in
# abla/http. The author cannot change the interface or move a borrowed field.
refuse resource-context <<'AB'
import "abla/http"
import "abla/http/event"
import "abla/net"
resource class Connection(val n: int)
class State(val client: Connection)
fun main: int {
    val r = httpContextRouter<State>()
    httpEventServerContext(r, State(Connection(1)), ipv4Loopback(0)).run()
}
AB
grep -F 'This dispatcher needs a copyable context.' "$out/resource-context.log"
grep -F 'import "abla/http/event/owned" and use `httpEventServerOwned`' "$out/resource-context.log"
sed 's/httpEventServerContext(/httpEventServer(/' "$out/resource-context.ab" | refuse resource-plain
grep -F 'use `httpEventServerOwned`' "$out/resource-plain.log"
if grep -F 'Use `httpEventServerContext`' "$out/resource-plain.log"; then exit 1; fi
{
    echo 'import "abla/http/event/owned"'
    sed 's/httpEventServerContext(/httpEventServerOwned(/' "$out/resource-context.ab"
} > "$out/resource-owned.ab"
"$compiler" --emit-llvm "$out/resource-owned.ab" >/dev/null

refuse route-parameter <<'AB'
import "abla/http"
fun read(req: HttpRequest): string = req.pathParameter("id")
fun main {}
AB
grep -F 'Use `req.routeParameter("id")` for the raw route value.' "$out/route-parameter.log"
sed 's/pathParameter/routeParameter/' "$out/route-parameter.ab" > "$out/route-ok.ab"
"$compiler" --emit-llvm "$out/route-ok.ab" >/dev/null
sed 's/import "abla\/http"/class HttpRequest(val path: string)/' "$out/route-parameter.ab" | refuse route-local
if grep -F 'routeParameter' "$out/route-local.log"; then exit 1; fi
if grep -E '^help: .*resource interface|^help: .*move\(name\)|^help: .*borrow\(name\)' "$out/resource-context.log"; then exit 1; fi
sed 's/class State(val client: Connection)/class State(val port: int)/;s/State(Connection(1))/State(1)/' \
    "$out/resource-context.ab" >"$out/plain-context.ab"
"$compiler" --emit-llvm "$out/plain-context.ab" >/dev/null

refuse text-file <<'AB'
import "abla/http"
fun main: HttpResponse = httpFile("help.txt")
AB
grep -F 'readTextResult()' "$out/text-file.log"
grep -F 'Check `succeeded`' "$out/text-file.log"
refuse unrelated-file <<'AB'
fun main = httpFile("help.txt")
AB
if grep -F 'readTextResult()' "$out/unrelated-file.log"; then exit 1; fi
refuse unrelated-context <<'AB'
interface HttpContextDispatcher { fun n(): int }
private class HttpContextHeld<C>(val context: C) : HttpContextDispatcher {
    fun n(): int = 0
}
resource class Connection(val n: int)
fun main: int = HttpContextHeld<Connection>(Connection(1)).n()
AB
grep -F 'interface.affine-into-plain:' "$out/unrelated-context.log"
if grep -F 'httpEventServerOwned' "$out/unrelated-context.log"; then exit 1; fi

# A command-line client reading JSON configuration and sending files. The error
# for a missing import already suggests abla/fs/walk. Check the next steps too.
refuse file-client <<'AB'
import "abla/fs"
import "abla/fs/walk"
import "abla/http"
import "abla/http/json"
import "abla/json"
import "abla/net"
import "abla/result"
fun main {
    val read = Path("config.json").readTextResult()
    val value = read.value
    val address = httpIpv4Client("localhost", ipv4Loopback(8000))
    val port = jsonParse("{}").value.intOrNull("port")
    val missing = httpIpv4Client("localhost", "127.0.0.1", port)
    val client = httpIpv4Client("localhost", "127.0.0.1", 8000)
    val req = httpPostJson("/", "{}")
    val sent = httpGet("/").send()
    val ok = client.send(httpGet("/")).ok
    val walk = Path(".").walk()
    for (entry in walk) {}
    val path = walk.next().value.path
}
AB
log=$out/file-client.log
grep -F 'Keep the read result.' "$log"
grep -F 'httpIpv4Client("127.0.0.1:8080", "127.0.0.1", 8080)' "$log"
grep -F 'require an integer from 1 to 65535' "$log"
grep -F 'For JSON text, parse it with `jsonParse`' "$log"
grep -F 'Pass a path such as `/index`' "$log"
grep -F 'Check `.succeeded` and `.complete` first' "$log"
grep -F 'Keep the walk and call `.next()`' "$log"
grep -F 'before using the file information' "$log"

# The CLI folds repeated help. Exercise the other two sites in their own file.
refuse file-client-calls <<'AB'
import "abla/fs"
import "abla/fs/walk"
import "abla/json"
fun main {
    val config = jsonParse(Path("config.json").readTextResult())
    val walk = Path(".").walk()
    val file = walk.next().isFile()
}
AB
grep -F 'Keep the read result.' "$out/file-client-calls.log"
grep -F 'before using the file information' "$out/file-client-calls.log"

refuse local-client <<'AB'
class FileWalk(val number: int)
class FileReadResult(val number: int)
class HttpClientResult(val number: int)
class HttpRequest(val number: int)
fun jsonParse(text: string): string = text
fun httpPostJson(path: string, value: int): int = value
fun httpIpv4Client(name: string, host: string, port: int): int = port
fun main {
    val read = FileReadResult(1)
    val value = read.value
    val config = jsonParse(read)
    val port: int? = null
    val client = httpIpv4Client("localhost", "127.0.0.1", port)
    val req = httpPostJson("/", "{}")
    val ok = HttpClientResult(1).ok
    val sent = HttpRequest(1).send()
    for (entry in FileWalk(0)) {}
}
AB
if grep -E 'Keep the read result|Keep the walk|1 to 65535|For JSON text|HTTP client|response.status' "$out/local-client.log"; then exit 1; fi
