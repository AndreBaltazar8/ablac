# Compile-time network handles as capabilities (#1320, #1310 follow-up)

Status: reviewed (2026-11-28) and built; the differences from the first draft are marked "As built".

## Today

`abla/platform/host` is the flat host API: functions that a compiled program links like any other, and that compile-time
code reaches through the bridge (src/ct_native.ab, ctNativeHostCall; the JIT tier routes every `ablaHost*` name there
too, src/ct_bridge.ab ctBridgeRoutesExtern, so both tiers end in the same place). The network part works on bare
descriptor numbers:

| function | takes | returns |
|---|---|---|
| ablaHostNetConnect(host, port, timeout) | | descriptor (or -1) |
| ablaHostNetListen(host, port, backlog, dualStack) | | descriptor |
| ablaHostNetAccept(listener) | descriptor | descriptor |
| ablaHostNetUdpBind(host, port, dualStack) | | descriptor |
| ablaHostNetPollerCreate() | | descriptor (epoll/kqueue) |
| ablaHostNetLocalPort, Read, Write, SetNonblocking, Close, UdpSend, UdpReceive | descriptor | |
| ablaHostNetPollerControl(poller, descriptor, readable, writable, operation) | two descriptors | |
| ablaHostNetPollerWait(poller, maximum, timeout) | descriptor | text naming ready descriptors |
| ablaHostNetStatus, Error, SourceAddress, SourcePort | | the last call's outcome |

ctNativeHostNetwork passes the compile-time integers straight through: `ablaHostNetClose(handle)` closes whatever
descriptor `handle` names **in the compiler's process**. Compile-time code holding the network grant
(`#compilerGrant("network")`) can therefore read, write, close or poll the compiler's own descriptors: standard output
and error, the build cache and input journal files, a job-server pipe, the LLVM worker pipes. Without the grant the
calls are refused (effect 64), so that is the precondition. In a compiled program the same functions are an int-level
door to every descriptor, which #1310 seals everywhere else.

Callers: the standard library has none outside platform/host itself; no compiler code and none of the other projects
checked for this design calls them. Tests: tests/cases/compile-native/host/main.ab (TCP echo,
UDP, at compile time and at run time, compared), and the compile-time parity sample that covers it.
ablaHostTls* (platform/host/tls) are handles into abla/tls's own session table, not descriptors: out of scope here, see
the end.

## Proposal

Two layers: the bridge's table is the guarantee at compile time; the type is what seals the run-time side and makes a
handle impossible to write by hand in either.

### 1. A handle type issued by the API

```abla fragment
/** A socket or poller the host API opened. Only the opening functions make one. */
@__abla_trusted_only("error: a descriptor number is a capability: get a HostSocket from ablaHostNetConnect, ablaHostNetListen, ablaHostNetAccept, ablaHostNetUdpBind or ablaHostNetPollerCreate, in a program or in compile-time code; to use a number from elsewhere, use a small trusted wrapper that owns it")
class HostSocket(val descriptor: int) {
    /** Whether the open that made it succeeded. */
    fun ok(): bool = descriptor >= 0
}
```

Every `ablaHostNet*` that takes or returns a descriptor takes or returns a `HostSocket` (a failed open returns one
whose `ok()` is false, as `closedTcpConnection()` does, instead of -1). The functions themselves stay public and
untrusted: holding a HostSocket is the capability. Inside platform/host, private trusted views turn it into the
descriptor for the sealed abla/sys calls, as the other #1310 steps do.

