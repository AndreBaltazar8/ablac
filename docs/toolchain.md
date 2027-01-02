# `ablac` toolchain interface

The final tool is one self-hosted native `ablac` executable. C emission remains
an optional bootstrap/debug backend in `src/main.ab`, not part
of the production `orc_main.ab` compiler graph or the normal user workflow.

The public `ablac` launcher resolves compiler-owned standard-library and
runtime sources from its toolchain root, independently of the caller's working
directory. Installed or custom layouts may override that root with
`ABLA_SYSROOT`; `ABLA_STDLIB` remains available as a narrower standard-library
override. Project inputs, outputs, and caches continue to use project or
invocation-relative paths. What the toolchain ships, links or runs itself (`runtime/`, the prebuilt fast runtimes in
`fast-runtime-v1`, the release collector in `release-collector-v1`, the standard library's discovery records) comes only
from `ABLA_SYSROOT`, the toolchain beside the compiler's own binary, or the directory holding a configured `ABLA_STDLIB`,
never from the working directory: their records are digests anyone can compute. A compiler run with none of these builds
those objects itself.

The Linux x86-64 compiler and toolchain are statically linked. The standalone
`ablac-x86_64-linux` release asset (from v0.2.65) is the static compiler: src/orc_main_static.ab on LLVM's
static archives and Abla's own C library, a static-pie executable with no loader and no needed library, checked
by tools/test-static-artifact.sh including its fixpoint. It is also the bootstrap compiler (docs/bootstrap.md).
The `abla-toolchain-x86_64-linux` archive (from v0.2.66, decision #90 A) packages it
(tools/package-linux-static-toolchain.sh): `bin/ablac` (the launcher), `libexec/ablac.bin`, the standard library
and runtime under `share/abla`, compiler-rt's builtins and the Xtensa installer. It has no `libLLVM.so`, no
dynamic loader, no clang and no external LLVM tools, and needs no C library on the host. It runs with an
empty `PATH`, which the release job checks (`tools/test-package-static.sh`). The compiler generates code in
its own process, cross targets included (RISC-V among them; opt and llc for a cross target run as `ablac --llvm-tool opt|llc`
children), links with LLD in process, and starts wasm-ld and lld-link as children of itself. `ABLA_CODEGEN_INPROCESS=0`
asks for the external opt and llc on the `PATH` instead.

The static compiler cannot `dlopen`, so compile-time `nativeLibraries` need the dynamically linked compiler. It
stays as the opt-in asset `ablac-dynamic-x86_64-linux` (the only Linux compiler with compile-time `dlopen`, and the release's stage 2 cmp proof until a static one can replace it), the compiler built in the Nix shell (byte-reproducible;
it names a Nix-store dynamic loader and finds libLLVM through Nix-store RUNPATH entries, so it runs only where those
store paths exist), and as the `abla-toolchain-dynamic-x86_64-linux` archive. That archive requires glibc 2.35 or
later: Ubuntu 22.04, Debian 12 and later, and RHEL 9 and its rebuilds, whose glibc 2.34 carries the one 2.35
interface (`_dl_find_object`) that the bundled libgcc_s asks for. An upstream 2.34 without it, as in Fedora 35,
cannot load it. It uses the system dynamic loader and bundles Abla's patched portable LLVM build and its other
non-glibc dependencies. The release job checks every ELF file of the archive
(`tools/test-linux-toolchain-portability.sh`), runs the compiler in Ubuntu 22.04 and AlmaLinux 9, and checks that
its LLVM tools carry the instcombine fix (`tools/test-external-llvm-fdiv.sh`).

```sh
ablac check app.ab
ablac build app.ab -o build/app
ablac build app.ab -o build/app --fast
ablac build app.ab -o build/app --fast --no-cache
ablac build app.ab -o build/app -g        # debug information in a release build
ablac run app.ab -- arguments  # compiled in process (--o1 IR pipeline) and called there, live on x86-64 Linux and macOS (--no-live; --watch reloads on a save)
ablac run --built app.ab   # built (--o1, cached) and exec'd
ablac test tests           # direct children ending in test.ab. Add --watch to rerun on save.
ablac fmt --check src/     # check layout without writing (formatter.md)
ablac repl
ablac serve app.ab
```

For a short program you edit between runs, try `ablac run --built --fast app.ab`.
It builds a development executable and starts it in one command. For a server
that should keep running across edits, use `ablac run --watch --fast app.ab`
on x86-64 Linux or macOS.
For quick tests, use `ablac test --fast tests`. Use the default build to
measure the speed of the program itself.

Native x86-64 Linux `ablac build --fast` executables use a prebuilt runtime.
Set `ABLA_FAST_RUNTIME_OBJECT=0` to use the ordinary runtime build. The compiler
builds and caches the runtime object for the installed compiler, runtime sources
and build options. A Linux toolchain package ships the object for its compiler,
with debug information and without (`share/abla/fast-runtime-v1`; `make ablac`
does the same in a source tree), and a cache that has none takes it, checked
against its digests, instead of compiling the runtime.
Editing the runtime selects a new cache entry, which the shipped object is not.
The object's debug information names the standard library under
`/abla-toolchain/stdlib` (docs/debugging.md). `--no-cache` still skips the
program cache. Builds with an unavailable runtime cache, compile-time code,
the background collector, an explicit import of the runtime platform, or
an OpenSSL ABI module use the regular runtime build. With
`ABLA_KEEP_LLVM_TEXT=1`, the retained LLVM module includes the runtime.

If the project lists libraries in `nativeLibraries`, `ablac run` and
`ablac run --fast` automatically use `--built` so the linker can resolve
their symbols. For watched rebuilds use `ablac serve`. The in-process
options `--live`, `--watch` and `--jit` require a program without these libraries.

Otherwise `ablac run` compiles the program in process, runs the `--o1` IR pipeline on it
(`--jit` names this default) and calls it through LLVM
ORC. Its `argv[0]` is the source path. With `--fast`, both the first run and
any live reload use a shorter IR pipeline and skip optional machine-code
optimizations. The object LLJIT generated is kept in
`build/.abla-cache/run-*` with the size and hashes of every source file the
program read: a rerun with all of them (and the compiler) unchanged adds that
object and starts without compiling. A program with an executable top-level
compile action (other than a subparser registration), a nondeterministic
compile grant or a staged compile output is not kept. `--built` builds it through the build
cache instead and execs it in its place (`--release` does that with the release
profile): an unchanged program starts without compiling, it gets a process of
its own, and none of the compiler's memory stays behind, which suits a
long-running program. The executable is kept as `build/.abla-run/<source path>`.
The two modes have separate caches. On an unchanged run, plain `ablac run`
can load its object directly. A cached native build still links the executable.
Either way the program keeps the standard streams, the working directory and
the environment.

`ablac test` builds test programs into `build/abla-test/`, each named by the
files in it, so runs at once in one directory don't share a build (several files
as few programs as possible, each test still run in its own process), runs them,
prints `PASS <file>` or `FAIL <file> (exit <status>)` and a summary, and
exits with 1 when any failed; see [stdlib/testing.md](stdlib/testing.md). Test programs
are built with the `--o1` profile, as `ablac run`'s: a suite's time is mostly its tests
running. `--fast` builds them with the development profile instead, for tests that
run for less time than their build takes.

Built-in hosted targets include `x86_64-linux`, `aarch64-linux`, `riscv64-linux`,
`x86_64-macos`, `arm64-macos`, and `aarch64-windows`. Hosted macOS builds on Linux require
`ABLA_MACOS_SDK` even with `--emit object`, because compiling the Darwin
adapter needs SDK headers. The optional `ABLA_MACOS_LLVM_LIB` and
`ABLA_MACOS_OPENSSL_LIB` select directories holding
target dylibs or `.tbd` stubs. `tools/build-macos-from-linux.sh` prepares the
stubs from the pinned target-library ABIs and builds both Mac architectures.

## Packages

`ablac package update --project <dir>` evaluates typed `ImportSource`
expressions, resolves Git selectors or invokes deferred custom resolvers, and
transactionally publishes an immutable `abla.lock` plus validated cache
entries. Project builds prepare the locked graph before module loading without
invoking custom resolvers; `--offline` forbids Git fetching.
`ablac package install --project <dir> [--offline]` materializes packages at
their locked revisions without updating the lock. Builds, runs and tests on a
project's files do this automatically when its manifest and lock are present.
Commit `abla.lock`; moving dependencies is a deliberate `package update`.
`ablac package vendor --project <dir>` publishes the complete locked source
graph under `vendor/`. The provider and lock contract is specified in
`docs/packages.md`.

## Check

Run `ablac check app.ab` for one entry point or `ablac check --project dir`
for a project. With no arguments, it checks the current project. It checks
dependencies and function bodies, including unused functions, and reports
errors and warnings through lowering. Success is silent unless there are
warnings. Only `ablac build` finds link errors, such as a missing C library, and
the few errors code generation reports: in GPU kernels, for APIs that iOS lacks
and for instructions the target chip does not have.

The same target, import, warning, offline, cache and compile-time limits
apply as for a build. Compile-time code runs with the same permissions.
Code granted filesystem write access can still change files during a check.
A check can use a matching successful build and replay its warnings. It
can populate the discovery cache but produces no executable, object or
LLVM text. It discards staged outputs and rejects programmable build
nodes. Use `ablac build` for those projects.

## Build

Source file names and their parent directories cannot contain a newline (LF) because compiler diagnostics use one line per location.

`build` loads the module graph, executes bounded compile-time actions, verifies
typed IR, emits LLVM objects, and links the requested executable or library.
`--emit executable|object|static-library|shared-library` selects the hosted
artifact container. The default is `executable`.

You can compile an Abla library without `main` or a foreign export using
`ablac build <file.ab> --emit object -o module.o`. Set
`ABLA_KEEP_LLVM_TEXT=1` on that build to keep the IR in `module.o.ll`.
The compiler can omit unused functions even when other Abla modules can
import them. To expose a function to a foreign caller, explicitly publish
a supported foreign adapter. Internal Abla symbols remain hidden. See
[Call an Abla shared library from C](packages.md#call-an-abla-shared-library-from-c)
for a complete caller, including a callback and a checked panic.

`ablac --emit-llvm <file.ab>` writes host LLVM IR to standard output for a
program with `main` or a module with a foreign export. To inspect a library
function, import the library in a small program, call the function from
`main`, and run `--emit-llvm` on that program.

For the selected target's IR, use `ABLA_KEEP_LLVM_TEXT=1 ablac build <file.ab> -o app`
with your usual target options. Each successful build with this setting writes
the current IR to `app.ll`. If a cache entry contains only the object, the
compiler regenerates the IR.

On Linux, ordinary optimized executables built in memory do not write or cache
LLVM text by default. Some build paths still need it, including a requested
object sidecar. An earlier `app.ll` may remain because the compiler cannot
distinguish an old copy from your own file. Request the IR explicitly when
you need it to match the current build.

An x86-64 or AArch64 Linux executable without C-library dependencies links no C library. It is a static
position-independent executable with its own entry point, memory routines,
system calls and threads, and it imports nothing. The compiler links libc and
the dynamic loader only when the program brings a C library itself through the manifest's `nativeLibraries`, `extern "host"` calls,
or an `extern:"c"` function that the libc-free link cannot resolve. There is no
option for it: the program decides. `ablac build --verbose` prints a note
naming why a build linked libc. macOS executables link libSystem (below), and libraries
and objects are unchanged.

An AArch64 program links glibc this way only when it is built on an AArch64 Linux machine, against that machine's
glibc and libraries (with clang and their development files, as on x86-64). Built for `aarch64-linux` on any other
host, it has only the libc-free link: a program that brings a C library stops with `E_BUILD_TARGET_CAPABILITY`
naming the boundary ([design/aarch64-linux-c-boundary.md](design/aarch64-linux-c-boundary.md), option A).
`tools/test-aarch64-c-boundary.sh` checks the native rule on GitHub's `ubuntu-24.04-arm` runner.

An `aarch64-linux` shared or static library carries its own system calls, heap, memory and jump
routines, as an arm64 Android library does. It names no library (no `DT_NEEDED`) and leaves only
`pthread_create` and `pthread_join` undefined. Those two come from the C library of the process that
loads it, and only when the library starts a thread. `tools/test-aarch64-linux-library.sh` checks this,
and it loads the library from a glibc process under `qemu-aarch64`.

`abla/tls/pure` provides TLS without libc or OpenSSL. The standard HTTPS
client in `abla/http/tls` uses it. A libc-free Linux executable links directly with LLD,
without a clang driver or C development files. A static compiler built with
`ABLA_STATIC_LLD_LIB` and its header paths embeds LLD through
`runtime/abla_lld_shim.cpp` (x86-64 and AArch64; RISC-V 64 requires it);
otherwise it uses the external linker.
LLVM remains a dependency even when its archives and LLD are inside one static
executable. See [the self-hosting boundary](full-self-hosting.md).

A macOS executable is an ordinary dynamic image that names `libSystem.B.dylib`: Apple's linker
refuses a dynamic image without it, and an arm64 static image is killed by the kernel (CI probes, #811; an
Intel static image runs). What a program calls out of it shrinks with the work in #811. The portable standard
library's system calls (files, directories, `stat`, `getdents`, descriptors, sockets, `poll` and `epoll` on
kqueue, process creation and waiting, signal masks, time and random numbers, resource limits, terminals)
are BSD system calls issued by the program itself (`__ablaRuntimeDarwinSyscall` in
`abla/runtime/platform/darwin`, a file only a Mach-O target loads, the inline `svc #0x80` / `syscall` of the `ablaDarwinSyscall` intrinsic),
and so are the runtime's panic output, exit and its fault handlers. `tools/libsystem-imports-allowlist.txt`
lists what a program, release and `--fast`, and the compiler still import; `tools/test-libsystem-imports.sh`
runs in the macOS CI job, and the list may only shrink.

The monotonic clock (`clock_gettime` of `CLOCK_MONOTONIC` through the portable surface) is the kernel's
`mach_absolute_time` from `gettimeofday`, in nanoseconds (by `hw.tbfrequency` on Apple Silicon; an x86-64 process's ticks, Rosetta's too, are nanoseconds): time since boot without the time
asleep, as Linux's `CLOCK_MONOTONIC` counts it (libSystem's `CLOCK_MONOTONIC` counts sleep too). The wall clock
is `gettimeofday`'s, to the microsecond.

