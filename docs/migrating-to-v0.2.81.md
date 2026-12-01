# Migrating to v0.2.81

This page lists every change in v0.2.81 that can stop a build or change what
a program does, each with code that hits it and the fix. The
[release notes](https://github.com/AndreBaltazar8/ablac/releases) list
everything else.

| Change | What you may see | Section |
|---|---|---|
| `by lazy` values, and class bodies may now declare lazy vals | nothing breaks | [1](#1-by-lazy-and-class-bodies-may-now-declare-lazy-vals) |
| HTTP/1.1 servers read request heads of at most 16 KiB by default, and frame some requests more strictly | a 400 or a closed connection for requests that were served before | [2](#2-http11-servers-16-kib-heads-and-stricter-framing) |
| WebSocket servers close a connection that breaks the protocol with its RFC 6455 close code, and `readMessage` closes on text that is not UTF-8 | a 1002, 1007 or 1009 close where a 1000 came before; an invalid text message ends the connection | [3](#3-websocket-protocol-errors-close-with-their-code) |
| An IPv4 address with a leading zero in an octet is refused; an IPv6 address may end in dotted IPv4 | an invalid address for text such as `192.168.001.001` | [4](#4-ipv4-octets-with-a-leading-zero-are-refused) |
| `Path.fileLock` does not lock through a link and creates a new lock file as mode 600 | a lock on a link path now fails, and other users can no longer open a new lock file | [5](#5-pathfilelock-does-not-follow-a-link-and-creates-mode-600) |
| A command with an environment name that is empty or holds `=` refuses to start | `run()` gives -22 where it ran with another variable set | [6](#6-an-environment-name-that-is-empty-or-holds--is-refused) |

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
