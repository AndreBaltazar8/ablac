# Compile-time network handles as capabilities (#1320, #1310 follow-up)

Status: design for review (ablac-64, 2026-11-28), for ablac-e2 and ablac-e6. Nothing here is built yet.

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

Callers: the standard library has none outside platform/host itself; no sibling repo (abla-web, abla-graphics,
abla-testrunner, NovaKind) and no compiler code calls them. Tests: tests/cases/compile-native/host/main.ab (TCP echo,
UDP, at compile time and at run time, compared), and the compile-time parity sample that covers it.
ablaHostTls* (platform/host/tls) are handles into abla/tls's own session table, not descriptors: out of scope here, see
the end.

## Proposal

Two layers: the bridge's table is the guarantee at compile time; the type is what seals the run-time side and makes a
handle impossible to write by hand in either.

### 1. A handle type issued by the API

```abla
/** A socket or poller the host API opened. Only the opening functions make one. */
@__abla_trusted_only("warn 0.2.81: a HostSocket comes from ablaHostNetConnect, Listen, Accept, UdpBind or PollerCreate")
class HostSocket(private val descriptor: int)
```

Every `ablaHostNet*` that takes or returns a descriptor takes or returns a `HostSocket` (a failed open returns one
whose `ok()` is false, as `closedTcpConnection()` does, instead of -1). The functions themselves stay public and
untrusted: holding a HostSocket is the capability. Inside platform/host, private trusted views turn it into the
descriptor for the sealed abla/sys calls, as c6's #1310 steps do.

PollerWait's text result names ready descriptors today; it becomes `array<HostSocket>`-shaped (the ready sockets, by
identity: the poller keeps the HostSocket objects it was given in PollerControl and returns those), so no number ever
reaches the caller.

Source compatibility: every known caller only passes values that the API returned (`val listener =
ablaHostNetListen(...)` then `ablaHostNetLocalPort(listener)`), so tests/cases/compile-native/host/main.ab compiles
unchanged; code comparing a result with `< 0` changes to `.ok()`. Writing `HostSocket(1)` is a native.trust warning in
0.2.81 and an error after, like the rest of #1310. Passing a bare int is a type error at once: there are no callers that
do, so no int overloads are kept (they would need their own warn phase and a second bridge path for no user).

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
- The JIT tier needs nothing new beyond a bridge form: HostSocket joins ctBridgeOpaqueType-style handling (an argument
  is its field, a result is `HostSocket(ablaCtBridgeResultInteger())`), so native compile-time code holds the same
  handles and goes through the same checks.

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
- Untrusted `HostSocket(1)` gives the native.trust warning (tests/cases/trusted-only/, as c6's descriptor-forge case).

## Out of scope, noted

- ablaHostTls* handles index abla/tls's session table, not descriptors. The compiler's own code opens no TLS sessions
  through it, so a forged index should find no session that isn't compile-time code's own, but I haven't checked how
  that table is shared between the compiler and a natively run compile-time site. A check for the same review, not a
  change here.
- The int-level helpers abla/sys already seals (#1310 steps 2-8) are unchanged.
