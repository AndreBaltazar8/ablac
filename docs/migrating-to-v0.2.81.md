# Migrating to v0.2.81

This page is for changes in v0.2.81 that can stop a build or change what a
program does. More are added as they land, so it isn't a complete list yet.
The [release notes](https://github.com/AndreBaltazar8/ablac/releases) cover
the release.

v0.2.80 was never published. If you are coming from v0.2.79, you need
[the v0.2.80 page](migrating-to-v0.2.80.md) as well as this one.

| Change | What you may see | Section |
|---|---|---|
| A descriptor number is no longer a connection | `native.trust:` build error | [Descriptor numbers](#descriptor-numbers-need-trusted-code) |
| `by lazy` values, and class bodies may now declare lazy vals | nothing breaks | [1](#1-by-lazy-and-class-bodies-may-now-declare-lazy-vals) |
| HTTP/1.1 servers read request heads of at most 16 KiB by default, and frame some requests more strictly | a 400 or a closed connection for requests that were served before | [2](#2-http11-servers-16-kib-heads-and-stricter-framing) |
| WebSocket servers close a connection that breaks the protocol with its RFC 6455 close code, and `readMessage` closes on text that is not UTF-8 | a 1002, 1007 or 1009 close where a 1000 came before; an invalid text message ends the connection | [3](#3-websocket-protocol-errors-close-with-their-code) |
| An IPv4 address with a leading zero in an octet is refused; an IPv6 address may end in dotted IPv4 | an invalid address for text such as `192.168.001.001` | [4](#4-ipv4-octets-with-a-leading-zero-are-refused) |
| `Path.fileLock` does not lock through a link and creates a new lock file as mode 600 | a lock on a link path now fails, and other users can no longer open a new lock file | [5](#5-pathfilelock-does-not-follow-a-link-and-creates-mode-600) |
| A command with an environment name that is empty or holds `=` refuses to start | `run()` gives -22 where it ran with another variable set | [6](#6-an-environment-name-that-is-empty-or-holds--is-refused) |
| A command with a NUL byte anywhere refuses to start; a relative redirect path is read in the command's directory; the PATH search passes over directories | `run()` gives -22, or a redirect opens another file | [7](#7-process-commands-nul-bytes-redirects-and-path) |
| `Path.copyTreeTo` copies a link as a link and keeps file modes, and refuses overlapping or unsafe copies | links in the copy where files were, or -1 | [8](#8-pathcopytreeto-copies-links-as-links) |
| `Path.removeTree` stays on the path's filesystem and refuses `/`, `.`, `..` and systems without directory-relative calls | `false`, with a mount point inside left in place | [9](#9-pathremovetree-stays-on-its-filesystem) |
| Certificates, private keys and PKCS#12 files are read strictly; `anyExtendedKeyUsage` alone is not TLS server or client use | a TLS handshake or a key load that used to succeed fails | [10](#10-certificates-and-keys-are-read-strictly) |
| HTTP/2 servers and clients refuse what RFC 9113 and RFC 9110 forbid | a stream error, or a response the client refuses | [11](#11-http2-stricter-framing) |
| A truncated DNS reply is asked again over TCP; the async resolver fails it | a lookup over TCP, or `dns answer truncated` from `DnsAsyncResolver` | [12](#12-a-truncated-dns-reply) |
| Compile-time authority comes from the entry's nearest `abla.toml`, also for a relative entry outside the working directory, and an invalid manifest stops the build | `compile.effect-denied:` where a grant was taken from another manifest, or `E_PACKAGE_MANIFEST` | [13](#13-compile-time-authority-from-the-entrys-manifest) |
| `package update` refuses a dependency whose modules import outside it, as the build already did | `E_PACKAGE_IMPORT_OUTSIDE` from `package update` | [14](#14-package-update-refuses-imports-out-of-a-dependency) |
| A prepared package copy is used only when the lock has its row and the copy's markers are the row's; `serve` and `--emit-llvm` install the locked packages first | a build that used a copy with no lock row stops at the import; an edited copy is installed again | [15](#15-a-prepared-package-copy-is-read-only-as-the-lock-describes-it) |
| A build whose imports are already refused runs none of the program's own compile-time code | only the import errors, without what a subparser handler or `#compiler.transform` reported after them | [16](#16-a-refused-build-runs-none-of-the-programs-compile-time-code) |
| Regions find more calls that keep a value made in the region | `region.call-retention:`, `region.receiver-retention:` or `region.parameter-retention:` for code that built before | [17](#17-regions-find-more-calls-that-keep-a-value) |
| A streaming route's handler hears `onAbort` at most once, and not for an abort it asked for itself; `streamStep` is false after `onAbort` | cleanup that ran in `onAbort` after the handler's own `abort` step no longer runs, and a `streamStep` for an aborted exchange returns false | [18](#18-onabort-at-most-once-and-not-for-the-handlers-own-abort) |
| A field read on a resource that is a temporary of an `if`, `when`, block, `??` or function value, and `.size` of a temporary array or map of resources, drop it at the end of the statement | a `drop` with an effect runs once for each such temporary, where it did not run | [19](#19-a-resource-read-through-a-temporary-is-dropped) |
| A `$regex` pattern over 16384 bytes, and an expression of more than 10000 binary operators (450 in the browser compiler), are refused; a chain of prefix operators counts against the nesting limit | `E_SUBPARSER_FAILURE` or `E_PARSE_NESTING` for code that built before, which no code written by hand comes near | [20](#20-new-limits-a-regex-pattern-an-expressions-operators-and-a-chain-of-prefix-operators) |
## Descriptor numbers need trusted code

From v0.2.81, 56 standard-library classes and functions that wrap or take an
operating-system descriptor number can be used only from trusted code. Any
other use is an error:

```abla error
import "abla/sys/linux/net"

fun main {
    // error: native.trust:TcpConnection
    val connection = TcpConnection(-1)
}
```

Writing any field of one of these classes also needs trusted code, and has
an error of its own:

```abla error
import "abla/sys/linux/net"

fun main {
    var connection = closedTcpConnection()
    // error: native.trust:TcpConnection.descriptor
    connection.descriptor = -1
}
```

53 of the 56 are in v0.2.79, which accepts these uses without a warning. The
other three, `HostSocket`, `WebSocketServerTlsSocket` and
`LinuxCommand.captureWithInterrupt`, are new. `LinuxCommand.capture` takes only
a timeout now: pass a `SignalWatch` to `captureInterruptible` to end a capture
on a signal.

**Fix:** keep the connection, file or other value that the opening function
returns, or put the use in a small trusted wrapper. A package that defines its
own wrapper also needs the `trusted.native` grant.
[Section 13 of the v0.2.80 page](migrating-to-v0.2.80.md#13-a-descriptor-number-is-no-longer-a-connection)
says what is covered and shows the fixes. It also covers two related type
changes, to `HostSocket` and `WebSocketServerTls.start`.

## 1. `by lazy`, and class bodies may now declare lazy vals

`val name: T by lazy { body }` is new ([language.md](language.md#lazy-values-by-lazy)):
the body runs at the first read, once (also when threads read it first at
the same time), and the value is kept. It is written at top level or in a
class body, and **class bodies may now declare lazy vals**: until v0.2.80 a
class body held methods only. That is the one addition there: any other
property in a class body is still `E_PARSE_CLASS_MEMBER`.

```abla
import "abla/io"

class Request(val raw: string) {
    val words: array<string> by lazy { [raw + "-a", raw + "-b"] }
}

fun main {
    println(Request("x").words[1])
}
// output:
// x-b
```

A program that declares its own `lazy` keeps it: a top-level `by lazy` then
calls that one, as any `by` does, and the standard library's isn't loaded
(a class body's lazy property then needs it, and fails to build).

## 2. HTTP/1.1 servers: 16 KiB heads, and stricter framing

The HTTP/1.1 servers (`httpServe`, `abla/http/event`, HTTP/1.1 on
`abla/http/event/tls`, and the WebSocket servers' upgrade requests:
`serveWebSockets`, `serveWebSocketOnce`) now take a request head of at most
**16 KiB** by default, as Node's server does, instead of 64 KiB. The same limit applies
to each chunk-size line (with its extensions) and to a chunked request's
trailer section. A larger request is refused. A server that takes longer
heads sets the limit itself: `HttpServeOptions(maximumHeaderBytes = 65536)`,
or the second argument of `HttpEventServerOptions`.

These requests are now refused (400, then the connection closes), because
a proxy in front of the server may read them differently:

- a second `Content-Length` field, even one with the same value;
- a tab after `chunked` in `Transfer-Encoding` (spaces are still allowed, and so is whitespace before it);
- a space or tab after the `;` of a chunk extension (`5; name=value`).

## 3. WebSocket protocol errors close with their code

A WebSocket peer that breaks the protocol now gets the close code RFC 6455
7.4.1 gives it, from all three servers (`readMessage` and the blocking server,
`abla/websocket/event`, `abla/websocket/server`): 1009 for a frame or message
over the limit, 1007 for text or a close reason that is not UTF-8, and 1002
for the rest. Before, the blocking server closed such a connection with 1000.

`readMessage` itself now fails the connection when it reads a protocol error.
For a text message that is not UTF-8 it sends 1007 and closes the
connection, then returns the message with `available` false and its error as
before. A handler that used to read on after such a message now finds the
connection closed. A client also refuses a masked frame from its server
(RFC 6455 5.1).

## 4. IPv4 octets with a leading zero are refused

A numeric IPv4 address (`ipv4SocketAddress`, every IPv4 connect, bind and
send, and a literal host given to the resolver) may no longer write an octet
with a leading zero: `010.0.0.1` or `192.168.001.001` is now an invalid
address, where it was read as decimal before. Some readers (`inet_aton`,
`ping`, many URL parsers) take a leading zero as octal, so the same text named
another address for them (10.0.0.1 here, 8.0.0.1 there). Write each octet
without leading zeros (`0` itself is fine).

An IPv6 address may now end in a dotted IPv4 address, as RFC 4291 allows:
`::ffff:192.0.2.1` and `64:ff9b::192.0.2.33` are valid, with the same IPv4
rules for the dotted part.

## 5. `Path.fileLock` does not follow a link, and creates mode 600

`path("app.lock").fileLock()` opened its file with `O_WRONLY | O_CREAT` and mode
0666: when `app.lock` was a symbolic link, the lock was taken on whatever the link
named (a dangling link even created its target), and a lock file the call created was
open to every user (mode 666 minus the umask, 644 with the usual one). It now opens the
file without following a link, so a lock path that is a link gives a `FileLock` with a
negative `descriptor`, and it creates the file for its owner only (mode 600).

If you lock a path that is a link, lock the file it names instead. A lock file that other
users have to open must be given its mode by the program that creates it (a `chmod` of the
file, or create it before the first `fileLock`): an existing file keeps its mode.

## 6. An environment name that is empty or holds `=` is refused

`command("true").environment("A=B", "x")` set the variable A to `B=x`, and an empty name
set nothing that was meant. The call now sets nothing and the command refuses to start:
`run()` and `start()` give -22, as they do for a NUL byte in an argument. A value that holds
`=` is still set as given (`environment("A", "x=y")`). Pass the name without the `=`.

## 7. Process commands: NUL bytes, redirects and PATH

A NUL byte in an argument, an environment name or value, a removed name, the
working directory or a redirect path used to cut that string short when the
command started, so the command ran with only what came before it. Such a
command now refuses to start: `run()`, `execute()` and `capture()` give -22,
`start()` a negative process id, and a pipeline a launch error. Pass each
string without NUL bytes.

A command with a working directory (`.directory(...)`) now opens its redirects
(`input`, `output`, `errors`) after changing to that directory, so a relative
redirect path names a file there. Give an absolute path to keep naming a file
of the parent's directory.

A command found through `PATH` must be a regular file: a directory of the same
name in an earlier `PATH` entry is passed over, as `execvp` does, where the
start failed with 127 before.

## 8. `Path.copyTreeTo` copies links as links

`copyTreeTo` followed every symbolic link in the source and gave new files the
umask's modes. It now copies a link as a link holding the same target (as
`cp -a` does), and each file with its mode. Pass `followLinks = true` to copy
what a link names instead:

```abla fragment
val copied = path("site").copyTreeTo(path("out"), followLinks = true)
```

The copy now fails (-1) where it used to go on: a destination that is the
source, lies inside it or holds it; a file copied onto itself or a hard link
to it; a pipe, device or socket; a tree more than 256 directories deep; a link
in the destination where a file or directory goes; and any open, read or write
that fails (a failed read counted as an empty file before).

## 9. `Path.removeTree` stays on its filesystem

`removeTree` no longer enters a directory on another mount than the path's (a
mount point inside the tree, a bind mount included). It leaves that directory
and returns `false`. It also refuses, removing nothing, `/`, a path whose last
part is `.` or `..`, a directory whose mount it cannot tell on Linux, and
systems without the directory-relative calls (WASI). `true` now means the
path is gone. Unmount what is inside the tree first, or remove each mount's
part on its own.

## 10. Certificates and keys are read strictly

abla/crypto/x509, abla/crypto/rsa, abla/crypto/pbe and abla/tls/pure now read
certificates, private keys and PKCS#12 files as their formats say, as OpenSSL
does. These are refused where they used to load:

- a certificate with a malformed name, algorithm parameters, time or
  GeneralName;
- a private key whose PKCS#1, PKCS#8 or SEC1 structure is malformed;
- a PKCS#12 file whose key bag, bag attributes or any certificate is
  malformed (the whole file is refused).

A certificate whose extended key usage lists only `anyExtendedKeyUsage` no
longer counts as a TLS server's (or client's) certificate, as a leaf or as an
intermediate: browsers and OpenSSL refuse it too. A certificate with no
extended key usage is still valid for every purpose. Reissue such a
certificate with `serverAuth` (or `clientAuth`) in its extended key usage.

A TLS 1.2 client also refuses a ServerHello with a non-empty `status_request`
extension (RFC 6066 8).

## 11. HTTP/2: stricter framing

The HTTP/2 server (abla/http/h2) refuses, with a stream `PROTOCOL_ERROR`, a
request whose `content-length` is not digits only (`+0`, `-0`) or appears
twice, even with the same value, and an `:authority` with userinfo. This is
the same rule HTTP/1.1 follows (section 2).

The HTTP/2 client refuses what RFC 9113 forbids a server to send, as Node's
client does. Examples: a `SETTINGS_ENABLE_PUSH` other than 0, and a `:status`
outside 100 to 599. Such a response is now an error.

## 12. A truncated DNS reply

A UDP reply with the TC (truncated) bit set used to be read as a whole answer.
`dnsResolveType` now asks the same server again over TCP, within the time
left. `DnsAsyncResolver` has no TCP: it fails such a query with
`dns answer truncated` instead of returning the partial answer.

## 13. Compile-time authority from the entry's manifest

The capabilities a program's compile-time code may use (`compileCapabilities`,
[compile-time.md](compile-time.md#capabilities-files-environment-processes-network))
now always come from the `abla.toml` nearest the **entry**. Before, a build
that loads the runtime first (`run`, `--emit-llvm`, the JIT, live reload)
could take the list from another manifest when the entry's list was empty or
missing. A relative entry outside the working directory (`../other/main.ab`)
could also take the working directory's manifest. Such a build is now
`compile.effect-denied:`: list the capability in the entry's own manifest.

A manifest that does not follow the grammar used to read as one with no list.
It now stops the build with `E_PACKAGE_MANIFEST`.

Each module graph keeps its own grants: a graph built later in the same
process (live reload, `serve`, a nested build) no longer carries what an
earlier one recorded, such as `time.unlimited`. A file of the project's
tree that only code belonging to no package imports (an unlocked copy, a
file outside the tree) belongs to no package either, and its compile-time
code runs without the project's grants
([compile-time.md](compile-time.md#capabilities-files-environment-processes-network)).

## 14. `package update` refuses imports out of a dependency

From v0.2.80 a build refuses a dependency whose modules import a file outside
its own copy (migrating to v0.2.80, section 5). `package update` now refuses
it too, with the same `E_PACKAGE_IMPORT_OUTSIDE` naming the import, before it
writes a lock. It reads the dependency's modules exactly as the build does: an
absolute path is normalized before it is judged, and a link is judged by where
it really leads.

## 15. A prepared package copy is read only as the lock describes it

A build used the prepared copy under `.abla/packages/<package>` when the
`abla.lock` beside it had no row for the package, and otherwise compared
only the copy's revision with the lock. It now uses a copy only when the lock
has the package's row and the copy's revision, digest and source are the
row's ([packages.md](packages.md)). A copy with no lock row is not the
package: the build stops at its import. Run `ablac package update --project .`
to lock the package, or remove the stale copy.

`serve` and `--emit-llvm` now install the locked packages first, with the
same hash check that `build`, `run` and `test` already ran, so a copy whose
files were edited after it was prepared is prepared again from the lock.
Change a dependency in its own repository and lock the new revision,
not in its prepared copy.

A cached build or run is reused only while the locks at and above the
program's modules, and each locked package's markers and manifest, are as
they were when it was built ([packages.md](packages.md)): after a lock row is
removed, or a dependency's manifest declares other capabilities, the program
is built again and checked under these rules.

## 16. A refused build runs none of the program's compile-time code

When the module graph already has an error (an import that does not resolve,
an alias, a strict-import or a package-plan error), the build no longer
expands the program's own subparsers, runs its `#compiler.transform`
handlers or generates modules: only the standard library's subparsers are
expanded. Such a build now reports only what was found without running
code, where a handler's or a transform's own error came after the import
error before ([subparsers.md](subparsers.md#a-build-the-module-graph-has-refused)).

Fix the import error first; the handler's errors, if any, come in the next
build. A handler declared with a raw boundary still runs while the imports
are collected, before the graph's errors are known.

## 17. Regions find more calls that keep a value

A call inside a `region { }` that keeps a value the region made, past the
region's end, is refused, because the value is freed when the region ends
([regions.md](regions.md)). The check now sees calls that keep a value
through:

- a module value (`val g = Keeper(...)`, also without its type), a field,
  array or map element of one at any depth, a local made from one, and a loop
  over a global array;
- a parameter of an interface or function type: every method of that name
  that keeps its argument counts;
- a function value held in a module value, a global array, a field of a
  global object, or an element of a parameter that holds functions;
- a standard-library extension that keeps its argument, such as
  `ByteBuffer.appendText` on a field, a global or a parameter, and the JSON
  encoders' `add` and `put`, called directly or from a method or function of
  the program's own.

```abla error
interface Sink { fun push(w: string): void }

class Store(var items: string) : Sink {
    fun push(w: string): void {
        this.items = this.items + w
        return
    }
}

fun viaSink(s: Sink, w: string): void {
    s.push(w)
    return
}

fun main {
    val s = Store("")
    val n = region {
        viaSink(s, "a" + "b")
        0
    }
}
// error: region.parameter-retention:viaSink#0
```

**Fix:** make the call outside the region, pass a value made outside it, or
return the region's result and store it after the region. A call of a
function value held in a global that is given no value of the region's (no
argument, or only numbers and booleans) is still allowed.

## 18. `onAbort` at most once, and not for the handler's own abort

A handler of a streaming route on the HTTPS event server (`HttpsEventServer`, which also serves plain connections) now hears `onAbort` at most once for an
exchange. Over HTTP/1.1 it used to hear `onAbort` ("the connection closed") when its own step was `abort` and the server closed the
connection for it; over HTTP/2 it heard nothing. HTTP/1.1 now matches HTTP/2: **a handler does not hear `onAbort` for an abort it asked for itself.**
After an exchange has heard `onAbort`, `server.streamStep(id, step)` for it returns false (it used to act). `forceStop()` and `drain()` give every
open exchange its `onAbort`; dropping the server closes its connections without calling any handler
([networking.md](networking.md)).

**Fix:** a handler that freed a resource in `onAbort` must also free it where it returns the `abort` step, and a producer that gives steps
by id must treat a false result as "the exchange is over".

## 19. A resource read through a temporary is dropped

A resource that is only a temporary of its statement is dropped when the statement ends: the receiver of a method call, a borrowed argument, and
the receiver of a field read when it is made by a call ([temporary lifetimes](ownership.md#temporary-lifetimes-and-loop-sources)). A field read on one made by an `if`, a `when`, a block, a
`??` or a function value, and `.size` of a temporary array or map of resources, were missing from that rule: nothing dropped the resource, so its
`drop` did not run. They now follow it, in compiled code and under `#`. **A `drop` with an effect** (closing a handle, writing a record, counting)
now runs once for each such temporary, at the end of the statement, newest first when a statement holds two.

```abla fragment
resource class Res(val id: int) {
    fun drop(): void { println("drop ${id}") }
}

fun make(id: int): Res = Res(id)
fun pair(id: int): array<Res> = [Res(id), Res(id + 1)]

val id = (if (c) make(1) else make(2)).id   // drops Res(1) here; it did not run before
val n = pair(70).size                       // drops Res(70) and Res(71) here
```

Reading a field of a local, an array element or `this` drops nothing, as before: the owner is dropped where its scope ends. Moving a
resource field out of such a temporary is still refused (`ownership.place-move-required`).

**Fix:** none is needed unless a program counted on the resource staying alive, or on its `drop` never running for these reads. Keep the
resource in a local (`val r = if (c) make(1) else make(2)`, then `r.id`) to control where it is dropped.

## 20. New limits: a `$regex` pattern, an expression's operators and a chain of prefix operators

Three inputs that no hand-written code comes near are refused now, where they took minutes to build or ended the compiler with a stack overflow and no message.

- **A `$regex` pattern of more than 16384 bytes** is `E_SUBPARSER_FAILURE` at the literal: `a $regex pattern is at most 16384 bytes; this one is N (compile a longer one at run time with regexCompile)`. The compile-time evaluator compiles a pattern at about 0.18 ms a byte, so 16 KiB takes about 3 s. A longer pattern is still compiled at run time by `regexCompile`.
- **An expression of more than 10000 binary operators** is one `E_PARSE_NESTING`: `an expression of more than N operators in a row`, and the rest of the file is not read, as for the nesting limits. `as?` and `??` count as operators, and each expression counts on its own (what is in parentheses, an argument or a block is another expression). The browser compiler (the playground) takes 450. The longest expression in the compiler's own sources and the standard library has about 230.
- **A chain of prefix operators** (`- - - ... 1`; `-`, `+`, `!`, `~`, `await`, `yield` and `#` are prefix operators) counts against the nesting limit (2400 levels), as nested expressions do: 900 are read, 2600 are one `E_PARSE_NESTING`.

**Fix:** none is needed for code written by hand. A long generated expression can be split across statements or `val`s; a long pattern can be a `regexCompile` call at run time.