PollerWait's text result names ready descriptors today. As built it keeps its encoding (waitCompact's 12-byte records),
and each record names its socket by `descriptor`: in a program the descriptor, at compile time the handle (the bridge
rewrites the records, and drops one for a descriptor compile-time code doesn't own). A caller matches a record with
`socket.descriptor`, as before; it can't turn the number into a socket.

Source compatibility: every known caller only passes values that the API returned (`val listener =
ablaHostNetListen(...)` then `ablaHostNetLocalPort(listener)`), so tests/cases/compile-native/host/main.ab compiles
unchanged; code comparing a result with `< 0` changes to `.ok()`. Writing `HostSocket(1)` outside trusted code
is a native.trust error from v0.2.81, at run time and at compile time, like the rest of #1310.
`HostSocket` isn't in v0.2.79, so no published release accepts it. Passing a bare int is a type error: there are no callers that do, so no int overloads are kept
(they would need a second bridge path for no user).

### 2. The bridge issues and checks compile-time handles

At compile time a HostSocket's field is not a descriptor but a handle from a table in ct_native:

- `ctNativeNetSlots`: per compiler process, one entry per socket compile-time code opened: the real descriptor, its
  kind (stream, listener, datagram, poller) and whether it is open.
- The opening operations (Connect, Listen, Accept, UdpBind, PollerCreate) put the descriptor in a new slot and return
  `HostSocket(handle)`, where handle = 2^30 + slot. Slots are never reused within a compile, so a closed handle stays
  dead, and no handle is a small number that could be mistaken for a real descriptor.
- Every operation that takes a HostSocket looks the handle up first. An unknown handle, a closed one or the wrong kind
  (Read on a listener, Accept on a stream, PollerWait on a socket) does not reach the system: the call fails the way a
  bad descriptor fails at run time (the failure value, ablaHostNetStatus() 3, ablaHostNetError() 9 = EBADF), so a
  compile-time result still equals the run-time one.
- PollerControl takes both its arguments through the table, so a poller can only watch sockets compile-time code owns;
  PollerWait maps the ready descriptors back to their handles.
- Close marks the slot closed and closes the descriptor. When the compile ends (and when a compile-time evaluation is
  abandoned on a panic or a time limit), every slot still open is closed, so compile-time code can't leave sockets
  in the compiler or in the analysis service between edits.
- The JIT tier needs nothing new beyond a bridge form (src/ct_bridge.ab): an argument crosses as its `descriptor`
  integer and a result is rebuilt as `HostSocket(ablaCtBridgeResultElementScalar(0))` in the trusted stub, so native
  compile-time code holds the same handles and goes through the same checks. The bridge accepts a handle as either the
  object or the integer; both are only looked up.
- As built, the lifetime is the site: ir.ab marks the table before each `#` site, and the site closes every socket it
  opened when it ends, however it ends (handles are sequential numbers, so a socket one site left open could be
  named by a later site, another package's included). bootstrapBeginCompileOutputs and bootstrapDiscardCompileOutputs
  (eval.ab) also close them all and start the handles again. A socket in a `compile val` is closed when its site ends.
- Not tested: that a site that fails (a panic, a time limit) closes its sockets. A failing site fails the build, so a
  test in the same build can't see it; the analysis service could, once a site there can open a socket.
- Close-on-exec: every opener already sets it on Linux (socket(2) with SOCK_CLOEXEC, accept4 with SOCK_CLOEXEC,
  epoll_create1(EPOLL_CLOEXEC); stdlib/abla/sys/linux/net), so a process compile-time code starts with the process grant
  inherits none of them.
- Threads: compile-time code runs on the compiler's thread, one site at a time (the interpreter and the native
  tier's slices alike; ct_native already keeps per-site state in plain globals such as ctNativeSiteFile and the
  deadline), so the table has no lock. A compile-time `thread { }` can't capture a HostSocket (thread.capture-type).
- The range: RLIMIT_NOFILE can't exceed /proc/sys/fs/nr_open (2^20 by default, and the kernel's ceiling is below
  2^30), so no real descriptor is a handle. ctNativeNetIssue still refuses a descriptor at or above the base (closes it,
  EMFILE) rather than issue an ambiguous handle.
- The descriptor-level forms (ablaHostNet*Descriptor) are public but `@__abla_trusted_only("error")` for the bridge
  alone: no warn phase, since nothing else called them. Called from compile-time code they reach the bridge by name and
  are refused there too.

Compile-time code that is `trusted` can still construct `HostSocket(3)`. The table refuses it: 3 is not a handle. That is
why the table, not the type, is the guarantee at compile time.

### 3. What stays as it is

- The effect grant (network, 64) is checked before the table, as now.
- ablaHostNetStatus/Error/SourceAddress/SourcePort keep their meaning (the last call's outcome).
- A compiled program: HostSocket holds the real descriptor; the cost is one small object per socket and a field load
  per call.

## Tests

- Unchanged: tests/cases/compile-native/host/main.ab (compile time equals run time) and the compile-time parity rows.
- New, compile time, in a trusted helper with the network grant: `ablaHostNetClose(HostSocket(1))` and
  `ablaHostNetWrite(HostSocket(2), ...)` return false/-1 with EBADF, and the compiler's standard output and error still
  work afterwards (the build prints its diagnostics). Mutation check: today's compiler closes its own fd 1 and the build's
  later output is lost.
- A closed handle used again, Read on a listener, PollerControl with a forged socket: all EBADF.
- PollerWait returns a socket that then reads.
- A HostSocket opened in one `#` evaluation and left open is closed when the compile ends (a second `ablac build` in
  the same analysis service sees no leaked descriptor: /proc/self/fd count before and after, Linux only).
- Untrusted `HostSocket(-1)` is refused with native.trust, in a program (tests/cases/trusted-only/descriptor-forge.ab) and in
  `#` code (descriptor-routes.ab).

## Out of scope, noted

- ablaHostTls* handles index abla/tls's session table, not descriptors. The compiler's own code opens no TLS sessions
  through it, so a forged index should find no session that isn't compile-time code's own, but I haven't checked how
  that table is shared between the compiler and a natively run compile-time site. A check for the same review, not a
  change here.
- The int-level helpers abla/sys already seals (#1310 steps 2-8) are unchanged.
