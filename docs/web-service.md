# A small web service

This loopback service stores a count for each item. A POST of
`{"name": "red tea", "count": 0}` to `/stock` creates an entry. A GET of
`/stock/red%20tea?label=a+b` should return a count of zero and the label
`"a b"`. Save the first file as `api.ab` and the second as `stock.test.ab`
in an empty directory on Linux. After each edit, build and test together.

```sh
ablac build api.ab --fast -o api && ablac test --fast stock.test.ab
```

The test launches `./api`. Running the test alone can give you a passing
result for yesterday's executable. The `&&` skips the test if the build fails.
Here `--fast` shortens the build of both programs. Before shipping, run
`ablac build api.ab -o api && ablac test stock.test.ab` to test the optimized service.

For a [browser client](browser.md) use the same origin for the API and
the generated files. For persistent state, see [a PostgreSQL context](networking.md#share-one-postgresql-connection)
or [bind a value and read a count with SQLite](packages.md#call-sqlite-and-receive-a-row).

## Decode and validate before changing state

Here `stringOrNull` gives one answer for a missing field, JSON null and a
wrong type. To tell clients which field failed and why, see
[decode into a class](json.md#read-an-array-of-records).

The two parsers report failure differently.

| Input | Check | On success |
| --- | --- | --- |
| JSON body | `if (!body.succeeded)` | Read fields from `body.value`. |
| Query | `if (query is Err)` | Use `query.value.single("label")` to require exactly one label. Check that result too. |

`intOrNull` rejects a quoted number. `value.get("count").asInt()`
returns zero for a missing field, a quoted number or a fraction. Here zero is
a real stock count, so validate before saving. The decoder also rejects a name
that cannot serve as one path segment. The router gives you the raw segment.
Decode it once with `percentDecode`. In a path, a plus stays a plus. In a
query, a plus means a space.

```abla file=api.ab
import "abla/result"
import "abla/text"
import "abla/http"
import "abla/http/event"
import "abla/http/json"
import "abla/http/form"
import "abla/io"
import "abla/net"
import "abla/json"
import "abla/process/environment"
import "abla/process/time"
import "abla/integer"

class Item(val name: string, val count: int)
class State(val stock: Map<string, int>, val upstream: int)

var stopping: bool by TVar(false)
var ticks: int by TVar(0)

fun health(req: HttpRequest, var state: State): HttpResponse {
    val count = atomic { ticks }
    httpJsonValue($json {"ticks": count})
}

fun bad(message: string): HttpResponse = httpJsonValue($json {"error": message}, 400)

fun decode(value: Json): Item? {
    val name = value.stringOrNull("name") ?? return null
    val count = value.intOrNull("count") ?? return null
    if (name.trim() == "" || name == "." || name == "..") return null
    if (name.contains("/") || name.contains("\u{0}") || count < 0) return null
    Item(name, count)
}

fun save(req: HttpRequest, var state: State): HttpResponse {
    val body = req.parseJson()
    if (!body.succeeded) {
        val status = if (body.error.code == "unsupported_media_type") 415 else 400
        return httpJsonValue($json {"error": body.error.message}, status)
    }
    val item = decode(body.value) ?? return bad("expected name and non-negative count")
    state.stock.set(item.name, item.count)
    println(jsonStringify($json {"event": "save", "name": item.name, "count": item.count}))
    httpJsonValue($json {"saved": item.name}, 201)
}

fun readStock(req: HttpRequest, var state: State): HttpResponse {
    val name = percentDecode(req.routeParameter("name")) ?? return bad("bad path")
    val count = state.stock.get(name) ?? return httpJsonValue($json {"error": "not found"}, 404)
    val query = req.parseQuery()
    if (query is Err) return bad("invalid query")
    val label = query.value.single("label")
    if (label is Err) return bad("one label required")
    httpJsonValue($json {"name": name, "count": count, "label": label.value})
}

fun checkStock(req: HttpRequest, var state: State): HttpResponse {
    val port = state.upstream
    val client = httpIpv4Client("127.0.0.1:$port", "127.0.0.1", port, 4096, 250, 400)
    val result = client.send(httpGet("/health"))
    if (!result.succeeded || !result.complete) {
        val reason = if (result.error != "") result.error
            else if (result.transportReason != "") result.transportReason
            else "incomplete response"
        return httpJsonValue($json {"error": reason}, 504)
    }
    if (result.response.status != 200) return httpJsonValue($json {"error": "bad status"}, 502)
    val body = result.response.parseJson()
    if (!body.succeeded) return httpJsonValue($json {"error": "invalid response"}, 502)
    httpJsonValue(body.value)
}

fun missing(req: HttpRequest, var state: State): HttpResponse =
    httpJsonValue($json {"error": "no such route"}, 404)

fun routes(): HttpContextRouter<State> {
    val router = httpContextRouter<State>()
    router.post("/stock", save)
    router.get("/stock/:name", readStock)
    router.get("/health", health)
    router.get("/check", checkStock)
    router.notFound(missing)
    router
}

fun main: int {
    val port = processEnvironmentOr("PORT", "0").parseDigits() ?? -1
    if (port < 0 || port > 65535) {
        eprintln(jsonStringify($json {"event": "config", "message": "PORT must be 0 to 65535"}))
        return 2
    }
    val upstream = processEnvironmentOr("UPSTREAM", "9001").parseDigits() ?? -1
    if (upstream < 1 || upstream > 65535) {
        eprintln(jsonStringify($json {"event": "config", "message": "UPSTREAM must be 1 to 65535"}))
        return 2
    }
    val router = routes()
    val opts = httpEventServerOptions().copy(drainTimeoutMilliseconds = 500)
    val server = httpEventServerContext(router, State(Map(), upstream), ipv4Loopback(port), opts)
    if (server.listenError() != 0) {
        eprintln(jsonStringify($json {"event": "bind", "error": server.listenError()}))
        return 1
    }
    val heartbeat = thread {
        while (!atomic { stopping }) {
            sleep(100)
            atomic { ticks += 1 }
        }
    }
    println(jsonStringify($json {"event": "listen", "port": server.localPort()}))
    val status = server.run()
    atomic { stopping = true }
    await heartbeat
    status
}
```

The heartbeat runs on a [thread](concurrency.md#threads) while the event loop
serves requests. Read `/health` twice a second apart to see the counter advance.
A [task](concurrency.md#tasks) first awaited after `server.run()` would only
start at shutdown. When the loop returns, main sets the stop flag and waits
for the thread to finish before returning the server status.
If you move startup into a function, [copy a parameter into a local
`val`](concurrency.md#sharing-data) before using it inside the thread.
For work that must survive a restart, [wake the worker after a commit](concurrency.md#wake-a-worker-after-a-commit).

The event loop accepts concurrent connections and runs one handler at a
time. The router passes the same store to each handler. Use `var state`
even for a handler that only reads it. Restarting clears the store.
For a file-backed version, check the `succeeded` flag from
`writeTextAtomicResult` before reporting success. Waiting for the file to
sync on this loop delays every other request. Measure that
cost before choosing to save on each write.

For a login route, [password verification](stdlib/security-and-dates.md)
can also block the event loop. Keep slow work off the loop and bound
the number of simultaneous checks. See [reading and setting a session cookie](networking.md#reading-and-setting-a-session-cookie) for a request
test with duplicate cookies and a logout response.

A missing or unsupported Content-Type gets a JSON 415. Invalid JSON gets a
JSON 400. An unmatched route reaches `missing`, which returns a JSON 404.
The server can also reject a request **before dispatch**, with a plain text
answer: 400 for a malformed request and 413 for a `Content-Length` over
`maximumBodyBytes`, 1 MiB by default. Over HTTP/1 a chunked body that grows
past the limit gets 400. A client should check the response type before
decoding an error as JSON.

The optional `/check` route calls a second service on loopback. The first
client argument supplies the HTTP Host header including the port. The next
two supply the connection address and port. The limits are 4096 bytes,
250 ms per operation and 400 ms overall. A synchronous call holds up other
handlers, so keep its deadline short. A complete exchange can still carry
an HTTP error. Check the status before trusting the body.

A request rejected before sending has an `error` but no `transportReason`.
Try this with a space in the path. No server is needed.

```abla
import "abla/http"
import "abla/io"

fun main {
    val client = httpIpv4Client("localhost", "127.0.0.1", 1)
    val result = client.send(httpGet("/bad path"))
    println(result.error)
    println("${result.transportReason == ""}")
}
// output:
// the target has a space or a control byte
// true
```

## Run and stop

During development, use `PORT=8080 ablac run --watch --fast api.ab`.
An edit that fails to compile leaves the running version available.
For a shutdown test, build and signal the service process directly.

```sh
ablac build api.ab -o api
PORT=8080 UPSTREAM=9001 ./api &
api_pid=$!
```

Once the server prints its listening port, send JSON and read it back
in the same terminal. Quote the URL so the shell passes the query through.

```sh
curl -i -H 'Content-Type: application/json' -d '{"name":"red tea","count":0}' http://127.0.0.1:8080/stock
curl -i 'http://127.0.0.1:8080/stock/red%20tea?label=a+b'
```

Expect 201 and then 200 with `{"name":"red tea","count":0,"label":"a b"}`.
Only `/check` needs the upstream. With nothing listening on port 9001,
it returns 504. To try it, run `PORT=9001 ./api` in another terminal
and visit `http://127.0.0.1:8080/check` to see the second copy's ticks.
Stop that copy with Ctrl-C. In the first terminal, run
`kill -TERM "$api_pid"` and then `wait "$api_pid"` before reusing the port.

The default build is optimized. Set `PORT=0` to let the kernel choose a
free port. After checking `listenError()`, the service prints one JSON
record with the chosen port. Each successful write logs another record.
Send SIGTERM to stop accepting connections and drain pending responses.
`copy` changes the drain limit to 500 ms and keeps the other defaults.

## Test on a free port

Use the combined command at the top of this page. The test starts the
child with port zero and reads its first JSON log record. The child prints it
only after binding. [The line reader](stdlib/system.md#read-lines-while-a-command-runs)
bounds the wait and the record size. This short test produces just one
more small log line. For longer tests keep draining stdout so a full pipe
cannot block the service.
The helper's `defer`
checks shutdown even on an early return. It finishes before `testsPassed()`
prints the summary and returns an exit code (0 or 1). Return it directly from `main: int`.

```abla run driver=web-service
// exit: 0
import "abla/process"
import "abla/process/lines"
import "abla/io"
import "abla/result"
import "abla/test"
import "abla/http"
import "abla/http/json"
import "abla/json"

fun integration(): int {
    val launched = command("./api").environment("PORT", "0")
        .environment("UPSTREAM", "9001").startLines()
    if (launched is Err) {
        eprintln(launched.error.message)
        return 1
    }
    val server = launched.value
    defer {
        val status = server.stop()
        val checked = expectEqual(status, 0, "graceful SIGTERM")
    }
    val line = server.readLine(5000, 4096)
    if (line is Err) {
        eprintln(line.error.message)
        return 1
    }
    val record = jsonParse(line.value ?? return 1)
    if (!record.succeeded || record.value.stringOrNull("event") != "listen") return 1
    val port = record.value.intOrNull("port") ?? return 1
    val client = httpIpv4Client("127.0.0.1:$port", "127.0.0.1", port, 4096, 250, 400)
    val health = client.send(httpGet("/health")).response
    expectEqual(health.status, 200)
    expectEqual(health.parseJson().value.intOrNull("ticks") != null, true)
    val missing = client.send(httpGet("/nowhere")).response
    expectEqual(missing.status, 404)
    expectEqual(missing.parseJson().value.stringOrNull("error") ?? "", "no such route")
    expectEqual(client.send(httpGet("/stock/tea?label=x")).response.status, 404)
    expectEqual(client.send(httpPost("/stock", "{}")).response.status, 415)
    expectEqual(client.send(httpPostJson("/stock", $json {"name": "tea"})).response.status, 400)
    expectEqual(client.send(httpPostJson("/stock", $json {"name": "tea", "count": "0"})).response.status, 400)
    expectEqual(client.send(httpPostJson("/stock", $json {"name": "red tea", "count": 0})).response.status, 201)
    val fetched = client.send(httpGet("/stock/red%20tea?label=a+b"))
    expectEqual(fetched.response.status, 200)
    expectEqual(fetched.response.parseJson().value.intOrNull("count") ?? -1, 0)
    expectEqual(fetched.response.parseJson().value.stringOrNull("label") ?? "", "a b")
    expectEqual(client.send(httpGet("/stock/red%20tea?label=x&label=y")).response.status, 400)
    0
}

fun main: int {
    val status = integration()
    expectEqual(status, 0, "server published a port")
    testsPassed()
}
```

## Decode a typed request and share error handling

If you know the [record shape](json.md#read-an-array-of-records), check
the media type and decode the body once. This route accepts
`application/json` with optional parameters. Use `parseJson()` for a tree
when you also want the [other JSON media types](json.md#http-adapter).

Keep failures as `Result` values until the handler chooses a status. Both
routes below expose the same missing-product error. Other failures get a
generic reply so database details stay on the server.

```abla run
import "abla/http"
import "abla/json/records"
import "abla/result"
import "abla/text"
import "abla/test"

class Lookup(val sku: string)

fun price(sku: string): Result<int> {
    if (sku == "T") return Ok(125)
    if (sku == "B") return failed("store", "private database detail")
    failed("missing", "unknown product")
}

fun quote(amount: Result<int>): HttpResponse {
    if (amount is Err) {
        if (amount.error.code == "missing") return httpText("Unknown product", 404)
        return httpText("Store unavailable", 503)
    }
    httpText("${amount.value} cents")
}

fun lookup(req: HttpRequest): HttpResponse {
    val media = req.header("Content-Type").split(";")[0].trim().lowercase()
    if (media != "application/json") return httpText("Send application/json", 415)
    val input = jsonDecodeAs<Lookup>(req.body)
    if (input is Err) return httpText("Expected a product SKU", 400)
    quote(price(input.value.sku))
}

fun bySku(req: HttpRequest): HttpResponse = quote(price(req.routeParameter("sku")))

fun main: int {
    val router = httpRouter()
    router.get("/price/:sku", bySku)
    router.post("/price", lookup)
    val headers = [HttpHeader("Content-Type", "application/json; charset=utf-8")]
    expectEqual(router.dispatch(httpPost("/price", "{}")).status, 415)
    expectEqual(router.dispatch(httpPost("/price", "{", headers)).status, 400)
    expectEqual(router.dispatch(httpPost("/price", "{\"sku\":\"T\"}", headers)).body, "125 cents")
    expectEqual(router.dispatch(httpGet("/price/X")).status, 404)
    val down = router.dispatch(httpPost("/price", "{\"sku\":\"B\"}", headers))
    expectEqual(down.status, 503)
    expectEqual(down.body, "Store unavailable")
    testsPassed()
}
// output:
// 6 checks, 0 failed
```

## Test a handler without a socket

For a database test, [label setup with `expect` and close the database
even on failure](packages.md#call-sqlite-and-receive-a-row). For a file,
[use a private directory](stdlib/testing.md#give-a-test-a-private-directory)
and remove only files the test created.

To check just the JSON handler, save this as `dispatch.test.ab` beside
`api.ab` and run `ablac test --fast dispatch.test.ab`. Importing the service
lets the test use the same `routes()` with fresh state. The service's `main`
doesn't run. A plain `httpPost` with a JSON string has no JSON content type,
so the first request gets 415. Use `httpPostJson` for the successful request.

```abla
// exit: 0
import "api.ab"
import "abla/http"
import "abla/http/json"
import "abla/json"
import "abla/test"

fun main: int {
    val router = routes()
    var state = State(Map(), 9001)
    val raw = httpPost("/stock", "{}")
    expectEqual(router.dispatch(raw, state).status, 415)
    val post = httpPostJson("/stock", $json {"name": "tea", "count": 2})
    expectEqual(router.dispatch(post, state).status, 201)
    expectEqual(state.stock.get("tea") ?? -1, 2)
    val get = httpParseRequest("GET /stock/tea?label=x HTTP/1.1\r\nHost: localhost\r\n\r\n")
    val fetched = router.dispatch(get, state)
    expectEqual(fetched.status, 200)
    expectEqual(fetched.parseJson().value.intOrNull("count") ?? -1, 2)
    testsPassed()
}
```

Use `httpParseRequest` to split the query from the path as the server does.
The count must be nonnegative, so `-1` makes a missing or mistyped field
fail the check even when the expected count is zero. Keep the free-port
test to check startup and shutdown.

## Log each request

For a plain `HttpRouter`, log the response after dispatch so early returns
and the router's own 404 get a line too. This standalone Linux example
registers routes once. It prints its port on stdout and one JSON record
per returned response on stderr.

```abla run driver=request-log
import "abla/http"
import "abla/http/event"
import "abla/io"
import "abla/json"
import "abla/net"

fun ping(req: HttpRequest): HttpResponse = httpText("ok")

fun routes(): HttpRouter {
    val router = httpRouter()
    router.get("/ping", ping)
    router
}

val endpoints = routes()

fun logged(req: HttpRequest): HttpResponse {
    val reply = endpoints.dispatch(req)
    eprintln(jsonStringify($json {"method": req.method, "path": req.path, "status": reply.status}))
    reply
}

fun main: int {
    val server = httpEventServerHandler(logged, ipv4Loopback(0))
    if (server.listenError() != 0) return 1
    println("${server.localPort()}")
    server.run()
}
```

Try `/ping` and then `/missing`. The log omits query strings, headers
and bodies. If paths can contain private data, log a route label instead.
Malformed requests rejected before dispatch and handlers that panic before
returning never reach this log line.

## Keep serving through a database restart

When you [give the server a PostgreSQL connection](networking.md#share-one-postgresql-connection),
listening on a port doesn't mean the database is ready. The client connects
on its first query. Give the two checks different jobs.

- `GET /live` returns 200 without touching the database.
- `GET /ready` runs a cheap query against the schema the handler needs,
  such as `SELECT id, item FROM orders LIMIT 0`. Return 200 on success
  and 503 on failure. A plain `SELECT 1` also succeeds on an empty database.

Restart the database while the server is running. Keep its address and
port fixed. Docker can assign a different host port on restart if you
let it choose one. The first `/ready` after restart may still return 503
when the client discovers the old connection is gone. Outside a transaction
a later query can reconnect. Poll `/ready` with a deadline until it returns
200, then check that an earlier order is still there.

A failed insert may already have committed. Return an
error instead of replaying the write. Log the route, status and elapsed time
without the request body, credentials or query string.

Both probes share the event loop. A synchronous query can delay even
`/live`. Bound connection and read waits with `POSTGRES_CONNECT_TIMEOUT_MS`
and `POSTGRES_READ_TIMEOUT_MS`, and limit the query itself with PostgreSQL's
`statement_timeout`. The drain timeout limits flushing replies. It cannot
interrupt a handler blocked in a database call. Give the supervisor time for
the handler to return **and** for the drain before it sends SIGKILL.

### Change a live table

Suppose the old service inserts into `orders(item)` and reads `id, item`.
Run this migration once, separately from application startup, before
deploying a version that also reads `state`.

```sql
BEGIN;
SET LOCAL lock_timeout = '500ms';
ALTER TABLE orders ADD COLUMN state text NOT NULL DEFAULT 'open';
COMMIT;
```

The default covers existing orders and inserts from old workers. The
change still needs a table lock. If the lock wait times out, roll back
and retry the migration later. Check a read and a write with the old
service, then include `state` in the new readiness query. Keep the old
columns until you no longer need to roll back to the old executable.

## Ship the service on Linux

For the stock example above, build for the host and for Linux ARM64.
Use a fresh build directory so the image contains just the executable.

```sh
mkdir -p build/image
ablac build api.ab --backtrace -o build/api
ablac build api.ab --target aarch64-linux -o build/api-arm64
cp build/api build/image/api
```

The default build is optimized. Add `--backtrace` when you need function
names in a production panic. Keep the matching executable and `api.debug`
together outside the image. Save the complete stderr log and run
`ablac symbolize build/api crash.txt` to get source lines. Rebuilding after
a crash can't recover a stack the program never printed.

This example has [no dynamic library dependencies](toolchain.md).
Check other programs with `readelf -l` for an interpreter and `readelf -d`
for needed libraries. A scratch image has no loader, shell or CA bundle.
Supply any runtime files your own service needs separately.

If you [serve a file](networking.md#serve-one-small-text-file), a relative
path starts in the process's working directory, even when you start the
executable by absolute path. For example, copy the assets to `/srv/public`,
set `PUBLIC_DIR=/srv/public` and use
`Path(processEnvironmentOr("PUBLIC_DIR", "public")).child("index.html")`
with `abla/fs` and `abla/process/environment`. Read small fixed files at
startup, before binding the port. On failure, print the path and the read
result's `errorMessage()` and exit. Try starting from another directory
before shipping.

Save this as `build/image/Dockerfile`.

```dockerfile
FROM scratch
COPY api /api
USER 65532:65532
ENTRYPOINT ["/api"]
```

```sh
docker build -t stock-local build/image
docker run --rm --name stock-local --network host -e PORT=8080 stock-local
```

This Linux example uses the host network because the server binds to
loopback. From another terminal, try `curl http://127.0.0.1:8080/health`,
then `docker stop stock-local`. The executable receives SIGTERM directly.
With bridge networking, loopback is private to the container. To publish
a port, bind the server to `ipv4Any(port)` inside the container and limit
the host binding with `-p 127.0.0.1:8080:8080`.
