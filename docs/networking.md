# Networking

HTTP client examples: [GET](#check-a-json-response-before-reading-it),
[POST JSON](#send-file-names-to-a-json-api), [timeouts](#request-timeouts)
and [retrying a request](#limit-concurrent-gets-and-retry-once).

See [Dial and drain](coming-from-go.md#dial-and-drain) for a TCP listener and client on loopback.
See [A small web service](web-service.md) for a complete JSON API and its integration test.

Abla's networking stack is source-level, bounded, and ownership-safe. The
current production socket backend issues Linux x86-64 system calls directly,
so TCP, UDP, HTTP, and WebSocket transports do not require a project-owned
socket shim. Hosted executables use Abla's normal value runtime.

## Socket model

`abla/net` exports:

- IPv4 and IPv6 socket addresses, any/loopback helpers, explicit IPv6 scope
  identifiers, and dual-stack listeners;
- affine `TcpListener`, `TcpConnection`, `UdpSocket`, and `SocketPoller`
  resources with deterministic cleanup and idempotent `close`;
- structured `SocketReadResult`, `SocketWriteResult`, `SocketPollResult`, and
  `UdpDatagram` results;
- bounded TCP connect/read deadlines and UDP receive deadlines; and
- an epoll-backed multi-socket readiness poller.

`abla/net/contracts` defines backend-neutral `NetworkError`,
`NetworkReadOutcome`, `NetworkWriteOutcome`, and `NetworkCancellation` values.
The raw and hosted transports adapt their platform results to this shared
contract. `readNetwork` and `writeNetwork` enforce monotonic end-to-end
deadlines and split waits into short poll slices, so cooperative cancellation
is observed without a separate interruption thread.

`abla/net/hosted` supplies the corresponding hosted resources with DNS-capable
connect/bind calls. Its runtime adapter selects epoll on Linux and kqueue on
macOS. This keeps the raw no-libc profile independent from libc while allowing
portable service code to opt into the operating system resolver.

An empty TCP read is no longer ambiguous when using the structured API:

```abla fragment
val incoming = connection.readWithTimeoutResult(65536, 5000)
if (incoming.hasData()) process(incoming.bytes)
else if (incoming.reachedEof()) connection.close()
else if (incoming.timedOut()) recordIdleConnection()
else reportNetworkError(incoming.errorCode)
```

The older `read`, `readWithTimeout`, and `write` conveniences remain available
for source compatibility. New services should use the result-bearing methods.

Resources close automatically on scope exit, early return, loop control, and
owned transfer. Calling `close` explicitly sets the descriptor to `-1`, making
subsequent cleanup a verified no-op.

## TCP and UDP

```abla build
import "abla/net"
import "abla/io"

fun main: int {
    val listener = tcpListenAddress(ipv4Loopback(8080))
    if (listener.descriptor < 0) { eprintln("listen failed"); return 1 }
    val connection = listener.accept()
    if (connection.descriptor < 0) { eprintln("accept failed"); return 1 }
    val request = connection.readWithTimeoutResult(65536, 5000)
    if (!request.hasData()) return 1
    val sent = connection.writeNetwork("response", 5000)
    if (!sent.succeeded()) { eprintln("sent ${sent.written} bytes"); return 1 }
    0
}
```

A failed write may already have sent a prefix. Retrying the whole message
can duplicate those bytes. Both `writeResult` and the bounded `writeNetwork`
report `written` and have a `succeeded()` method.

### Taking turns over TCP

Save this as `lines.ab` and run `ablac run lines.ab -- 8080`. Connect two
clients to 127.0.0.1 on that port. The first sends a line, then the second
replies. For a local test, pass 0 to let the OS choose a free port. The
server prints the bound port before waiting for both clients. Those two
accepts block. Each turn allows one second for a line of up to 4096 bytes
including LF, then one second to send it. Adjust the deadline for typing by hand.

TCP can split a line between reads or deliver several at once. Each client
keeps its own unread suffix. A partial read uses up some of the turn's time,
so each wait gets only the time left. The session ends on EOF, timeout, an
overlong line or an I/O failure.

```abla run driver=tcp-lines
import "abla/net"
import "abla/io"
import "abla/text"
import "abla/integer"
import "abla/process/arguments"
import "abla/process/time"

class Inbox(var pending: string)

fun relay(sender: TcpConnection, peer: TcpConnection, var input: Inbox): bool {
    val deadline = monotonicMilliseconds() + 1000
    while (true) {
        val end = input.pending.indexOf("\n")
        if (end >= 0) {
            val line = input.pending.slice(0, end + 1)
            input.pending = input.pending.slice(end + 1, input.pending.size)
            return peer.writeNetwork(line, 1000).succeeded()
        }
        val left = deadline - monotonicMilliseconds()
        val room = 4096 - input.pending.size
        if (left <= 0 || room == 0) return false
        val part = sender.readWithTimeoutResult(room, left)
        if (!part.hasData()) return false
        input.pending = input.pending + part.bytes
    }
    false
}

fun main: int {
    val port = processArgument(0).parseDigits() ?? -1
    if (port < 0 || port > 65535) { eprintln("expected a port from 0 to 65535"); return 2 }
    val listener = tcpListenAddress(ipv4Loopback(port))
    if (listener.descriptor < 0) { eprintln("listen failed"); return 1 }
    println("${listener.localPort()}")
    val a = listener.accept()
    if (a.descriptor < 0) { eprintln("accept failed"); return 1 }
    val b = listener.accept()
    if (b.descriptor < 0) { eprintln("accept failed"); return 1 }
    val first = Inbox("")
    val second = Inbox("")
    while (relay(a, b, first) && relay(b, a, second)) {}
    0
}
```

### UDP

UDP preserves datagram boundaries and reports the source address:

```abla build
import "abla/net"

fun main {
    val socket = udpBindPort(8081)
    val datagram = socket.receiveFromWithTimeout(65507, 5000)
    if (datagram.received) socket.sendTo(datagram.bytes, datagram.source)
}
```

UDP binds to port 0 do not enable address reuse, including when requested
explicitly, so an OS-selected port is not shared with another socket. Explicit
nonzero server ports retain the requested reuse behavior.

`SocketPoller` owns one epoll descriptor. `watchDescriptor`,
`modifyDescriptor`, `unwatchDescriptor`, and `wait` expose readable, writable,
closed, and error readiness without giving the poller ownership of watched
sockets.

### Sockets kept by number: `SocketId`

A queue, a pool slot or a poller's table stores sockets as numbers. `connection.detach()` gives a `TcpConnection` up into a
`SocketId`, a plain value that holds the descriptor: `id.readResult(max)`, `id.writeCompact(text, offset)`, `id.receive(max, result)`,
`id.setNonblocking()`, `id.pendingError()` and `id.close()` act on it, `poller.watch(id)` and `poller.unwatch(id)` register it, and
`id.adopt()` makes the connection again. None of it needs a trusted function. Whoever holds the id owns the descriptor: an id is not
closed when it is dropped, and using one after `close()` or `adopt()` names whatever has that number by then. Making an id from a
number (`SocketId(5)`) is trusted-only, as wrapping a number in a connection is.

## Unix-domain streams

`unixSocketAddress(path)` selects a filesystem pathname; `unixAbstractAddress(name)`
selects Linux's abstract namespace. `unixListen(address, backlog)` returns a
`UnixListener`, whose `accept()` returns a `UnixConnection`; `unixConnect(address,
timeoutMilliseconds)` returns a connection. They use the same result, polling,
timeout, nonblocking and close operations as TCP. Negative descriptors report
errors, and nonblocking connect reports `-11` when a Unix listener's queue is full.

Paths are byte strings: filesystem paths must be nonempty, contain no NUL, and fit
107 bytes on Linux or 103 bytes on macOS. Abstract names can contain NUL and fit
107 bytes; macOS returns `EAFNOSUPPORT`. A listener neither removes an existing
pathname nor unlinks its pathname on close. Once all users have finished, its owner
can call `path(socketPath).remove()`. Abstract names disappear when their last
socket closes.

For a local HTTP daemon, `httpUnixClient("localhost", unixSocketAddress(socketPath))`
returns the same `HttpClient` as the IPv4 transport, including response limits and
an optional whole-exchange deadline.

Server-side `HttpRequest.peerAddress` is the accepted socket's IP address and port,
or null when no IP peer is available. The address has `address`, `port`, `family`
(4 or 6), and IPv6 `scopeId` fields. `X-Forwarded-For` and `CF-Connecting-IP`
remain untrusted headers and never populate this field.

## HTTP routing

`abla/http` separates routing from transport: a router maps a method and a
path pattern to a handler, and `dispatch` runs it for one request. The
same router serves `serveHttp(router, port)`, the event server below, or a
test that builds requests by hand.

For [JSON bodies](json.md#http-adapter), import `abla/http/json` for
`request.parseJson()`, `httpJsonValue` and `httpPostJson`. Use the last
one in a test to set the JSON content type. `httpPost` without explicit
headers takes a body string and does not mark it as JSON.

For unversioned routes on both routers, the first registered match wins.
Register a literal path like `/users/me` before `/users/:id`, or the latter
will capture `me` as the ID. A colon introduces a parameter. Braces in
`/users/{id}` are literal characters, and a trailing slash changes the match.

For a direct `dispatch` test, `httpGet`, `httpPost` and `httpRequest` keep the
path exactly as supplied. For example, `httpGet("/users?q=red")` leaves the
query empty and the path includes `?q=red`, so a route for `/users` misses.
Use `httpParseRequest` as below to split the query from the path just as
the server does.

```abla
import "abla/io"
import "abla/http"
import "abla/json"

fun currentUser(request: HttpRequest): HttpResponse = httpText("current user")

fun showUser(request: HttpRequest): HttpResponse =
    httpText("user ${request.routeParameter("id")}, verbose=${request.queryParameter("verbose")}")

fun createUser(request: HttpRequest): HttpResponse =
    httpJson($jsons {"created": request.body}, 201)

fun main {
    val router = httpRouter()
    router.get("/users/me", currentUser)
    router.get("/users/:id", showUser)
    router.post("/users", createUser)
    println(router.dispatch(httpGet("/users/me")).body)
    val literal = httpGet("/users/42?verbose=1")
    println("path=${literal.path} query=[${literal.query}]")
    val first = router.dispatch(httpParseRequest("GET /users/42?verbose=1 HTTP/1.1\r\nHost: example\r\n\r\n"))
    println("${first.status} ${first.body}")
    val second = router.dispatch(httpPost("/users", "Ada \"Ace\""))
    println("${second.status} ${second.header("Content-Type")} ${second.body}")
    val missing = router.dispatch(httpGet("/nowhere"))
    println("${missing.status} ${httpStatusReason(missing.status)}")
}
// output:
// current user
// path=/users/42?verbose=1 query=[]
// 200 user 42, verbose=1
// 201 application/json {"created":"Ada \"Ace\""}
// 404 Not Found
```

| Function | Purpose |
|---|---|
| `httpRouter(versionHeader = "Abla-Version")` | a router; `get`, `post`, `put`, `patch`, `delete`, `head`, `options`, `route(method, pattern, handler)` add routes; `:name` segments are parameters |
| `router.version("2025-01-01").get(...)` | a versioned route, chosen by the version header ([standard-library.md](standard-library.md#http-versioning)) |
| `router.dispatch(request)` | the response for one request (404 when no route matches) |
| `router.notFound(handler)` | replace the plain 404 for unmatched requests. The handler receives the original request and returns its response. |
| `request.header(name)` | last matching value or `""` if absent. Header names are case-insensitive. For a [session cookie](#reading-and-setting-a-session-cookie), check all entries in `request.headers`. |
| `request.routeParameter(name)`, `request.queryParameter(name)` | route value or raw, still percent-encoded query value respectively. Both return `""` if absent. |
| `request.parameter(name)` | route first, then raw query, then `""`. Read [submitted form fields](#reading-a-submitted-html-form) from `request.body`. |
| `request.queryParameterDecoded(name)` | the query value with `%XX` and `+` undone (`percentDecode` in query mode), or `null` when absent, empty or malformed |
| `request.path`, route parameters | the raw path and the raw text of each `:name` segment: not percent-decoded (`%2e%2e` and `%2f` stay as written), and `..`, `.` and empty segments (`//`) are not removed or collapsed, so `/a/../b` matches `/a/:x/b` with `x` = `..`. Decode with `percentDecode` and check the result (no `/`, `..` or NUL) before using a parameter as a file name or a key |
| `httpStatusReason(status)` | HTTP reason phrase such as `Not Modified` for 304, or `Unknown Status` for unused and unassigned codes. 413 keeps `Payload Too Large`. |
| `httpText(body, status = 200)`, `httpJson(body, status = 200)` | responses with a content type |
| `httpGet(path)`, `httpPost(path, body)`, `httpRequest(method, path, body, headers)` | build a request |
| `httpParseRequest(text)`, `httpParseResponse(text)`, `response.render()` | parse and render the wire format |
| `httpResponseFieldsError(headers)` | why a response's headers cannot be sent as they are (`""` when they can): a name that is empty or not a token, or a value with CR, LF or NUL. Such a response would change on the wire (a `Location` or cookie value taken from the request could add headers or a second response), so `render()` and every server (`serveHttp`, the event and HTTPS servers, HTTP/2) send a plain `500` with none of its headers instead, and write one line to standard error per connection; HTTP/2 or chunked trailers that cannot be sent end the response early (a reset stream, a closed connection). Check a value taken from the request before putting it in a header |
| `serveHttp(router, port)`, `serveHttpOnce`, `serveHttpOnListener` (and `...With(..., options)`); `serveHttpContext(router, port, context)` and its siblings for `httpContextRouter<C>()` | serve over TCP, one request per connection, serially, with deadlines (`HttpServeOptions`; persistent connections and many slow peers: `abla/http/event`) |
| `httpIpv4Client(authority, address, port, maximumResponseBytes, timeoutMilliseconds, deadlineMilliseconds)`, `httpsClient(host, port, maximumResponseBytes, timeoutMilliseconds, deadlineMilliseconds)` (from `abla/http/tls`), `client.send(request)` | send requests. `timeoutMilliseconds` bounds each read and write. The optional `deadlineMilliseconds` bounds the whole exchange. |

A handler is a plain `(HttpRequest) -> HttpResponse` function. A lambda that changes what it captures (appends to a captured
array, sets a key of a captured map, bumps a counter) is a `FnMut` closure, and `router.get` refuses it (`method.argument`). Keep
state that requests share in a context instead: `httpContextRouter<C>()` is a router whose handlers also take a `var` context of type
`C`, and `serveHttpContext(router, port, context)` owns the context and lends it to one request at a time (the server serves one
connection at a time), so each handler sees what the previous ones changed. Each server, and each test, has its own context:

```abla build
import "abla/http"

class Counter(var hits: int, val visits: Map<string, int>)

fun hit(request: HttpRequest, var counter: Counter): HttpResponse {
    counter.hits += 1
    httpText("hit ${counter.hits}")
}

fun visit(request: HttpRequest, var counter: Counter): HttpResponse {
    val name = request.parameter("name")
    val count = (counter.visits.get(name) ?? 0) + 1
    counter.visits.set(name, count)
    httpText("$name has visited $count times")
}

fun main {
    val router = httpContextRouter<Counter>()
    router.post("/hit", hit)
    router.get("/visit/:name", visit)
    var counter = Counter(0, Map())
    serveHttpContext(router, 8080, counter)
}
```

The context router has the same route methods (`addRoute(method, pattern, version, handler)` for a versioned route), and
`router.dispatch(request, context)` runs one request, as in a test. `serveHttpContextOnce`, `serveHttpContextOnListener` and their
`...With(..., options, context)` forms match the context-free ones. A top-level `val` also works for shared state, but there is one per
process, and a test can't start from a fresh one.

When a context route works in the browser but the test gets a 404, check
the query string. `httpGet("/messages?after=1")` keeps the whole path.
In a dispatch test, parse the request as the server would and check the
status before checking the body.

```abla
import "abla/http"
import "abla/integer"
import "abla/test"

class Room(val messages: array<string>)

fun messages(req: HttpRequest, var room: Room): HttpResponse {
    val after = req.queryParameter("after").parseDigits() ?? return httpText("Need a cursor", 400)
    val lines: array<string> = []
    for (i in after until room.messages.size) lines.append(room.messages[i])
    httpText(lines.join("\n"))
}

fun main: int {
    val router = httpContextRouter<Room>()
    router.get("/messages", messages)
    val room = Room(["first", "second"])
    val req = httpParseRequest("GET /messages?after=1 HTTP/1.1\r\nHost: local\r\n\r\n")
    val reply = router.dispatch(req, room)
    expectEqual(reply.status, 200)
    expectEqual(reply.body, "second")
    testsPassed()
}
// output:
// 2 checks, 0 failed
```

Use `router.notFound(handler)` with a context handler to handle an unmatched request. Like other handlers on this router, it takes `(request: HttpRequest, var context: App)` and returns `HttpResponse`.

The event and HTTPS servers take the same router and handlers, and keep the context themselves:
`httpEventServerContext(router, Counter(0, Map()), address).run()` and `httpsEventServerContext(router, Counter(0, Map()), address, tls)`
(HTTP/1.1 and HTTP/2 requests share it) lend it to one request at a time on their one thread. Give them a fresh value: it belongs to the
server from then on, and its handlers are the way to read or change it. `httpContextDispatcher(router, context)` is that pair on its own
(`dispatch(request)`), for a server of your own. A no-escape (region) handler of the event server takes no context.
`examples/todo-http-server.ab` is a small to-do list server built this way.

### Keeping a resource between requests

Use this form for HTTP with ordinary handlers. HTTPS and no-escape handlers do not support it.
For a plain value use `httpEventServerContext`. Its copyable dispatcher
cannot hold a resource. To keep one open file or database connection across
requests on the HTTP event loop, import `abla/http/event/owned` and use `httpEventServerOwned`.
Pass a fresh resource or transfer a local with `move`. The router lends
the same context to each handler as `var`. This example tests a handler
before transferring its counter to the server.

```abla
import "abla/http"
import "abla/http/event"
import "abla/http/event/owned"
import "abla/io"
import "abla/net"

resource class Counter(var hits: int) {
    fun drop(): void { println("released after ${this.hits}") }
}

fun hit(req: HttpRequest, var counter: Counter): HttpResponse {
    counter.hits += 1
    httpText("${counter.hits}")
}

fun main {
    val router = httpContextRouter<Counter>()
    router.get("/", hit)
    var counter = Counter(0)
    println(router.dispatch(httpGet("/"), counter).body)
    val server = httpEventServerOwned(router, move(counter), ipv4Loopback(0))
    if (server.listenError() != 0) return
    server.stop()
    val status = server.drain()
}
// output:
// 1
// released after 1
```

For a live service, call `server.run()` after the listen check.
`stop()` starts shutdown. The context stays alive until `drain()` finishes,
`forceStop()` closes the clients, or the server goes out of scope.
The server owns it even if listening fails. A panic can end the process
without running cleanup.

### Share one PostgreSQL connection

On Linux, `PgClient` can itself be the context. Import
`github("AndreBaltazar8/abla-postgres")` alongside the imports in the
counter example. [Lock the package](packages.md) and review its native
code before granting `abla-postgres = ["trusted.native"]` under
`[dependencyCompileCapabilities]` in the application's `abla.toml`.
Replace the counter and its functions with this code. Set `POSTGRES_HOST`,
`POSTGRES_PORT`, `POSTGRES_DB`, `POSTGRES_USER` and the credentials as
described in the package README. Two requests to `/backend` should return
the same PostgreSQL process ID while the connection stays healthy.

```abla fragment
fun backend(req: HttpRequest, var db: PgClient): HttpResponse {
    val reply = db.query("SELECT pg_backend_pid()::text AS pid")
    if (!reply.succeeded) return httpText("database unavailable", 503)
    httpText(reply.first("pid"))
}

fun main: int {
    val router = httpContextRouter<PgClient>()
    router.get("/backend", backend)
    val db = pgClient(pgConfigFromEnvironment())
    val server = httpEventServerOwned(router, move(db), ipv4Loopback(0))
    if (server.listenError() != 0) return 1
    println("http://127.0.0.1:${server.localPort()}/backend")
    server.run()
}
```

The client connects on the first query. Let the server close it during
shutdown. Outside a transaction, a lost session can reconnect on the next
operation. Return an error for the failed operation. A write may have
committed before the reply was lost, so don't automatically resend it.
Inside a transaction, follow the package's transaction-loss rules.

A synchronous query blocks **every** route on this loop, including static
files. `POSTGRES_READ_TIMEOUT_MS` bounds a wait for reply bytes. PostgreSQL
can still be working after the client disconnects. Set a server-side
`statement_timeout` too when the work itself must stop. For a page calling
this service, see [browser bindings](browser.md#call-your-own-http-service).

### Serve one small text file

For a fixed file, check the read result so an empty file can still return
200. This reads the whole file relative to the program's working directory.
Keep the filename under your control. Passing a URL segment to `Path`
would let the caller choose what the server reads.

```text file=help.txt
Post a note
```

```abla
import "abla/fs"
import "abla/http"
import "abla/io"

fun helpPage(request: HttpRequest): HttpResponse {
    val file = Path("help.txt").readTextResult()
    if (!file.succeeded) return httpText("help unavailable", 500)
    httpText(file.text)
}

fun main {
    val router = httpRouter()
    router.get("/help", helpPage)
    print(router.dispatch(httpGet("/help")).body)
}
// output:
// Post a note
```

### Reading and setting a session cookie

A client sends a `Cookie` header. The server replies with one `Set-Cookie`
header per cookie. Use `HttpResponse(status, headers, body)` for that reply.
`request.header("Cookie")` sees only the last field. Check all fields so
that a second session ID cannot silently replace the first.

This example handles one specific format, an unquoted hexadecimal `sid`.
It compares with a live session ID supplied by the server. It also shows
the response to send **after** invalidating that session on logout.

```abla
import "abla/http"
import "abla/crypto"
import "abla/text"
import "abla/io"

fun matchesSession(req: HttpRequest, active: string): bool {
    if (active == "") return false
    var found = false
    for (field in req.headers) {
        if (field.name.lowercase() != "cookie") continue
        for (pair in field.value.split(";")) {
            val (key, value) = pair.trim().splitOnce("=") ?? continue
            if (key != "sid") continue
            if (found || !constantTimeEquals(value, active)) return false
            found = true
        }
    }
    found
}

fun signedOut(): HttpResponse {
    val clear = "sid=; Max-Age=0; Path=/; Secure; HttpOnly; SameSite=Strict"
    HttpResponse(200, [HttpHeader("Set-Cookie", clear)], "")
}

fun main {
    val first = HttpHeader("Cookie", "lang=en; sid=ab12")
    val extra = HttpHeader("cookie", "sid=ab12")
    println("${matchesSession(httpGet("/", [first]), "ab12")}")
    println("${matchesSession(httpGet("/", [first, extra]), "ab12")}")
    println("${signedOut().status}")
}
// output:
// true
// false
// 200
```

The short ID above is test data. After verifying a login, draw a fresh ID
with `secureRandomBytes(32)` from `abla/random`. Check `succeeded` before
using `hexEncode(result.bytes)` from `abla/crypto`. Keep the account and
expiry on the server and check expiry on every request. Send only the ID
in the cookie over HTTPS, using the same path and attributes as above
without `Max-Age=0`. See the [OWASP session guide](https://cheatsheetseries.owasp.org/cheatsheets/Session_Management_Cheat_Sheet.html)
for cookie scope and session renewal.

### Reading a submitted HTML form

`request.parameter("name")` looks for a route parameter first and then a raw
query parameter. For a form posted with `method="post"`, use `request.parseForm()`
from `abla/http/form`. It checks for `application/x-www-form-urlencoded` in
`Content-Type` (case-insensitive, parameters allowed) and reads the body.
Multipart uploads need a separate parser for boundaries and file streams.

```abla
import "abla/http"
import "abla/http/form"
import "abla/io"
import "abla/result"

fun greetForm(request: HttpRequest): HttpResponse {
    val form = request.parseForm()
    if (form is Err) return httpText(form.error.message, form.error.status)
    val name = form.value.single("name")
    if (name is Err) return httpText(name.error.message, name.error.status)
    val who = name.value.trim()
    if (who == "") return httpText("Name required", 422)
    httpText("Hello, $who")
}

fun main {
    val router = httpRouter()
    router.post("/greet", greetForm)
    val headers = [HttpHeader("Content-Type", "application/x-www-form-urlencoded")]
    for (body in ["name=Ada+Lee", "name=A%26B", "", "name=+", "name=Jo&name=Lee", "name=%ZZ"]) {
        val reply = router.dispatch(httpPost("/greet", body, headers))
        println("${reply.status} ${reply.body}")
    }
}
// output:
// 200 Hello, Ada Lee
// 200 Hello, A&B
// 422 Missing field
// 422 Name required
// 400 Repeated field
// 400 Invalid percent escape
```

`request.parseQuery()` reads the raw query without checking the content type.
Both methods return [`Result<HttpFields>`](stdlib/result.md). They split on
`&` and the first `=` before decoding both names and values. A `+` means a
space, `%2B` means a literal plus. Empty segments are skipped. A bare name
and `name=` both have an empty value.

| On success | What you get |
|---|---|
| `fields.entries` | All `HttpField` pairs (`name`, `value`) in arrival order, including repeats. |
| `fields.single("name")` | `Ok` with the one value, even if empty. Missing gives `form.missing_field` (422), repeated gives `form.repeated_field` (400). Both put the requested name in `detail`. |
| `fields.values("color")` | Every matching value in order, useful for checkboxes. An absent name gives an empty array. |

A failure gives no partial fields. For example, `name=%ZZ` gives
`form.invalid_escape` (400) with detail `field 1, value, byte 5`. Field
numbers start at one and byte offsets at zero in the encoded input.
Unlike JavaScript's `URLSearchParams`, these methods reject malformed escapes
and invalid UTF-8 (`form.invalid_utf8`, 400). A missing or wrong content type
gives `form.unsupported_media_type` (415).

Both methods take an optional `HttpFormLimits`. The defaults from
`httpFormLimits()` allow 1 MiB of encoded input (`maximumBytes`), 1 MiB
per decoded name or value (`maximumStringBytes`) and 1000 fields including
repeats (`maximumFields`). For example, `request.parseForm(HttpFormLimits(maximumFields = 10))`
allows ten fields. Exceeding a size or count gives `form.too_large` or
`form.too_many_fields` (413 for a body, 414 for a query). All limits must be
positive (`form.invalid_limits`, 500).

### Portable sockets: `abla/net/hosted`

`abla/net` speaks to the Linux kernel directly. `abla/net/hosted` offers the
same kind of resources on Linux and macOS, with host-name resolution:

```abla
import "abla/io"
import "abla/net/hosted"

fun main {
    val listener = hostedTcpListen("127.0.0.1", 0)       // port 0: any free port
    val client = hostedTcpConnect("127.0.0.1", listener.localPort())
    val server = listener.accept()
    if (client.writeResult("ping").written != 4) return
    println("server got ${server.readResult(1024).bytes}")
    if (server.writeResult("pong").written != 4) return
    println("client got ${client.readResult(1024).bytes}")
}
// output:
// server got ping
// client got pong
```

| Function | Result |
|---|---|
| `hostedTcpConnect(host, port, timeoutMilliseconds = 5000)` | a `HostedTcpConnection`; `host` may be a name |
| `hostedTcpListen(host = "::", port = 0, backlog = 128, dualStack = true)` | a `HostedTcpListener`, with `accept()` and `localPort()` |
| `connection.readResult(maximum)`, `readNetwork(...)` | a read result: `bytes` plus `hasData()`, `reachedEof()`, `wouldBlock()`, `failed()` |
| `connection.writeResult(text)`, `writeNetwork(...)` | a write result |
| `setNonblocking(enabled)`, `close()` | on connections and listeners |
| `hostedUdpBind(host = "::", port = 0, dualStack = true)` | a `HostedUdpSocket` |
| `hostedSocketPoller()` | readiness for many sockets: epoll on Linux, kqueue on macOS |

All of these are resources: they close when their owner goes away.

### Send file names to a JSON API

`httpGet` and `httpPostJson` build requests. The client sends them. Pass
the path and query, such as `/index?mode=add`, to the request builder.
For a loopback API on port 8080, the first three arguments to
`httpIpv4Client("127.0.0.1:8080", "127.0.0.1", 8080)` are the HTTP Host
header, the numeric address as a string and the port as an integer.
An `ipv4Loopback(8080)` socket address works for the listener, but the client
needs the address and port separately.

This Linux and macOS example reads a config file and sends the names of
text files in a [directory tree](stdlib/system.md#walking-a-directory-tree).
The test transport replies locally. To connect to an API, replace the
`httpClient` call with the `httpIpv4Client` call above. The root is relative
to the working directory. Supply a tree you control.

```text file=config.json
{"root":"notes"}
```

```text file=notes/today.txt
First note
```

```abla
import "abla/fs"
import "abla/fs/walk"
import "abla/http"
import "abla/http/json"
import "abla/io"
import "abla/json"
import "abla/result"
import "abla/text"

fun sendFiles(client: HttpClient): int {
    val file = Path("config.json").readTextResult()
    if (!file.succeeded) {
        eprintln("config.json: read failed (${file.errorCode})")
        return 1
    }
    val config = jsonParse(file.text)
    if (!config.succeeded) {
        eprintln("config.json:${config.error.line}: ${config.error.message}")
        return 1
    }
    val root = config.value.stringOrNull("root") ?? ""
    if (root == "") {
        eprintln("config.json: expected a nonempty root")
        return 1
    }
    val walk = Path(root).walk()
    while (true) {
        val step = walk.next()
        if (step is Err) {
            eprintln("${step.error.detail}: ${step.error.message}")
            return 1
        }
        val entry = step.value
        if (entry == null) break
        if (!entry.isFile() || !entry.path.name().endsWith(".txt")) continue
        val path = entry.path.text
        val sent = client.send(httpPostJson("/index", $json {"name": path}))
        if (!sent.succeeded || !sent.complete) {
            eprintln("$path: request failed or incomplete")
            return 1
        }
        if (sent.response.status != 200) {
            eprintln("$path: HTTP ${sent.response.status}")
            return 1
        }
        println(path)
    }
    0
}

fun main: int {
    val client = httpClient("localhost", { request: string, limit: int, timeout: int ->
        HttpTransportResult("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n", true)
    })
    sendFiles(client)
}
// output:
// notes/today.txt
```

### Check a JSON response before reading it

After `client.send`, check both `succeeded` and `complete`. A status line can
parse successfully while the body is still short. For example, a server might
send only the first two bytes of `123`. The prefix `12` is valid JSON too.
Check the HTTP status separately from the result of parsing JSON.

For a local HTTPS API serving `{"total":42}`, save this as `main.ab`.
The program prints `total: 42` or exits with status 1 and names the
request on standard error. A failed exchange can have an empty `error`.
Check [`transportReason`](#what-went-wrong-during-a-request) too.

```abla run driver=https-total
import "abla/http"
import "abla/http/tls"
import "abla/http/json"
import "abla/json"
import "abla/io"
import "abla/integer"
import "abla/process/environment"

fun failedRequest(reason: string): int {
    val detail = if (reason == "") "request failed" else reason
    eprintln("GET /total: $detail")
    1
}

fun main: int {
    val port = processEnvironmentOr("PORT", "8443").parseDigits() ?? -1
    if (port < 1 || port > 65535) return failedRequest("invalid PORT")
    val client = httpsClient("127.0.0.1", port, timeoutMilliseconds = 2000, deadlineMilliseconds = 5000)
    val result = client.send(httpGet("/total"))
    if (!result.succeeded) {
        return failedRequest(if (result.error != "") result.error else result.transportReason)
    }
    if (!result.complete) return failedRequest("incomplete response")
    if (result.response.status != 200) return failedRequest("HTTP ${result.response.status}")
    val parsed = result.response.parseJson()
    if (!parsed.succeeded) return failedRequest(parsed.error.message)
    val total = parsed.value.intOrNull("total") ?? return failedRequest("expected integer total")
    println("total: $total")
    0
}
```

For a local server on port 8443 with a certificate for `127.0.0.1` signed
by your test CA, run `NIX_SSL_CERT_FILE="$PWD/ca.pem" ./main` after building
with `ablac build main.ab -o main`. That command replaces the
[trust store](tls.md#checks-that-refuse-by-default) for this process only.
A `tls` failure can also mean the connection ended abruptly.

This test uses a local transport callback so it can reproduce the short read
without starting a server. The same guard works with `httpIpv4Client` and
`httpsClient`.

```abla
import "abla/http"
import "abla/http/json"
import "abla/json"
import "abla/io"

fun readTotal(client: HttpClient): string {
    val result = client.send(httpGet("/total"))
    if (!result.succeeded) return "request failed"
    if (!result.complete) return "incomplete response"
    if (result.response.status != 200) return "unexpected status"
    val parsed = result.response.parseJson()
    if (!parsed.succeeded) return parsed.error.code
    jsonStringify(parsed.value)
}

fun main {
    val head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 3\r\n\r\n"
    for (body in ["12", "123"]) {
        val client = httpClient("example.test", { request: string, limit: int, timeout: int ->
            HttpTransportResult(head + body, true)
        })
        println(readTotal(client))
    }
}
// output:
// incomplete response
// 123
```

### Request timeouts

For `httpIpv4Client` and `httpsClient`, set `timeoutMilliseconds` for each
wait and `deadlineMilliseconds` for the whole exchange. A server sending a
few bytes at a time can stay within every wait and still take too long.
Each [retry](#limit-concurrent-gets-and-retry-once) starts a new exchange.

```abla
import "abla/http"
import "abla/io"

fun main {
    val client = httpIpv4Client("127.0.0.1:8080", "127.0.0.1", 8080,
        timeoutMilliseconds = 500, deadlineMilliseconds = 2000)
    println("per wait: ${client.timeoutMilliseconds} ms")
}
// output:
// per wait: 500 ms
```

### What went wrong during a request

For a blocking client, `result.error` says why an invalid request could not
be sent. `result.transportReason` reports a known transport or response parsing failure. It is
empty for a complete response (including a 404 or 500), an invalid outgoing
request or a failure without a known transport cause. Handle unknown values
too, as future releases may add reasons.

| Reason | Meaning |
|---|---|
| `refused` | The peer refused the connection. |
| `timeout` | A socket wait or the whole exchange ran out of time. |
| `too_large` | The response exceeded `maximumResponseBytes`, including headers. |
| `closed_early` | The peer closed early or reset the connection before or during the response. |
| `invalid_response` | The status line could not be parsed, lengths were invalid or conflicting, or chunk framing was malformed. A parsed status is still available. |
| `name_lookup` | The host name could not be resolved. |
| `tls` | TLS setup, verification or secure I/O failed. |

A failed exchange gives status 0 with both flags false. If the connection
ends after a valid status line but before all the promised bytes arrive,
the status and received bytes are still available, `succeeded` can be true,
and `complete` is false. Use the flags to decide whether to read the body.
A custom transport can pass `transportReason` when returning an unsuccessful
`HttpTransportResult`. It defaults to `""`.

### Limit concurrent GETs and retry once

Feed paths to a fixed number of [workers](concurrency.md#closing-a-results-queue).
Create the client inside the worker and retry there. Sending a failed job
back to a full input queue can block every worker. Each `send` gets its own
deadline, so allow for both attempts in your time budget. A timed-out
request can still be running on the server.

Here a local transport simulates two failures. For a real server, replace
the `httpClient` call with [`httpIpv4Client`](#request-timeouts) or
`httpsClient` from `abla/http/tls`. Retry a read on timeout,
an early close or a 503. Return a 404 immediately. Use this policy only
for operations that are safe to repeat.

```abla
import "abla/http"
import "abla/io"

fun fetch(client: HttpClient, path: string): string {
    for (attempt in 1..2) {
        val result = client.send(httpGet(path))
        if (result.succeeded && result.complete) {
            val status = result.response.status
            if (status == 200) return result.response.body
            if (status != 503 || attempt == 2) return "HTTP $status after $attempt"
        } else {
            val reason = result.transportReason
            if (reason != "timeout" && reason != "closed_early") return "request failed"
        }
    }
    "two attempts failed"
}

fun main {
    for (status in [503, 404]) {
        val client = httpClient("example.test", { request: string, limit: int, timeout: int ->
            HttpTransportResult("HTTP/1.1 $status Error\r\nContent-Length: 0\r\n\r\n", true)
        })
        println(fetch(client, "/notes"))
    }
}
// output:
// HTTP 503 after 2
// HTTP 404 after 1
```

## WebSockets

`abla/websocket` contains a transport-independent RFC 6455 frame codec and an
affine TCP connection adapter. It implements:

- validated version-13 HTTP upgrades and SHA-1/Base64 accept calculation;
- canonical 7-, 16-, and 64-bit payload lengths;
- client masking, fragmentation, text/binary messages, and UTF-8 validation;
- ping/pong processing and close handshakes;
- bounded frame/message/input sizes; and
- path-aware `WebSocketRouter` handlers.

```abla build
import "abla/websocket"
import "abla/http"

fun echo(request: HttpRequest, var socket: WebSocketConnection): void {
    val message = socket.readMessage()
    if (message.available && message.kind == "text") {
        socket.sendText(message.payload)
    }
    return
}

fun main {
    val router = webSocketRouter()
    router.route("/rooms/:room", echo)
    serveWebSockets(router, 8080)
}
```

See [websocket-echo-server.ab](../examples/websocket-echo-server.ab) for a
complete echo service. Server peers must send masked frames, and a client
refuses a masked frame from its server (RFC 6455 5.1).
`abla/websocket/client` obtains a fresh four-byte masking key from the bounded
`abla/random` secure-entropy facade. A peer that breaks the protocol fails the
connection with the close code RFC 6455 7.4.1 gives it, on all three servers
(`readMessage`, `abla/websocket/event`, `abla/websocket/server`): 1009 for a
frame or message over the limit, 1007 for text or a close reason that is not
UTF-8, 1002 for the rest (a close code that may not be sent, a one-byte close
payload, a control frame that is fragmented or longer than 125 bytes, a
continuation without a message, reserved bits or opcodes, an unmasked client
frame). `webSocketErrorCloseCode` maps a decoder error to its code.

The blocking server (`serveWebSockets`, `serveWebSocketOnce`, with `...With(router, ..., options)` forms and `webSocketServeOptions()` for the defaults) runs each
handler on the thread that accepts, so a session holds the server until it ends. `WebSocketServeOptions` closes what would hold it for ever: a connection that
sends nothing (10 s to the first byte), an upgrade head or request that does not arrive (30 s, 120 s), a response that is not taken (30 s), a read that waits
for the next byte after the upgrade (30 s idle, restarting on every byte), a frame that takes too long from its first byte to its last (120 s), and a write that is
not taken (30 s); 0 turns one off. A slow handler, or a peer that is slow within these bounds, still holds every other client: a service on an open network wants
`abla/websocket/server` or `abla/websocket/event`, which read many connections at once and have deadlines of their own. The client of `abla/websocket/tls` bounds the whole upgrade response by its connection timeout; reading frames waits as long as it takes
unless a limit is set: `readFrame(maximumPayload, timeoutMilliseconds)` bounds the whole wait for one frame (a peer that sends a byte at a time cannot hold it), and
`setReadTimeout` sets that limit for every read that names none (0, the default, is no limit). A read that times out reports `timedOut`, keeps the connection
open and the bytes read, and can be repeated.

`abla/websocket/json` adds bounded JSON text messages.
`abla/websocket/rpc` adds a method router with `id`, `method`, `params`,
`result`, and structured error envelopes. The RPC router is deliberately
separate from transport, allowing generated `@rpc` adapters to share dispatch
logic across HTTP, WebSockets, NATS, or local calls.

```abla
import "abla/io"
import "abla/json"
import "abla/websocket/rpc"

fun add(params: Json): Json = jsonInteger(params.getInt("a") + params.getInt("b"))

fun main {
    val rpc = webSocketRpcRouter()
    rpc.route("add", add)
    println(jsonStringify(rpc.dispatch($json {"id": 1, "method": "add", "params": {"a": 2, "b": 40}})))
    println(jsonStringify(rpc.dispatch($json {"id": 2, "method": "nope"})))
}
// output:
// {"id":1,"result":42}
// {"id":2,"error":{"code":"method_not_found","message":"RPC method was not found"}}
```

`rpc.serveNext(connection, ...)` reads one JSON message from a WebSocket
connection, dispatches it and sends the reply. `connection.sendJson(value)`
and `connection.readJson(limits, timeout)` come from `abla/websocket/json`.

For multiplexed services, `abla/websocket/event` owns all accepted connections
in one bounded epoll loop. It validates masking, UTF-8, fragmentation, ping,
pong, and close frames while enforcing per-message and pending-output ceilings.
Partial writes remain queued and readable interest is restored only after the
backlog drains.

### Connection-oriented server

`abla/websocket/server` is the multiplexed host for real-time services such as
authoritative game servers. Instead of mapping each message to a reply, it
assigns every connection a stable, never-reused integer id and surfaces
`request`, `open`, `message`, `close`, and plain `http` events through a queue.
`step(timeoutMilliseconds)` performs one bounded poll (accepts, reads,
heartbeat and deadline sweep, flush), so a fixed-step simulation interleaves
it with ticks and sends, broadcasts, or closes whenever it likes:

```abla fragment
import "abla/http"
import "abla/net"
import "abla/websocket/server"

val server = webSocketServer(
    ipv4Any(9001), WebSocketServerOptions(manualAdmission = true)
)
server.enableGracefulShutdown()
while (!server.shutdownRequested()) {
    server.step(millisecondsUntilNextTick())
    val events = server.takeEvents()
    var index = 0
    while (index < events.size) {
        val event = events[index]
        if (event.isRequest()) {
            if (tokenValid(event.query("at"))) {
                if (server.accept(event.id)) registerGuest(event.id)
            } else server.reject(event.id, 401, "auth failed")
        } else if (event.isMessage()) handleInput(event.id, event.payload)
        else if (event.isClose()) removePlayer(event.id)
        else if (event.isHttp()) server.respond(event.id, httpJson(stats()))
        index = index + 1
    }
    runDueTicks(server) // sendBinary/broadcastEncoded snapshots
    server.flush()
}
server.drain()
```

For one chat room, handle a text event with `server.broadcast(event.payload)`
inside `if (event.isMessage() && !event.binary)`. This queues the text for
every open peer, including the sender. Call `server.flush()` after the batch.
Use `broadcastEncoded` only with an already framed message.

The admission policy determines when to register a guest.
Plain HTTP requests use `http` under either policy.

| `manualAdmission` | First event | When to register | Later events |
| --- | --- | --- | --- |
| `false` (default) | `open` | In the `open` branch | Zero or more `message` events, then `close` |
| `true` | `request` | When `accept(id)` returns true. No `open` follows. | Zero or more `message` events, then `close` |

Manual admission keeps an upgrade pending until `accept` or `reject`, which
may happen on a later step after asynchronous verification. Each id that was
surfaced receives exactly one close event, whichever side or timer ended it.
Outbound frames are corked per connection and written with one vectored
syscall by `flush` (and every `step`); `webSocketServerEncode` frames a shared
payload once for `broadcastEncoded`. The server answers pings and close
frames, pings quiet peers every `pingIntervalMilliseconds`, closes them after
`idleTimeoutMilliseconds`, closes a connection whose request head is not complete
`handshakeTimeoutMilliseconds` (10 s) after it was accepted, however its bytes
arrive, terminates a peer whose send backlog exceeds
`maximumPendingBytes` (close code 1013), sets `TCP_NODELAY`, and sheds new
connections beyond `maximumConnections`. Descriptor and id lookups are O(1).
It runs on Linux epoll and on macOS through the Darwin kqueue adapter.

`tests/benchmarks/websocket-server-load.ab` with
`tools/websocket-load-client.ts` (Bun) measures a 20 Hz broadcast. On an Apple
Silicon laptop over loopback, 1000 sockets receiving a 1 KiB snapshot per tick
(20,000 frames and about 20 MiB per second) while sending 20,000 input
messages per second cost about 3.7 ms per tick for broadcast and flush and
kept the event loop about 8% busy.

#### TLS (`wss://` and `https://`)

`abla/websocket/server/tls` serves the same server over TLS. It is a second
import, beside `abla/websocket/server`, so that a plain server carries none of the TLS code. The TLS is
`abla/tls/pure`'s (a `TlsServerSession` per connection): no OpenSSL, no libc. Load one certificate chain and its private key (for example an ACME client's
`fullchain.pem` and `privkey.pem`) with `webSocketServerTls`, or from PEM text
with `webSocketServerTlsPem`, and pass the result as
`WebSocketServerOptions(tls = ...)`. Everything above works unchanged:
upgrades, manual admission, plain HTTP routes on the same port, frames, ping
and close, backpressure and partial writes. `descriptors[server.slotOf(id)]`
is still the peer's socket, so `linuxSocketAddress` reads its address.

```abla build
import "abla/io"
import "abla/websocket/server"
import "abla/websocket/server/tls"
import "abla/net"
import "abla/http"

fun main: int {
    val tls = webSocketServerTls("fullchain.pem", "privkey.pem")
    if (tls.error != "") {
        println(tls.error)
        return 1
    }
    val server = webSocketServer(ipv4Any(8443), WebSocketServerOptions(tls = tls))
    server.enableGracefulShutdown()
    while (!server.shutdownRequested()) {
        server.step(50)
        for (event in server.takeEvents()) {
            if (event.isMessage()) server.send(event.id, event.payload, event.binary)
            else if (event.isHttp()) server.respond(event.id, httpText("ok"))
        }
    }
    server.drain()
    0
}
```

The handshake is nonblocking and runs inside `step`, like everything else:
a client that connects and never finishes it holds only its own socket, and is
closed when `handshakeTimeoutMilliseconds` (the third argument, 5000 by
default) runs out, counted from the accept. A failed or timed-out handshake
closes only that socket; no event is surfaced for it (the connection never
reached the application), and `server.stats.tlsHandshakeFailures` counts it.
Connections negotiate TLS 1.2 or later with one certificate, or several chosen by SNI (`webSocketServerTlsPems`, docs/tls.md). A
configuration that failed to load has a non-empty `error`, and a server given
it closes its listener (`localPort()` is -1) rather than serve plaintext.

The TLS session sends with `MSG_NOSIGNAL`, so a write to a peer that has reset the socket
fails with `EPIPE` and only that connection closes, whichever thread drives the server.

### Nonblocking HTTP client

`abla/http/async` issues HTTP/1.1 and HTTPS requests from an event loop.
`request(method, url, headers, body, timeoutMilliseconds)` returns an id;
DNS (cached A records through `DnsAsyncResolver`, below), TCP connect, the abla/tls/pure
TLS session (peer, SNI and name verification, no OpenSSL), writes, and reads advance only
inside `step`. Finished requests come back from `takeCompletions()` as
`HttpAsyncCompletion` values with `id`, `status`, `headers`, `body`,
`error`, `elapsedMilliseconds`, `protocol` and `trailerList` fields.
Connections are kept alive and pooled per scheme, host, and port up to
`maximumConnectionsPerHost`; a request whose pooled connection was closed by
the peer is retried once on a fresh connection. Register `pollDescriptor()`
with `WebSocketServer.watchExternal` so a blocking server `step` wakes when a
reply arrives. `HttpAsyncOptions` sets `dnsTimeoutMilliseconds`,
`dnsCacheSeconds`, the name server (`nameserver`, `nameserverPort`; empty
reads `/etc/resolv.conf`), and the resolver's `dnsConfigurationPath` and
`dnsHostsPath`. A host that does not exist fails at once with `"dns name not
found"`:

```abla fragment
val http = httpAsyncClient()
server.watchExternal(http.pollDescriptor())
val grant = http.postJson(economyUrl, body, [HttpHeader("X-API-KEY", key)])
// each loop iteration, after server.step(...):
http.step(0)
val replies = http.takeCompletions()
```

The clients write a request's parts as they are, so they refuse parts that would
change its meaning on the wire before anything is connected or sent: a method that
is not a token, an empty target, a target (path and query) with a space or a control byte, a host
with a space, comma or control byte, a header name that is not a token, and a
header value with a control byte other than tab (a CR LF from a program's input
would start another header or another request). `HttpClient.send` returns a
failed result whose `error` names the part, `HttpAsyncClient` completes the
request with that error, `H2Client.request` and `requestStream` return -1, and the WebSocket TLS
client's connection is closed. Use `/` for the root path. An async URL with only a scheme and authority already gives that path. Percent-encode user input that goes into a path or
a query (`percentEncode`) rather than relying on this check.

`HttpAsyncClient` takes `http://` and `https://` URLs (the scheme in any case)
whose authority ends at the first `/`, `?` or `#`, as the WHATWG URL parser reads
it; a fragment is never sent. An authority with userinfo (`user@`, which is not
looked up or sent anywhere), a backslash, a percent-encoded byte or an IPv6
literal (`[::1]`: the clients do not take IPv6 literals yet; they never did) is
refused before any lookup: the completion's error is `"invalid URL"`.

#### HTTP/2

`HttpAsyncOptions` offers `h2` and `http/1.1` by ALPN on every `https://` connection (`http2` is **on by default**); when the server picks `h2` the connection speaks HTTP/2
(RFC 9113, HPACK RFC 7541, in `abla/http/h2`: the sans-IO `H2Client` and the HPACK codec), otherwise HTTP/1.1 exactly as before. Callers change nothing else:
`request`, `get`, `postJson`, `step` and `takeCompletions` are the same, and `HttpAsyncCompletion.protocol` says which protocol answered (`"h2"` or `"http/1.1"`).
`http2 = false` keeps HTTP/1.1 on every connection, as before the default changed. Plain `http://` is unchanged (HTTP/1.1; h2c only with `http2PriorKnowledge = true`, off by default). Watch for three differences when upgrading: response header names are lower case, one connection serves many requests (`maximumConnectionsPerHost` does not bound them), and trailers are in `trailers()`.

What changes with HTTP/2:

- Many requests to one origin share one connection (multiplexed streams): `maximumConnectionsPerHost` then only bounds the extra connections opened when a connection's
  stream limit is reached (`maximumStreamsPerConnection`, 100, and the server's `SETTINGS_MAX_CONCURRENT_STREAMS`, whichever is smaller). While an origin's protocol is not
  yet known (its first handshake is not done) only one connection is opened to it; the answer is remembered for `dnsCacheSeconds`.
- A deadline is per request: on expiry the stream is cancelled (`RST_STREAM(CANCEL)`) and the request completes with `"timeout"`; the connection and the other requests are
  untouched. A connection with no open streams for `idleTimeoutMilliseconds` is closed with `GOAWAY(NO_ERROR)`; one idle for `http2PingAfterIdleMilliseconds` is probed with a
  PING before a request uses it (no answer in five seconds: the connection is dropped and the request goes to a new one). A request the server did not process (`REFUSED_STREAM`,
  or beyond a `GOAWAY`'s last stream) is retried once on another connection.
- **Response header names are lower case** (HTTP/2 requires it; HTTP/1.1 keeps the server's case): `HttpAsyncCompletion.header(name)` compares names case-insensitively
  either way. **Trailers are kept** (decoded, counted against the header limits, lower-case names): `HttpAsyncCompletion.trailers()` returns them in order; it is
  empty for HTTP/1.1 (chunked trailers are not kept there). Responses are fully buffered (`maximumResponseBytes`), no push (`SETTINGS_ENABLE_PUSH = 0`), no priorities.
- Requests go out with `:method`, `:scheme`, `:authority` (host, with the port when it is not the scheme's), `:path`, then the caller's headers lower-cased minus `host`, `connection`,
  `keep-alive`, `proxy-connection`, `transfer-encoding` and `upgrade` (`te` only as `trailers`), and `content-length` for a body. `http2NeverIndex` names headers that HPACK never
  puts in its dynamic table (always so for `authorization`, `proxy-authorization`, `cookie` and `set-cookie`), against CRIME/BREACH-style leaks.
- `http2PriorKnowledge = true` speaks h2c (HTTP/2 over plain TCP, no upgrade) to every `http://` origin of the client; there is no `Upgrade: h2c`.
- Limits a peer cannot talk us out of (`abla/http/h2`): a frame over 16384 bytes, a header block over 128 KiB or over 32 CONTINUATION frames, a decoded header list over
  `maximumHeaderListBytes` (64 KiB), a field over 16 KiB or more than 256 fields, more than 100 acknowledgements owed, 1000 frames in a row that carry nothing, 10,000 control frames in a
  second (Rapid Reset, PING/SETTINGS floods), and a window overrun end the connection with the error code of RFC 9113 (`ENHANCE_YOUR_CALM` for the floods and the size limits); every request on
  it completes with an error that names the code. `tools/test-http2.sh` runs the tests and the interop (nghttpd, `h2load`, `openssl s_server`); `tools/test-http2-fuzz.sh` fuzzes the HPACK
  decoder and the `H2Client` from a seed.

`tools/bench-http2-client.sh` measures the client (and the servers) over HTTP/1.1 and HTTP/2: latency percentiles and total time for N parallel requests, against h2o,
`HttpsEventServer` and nghttpd. It found that the event servers did not set TCP_NODELAY on accepted sockets (an HTTP/2 response written as HEADERS and then DATA waited for the
peer's delayed ACK: 40 ms outliers, half the throughput at 8 and 32 parallel requests); they set it now (`TcpConnection.setNoDelay`, `tools/test-http-nodelay.sh`).
A server closes an HTTP/1.1 connection after `maximumRequestsPerConnection` requests (1000 by default; it was 100, which cost one handshake per 100 requests), and the next request then pays a TLS handshake (about 7 ms of CPU
with the pure-Abla X25519 and ECDSA; the first request of a connection is the tail of such a benchmark).

### HTTPS and HTTP/2 server

`abla/http/event/tls` is the HTTPS counterpart of `HttpEventServer` (the plain HTTP/1.1 event server, which has no TLS): the same handler or router
(`(HttpRequest) -> HttpResponse`, or a context router with `httpsEventServerContext`), limits and responses, over TLS from `abla/tls/pure` (no OpenSSL), with HTTP/2 chosen by ALPN.

When the certificate or key cannot be loaded, `httpsEventServerTls` returns
`null`. Handle that before calling `httpsEventServer`, which serves plain TCP
when given a null TLS configuration.

```abla build
import "abla/http"
import "abla/http/event/tls"
import "abla/io"
import "abla/net"

fun main: int {
    val tls = httpsEventServerTls("fullchain.pem", "privkey.pem")
    if (tls == null) {
        println("Could not load the HTTPS certificate or key")
        return 1
    }
    val router = httpRouter()
    router.get("/", { request: HttpRequest -> httpText("hello") })
    val server = httpsEventServer(router, ipv4Any(443), tls)
    server.run()
}
```

Each connection handshakes without blocking (`handshakeTimeoutMilliseconds`, 5 s by default). With both protocols enabled, ALPN `h2` selects HTTP/2 and other connections use HTTP/1.1.
To use several threads, make a server in each one, with `reusePort` true and the same port, and drive it with `step()`; each loads its own certificate and has its own router.
Without a TLS configuration the server speaks plain TCP: HTTP/1.1, and h2c with prior knowledge for a connection that begins with the HTTP/2 preface (there is no
`Upgrade: h2c`). For an HTTP/1.1-only TLS listener, set `http2 = false` both in `HttpsEventServerOptions` and when building the TLS configuration with `httpsEventServerTls`. Set `http1 = false` in the options for an HTTP/2-only port.
 A request that carries both `:authority` and `host` gets `host` set to the `:authority` value (RFC 9113 8.3.1), so a handler sees one origin; a request with only `:authority` gets `host` from it.
The handler runs once per request, and over HTTP/2 once per stream when the request is whole (END_STREAM), on the event loop's thread: nothing in the router API changes.
Ordinary routes buffer requests and responses. A request exceeding `maximumBodyBytes` receives 413 and the upload stops. A buffered response is sent as HEADERS and DATA under
the client's flow-control windows and a 256 KiB output queue; `connection`, `keep-alive`, `transfer-encoding`, `upgrade` and `host` response headers are dropped, names are
lower-cased, `content-length` is added, and a response with status 101 becomes a 500. Use `streamRoute` for streaming bodies and trailers.
`abla/http/h2/server` is the sans-IO `H2Server` underneath (`feed`, `takeRequests`, `respond`, `takeOutput`, `shutdown`), for an event loop of your own.

Limits a client cannot talk the server out of (each ends the connection with GOAWAY and the RFC 9113 error code, or resets the stream, and each has a test that fails with
the check removed): **Rapid Reset** (CVE-2023-44487): more than 200 RST_STREAM frames in a second end the connection with `ENHANCE_YOUR_CALM`, and a request reaches the handler only
when whole, so a stream reset earlier costs a header decode and nothing else; **CONTINUATION flood**: a header block is limited to 32 CONTINUATION frames and 128 KiB before it is
decoded, and decoded to 64 KiB, 256 fields and 16 KiB per field (an HPACK bomb is cut by the same limits); more than 100 concurrent streams are refused (`REFUSED_STREAM`);
1000 frames in a row that carry nothing, 10,000 control frames per second and more than 100 acknowledgements owed (PING, SETTINGS) end the connection; a frame over 16 KiB, a
window overrun, an unacknowledged SETTINGS for 10 s, and every violation RFC 9113 names a connection error for do too. Resets the server itself sends (a stream error: a zero WINDOW_UPDATE, a refused stream) count in the same 200-per-second budget, which closes the MadeYouReset hole (CVE-2025-8671). Memory per connection is bounded: output the client has not read (new streams are refused with 512 KiB queued, the connection ends past 768 KiB; response bodies wait for window and a 256 KiB queue), request bodies no handler has taken (8 MiB per connection, past which receive windows are not replenished), the 128 KiB header block and the 64 KiB decoded list, and 100 streams; a stream answered before its request ended (a 413) drops the rest of the request. Header names must be tokens in lower case, values have no NUL, CR or LF and no outer whitespace (RFC 9113 section 8.2.1), and `:path` starts with `/`. As on HTTP/1.1, `:path` has no space or control byte, `:authority` and `host` are hosts (no space, comma or control byte), a second `host` is refused, and trailers follow the same field rules and may not carry `content-length`, `transfer-encoding` or a connection-specific field; each of these resets the stream with PROTOCOL_ERROR. One difference stays: other control bytes in a field value (0x01-0x08, 0x0B, 0x0C, 0x0E-0x1F, 0x7F) are refused by the HTTP/1.1 readers but passed through on HTTP/2, which RFC 9113 allows, so an application that compares requests across the two versions should check values itself. Conformance: h2spec 2.6.0 passes in strict mode (147 tests, over TLS and over
h2c); `tools/test-http2-server.sh` also runs our `H2Client`, curl, nghttp, h2load and live attacks against the server, and `tools/test-http2-fuzz.sh` fuzzes `H2Server`.

Memory of the HTTP/2 server, measured with `tools/measure-http2-memory.sh` (x86-64, 500 connections held at once, the server's own VmRSS): about **21 KB per idle h2c connection**,
about **3 KB per open stream** (a request whose HEADERS arrived and that is not finished), and about **280 KB of RSS per concurrent TLS connection** under h2load: most of that is the
handshake's garbage in the collector's heap (a second wave of 500 connections after the first closed grew RSS by 3 MB, so nothing leaks, and the live part per connection is far smaller;
size a TLS server by its peak concurrent handshakes, not by idle connections). The worst case one client can force, by the bounds above, is its own 100 streams, up to 8 MiB of request bodies,
768 KiB of unread output and a 128 KiB header block in progress: under 10 MiB per connection, which `maximumConnections` (1023 by default) multiplies. Answers come on top:
`HttpsEventServer` runs the handler for a connection's next request only while the connection's unsent answers are under `maximumPendingBytes` (2 MiB by default), so a client that takes
none holds less than that plus one answer. Its other requests wait and are not refused.

### Streaming bodies (HTTP/1.1 and HTTP/2 client, HTTP/2 server)

Bodies that do not fit in memory, or that must start before they end, are streamed; the buffered APIs above are unchanged. The rule is that **receive credit follows consumption** (except over HTTP/1 without TLS, where the server can also
queue bytes of a paused exchange's connection, see **Server** below):
an HTTP/2 stream window is credited as the caller takes the bytes (the connection window on arrival, so one stalled stream does not stall the others), and HTTP/1.1 stops reading the socket
while 192 KiB wait. A caller that stops taking stops the peer after one stream window (256 KiB), so the bytes held back follow the receiver's pace. That and these figures don't
cover streaming routes of the server over HTTP/1, whose input and queue are described below.

**Client** (`abla/http/async`, HTTP/1.1 and HTTP/2): `getStream(url)` and `requestStream(method, url, headers, length)` (`length` -1: unknown, sent chunked or as END_STREAM) return an id;
`takeStreamEvents()` gives `HEADERS`, `READABLE` (bytes waiting: read until `readStream(id, max)` returns ""), `WRITABLE` (`writeBody(id, chunk)` takes up to 256 KiB unsent and returns how many; it takes 0
before the first WRITABLE), `END` (after the last response byte was read) and `ERROR`; `finishBody(id)`, `cancelStream(id)`, `streamPending(id)`. The timeout is an idle one (default 30 s). A streaming request
is never retried and a streamed response is not bounded by `maximumResponseBytes`.

**Server** (`abla/http/event/tls`, over HTTP/2 and HTTP/1.1): `server.streamRoute(method, path, handler, maximumStreamBodyBytes = 0)`
serves an exact path with an `HttpStreamHandler` (`onRequest`, `onData`, `onEnd`, `onWritable`, `onAbort`, called on the event loop's thread, never blocking). Each callback returns an `HttpStreamStep` (respond,
write, finish with trailers, pause or resume the request body, abort); `server.streamStep(id, step)` gives one from outside a callback (a producer). A route's body limit is `maximumStreamBodyBytes` (0: none; 413
when nothing was sent yet); **a handler that accumulates the body or an unbounded response is its own memory bound**, the server aims to hold at most a stream window of request body and 256 KiB of response per exchange. This isn't a bound on all its memory: what a read brings that is not used yet, and what a handler writes past its room, come on top, and so does the queue described below (over HTTP/1 without TLS).
`exchange.room` is how many response bytes can be written now; what a handler writes past it is kept by the server and sent first. Use `HTTP_STREAM_PAUSE_FOR_ROOM` (pause the request only if the
write did not fit, resume by itself once it is out) for echoes and proxies, `wantWritable` for producers. Over HTTP/1.1 the request head is read as it arrives, the body is framed incrementally (Content-Length or chunked; `Expect: 100-continue` is answered at once), reading stops while the handler is paused, the response is Content-Length or chunked, and the next request of the connection waits until both bodies are done; the bound over HTTP/1.1 is the socket (the kernel's buffers, not the server's memory). No gzip is applied to a streamed response. An idle exchange ends with the connection's idle timeout (`onAbort`). A handler hears `onAbort` at most once for an exchange, and not for an abort it asked for itself (a step with `abort`); after it, `streamStep` for that exchange is false. `forceStop()` and `drain()` give every open exchange its `onAbort`; dropping the server closes its connections without calling any handler.

Without TLS, the server can read bytes of a connection into a queue while its HTTP/1 exchange (a request of HTTP/1.1 or HTTP/1.0) is paused and output waits. They are the connection's next bytes, with any chunk framing, and can include a later request. In our tests, output stopped in that state; what stops it is not known, and the queue may not help in every case. When a pass of the server begins at least 250 ms after the connection's last activity, the server can make a try, which reads up to 128 KiB, if the request body is still open and is not being thrown away. The next try of that exchange waits 250 ms more, or up to 4 seconds when tries find nothing. All these times go by when passes begin. Activity is recorded with the time at which the latest pass began, also when it comes between two passes. So the time that really goes by can be less, for example in a long pass. The server makes at most four tries a pass, and none while it drains or for a connection that is closing. There is no promise of fairness when passes together take longer than 250 ms. Queued bytes stay apart from the connection's input. Where the server would read the socket, it takes the queue first, in pieces of at most 64 KiB, and handles each piece like a read of the socket. They can be taken while the request budget is used up, since they are in it already. While bytes are queued they start no request deadline.

Reading into the queue can free space in the kernel sooner, so more can be there after the pause than the kernel alone would have kept, and it can come sooner. This can change the size and number of the pieces a handler gets, the work of a pass, the order in which connections are served and how long others wait, when the size limits and deadlines of a request or the one after it are reached, and when the next request starts. The limits themselves are the same. A connection that closes loses what is in its queue. Because bytes were read from the socket earlier, a close can also look different to the client. For HTTP/1 and HTTP/2 connections that share the request budget, queued bytes can make it full sooner: new HTTP/2 streams are refused, reading waits, and a connection is closed for it sooner. When bytes are taken, what they do to activity and input can also change which connection is closed for it, or for being idle. `step` can return sooner than its timeout to make a try or to serve queued bytes, and then also looks at its timeouts sooner; it counts each connection that it serves for queued bytes alone. A timeout that the poller refuses (below 0 or above 600000 ms) isn't made shorter for tries or queued bytes, and the poller returns at once for it, as before. The pass can still make tries and serve queued bytes, and counts the connections it serves for queued bytes.

For the limits: filling the queue is not activity for the idle timeout, but taking a piece from it is. A connection can have up to 1 MiB queued, on top of its input. All queues together hold up to 16 MiB, or an eighth of `maximumBufferedRequestBytes` (rounded down) where that is set and smaller. Queued bytes count towards that budget. A try leaves its last eighth (rounded down) alone. The server counts the budget afresh before the first try of a pass. An old count that is too high can put a try off until all held bytes are counted again, which happens at the end of each pass when there is a budget. That count is the one the budget uses: it doesn't include everything the server holds (for HTTP/2, only the header and body bytes described with `maximumBufferedRequestBytes`), so the memory left can be less. These figures are bytes read from the connection, with framing and any later request; copies made while bytes are joined or cut need more memory. No gzip is applied to a streamed response. An idle exchange ends with the connection's idle timeout (`onAbort`).

Measured (tools/test-http2-stream.sh, tools/test-http2-stream-server.sh; h2o, nghttpd, curl and our own client): 1 GiB downloads and uploads over h2c, 256 MiB echoed both ways at once, 64 MiB over TLS,
a consumer that stops reading and a request body nobody takes (the stream stalls after one window and the idle timeout ends it): byte-exact, an unread stream held at most one window, the client's resident
memory peaked at about 70 MB and the server's at about 100 MB in every run, from 16 MiB to 1 GiB (it does not grow with the transfer; the rest is the runtime's heap and its garbage). Two limits that
ended large transfers were fixed on the way: WINDOW_UPDATE frames on a request or response being sent no longer count as frames that carry nothing (1000 in a row ended an upload at 16 MiB and a download at
87 MB), and `HttpsEventServer` serves the decrypted bytes a TLS session still holds without waiting for the socket (a 1 MiB upload could stall).

### JSON Web Tokens

`abla/jwt` verifies compact JWS tokens signed with RS256 or ES256 against a
JSON Web Key Set. Keys are imported once from their JWK parameters; encoding,
key selection by `kid`, and `exp`/`nbf`/`iss`/`aud`/`sub` checks are Abla, and
the signatures are `abla/crypto`'s RSA and P-256 (no OpenSSL, no libc). `abla/jwt/remote` fetches
a JWKS over HTTPS, caches it for a day, and refetches at most once per
cooldown when a token names an unknown key:

```abla fragment
import "abla/jwt"
import "abla/jwt/remote"

val jwks = jwksCache("https://auth.example.com/.well-known/jwks.json")
val result = jwks.verify(token, JwtOptions(issuer = "Example"))
if (result.valid) admit(result.subject) else refuse(result.error)
```

| Function | Result |
|---|---|
| `jwtKeySet(jwksJson)` | a `JwtKeySet` from a JWKS document; `size()`, `hasKey(kid)` |
| `keySet.verify(token, JwtOptions(...))` | a `JwtVerification(valid, error, subject, kid, header, claims)` |
| `JwtOptions(issuer = "", audience = "", clockToleranceSeconds = 0, requireSubject = true, nowSeconds = -1, requireExpiration = true)` | the claims to enforce; a negative `nowSeconds` reads the clock; a token without `exp` is refused unless `requireExpiration = false` |
| `jwtDecodeUnverified(token)` | the claims as `Json`, **without** checking the signature: for logging only |
| `jwksCache(url, ...)`, `cache.verify(token, options)` | from `abla/jwt/remote`: a cached, refreshed remote key set |

An ES256 token has two valid signatures: ECDSA takes `(r, s)` and `(r, n - s)`
alike, as every standard verifier does, so anyone holding a token can make its
twin without the key. Key replay protection and token revocation on the
`jti` claim (or the claims), never on the signature bytes or a hash of the
whole token.

## DNS and TLS

`abla/dns` encodes bounded A/AAAA queries and parses compressed response names
without recursive allocation or unbounded pointer traversal. Its resolvers
(the blocking one here, the nonblocking one below) look a name up the way a C
library's resolver does, without libc:

1. A literal address is itself.
2. `/etc/hosts` comes next: every line naming the host (as its name or an
   alias, compared without case) with an address of the type asked.
3. Then the first IPv4 `nameserver` of `/etc/resolv.conf` is asked for each
   candidate name in turn. A name ending in a dot is only itself; a name with
   at least `ndots` dots (`options ndots:N`, default 1) is tried as written
   first and then with each `search` domain; any other name with each search
   domain first and as written last. So in Kubernetes (`ndots:5`, `search
   <namespace>.svc.cluster.local svc.cluster.local cluster.local`) a short
   service name such as `redis` resolves.
4. An NXDOMAIN (from the server asked, for the name asked) or an answer
   without records of the type moves to the next candidate at once. When
   every candidate is NXDOMAIN the lookup fails with `nameNotFound` (error
   code 2) without waiting; when one had no records of the type it succeeds
   with no addresses. A timeout, another server error or a malformed reply
   ends the lookup.

`tcpConnectHost` connects to a literal address directly and otherwise tries
the AAAA, then the A results.

| Function | Result |
|---|---|
| `dnsResolveType(host, recordType, timeoutMilliseconds = 2000, server = "", serverPort = 53, configurationPath = "/etc/resolv.conf", hostsPath = "/etc/hosts")` | a `DnsResolution(addresses, succeeded, timedOut, errorCode, nameNotFound)` for type 1 (A) or 28 (AAAA); each `DnsAddress` has `family`, `address` and `ttlSeconds`. The timeout applies to each name asked; `server` replaces the configured name server |
| `dnsResolve(host, timeoutMilliseconds = 2000, server = "", ...)` | AAAA and A together, the AAAA addresses first; the same trailing parameters |
| `tcpConnectHost(host, port, timeoutMilliseconds = 5000)` | a `TcpConnection` to the first address that answers |
| `dnsParseConfiguration(text)`, `dnsReadConfiguration(path)` | a `DnsConfiguration(nameservers, search, ndots)` from resolv.conf text |
| `dnsCandidates(host, configuration)`, `dnsHostsLookup(hostsText, host, recordType)` | the names a lookup asks for, in order; the addresses a hosts file gives |
| `dnsQuery(host, recordType, identifier)`, `dnsParseResponse(...)`, `dnsResponseCode(reply, identifier, name)` | the wire codec, for custom resolvers |

Before hosts files and search domains were supported, the resolvers asked for the name exactly as written, did
not read `/etc/hosts`, and treated NXDOMAIN like any server error (the
blocking resolver failed with error code 74, the nonblocking one and
`HttpAsyncClient` waited for the timeout).

### Nonblocking resolution: `abla/dns/async`

`DnsAsyncResolver` keeps many queries in flight, each on its own nonblocking
UDP socket, and moves them only when asked, so an event loop resolves names
without stalling a tick. `start(host, recordType)` returns an id (`1` for A,
`28` for AAAA); `step(timeoutMilliseconds)` waits up to that long for replies
(never past the next resend or deadline) and returns at once when nothing is
in flight; `take(id)` returns the `DnsAsyncResult` once there is one. A
literal address, a name the hosts file lists, and a name that cannot be
queried finish inside `start`:

```abla
import "abla/io"
import "abla/dns/async"

fun main {
    // Nothing answers on port 9: the query times out.
    val dns = dnsAsyncResolver(DnsAsyncOptions(
        timeoutMilliseconds = 200, nameserver = "127.0.0.1", nameserverPort = 9
    ))
    val literal = dns.start("192.0.2.7", 1)
    val name = dns.start("unanswered.example", 28)
    println("pending ${dns.pending()}")
    while (dns.pending() > 0) dns.step(50)
    for (result in dns.takeResults()) {
        if (result.succeeded()) {
            println("${result.host}: ${result.resolution.addresses[0].address}")
        } else println("${result.host}: ${result.error}")
    }
}
// output:
// pending 1
// 192.0.2.7: 192.0.2.7
// unanswered.example: dns timeout
```

It resolves as `dnsResolveType` does: hosts file, candidate names, the first
IPv4 `nameserver` of `/etc/resolv.conf` unless `nameserver` is given. Each
candidate is asked under a random identifier and sent again every
`resendMilliseconds`; NXDOMAIN or no records moves to the next at once, and
NXDOMAIN for the last fails with `"dns name not found"`. Replies with another
identifier, another server error (SERVFAIL, REFUSED) or a malformed body are
ignored until a valid reply or the candidate's deadline (`timeoutMilliseconds`),
which ends the query with `"dns timeout"`. The configuration and the hosts
file are read once, at the first query that needs them.

| Call | Result |
|---|---|
| `dnsAsyncResolver(DnsAsyncOptions(timeoutMilliseconds = 3000, resendMilliseconds = 1000, nameserver = "", nameserverPort = 53, configurationPath = "/etc/resolv.conf", hostsPath = "/etc/hosts"))` | a `DnsAsyncResolver` |
| `dns.start(host, recordType = 1)` | the query's id. A literal address answers itself when its family matches (no addresses otherwise) |
| `dns.step(timeoutMilliseconds = 0)` | polls the in-flight sockets, reads replies, resends, and expires; the number of datagrams read |
| `dns.take(id)` | `DnsAsyncResult?`: `null` while in flight; otherwise `id`, `host`, `recordType`, `resolution` (a `DnsResolution`) and `error`, and `succeeded()` |
| `dns.takeResults()` | every finished result, in completion order |
| `dns.done(id)`, `dns.pending()` | whether a result is waiting; how many queries are in flight |
| `dns.cancel(id)`, `dns.close()` | abandon one query, or all of them (dropping the resolver closes too) |
| `dns.descriptors()`, `dns.descriptorOf(id)` | the in-flight sockets, to watch for reading in another poller |
| `dns.receive(descriptor)`, `dns.sweep(now)` | for that poller: read one reply from a readable socket (true when it finished its query, false when it moved on to the next candidate); resend and expire |

`error` is `""`, `"dns name not found"` (with `resolution.nameNotFound`),
`"dns timeout"` (with `resolution.timedOut`), `"dns invalid host"`, `"dns
socket failed"` or `"dns send failed"`. A finished query keeps
its socket until `take` (or `takeResults`, `cancel`) closes it, so a loop
that watches `descriptors()` in its own poller stops watching one when
`done(id)` says so, before taking it. `HttpAsyncClient` drives its resolver
that way, from its one poller.

`abla/http/tls`'s `httpsClientWithIdentityPem(host, certificatePem, keyPem, passphrase = "", caPath = "", port = 443, ...)` and `httpsClientWithIdentityPkcs12(host, der, password, caPath = "", port = 443, ...)` are `httpsClient` with mutual TLS. They keep the identity's bytes in the client and open them for each connection.

`abla/http/tls`, `abla/websocket/tls` and the Xtensa installer's HTTPS stream use `abla/tls/pure`, TLS written in
Abla with no OpenSSL and no libc: what it supports and refuses is in [TLS in Abla](tls.md). The rest of this section
describes the public calls.

Client connections enable peer verification, system trust, SNI, and hostname checks. An explicit
CA-file connector and certificate/private-key listener support local and private PKI deployments. `abla/http/tls` and
`abla/websocket/tls` provide the HTTPS and WSS client transports, over `abla/tls/pure`.

| Function | Result |
|---|---|
| `tlsConnect(host, port = 443, timeoutMilliseconds = 5000, readWriteTimeoutMilliseconds = 30000)` | a verified `TlsConnection`, with `read`, `write` and `close` |
| `tlsConnectWithCa(host, caPath, port, timeoutMilliseconds, readWriteTimeoutMilliseconds)` | the same, trusting the given CA file |
| `tlsClientIdentityFromPem(certificatePem, keyPem, passphrase = "")`, `tlsClientIdentityFromPkcs12(der, password)` | load a certificate, intermediates and matching private key for mutual TLS. Returns `TlsIdentity`, with `identity.ok()` and `identity.error`. |
| `tlsConnectWithIdentity(host, identity, caPath, port, timeoutMilliseconds, readWriteTimeoutMilliseconds)` | as `tlsConnect`, presenting the identity, and trusting the CA file if given. Under TLS 1.3 a server's refusal of the certificate shows on the first read, since the handshake has already finished for the client |
| `tlsUpgrade(var connection, host, caPath = "", timeoutMilliseconds = 5000, readWriteTimeoutMilliseconds = 30000)` | start verified client TLS on an existing TCP or Unix connection; existing socket timeouts survive |
| `tlsUpgradeWithIdentity(connection, host, identity, ...)` | upgrade while presenting a client identity |
| `tlsServerUpgrade(connection, certificatePath, privateKeyPath, ...)` | server TLS on an accepted stream; loads certificate/key on each call, so prefer `tlsListen` for many TCP connections |
| `connection.setTimeouts(readMilliseconds, writeMilliseconds)` | replace the limits on an open connection (also on a `TcpConnection`); 0 waits as long as it takes |
| `tlsListen(certificatePath, privateKeyPath, host = "::", port = 443, ...)` | a `TlsListener`, with `accept(handshakeTimeoutMilliseconds = 5000, readWriteTimeoutMilliseconds = 30000)` |
| `webSocketServerTls(certificatePath, privateKeyPath, handshakeTimeoutMilliseconds = 5000)` | from `abla/websocket/server/tls`: a `WebSocketServerTls` for `WebSocketServerOptions(tls = ...)` ([TLS](#tls-wss-and-https)); `webSocketServerTlsPem` takes PEM text |
| `tlsAvailable()`, `tlsLastError()` | whether the backend is available and the calling thread's last TLS error. `tlsAvailable()` returns true. |

Unix upgrades and ownership/deadline details are described in the [stdlib TLS guide](stdlib/security-and-dates.md#ablatlspure-upgrading-streams).

`timeoutMilliseconds` bounds connecting and the handshake. The other limit bounds
each `read` and each `write` of the open connection, so a peer that goes quiet
costs one limit rather than a hung process, and it isn't a limit on the whole
exchange: a peer sending a little at a time can take longer. A read that times
out returns `""` and may be repeated, and `tlsLastError()` then says `TLS read
or write timed out` (after a closed connection it is empty). A write that
times out leaves the connection unusable.

`httpsClient` and `httpIpv4Client` use their one `timeoutMilliseconds` for all
of these, and `webSocketTlsClient` for everything except waiting for a frame, which
a quiet conversation can make as long as it likes.

`TlsConnection.handle` and `TlsListener.handle` are `-1` on failure or after close. Use `descriptor()` to get the underlying socket for a poller. A peer that resets the socket fails the operation that notices it. TLS writes use the runtime’s socket send path without raising `SIGPIPE`.

## Persistent HTTP and streaming

`abla/http/event` is a single-threaded, bounded HTTP/1.1 connection manager. It
supports keep-alive and pipelined requests, content-length and chunked request
bodies, HEAD, gzip negotiation, partial writes, connection/request ceilings,
and pending-output backpressure. It can dispatch an `HttpRouter`, a router whose handlers take a
context the server keeps (`httpEventServerContext`, see [HTTP routing](#http-routing)), or one framework callback.
With `run()`, SIGTERM starts a drain. For [Ctrl-C and periodic work](#a-timer-and-ctrl-c-on-the-http-event-loop),
drive the loop with `step`. A drain closes the listener first,
prevents keep-alive reuse, flushes queued responses up to a configured drain
deadline, and force-closes stalled peers. The WebSocket event server performs
the equivalent bounded close-frame drain.

The WebSocket event server (`webSocketEventServer`) closes a connection whose upgrade request is not complete
`handshakeTimeoutMilliseconds` (10 s) after it was accepted, however its bytes arrive. It pings an open connection that has sent
nothing for `pingIntervalMilliseconds` (15 s) and closes it after `idleTimeoutMilliseconds` (45 s) without a byte from it. Browsers and
WebSocket libraries answer pings by themselves; a client written by hand must. These are the last options of
`WebSocketEventOptions`, with the names, defaults and meaning of `WebSocketServerOptions`; 0 switches one off.

Choose it when connections should persist. `serveHttp`, `serveHttpOnce` and
`serveHttpOnListener` are blocking and serial: they answer one request per
connection and always send `Connection: close`, because a persistent
connection would hold their only thread while other peers waited to be
accepted. A service behind a proxy that wants to keep connections to its
origin open (a CDN, a load balancer) moves to
`httpEventServer(router, address, options).run()` with the same router and
handlers; `options` sets the connection ceiling (1023), header and body
limits (16 KiB, 1 MiB), the requests allowed on one connection (1000), the idle
timeout (30 s), the gzip threshold (256 bytes; a huge value turns gzip off)
and the drain time at SIGTERM. For HTTP/1, exceeding `maximumBodyBytes`
(default 1 MiB) gives a 413 before dispatch when the head's `Content-Length`
says so, and a plain 400 when a chunked body grows past it. After the 413 the
server sends nothing more; it reads and throws away what the client still sends,
for up to 5 s, so that the client can find the answer, and then closes. A client
that is still sending after that has its connection reset.
The HTTP/2 server returns 413 for an oversized buffered request.
Handlers still run on the one loop thread, so
a handler that blocks holds every connection, as it does in the blocking
server.

The blocking server reads one connection at a time, so a connection that sends nothing, or a byte now and then, would hold every other peer. It closes
such a connection without an answer: `HttpServeOptions` (`httpServeOptions()` are the defaults, `serveHttpWith`, `serveHttpOnListenerWith` and
`serveHttpOnceWith` take them) gives 10 s from accept to the first byte, 30 s from the first byte to the end of the head, 120 s to the end of the request and
30 s to take the response (0 turns a deadline off), and bounds the head (16 KiB) and body (1 MiB). A deadline limits one connection, not the server: it still
serves one at a time, so a service that faces the open network wants a proxy that limits connections per address, or the event server, which reads many
connections at once and has the same deadlines (`HttpEventServerOptions`).

A server that could not bind (the port is taken, the address is invalid, no permission) is still returned, with a
listener that has no descriptor: `server.listenError()` is 0 while it listens and otherwise the errno (98 for an address
already in use), and `run()` returns 1 at once instead of waiting on nothing. The same holds for `httpsEventServer` and
`webSocketEventServer`. Check it before serving. With port 0, call `server.localPort()` after a successful bind to read the port the kernel chose.

The event server frames requests strictly, because a proxy in front may frame
them differently. HTTP/1.1 connections persist unless the request says
`Connection: close`; HTTP/1.0 connections close unless it says
`Connection: keep-alive`. A request line that is not `method target HTTP/1.x`
with a target starting `/` or `*`, a `Content-Length` together with
`Transfer-Encoding` (RFC 9112 6.1), an invalid chunk, or a chunked body over
the limit is answered `400` and the connection closes. So is any framing that two readers
could read differently: an empty or non-numeric `Content-Length`, two that
differ, a `Transfer-Encoding` other than exactly `chunked` (`identity`, `gzip`,
`chunked, gzip`, or given twice), whitespace before a header's colon, a folded
line, a line without a colon, a bare LF or CR in a head line, and a byte in a
header name that is not a token character (`Content-Length\x0b:`,
`Content_Length:`). So is a request with more than one `Host` line or a `Host`
value that has a space, a comma or a control byte in it (RFC 9112 3.2: the
application and a proxy in front could read different hosts). A missing `Host`
is allowed on purpose, which RFC 9112 does not allow for HTTP/1.1. A request
whose target is an absolute form (`GET http://example.com/p`, as a proxy may
send it) is served as `/p` with `example.com` as its `Host`, whatever `Host`
line it sent (RFC 9112 3.2.2; `httpRequestOriginForm`), so routes and a host
check read what the proxy routed by; one whose scheme is not `http` or `https`,
or whose authority is empty, has userinfo (`user@`) or is not a host, is
answered `400`. The WebSocket servers read the requests they take (upgrades,
and the plain HTTP requests of `abla/websocket/server`) by the same rules. Other
repeated headers are not refused: `request.header(name)` returns the last line
of that name and `request.headers` has all of them, so an application that
reads a single-valued header such as `Authorization`, `Cookie` or `Content-Type`
sees what the last line says; behind a proxy that checks the first line, refuse
a request whose headers repeat one of them. One strict helper, `httpRequestFraming`,
decides it for the
event server, `httpReadRequest` and the WebSocket handshake. A client reading a
response refuses two `Content-Length`s that differ and stops reading at once. A body shorter than declared waits
for the rest and the idle timeout closes the connection without an answer; bytes
after a body of the declared length are the next request, never part of this
one. A blank line before the request line is not skipped (it is answered `400`). `tests/cases/modules/http-event.ab` runs each of these.

The idle timeout of the event servers (`HttpEventServerOptions.idleTimeoutMilliseconds`, 30 s) restarts on every byte received or written (for bytes that `HttpsEventServer` queued in a pause, see above, when they are taken from the queue), so it does not end a
peer that trickles bytes (slowloris, a slow POST, a client that reads a large response a few bytes at a time). Three deadlines and a rate do:
`requestHeadTimeoutMilliseconds` (default 30 s) closes a connection whose request head is still incomplete that long after its first byte (for queued bytes, after they are taken);
`requestTimeoutMilliseconds` (default 0, off) one whose whole request, body included, is not complete that long after its first byte (for queued bytes, after they are taken);
`responseTimeoutMilliseconds` (default 0, off) one that has not taken a queued response that long after it was queued. A connection is closed without an answer.
The last two are off because a large upload or download on a slow link is legitimate; set them for the traffic you serve.

`minimumBodyBytesPerSecond` (default 500, 0 = off) is the average rate at which a buffered request body must come: it may take 30 s, plus one second for every 500 bytes
of it received so far. A fast upload can therefore stall for a while, and one of any size finishes at 500 bytes a second. A slower one is closed without an answer; over HTTP/2 only
its stream is reset (`ENHANCE_YOUR_CALM`). Time in which the server does not read is not counted: while the connection waits for the memory budget below or for the answer to
the request before, while the server withholds HTTP/2 credit, and while a handler keeps the server busy for a second or more. Streaming routes are exempt: their handler decides.
The rate ends requests that would otherwise stay open for ever; it does not stop a flood. A silent client still holds a place for 30 s, and one that sends just enough can hold
it for about 35 minutes at the default body limit of 1 MiB, longer with a larger limit. Neither server limits connections per client address: on an open network run it
behind a proxy that does.

`HttpsEventServer` takes the same options
in its `base` options. For its HTTP/2 connections only `minimumBodyBytesPerSecond` and `responseTimeoutMilliseconds` apply. The latter: a connection whose response the client's flow-control windows hold back for that long (no response byte going out) is closed with GOAWAY (`ENHANCE_YOUR_CALM`); HTTP/2 connections otherwise have their own idle and ping rules.

Both event servers let an HTTP/1.1 client end its sending side after its requests and still read. This works over plain TCP (`shutdown(SHUT_WR)`, `nc -N`)
and over TLS 1.3 (`close_notify`). The server sends finished answers in full, subject to the normal write deadline, then closes.
A streaming handler of `HttpsEventServer` still working on its answer hears `onAbort` immediately. A reset or full hangup ends the connection at once.
TLS 1.2 requires an immediate reply to `close_notify`, so a response still in progress can be cut short.

A client that sends requests without taking the answers is not read while an answer waits: `HttpsEventServer` holds about one read of its later requests until the answer is out.

At `maximumConnections` the event servers stop watching the listener, and clients wait in the system's queue until a connection closes. When the process or the system is out of
descriptors or memory for a new connection, `HttpEventServer`, `HttpsEventServer`, `WebSocketEventServer` and `WebSocketServer` try again after a short pause or when a connection closes.
Connections already open are served meanwhile, and waiting costs no processor time. (`WebSocketServer` at its own limit accepts a client and closes it.)

The per-connection limits bound one connection, and a server takes `maximumConnections` of them. `HttpEventServerOptions.maximumBufferedRequestBytes` (default 256 MiB,
0 = no limit) bounds them together: the request bytes the server holds for requests whose handler has not run (heads and buffered bodies, over all connections, plain,
HTTPS and HTTP/2), and request bytes that connections hold otherwise, also after a handler has started, such as unused or queued ones and the header bytes of an HTTP/2 request until its stream is removed. At the limit a new HTTP/2 stream is refused (`REFUSED_STREAM`, which a client retries) and HTTP/2 receive credit is withheld, and an HTTP/1 connection
that holds request bytes is not read until room opens (its request waits; nothing fails), though bytes it has queued can still be taken. A connection that holds none can still send a request head (up to 16 KiB over the
limit each), so a small request is answered while the budget is full of waiting bodies. If the server stays at the limit for `idleTimeoutMilliseconds` (30 s when that
is 0), it closes the connection idle longest among those holding request bytes, one per timeout (queued bytes don't count for this choice, see `tests/cases/http-event/stuck-output.ab`). A buffered HTTP/1 request is released before its handler runs, but a no-escape handler of `HttpEventServer` can run while its request still counts. A streaming one's head is released before its handler starts, and the rest as it is used. The buffered body of an HTTP/2 request is released when its handler is about to run, when the request is answered before that, or when its stream or connection ends; the request's header bytes count until its stream is removed. Queued bytes leave the queue when they are taken; what is not used of them then is input, which counts until it is used. What a stream or
connection holds is released when it ends for any reason. `heldRequestBytes()` reports the current total. `tests/cases/http-event/budget.ab` runs some of these cases, without the queue.

The steady-state HTTP path keeps only readable interest registered. A response
that fills the kernel send buffer enables writable interest exactly once, then
removes it after the pending output drains. Ordinary complete writes therefore
do not issue a poller-control syscall per request.

### Sharing a port on Linux

Run one event loop per **process**. Set `reusePort = true` on every listener,
including the first. Linux distributes new connections among the workers.
Requests on one keep-alive connection stay with the same worker. Each process
has its own heap and router state, so put shared data in a store all workers
can reach.

Save this as `worker.ab`. Each worker prints the port it bound.

```abla run driver=http-workers
import "abla/http"
import "abla/http/event"
import "abla/integer"
import "abla/io"
import "abla/net"
import "abla/process/arguments"

fun ping(request: HttpRequest): HttpResponse = httpJson("{\"ok\":true,\"id\":42}")

fun main: int {
    val port = processArgument(0).parseDigits() ?? return 1
    val router = httpRouter()
    router.get("/ping", ping)
    val server = httpEventServer(router, ipv4Loopback(port), reusePort = true)
    if (server.listenError() != 0) return 1
    println("${server.localPort()}")
    server.run()
}
```

Build once and start two workers on the same address. Wait for both to print
`8080` before sending requests.

```sh
ablac build worker.ab -o worker
./worker 8080 & first=$!
./worker 8080 & second=$!
```

`run()` watches SIGTERM for the process and drains that worker on shutdown.
Send it to **each** worker with `kill -TERM "$first" "$second"`, then
`wait "$first" "$second"`. Calling `run()` inside `thread` fails the compiler's
shared-global check on the shutdown state. Separate loops driven with
`step()` in threads do work, but they share one heap and can wait for each
other. On our test machine, with a small reply, four threads handled 1.8 times
the requests of one on efficiency cores and about the same as one on performance
cores, where four processes handled 3.0 to 3.7 times as many. A service with
routing, middleware and JSON, which allocates more, handled 1.2 times as many on
four efficiency cores but only 0.8 times on four performance cores, while four
processes handled 3.2 to 3.5 times as many. For more throughput, run one process
per core with `reusePort`.

On a Core i9-13900K with four CPUs for the workers and four for the loopback
client, the default build served 120,613, 234,020 and 419,577 requests/s
with one, two and four processes respectively. These are medians of three
four-second runs after one second of warm-up, with 64 keep-alive connections
each sending one `GET /ping` at a time. For this measurement only, we raised
`maximumRequestsPerConnection` from 1,000 to 10,000,000 to keep those
connections open throughout the run.

`httpEventServerHandler`, `tcpListenAddress`, `tcpListenIpv6` and `tcpListen`
also accept `reusePort = true`.

### Streaming responses

`abla/http/stream` supplies chunk encoders and decoders, gzip responses, and
Server-Sent Events framing. The base HTTP client transparently recognizes
complete chunked responses, including HTTPS replies.

```abla
import "abla/http/stream"
import "abla/io"

fun main {
    print(serverSentEvent("first line\nsecond line", "update", "7").encode())
    println("chunk: ${httpChunkEncode("hello").size} bytes")
}
// output:
// event: update
// id: 7
// data: first line
// data: second line
//
// chunk: 10 bytes
```

`sseResponseHead()` starts an event stream response, and `sseChunk(event)`
frames one event as a chunk. `httpGzipResponse(request, response, minimumBytes)`
compresses a response when the client accepts gzip, and
`httpChunkedResponse(chunks, status, headers)` renders a complete chunked response from an array of strings.

### A timer and Ctrl-C on the HTTP event loop

On Linux, use `run()` for automatic SIGTERM handling. For a periodic job
and Ctrl-C, drive the loop yourself. Watch both signals on the main thread.
`step(50)` waits up to 50 ms for I/O and returns the number of readiness
events. The watch does not interrupt that wait. Check a monotonic clock
even when the server is busy. Counting calls to `step` would make the timer
run faster under load.

```abla build
import "abla/http"
import "abla/http/event"
import "abla/io"
import "abla/net"
import "abla/process"

fun ping(request: HttpRequest): HttpResponse = httpText("ok")

fun main: int {
    val router = httpRouter()
    router.get("/", ping)
    val server = httpEventServer(router, ipv4Loopback(0))
    if (server.listenError() != 0) {
        eprintln("listen failed: ${server.listenError()}")
        return 1
    }
    val watch = watchSignals([signalInterrupt, signalTerminate])
    if (!watch.started) return 1
    println("http://127.0.0.1:${server.localPort()}/")
    var next = monotonicMilliseconds() + 1000
    while (watch.received(0) == 0) {
        server.step(50)
        if (monotonicMilliseconds() >= next) {
            eprintln("connections: ${server.activeConnections()}")
            next = monotonicMilliseconds() + 1000
        }
    }
    val status = server.drain()
    watch.close()
    status
}
```

Save as `ping.ab`, run `ablac run ping.ab`, visit the printed URL and press
Ctrl-C. `stop()` only starts the drain. `drain()` starts it if needed and
services outstanding connections until they close or the drain deadline
expires. A slow handler delays the timer and shutdown too. Keep each tick
short.

While editing, `ablac run --watch ping.ab` can apply a new body for `ping`
on the same port. Look for `applied: ping` on stderr. Test shutdown with
`ablac run ping.ab` or the built executable. Under `--watch`, Ctrl-C can
terminate the compiler before the server drains.

## HTTP upgrade behavior

HTTP responses now preserve explicit `Connection` and `Content-Length`
headers. The server frames the body, so a `Content-Length` must be the body's
size (a HEAD response's, and a 1xx, 204 or 304's, describe a body that is not
sent); one that is not, two of them, or a `Transfer-Encoding` on a whole body
refuse the response as an unsendable header does (`httpResponseFramingError`):
a plain 500 goes out instead, with one line on standard error. Otherwise the
bytes after the stated end would be read as the next response.
`httpChunkedResponse` frames its own body and refuses a caller's
`Content-Length` or `Transfer-Encoding`; `httpChunkEnd` leaves out trailers
that cannot be sent as they are. Status `101` emits neither a forced body length nor
`Connection: close`, allowing the TCP stream to transfer into the WebSocket
lifecycle. Ordinary HTTP responses retain their previous close-delimited
behavior.

## Deliberate boundaries

The raw `abla/net` facade remains Linux-specific so a libc-free binary never
silently acquires hosted dependencies; cross-platform programs select
`abla/net/hosted`. The bounded DNS client currently implements UDP A/AAAA with
compression pointers, but not DNSSEC, TCP fallback, IDNA, or a shared cache.
`abla/tls/pure` runs over the raw socket layer.
HTTP/2 is a default-on (https) client feature of `abla/http/async` and a server feature of `abla/http/event/tls` (both above); HTTP/3/QUIC, proxy negotiation, and automatic reconnection remain
separate protocols rather than implicit behavior in the HTTP/1.1 APIs.

## Tests and benchmark

The conformance suite covers IPv4/IPv6 TCP loopback request/response and EOF,
UDP loopback/source preservation, DNS wire fixtures, typed errors,
read/write deadlines, cooperative cancellation, epoll and hosted readiness,
graceful HTTP/WebSocket draining, gzip round trips, chunked framing,
persistent pipelining,
SSE encoding, backpressure paths, RFC handshake
vectors, masked and extended frames, invalid UTF-8/control frames, fragmented
live messages, ping/pong, routed parameters, replies, and close handshakes.

Run the codec microbenchmark with:

```sh
make benchmark-network
```

Recent reference runs completed 20,000 encode/decode round trips of 256-byte
binary frames in roughly 100-120 ms. This is a development baseline, not a
cross-machine performance guarantee.