What stays in libSystem, and why:

- `pthread_create` and `pthread_join` (decision #57): a Mach thread that libSystem does not know has none of
  its per-thread state, and the kernel's thread registration (`bsdthread_register`) is refused once libSystem
  has made it, which it has by the time `main` runs. Nothing else of libpthread: locks wait on `__ulock_wait`
  and `__ulock_wake`, and the stack guard needs no thread bounds (a fault near the interrupted stack pointer
  is an overflow).
- the thread-local bootstrap `__tlv_bootstrap`: Mach-O thread locals are descriptors that dyld's bootstrap
  resolves, and it stays (#811, 2026-11-15). The ways around it were looked at and refused. `TPIDR_EL0` is
  not preserved across context switches on Apple Silicon (the CI probe on 6409ecd4: 200000 of 200000 reads
  differed). Reaching a pthread key's slot directly (`TPIDRRO_EL0` + key * 8 on arm64, `%gs` on x86-64) reads
  libpthread's private data structure, which Apple changes without notice; and where a changed system call
  fails loudly (an error, a crash), a moved slot would make a thread-local read another key's or another
  thread's value with no error at all.
- `fork`: libSystem's fork handlers bring its state over to the child (Mach ports, malloc, locks). The BSD
  `fork` call alone left a child that ran C code broken (an OpenSSL handshake in a forked child failed on both
  Macs, #811), and the runtime cannot tell a child that only execs from one that does not.
- the dynamic compiler itself: libLLVM, dynamic symbol lookup for compile-time native calls, and its
  threads.

What a macOS program imports (`tools/libsystem-imports-allowlist.txt`, release and `--fast`, both Macs):

| Program | Imports |
|---|---|
| one that starts no thread (hello, files, strings, float `%`, tasks, pure-Abla TLS) | `libSystem.B.dylib`, `__tlv_bootstrap`, `_fork` (a `--fast` task program on Apple Silicon also `_pthread_join`) |
| one that starts threads (`thread { }`) | those, `_pthread_create`, `_pthread_join` |
| a dylib (`--emit shared-library`, `tests/cases/libsystem-dylibs`) | `libSystem.B.dylib`, `__tlv_bootstrap`, and `_pthread_create`, `_pthread_join` when it starts threads (#833; not yet checked on a Mac) |

The memory and jump routines, float remainder, system calls, signals and their trampoline, clocks, random
numbers, the running image's path and the stack guard are the program's own (a dylib's too); the image uses
chained fixups (no `dyld_stub_binder`), and an `@hostImport` symbol of a dylib is a flat-namespace bind.

`ablac run` on macOS JIT-compiles the program with LLVM's emulated TLS (LLJIT has no MachOPlatform), so a thread-local of
the program is a call of `___emutls_get_address`. The compiler defines that function itself (`abla/runtime/emutls`, exported
from `src/emutls_export.ab`), on the Abla heap and atomics: compiler-rt's imports libSystem's `malloc`, `free`, `realloc`,
pthread mutexes and keys, so the compiler imports none of them (#826), except the two key calls below. A control block gets its index from one process-wide
counter by a compare-and-swap, and each thread has one table of its variables' addresses, grown by copying. A thread's table and variables are freed when the thread ends: the runtime calls a thread-end hook last (`__ablaRuntimeThreadEndHook` in `abla/runtime/self`), which the first table a thread makes points at `emutlsThreadEnd`; a JIT-compiled program has a runtime of its own, whose hook the compiler sets before `main` runs (`LlvmOrcSession.installThreadEnd` in `abla/llvm/orc`). A thread the runtime did not start (a host's pthread calling an exported function, a thread of LLVM's) never reaches that hook. On macOS the first table such a thread makes also stores a value under one pthread key whose destructor is `emutlsThreadEnd`, and the system runs it as the thread ends (`_pthread_key_create` and `_pthread_setspecific` are the compiler's only libSystem imports from this module; `tools/libsystem-imports-allowlist.txt`; not yet checked on a Mac). On Linux a key would be a new libc import of the compiler (#806, `tools/libc-imports-allowlist.txt`), so the module uses system calls only: each thread's first table is entered in a registry with the thread's id (`gettid`), and a later registration frees the tables of the threads that have gone, found with `tgkill(pid, id, 0)` (ESRCH). The sweep is lazy, when the registry has doubled since the last one (at least 8 entries), so a bounded number of ended threads' tables wait (about 16 KiB in the test); an id given again to a new thread is recognised at its registration; `emutlsReclaim` sweeps at once. Without any of this such a thread leaves
8 * (1 + capacity) bytes (the capacity is the largest index it used, at least 8; indexes are process-wide and never reused)
plus each variable's size and its alignment padding: `tests/cases/emutls/foreign-lib.ab` and `foreign-driver.c` (run by `tools/test-emutls.sh`) call an export from 1,600 short-lived pthreads and require 0 bytes left after a sweep (3.6 MB without). `tests/cases/emutls` (500 threads one after another) measures none; before the hook it measured 654 bytes per thread for ten variables (indexes 1 to 10) and 7,796 for eighty, so a JIT-compiled program that started and joined a million threads touching ten variables left about 650 MB behind. `tests/cases/emutls/jit-threads.ab` runs a hundred thousand JIT-compiled threads and checks the resident size (not verified on a Mac yet). The heap lock is made live before
`ablac run` calls the program's `main` (`runtimeMemoryEnableSharing`), because a thread the runtime did not start allocates
from the compiler's heap.

The BSD system call numbers and structure layouts in the dispatcher are not checked on Linux: the macOS CI
job runs `tools/test-darwin-syscalls.sh` (one line per call, the same program that runs on Linux with Linux's own
numbers) before building stage 2, and that run is what judges each one.

The heap of such an executable is Abla code over the `mmap`, `munmap`, `mremap` and `madvise` system
calls (`__ablaRuntimeHostHeap*` in `abla/runtime/platform/host.ab`); `runtimeMemoryRelease()` gives
its free memory back to the system. Its lock is taken only once a second thread exists (an Abla
thread or the background-free helper). A fork while another thread holds the heap lock (or the runtime's
own mutex) does not leave the child locked for ever: the first runtime lock the child finds held notices the
fork, through a page of its own that the kernel zeroes in the child (`MADV_WIPEONFORK`, Linux 4.14, so no
system call and no hook on the allocation path), frees both locks, and, when the heap's lock was held, drops
the free lists, bins and cache of large mappings (their memory leaks) and never merges blocks again in that
child, since a list the other thread was updating may be half written. A kernel without that advice does not
detect it. Only the runtime's own locks are repaired: a user `Mutex` or `Shared` that a vanished thread
held stays held, as POSIX has it. When the runtime mutex or the heap lock was found held, the thread that held
it may have been halfway through registering an allocation, so collection stays off in that child for good
(`memoryCollect()` returns 0; allocation goes on). An Abla thread pool does not survive a fork (its workers are gone); the standard library's
process functions and the compiler's own capture still prepare everything before the fork and allocate
nothing in the child, which stays the safest way to run a program after a fork, as POSIX asks of any
multithreaded process.

Programmable external targets can additionally request a generic `module`
artifact. The current WebAssembly linker produces a no-entry module, preserves
explicit foreign exports, retains unresolved symbols from explicit foreign
declarations as ordinary `env` function imports, and strips PID-bearing name
metadata for byte-level reproducibility. `@wasmImport("module")` on an
`extern:"c"` declaration imports it from that module instead of `env`;
`@wasmImport(["module", "field"])` also renames the import field, which
otherwise is the symbol name. Other targets ignore the annotation:

```abla
@wasmImport("wasi_snapshot_preview1")
trusted noescape extern:"c" fun fd_write(fd: i32, iovs: i32, count: i32, written: i32): i32
```

Before instantiation, the embedding runtime must validate the imported symbol
names and signatures. An unresolved extern links as an `env` import. When
standard output and standard error are both terminals, `ablac build` prints one
note per module that needs host imports. Redirect either stream to suppress
the automatic note. Use `--wasm-imports` for the full listing even when
redirected. A `wasmHostImports` list in the entry's `abla.toml` (`module.name`
strings, or `module.*` for a whole module) names the imports the host defines.
Other imports produce a warning, except for the runtime's own `abla_host.*`.

A Wasm build with debug information keeps the function names and publishes
`<module>.map` and `<module>.debug.wasm` beside the module.

### Browser host imports

A bare wasm32 module (`wasm32-unknown-unknown`, such as a page's) has no kernel
and no C library, so the standard library's system calls (`abla/io`'s
`println`, `abla/process/exit`, `abla/process/time`'s clocks, random bytes) go
to the browser host ABI instead: a few imports from module `abla_host`, of
which a module imports only those its program reaches. Every other system call
fails with `-ENOSYS` (-38). A float `%` needs no import: the module carries an
exact fmod.

| Import | Signature | |
|---|---|---|
| `abla_host.write` | `(fd: i32, data: i32, length: i32) -> i32` | writes `length` bytes at `data` to descriptor 1 or 2; the bytes written, or `-errno` |
| `abla_host.exit` | `(code: i32)` | ends the program with `code` (a host throws); never returns |
| `abla_host.clock_ns` | `(clock: i32) -> i64` | 0: the wall clock in nanoseconds since 1970-01-01T00:00:00Z; 1: a monotonic clock in nanoseconds |
| `abla_host.random` | `(data: i32, length: i32) -> i32` | fills `length` bytes at `data` with cryptographically random bytes; `length`, or `-errno` |

Pointers are addresses in the module's exported `memory`. See the
[browser example](browser.md) for a click handler, UTF-8 input and output,
and the same code running in Node.

A panic traps. A module that imports `abla_host.write` for another reason also
writes `panic: <message>` and a newline to descriptor 2 first, in one write when
the line fits in the heap's free memory; no module gains an import for it. A
development build decides when the module is optimized; a release build links
without the message, and links again with it only if that first link imports
`write`.

A recursion too deep for the engine's stack is the engine's to stop (a
`RangeError` in JavaScript engines: "Maximum call stack size exceeded"); a host
that calls into the module catches it and says `panic: stack overflow`, as the
module would:

```js
try { exports.main(); }
catch (error) {
  if (error instanceof RangeError) console.error("panic: stack overflow");
  else throw error; // Without abla_host.write a trap may be the only clue.
}
```

Development (`--fast`) builds carry debug information: DWARF line tables,
readable function symbols and, natively, frame pointers and a printed stack on
a crash. Release builds don't; `-g`/`--debug`, `--no-debug` and
`ABLA_DEBUG=1|0` override either. `--backtrace` gives a native release build
frame pointers and a table of its functions' names, so it prints a named stack
on a panic or a fault. See [debugging.md](debugging.md).

A development (`--fast`) WebAssembly build optimizes its module and writes its object
in the compiler's own process, with the passes and options `opt` and `llc -O0` would
use, and keeps no LLVM text. Before writing the object it moves the optimized module
into a fresh LLVM context (as in-memory bitcode), so what building and optimizing it
left in the old context is freed and the build's peak memory stays below that of a
separate `opt` and `llc`. `ABLA_KEEP_LLVM_TEXT=1` keeps the text, as
`<module>.ll` beside the module, and runs `opt` and `llc` on it;
`ABLA_LLVM_OUT_OF_PROCESS=1` runs them on the module as bitcode instead. Release
WebAssembly builds write that text for LTO. Without `ABLA_KEEP_LLVM_TEXT=1`,
native builds can keep the module in memory, and an object cache hit can
leave an earlier `.ll` file untouched.
After in-process Wasm code generation, the compiler restores LLVM 23's global
minimum jump-table size to its default of 4 (Wasm sets it to 2). This keeps later
native optimization independent of earlier Wasm builds in the same process.
Handed over as bitcode, the module also loses the names of its local values in `opt`
and `llc` (nothing after them reads those names; functions and globals keep theirs),
and neither tool verifies it again, since the compiler verified it as it emitted it.
With `ABLA_KEEP_LLVM_TEXT=1` the names stay; `ABLA_LLVM_VERIFY=1` turns LLVM's
verifiers back on. Its object is compiled with static relocations: a module links as
one static image, so position-independent code would only reach its globals through
the GOT. Its inliner works to a threshold of 100 rather than LLVM's 225 (each
function carries it as `function-inline-threshold`), which takes a large program's
optimization and code generation about 14% less work for a run time within a percent
or two; `ABLA_FAST_INLINE_THRESHOLD=<n>` sets it.

A large development module (a WebAssembly module, or an executable's object on
Linux or macOS) is optimized whole and then generated as 8 units by child compilers at once,
whose objects are combined into the build's one file (a WebAssembly object, or an
archive of the units that the link loads whole); release builds are always one
whole-module object. `ABLA_CODEGEN_UNITS=<n>` sets the number of units (1 turns
units off), `ABLA_CODEGEN_JOBS=<n>` how many children run at once (default: the
cores), `ABLA_CODEGEN_UNITS_MINIMUM=<n>` the fewest IR instructions a module is cut
at (default 150,000), and `ABLA_CODEGEN_UNITS_TRACE=1` prints the cut.
On x86-64 Linux, a native `--fast` executable with 80,000 to 149,999 IR instructions
uses four units by default when at least two workers can run with one CPU to spare.
Setting the unit count or minimum explicitly disables this automatic choice.
A unit's
object is kept in the code generation cache (`<cache directory>/codegen`) under a
key of the unit's code, so a unit no edit changed isn't generated again, by any
build: nothing there can be stale, so `--no-cache` leaves it on;
`ABLA_CODEGEN_CACHE=0` turns it off, and `ABLA_CODEGEN_CACHE_MB=<n>` bounds it
(default 2048: past it the oldest objects go). See
[llvm-backend.md](llvm-backend.md#code-generation-units).

On Linux, large native release builds that split the optimized module into
parts also cache the combined object. After a source-cache miss, the compiler
checks the unoptimized bitcode (or LLVM text for a debug build) and backend
identity before starting optimization. A comment edit can reuse the object
if it leaves that input identical. With `-g`, a line shift changes the debug
locations and requires a new object. These entries share the code generation
cache size limit and respect both `--no-cache` and `ABLA_CODEGEN_CACHE=0`.
The compiler builds normally if it cannot identify the backend or hash the
input.

A release WebAssembly module goes through LLVM's pre-link pipeline at O1
before LTO, then Binaryen's `wasm-opt -O3`. It needs no clang. Without
`wasm-opt` on `PATH` the build prints a note and leaves that step out: the
module works the same and is 15 to 25% larger. (A threaded module still
needs it.) Use `--wasm-opt-level 1`, `2`, or `3` to select
the prelink level and `--wasm-simd128` to enable automatic SIMD128 code
generation. These options apply to release Wasm modules, including those
emitted by a build program. LTO and Binaryen still use O3. Binaryen uses up
to four workers by default.
`ABLA_WASM_OPT_CORES=<n>` sets the worker count without changing the output.

A Wasm module links with a 1 MiB shadow stack, which keeps its committed memory floor low. `ABLA_WASM_STACK_BYTES=<n>` (65536 to 67108864, a multiple of 16) sets it for a
build whose module recurses deeply; the browser compiler (`src/browser_main.ab`) is linked with 4 MiB wherever it is built (the tool chain knows the entry), which raises the depth its parser reaches from about
160 nested blocks to the engine's own stack limit near 450 levels. It is a cache key.

For `wasm32-wasi-threads`, set `wasmThreadStackSlots` in `abla.toml` to reserve
child stacks at link time. It defaults to eight child workers. The linker also
reserves one stack for guest main and space for the scheduler and per-instance
TLS. `wasmThreadStackBytes` defaults to 1 MiB per stack and accepts multiples of
16 bytes. The combined reservation must fit within 64 MiB. A valid
`ABLA_WASM_STACK_BYTES` can raise the total floor for larger TLS blocks or a
larger scheduler queue.

The generated browser launcher reads the settings from the compiled Wasm
module and caps the requested child pool before spawning any workers. It logs
one warning when a request exceeds the reserved slots, with the required and
linked byte counts and the manifest setting to raise before rebuilding.
Supply fresh shared Wasm memory for each launched process. See the
[WebAssembly threads guide](wasm-threads.md) for a build and host setup.

An extension-defined target with linker flavor and emulation `none` may use
any object triple implemented by the installed LLVM and emit an `object` or
`static-library`. LLVM target registration is not architecture-specific.
The same generic contract is available directly from the CLI with
`--target-triple <triple> --object-format <format>`; it defaults to an object
artifact and deliberately cannot request an executable or shared library.
For example, to emit an arm64 Mach-O object without an SDK for freestanding
code that needs no Abla runtime, save this as `rebate.ab`.

```abla fragment
@export("rebate")
fun rebate(cents: int): int = cents / 10
```

```sh
ablac build rebate.ab --target-triple arm64-apple-macosx11.0 --object-format macho --emit object -o rebate.o
```

An object or static library does not require a hosted `main`; freestanding
startup code and interrupt vectors may provide their own roots and entry
symbols. A hosted executable continues to require `main` unless it publishes a
supported foreign entry adapter.
Executables, shared libraries, and modules require an explicit supported
runtime/linker contract; a target descriptor cannot silently imply a host ABI,
startup sequence, sysroot, or platform linker.
There is currently no built-in freestanding executable target. Defining an
LLVM object triple does not silently imply a host ABI, startup sequence,
allocator, sysroot, or executable-link contract.

Every successful artifact publishes `<output>.abi.json` through the compiler's
staged-output transaction after linking. The versioned manifest is derived
from resolved export requests rather than handwritten platform glue and
includes target/artifact identity plus
ownership, nullability, and failure-containment metadata. It is a member of the
native cache record, so a cache hit restores a missing sidecar instead of
silently publishing an undocumented binary. Schema version 1 exposes value
scalars, copied borrowed-byte inputs, call-scoped non-escaping scalar
callbacks, and owned-byte result handles. Direct exports honestly mark panics
as uncontained. Opt-in checked exports on hosted x86-64 Linux and macOS publish their
status/out-pointer/caller-buffer ABI and abortive-cleanup semantics; unsupported
targets reject them with `E_EXPORT_TARGET_CAPABILITY` rather than silently
downgrading containment.
The current owned-byte result handle is available only when the target provides
the libc allocation contract; libc-free module targets reject it before object
emission.

The default hosted release profile runs the deterministic
`default<O2>,globaldce` pipeline. Release builds for MCU triples run
`default<O2>,globaldce` on functions marked `minsize` (LLVM 23 has no
`default<Oz>`); the target still receives LLVM's optimized machine-code
generator, while whole-program optimization prioritizes constrained flash.
Hosted `--fast` skips whole-module optimization and selects LLVM's low-latency
code generator for edit/build cycles. A hosted release executable is linked from
its own whole-program (LTO) object. Its ordinary object, the relocatable sidecar
`<output>.o`, takes a whole second optimization and code generation (most of a large
program's release build after the front end) and nothing in the build reads it, so it
is built only on request: `build --sidecar` (or `ABLA_SIDECAR=1`) builds it beside the
executable, which is the same either way. `--no-sidecar` (or `ABLA_NO_SIDECAR=1`)
declines it whatever the environment asks; a build without it removes a stale one. A
program that links LLVM links its ordinary object and builds it either way. A `--fast`
build that links the prebuilt fast runtime object (x86-64 Linux) links its program's
object and the runtime's as two inputs, so its sidecar, the two merged by a second
`ld.lld -r`, follows the same rule: only on request. Elsewhere a `--fast` build's
ordinary object is the link's input and stays beside the executable.
If linking fails, the previous executable stays in place. A build that made LLVM text or a sidecar object may leave `<output>.ll` or `<output>.o` from the failed attempt.
Use a separate `-o` path for each target to keep debug files from different builds apart.
External cross targets run a bounded
`default<O1>,globaldce` pass in fast mode, because target lowering must not
validate unreachable host-only runtime assembly. It still runs the complete
frontend, compile-time evaluator, verifier, object emitter, and linker; it is
not a cached or partial build. The default output is a native executable under
`build/`: `build/<name>` for a project, `build/abla-out` for a file, with `.exe`
added for a Windows target. A name given with `-o` is used as written.

Native objects are cached under `build/.abla-cache` in the working directory,
or in the directory `--cache-dir <dir>` (on `build`, `test` and `run`) or
`ABLA_CACHE_DIR` names; `ablac run`'s objects too. A directory outside the tree
outlives it: a build in a fresh copy of a project, made from the copy's root,
finds the entries an earlier copy's builds left (entries are keyed by content
and by paths as the build names them, so projects and copies can share one
directory). A cache directory is trusted as its owner's: an entry is checked against records of its files (sizes,
inodes, change times), not against who wrote them, so anyone who can write the directory can publish objects your
builds link. Keep it yours, as the package cache. A hit requires an exact
comparison of the complete bundled source after matching its length, two
independent deterministic fingerprints, target/LLVM ABI version, and
optimization profile. Cache manifests are published only after successful
object emission. The entry manifest is part of the identity. Successful
`filesystem.read` staging records every observed path, content size, and two
content fingerprints; a hit re-reads and validates those inputs before it may
skip the frontend. Corrupt input records are misses. Ambient effects without a
deterministic input contract remain uncached. Subparser handlers and generated-
module finalizers merge their transaction-local read journals into the same
artifact identity. Persistent frontend snapshots revalidate those inputs
before reusing staged syntax. A hit skips
frontend and LLVM work, restores the recorded
libLLVM/host-adapter link decisions and relinks; a release executable or Wasm
module also takes the LTO object its entry's first build made, kept under a key
of the tools it was made with (the resolved path, size, inode and file times),
so a hit neither prepares nor compiles the module again. Every
Mach-O build links the Darwin adapter's object, which the cache keeps by the
adapter's source, `clang`, SDK and target; a local adapter change is never
hidden. The
cache ABI tag in `src/toolchain.ab` must be bumped whenever
object semantics change without a corresponding source-graph change.
`--no-cache` bypasses both lookup and publication. Use `ABLA_KEEP_LLVM_TEXT=1`
to request LLVM text and `--sidecar` to request the object. `--no-cache`
is the reproducibility and profiling mode used by the
pure self-rebuild gate. Build options can come before or after the source
file. For example, `ablac build --offline main.ab -o app` and
`ablac build main.ab -o app --offline` are equivalent. Pass one source
file or `--project <dir>`. Omitting both builds the current project.

The cache distinguishes explicit compile-time evaluation limits and options,
unused-import warnings, and the Wasm code generation route and unit settings.
A request to keep the compiler's pre-optimization bitcode runs the frontend
so the bitcode is written at the requested destination.

`tools/build-cache-inputs.tsv` records how the compiler handles its build
flags and `ABLA_*` settings. `tools/test-build-cache-inputs.sh` checks that
new literal settings and build flags are classified. Its build cases prime a
cache with one setting, change that setting, and compare with an isolated
`--no-cache` build. Where native text partitioning changes object layout, the
test also compares bytes with a fresh cache and compares the public ABI and
program results with `--no-cache`. The ledger identifies inputs exercised by
dedicated platform or bootstrap checks.

A module whose package doesn't set `visibility` is [strict](language.md#strict-imports)
by default; `build --flat-imports` builds those modules flat instead (not a package that says `visibility = "imports"`), the opt-out for code
not yet migrated, and `--strict-imports` says the default explicitly (the mode is part of
the cache identity, a build's and `ablac run`'s). `ablac test` and `ablac run` take the same
three modes. A repository whose scripts call the compiler many times sets `visibility = "flat"`
in its abla.toml instead, which every one of those calls reads. Both are deprecated: each prints one
`warning[W_FLAT_IMPORTS_DEPRECATED]` per build (the flag's even from the cache), naming the flag or the
manifest, and `ABLA_ALLOW_FLAT_IMPORTS=1` silences it ([packages](packages.md)). An `E_NAME_NOT_IMPORTED` in a module strict only by default has a
second `help:` line naming the opt-out. A standard-library module's other file than its entry (`// public: none`) is internal to the library
in every mode, flat ones too: its names are not a program's, however it imports (language.md, "internal"). `build --strict-imports=warn` leaves those modules flat and prints,
as a warning, each diagnostic `--strict-imports` would give them, with the
same place and `help:` line: a name of a module they don't import, an
extension function, operator or overload of one, a name two imports pass on
through `export import`. Each is printed once, and the build doesn't use the
cache (the warnings come from the front end). A package that sets
`visibility` is not affected.

`--stdlib-internals` (`build`, `run`, `test`) exists for the standard library's own tests and tools: with it, a program can `import "abla/crypto/p256/core.ab"`,
a file of the library that no program may import otherwise, and sees what it declares. **Programs must not use it.** Only the
command line sets it (no manifest key, environment variable or source comment, and the analysis service and the editor never
see it); a build with it prints `stdlib internals visible: test/tool builds only` on stderr, never uses the build cache, and
a dependency's own build doesn't inherit it. Without it the same program fails with `E_NAME_NOT_IMPORTED`. `build --visibility-report <file>` builds as usual, without the
cache, and writes to `<file>` one tab-separated line per name a module would
lose under strict imports: module, line, column, name, declaring module and
the import to add, and a line with a seventh column, `member` or `overload`,
for each extension function or operator call and each overload choice that
relies on a module the caller doesn't import (found once the call is typed). `ablac run tools/fix-imports.ab -- <file>` adds those
imports (a module the file already imports, even under an alias, is left alone). To migrate a package that doesn't
build strict yet: `ablac build app.ab -o app --flat-imports --visibility-report report.tsv`, then the fixer, then
`ablac build app.ab -o app`; a new import that makes a name ambiguous needs an alias, which that build reports.

A build warns about each import the importing file doesn't use: `warning[W_UNUSED_IMPORT]: <file>: nothing
`import "x"` declares is used here`, with the import's place. A use is any name the module declares (a call, a type,
an extension method or operator it resolves to, the receiver of an extension the file declares, a `$name` subparser it
or a module it passes on registers, a call a subparser generates in the file, a compile function an import line calls
as its provider, a function or type compile code anywhere in the build looks up by name (`compilerFindFunction("x")`,
`compilerFindType("x")`), abla/float/text's `f64Text` for an interpolated float). The warning is for the project's own modules only: not the standard library, a vendored package
(`.abla/packages/`), another project's module or a checkout linked into the project. It is never given for an aliased,
exported or contract-only import, an import of a module that does something by being loaded (an `@export` function or
a top-level `#` action, or a runtime hook `fun __abla...` the backend binds by name), an import in a module that runs compile code (what it compiles may read the module) or defines syntax (the code its
subparser generates may call the module), or after
a front end that stopped at an error (an IR error such as a library's `E_NO_MAIN`, or a failed link, still gets it). A
package's entry gets a different line instead: the import is neither used nor passed on, `export import` it if the
package means to offer it. `--no-warn-unused-imports` or `ABLA_WARN_UNUSED_IMPORTS=0` turns it off;
`--warn-unused-imports` turns it on over the environment. A cache hit prints the lines its entry kept. `ablac
fix-imports [<file.ab> | --project <dir>] --prune [--dry-run]` removes the warned imports (never an entry's, never the
last import of a file with a `#compilerGrant`, never one in another project), builds again and puts back any file whose
build got worse, and refuses a build that stops in the front end.

`ablac fix <file.ab | directory>...` applies the editor's quick fixes to those files and the `.ab` files under those
directories (excluding package copies, `build/` and links). By default it prints a diff and writes nothing. Add `--write`
to apply the fixes.

For CI, `--check` reports the result across all selected files after retries and validated repairs.

| Exit status | Meaning |
| --- | --- |
| 0 | All selected files were checked and there are no applicable fixes. Skipped edits alone do not fail the check. |
| 1 | All selected files were checked and at least one fix applies. |
| 2 | Analysis is still incomplete for at least one selected file, even if fixes apply elsewhere. Usage and command errors also exit 2. |

Checking a directory containing intentionally broken fixtures now returns 2 if those files cannot be analysed.
In CI, name just the files or directories you want checked. Without `--check`, preview and `--write` still report
incomplete analysis without failing for it. With `--write --check`, applicable fixes are written even if another
file cannot be checked. The exit status counts fixes made in that run.

`--only W_CODE,...` selects fixes by code. `--list` shows the default fixes, which keep what the program means
(an unused import, a conversion that converts nothing, a hand-built JSON value or regex, and the editor's idiom hints
such as a `return` that ends a void body or `x = x + y`). A fix that is a choice (a did-you-mean, a rename to `_x`)
is applied only when `--only` names its code.

Each fix is kept only when the edited file parses to the same program apart from the edited text and the program, analysed with
the edits, has no new error and keeps every other file's declarations; any other fix is listed with its reason. Each file
is analysed as a program from itself, together with the named files it imports, so a file only another named file imports
is fixed with that one. The analysis does not run compile-time code (`#` sites): a fix inside one is left, the others are
applied. With no file or directory named it prints its usage and changes nothing.

`ablac fix --only E_NAME_NOT_IMPORTED <file.ab>` previews the exact import from
the diagnostic when its name has one provider in the project's dependency graph.
Add `--write` to apply the repair. The command keeps alphabetized import blocks
in their existing order and appends to blocks without an established order.
It checks the edited graph before writing, even if the missing imports stopped
the original graph before type checking. If a repair exposes more missing
imports, it checks the combined additions for up to eight rounds. A round
that finds no further repair in the requested files leaves the proposed edits
unwritten.

Unused locals, parameters and declarations are separate opt-in checks:
`--warn-unused-locals` (`W_UNUSED_LOCAL`), `--warn-unused-parameters`
(`W_UNUSED_PARAMETER`) and `--warn-unused-declarations`
(`W_UNUSED_DECLARATION`); `--warn-unused-trusted` (`W_TRUSTED_UNUSED`) names a `trusted fun` that uses nothing needing trust; `--warn-redundant-conversions` (`W_REDUNDANT_CONVERSION`)
names a conversion that does nothing (`int(x)` of an `int`, or the widening of a
narrower integer to `int` where an `int` is taken as it is). They bypass the build cache to inspect the current
front end. Names starting with `_` are intentionally unused. Declaration
warnings also cover members and fields; they are not a general proof that all
unreachable code has been found. Editor clients request these checks through
the corresponding `unusedLocals`, `unusedParameters` and `unusedDeclarations`
initialize properties.

`--warn-json-construction` enables `W_JSON_CONSTRUCTION` suggestions for JSON
assembled with string interpolation/concatenation or standard `ByteBuffer`
`appendText`/`appendInt` runs. It is off by default. Tests, fixtures, plain data
strings, parsing/search inputs, comparisons and existing subparser literals are
excluded. The lint uses compiler types and declaration identities; unrelated
methods named `appendText` do not qualify.

`--warn-regex-construction` enables `W_REGEX_CONSTRUCTION` suggestions for
`regexCompile("literal")` calls, whose pattern `$regex("literal")` would check
during the build. It is off by default and independent of the JSON lint. The
suggestion carries an edit only for `regexCompile("literal").regex` with a
literal that has no escape and no `$` and that compiles: a bare
`regexCompile("literal")` yields a `RegexCompileResult`, not a `Regex`, so it
gets the suggestion alone. Calls with a run-time pattern, tests and fixtures are
not reported. Editor clients enable it with initialize option
`regexConstruction: true`.

Editor clients enable it with initialize option `jsonConstruction: true`.
Diagnostics carry edits only for complete, compact JSON with known scalar
values and no escaping, alias, effect or result-type ambiguity. String fixes
use `jsonStringify($json ...)`; safe owned-buffer runs use `$jsonw(buffer) ...`.
Other recognized constructions receive a suggestion without an edit. Enabling
the lint bypasses the native build cache so its warnings are computed afresh.

Compile-time build definitions may register additional program nodes through
the versioned compiler API. After the root succeeds, `build` drains the bounded
graph in declaration order; a requested program may add further nodes. This
mechanism is target- and framework-neutral—the compiler executes program,
artifact, and bounded external-target requests, while libraries own Android,
WASM, MVC, RPC, or packaging policy. The Android arm64 shared-library and
WASM/MVC module proofs plus remaining transaction/ABI work are documented in
`docs/programmable-builds.md`.

Long-lived builds additionally retain a module snapshot store in pure Abla.
Each snapshot atomically associates source text, scanned import edges, two
content fingerprints, and the observed file size/revision. On a watched
rebuild, unchanged modules reuse both their source and dependency scan; a
changed module refreshes only its own snapshot, and changed import edges select
the new active graph without accidentally retaining the old dependency. This
state also caches one dependency-fingerprinted staged AST per module path.
Imported compile-time subparser registrations participate in that fingerprint,
so changing a parser provider invalidates every later syntax tree that could
have invoked it. Keeping one AST version per path bounds edit-history growth.
This is deliberately distinct from the whole-graph native object cache. Typed
interfaces and independently emitted module objects are the next granularity
step; an edited graph still goes through whole-program semantic analysis and
code generation today.

## Run and REPL

`run` executes verified LLVM IR without compiling through C. The Abla-authored
ORC binding compiles it inside the compiler process and may retain the emitted
object in the run cache; no standalone executable link is needed for this mode.
A program that selects a host capability resolves its host functions from the
compiler process; no adapter library is built for the JIT.
`ablac repl` is a live run (`src/live_repl.ab`, where live mode runs: x86-64 Linux and macOS): one
program runs for the whole session and each line is a reload of it. A declaration (`fun`, `val`, `var`,
`class`, `import`, ...) replaces the one of the same name or is added (`defined`); a variable keeps its value
from line to line. Any other line is an expression whose value prints (an int, a string, a float; an array,
which does not interpolate, as `<array of size N>`), or a statement (`total += 5`). A line that panics prints `E_LIVE_PANIC` and its message on
stderr and leaves the session as it was; a change the running code cannot take is refused (`E_LIVE_SIGNATURE`,
...) with the old definition kept; a line that does not compile prints its diagnostics. `:reset` starts a new
program with nothing defined. Elsewhere `repl` compiles each line on its own in a child compiler, so only
declarations persist. In both, an entry whose bracket (`(`, `[`, `{`), string or `/*` comment is still open
continues on the next line (`....> `), so a function or class body can span lines; an empty line ends an
entry still open. `:help` lists the commands, `:type <expr>` shows the type of an expression without running it
(the live REPL; the compiler's own inference, through `#compiler.typeName`), `:load <file>` adds the file's
declarations in one reload (nothing runs; its `main` is `loadedMain()`, since the session's program has its own; a
file that does not compile leaves the session as it was), `:quit` (or the end of the input) ends
the session, and any other entry starting with `:` is an unknown command, refused without a compile. On a
terminal the REPL edits a line itself (`src/repl_editor.ab`, no readline): left and right, Home and End (Ctrl-A,
Ctrl-E), Backspace and Delete, up and down through the session's earlier lines, Ctrl-K and Ctrl-U cut to the end
and to the start, Ctrl-C drops the entry, and Ctrl-D on an empty line ends the session. The terminal's own settings are back while an entry runs, so
Ctrl-C interrupts it as before. `ABLA_REPL_EDITOR=0` (or `TERM=dumb`, or input that is not a terminal) reads lines as
they come.

The interpreter is not a second language implementation. Compile-time `#`
evaluation, `run`, tests, the REPL, and macro/subparser handlers share the same
instructions, values, limits, native registry, and diagnostics. The JIT is a
different execution backend for that IR and must pass interpreter/JIT parity.

### Live run: `ablac run` (`--no-live` to opt out)

In-process `ablac run` (with the default `--o1` or with `--fast`) runs the program so that its functions can be redefined
while it runs. It is the default where live mode is supported, x86-64 Linux and macOS (decision #65); `--no-live`
runs it as before, and elsewhere `run` is not live unless `--live` asks (no ablac is built for AArch64 Linux). `--built` and
`--release` ignore both without a warning, and `ablac build` and `ablac test` never build this way.

The functions of the program's own source files (not the standard library, the runtime or module
initialisers) are called through one table of code pointers: direct calls, function values, closures, thread
and generator entries and recursion all reach the newest body. The price is two dependent loads per call and
no inlining of those functions. A live run has its own object-cache key.

The program asks for a reload with `abla/live`, after its source files were edited on disk
(`tests/cases/live-jit/reload.ab` edits its own copy and reloads):

```abla fragment
import "abla/io"
import "abla/live"

if (liveAvailable()) {
    val result = liveReload()
    println(result.message)
}
```

`liveReload()` compiles the program's sources again as the next generation and keeps only the functions whose
code changed. It returns a `LiveResult` whose `status` is `applied()` (0), `refused()` (1), `failed()` (2) or
`unavailable()` (3: not a live run). Calls made after it returns take the new bodies; a thread that is
inside an old body finishes it on the old code; old code is never freed, so each applied reload costs memory (measured: 4 to 76 kB of code a reload; past 256 MB in a run, stderr says once that a restart gives it back);
the calling thread blocks while the compiler works. A refused reload changes nothing and the old code keeps
running; the message names the reason:

| Code | Reason |
|---|---|
| `E_LIVE_LAMBDA` | a lambda's captures, parameters or result changed (an edited or added lambda applies) |
| `E_LIVE_GLOBAL` | a new variable whose initializer reads a value computed before it, so it can't run alone (other new variables of the program's own files are initialized once when the reload applies; a new one of the standard library is refused) |
| `E_LIVE_SIGNATURE` | a changed parameter list or result of a function the running code takes as a value (anywhere, a lambda in another module too) or of a method; any other such function moves to a new entry: the running code keeps the old one, new code calls the new one |
| `E_LIVE_LAYOUT` | a class's fields or size changed, or a class was removed (a class a reload adds applies: the running code made none of it) |
| `E_LIVE_CALLER` | an unchanged function would compile differently (for example through an escape fact); the message names it and the edited callees |
| `E_LIVE_BUSY` | another reload is running |

A program that no longer compiles is `failed` with `E_LIVE_COMPILE` (the diagnostics go to stderr), and new code
that cannot be loaded is `E_LIVE_LINK`. A new variable whose initializer panics is `failed` with `E_LIVE_PANIC` and
the panic's message: the reload's code goes and the program keeps running with its variables as they were (a live
run keeps the runtime's panic recovery for it). `ABLA_LIVE_DUMP_MODULE=<prefix>` writes each reload module as
`<prefix>-<generation>.ll`. `ABLA_LIVE_TRACE` (any value) prints how many functions go through the
table; `ABLA_LIVE_DUMP=<dir>` writes each compiled body per generation as `<generation>-<name>.ll`.
Tested on x86-64 Linux and on both Macs (arm64 and Intel, in CI). What is built and what is not: [the design](design/live-jit.md).

`ablac run --watch` is a live run that reloads by itself: when one of the program's own source files changes, the
same reload runs and its outcome goes to stderr as one line, `ablac run --watch: applied: <functions>`, or
`E_LIVE_COMPILE` after the diagnostics. A save that does not compile keeps the program running its code, and the
next good save is applied. A changed signature that applies (the function is never taken as a value) adds a line
per such function, `live: <name>'s signature changed; callers redefined: <callers> (it applies when they are
entered again)`: a caller that never returns keeps its old body. A save the running code cannot take (a refusal: a
changed signature of a function taken as a value, a layout, a new global; or new code that does not link) restarts
the run: one line, `ablac run --watch: restarting the program:
<code>: <function>: <why>`, then ablac replaces itself (the same process) with a fresh run of the same arguments
and environment, so the program starts again on the saved sources and its state is lost (its descriptors close: the
standard library opens them close-on-exec). So does a save that adds the program's first `thread`, its first `region`
or background collection: a run loads only the parts of the runtime its program names. Windows cannot replace a process: there ablac starts the run as a child
process and starts it again. The restarted run takes its reason out of the environment before the
program sees it (`ABLAC_WATCH_RESTARTED`); if its first reload is refused for that same reason, it says so and keeps
running its code rather than restarting again. A reload the program asked for itself (`liveReload`) never restarts.
The program's `main` runs on a thread of its own, and the compiler's thread waits for the files to change (`abla/fs/watch`: inotify on Linux, kqueue on macOS,
through system calls, no libc; Windows compares the files four times a second). It lets a burst of writes settle (an editor saves in several steps: a quiet 120 ms,
at most about 3 s) and reloads only when a file's contents changed. Only the files the module graph read are
watched, not the standard library, the cache or output directories, and the list follows each reload (an added
import is watched from then on). `--watch` implies `--live`; it does not go with `--built`, `--release` or
`--no-live`. `tools/test-live-watch.sh` edits a running program, saves a broken file and changes a result type.

`ablac test --watch <files>` runs the tests and reruns them on changes to
their source files and imported modules outside the standard library.
Each run is a child `ablac test` with the same arguments, followed by one
line on stderr, `ablac test --watch: passed|failed; watching N files`.
When a directory is named, adding, removing or renaming a matching file also runs the tests.
The watcher refreshes the selected files even after a failure, and keeps watching if the last file is removed.
Saving a [fixture](stdlib/testing.md#reading-a-fixture) read at runtime does
not trigger a run. After changing one, run `ablac test tests` from the project
root to check the new data.

The wait is `run --watch`'s (inotify, kqueue or a timer, a burst of writes settles, only a change of contents runs
the tests). It runs until stopped. `tools/test-test-watch.sh` breaks and fixes a module a test imports, and saves one it
does not.

## Editor analysis service

`ablac analyze --stdio` is a persistent JSON-lines protocol, distinct from the
human REPL. `initialize` must specify `analysisMode: "graph-v1"` or `"graph-v2"`;
the legacy initialize without a mode is removed and returns
`unsupported_analysis_mode`. Graph mode permits one initialize per session.
Use the schema and message shapes in `tests/analysis-graph/session.mjs` and
`tools/test-analysis-service.sh`, rather than sending Abla expressions on stdin.

Graph clients can request `unusedImports`, `unusedLocals`, `unusedParameters`,
`unusedDeclarations`, `unusedTrusted`, `redundantConversions`, `redundantThis`
and `redundantAnnotations` in initialize. `unusedTrusted` gives each
`W_TRUSTED_UNUSED` hint a fix that removes the unnecessary modifier. `ablac fix --only W_TRUSTED_UNUSED` enables
this fix explicitly. `redundantConversions` offers to remove an unnecessary
conversion, and `redundantThis` offers to remove an unnecessary `this.`.
`redundantAnnotations` offers to remove collection annotations whose types can
be inferred from first use. `ablac fix --only W_REDUNDANT_ANNOTATION` enables
the same fix on the command line. These editor settings require an explicit
client request. The service does not evaluate compile-time program bodies as the removed legacy analysis path did.

The requests are answered in order, one reply each. A client that sets
`interruptAnalysis` in initialize (the capability `analysis-interrupt-v1`) may
send a `document/open`, `document/change` or `document/close` while an `analyze`
runs: the analysis stops, its reply is the error `stale_revision`, and the client
asks again after the edit. Any other request waits as before. A client that
wants an answer while edits keep coming holds them back until it has it.

## Compiler diagnostics

Every failed compilation renders at least one primary `error[E_*]` diagnostic
for every counted error. Parser diagnostics carry the normalized module source
identity and byte range. Extension-generated declarations additionally retain
their generated namespace and originating extension-expression range through
semantic analysis and typed IR lowering.

Failure summaries partition the total into parser, extension, semantic, and IR
counts; those four counts always add to the displayed total. A function-level
IR verification failure names the function and invariant category. Lowering or
emission failures that cannot be associated with a function use the explicit
`E_IR_UNCLASSIFIED` or `E_IR_EMISSION` fallback rather than disappearing into
the aggregate count.

`E_NATIVE_TOOLCHAIN` is reserved for a nonzero result from an external native
compiler, linker, or archiver. Compiler diagnostics, unsupported target or
artifact requests, and filesystem publication failures retain their own error
codes and are not relabelled as native-toolchain failures.

## Serve

`serve` is a persistent run mode intended for HTTP servers, build daemons, and
interactive applications. It content-fingerprints the complete imported module graph and
swaps code only after parsing, typing, compile-time actions, LLVM emission, and
native linking succeed. Watched rebuilds use the fast AOT profile. A failed edit leaves the previous valid generation
running. The supervisor currently uses validated native worker processes. An
Abla HTTP worker handles `SIGTERM` as a drain request: it completes the active
request, stops accepting, closes its listener, and exits. The supervisor waits
up to five seconds before force termination, then starts the next generation.
ORC resource trackers already support in-process code reclamation; moving the
network worker itself into that session remains a later concurrency milestone.
The supervisor retains module snapshots across accepted and rejected
generations, reports refreshed/reused module counts, and updates its watch set
from the newly active import graph.

`ablac run` executes once by default. With `ablac run --watch`, compatible
edits can take effect in the running process, and a failed edit leaves the
last working code in place. Use `serve` for a supervised native worker
that drains and restarts on a successful rebuild.

An ordinary compile-time action remains bounded and terminating. Network,
filesystem mutation, processes, clocks, and other ambient effects require
explicit capabilities and become recorded build inputs where reproducibility
is requested. A long-running server belongs to `run`/`serve`, even when its
startup and reload path evaluates compile-time Abla code.

## Resource safety

Compiler subprocesses and bootstrap generations always run behind the project
resource guard. The guarded `build/ablac` launcher enforces address-space,
wall-clock, CPU, and core-dump limits. REPL evaluations additionally use a
checked lexical allocation region and ORC resource tracker. The same region
checker is available to HTTP libraries, though request-handler adoption still
needs an explicit API policy for promoted response values and long-lived state.

The complete compiler rebuild uses
`tools/build-self-hosted-release.sh build/ablac.bin build/ablac-next`. It splits
deterministic LLVM emission, object generation, and linking into separate
bounded processes so the frontend and LLVM object-generation heap peaks do not
coexist. After emission it may reuse an optimized executable only from an exact
content-addressed match over the module, runtime inputs, host, toolchain, and
release profile. `ABLA_RELEASE_SELFHOST_CACHE=0` forces a cold backend. The
release gate still verifies byte-identical IR from the rebuilt compiler.

## Environment variables

| Variable | Effect |
|---|---|
| `ABLA_SYSROOT`, `ABLA_STDLIB` | where the toolchain's standard library and runtime are found (above) |
| `ABLA_LLVM`, `ABLA_LLD` | other prefixes of the LLVM and LLD the compiler links |
| `ABLA_DEBUG=1\|0` | debug information on or off, overriding the build profile ([debugging.md](debugging.md)) |
| `ABLA_CACHE_DIR` | where builds and `ablac run` keep their caches (default `build/.abla-cache`; `--cache-dir` wins) |
| `ABLA_MAX_MEMORY_MB`, `ABLA_MAX_SECONDS`, `ABLA_MAX_CPU_SECONDS`, `ABLA_KILL_GRACE_SECONDS` | the launcher's resource guard for the compiler and anything compile-time code starts ([performance.md](performance.md)) |
| `ABLA_MAX_STACK_KB` | the compiler's stack size in a packaged toolchain |
| `ABLA_NATIVE_JOBS` | how many parts of a large release module are generated at once; the output does not depend on it |
| `ABLA_CODEGEN_UNITS`, `ABLA_CODEGEN_JOBS`, `ABLA_CODEGEN_UNITS_MINIMUM`, `ABLA_CODEGEN_UNITS_TRACE`, `ABLA_CODEGEN_CACHE`, `ABLA_CODEGEN_CACHE_MB` | a development build's code generation units and their cache (above) |
| `ABLA_EVAL_STEP_LIMIT`, `ABLA_EVAL_DEPTH_LIMIT` | override the compile-time step limit or lower the recursion-depth limit ([compile-time.md](compile-time.md#limits)) |
| `ABLA_COMPILE_EVAL=auto\|interp\|jit`, `ABLA_COMPILE_EVAL_TRACE=1`, `ABLA_COMPILE_EVAL_DUMP=<dir>`, `ABLA_COMPILE_EVAL_PASSES=fast\|balanced`, `ABLA_COMPILE_EVAL_UNITS=0`, `ABLA_COMPILE_EVAL_TIME_LIMIT=<s>`, `ABLA_COMPILE_EVAL_TRIAL_STEPS=<n>` | run each compile-time site natively when the native tier can take it and in the evaluator otherwise (`auto`, the default, leaves a pass with no loop, recursion or call through a C function pointer in its sites to the evaluator, and first tries a site that can act on nothing outside it there within a step budget, default 1000000, `0` none; `jit` takes every site it can), or every site in the evaluator (`interp`), report each site's tier and why a site stays in the evaluator, keep the native slices, and bound one native evaluation (default 600 s, `0` none) ([compile-time.md](compile-time.md#native-evaluation)) |
| `ABLA_JIT_CACHE=0`, `ABLA_JIT_CACHE_TRACE=1` | turn `ablac run`'s object cache off, or report its decisions on standard error (above) |
| `ABLA_PACKAGE_CACHE` | the package cache directory ([packages.md](packages.md)) |
| `ABLA_KEEP_LLVM_TEXT`, `ABLA_LLVM_OUT_OF_PROCESS`, `ABLA_LLVM_VERIFY`, `ABLA_FAST_INLINE_THRESHOLD`, `ABLA_WASM_OPT_CORES`, `ABLA_SIDECAR`, `ABLA_NO_SIDECAR` | code-generation controls (above) |
| `ABLA_MACOS_SDK`, `ABLA_MACOS_LLVM_LIB`, `ABLA_MACOS_OPENSSL_LIB`, `ABLA_MACOS_CLANG` | cross-linking for macOS: the SDK, target libraries, and the `clang` used to link (default `clang`) |
| `ABLA_COMPILER_COLLECT_GROWTH_MB` | without a launcher memory budget, the compiler collects garbage each time its heap grows by this much (default 512; 0 never collects) |
| `ABLA_COMPILER_MEMORY_TRACE`, `ABLA_COMPILER_REACHABILITY_TRACE` | when non-empty, print the compiler's live memory per phase, or its reachability decisions, to standard error; `ablac analyze --stdio` prints `abla-analysis-memory <phase> <reachable bytes>` (after a collection) at the phases of each analysis (tools/test-analysis-memory.sh bounds the edit loop against the cold analysis) |
| `ABLA_EVAL_INDEX_CHECK`, `ABLA_OVERLOAD_CHECK`, `ABLA_BORROW_INDEX_CHECK`, `ABLA_RECEIVER_INDEX_CHECK`, `ABLA_EXPECTED_INDEX_CHECK`, `ABLA_MODULE_INDEX_CHECK`, `ABLA_LIFT_CODEC_CHECK` | compiler self-checks for its own tests: `=1` cross-checks a fast path against the slow one and reports any disagreement |

Source formatting, preservation checks and editor stdin usage are described in
[formatter.md](formatter.md).
