# Migrating to v0.2.80

v0.2.80 was never published: its changes ship in v0.2.81, and this page
keeps its name so that links to it still work. If you are coming from v0.2.79,
read this page and [the v0.2.81 page](migrating-to-v0.2.81.md). Where the
page says "from v0.2.80", read v0.2.81.

These changes close several ways that ordinary code, request input or a
dependency could get past a safety boundary. Most programs build and run
as before. This page lists every change that can stop a build or change
what a program does, each with code that hits it and the fix. The
[release notes](https://github.com/AndreBaltazar8/ablac/releases) list
everything else.

| Change | What you may see | Section |
|---|---|---|
| Raw-memory classes are trusted-only | `native.trust:` build error | [1](#1-raw-memory-classes-are-made-by-their-factories) |
| Region stores need the region's own object | `region.` build error | [2](#2-a-region-stores-only-into-its-own-objects) |
| `$html` URL and event-handler checks | build error, or `about:invalid#abla-unsafe-url` in the page | [3](#3-html-checks-urls-and-event-handlers) |
| HTTP servers refuse bad headers and framing | a `500` and one line on standard error | [4](#4-http-servers-refuse-headers-and-framing-they-cannot-send) |
| A dependency imports only its own files | build error in a dependency | [5](#5-a-dependency-imports-only-its-own-files) |
| Shared `is` arms are narrowed | nothing breaks | [6](#6-shared-is-arms-see-a-nullable-subject-as-not-null) |
| abla-postgres authentication and `sslMode` | connection refused, or TLS where there was none | [7](#7-abla-postgres-password-authentication-and-sslmode) |
| abla-one session ids leave the URL | nothing, unless you wrote your own host script or proxy | [8](#8-abla-one-session-ids-leave-the-url) |
| `memoryCheckpoint` and `memoryReset` are trusted-only | `native.trust:` build error | [9](#9-memorycheckpoint-and-memoryreset-are-trusted-only) |
| The runtime's own functions are for the standard library | `native.trust:` build error | [10](#10-the-runtimes-own-functions-are-for-the-standard-library) |
| `x86_64-windows` is the hosted Windows target | runtime-name build errors for a freestanding Windows program | [11](#11-x86_64-windows-is-the-hosted-windows-target) |
| `abla/llvm/orc` and `abla/llvm/aot` are trusted-only | `native.trust:` build error | [12](#12-ablallvmorc-and-ablallvmaot-are-trusted-only) |
| A descriptor number is no longer a connection | `native.trust:` build error from v0.2.81 | [13](#13-a-descriptor-number-is-no-longer-a-connection) |
| A standard-library file that isn't a module's entry can't be imported by its path or through a remap | `E_IMPORT_INTERNAL` or `E_IMPORT_REMAP_INVALID` | [14](#14-the-standard-librarys-own-files-are-not-imported-by-path) |
| `main` with parameters is refused | `main.parameters` build error, where the program crashed at start | [15](#15-main-takes-no-parameters) |
| Two declarations the built program would name alike are refused, and so is a kernel named `abla_…` | `symbol.lowered:` or `kernel.name:` build error | [16](#16-declarations-the-built-program-would-name-alike) |
| abla/kernel/cuda device memory is a launch-only view; addresses and argument lists are trusted-only | type errors or `native.trust:` build errors in CUDA host code | [17](#17-cuda-device-memory-is-a-launch-only-view) |
| `ByteBuffer.stageReserve` and the byte-lane address functions are trusted-only | `native.trust:` build error | [18](#18-bytebufferstagereserve-and-the-byte-lane-addresses-are-trusted-only) |
| The compile-time bridge needs `trusted.native`; compile-time sockets and TLS sessions are per-site handles | `compile.effect-denied:trusted.native`, or EBADF for a socket another site opened | [19](#19-compile-time-code-the-bridge-sockets-and-tls) |
| The toolchain's prebuilt objects come only from a trusted toolchain root | slower first builds of a raw compiler with no ABLA_SYSROOT | [20](#20-prebuilt-objects-come-from-the-toolchain-root) |
| `aesExpand` takes only AES key sizes; RSA-OAEP checks its hash size | a panic or a refusal for sizes that used to go through | [21](#21-aes-key-sizes-and-oaep-hash-sizes-are-checked) |
| A second free, or a free inside a block, stops the program | the program stops (SIGILL) where it went on | [22](#22-a-second-free-stops-the-program) |
| `ablac run` returns a program's exit status 2 as it is | no usage text after a program that exits 2 | [23](#23-ablac-run-and-exit-status-2) |

## 1. Raw-memory classes are made by their factories

`ByteBuffer`, `AesKey`, `AesGcmKey`, `RsaPrivateKey`, `Keccak`,
`LlvmOrcSession` and `LlvmOrcGeneration` hold state that their native code
trusts, such as an address, a size or a "closed" flag. Ordinary code could set that
state and make the native code write memory it doesn't own. Their
constructors and field writes are now trusted-only, as are
`cryptoWipeString` and `tlsWipe`, which could zero any string, including a
shared one.

Before, this built:

```abla error
import "abla/bytes"

fun main {
    val buffer = byteBuffer()
    buffer.staged = -16
    // error: native.trust:ByteBuffer.staged
}
```

Reading `buffer.stage` is refused the same way (`native.trust:ByteBuffer.stage`).
A buffer's appends write that string in place, so a copy of it held by a
program could change after it was taken. Use `stagedText()`, `piece(index)` or
`toText()` instead, which give the bytes as they are.

**Fix:** make these values with their factories (`byteBuffer()`,
`aesGcmKeyOwner()`, `keccakSha3(rate)` and the other functions of each
module), and change them with their own methods:

```abla
import "abla/bytes"
import "abla/io"

fun main {
    val buffer = byteBuffer()
    buffer.appendText("total ")
    buffer.appendInt(42)
    println(buffer.toText())
}
// output:
// total 42
```

To wipe a secret, wipe the buffer or key that holds it with its own
functions instead of `cryptoWipeString` on a string. Code that really
manages this memory itself has to be a `trusted fun`, and a dependency
that defines trusted code needs a grant line in your manifest
([packages.md](packages.md)).

The pure TLS library follows the same rule for the secrets it wipes:

- `TlsClient` and `TlsServer` keep their key pairs, secrets and tickets
  private, set only by their own functions;
- `Sha256Stream`, `TlsStoredTicket`, `TlsTicketState` and
  `TlsIdentityKeys` are made only by the library: use `sha256Stream()`,
  the session cache, the ticket keys and the identity loaders;
- an identity's `wipe()`, and a key generation, clear only strings the
  library made, so a `TlsIdentity` built by hand has nothing of yours
  wiped.

## 2. A region stores only into its own objects

Inside `region { ... }`, a region's object could be stored into an object
that came from outside the region, such as the result of `Map.get` or a
function's result, and so outlive the region. A store into a receiver or a
retaining argument now needs that object to be surely the region's own: made in the region by a
constructor, a literal, a lambda or a task, or returned by a function that
returns only such objects, and only from values that are themselves the
region's, scalars or strings. These are refused too:

- a store through an object constructed around one from outside the
  region: `Keeper(outer).keep(value)` stores into `outer`, so `Keeper(outer)`
  is not the region's own;
- a lambda made in the region storing its parameters out of it;
- a `for` loop variable over the region's array, including over
  `text.split(...)`, stored out of it.

Before, this built, and `keepers` kept a string freed with the region:

```abla error
import "abla/io"

class Keeper(val log: array<string>) {
    fun keep(value: string): void {
        this.log.append(value)
        return
    }
}

fun main {
    val keepers: Map<string, Keeper> = Map()
    keepers.set("k", Keeper([]))
    val n = region {
        val small = "region-" + "text"
        val target = keepers.get("k")
        if (target != null) target.keep(small)
        0
    }
    println("$n")
    // error: region.receiver-retention:Keeper.keep
}
```

**Fix:** let the region compute a scalar answer, and build and store what
must outlive it after the region:

```abla
import "abla/io"
import "abla/text"

class Keeper(val log: array<string>) {
    fun keep(value: string): void {
        this.log.append(value)
        return
    }
}

fun main {
    val keepers: Map<string, Keeper> = Map()
    keepers.set("k", Keeper([]))
    val words = region {
        "one two three".split(" ").size
    }
    val target = keepers.get("k")
    if (target != null) {
        target.keep("$words words")
        println(target.log[0])
    }
}
// output:
// 3 words
```

A region's result must be a scalar; see [regions.md](regions.md).

## 3. `$html` checks URLs and event handlers

A value from Abla in a URL attribute (`href`, `src`, `action`, ...) whose
scheme is `javascript:`, `vbscript:` or `data:` is now written as
`about:invalid#abla-unsafe-url`, however the scheme is spelled. A value
from Abla can no longer fill an event handler (`onclick`, ...) or an
iframe's `srcdoc`.

Before, this built and wrote the expression into the handler:

```abla error
import "abla/html"

fun button(code: string): Html = $html <button onclick={code}>Go</button>
// error: an Abla expression cannot fill the event handler attribute onclick
```

**Fix:** write the handler in the template and pass data through a
`data-` attribute. A URL that may come from a user keeps working when it
is `http:`, `https:` or relative, and is neutralised otherwise:

```abla
import "abla/html"
import "abla/io"

fun button(id: string): Html =
    $html <button data-id={id} onclick="pick(this.dataset.id)">Go</button>

fun link(target: string): Html = $html <a href={target}>Open</a>

fun main {
    println(button("7").render())
    println(link("/docs").render())
    println(link(" JavaScript:alert(1)").render())
}
// output:
// <button data-id="7" onclick="pick(this.dataset.id)">Go</button>
// <a href="/docs">Open</a>
// <a href="about:invalid#abla-unsafe-url">Open</a>
```

The ways past these checks are explicit:

- `ablaHtmlTrustedAttribute(name, value)` writes one attribute without
  them (the old `HtmlAttribute(name, value, "", true)` no longer
  compiles: the fourth argument is an exemption only `abla/html` makes);
- `ablaHtmlRaw(markup)` inserts markup as it is (a raw node built with
  the `Html` constructor is written as escaped text, and left out inside
  `script` and `style`).

An attribute with a source quote (`ablaHtmlLiteralAttribute`) is checked like
any other value from Abla; only attributes written in the `$html` source are
authored. Use these ways past only for values your program wrote or fully checked. See
[subparsers.md](subparsers.md#urls-and-event-handlers).

## 4. HTTP servers refuse headers and framing they cannot send

The HTTP servers (`serveHttp`, the event and HTTPS servers, chunked
responses and HTTP/2) wrote response headers as the program gave them, so
request input in a header could add headers or a second response. They
also sent a `Content-Length` or `Transfer-Encoding` the program set, so a
wrong one made the client read the rest of the body as the next response.
A response is now refused when:

- a header name is empty or not a token, or a value has CR, LF or NUL;
- a `Content-Length` is not the body's size, or there are two;
- it has a `Transfer-Encoding` header (the server frames the body).

A refused response is sent as a plain `500`, without its headers or body,
and one line goes to standard error. A HEAD response's `Content-Length`,
and a 1xx, 204 or 304's, is not compared. `httpChunkedResponse` refuses
framing headers from the caller, and a trailer that can't be sent closes
the chunked connection or resets the HTTP/2 stream.

```abla
import "abla/http"
import "abla/io"
import "abla/text"

fun main {
    val next = "/home\r\nSet-Cookie: admin=1"
    val redirect = HttpResponse(302, [HttpHeader("Location", next)], "")
    println("${httpResponseFieldsError(redirect.headers) != ""}")
    val sized = HttpResponse(200, [HttpHeader("Content-Length", "5")], "hi")
    println("${httpResponseFramingError(sized) != ""}")
    println("${HttpResponse(200, [], "hi").render().contains("Content-Length: 2")}")
}
// output:
// true
// true
// true
```

**Fix:** check a value from the request before you put it in a header, so
the user gets your own error rather than a `500`. Let the server write
`Content-Length` and `Transfer-Encoding`: leave them out of your headers. To
find refused responses, look for the server's line on standard error.

## 5. A dependency imports only its own files

A dependency could compile a file from anywhere on the build machine as
its own source: by an absolute import path, by `../` climbing out of its
copy, or through symbolic links. A module inside a dependency
(`.abla/packages/<name>/source` or `vendor/<name>`) may now import by path
only files under its own copy, judged on the path it wrote and on where
any link really leads (a loop, or more than 40 links, is refused). It can
still import other packages by name and the standard library. Your own
project's modules are not affected.

```abla fragment
// Inside a dependency: refused from v0.2.81
import "/home/me/shared/util.ab"
import "../../other-package/src/util.ab"

// Fix: a file of the same package, or the other package by name
import "util.ab"
import github("owner/other-package")
```

**Fix:** a package that needs another package's files names that package
as a dependency and imports it by name. A sibling path in your own
project, such as `import "../../abla-postgres/src/postgres.ab"`, still
works.

## 6. Shared `is` arms see a nullable subject as not null

An arm shared by several `is` patterns now treats a nullable subject as not
null, as a single `is` arm already did. Code that built before still builds and does
the same thing; code that needed a `!!` or a separate arm per class can drop
it:

```abla
import "abla/io"

sealed interface Shape {
    fun area(): int
}

class Rectangle(val width: int, val height: int) : Shape {
    fun area(): int = width * height
}
class Dot : Shape {
    fun area(): int = 0
}

fun describe(shape: Shape?): string = when (shape) {
    is Rectangle, is Dot -> "area ${shape.area()}"
    null -> "no shape"
}

fun main {
    println(describe(Rectangle(2, 5)))
    println(describe(null))
}
// output:
// area 10
// no shape
```

An arm that shares its body with `null` (`is Dot, null -> ...`) is still
not narrowed. See [language.md](language.md#interfaces).

## 7. abla-postgres: password authentication and `sslMode`

The [abla-postgres](https://github.com/AndreBaltazar8/abla-postgres)
package changes three defaults in the same release:

- **Password and MD5 authentication need a verified server.** A server
  whose `pg_hba.conf` says `password` or `md5` asks the client for the
  password itself, or for its MD5, and so can anyone who answers in its
  place. The client now answers only under `sslMode` `verify-ca` or
  `verify-full`, and otherwise refuses with an error that says so.
  SCRAM (`scram-sha-256`, PostgreSQL's default since version 14) never sends the password and is
  not affected.
- **`sslMode` defaults to `prefer`** (it was `disable`), as libpq's: with
  the `tls` subpath added, the client asks every server for TLS and uses
  it when offered.
- **A query's rows are bounded** by `maximumResultBytes`, 256 MiB by
  default: a larger result fails with an error naming the option, and the
  connection closes.

```abla fragment
// Best: move the server to scram-sha-256, or verify it.
val config = PgConfig("db.internal", 5432, "app", "app", password,
    sslMode = "verify-full", sslRootCert = "/etc/ssl/db-ca.pem")

// The old behaviour, for a trusted network only:
val legacy = PgConfig("127.0.0.1", 5432, "app", "app", password,
    passwordAuthentication = "always", sslMode = "disable")
```

`POSTGRES_PASSWORD_AUTHENTICATION` and `POSTGRES_SSLMODE` set the same
options from the environment. Code that rebuilds a `PgConfig` field by
field must copy the new fields too, or they reset to their defaults.

## 8. abla-one: session ids leave the URL

A live session id works like a password for its session. abla-one's page
used to send it as `?s=` in URLs, which proxies and access logs record.
It now sends it in an `X-One-Session` header (`/one/upload`,
`/one/cookies`) and as a `one-session.<id>` WebSocket subprotocol beside
`one-live` (`/one/live`). For one release the server still reads `?s=`
from earlier host scripts.

**Fix:** nothing, if you use abla-one's own host script. Otherwise:

- a proxy in front of the server must pass `X-One-Session` and
  `Sec-WebSocket-Protocol` through;
- a recovery store's `upload` reads the session with
  `oneLiveRequestSession(request)` instead of from the query;
- a host script of your own sends the header and the subprotocol, not
  `?s=`.

abla-one's web backends also stop a link to a `javascript:`, `vbscript:`
or `data:` URL (it opens nothing), and leave out a style value that could
end its rule, as `$html` does in [section 3](#3-html-checks-urls-and-event-handlers).

## 9. `memoryCheckpoint` and `memoryReset` are trusted-only

`memoryReset(checkpoint)` frees everything allocated since
`memoryCheckpoint()`, whether or not other values still use it. Nothing
checks that, so these two are now trusted-only, as the other raw-memory
functions are: a call from code that isn't trusted is a build error.

Before, this built:

```abla error
import "abla/memory"

fun main {
    val checkpoint = memoryCheckpoint()
    // error: native.trust:memoryCheckpoint
}
```

**Fix:** scope the allocations with `region { ... }`, which frees the same
memory when the block ends and checks at compile time that nothing from
inside is still reachable ([regions.md](regions.md)):

```abla
import "abla/io"

fun total(count: int): int {
    val values: array<int> = []
    for (index in 0 until count) values.append(index)
    var sum = 0
    for (value in values) sum += value
    sum
}

fun main {
    val sum = region { total(100) }
    println("$sum")
}
// output:
// 4950
```

Code that manages this memory itself, such as an allocator, keeps the
calls inside a `trusted fun`.

## 10. The runtime's own functions are for the standard library

The functions of the runtime's modules (`abla/runtime/...`, the
`runtime...` and `__abla...` names) do what the runtime needs: allocate,
free, reset and reuse memory without the checks ordinary code relies on.
Code outside the standard library, a dependency's included, could call
them. A call to one, or a reference to one as a value, is now
`native.trust:<name>` unless it is in a trusted function. An
`import "abla/runtime/..."` still builds; only its functions are refused.

Before, this built:

```abla error
import "abla/io"
import "abla/runtime/memory"

fun main {
    println("${runtimeMemoryLiveBytes()}")
    // error: native.trust:runtimeMemoryLiveBytes
}
```

**Fix:** use `abla/memory`, which has the same calls under the
`memory...` name: `runtimeMemoryLiveBytes` becomes `memoryLiveBytes`, and
likewise `Collect`, `Limit`, `HeapStat`, `SetLimit`,
`SetCollectionGrowth`, `SetFreeBlockLimit`, `SetManualCollection`,
`SetBackgroundFree`, `SetGcWorkers`, `SetStress`, `SetStressStride` and
`SetTrace`:

```abla
import "abla/io"
import "abla/memory"

fun main {
    val live = memoryLiveBytes()
    println(if (live >= 0) "measured" else "unknown")
}
// output:
// measured
```

`memoryCheckpoint`, `memoryReset` and `memoryDebugHold` stay
trusted-only; use `region { ... }` instead of a checkpoint
([regions.md](regions.md)). The runtime functions with no `abla/memory`
form are for code that keeps the runtime's invariants itself, inside a
`trusted fun`; a dependency that does this needs a grant line in your
manifest ([packages.md](packages.md)).

## 11. `x86_64-windows` is the hosted Windows target

`--target x86_64-windows` used to build a freestanding program: its own
`abla_start` entry, with no runtime and no standard library. It now
builds a hosted program (the Abla runtime and the standard library over
`kernel32`), as `aarch64-windows` does on ARM64 and as the Windows
compiler does for itself. The freestanding target is now
`x86_64-windows-freestanding`. The old hosted name,
`x86_64-windows-hosted`, still works for a while as another name for
`x86_64-windows`.

A freestanding program built with the old name now stops with errors
about runtime names such as `__ablaRuntimeFree`, or links against an
entry point it does not define.

**Fix:** build a freestanding program with
`--target x86_64-windows-freestanding`. Change
`--target x86_64-windows-hosted` to `--target x86_64-windows` in scripts
and `abla.toml` files before the alias goes away.

## 12. `abla/llvm/orc` and `abla/llvm/aot` are trusted-only

`abla/llvm/orc` compiles and runs native code inside your program, and
`abla/llvm/aot` hands LLVM objects to native code that frees them. That
is the same power as an `extern:"c"` declaration, which already needs
trusted code. But these modules could be used from ordinary code, and a
dependency could use them without the grant its own `extern:"c"` needs.
Their functions are now trusted-only, and their raw LLVM declarations are
private to the modules.

Before, this built:

```abla error
import "abla/llvm/orc"

fun main {
    val session = llvmOrcCreateSession()
    // error: native.trust:llvmOrcCreateSession
}
```

**Fix:** keep the JIT code inside a `trusted fun`, which says that this
code runs native code on purpose:

```abla fragment
import "abla/llvm/orc"

trusted fun runGenerated(text: string): int {
    val session = llvmOrcCreateSession()
    val generation = session.addText("generated", text)
    // ... look up and call what the text defines ...
    session.close()
    0
}
```

A dependency that uses either module needs the same grant line in your
manifest as one with `extern:"c"` code ([packages.md](packages.md)):

```toml
[dependencyCompileCapabilities]
my-jit-package = ["trusted.native"]
```

## 13. A descriptor number is no longer a connection

A connection, listener, socket or poller owns its operating-system
descriptor, and only its owner should close or write to it. Ordinary
code could wrap any descriptor number in one of these classes, or pass a
number to the `abla/sys` functions that take a `descriptor: int`, and so
close or write to a socket or file that another part of the program
owns. From v0.2.81, these need trusted code:

- building `TcpConnection`, `TcpListener`, `UdpSocket`, `SocketPoller`,
  `UnixListener`, `UnixConnection` or `DeviceConnection` from a number;
- the same for `HostedTcpConnection`, `HostedTcpListener`,
  `HostedUdpSocket` and `HostedSocketPoller`;
- building `SecureDirectory`, `SecureFile`, `FileEvents`, `SignalWatch`,
  `LinuxFileDescriptor`, `FileLock` or `LinuxInput` from a number
  (`linuxStandardInput()` gives standard input's reader, and
  `linuxStandardInputDescriptor()` its descriptor);
- building `HostSocket`, the socket type of the `ablaHostNet` functions,
  from a number, at run time or in `#` code. Use the one that
  `ablaHostNetConnect`, `ablaHostNetListen`, `ablaHostNetAccept`,
  `ablaHostNetUdpBind` or `ablaHostNetPollerCreate` returns;
- building `TlsSession` or `TlsServerSession` (get them from
  `tlsSessionClient` and `tlsServerSession`) or `LinuxRunningPipeline` (from
  `linuxPipelineStart`) from a number;
- 33 standard-library functions and methods that take a bare descriptor number,
  including `tlsSessionClient`, `tlsServerSession`, `httpAsyncPlainRead`,
  `linuxReadSize`, `linuxFileSync`, `linuxTcpAcceptDescriptor`,
  `socketPeerAddress`, `linuxSocketAddress`, the `linuxSocketTimeout`
  functions, `webSocketServerReceive` and the servers' `allocateSlot`. The
  full list is tools/descriptor-trusted-only.tsv in the source tree; the
  poller functions (`watchDescriptor`, `modifyDescriptor`,
  `unwatchDescriptor`, `linuxPollSocket`) stay open, since they only change
  or ask what the caller's own poller watches.

`LinuxCommand.capture` takes only a timeout now. To end a capture early on a
signal, pass the `SignalWatch` you own to `captureInterruptible(timeout, watch)`
(abla/process/signal) instead of its descriptor.

Writing **any** field of one of these classes, not only `descriptor`, also
needs trusted code. The error names the class and the field, such as
`native.trust:TcpConnection.descriptor`.

From v0.2.81, a WebSocket TLS backend's `start` takes a
`WebSocketServerTlsSocket`, which only the server makes from the connection
it accepted, instead of a descriptor number. This one is a type change, so
code that sets `WebSocketServerTls.start` itself must take the new type; the
backends the standard library makes (`webSocketServerTlsPem` and the
others) need no change. Building a `WebSocketServerTlsSocket` yourself
is a `native.trust:` error. The `ablaHostNet` functions change type in
the same way: they take and return a `HostSocket`, so passing a plain
number is a type error, and a check for a failed open changes from
`< 0` to `.ok()`.

This covers 56 classes and functions. From v0.2.81 each use of one outside
trusted code is an error. 53 of them exist in v0.2.79, which accepts them
without a warning, so code coming from v0.2.79 meets the error the first
time it is built. The other three, `HostSocket`,
`WebSocketServerTlsSocket` and `LinuxCommand.captureWithInterrupt`, are new
and have the rule from the start:

```abla fragment
// errors from v0.2.81, accepted by v0.2.79 without a warning
// error[E_SEMANTIC]: native.trust:TcpConnection
var connection = TcpConnection(this.descriptor)
val result = connection.writeCompact(this.output, this.outputOffset)
// error[E_SEMANTIC]: native.trust:TcpConnection.descriptor
connection.descriptor = -1
```

The first error's `help:` names a replacement where there is one:

```text
help: a descriptor number is a capability: get a TcpConnection from tcpConnect or TcpListener.accept, keep that one, and give the number back with release(); to use a number from elsewhere, use a small trusted wrapper that owns it
```

**Fix:** keep the connection itself, not its number, and use it in place.
An event loop that kept `array<int>` slots keeps `array<TcpConnection>`.
A connection is affine, so a slot's connection is moved out and put back:

```abla fragment
val result = this.connection.writeCompact(this.output, this.outputOffset)
```

To hand the descriptor to code that really needs the number, such as a
C library, call `release()`, which returns it and leaves the connection
empty, so dropping it no longer closes the descriptor. Adopting a number
back into a connection stays trusted-only.

For some of these functions, such as `tlsSessionClient` (a TLS session you
poll yourself) and `linuxReadAtDescriptor`, the help names no replacement.
Call them from a small trusted wrapper: one
`trusted fun` that opens the connection or file, owns it until it is done,
and returns only the result. [tls.md](tls.md#tlssession-a-client-over-a-socket-you-poll-yourself)
has a complete one.

A program writes its own trusted functions freely. A **package** that
defines one needs the `trusted.native` grant from the program that uses it,
in the root project's `abla.toml`:

```toml
[dependencyCompileCapabilities]
my-driver = ["trusted.native"]
```

Without it, the build stops with `E_PACKAGE_TRUSTED_DENIED`:

```text
error[E_PACKAGE_TRUSTED_DENIED]: dependency 'my-driver' defines trusted or extern code ('handshakeWith' at .abla/packages/my-driver/source/src/driver.ab:1) without a grant; to allow it, add to the root manifest 'abla.toml' under [dependencyCompileCapabilities]: my-driver = ["trusted.native"]
```

Give it only to packages you trust: their trusted and `extern` code can reach
raw memory and make system calls, so this rule no longer limits what that code does with a descriptor.
[packages.md](packages.md#trusted-and-extern-code-in-a-dependency) says
what else the grant allows.

## 14. The standard library's own files are not imported by path

A file of the standard library that isn't a module's entry (the files a
module splits its work into) could be imported by its path, absolute or
relative, or through an `[imports]` remap, and its declarations were then
the program's to call. Such an import is now `E_IMPORT_INTERNAL`
(`E_IMPORT_REMAP_INVALID` for a remap).

**Fix:** import the module by name (`import "abla/crypto/bignum"`), and use
what its entry exports. The library's own tests build with
`--stdlib-internals`, which is not meant for programs.

## 15. `main` takes no parameters

`fun main(args: array<string>)` built, but the platform calls `main` with
no arguments, so the program crashed before its first line. It is now
refused with `main.parameters`, and the editor offers the fix.

**Fix:** read the arguments with `processArgument(index)` (index 0 is the
first argument) and `processArgumentCount()` from abla/process/arguments.

## 16. Declarations the built program would name alike

The built program names an extension `fun T.n` as `extension_T_n` and a
class's method `C.m` as `C_m`. A function spelled like one of those, or two
names that split differently around `_` (`Pair_box.size` and
`Pair.box_size`), became one function, and every call silently went to one
of them. Each later such declaration is now refused with `symbol.lowered:`
and both names; so is a function shaped like a lambda's built name
(`lambda_<n>_<n>_<n>`). A `@kernel` entry whose name starts with `abla_`
is refused with `kernel.name:`, since those names are the compiler's.

**Fix:** rename one of the two declarations.

## 17. CUDA device memory is a launch-only view

`CudaKernelMemory.floats()`, `words()`, `halves()` and `raw()` gave a
`KernelF32Buffer` (and the like) holding a device address. Host code and
`kernelRunCpu` could then use it as host memory. They now give
`CudaKernelF32View`, `CudaKernelU32View`, `CudaKernelU16View` and
`CudaKernelU8View`, which are launch arguments only:
`CudaKernelArguments.buffer` and `.buffers` take them, and
`at(offset, count)` gives a checked part of one. A buffer's or view's
`address` is for trusted code, and so is building a `CudaKernelArguments`
or appending to its words by hand.

**Fix:** pass the view to the launch, and build arguments with
`cudaKernelArguments()` and its `buffer`, `buffers`, `integer` and `float`
builders. Launch call sites that already did so are unchanged. Copy
results back to the host with `device.download(memory, data)`, not
through a buffer.

## 18. `ByteBuffer.stageReserve` and the byte-lane addresses are trusted-only

`ByteBuffer.stageReserve` (it returns the stage's address),
`u8x16LoadAddress` and `u8x16.storeAddress` are now trusted-only
(`native.trust:`). `ablaSimd_get_<T>` and `ablaSimd_with_<T>` are private
to abla/simd.

**Fix:** use `ByteBuffer`'s checked appends, and `fromBytes`, `.get` and
`.with` for lanes.

## 19. Compile-time code: the bridge, sockets and TLS

- A program's `#` code that calls the compiler bridge
  (`ablaCtBridgeInvoke`, abla/compiler/bridge) directly now needs
  `trusted.native`, and a network scope never grants it:
  `compile.effect-denied:trusted.native`. Use the documented compile-time
  APIs instead.
- abla/platform/host's network functions take and return a `HostSocket`
  instead of a descriptor number. Its constructor is trusted-only, as
  section 13 says. At compile time a handle from another site,
  or one already closed, fails like a bad descriptor (EBADF), and a site's
  sockets are closed when it ends.
- A `#` site reaches only the TLS connections and listeners it opened
  itself: keep a session inside the site that uses it.

## 20. Prebuilt objects come from the toolchain root

When `ABLA_SYSROOT` was not set, a compiler used to read the prebuilt
objects the toolchain ships (the `--fast` runtime, the release collector
and the stdlib discovery records) from the working directory. Now they
come only from `ABLA_SYSROOT` (an explicit `.` included), the toolchain
beside the compiler, or the directory of a configured `ABLA_STDLIB`.
Without any of these, the build makes those objects itself (a slower first
build). The `ablac` launcher and installs are unchanged.

## 21. AES key sizes and OAEP hash sizes are checked

- `aesExpand` panics for a key that is not 16, 24 or 32 bytes (other sizes
  gave a schedule of no AES size, or divided by zero), and uses hardware
  rounds only where the CPU has them.
- `AesGcmState`'s constructor is trusted-only, and a dropped state is
  wiped and freed.
- `cryptoAllocate` panics on a negative size.
- `rsaEncryptOaep` and `rsaDecryptOaep` refuse a hash size that is not
  the hash's own output size.

**Fix:** pass the real key and hash sizes.

## 22. A second free stops the program

The runtime's heap (on Linux and macOS, and the static C library's `free`)
and the tracked allocations (`ablaUnsafeFree`) now stop the program
(SIGILL) on a second free of a block or a free of an address inside one.
Before, such a free went on and corrupted later allocations. Only trusted
code can free by hand. A program that stops here has a bug to fix in that
code.

## 23. `ablac run` and exit status 2

`ablac run` and `run --built` printed the usage after a program that exited
with status 2, as if `ablac` had refused its command line. They now return
the program's status as it is. A script that looked for the usage text to
spot a status 2 should read the exit status.
