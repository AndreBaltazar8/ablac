# TODO

## Rules

- All open work on ablac is tracked here: the compiler, runtime, standard library, tooling and
  what packages need from them. Add new tasks as they come up.
- Each big item gets at least one commit of its own, and can take several.
- This file can be committed at any time, along with the work or on its own.
- As soon as a task is completed, take it off this file, in the commit that
  finishes it. Git history is the record of what got done.
- Only list what is really open. A task is done when it is verified where it runs (the tests,
  the fixed point, and the target or package it is for), not just when it compiles.
- The `worktrees/ablac-*` paths cited below were removed on 2026-11-07. Their text evidence
  is in `~/archive/ablac-cleanup-2026-11-07/evidence/<worktree>.tgz`, uncommitted prototypes
  in `dirty/`, and every branch in `ablac-all-refs.bundle` (see that directory's README).
- Any bug or error seen goes here right away, even if it looks minor or unrelated, with what
  was seen and how to reproduce it. Don't only mention it in a report.
- Keep the measurements on performance items, and what was tried and dropped, so nobody
  repeats the work. Date them: they go stale.

## Free heap memory in pieces too small to use after the helper's merge steps

Since the collector's helper merges in steps (`__ablaRuntimeHostFreeWorkerShared`), the editor's analysis of `src/orc_main.ab` (the whole
compiler) peaks 3.3% higher: 2,536 MB against 2,454 MB (medians of 3 runs, 2026-12-30). `src/core.ab` of abla-web is flat (+0.2%).
The heap never takes a chunk while the helper runs; the growth is between runs. Before `__ablaRuntimeHostHeapMergeForRoom` it was 7.5%:
the heap grew with 54 to 91 MB parked on average, and with it 9 to 28 MB. What is left: in one interval the heap took 60 more chunks (1 MiB
each) with about 400 MB in the bins, so the free blocks were probably too small. Not proven: record the bins' largest block at each
growth first. The old complete merge joined everything at once; the steps let the program split free blocks in between.
To reproduce: 9 comment edits of orc_main.ab in `analyze --stdio`, a runtime with the counters at `__ablaRuntimeHostHeapRefill`.

## Suite runner bare-compiler fingerprint (cx6)

`tools/run-tests.sh` assumes a custom compiler has a `.bin` companion when
fingerprinting it: `readlink -f` succeeds for a nonexistent leaf, then line 78
reports "No such file or directory" and the empty stamp clears the cache every
run. Reproduce by copying `build/ablac.bin` to `/tmp/ablac-direct` and running
`RUN_TESTS_FILTER=test-libcall-coverage.sh tools/run-tests.sh /tmp/ablac-direct`.
Check that the companion exists before choosing it (or use `readlink -e`).
Owner: ablac-0c (cx6), handling it on the runner track.
## Raw subparser lexical isolation ($sql, #1064)

Owner: ablac-89. bootstrapParseStagedRegistered discovers expansions from the
whole-file token stream. An unmatched Abla quote inside a raw provider body
poisons subsequent tokens even when parserRawTakeUntil consumes it correctly.
Historical brace-provider repro (cx8-sql build/sql/positive1-grammar.log):

    $sql { SELECT $$raw } ' " text$$ AS body }
    val next = 1

Also cover a $json$ tag inside a raw SQL body when abla/json is imported: the
reverse provider scan must keep that text opaque, while permitting delegated
Abla expressions with nested providers inside value holes. Phase 1 uses
$sql("...") and leaves brace syntax for generic forward raw isolation.
Reported to ablac-74 and ablac-89.

## Remove Python from the suite (#807): done

No tracked file is a Python script or calls the interpreter, and `tools/test-repo-language-guard.sh`
fails on any (there is no allow-list). Where Python was the oracle, its results are recorded and the
check runs without it:
- `tools/test-xtensa-assembly.sh` compares `assembly.ab` with what Espressif's SDK script (pinned by
  sha256 in `tests/cases/xtensa-routing/assembly-provenance.json`) printed, kept in
  `tests/cases/xtensa-routing/golden/`. To refresh them, run that script again on `firmware.s.gz` and
  `golden/edges.input.s` in the four modes (the provenance note says how).
- `tools/test-regex.sh` checks `tests/cases/regex/corpus.ab` against Python's `re` results in
  `tests/cases/regex/corpus.tsv.gz` (6000 pattern and text pairs). The oracle stays Python's `re`, the
  semantics abla's regex is checked against. Random patterns are tried again by `tools/fuzz/run --regex`
  against an oracle written in Abla with another algorithm (`tools/fuzz/regex_oracle.ab`, see
  docs/stdlib/regex.md); it also answers groups (Python's last-round rule), `findAll` and `replace`.
- The constant-time checker, the HTTP and event fixtures and the other suite scripts are ported (Abla
  or shell); the device-serial pty/termios oracle is `tests/cases/device-serial/driver.ab`.

## Abla without libc (#806)

André, 2026-11-12: Abla should never require libc. `tools/test-libc-imports.sh` (in the suite)
builds the programs in `tests/cases/libc-imports/` release and `--fast`, lists their dynamic imports
and the compiler's, and fails on one not in `tools/libc-imports-allowlist.txt`; the list is today's
set and only shrinks. Linux only: macOS keeps libSystem (its system calls are not a stable ABI).

Inventory on master b1d218e5, compiler 195f43b9's stage 2. Every program needs libc.so.6, libm.so.6
and libpthread.so.0; tls-http also needs libssl.so.3 and libcrypto.so.3. The programs are hello,
float-remainder, strings-arrays, files, tasks, threads and tls-http.

| Import | Release | `--fast` | Compiler | Emitted by |
|---|---|---|---|---|
| `__libc_start_main` | all | all | yes | crt1 from the clang link (`src/toolchain.ab:4272`); the backend writes a C `main` (`src/backend/llvm/exports.ab:1786`) |
| `malloc` `calloc` `realloc` `free` | all | all | yes | hosted runtime heap, pages and tables (`stdlib/abla/runtime/platform/host.ab:6-9`) |
| `memcpy` `memset` | all | all (`--fast`: memcpy only) | yes | LLVM's own lowering of `llvm.memcpy`/`llvm.memset` (`src/backend/llvm/core.ab:611`) |
| `syscall` `__errno_location` | all | all | yes | `ablaLinuxSyscall` lowered to libc `syscall()` plus errno (`src/backend/llvm/functions.ab:7140-7189`); the compact fatal path (`core.ab:428-457`) |
| `sigaction` `sigaltstack` | none on x86-64 Linux (rt_sigaction/sigaltstack by system call, naked rt_sigreturn restorer, step 4) | none | yes (ct_eval) | the stack-overflow guard in every hosted executable (`src/backend/llvm/debug.ab:734`, restore at 942-948) |
| `getenv` | all | all | yes | `ABLA_GC_LOOKUP`/`GROWTH`/`STRESS` (`host.ab:30`, 1015, 1946, 1969) |
| `fmod` `fmodf` | float-remainder | float-remainder | yes | float `%` as `LLVMBuildFRem` (`functions.ab:1947`); wasm32 uses `__ablaRuntimeFloatRemainder` instead |
| `pthread_create` `pthread_join` `pthread_mutex_init` | threads | threads (`--fast` tasks: join) | create, join | `host.ab:32-45`, 151, 167 |
| `pthread_mutex_lock` `pthread_mutex_unlock` | threads | all | | the heap lock (`host.ab:36-37`); release drops it from single-threaded programs |
| `backtrace` `backtrace_symbols_fd` `write` | | none on x86-64 Linux (frame-pointer walk with process_vm_readv, write by system call, step 8) | | `--fast` debug runtime (`debug.ab:1052`, 1079, 1141) |
| `signal` `raise` `getrlimit` `_exit` | | none on x86-64 Linux (rt_sigaction, tgkill, prlimit64, exit_group, step 8) | | `--fast` fault handlers and stack-guard handler (`debug.ab:643`, 803, 858, 925, 968) |
| `OpenSSL_version_num` (+ the SSL_* a connection uses) | tls-http | tls-http | yes, 27 | `stdlib/abla/tls/hosted/openssl.ab`; link trigger `src/toolchain.ab:3469-3480`, `-lssl -lcrypto` at 4358 |
| `dlopen` `dlsym` | | | yes | compile-time native calls (`src/ct_native.ab:36-37`) |
| `fork` | | | yes | compile-time processes (`src/ct_process.ab:9`); also `stdlib/abla/sys/linux/process:10` |
| `setitimer` | | | yes | evaluator time limit (`src/ct_eval.ab:534-536`, also its sigaction and sigaltstack) |
| `link` `utimes` | | | yes | codegen unit cache (`src/codegen_units.ab:44-45`) |
| `malloc_trim` | | | yes | `src/toolchain.ab:37` |
| `_longjmp` `getpid` | | | yes | recovery and the background free helper (`host.ab:29`, 31, 269, 1713) |
| `strlen` | | | yes | argv decoding (`functions.ab:5529`, 7106) |

Link flags: `-pthread` (`src/toolchain.ab:4273`), `-lm` always (4371; LLVM lowers floor, ceil,
trunc and round to libm without SSE4.1). (That was the 2026-11-12 inventory: a coverage build on x86-64 and AArch64 Linux has used
system calls and two internal helpers since, `src/backend/llvm/coverage.ab`; `test-libc-imports.sh` now builds hello and tasks with
`--coverage-functions` release and `--fast`, and fails on an import or a missing report.) Not yet covered by the test: the native `-l` libraries a
program names, and `abla/crypto/hosted` (libcrypto EVP through the manifest's nativeLibraries).

The compiler no longer links libssl or libcrypto: the compile-time evaluator's TLS (`src/ct_native.ab:28` imports
`abla/platform/host/tls`) is over `abla/tls/pure`, and the build's OpenSSL marker is the declaration `extern:"c" fun
OpenSSL_version_num(` (it was a text the compiler's own source held, which linked OpenSSL for every build of it).
It links libLLVM for code generation and the ORC JIT; libLLVM in turn needs libstdc++, libz, libxml2, libffi.

Status (compiler only): setitimer, link and utimes are system calls on x86-64 Linux (the compile-time
process capture also forks by system call), and the compile-time symbol lookup asks LLVM instead of
calling dlopen/dlsym, so the compiler imports none of them itself. libLLVM still imports dlopen and
dlsym, so the compiler process keeps libc (and libdl) until the compiler stops linking libLLVM
(step C).

What the libc-free runtime (Wasm and microcontrollers) lacks for a static x86-64 Linux executable:
a `_start` (argc, argv, envp, auxv, stack alignment, static TLS image and `arch_prctl`), the
`syscall` instruction for `ablaLinuxSyscall` (inline assembly already exists in the backend),
a 64-bit mmap-backed allocator (`platform/wasm.ab`'s allocator assumes 32-bit pointers),
`memcpy`/`memmove`/`memset`/`memcmp`/`bcmp` and `fmod`/`floor` in Abla, `rt_sigaction` with its
own restorer, `_setjmp`/`_longjmp`, and threads on `clone` and futexes with per-thread TLS.
The old `--target x86_64-linux-raw` (removed in 93ce196a, 17 Aug) had a C/assembly `_start`, one mmap
per allocation and inline `syscall`, and refused threads, TLS, signals and imports; it went because
the runtime moved to Abla, and `docs/freestanding.md` said it returns when start-up, allocation, panic
and entry are written in Abla or intrinsics. Its plumbing is still in `src/toolchain.ab`
(`rawTarget`, about 3354 and 4085-4098).

Done, 2026-11-12, in parallel (owner of the whole: ablac-c6): memory routines and float
remainder (step 1), inline system calls (2), stack guard and `--fast` runtime by system calls
(4, 8), futex locks (7a), the compiler's setitimer, link, utimes, fork, dlopen/dlsym and
evaluator signals, the libc-free start-up and static-pie link (6), clone threads (7b). Then the
default: an x86-64 Linux executable links libc only when the program brings a C library
(OpenSSL, nativeLibraries, extern "host", an extern:"c" the libc-free link can't resolve);
there is no option, and `ablac build --verbose` says why one linked libc. Still open: getenv
and getpid (3), the allocator on mmap (5), the stdlib's own fork, signal and fcntl,
_setjmp/_longjmp; until they land, programs fall back to the hosted link by themselves
(tools/libc-imports-static-pending.txt lists the guard's). Findings: our memcpy is memmove, as
glibc's x86-64 memcpy is, though no Abla runtime copy overlaps (#809: the stage builds and the
suite ran with a memcpy that trapped on overlap; only the test that overlaps on purpose
trapped); a raw clone thread can't run C library code, so clone threads only in
libc-free images. The compiler links libLLVM and OpenSSL until step C, which is André's.

Inventory 2026-11-15 (master `ede03cd6`, stage 2 of it; `tools/test-libc-imports.sh` plus a scan of every
`tests/cases/modules/*.ab` and every `abla/*/entry.ab` import, `--fast` and release, x86-64 Linux; the 12
`tests/cases/libc-imports` programs also with `ABLA_DEBUG=1` and `--target aarch64-linux`):
- Everything is libc-free by default now: getenv and getpid (step 3, `42c18ad4`), the allocator on mmap (5), the
  stdlib's fork/signal/fcntl, `_setjmp`/`_longjmp`. 128 of the 133 stdlib modules, imported alone, give a static
  executable; of the 519 module test programs 302 build static, 202 fail to build (the `invalid-*` negative cases and
  helper files) and 15 link libc: 11 import the compiler's own modules (libLLVM and libssl via
  `abla/platform/host/tls`), `tls` and `network-advanced` (`abla/tls/hosted`: OpenSSL), `import-alias-externs` (a user
  `extern:"c"` call to `sin`) and `unsafe-boundary` (`dlsym`): the last two are the by-design case (a program that names
  a C function links the C library).
- Debug (`ABLA_DEBUG=1`) and AArch64 Linux builds of the same programs are static as well; only `tls-http` links
  (OpenSSL), and has no AArch64 build (no libssl for that target).
- What is left for a Linux program that does not name C: `abla/tls/hosted` and `abla/crypto/hosted` (libssl,
  libcrypto), and no stdlib module outside them imports either (the importers are tests, `tests/cases/tls-mix` among
  them, NovaKind's signer and the compiler's `abla/platform/host/tls`).
- Shared libraries leave only the loader's `__tls_get_addr` undefined (emulated TLS, `test-libc-imports.sh`).
(1) `abla/tls/hosted` and `abla/crypto/hosted` were removed (#1282, decision #149 B). `tls-http` tests the pure stack without libc, and the OpenSSL CLI remains a peer and test oracle. NovaKind’s migration is tracked in #1017 while that project is parked.
(2, done 2026-11-20) `tools/test-aarch64-linux.sh` covers all 11
`libc-imports` programs (it ran 6 when this was written) and, new,
`tools/test-libc-free-programs.sh` builds every `tests/cases/modules/*.ab` `--fast` for x86-64 and AArch64 Linux and fails
on a program that links libc, or stops building, outside `tools/libc-free-programs-allowlist.txt` (a list that only
shrinks; 17 x86-64 programs link libc: the compiler's own modules, OpenSSL, a user `extern:"c"`), so a regression in
a stdlib area the 11 programs miss (sockets, processes, signals, stm) shows. The suite runs its x86-64 half; CI the AArch64 half
(the whole is 22 CPU-minutes, 4 on 8 cores, and took 25 on a CI runner); (3, done) the compiler's own `abla/platform/host/tls`
through `abla/tls/pure`, which takes libssl and libcrypto out of the compiler's 36 imports (step C, André's, listed
for completeness).

Step C, the compiler (decision #87, 2026-11-20, owner ablac-60): the compiler links LLVM's static archives and Abla's own C library, with no libc
and no libLLVM.so. Measured on stage 2's own object (14 MB: 309 LLVM C API functions, three libc ones): linked against libLLVM*.a, libstdc++.a, libz.a
and libgcc.a with no libc it leaves exactly 204 undefined symbols (the same with all LLVM targets or only X86, AArch64 and WebAssembly), which
`tools/compiler-libc-needs.txt` records and `tools/test-compiler-libc-needs.sh` checks (it needs the static archives: ABLA_STATIC_LLVM_LIB). By family:
fs/syscalls 32, process/signals/env 39, string/format/glibc-compat 30, math 25, locale/wide characters 41, pthread 14, memory 7, stdio 6, dl/unwinder 5,
time 4, arc4random 1. Of them about 30 run in a hello-world build (gdb hit counts over six workloads: malloc 1.6M calls, aligned operator new 218k, qsort,
file and mmap calls, getenv, exit, thread creation); fork/exec, every dl*, sigaction, all locale, strftime and math never ran. LLVM 23.1.3's archives have no
references to C++ exception machinery (built -fno-exceptions), so the unwinder is abort stubs; libstdc++ is the C++ runtime (the archives use its ABI and
ostringstream). The JIT (`ablac run`, the compile-time jit tier) finds process symbols through dlopen(NULL)/dlsym, which the own libc answers from a
table of its functions; dlopen of a real shared object fails, so compile-time `nativeLibraries` are not available in the static compiler (decision #88).
Alternatives measured and dropped: a static glibc link builds and runs but is still glibc and has no JIT symbols; musl dies before main (LLVM's static
recursive mutex has glibc's layout). Design: ~/agents-memory/abla/ablac-806-step-c-design.md. The steps, each gated, the dynamic compiler staying the shipped
one until the last: (1, done) the needs guard; (2, done 2026-11-20) `src/orc_main_static.ab` + `src/static_libc` (memory, files, process, strings, stdio, printf; aborting stubs for the
rest) + the toolchain's static link (`ABLA_STATIC_LLVM_LIB` set: no libLLVM.so, no libc, `-static-pie`, the archives of the three targets, libstdc++, libz,
a generated assembly file with the data symbols and the variadic printf entry points), built by `tools/build-static-compiler.sh`, single-threaded: a
97 MB static-pie with no needed library that builds hello, strings-arrays, files, float-remainder, tasks, threads and jwt-verify byte for byte as the
ordinary compiler does (`tools/test-static-compiler.sh`; it needs the static archives and skips without them). Found on the way: a C comparator returns
its int in eax with the upper half undefined, so `qsort` must sign-extend the low 32 bits (the first crash was a corrupt sort inside LLVM); the runtime
declares malloc/calloc/free/realloc itself, so their exports are abla_libc_* and the link binds the C names by --defsym; the compiler's own externs of
sigaction, sigaltstack, fork, dlopen and dlsym have 32-bit signatures an export cannot match, so those five are assembly jumps. Done 2026-11-21: (3) the remaining
families (wide characters, locale objects, collation, strtod through the stdlib's exact parser, UTC localtime/strftime, execve; the last 22 stubs by ablac-60-2),
(4) the C locale tables, (5) threads (futex mutexes, rwlocks, condition variables, once, per-thread errno, pthread_t = thread id, pthread_kill = tgkill),
(6) the dlsym table: `src/static_libc_symbols.ab` lists every symbol JIT'd code and compile-time `extern:"c"` calls may find (the library's exports, the compiler's
abla_ct_bridge_* entry points, the hosted runtime's pthread keys, itimers ...); a name missing there fails with "Symbols not found". The table comes from the
BUILDING compiler's source, so a table or toolchain change needs builders N, N+1, N+2 (compare N+1 with N+2). A shared object cannot be loaded (decision #88:
compile-time nativeLibraries and dlopen of a library are unavailable; the missing-symbol message says so), (7) math from the stdlib's own routines, and printf's
%f %e %g %a exact and correctly rounded (src/static_libc/floatfmt.ab, tools/test-libc-float-format.sh: 23,458 cases identical to glibc's output), (8) the verification
campaign: the static compiler built by itself is byte-identical; the whole suite with it as the test compiler passes (only test-libc-imports differed, since the
compiler has no imports: it accepts a compiler with no interpreter and no needed library); all tests/cases/modules programs and --emit-llvm text of float-heavy
programs are byte-identical from both compilers (same ABLA_SYSROOT and job counts: a bare static binary has no launcher); peak RSS building the compiler 1.67 GB
against 1.75 GB, hello 164 MB against 242 MB; (9) the switch is André's decision #90 (the release already carries the static compiler as an extra asset; the
`compiler` allowlist of test-libc-imports goes empty then; no fork archives are needed for Xtensa: the compiler never links Xtensa in process and test-llvm-xtensa
passes with the static compiler). The static compiler for AArch64 Linux (ablac-60-2) runs under qemu, JIT and the compile-time tiers included, on static archives built locally;
its CI cache workflow comes with batch DN. strtof rounds once to a float (36,040 strtof cases identical to glibc's). Known gaps: localtime is UTC, a few libm functions are
approximations by composition.

Step 5, the heap (ablac-87, branch heap-806-step5): the runtime heap's malloc, calloc, realloc and
free are Abla code over mmap, munmap, mremap and madvise on x86-64 Linux (`__ablaRuntimeHostHeap*`
in `host.ab`); macOS and AArch64 Linux keep libc's. Blocks have glibc's geometry (a 16-byte aligned
payload, an 8-byte header before it, t - 8 usable bytes) with boundary tags: a freed small block is a
push on the list of its size class (16-byte steps to 1 KiB, eight a doubling to 128 KiB) and an
allocation a pop; parked blocks are merged lazily (when allocation finds neither a parked nor a
free block that fits, or a good share of the heap is parked) into free blocks in size bins, a whole
free chunk is unmapped, a large free block gives its pages back (madvise), a merged block next to
the unused tail of the newest chunk goes back into it. A request over 128 KiB is a mapping of its
own (free unmaps it unless one of up to 16 recent mappings, at most 8 MiB each and 32 MiB in all,
can be kept for the next request; realloc of one is mremap). One futex lock (the runtime's), taken
only once a second thread (an Abla thread or the background-free helper) exists (a forked child
allocates nothing before exec, as the process module has it). `runtimeMemoryRelease()` trims the
heap like malloc_trim; the compiler calls it where libLLVM (glibc's malloc, no longer one
pool with the runtime heap) starts building the module, and in `bootstrapCollectAndRelease`. A call
site names libc only behind nested `ablaHostIsMacOS()` and `ablaSimdTargetArch()` tests (a helper
function is not folded in a `--fast` build), so no program or the compiler imports malloc, calloc,
realloc or free, release or `--fast`. Test: `tools/test-heap-allocator.sh` (every size 0 to 4096,
alignment, overlap, calloc over reused blocks, realloc across the small/large boundary, coalescing
and the return of chunks, a verifier of the boundary tags after random churn, four threads).
Measured against the glibc heap (instructions:u on one P-core; wall time and cycles move 30% with
the machine's load): perf trees +2.7%, strings -5.9%, maps -2.7%, json-megabyte +1.6% (peak RSS
1,057 MB against 1,017-1,507 MB, page faults 950k against 570-690k), 200-500 KiB buffer churn
+5%; `--emit-llvm` of the compiler 68.0 G against 67.9-68.9 G instructions, peak 1.45-1.53 GB
against 1.32-1.45 GB (tests/cases/memory-peak records the new level).

macOS keeps libSystem for system calls, malloc, threads and signals. Only steps 1 and 5 (in its
mmap form) apply there.

## Android build extension (#811)

- [x] **Android minimum API (decision #62, André).** Keep API 24 with the three pthread-key imports
  (`pthread_key_create`, `pthread_getspecific`, `pthread_setspecific`) that `abla/android/emutls` leaves; do not move to
  API 29 and its ELF TLS. No code change; recorded in docs/targets.md, Android row.

- [x] **Both NDK searches moved behind the Android build extension (decision #73, A; 2026-11-17, ablac-4e).** The compiler no
  longer looks for the NDK's compiler-rt builtins archive or the API 24 `libc.so` stub (`bootstrapAndroidBuiltins` and
  `bootstrapAndroidLibc` are gone; it reads no NDK variable). `abla/android/build`'s `androidNdkLookup` reads
  `ABLA_ANDROID_NDK`, `ANDROID_NDK_ROOT`, `ANDROID_NDK_HOME`, `ANDROID_HOME`, `ANDROID_SDK_ROOT` (and `ABLA_ANDROID_BUILTINS`),
  lists the NDK's folders with `Path.entries()` (newest version wins) and hands the two files to the linker through a new
  staged call, `defineTargetLinkInput(target, path)` (absolute one-line paths, at most 16 per target, after the object, in the
  target's cache identity). Build scripts that build an Android library add `#compilerGrant("environment")` and
  `#compilerGrant("filesystem.read")` (and the two to `compileCapabilities`); without them the build stops with
  `compile.effect-denied:<capability>:androidBuildArm64Library->androidNdkLookup->...` and a help line saying to add the grant.
  `tools/test-android-extension.sh` builds against a synthetic NDK (through `ABLA_ANDROID_NDK` and under `ANDROID_HOME/ndk`),
  checks `libc.so` is needed with it and not without, checks the missing-grant error, and its guard now forbids the NDK
  variables and `libclang_rt` in `src/`. The target-triple checks in `src/backend/llvm` (the arm64 Android library) are the
  remaining Android knowledge in the compiler (#811 debt: those are code generation, not a path search).
  **Release note:** "The Android NDK lookup moved from the compiler into `abla/android/build`. A build script that builds an Android
  library with it must grant `#compilerGrant("environment")` and `#compilerGrant("filesystem.read")` (and list both in
  `compileCapabilities` in abla.toml); the NDK is found as before (`ABLA_ANDROID_NDK`, `ANDROID_NDK_ROOT`, `ANDROID_HOME`...)."

## Shared-library exports (#811)

- [ ] **Stop-the-world collection, step (iv) (#811; owner ablac-4e).** Steps (i) to (iii) are in: threads register a record,
  a collection parks the others at their next safe point (byte threshold 0) and marks every chain, on Linux for a
  program's threads and a library's callers; a thread in `join`, a standard-library system call or a blocking C call
  counts as stopped (`tools/test-gc-threads.sh`: churn, hold, stale-claim, manual, blocked, hammer, echo), and so does a
  thread inside a call into the host (an `@hostImport` symbol; an export it calls from there takes the thread out of the
  stopped state until it returns: `tools/test-foreign-threads.sh`'s `-b` run).
  Open: (iv) macOS: the code is shared (the stop's clock, sleep and futex go through the Linux system call numbers the
  Darwin shim maps, in platform/darwin), `tools/test-gc-threads.sh` no longer skips on Darwin and has a step in the macOS CI job;
  nothing was run on a Mac when this was written, so the first CI run is the answer. Limits: a wait for a `Mutex` another thread holds and a transaction's `retry` now
  wait in native state, so a stop no longer waits 20 ms for them and gives up (`tests/cases/gc-threads/waiting.ab` and `lock-wait.ab`: one abandoned stop
  each before, none after); the short locks the collector itself may take while it holds the stop (a Shared's count lock) stay plain, since waiting for one in native
  state hung the churn test; the heap's and the stop's own futex locks still count as running (a stop waits 20 ms for
  a thread there and gives up, counted by `memoryHeapStat(8)`); a loop that never
  allocates has no safe point and holds up every collection while it runs; a hosted manual-collection program
  (`memorySetManualCollection` without a limit or growth call) that starts threads and can reach `memoryCollect` now keeps
  its safe points (`tests/cases/gc-threads/manual-bare.ab`: one abandoned stop before, none after), at the cost of rooting
  in such programs only; one without threads, or without an explicit collection, has none and is unchanged. Measured (ablac-74's request): the compiler's own build 52.2 s against 54.2 s, binary
  +0.39%, object +0.52%; NovaKind's signer (`--fast`) about +1.5% build time, binary +0.15%, object +0.19%.
  **Polling at every loop back edge: measured and dropped (2026-11-16).** A volatile load of a flag plus a branch to a
  cold call at every back edge (the cheapest poll that LLVM cannot hoist; the real one reads the collection
  threshold and the live bytes, so it costs at least this) against master `5dc81c4c`, `perf stat -e instructions:u`, one
  P core, alternating builds, mean of 3 runs (the counts are deterministic to under 0.001%): fib +0.00%,
  nbody -3.3%, matrix +20.2%, sieve +9.4%, trees +10.6%. The load blocks LICM, unrolling and vectorization of
  the loop it sits in, so the cost is far over the 1% bar; nbody's drop is a different unrolling choice, not a gain.
  A poll in a function without a frame would also need that function's live references rooted (a first try that
  emitted the existing allocating-loop safe point in every loop made sieve and trees panic with "stack overflow").
  A non-allocating loop therefore keeps holding up a stop until it ends, unless it is a spin wait (an atomic or volatile load in the loop), which is polled: a worker spinning while main made 3 GB of garbage peaked at 5.8 GB and never collected; with the poll 75 MB and 88 collections.

- [ ] **A child's first collection after a raw fork waits 20 ms for its parent's threads, then is abandoned (#811;
  2026-11-16, ablac-4e).** After the `fork` system call (an AArch64 Linux program's only fork) the child's registry
  still lists the parent's other threads until the next heap call repairs it (`__ablaRuntimeHostForkRepair`, through the
  wiped fork page), so a collection that is the child's first act (`tests/cases/fork-heap/syscall.ab`) starts a stop,
  waits the full 20 ms for threads that are not there and is abandoned: 20 ms a fork, 300 abandoned stops in that
  test, 5.5 s alone and 25 s on 2 CPUs beside two busy loops (`ABLA_GC_TRACE=1` shows them); the test now forks 100
  times. Measured: a fork check at the start of `__ablaRuntimeHostStwStop` removes the wait, but then the child really
  collects the whole inherited heap (about 300 ms each; the 300-fork run took 92 s of CPU and hit the CPU limit), where
  the abandoned stop skipped it, so that is not the fix. Idea to try: repair the registry without collecting (a check
  at the start of `__ablaRuntimePlatformMemoryCollect` that runs the repair and returns 0 once), so the child's next
  stop is a real one only when allocation pressure asks for it.

- [x] **A hosted shared library collects under allocation pressure by default (#811).** An export-only module used to be
  manual by default, so a long-lived `.so`, dylib or Android library never collected unless something called
  `memorySetCollectionGrowth`; `bootstrapLlvmNeedsCollector` now makes a hosted shared library (`bootstrapIrExportRuntime`)
  automatic, as a program with `main` is, and a library opts out the way a program does (`memorySetManualCollection`
  reachable from an export). Wasm, freestanding and compile-time slices are unchanged. Cost, measured on the Android
  test library built as an x86-64 `.so`: 51,536 to 67,048 bytes (+30%; the collector's code and the safe points), build
  time 0.89 s to 1.07 s. It exposed a recursion on Android: the emulated thread-local routines (`abla/android/emutls`)
  were rooted functions, so reading the root-frame head called them again; they are marked `@runtimeImplementation`
  (runtime implementations), and their `mmap` goes through the system call intrinsic, not the bracketed wrapper.
  `tests/cases/android-run` checks that its library, which asks for nothing, collects (`abla_run_collected`). A library has no process environment, so ABLA_GC_STRESS and ABLA_GC_TRACE never reached it and the `-t` stress runs of the library tests were not stress runs; `memorySetStress`/`memorySetTrace` are the calls for it, and the test driver passes the variables on.

## Bugs seen

- [x] Linux toolchain packaging could write its archive and then fail in its
  EXIT cleanup when the copied Clang resource tree contained read-only
  directories, as with the Nix resource directory. Restore owner write
  permission on the private temporary tree before removing it, preserving
  any earlier failure; `tools/test-package-linux-cleanup.sh` checks both a
  successful package and an injected packaging failure with 0555 directories.
- [x] Darwin's Linux-compatible `openat` shim dropped `O_NOFOLLOW` (131072), letting a
  direct caller follow the final symlink despite asking not to. The shim maps it to Darwin
  `O_NOFOLLOW`; `tools/test-open-nofollow.sh` checks file and directory links. Linux passes;
  Darwin behavior needs the macOS CI gate.

- [x] **A contract import does not carry a class its module reaches only through another module
  (NovaKind report 98, #698).** `import contract "api.ab"` where `api.ab` imports `mid.ab`, `mid.ab`
  imports `lib.ab`, and `lib.ab` declares `class Payload`, with `@server fun remote(): Payload` in `api.ab`:
  the client sees `Payload` as a nominal type (`compilerFindType` answers) but there is no declaration
  (`compilerFindClass` and `compilerTypeDeclaration` answer -1, `compilerTypeModuleIdentity` is `""`), so
  `Payload(42)` in the client fails `call.target:Payload`. Cause: `bootstrapContractImportRequired`
  (src/module.ab) follows a contract module's import only when the module it imports *directly* declares a
  class its shape mentions; `mid.ab` declares none, so `loadContract` stops there and `lib.ab` is never
  loaded. In NovaKind it surfaces in abla-one's `oneRemoteCodec` (`compilerFindClass(head) < 0`) as 3,312
  errors, a hidden value that "can't cross the network"; abla-one now says which import is missing
  (remote-hidden-class). Workaround: import the class's module in `api.ab` itself. A minimal repro is four
  files (`lib.ab`: `class TransitivePayload(val value: int)`; `mid.ab`: imports it, `fun transitiveMid() =
  TransitivePayload(42)`; `api.ab`: imports `mid.ab`, `@rpc fun remote(): TransitivePayload`; `main.ab`:
  `import contract "api.ab" as api` and `TransitivePayload(42).value`): v0.2.51 and master give
  `call.target:TransitivePayload`. **Tried:** following a non-aliased import transitively when a module it
  reaches declares a mentioned class (`contractReaches`, the shapes carried down through `loadContract`).
  The repro builds and returns 42, but NovaKind's client build then fails with 7 `interface.missing-member`
  errors (`OneApp.render`/`receive` on `NovaKindLanding`, `NovaKindRecoveredApp`, `NovaKindRecoveredLanding`,
  `XmlSink.write` on `NovaKindSaftSink`): the walk loads modules as contract copies (classes without their
  methods) before the app's ordinary import loads them in full. A fix has to load only the module that
  declares the class, skip modules the program loads in full anyway, and keep the contract-first and
  ordinary-first registration orders (tests/cases/contract-registration). The patch is not kept.
  **Fixed** (2026-11-10, `loadContract` in src/module.ab): when the direct import is not required, the
  module's plain imports are searched (`contractDeclarers`) for modules that declare a class the contract's
  shape mentions, and only those are loaded for the contract, with an edge from the contract module to
  each (not to the modules between). A contract module that is later loaded in full gets those extra edges
  dropped (`dropContractLoad`; they would otherwise make a second contract copy of a module the program
  also loads, `symbol.duplicate` on the standard library's json in NovaKind's app.ab), and the placeholders
  are removed before the graph is parsed. Tests: `tests/cases/contract-transitive` (the class only through
  another module, a module also imported in full in either order, the contract module imported in full
  elsewhere, the standard library's `Json` behind a middle module), run by `tools/test-contract-imports.sh`.
  NovaKind's `at-saft-client-state.ab` (3,312 errors) and `app.ab` build. Cost: a plain self-build
  `--emit-llvm` 73.88 G against 73.96 G instructions, and NovaKind's `app.ab` (a 60-import client) 670.7 G
  against 672.3 G (instructions:u, one build each, P-cores). Two classes of the same name in one closure is
  still E_IMPORT_UNQUALIFIED_AMBIGUOUS before any contract logic; mention matching is by name, as the
  direct rule's is.

- [x] **Master's Linux job failed from e031754a to 66d3dfec (2026-11-07), two flakes.** (1)
  `tests/cases/run-limited/parent-death.py`: the worker wrote `parent` once `child` existed, but
  the child creates that file empty before writing its pid, so the test read `''`
  (CI 42422564852, `suite-limited-runner`); fixed in 66d3dfec. (2) `test-jit-host-selection`:
  `modules/filesystem` exited 6, the `watchFile` check (CI 42425955626, `suite/84.log`); it
  passed in 42428033368 and locally. Not a coarse clock: that runner is 7.0.0-1017-azure
  (image ubuntu-24.04 20261101.360.1) and 200 back-to-back stat'd writes gave 200 distinct
  mtimes. Likely cause, unproven: the kernel's multigrain timestamps hand a fine stamp only to a
  file whose mtime was read since its last change, and `writeTextAtomic` renames in a new file
  that nobody has read, so it gets the coarse stamp, which can equal the old file's when both
  land in one tick. `watchFile` compared only the mtime; it now also compares size, inode and
  ctime. If `modules/filesystem` exits 6 or 7 again after that, the cause is not this.

- [ ] Additional `--fast` ELF sections: LLVM's in-process C API ignores
  `--function-sections`/`--data-sections` set through its command-line parser.
  A manual section screen moved relocated constants out of RELRO and is unsafe.
  Paired one-core builds changed fib 128,696 to 98,984 bytes (2.277 to 2.286
  billion instructions), JSON readers 494,952 to 467,536 (7.451 to 7.485
  billion), and NovaKind's tool 2,674,576 to 2,824,680 (31.794 to 32.779
  billion). Revisit only with LLVM-correct relocation and section rules.

- [ ] **A class's methods are all compiled, used or not** (abla-one, 0.2.29), so what only one method reaches stays in every program
  with the class: `val table = build()` read only by an uncalled method still runs at startup and links `build` (why abla-one's
  `Style.wrap` is an extension). The uncalled method is dropped by LLVM, its global's initializer isn't. Looked at 2026-11-02, not changed:
  `bootstrapSourceReachableDeclarations` walks every method of a reached class, and the lowering loop lowers them all, by declaration.
  It needs method-level demand in both, by called name, with what lowering inserts by itself (operators, iterators, delegates, drops)
  counted. Weigh against what removing dead functions before opt did to inlining ("`make test` under 2 minutes", below).
  Counting-only screen on `cf41f7f3` (2026-11-04): conservative called-name demand would skip 7/716 currently
  source-reachable method bodies in the compiler, 35/134 in abla-one's gallery/web, 3/89 in the frozen NovaKind tool,
  and none in the da5a939 firmware fixture. These are existing bodies absent from a shadow graph, not net savings:
  conservative called-name expansion also reaches extra classes. Their raw-IR shares are only 0.060%, 2.19% and 0.189%.
  Abla-one's three alternating baseline/instrumentation-off build pairs produced identical binaries: baseline median
  36.945G instructions / 3.03 s / 496,760 stripped bytes. Its 2,235/102,018 removable IR lines project about 0.066 s
  of build saving (2.19%), below the agreed 5% threshold; all 35 method symbols are already absent after O2.
  Only abla-one loses globals: `oneMemoScope=""`, `oneMemoBuilds=0`, `oneMemoKeys=[]`, `oneMemoEntries=[]`.
  A scratch IR replay replacing the two empty-array initializations saved 64 bytes (496,744 -> 496,680; 0.013%),
  with exact rendered HTML/stdout, below the 2% size threshold. This is an estimate, not a lowering implementation.
  Firmware's shadow graph conservatively keeps everything after `compiler.findFunction(sourceName)` in the
  compile-time metadata helpers in `abla/build`; that is not evidence of arbitrary runtime method reflection.
  Stopped without compiler changes: these inputs do not justify the reachability/drop/CT correctness risk.
  Raw counting pass, inputs, paired measurements and report: `worktrees/ablac-method-demand/build/method-lab/`.
  Rechecked 2026-11-10 (master `44eac47c` stage 2, after the --fast runtime pruning; scratch tools not kept). The
  `--fast -g` build's own LLVM text (`ABLA_KEEP_LLVM_TEXT=1`) for abla-one's gallery programs, with every function that
  no `main` or global initialiser reaches by a call or an address counted as dead: web 2.28% of the module's
  instructions, thin 1.72%, live 0.65%, and what is dead there is the runtime's backend-owned bridges (the 25 largest
  dead functions are all `self.`/`host.` runtime ones), no user method. That screen cannot see a method that only a class
  descriptor's wrapper reaches, which is the case that matters: a probe class with one uncalled method that calls
  `jsonParse` is 100,696 bytes without the method and 123,392 with it under `--fast` (+22.5%), 16,072 and 18,128 in a
  release build (+12.8%, the json module's globals and their initialisers). The counting screen above (0.06% of the
  compiler's raw IR, 2.19% of abla-one's, 0.19% of the frozen NovaKind tool) therefore stays the best estimate of what
  method-level demand would remove in real programs, below the 5% bar, and the item stays a no-go until a program is
  found whose dead methods carry a large dependency (the probe's shape).
  Decided no-go again 2026-11-16 (lead): the numbers above are the measurement; nothing was re-measured or implemented.
- [ ] Once during `make test` (2026-11-01), `tools/test-ct.sh` saw `python3: No such file or directory`
      and `suite-package-providers` failed to resolve a local git dependency, with neither recurring
      in the next runs. Suspected: the Nix profile changing mid-run. Not confirmed, but during a `home-manager switch`
      on 2026-11-01, `~/.nix-profile/bin/git` was missing for a moment.
- [x] macOS published-binary comparison: independent v0.2.47 tag rebuilds from its pinned
      v0.2.46 seed matched both raw assets byte-for-byte on macos-15 arm64 and
      macos-15-intel (2026-11-06, CI 42158176059). The opt-in CI input
      `macos_published_rebuild` retains toolchain provenance and strict Mach-O diagnostics;
      see docs/bootstrap.md. No normalization or signature exception was needed.
- [ ] ARM64 Android tagged pointers: runtime/stdlib address checks are corrected and
      deliberately tagged AArch64 TBI fixtures pass release/fast (CI42169396786;
      docs/design/android-tagged-pointer-audit.md). Collector ordering/extents are
      unsigned and page shifts logical; TLS control pointers use the -1 sentinel;
      RSA public range/alias guards ignore tag bits without changing actual pointers.
      On-device validation and dropping Mobile's `allowNativeHeapPointerTagging="false"`
      remain NovaKind's gate; no MTE or Android TLS interop claim from emulation.
      Compiler-host-only `ctNativeCheckedAddress` would need host-architecture gating
      if an ARM64 tagged-heap host compiler ever ships.


- [ ] **Differential fuzzer: cross-target compile-time tiers.** `--cross-target-tiers` builds a
  generated Wasm child under interp, jit and auto; Python expectations and byte-identical modules
  are checked, with trace-confirmed native sites and explicit float, pointer and target-probe
  fallbacks. Seeds 6101–6107 passed on the c1a93ef7 compiler; the tool suite includes two seeds.

- [ ] **Differential fuzzer: shared compile-time globals (#796).** `--shared-globals` compares
  Python-computed expectations in interp, jit and auto for array, map, object field, aliased array,
  called-function mutation and read-only controls; it joins the default mix now that #796 is fixed.
  Seed 5901 exposed all five mutable cases in jit and auto before the fix; interp and the read-only control agreed.
  The default mix also exercises #790 temporary owners in positional/named/constructor defaults and
  nested `if`/`when` arms, with Python-checked drop logs. On c1a93ef7, focused seeds 6002–6021
  (240 checks) and default seeds 6022–6041 (480 checks) agreed across all six modes; the tool suite passed.

- [ ] **`tools/fuzz-differential` findings** (2026-11-08; branch `fuzz-differential`). The fuzzer builds
  random well-typed programs (integers of every width with wrapping and shift edges, `f64`/`f32`,
  strings and interpolation, arrays, maps, classes, closures, `if`/`when`/loops, `any` erasure and
  equality) and runs them under native `--fast`, native release, the compile-time evaluator
  (`ABLA_COMPILE_EVAL=interp` and `jit`, every check behind `#`) and hostless Wasm (release and
  development modules, node). Found so far: (1) equality through `any` of two NaNs was false in the
  interpreter (IEEE) and true natively, in the JIT and in Wasm (payload bits); NaN sign and payload
  from arithmetic are unspecified, so bit equality was mode-dependent. Resolved by `any-eq-ieee`
  (erased floats of one kind compare as typed `==`); regression
  `tests/cases/fuzz-differential/any-nan-equality.ab` (also checks forms through array, field, `when`,
  f32 versus its bits). Open: whatever later campaigns report is listed here with its minimised
  program under `tests/cases/fuzz-differential/`. Campaign of seeds 13 to 20 (30 checks each, 6 modes):
  every disagreement was this one class, equality through `any` between a float and something else:
  `anyEq(-0.0, 0.0)` (native false, interpreter true), `anyEq(f64FromInt(1), 4607182418800017408)`
  (native true, interpreter false), `anyEq(f64ToF32(0.0), 0)` (native true, interpreter false), NaN with
  itself and with a payload. They are decided (a float never equals an integer, bec6dfcf; same-kind floats compare as typed `==`,
  `any-eq-ieee`) and kept as `tests/cases/fuzz-differential/any-mixed-kinds.ab`.
  After both: seeds 21 to 28 and 29 to 40 (30 checks each, six modes, 600 checks) agree; the generator
  did not yet draw `f32(literal)` conversions or f32 division by zero (added below after their evaluator fixes).
  Grown 2026-11-08 (branch `fuzz-grow`): checks for integer conversions between every width pair and
  float-to-integer saturation, generics (`Box<T>`, `Pair<A, B>`, generic functions over int, f64, string,
  u8, i32), interfaces with a default method and dynamic dispatch, nullable chains (`?.`, `??`, `when` on
  null, `int?`), Unicode strings (slices that cut a sequence, byte reads, ordering, iteration), and one
  panicking program per seed (index, slice, division, remainder, `filledArray`, `truncate`, `panic`: native
  and WebAssembly must print `before`, report `panic` on standard error and end with status 101). The
  language has no exceptions or recover, so a panic is the only failure to compare. Campaigns: seeds
  100 to 125 (older compiler, no `any`), 200 to 225, 300 to 351 and 400 to 451 (24 to 30 checks each, six
  modes plus the panic programs; 156 seeds, 4,368 checks): no disagreement. Seeds 400 to 451 also draw
  `f32(literal)` and f32 division edges (ablac-e5's evaluator fixes, 570b6462).
  Grown again (branch `fuzz-grow2`): arrays (append, index store, truncate, nested rows, `filledArray`,
  string arrays), `Map<string, int>` and `Map<int, int>` (set, get, has, remove, insertion-order `keys` and
  `values`, clear), and lambdas (captured counters, function values in arrays, `applyTwice`). Seeds 500 to
  535 (30 checks, six modes): no disagreement. Finding (evaluator, fixed by ablac-e5 in closure-eval,
  a1a06ad3): a lambda that called another lambda it captured failed under `#` with E_EVAL_EXPRESSION
  ("evaluating `call` `g`"); the evaluator boxes captured bindings and `evaluateCall` did not look through
  the box. Regression: `tests/cases/fuzz-differential/captured-closure-calls.ab`; the closure generator now
  draws `compose` and `{ x -> g(f(x)) + calls }`. Also drawn: sealed interfaces with an exhaustive `when`
  over `is` arms, and `for` over `until` and `..` ranges (empty, reversed, negative bounds).
  Seeds 600 to 620 clean with the sealed and range generators. Grown a third time (branch `fuzz-grow4`):
  `abla/regex` (compile errors, `matches`, `find`, `findAll` spans, `replace`) at run time and under `#`;
  seeds 701 to 720 (10 regex checks among them) agree in all six modes. There are no stepped ranges in the
  language, and class field mutation was already drawn (`Acc.total`).
  Fourth growth (branch `fuzz-grow5`): `abla/text` (search, `split`, `trim*`, `replace`, case, `pad*`,
  `repeat`, code point count, `codePointAt`, `codePointSlice`, `isValidUtf8`) over a pool with multibyte
  text, at run time and under `#`; seeds 901 to 920 agree in all six modes. The `any`, generic, interface
  and nullable generators are ablac-e5's; seeds 800+ are theirs, 900+ mine.
  Fifth growth (branch `fuzz-grow6`): `removeAt`, `removeLast` and `clear` on int and string arrays, and
  string arrays built from `split`; seeds 931 to 950 agree in all six modes with the v0.2.52 compiler. A
  first run with a pre-#703 compiler failed seeds 944 and 950 with the LLVM `fcmp` operand-type error: an
  `any` holding `u8(1)` or `true` compared with a float literal, which is #703, already fixed.
  Sixth growth (branch `fuzz-grow7`): optional values inside collections (`array<int?>`, `array<string?>`,
  `Map<string, int?>` with `??`, `!= null` and `has` against `get`); seeds 961 to 1010 agree in all six
  modes with the v0.2.52 compiler, and that range draws every generator together (ablac-e5's deep generic,
  interface, nullable and `any` ones included).
  Seeds 1011 to 1080 (every generator together, v0.2.52 compiler): no disagreement. Seventh growth (branch
  `fuzz-grow8`): `when` on ints (multi-value arms, `else`), strings and bools, nested `when`, and a subject
  with a side effect that must run once (`Acc.add`); seeds 1101 to 1140 agree in all six modes.
  Eighth growth (branch `fuzz-grow9`): `abla/regex` capture groups (`hasGroup`, `groupStart`, `groupEnd`,
  `group`, `matchFull`, replacement templates `$1`, `${1}x`, `$9`, `$$1`); seeds 1201 to 1240 agree in all
  six modes.
  Ninth growth (branch `fuzz-651`, ablac-e5): classes named `T`, `U`, `K` in the prelude beside every
  generic whose type parameter has the same name, and a `clash_check` over them. It found #733's reach (a
  flat `class T` broke the strict standard library's generics) and #742 (a class parameter bound to a class
  of its own name held back a method's lambda, fixed) and its other direction (a parameter bound to a
  class named like a parameter still open, `viaOpen(R(2)) { ... }` with `fun <T, R>` and a class `R`,
  fixed: the lambda gate reads what is open from the pattern and no longer from the substituted type).
  Tenth growth (branch `fuzz-grow10`, aimed at the map growth in place and the word-wise string equality
  of batch 15): map inserts and removes by the hundred over keys that share prefixes and suffixes and are
  built as slices and concatenations (sizes, insertion order, `has`/`get` probes); string equality and
  ordering at lengths 0 to 65, at offsets 0 to 7 of a larger string and with one byte changed at the start,
  middle and end; seeds 1301 to 1340 agree in all six modes with the batch-15 compiler.
  Eleventh growth (branch `fuzz-651`, ablac-e5): generic functions and a generic extension that take
  lambdas (`twiceOf`, `applyTo`, `Box<T>.mapBox`, with captured locals and chained extension calls), and
  resource classes whose `drop()` logs into a global (reassignment, `move`, block ends, loops, a temporary
  passed as a borrowed argument; the temporary is #736's case, so a campaign after #736 should show a
  changed log in every mode at once). Seeds 1200 to 1760 (post-#733 and #742 compilers, every generator
  drawn together) agree in all six modes; the only findings were #733 and #742.
  After v0.2.53: seeds 1941 to 2200 (the published v0.2.53 compiler; 2041 to 2100 at 60 checks per seed) and
  2201 to 2300 (batch 21's compiler: the interface index, the lowering type cache, the Wasm source map, the
  JSON `\u` decoding) agree in all six modes; no new finding.
  For #736 (a fresh resource that is only a temporary is dropped at the end of its statement): the drop check
  also draws a field read and a method call on a temporary, `if` branches, a safe call, an early `return` and a
  `break` over temporaries, and `--focus resource_drop_check` draws every check from it. Seeds 2341 to 2560
  (24 checks each, 2501 to 2560 all drop checks, 1440 programs) agree in all six modes on the drop-temporaries
  compiler, the evaluator's drop log included.
  Then labeled `break`/`continue`, `?? continue`, a labeled `do` block and Generators were added to it, and the
  drop check found two bugs on seeds 2641 to 2700: (1) the evaluator left a jump on the right of `??` as a value
  (`total += x ?? continue` under `#`: E_COMPILE_RESULT_NOT_LIFTABLE), #775, fixed on branch `elvis-jump` for
  assignments, unary operators and `if`/`while`/`do`/`when` operands; (2) fixed, not #736's (batch 23's compiler
  crashes the same way): a local Generator that a `for` in a borrowing callee has ended is dropped again by the
  caller's scope, a silent double free that crashes native code (--fast and release; Wasm and the evaluator are
  fine) in a later free (`host.__ablaRuntimeHostUnregister`, via `__ablaRuntimeGeneratorDrop`). Smallest program:
  `fun counted(limit: int): Generator<int> = generator { for (i in 0 until limit) yield i }`,
  `fun drain(values: Generator<int>): int { var sum = 0; for (v in values) sum = sum + v; sum }`,
  `fun once(round: int): int { val g = counted(3 + round); drain(g) }`, and a `main` that calls `once` for 40
  rounds and then appends 2000 strings to an array: segmentation fault. A loop over a borrowed generator now closes it
  without freeing the caller's handle; fresh generators given to borrowing calls remain caller-owned. The drop check
  draws the Generator shapes by default again (ablac-f3-2 saw the same class as the `test-labeled-loops` segfault of
  #736's first gate).
  Campaign of 2026-11-16 on `5dc81c4c`'s stage 1 (seeds 200000 and up, one slot hold each; no disagreement, crash or oracle failure): default 20 seeds x 24 checks in six modes; `--panics` 10 seeds; `--hosted-tasks` 10; `--shared-globals` 10; `--module-graphs` 8; `--subparser-graphs` 8; `--regex` 10 seeds x 2,000 patterns.

- **Conditional method receivers (#800).** A fresh affine receiver selected by an `if`, `when`, or block is held
  until its statement ends, in native and compile-time execution. Previously it leaked on both tiers.
- **Fresh `when` subjects (#804).** A fresh resource subject stays alive through the selected arm and then drops;
  it previously leaked.
- **Nullable loop sources (#804).** A fresh array selected by `??` belongs to the loop in native execution,
  matching the evaluator; its elements previously leaked.
- **Nullable field owners (#804).** A fresh resource selected by `??` stays owned until the statement using its field
  ends; previously scalar field projections could leak it.
- **Nullable borrowed arguments (#804).** A fresh resource selected by `??` and passed to a borrowing parameter
  now drops at the end of the calling statement; previously either selected arm could leak.
- **Discarded affine containers at compile time (#801).** A discarded fresh array or map containing resources is
  now dropped by the evaluator, matching native execution; its elements' destructors therefore run.
- **Loops over temporary map views (#801).** A fresh or moved map behind `values()` or `keys()` is held until
  the loop ends, then drops its values once. `values()` lends its elements; it does not transfer them to the loop.
- **Loops over owned containers (#801).** A loop takes and drops each element of a fresh or moved array per
  iteration and drops remaining elements on exit. A mixed borrowed/fresh source now refuses moving or awaiting its
  iterator: such code was accepted before but could drop the borrowed owner's element twice.
- **Generator loops over borrowed containers (#801).** A generator loop no longer drops a borrowed array or its
  borrowed elements; fresh selected array sources are dropped once when the loop ends. This fixes duplicate drops
  during iteration and when a suspended generator is closed. The evaluator also iterates borrowed map values.
- **Compile-time operator operands (#800).** Fresh borrowed extension arguments, including the second operand of an
  operator, are now dropped during compile-time evaluation in the same newest-first order as native execution.
- **Compile-time extension receivers (#800).** A fresh affine receiver of an extension call is now dropped at its
  statement boundary during compile-time evaluation, as it already was in native execution.
- **When match resource values (#798).** A fresh affine match value is now dropped after its comparison; previously
  it leaked. A borrowed match value remains owned by its existing owner, including in a mixed conditional match.
- **When condition temporary order (#798).** Each match condition now drops its temporary owners after comparison,
  before the next condition or selected branch. Destructor effects can occur earlier in both native and compile-time
  execution; multiple temporary-bearing conditions also compile correctly.
- **Exit statement temporary order (#798).** A `return`, `break`, or `continue` now drops the leaving statement's
  temporary resources before running the defers of the exited scope. Native execution previously ran the defers
  first while compile-time evaluation dropped the temporaries first; destructor effects can therefore change order.
- **Default-argument temporary owners (#790).** Temporary owners created while evaluating omitted defaults are now
  dropped: after callee locals for function and method prologue defaults, or at the caller's statement boundary for
  constructor and named defaults. Their destructors previously leaked or ran before a named call. This changes
  observable drop effects. Resource borrows cannot escape as returned values, stored values, or generator/task
  captures; a retained managed field remains valid and observes its owner's drop effects.
- **Nested temporary drop order (#790).** Temporaries within one statement now drop newest first even when an owner
  is built using another temporary or selected by an `if`/`when` expression. The previous inner-first destruction
  was observable in destructors. Conditions, subjects, short-circuit operands and explicit block statements keep
  their own boundaries.
- **Temporary affine-field projection audit (#788).** On master 83d65574, with a temporary
  `Holder(Item(1)).item` whose holder and item have `drop()` methods:

  | Use | Master result |
  | --- | --- |
  | `val x = Holder(Item(1)).item` | Rejected: `ownership.place-move-required:local.x` |
  | `take(Holder(Item(1)).item)` with `own` parameter | Rejected: `ownership.place-move-required:argument.function.take` |
  | `return Holder(Item(1)).item` | Rejected: `ownership.place-move-required:return` |
  | `x = Holder(Item(1)).item` or assignment to a field | Rejected: `ownership.place-move-required` |
  | `move(Holder(Item(1)).item)` | Rejected: `ownership.place-owner:` |
  | `inspect(Holder(Item(1)).item)` with borrowed parameter | Accepted; `inspect` and following statement run, neither holder nor item is dropped |
  | `for (v in Holder(generator { ... }).item)` | Accepted; generator closes, following statement runs, holder never drops |

  Therefore no accepted move-out of a temporary field was found in these forms; the accepted uses borrow or iterate
  the projection and leak its owner. #788 retains the owner without changing semantic acceptance.

  **Release note:** borrowing an affine field of a fresh temporary in an ordinary statement now drops the selected
  temporary owner at the statement boundary. Its `drop()` and owned fields' drops, previously skipped, now run; code
  with observable destructors can therefore observe new cleanup. Generator loops, including suspended machines,
  retain the owner until the source closes, then drop the owner.

  On master v0.2.55 after #736, focused resource-drop seeds 3041 to 3100 (24 checks each) agree in all six
  modes. The generator also draws two borrowed temporaries passed to one call and a temporary in the right
  side of a short-circuit condition; seeds 3101 to 3140 (24 checks each) agree in all six modes with those
  additions. The recorded-case fuzzer suite passes with the same compiler.

  The default mix also draws bounded gzip round trips over empty, random, repetitive and mixed bytes, checks
  the exact output bound and the one-byte-too-small limit, and prints a length and digest. Its oracle reports
  a shared wrong answer as a failure; a deliberately corrupted decoded value tests that control. The Elvis
  member check draws `?? return` and a compiler intrinsic argument, without a host dependency. Focused Elvis
  seeds 3251 to 3260 (12 checks each) agreed in all six modes on master 05ec434d, as did the tool's test
  suite. Default-mix seeds 3301 to 3320 (24 checks each) agreed in all six modes using master 26857d4a.

  After #778, the resource-drop check also iterates generators from a live owner's field, a global, and a
  borrowed parameter with early break, recording values and drop order. Focused seeds 3401 to 3420 and
  default-mix seeds 3521 to 3540 (24 checks each) agreed in all six modes on master 83d65574; the tool's
  test suite passed too. Nested generator-machine sources and temporary owners were covered separately later.

  After #784, `nested_generator_check` draws a live owner's field or indexed generator inside an outer
  generator, including conditional borrowed/fresh sources, inner breaks and outer drops while suspended.
  Focused seeds 3601 to 3620 (480 checks) agree in all six modes on master fbd02092; the tool suite passes.
  Temporary owner projections were excluded until #788. Before this addition, default seeds 3541 to
  3580 (960 checks) agreed in all six modes on the same compiler.

  `json_check` draws small nested values and tests both parse/stringify and directly built values against
  Python-generated expectations. It preserves insertion order and uses compact UTF-8, integer-only JSON;
  floats, non-finite numbers and lone surrogate values are excluded from valid inputs. It checks truncated
  input, bad escapes, lone surrogates, duplicate keys (rejected by default), and depths 64 and 65. Focused
  seeds 4321 to 4340 (8 checks each), focused seeds 4361 to 4362 (24 each), and default seeds 4341 to 4360
  (24 each) agreed in all six modes on compiler fbd02092. The tool suite and wrong-expectation control passed;
  unanimous nonzero exits now fail the comparison instead of masquerading as agreement.

  `yaml_check` generates small block/flow YAML and compares a semantic projection to Python's independent
  value oracle. It covers quoted versus Core-resolved scalars, aliases at the expanded-node bound, block
  chomping, malformed inputs and small limits; a wrong-expectation control detects a shared failure.
  Focused seeds 4421 to 4440 (8 checks each), 4461 to 4462 (24 each), and default seeds 4441 to 4460
  (24 each) agreed in all six modes on compiler fbd02092; the tool suite passed.

  A separate `--hosted-tasks` campaign draws fixed-order task awaits, resource cleanup and independent
  threads with Python-generated expectations. Native fast/release and CT interp/JIT are compared; task
  and thread fixtures independently assert hostless Wasm release/dev capability rejection, reported as
  unsupported rather than agreement. Hosted seeds 4521 to 4540 (8 checks each), the wrong-oracle control
  and the tool suite passed on compiler 0f39df87. Default seeds 4601 to 4640 (24 checks each) agreed in
  all six modes on the same compiler.

  After #788, the resource-drop and nested-generator checks draw temporary field, index and conditional
  owners and a temporary resource field passed to a borrowing callee, retaining drop logs. Focused seeds
  4851 to 4870 and 4871 to 4890 each passed 480 checks in six modes on e89d5e4e; the tool suite passed.
  `--module-graphs` generates strict direct, facade and diamond import graphs, duplicate names, cross-module
  generics, interfaces and compile functions. Seeds 4731 to 4736 passed all six modes with Python expectations
  in no-cache, isolated cold/warm and traced provider-discovery-hit builds, then after a provider constant edit
  and a signature/default edit. The entry sources stay unchanged during edits. Default seeds 5001 to 5040
  passed 960 checks in six modes with the 1210637a stdlib tree and e89d5e4e compiler payload.

  `--subparser-graphs` generates a separate registered provider, named/default/mixed calls, and generated
  expressions used as a loop source and a `when` subject. Python computes the expected output. It checks
  no-cache and isolated cache cold/warm, a traced hit on a pure helper, and a provider edit; registration
  providers themselves are not claimed as discovery-cache hits. Seeds 5411 to 5416 agreed in all six modes
  on the e89d5e4e compiler and 89e4596d sysroot. The tool suite passed, including interpreter/JIT expected
  refusals; the step-limit and `?? return` error controls each produced one diagnostic at the call site.

- [x] Compile-time writes are real writes (André, decision #72 A, 2026-11-15). Under `#`, `abla/fs` writes,
  moves and removals, and `compilerWriteFile`, go straight to the disk, as at run time, in both tiers and on
  every OS. The site's own system calls and the processes it starts see them, and paths outside the tree
  (`/tmp`) work. A failed build can leave partial output: what its sites wrote before the failure stays.
  `compilerWriteFile` keeps its project-relative paths and 16 MiB / 256 MiB bounds. The staging journal now
  only holds the toolchain's own sidecars. The private overlay that would have kept writes transactional
  (#68 B, branch ct-overlay at 31849f6b, local only) was declined. Parity: filesystem, http-advanced, tls,
  tool-support and network-advanced (jit) pass.

- [ ] Extend cross-target compile-time JIT portability only with evaluator parity (#789).
  The initial Wasm32-only allow-list covers integer/string/array/plain-class computations, SHA and known
  capability providers. Compiler/parser queries, indirect calls, resources, raw memory,
  `when is` interface dispatch, floating-point computation, target probes/SIMD/assembly,
  unrecognised modules/annotations and modules with implicit extension-field roots keep the evaluator.
  Prove those roots and their eager initializers before widening the rule; never emit the target platform runtime as host code.

- Cross-target JIT materialised global data (#797 part 2, landed in 1ec3d69b after #796): an immutable scalar global that no
  compile-time code writes is replayed in a cross-target slice although its initializer reads the environment
  (`val ASSET_HOST: string = #assetHost()`; `val ASSET_TABLE = #assetTable(ASSET_HOST)`); fixtures in
  tests/cases/compile-eval-environment.

## Tools (found porting NovaKind's scripts, 2026-10-31)

- [x] **Published Linux compiler portability.** Checked on the real v0.2.61 assets (2026-11-17). The toolchain
  archive's compiler asks for `/lib64/ld-linux-x86-64.so.2`, `$ORIGIN/../lib` and no glibc above 2.34, but its bundled
  libgcc_s (from Ubuntu 22.04) needs `_dl_find_object@GLIBC_2.35`: the compiler runs on AlmaLinux 9 (RHEL's glibc 2.34
  carries that interface) and fails on Fedora 35 (upstream 2.34, "version GLIBC_2.35 not found"), so the floor the docs
  gave, 2.34, was one too low; they now say 2.35 and name the RHEL case. The standalone `ablac-x86_64-linux` asset names
  a Nix-store loader (glibc 2.44) and finds libLLVM, libssl and libcrypto only through Nix-store RUNPATH entries: it is the
  reproducible bootstrap compiler, and the docs now say that. The release job runs
  `tools/test-linux-toolchain-portability.sh` on the archive: every 64-bit ELF file's loader, RUNPATH, glibc version
  needs and bundled libraries, then the compiler building a program in Ubuntu 22.04 and AlmaLinux 9. Nothing was
  changed in what is published; a portable standalone binary stays unneeded while the archive exists.

- [ ] **Abla-native Xtensa companion installer.** The explicit optional installer used only the Python
  standard library until `abla/compression` could inflate gzip and read tar with bounded, safe extraction. It is Abla now
  (`tools/xtensa-native`, packaged as `abla-install-xtensa`), with checksum and manifest verification kept. `gzipDecompress`
  now inflates a single member with a mandatory caller-provided output limit and CRC/ISIZE checks; the offline
  extraction and verification library is available, and the packaged Abla installer is tools/xtensa-native. On 2026-11-11, one P-core, release host build: a 4,420,000-byte repetitive
  input (12,921-byte gzip -6) took median 28.2 ms / 589.0M instructions versus gzip -dc 1.7 ms / 34.4M
  (16.6x wall / 17.1x instructions); a 4,843,520-byte tar of ablac src (896,025-byte gzip -6) took 64.2 ms /
  1123.7M versus gzip 7.2 ms / 64.0M (8.9x / 17.5x). Wall medians are five process runs, instruction medians
  four `perf stat -e cpu_core/instructions/u` runs; both include process startup and reading input. Abla materializes
  the result in memory while gzip writes to /dev/null. Tests: `tools/test-gzip-inflate.sh`. Descriptor-relative
  no-follow and exclusive filesystem primitives are in `abla/fs/secure`, with Darwin exercised in macOS CI.
  Native streamed extraction and download cap gzip input at 512 MiB and decoded tar at 1 GiB;
  `companionValidateArchive` retains its 128 MiB / 256 MiB in-memory limits. On the real Linux
  companion, three paired release runs on one P-core
  measured a zero-initialized byte-window prototype at 42.625G user instructions / 1.942 s versus
  44.752G / 1.958 s with an `array<u8>` window. The old non-streaming decoder was unchanged initially:
  paired builds before/after appending the streaming decoder measured 28,749,205,319 versus
  28,749,205,379 instructions. The collecting wrapper was gated on reaching within 5% of the old decoder
  on the real archive, repetitive input and source tar; its extra per-call and callback costs were profiled first.
  A 5M-instruction-period, unthrottled profile of the resource-source stream measured 42.686G instructions.
  Approximate self-instruction increases versus the original were 4.17G in Huffman symbol decoding,
  3.98G in bit reads, 4.33G in output/CRC, and 1.64G in the new byte-fetch helper. The actual source
  method ran about 469 times; the profile suggests per-bit source/reader rooting and byte-fetch calls
  as the first speed investigation. Outer-loop chunk/state costs cannot be separated in this profile.
  Keeping the Huffman bit reservoir and input position local reduced paired release-build user instructions
  (three runs on one P-core) from 42.689G to 28.072G on the 72 MB companion, from 850.712M to 848.709M
  on the repetitive input, and from 1.665G to 1.326G on the src tar. These streaming runs collect output;
  they include process startup and file reading. The companion result meets the instruction threshold for
  considering the collecting wrapper after the separately measured table and output-write experiments.
  On 2026-11-12, batching matched bytes into a reserved output stage reduced paired streaming
  instructions (three release runs, median instructions:u, one P-core): real companion
  28.071G -> 19.389G, repetitive input 848.403M -> 108.615M, src tar 1.326G -> 589.001M.
  A nine-bit Huffman prefix table, measured separately after batching, changed streaming
  instructions from 19.389G to 14.652G on the real companion, 108.615M to 109.708M on
  the repetitive input, and 589.001M to 469.980M on the src tar (same paired method).
  Before those steps, the prototype wrapper was 28.813G -> 28.071G on the real archive,
  593.392M -> 848.403M on the repetitive input and 1.128G -> 1.326G on the src tar.
  With both optimizations, the final collecting wrapper takes 14.652G vs 28.813G on the real archive,
  109.709M vs 593.392M on the repetitive input, and 469.981M vs 1.128G on the src tar
  (three paired release runs, median instructions:u, one P-core). `gzipDecompress` now collects
  `gzipStream`; a fixed transcript of the old decoder's mutation outcomes preserves parity coverage.
  The read-only
  `abla/archive/tar` reader now checks bounded ustar files/directories, paths, checksums and file-ancestor
  conflicts; links and PAX/GNU extensions are unsupported. On the SHA-verified Linux companion (30,720,987-byte
  gzip, 72,366,080-byte tar, 18 entries), a release gzipDecompress + tarRead test took median 1.553 s and
  183,952 KiB peak RSS (three runs, 2026-11-11); gzip alone took 1.563 s, tar scan over a cached plain tar
  0.027 s including reading it, and concatenating file slices 0.052 s including reading/scanning. The optional
  cached-archive test is `ABLA_TEST_XTENSA_COMPANION=<archive> tools/test-xtensa-companion-offline.sh`; the
  separately packaged native command passed the three-platform install probe in run `43169366077`.
  Streaming extraction of the real archive matched the Python tree and took median 4.23 s / 87,560 KiB
  across three release runs including spooling, two inflates, writes and verification; the earlier
  1.553 s figure covers gzip + tar only. With 4 MiB GC growth the same extraction took median 4.33 s /
  8,680 KiB; the native CLI uses that growth unless the user supplies a GC growth or stress setting.
  The complete release CLI, including real helper checks and activation in Ubuntu 24.04, took median
  4.40 s / 29,112 KiB peak RSS over three runs of one build; GNU time may include a waited-for helper's peak.
  A 300 MiB synthetic file installed at 96,796 KiB peak under the default GC settings.
  The offline test previously left published 0555 directories in build/, preventing ordinary clean and
  worktree removal; its exit trap restores owner write permission even when a case fails.
  The manual installed-toolchain probe used to exercise only the Python installer; its native matrix now
  builds a candidate release package with the checksum-pinned published compiler and runs the same real
  companion, codegen and tamper checks against the unchanged v0.2.48 integration parent.
  #807 installer follow-up after v0.2.57: add HTTP CONNECT through an `http://` proxy without
  credentials, with `NO_PROXY` and proxy selection on each redirect plus a local proxy test;
  add proxy authentication and HTTPS-to-proxy only if André asks. Until then, configured proxies
  are refused and the installer directs users to download separately and use `--archive`.
  The manual installed-toolchain probe and report were Python for test orchestration; #807 ported
  them to Node (tools/test-xtensa-installed.mjs, tools/report-xtensa-install-probe.mjs) with their three-platform,
  tamper and exact-codegen checks kept.
  The first six-leg probe exposed a Homebrew Intel setup failure before native installation: current
  llvm 23.1.5 has no Intel bottle. The probe now uses the release workflow's checksum-pinned 23.1.0
  Intel bottles; its macOS Intel native leg still needs a rerun.
- [x] `abla/yaml` provides bounded Core-schema parsing, checked emission and comment/format-preserving path edits;
      see [docs/stdlib/yaml.md](docs/stdlib/yaml.md) and the synthetic provision-mail fixture. NovaKind can adopt it after release.

## Compiler and stdlib

- [ ] **Function coverage: which source files a program ran (built and on master; designed 2026-11-10; asked for by NovaKind, todo 740,
  backed by their lead; with André as a decision because it is a new public flag).** NovaKind wants, per test suite,
  the list of `one/*.ab` files its live app executed, so that a change to one screen file selects only the suites
  that ran it. File level is enough; no lines. Nothing like it exists (`docs/coverage.md` is documentation coverage; no
  instrumentation, no LLVM profile runtime). Design:
  - **Flag and names.** `ablac build --coverage-functions` (a build option; part of the whole-build and codegen-unit cache
    keys, so a flagged and an unflagged build never share an object) and at run time `ABLA_COVERAGE_OUT=<path>` (`%p`
    becomes the pid; default `abla-coverage.<pid>.txt` in the working directory), one file per process.
    The hosted targets only (Linux x86-64 and AArch64, and the Android shared library below); Wasm, Xtensa and the macOS
    targets refuse the flag with `E_COVERAGE_TARGET` in the first version.
  - **Byte table.** In the LLVM backend's loop over `program.functions` (src/backend/llvm/backend.ab, where `abla.source`
    is added), a flagged build gives every emitted function a slot in one internal global `abla_coverage_hits: [N x i8]`
    (zero-initialised) and a `store atomic i8 1, ptr <slot> monotonic` as the first instruction of its entry block, before
    optimisation, so an inlined body still carries it and a function LLVM drops as dead loses its store with it (a
    function that never ran is correctly absent either way). A relaxed atomic store is a plain `mov`/`strb`: no fence,
    idempotent, so threads need nothing more. The store is not `volatile`: LICM may hoist it out of a loop, which keeps
    "ran at least once" true and costs less.
  - **Function to file.** `abla.source` is the function's name, not its file, but `BootstrapIrFunction.position`
    already maps to a source file: `debug.ab` builds `functionFiles` from `bootstrapIrSourceFiles` and the position,
    and only when `-g` is on. The flagged build computes the same table without debug information: a constant
    `[N x i16]` of file indexes (`-1` for functions with no position: compiler-generated wrappers and the runtime's own
    glue, which are left out) and one constant string of the distinct file paths, sorted bytewise at compile time
    (so the output order does not depend on module discovery order). Paths are the compiler's own spelling relative to the
    entry's project directory when under it (`one/screens.ab`), else as-is (`stdlib/abla/json/entry.ab`); a generated
    module is `<generated:name>`. To confirm before code: positions of functions restored from the lowered-function
    cache (`BootstrapIrCacheState`) keep their file index across builds.
  - **The dump.** A compiler-written `__ablaCoverageDump()` (the compiler already gives `__ablaDebugPrintStack` and
    `__ablaPanicContain` bodies this way): walks the `N` slots, sets a bit per file index, writes the distinct paths
    in table order, one per line, UTF-8, `\n`, no header, to `<path>.tmp.<pid>` and renames it over `<path>` (a reader
    never sees half a file). Only `open`/`write`/`close`/`rename` and static buffers, no allocation, so it is safe from
    a signal handler; the output path is read from the environment once at start-up into a static buffer. A once flag
    (`cmpxchg`) makes the first caller dump and the rest return, so several threads ending the process do not race.
    Called from: `exit()` (stdlib/abla/process/exit, before `exit_group`; `panic` reaches it through `exit(101)`), the
    return path of the generated `main`, and an explicit `coverageDump(path)` in a new `abla/coverage` module for a test
    hook (a debug endpoint, or a program that wants a dump before a long idle).
  - **Signals.** Abla has no handler API (`abla/process/signal` is signalfd, read in the program's own time), so a
    flagged build installs at start-up `rt_sigaction` handlers for SIGTERM, SIGINT and SIGHUP (and SIGSEGV, SIGBUS,
    SIGABRT, SIGFPE: a crash is when a coverage list is most wanted) that call the dump, restore the default
    disposition and re-raise, so the exit status is the usual 128+signal. A program that blocks those signals with
    `watchSignals` never runs the handler and ends through its own `exit()`/`main` return, which dumps. NovaKind's
    graceful shutdown is that second path. `SIGKILL` and an OOM kill cannot be caught: no file, and no `.tmp` is left
    (the rename is the last step). A periodic flush is not in the first version (it needs a timer thread).
  - **Android.** A shared library has no process exit of its own: the flagged build adds the dump to `.fini_array`
    (runs from libc's `exit` and `dlclose`) and exports `abla_coverage_dump(const char *path)` for the host app to call at
    the end of an instrumented test; the signal handlers are not installed there (the VM owns them). To confirm with
    NovaKind mobile: that the app is reached from `exit` at the end of an instrumentation run.
  - **Tests.** (1) A three-module fixture in which one function of module B is never called: the output is exactly
    the files of `main` and of what it ran, sorted, twice the same. (2) Each end: return from `main`, `exit(3)`,
    `panic` (101), SIGTERM with the default disposition (handler path, status 143), SIGTERM under `watchSignals`
    (graceful path), SIGSEGV from a fixture. (3) Two threads running functions of different modules. (4) SIGKILL leaves
    neither the file nor a `.tmp`. (5) A release build where LLVM inlines a small function: its file is still listed.
    (6) The flag on Wasm/Xtensa/macOS gives `E_COVERAGE_TARGET`. (7) **Bit-identical when off:** the release stage 2
    built from the change is `cmp`-equal to the stage 2 built from its base, and `--emit-llvm` of fib, maps and
    `src/orc_main.ab` is identical with and without the code present (the flag off must not even create the global).
    (8) **Cost when on**, instructions:u (`perf stat`, one P-core) and stripped size for fib, maps, trees,
    json-megabyte and NovaKind's tool: the bar is not a number but that the instrumented app runs NovaKind's suites;
    the expected shape is one store per call (fib, a call-bound program, is the worst case) and about 4 bytes per
    function plus the path table of size, and no change in compile time beyond the store insertion.
  Open for the owner (André) and NovaKind: the option name and whether it belongs in `abla.toml` as well, the path form
  (project-relative as above, or absolute), and the default file name. Estimated size: one backend change (about 150
  lines: table, stores, dump function, handlers), one stdlib module, one `.fini_array` entry for the library, a test
  script and docs/targets.md rows; 1 to 2 days with the gate.
  **Built (2026-11-10, branch `coverage-impl`; todo #756), where it differs from the design above.** The table is per
  source file, not per function: every instrumented function stores 1 into its file's byte (the file of the function's
  recorded position), so the dump needs no function-to-file table; files are the module-relative names, `./` and
  `x/../` folded, sorted bytewise (stdlib files read `stdlib/abla/...`), deduplicated. The dump is written in IR in
  `src/backend/llvm/coverage.ab` with libc (`getenv`, `strstr`, `snprintf`, `open`, `write`, `rename`): `exit`
  (stdlib/abla/process/exit) calls it at its top when the flag is on, the C `main` before it returns, and SIGTERM,
  SIGINT and SIGHUP handlers dump, restore the default action and re-raise (status 143 for SIGTERM). No crash
  signals: the debug fault report and the stack guard own them. The handler runs `snprintf` and `open`, which are not
  async-signal-safe; a signal that lands inside `malloc` can deadlock the dump (the process then ends as it would
  have, without a list). A fork without exec inherits the once flag, so the child dumps its own copy under its pid,
  which is what `%p` is for. The store is made before optimization, so an inlined body keeps it. Per file rather than per function: the consumer wants files, a per-function table would need a function-to-file table in every flagged binary, and the output (sorted, deduplicated paths) does not change if it becomes per-function later. `--coverage-functions`
  bypasses the build caches; any target but a hosted Linux executable is refused with `E_COVERAGE_TARGET`
  (macOS, Wasm, Xtensa, libraries). **Libraries and objects (branch `coverage-android`):** a Linux shared library or object (no `main`) dumps from a
  private `.fini_array` entry (`llvm.global_dtors` is left as data by the library build) and exports a weak
  `abla_coverage_write(const char *path)` for a host that wants the list at a moment of its own (an Android app is
  usually killed, never exits). A host with several flagged libraries gets one list at process end through `ABLA_COVERAGE_OUT` (same pid, the last rename wins), so it calls each library's `abla_coverage_write` through `dlsym` on that library's own handle. The `.fini_array` entry is a constant pointer: drop `LLVMSetGlobalConstant` if a strict `-z text` Android link complains. The two-library test asserts only that they link and run. Libc-free
  targets are refused. **Nested builds (#781):** the outer `--coverage-functions` applies to supported recursive
  `buildProgram` nodes, and bypasses each instrumented node's cache. An unsupported outer target is refused; an unsupported
  child builds uninstrumented with a warning naming its program, target and artifact, because graphs may mix Android,
  Wasm and host tools. Android hosts can call the object's weak `abla_coverage_write(path)` and retrieve the resulting file;
  device retrieval still needs verification. The `abla.toml` key remains open. Tests: `tools/test-coverage.sh`
  (files at main's return, `exit(3)`, `panic`, `%p`, nothing when the variable is unset or the flag is off, SIGTERM 143,
  SIGKILL leaves neither file nor `.tmp`, macOS and raw Wasm refused). Flag off: `--emit-llvm` of fib, maps, trees and
  strings is identical to the base compiler's apart from the sysroot path inside `abla.source` attributes. Flag on
  (release, one P-core, `instructions:u`, after the runtime's own functions stopped being marked): fib 8,774 M to 9,641 M
  (+9.9%, a call-bound worst case: one store per user call), trees 8,923 M to 9,125 M (+2.3%); the binary grows 2.4 KB (fib)
  and 2.7 KB (trees). Review fixes (ablac-e6): the temporary is `<path>.tmp.<pid>`; a path of 4096 bytes or more is refused;
  compile-time slices are never instrumented; a thread that finds the dump under way waits (up to about 5 s) for the
  winner to finish. Signal handlers still call `snprintf`/`getenv` where the dump goes through libc (shared libraries and
  objects), which are not async-signal-safe. **By system calls** (#806, 2026-11-12 on x86-64; 2026-11-15, ablac-9e, on
  AArch64): an executable that runs without libc reads the path from main's environment vector and writes with system
  calls; the string helpers (getenv, the `%p` and `.tmp.<pid>` composition) are IR now, shared by every such target (they were
  x86-64 assembly, so an AArch64 `--coverage-functions` build failed to assemble: `popq %rbx: invalid operand`). AArch64
  installs its handlers with SA_RESTART alone (no restorer of its own: SA_RESTORER with a null one would return to 0).
  `tools/test-coverage.sh` runs the fixture under qemu-aarch64 (--fast and release; SIGTERM in --fast, whose wait loop a
  release build removes). **macOS executables** (2026-11-15, ablac-9e): the same dump by the BSD system calls (getpid 20,
  open 5 with Darwin's O_WRONLY|O_CREAT|O_TRUNC, write, close, rename 128, kill 37, select 93 for the pause, sigaction 46
  through the program's own trampoline), so the flag adds no libSystem import; `tools/test-coverage-macos.sh` runs it in
  test-macos-host on both Macs (Mac evidence comes from master's CI). macOS dylibs stay refused (#833).
- [x] **abla-pdf signs through the released `abla/crypto/rsa`** (since its 1a2c416, as abla-saft does). Its
  64c36d1 checks signatures against OpenSSL and against the old signer, byte for byte, on ablac 0.2.45.
- [x] **Encrypted RSA key import:** pure PBES2/PBKDF2 SHA256/SHA1 + AES128/256-CBC PKCS#8 and MAC-verified DER PKCS#12 key bags, with owned passwords and bounded work. Legacy PBES1/RC2/DES and broader PFX formats remain unsupported; see [the scope and limits](docs/stdlib/encrypted-keys.md).
- [x] **Native crypto timing measurements.** Opt-in [tools/ct-timing](tools/ct-timing/README.md) runs pinned
  fixed/random TSC experiments with Welch tests, pooled pilot crops and a required early-exit control.
  [Results](tools/ct-timing/RESULTS.md): no leak detected at 40,000 samples on each of 14 available x86-64
  primitives; this is not a constant-time proof. `tools/test-ct.sh` remains the static assembly check.
- [ ] **Crypto timing on ESP32-S3.** Xtensa is still compiled and read only; no hardware timing campaign exists.
- [ ] **`--fast` builds are read on every target; the Xtensa one is partly unplaced.** `tools/test-ct.sh` builds the fixture
  object with `--fast` and the checker follows every call into its callee (`--follow-calls`; recursion, indirect calls
  and callees outside the object still fail), with controls for a leak and for a secret stored through a pointer inside
  a callee. **x86-64** (2026-11-10): all 64 fixtures read clean in both `--fast` builds; `fast-known.txt` is empty.
  - The 26 it listed failed on the type-tag check of an erased scalar conversion (`abla_as_i64` →
    `__ablaRuntimeRequire` → `__ablaRuntimeTag`). That was the checker's limit, not the lowering's. An unoptimised
    build boxes the value in a slot (a 32-bit tag written as a constant at 0, the payload at 8) and passes the slot's
    address, and a callee given an address it can't place read every byte as secret.
  - The checker now passes a frame view with such an address: which of its 64 bytes the caller holds secret. A callee's
    stores through it come back to the caller's slots, and its spills and reloads of the address are followed.
  - A call no longer makes every slot of the caller secret when it provably can't touch the caller's frame: every frame
    address it got went as a view, it wrote no memory but its own frame and the view (`wroteout`), returned nothing
    derived from one except the address itself (`escape`), and no frame address was ever stored or left in another
    register (`frameleak`).
  - A store through a register copy of a frame address (`lea N(%rbp), %rax` then a store through `%rax`) now updates
    the slot; before, it was missed even in release reading.
  - Fourteen hand controls in `frame-view-x86.s`. Clean: the tag read, also after a spill. Found: a branch on the
    payload, a secret written over the tag, the address returned and written through, stored in a global, passed on
    to a callee that writes, an indirect call, a secret past the 64-byte view (read, or written), a box whose tag is the
    secret, the caller's frame written above the callee's return address (by `mov` and by `rep stos`), and the
    own-store through a copy.
  - The release reading is unchanged, byte for byte: master's checker and this one give identical logs on the release
    x86-64 object (64 fixtures and the 16 leaks, with and without `--follow-calls`) and on its residue entries.
  - Not covered, as on master: a callee that writes into its caller's frame with `rep stos` while the caller has no
    frame address at all reads clean (no compiler emits it).
  - Once past the tag checks, no fixture showed a real secret branch from unoptimised lowering. The three `jge`s and
    the secret addresses that appeared on the way (loop bounds in `pbePadBody`, `rsa_crt_recombine`, `aes_block_io`;
    `bnStore`'s address) were slots made secret by the old "a call may write any slot" rule.
  - No fixture fails on a division by a secret (the old list had none; `ct_leak_divide` is still found). **AArch64** follows `bl` and tail calls (arguments
  per x0 to x7 and v0 to v7, results in x0, x1 and the vector registers, x19 and up kept, a frame address passed makes the
  frame's slots secret after the call), names stack slots by their distance below the entry stack pointer so `sp`- and
  `x29`-relative accesses to one byte agree, and reads the `--fast` object with all 64 fixtures clean
  (`fast-known-aarch64.txt` is empty). **Wasm** follows `call <function index>` (the module's types, imports and
  bodies are read from the binary; arguments off the operand stack with their taint, results back on it; imports and
  `call_indirect` are refused), looks fixtures up by export name when the module has no name section, and reads the
  `--fast` module with all 63 fixtures clean; that module builds on the default in-process route (it aborted on the
  constant-time barrier's inline assembly, "Inline asm not supported by this streamer", until the WebAssembly asm
  parser was registered there: `tools/test-wasm-ct-barrier.sh`). **Xtensa** follows windowed
  `call4/8/12` (the callee is named by the call's relocation, or by the literal a long call loads; the window
  registers come back from a(rotation+2); compiler-rt arithmetic helpers such as `__moddi3` are accepted with public
  operands, a secret shift count is refused (the helpers branch on `count >= 32`), and `__muldi3` relies on the core's
  32-bit multiplier, which the ESP32 and ESP32-S3 have), tracks a frame register (`mov a7, a1` and `addi`/`add` of constants) so an unoptimised frame is addressed
  exactly, reads the AES key functions and bignum routines with calls followed, and reads the `--fast` object: 47 fixtures
  clean, 16 listed in `fast-known-xtensa.txt` as `unplaced` (the unoptimised bignum code indexes frame arrays at
  offsets the checker can't place, and what it loads from there reads as secret; those 16 are blind in the fast build,
  and their release read is the real check). Hand-written controls for all three:
  `follow-a64.s`, `follow-wasm.s`, `follow-xtensa.s`.
  **Xtensa `--fast`** (2026-11-10): all 63 fixtures read clean, and `fast-known-xtensa.txt` is empty. The 16 it
  listed were two checker bugs, each unsound as well as noisy:
  - This LLVM's disassembler prints every `addmi` immediate as 0, so a slot at a1 plus `movi`/`addmi`/`add` was placed
    256·k bytes off. The immediate is now read from the instruction's third byte.
  - A load (or `l32r`) kept its destination register's frame-offset and constant tags, so a heap store through a
    register that had once held a frame address was placed in the frame. Loads now clear them, as calls do for the
    callee's window. A frame address spilled to a placed slot is remembered there, so its reload is placed again
    (the record goes with any store into those bytes, a move of a1 or a call given a frame address). A frame
    address stored anywhere else, or lost that way, makes a later secret stored through an unplaced register dirty
    the whole frame (review by ablac-19: controls `reload_same`, `reload_clean` and `reload_moved`).
  - On master both ways go wrong: a real secret branch on such a slot is missed, and a public neighbour is reported.
    The first four controls in `frame-place-xtensa.s` are each the reverse on master.
  - With the slots placed, the largest --fast function (secret_inverse, 27,047 instructions) takes more than the old
    200,000 fixpoint steps, so the guard is now 3,000,000. A register's constant counts only where the paths that
    meet agree on it. Where they disagree, what is made from it is marked unknown for good (`sb:r:?`, `const:r:?`;
    review by ablac-f3-2, control `const_loop`). Without the mark, an address made from the first path alone stays in
    the successor (states only grow), and a loop's later secret store was placed at the first iteration's slot; master
    misses `const_loop` too.
  - Still open, the same family: a register that is a frame address on one path and not on the other keeps its one
    frame offset after the join. A secret stored through it is placed (conservative), but a public store through it
    clears that slot although on the other path it wrote elsewhere. Not hit by any fixture; a fix would mark a
    register's offset unknown where one path has none, which needs the joins to see absence (they are plain unions).
  - The fixpoint takes the lowest instruction first, each queued once, and the Xtensa step indexes a state's
    register tags once: test-ct went from more than one 10-minute hold to 137 s (master 187 s), with every target's
    reading byte for byte unchanged.
  - The Xtensa `--fast` residue lists grow with the 16 entries now read: their unoptimised work goes deeper than the
    fixtures' 1024-byte wipe (`residue-known-xtensa-fast*.txt`), as the four already listed did.
  - The release Xtensa reading is unchanged, byte for byte: identical logs from master's checker and this one on the
    release object (63 fixtures and the 16 leaks, with and without `--follow-calls`) and on its residue entries.
  - No real secret branch from unoptimised lowering showed on any target.
- [x] **Close the temporary-resource drop gaps (#736 follow-up).** A fresh resource that is only a temporary is dropped at
  the end of its statement (docs/ownership.md) on every path this item listed, checked one by one (2026-11-15): the
  receiver and arguments of an extension function or operator, of interface dispatch, default bodies and interface
  extensions, of generic functions, generic class methods, bounded generics and generic extensions, and of named,
  default, overloaded and indirect calls. Compiled code (release, --fast, JIT) already did after the later #736
  follow-ups; the evaluator kept a receiver that a resource interface's default body answered, and could not call an
  extension function of an interface at all, both fixed. A built-in container method takes a resource only to own it
  (`append`, a map's `set`), so a temporary reaches one only through a field or a method's result, which drops as any
  receiver. Cases: tests/cases/drop-temporaries/{extensions,interfaces,generics,call-forms}.ab, each compared with `#`.
- [ ] **Secret residue is checked for stack slots on x86-64 and AArch64 release and on Xtensa, not on Wasm.** `--residue` fails an entry that returns with a
  secret in a slot of its frame, or that gave a secret to a callee and didn't wipe the stack below it
  (`abla/ct/scrub`; the checker reads the callees' depth and the size of the wipe). Every fixture's residue entry
  (`@noinline` worker, then the wipe) passes, and `residue-known.txt` has no entries. The AES and RSA private entry
  points (including key reading, export and generation) and the password entries of `abla/crypto/pbe`
  (`cryptoPassword`, `pbeOpenPkcs8`, `pbeOpenPkcs12`) call the wipe and are run against it (the run scan reads an
  encrypted PKCS#8 (SHA-256 and SHA-1 PRF, AES-128 and -256, 3072- and 4096-bit keys) and a PKCS#12 (SHA-256 and SHA-1 MAC), each with the right password, a wrong one, a truncated input and a changed last byte; without the wipes the first three leave 704, 1,024 and 2,784 bytes). A panic inside an entry leaves the process and is not wiped. Not checked: registers (measured once: after `aesCbcEncryptPkcs7` returns, xmm0-15 hold only the constant masks 0x10, 0xff and 0x2f, no key or text bytes; the static checker can't read the real entries' registers, since they branch on secrets by design, and the fixtures return only their result in rax), the GC heap,
  Wasm (no native stack to wipe), and the x86-64 and AArch64 `--fast` builds. AArch64 is read like x86-64 (a secret left in a slot at `ret`, a callee's frames no wipe covered; the wipe is recognised only as exactly the `ctScrubStack` loop): 64 fixture entries clean and six hand controls in `residue-a64.s`; the real entry points are not run on AArch64. **Wasm** has a shadow stack in linear memory, but the release module of the real entries (AES-GCM/CBC, RSA sign/OAEP/key generation from DER and generated, PKCS#8/#12 opening; 88 functions, 2026-11-09) has no function that adjusts `__stack_pointer`: locals are Wasm locals and its arrays live on the heap, so there is no stack residue to read, and the constant-time fixtures' release module has none either (112 functions). The `--fast` module has frames only in runtime helpers (string and array growth, `to_string`) and `wasm.checks`. No Wasm residue check was built; what a browser's JS could read is the freed heap (collected arrays are not zeroed), a zeroization question for the allocator, not a stack wipe.
  **Wasm freed heap** (2026-11-10): release Wasm module of the real entries run in node, 2048-bit key from DER, AES-128 key, PKCS#8 and PKCS#12 encrypted with a marker password; linear memory searched for the key, its three round keys, 16-byte slices of p, q, d, dp, dq and qinv in both byte orders, and the password in ASCII and UTF-16, each counted against the module's own static data, after the call returns and after two `memoryCollect`s): **AES** (GCM and CBC): nothing found, neither the key nor a round key. **RSA** (`rsaPrivateKeyFromDer`, sign, OAEP decrypt): no limb or DER slice found (the key's allocation is wiped on drop). **`pbeOpenPkcs8` / `pbeOpenPkcs12`**: the decrypted PKCS#8 (p, q, d, dp, dq, qinv, once each) stays in memory after the call and after two collections although the tracked live bytes are back to 81: the returned `.bytes` string is a managed string, and a collection frees it without zeroing (documented: "Plaintext is a managed DER string"). **The password**: a named `val owner = cryptoPassword(..)` is wiped on drop (nothing found), but `pbeOpenPkcs8(data, cryptoPassword(pw))` (the call written inline) leaves the ASCII and UTF-16 copies for good, because a resource that is only a temporary is never dropped (todo #736: `make(1).ok()` and `use(make(2), 5)` print no drop; fixed by the branch drop-temporaries, docs/ownership.md). Not measured: native (the same allocator: `free` does not zero), a positive control that a freed *string* of key size survives (strings are ropes, so a concatenation of a literal is not a copy; the PBE output is that evidence). Done (2026-11-15, branch pbe-owned-key, on ablac-60's wipe-alias): `pbeOpenPkcs8` and `pbeOpenPkcs12` return a `PbeKey`, a resource holding an exact copy of the DER (`cryptoOwnedCopy`) that `drop` wipes (`cryptoWipeString`); the plaintext buffer a key was decrypted into, and in a PKCS#12 every buffer decrypted on the way (a shrouded key, an EncryptedData's SafeContents, whose certificates are copied out first), are wiped before the entry returns, on a failure too; `pbeOpenPkcs12Contents` returns the key as an exact copy, the caller's to wipe (the TLS identity keeps its own copy). No caller outside ablac used the string-returning form. `tools/test-pbe-key-residue.sh` repeats this search in the suite (release Wasm, a fresh instance per entry, two collections): PKCS#8, PKCS#12, the encrypted PEM through `abla/crypto/rsa`, and the password written inline as a temporary owner leave no 16-byte window of p, q, d, dp, dq or qinv (either byte order) and no 8-byte window of the password; a control, an unwiped managed copy of the DER, is found; without the wipes each entry leaves 15 to 31 windows of each number. The inline password is clean since the temporary-drop fix (#736). Natively, `tools/test-pbe-native-residue.sh` searches the program's own writable mappings the same way (x86-64 and AArch64, release and `--fast`): nothing is left, the control is found, and on master before the wipes AArch64 left 14 to 30 windows of each number.
  **Xtensa** (2026-11-10, read, not run): `ctScrubStack*` was a no-op there; it is now a store loop bounded by the
  image's stack limit. The windowed ABI
  puts a frame's a0-a3, on a window overflow (a call chain deeper than the register file or any interrupt or task
  switch, which spills every live frame), in the 16 bytes under its callee's stack pointer, and its a4-a7 in the 16
  above those. A wipe function can't touch the 16 under its own a1 (the entry's a0-a3, reloaded on its return), and the
  16 above are its own frame, so its loop runs from a1-16 down and each public `ctScrubStack*` is now `@inline`: after
  the call it clears a1-48 to a1-16 from the entry (`ablaCtScrubSaveAreas`, nothing on the other targets; on
  Xtensa, only in programs that wipe: 33 bytes at each call of a wipe, a 55-byte wipe function per size used, and 36
  bytes once to ask the image for the limit). The checker reads it: a callee's depth is its
  `entry a1, N` frames plus the 16-byte save area under each, an entry with a secret in a0-a3 at a call dirties the 16
  bytes under that callee, the wipe is recognised only as exactly the emitted loop, and a public store under a1 cleans.
  All 63 fixture entries are clean in release, and the 47 placeable ones in `--fast` except four whose unoptimised
  work goes deeper than the fixtures' 1024-byte wipe (`residue-known-xtensa-fast.txt`), with sixteen hand controls in
  `residue-xtensa.s`. Not covered: the entry's own a4-a7, which an overflow keeps in its caller's frame (the checker
  takes every argument register of a secret entry as secret, so it can't say when; with call8 on the ESP32's 64
  registers an entry is spilled by about seven frames of work under it, or by any interrupt), and an interrupt during
  the wipe, which pushes the interrupted registers (the wipe's and the entry's) under a1 (assumed from the ABI, not
  measured on a device). The tail reaches the wipe function's frame only while it is at most 32 bytes (a control with
  48 is found), and its stores are checked to lie where a call has made the ABI guarantee the stack. An Xtensa stack has
  no guard page, so the wipe stops at the address the image's `abla_ct_stack_low()` gives (C ABI, linked weakly: an
  image without it links and doesn't wipe; 0 means don't wipe, e.g. in an interrupt). Every Xtensa entry is read with
  it and without it (`--no-stack-low`: 32 of 63 release entries, and 32 of the 47 `--fast` ones, are then listed
  unwiped; the others used no more than the 32 bytes the entry clears itself). No image defines it yet: abla-embedded's
  FreeRTOS and boot runtimes are to (`pxTaskGetStackStart(NULL) + 64`, 0 in an interrupt; `__abla_boot_stack_low +
  64`). The real entries are not built for Xtensa in `test-ct.sh`.
  **x86-64 `--fast`** (2026-11-10): the checker now counts the 8 bytes a push of a public register wrote under a wipe
  (a `--fast` `ctScrubStack*` pushes the caller's rbp first; the caller's own taint decides for its registers, with a
  control that pushes a secret one). Read on a `--fast` object, the 64 residue entries then give: 11 clean; 27 that keep
  their secret arguments in their own frame (an unoptimised entry spills its parameters, and a wipe below sp can't
  reach them: clearing them would be the compiler's, a decision not taken); 26 behind the known `--fast` trap branch
  (`fast-known.txt`). Not wired into `test-ct.sh`.
  **The real entries in `--fast`** (2026-11-10, master `44eac47c`; `residue-run.ab` built `--fast` with its scan widened
  to 256 KiB): release is clean, but every real entry leaves nonzero bytes far below its wipe, as unoptimised work goes 2
  to 6 times deeper: AES 4,576 bytes (wipe 2,048), RSA private operations 17,168 and key generation 15,136 (wipe 4,096),
  PBE 25,488 (wipe 4,096). No copy of the ASCII password is among them (the string lives on the heap); what is left is
  derived state of unknown sensitivity. The wipes are sized for release, so a `--fast` build leaves residue. Options
  were (decided 2026-11-10, #52: C): (A) a `--fast` function that calls a wipe clears its own frame before returning (19 real
  entries, frames of 208 to 400 bytes: up to 400 bytes of stores a call, about 15 bytes of code each; fixes the 27
  own-frame cases, not the depth); (B) `--fast` wipes about 8 times the release size (AES 16 KiB, RSA and PBE 32 KiB:
  one `rep stos` of up to 32 KiB a call, roughly 1 to 3 µs, against milliseconds for an RSA operation; closes the depth,
  not the own frame); (C) neither, said in `docs/constant-time.md`: chosen, no compiler change.
- [x] **Secret arithmetic around the crypto fixtures:** source-generated AES-128/192/256
  schedule and byte/block I/O, CRT subtract/correction/recombination and wide-reduction glue,
  `bnFromBytes`, `bnToBytes` and `bnResidueSquare` have assembly fixtures and individual
  secret-index negative controls. AES orthogonalization is the actual imported implementation,
  without fixture-only index substitution; excluded scaffolding is guarded against unnoticed edits.
- [ ] **Crypto allocation and object plumbing stays outside `test-ct.sh`.** Read whole now, on every target (x86-64,
  AArch64, Wasm and Xtensa) with the calls between them followed, each with a secret-indexed twin that is found: `bnFromBytes` and `bnResidueSquare`
  with their `bnClear`; and AES's key schedule, bitsliced round keys and hardware decryption keys (`aesExpandSchedule`,
  `aesDecryptionKeys`) and its hardware block loops (`aesHardwareEncryptAt`, `aesHardwareDecryptAt`), which are
  functions of plain integers appended from the production source (the region between BEGIN/END AES KEY EXPANSION);
  the same specs are refused without following. Not read: (1) AES's key allocation, key object and a managed
  string's address (`aesAllocateMemory`, `aesNewKey`, `aesStringAddress`), which are given nothing secret and carry a
  source hash and a no-`declassify` assertion in the generator, so a change there is a reviewed one; (2) `rsaCrt`: its
  `BnModulus` and key objects, `bnAllocate`/release and the order of calls around primitives that are fixtures
  themselves, with the same hash and no-`declassify` assertions (`rsaCrt`, `rsaModulusFromLimbs`, `rsaReduceWide`).
  They are not read because the checker takes every load it cannot place in the frame for a secret, and an object's
  fields, the runtime's counters and a call's result slot are loads like any other. Tried: not following the
  runtime's allocator and collector (a `--opaque` rule for functions given only public arguments); it still fails on
  the collector's pressure check and on reading a call's result slot, neither of which is a secret. What would close it
  is typed or tagged public loads (object fields, a result slot). Until then the type system covers that text (no
  branch, index or division from a secret, `declassify` the only way out), and a branch the compiler itself adds there
  is not read. The checker gained two precisions for this: `cqto` defines `rdx` from `rax` (a stale secret in `rdx`
  was a false "secret division", which also shrinks `fast-known.txt` by its eight division entries), and a call to
  `abla_platform_panic` is not followed (it ends the program) but must be given nothing secret. Neither full loader
  timing nor secret-memory wiping is claimed.
  *Design (2026-11-09, not built).* Give the checker a third kind of parameter, `%n`: a public pointer to an object
  whose header words (the fields at constant offsets 0 to 31: size, class id, refcount) are public and whose payload is
  secret. A load at `[reg + constant < 32]` from a `%`-tagged register is public, a load at any other offset or at a
  register index is secret, and the tag follows `lea`/`add` of a constant only. The result slot of an allocator call
  becomes a `%` pointer of the size the call was given, so `aesNewKey` and `rsaCrt` can be read through
  `bnAllocate`/`aesAllocateMemory` without following the collector (which stays refused). The cost to measure first: the
  header size is a runtime layout fact, so the spec must be generated from `runtime/` (not typed by hand) and a layout
  change must fail the generator; and the checker must still fail closed on a store of a secret into a header offset.
  Controls: a secret stored at offset 8, a secret-indexed header read, and a pointer spilled and reloaded.
  *Object layout, measured (2026-11-10, release x86-64, a `resource class K(memory, size, rounds, hardware)`):* a
  function that takes the object gets a box, not the object: `[rdi + 8]` is the object pointer (tested against 0
  first), and the fields are at object `+0x10` (memory), `+0x18` (size), `+0x20` (rounds), `+0x28` (a byte), after two
  header words that a constructor writes (`+0` the class, `+8` another word). So there are two public reads to
  tell apart from secret ones: the box's pointer word, and the fields, which are public by the language's design
  (nothing secret is a class field) but look like any load. The 32-byte `%n` window starts at the wrong place and is
  the wrong size for them. A usable tag would be a pair: `%n` marks the box, a load of `[box + 8]` yields an object
  pointer with a public length of 16 + 8 * fields (taken from the class by the test, not typed), and a load below that
  length is public. Open: what the compiler's tag-check loads add, and whether the object pointer survives the
  collector's moves between two reads (it can't move in a straight-line read, but a call can).
  *No-go for the object plumbing (2026-11-10, #744).* Reading `aesNewKey`, the `AesKey` field reads and `rsaCrt`'s
  `BnModulus` through the checker would need three things the compiler does not give a stable handle on. (1) A
  constructor's allocation is a call to a runtime function shared by all classes (`__ablaRuntimeObjectBlock`, checked
  by ablac-f3-2 on a release build with `-g`: the size-class test, free-list load, heap-lock test, zeroing and registry
  append are inside it, the field stores follow at `+0x10..`), so the call could be treated like the byte
  allocation's entry, but (a) in a build without `-g` its name is a fingerprint, so it would need a stable mark of
  its own in the runtime (a change that touches every program), and (b) the constructor body around the call still
  branches on the collector's pressure globals and on a class-layout tag (`cmpl $0xc6f9, ...(%rip)` with a `ud2`), which the
  checker reads as unknown memory and so as secret branches; making those public is a trusted list of globals that
  nothing proves secret-free, which is what option B refused. (2) A function that takes the object takes a box whose word at `+8` is the object pointer, so a field
  read is two loads, and the compiler adds a null test and tag checks around them that move with its inlining. (3) A
  field is public by the language's design, but nothing in the object file says which loads are fields, so a "public
  length" would be typed by hand and checked against nothing. What stays instead: the type system keeps secrets out of
  these functions (no branch, index or division from a secret, `declassify` the only way out), `tools/ct/fixtures/source.ab`
  hashes their text so a change there is a reviewed one and asserts there is no `declassify` in it, and the entry
  above takes the allocation out of the part that is read. Revisit only if the constructor's pressure and layout checks move into the shared object-block function and that function gets a
  stable mark for another reason.
  *Decision (lead, after ablac-60-2's reading): it stays out of `test-ct.sh`.* These functions are given no secret
  value, only pointers to secret memory, so allocation sizes and the order of calls are public; the types keep a secret
  out of a branch, an index and a division there, and `declassify` is the only way out, which
  `tools/ct/fixtures/source.ab` hashes and asserts absent. Bringing it in needs a stable mark on the object-block
  allocator (touching every program), the `%` tag with a layout generated from `runtime/`, and the box word, null and
  tag-check loads. Residual risk, accepted: a branch the compiler itself adds in that text is not read, which matters
  only if a secret value passes through it.
  **No real entry uses `%n` yet:** what exists is the mechanism and its hand-written controls, not coverage of `aesNewKey`,
  `rsaCrt` or any other function of the crypto plumbing; those stay unread until the application below is done.
  *Finding against the allocator step (2026-11-09, release x86-64, a key-shaped `resource class` and an
  `ablaUnsafeAllocate` wrapper compiled with master's compiler):* the allocator is not a call the checker can tag. A
  release build inlines the arena's size checks, free-list and cursor loads and its slow-path calls into the
  function that allocates (about 100 instructions with a dozen branches on runtime state, then `callq`s into
  `abla_fn_*_direct`), and a constructor's field stores follow it. The branches depend on the public size and the
  heap's state, not on secrets, but each of those loads is "unknown memory" to the checker and so secret. A result-slot
  tag would not close it; what would is either an out-of-line `@noinline` allocation entry in the runtime (a src
  change: one call per allocation, tagged as returning a `%` pointer, its arguments required public) or public-global
  loads (rip-relative reads of runtime symbols that nothing secret is ever stored to), which the checker can't prove
  and so would be a trusted list. Neither is built; the second #734 branch starts with whichever ablac-d1 picks.
  *Second branch (ablac-d1 chose the out-of-line entry, 2026-11-09):* a function's symbol is a fingerprint of its
  content, so the checker can't name an allocator by a source name. An `@export("abla_ct_allocate")` gave it a stable
  symbol at the address `callq` targets, but it pulls the export machinery into every program that imports a crypto
  module (+880 bytes stripped on the RSA tool, +0.6%, over the +0.2% bar). `@section(".text.abla_ct_allocate")` marks
  it for free: in a compiler object the entry is the function in that section (read from `llvm-objdump -t`), in a
  hand fixture (linked, sections merged) the exported `abla_ct_allocate` and every symbol at its address. It is one
  `@noinline` function in `abla/crypto/alloc`, used only by `aesAllocateMemory` and `bnAllocate` (behind `rsaCrt`). A
  call to it is not followed, `rdi`/`x0` (the size) must be public, the result is a pointer to secret memory (ablac-f3-2
  caught that the collector's block header sits *below* the returned pointer, so nothing at or above it is public;
  a public prefix would need the crypto code to reserve one itself, a separate design), every other register is lost.
  Built: the rule and its controls (filling the block with a secret is clean, reading it is secret, a secret size is
  refused) on x86-64, AArch64, Wasm and Xtensa as hand fixtures; the module and its use; `check-asm.py
  --expect-allocator` (a smoke test that a function reaches a call to the entry, directly or through functions of the
  object; not a proof that one function allocates through it), run by test-ct.sh on a real x86-64 release object.
  Not built: the same on Wasm (test-ct.sh reads the x86-64, AArch64 and Xtensa objects). Measured 2026-11-10: a release Wasm module of the probe has sections TYPE, FUNCTION, MEMORY, GLOBAL, EXPORT, DATACOUNT and CODE only, no name section, so the entry has no mark there; the cheap options are an export (about 880 bytes, the cost that ruled `@export` out above) or a custom name section for this one function; reading the
  RSA key and `aesNewKey` plumbing through the entry. The section is the mark, so an identical-code fold in a linked
  final image could merge the entry with another function; only hand fixtures are linked here.
  Bars (ablac-d1): a program importing no crypto builds byte-identical (release and `--fast`, the usual benchmark
  set); crypto benchmarks and the TLS handshake path within +0.5% instructions; a crypto-using binary's stripped size
  within +0.2% (it now exports one more symbol).
  *Review fixes (ablac-f3-2, 2026-11-10):* a header read counts only when offset plus access width is within the 32
  bytes (width from the mnemonic or register class; a vector move, string operation or unknown width is secret); the
  string operations also lose rdi, rsi (cpuid rbx) and `cmpxchg` isn't taken for a compare; AArch64 uses exact branch
  and store mnemonic sets (`bfi` and `stxr` write registers); a secret stored anywhere but the function's own frame
  (static memory, any linear-memory address on Wasm, `memory.copy`/`fill`/`init`) is refused in a function with a
  header pointer; Wasm's call test covers `call_ref` and the `return_call` forms. An `ldp` from the header is read as
  secret (the load rule accepts `ldr` and `ldur` only).
  *Built so far:* the `%n` parameter on x86-64, AArch64, Wasm and Xtensa (on Wasm a parameter no instruction writes, in a function with no call, since a callee could store through it), as a pointer whose register
  is never written (any instruction that may write it, or a call, ends it; a merge keeps that, since states join by
  union) and whose 32 header bytes are read at a constant offset by `mov`, `cmp` or `test`; a secret stored through any
  pointer in such a function is refused. Eleven entries each in `tests/cases/ct/header-x86.s` and `header-a64.s` (two clean, nine controls). Not built: the allocator's
  result as a `%` pointer (and the explicit allocator list, with a secret-sized allocation refused), `lea`/`add` of a
  constant keeping the tag, and the generated header size.
- [x] **Small constant-array `for` loops avoid materializing an array.** Up to16 homogeneous
  native scalar literals (optionally signed) use a bounded scalar selector and one body copy;
  other/larger arrays keep the ordinary path. Order, capture cells and loop exits are preserved.
  `aesOrthogonalize` now uses this path and its actual helper is checked without index
  substitution. Optimized x86/Xtensa retain its three loops; neither fully unrolls it.

- [ ] **`ablac run` becomes a live JIT.** The direction for `run` is a live in-process JIT: a
  running program loads code and redefines its own functions while it runs. Done: the JIT
  module gets the `--o1` IR pipeline (`--fast`: the fast one), which made `run` the in-process
  path again; `run --built` builds through the cache and execs the result. Measured on
  2026-10-13 against build + exec cold/warm: a map exporter 5.98 s (13.94 s without the
  pipeline; built 15.45/6.39 s), a map builder 10.90 s (86.76 s; 10.58/9.52 s), a model
  generator 57.75 s (over 9 min; 62.4/62.0 s). Done since: an object cache (`jit_cache.ab`:
  the object LLJIT generated, captured through its object transform layer, reused while every
  source file and compile-time input is unchanged), so a rerun skips compiling. Done since:
  `run --live` (docs/design/live-jit.md): the program's functions through a table of code pointers,
  `liveReload()` redefining the changed ones, refusals that name what changed (signature, layout,
  unchanged code that would compile differently), object-cached live runs, and lambda edits
  (stage 3: an edited lambda is matched to the running one, so closures made before take its new
  body; new lambdas reach code that was not redefined through a registry). Done since: live by default on an
  x86-64 Linux host and on macOS (decision #65, `--no-live` opts out; both Macs passed in CI run 44558971183), and
  `run --watch` (`src/live_watch.ab`: reloads when one of the program's own source files changes, inotify or
  kqueue, the outcome on stderr; kqueue confirmed on both Macs in CI run 43974380493; a save the running code
  cannot take restarts the run). Freeing old generations: measured (4 to 76 kB of code a reload), not worth
  building yet; a run notes once past 256 MB (docs/design/live-jit.md). AArch64 Linux: live mode there needs an
  ablac that runs there, an AArch64 Linux compiler release, which is not built (out of scope until one is).
  Done since: a changed signature of a function nothing takes as a value (and not a method) moves to a new entry
  instead of being refused (docs/design/live-jit.md, "Changed signatures"), and a new variable of the program's own files
  is initialized once when the reload applies (docs/design/live-jit.md, "New globals").

- [x] **Transactional memory: clocks beyond the region.** A logged transaction runs the single-clock
  protocol on its first region's clock and keeps a snapshot per clock only once it touches a second region
  (`docs/measurements/stm-hybrid-clocks-2026-11-08.md`). A TVar's region is no longer its address >> 10: it is set
  once, to that of the thread whose logged transaction first reaches it
  (`docs/measurements/stm-region-at-first-use-2026-11-15.md`). Four threads on disjoint TVars made one after the
  other now stay on one clock each: cycles −31% and time −20% a block (paired, under load), the same 1,330
  instructions as the one-thread logged block, which did not grow (1,335 to 1,330). TVars made apart and shared
  TVars show no change beyond noise. A region at the allocator's page, or counted at creation, kept the boundaries
  (screened, not shipped). A thread that first touches TVars others mostly use gives them its clock: measured 2026-11-17 at about 6% in the worst case, closed (docs/measurements/stm-seeded-clock-2026-11-17.md). The
  partitioned-only prototype that cost a logged block 30% more is on branch `stm-clocks`.
- [x] **What the collector keeps, measured with `ABLA_GC_TRACE=1` (2026-11-17, ablac-4e).** Each collection prints
  `gc: live <before> bytes before, <after> after, <ms> ms, mapped <bytes> parked <bytes>` (docs/debugging.md). Two
  questions it answered:
  - *Would a long-running server gain from the frozen heap (docs/design/frozen-heap.md)?* The framework's own event server
    (`HttpEventServer`, a noescape handler, 300,000 requests) ends every collection with 21.8 KB live against about 67 MB
    allocated between collections, and a collection takes 2 ms: nothing to freeze. An application's caches decide the rest.
    NovaKind's server was not run (its stack belongs to running setups): run it with `ABLA_GC_TRACE=1` under its normal load, and
    freeze a structure only when the live bytes after a collection are above roughly 100 MB and the collections take
    100 ms or more; the pattern is `Frozen(value)` around something built whole and never mutated, with an environment
    switch to turn it off (the editor's is `ABLA_ANALYSIS_FREEZE`).
  - *What grew the compiler's self-build peak (`--emit-llvm src/orc_main.ab`, interpreter tier)?* Two compilers, each on its own
    source, the 2026-11-15 record's tree (e9f585eb) and 10380d44, two interleaved runs each: 1,573,624 / 1,578,252 kB and
    1,612,752 / 1,606,728 kB, +2.3%, while the source grew 6.2% (src 5.18 to 5.42 MB, stdlib 3.09 to 3.36 MB). The tracked live
    bytes grow with it (+23 MB at the end of parse, +13 to 14 MB through emit, +21 MB at module drop): more live data in
    proportion to the source, not fragmentation or the collection step. Where the 1.6 GB sits (the new compiler): seven
    collections, the last with 611 MB live before and 476 MB after, 891 MB of heap chunks mapped and 77 MB parked; about
    700 MB of the peak arrives after the last collection, in LLVM emission, which is not split further here. The record's
    1,550,000 kB is 1.6% under what its own tree measures today. With the auto tier on, master 6040c155's stage 2 peaks at
    1.695 to 1.701 GB and the AF tip caef75c1's at 1.751 to 1.754 GB (four runs each, interleaved, the test's method): +3.2%
    for 0.6% more source, the tier's side (ablac-9e).
- [ ] **A collection's mark and sweep are proportional to the whole heap, not to what changed (2026-11-19, ablac-4e).** The editor
  service's edit loop (`tools/test-analysis-memory.sh`'s three analyses and an edit on the compiler's own source, `ABLA_GC_TRACE=1`)
  runs 16 stop-the-world collections that take 3.9 s of its roughly 22 s, and a pause grows with the live heap: 35 ms at 134 MB
  live, 117 ms at 407 MB, 276 ms at 895 MB, 483 ms at 1.24 GB and 587 ms at 1.43 GB, about 0.4 ms per MB live. A perf profile of that
  loop (cpu-clock, `-g` build for names) puts the marker's `CollectionLocate` (via `MarkPointer`, from `TraceMarkedAllocations`) at 7.5%
  of CPU and `BackgroundSweep`, a pass over every registry slot, at 6.1%; the allocator's merging on the background free thread (`HeapConsolidate`, `HeapMerge`,
  `HeapFreeLocked`) is another 14%. The frozen graph is already neither marked nor swept; everything else is, every time. Making a
  collection cost what changed means a generational or sticky-mark scheme (an old generation marked once and revisited only through a
  remembered set or card marks), which needs a way to see stores into old objects (a write barrier). Not started: the measured case for it is above.
  The editor's freezes are a smaller slice of the same loop: 278 of them, 1.9 s (`gc: freeze <n> ms` in the trace), each building the page directory over
  the whole registry. A freeze that found blocks from the registry alone, as a collection does, was tried and gained nothing: every freeze met an interior
  pointer (a slice of the source text) within its first blocks and built the directory anyway. A directory kept between freezes is the open way.
- [x] **The parallel mark (`ABLA_GC_WORKERS=n`) is off by default; a condition before it is on (2026-11-19, ablac-4e).** The mark of a
  collection runs on n threads (2 to 8; docs/standard-library.md has the measurements: the editor's edit loop pause 3.9 s serial, 2.7 s at 4 threads,
  2.5 s at 8; its wall time 22.9 s to 21.4 and 21.0; tools/test-gc-parallel.sh, with the claim and the frozen group's flag mutation-checked).
  *The large-array split is done (2026-11-19):* a large array's element scan (8,192 elements and more) is cut into chunks of 4,096 that the threads take from a
  range queue (trace line "ranges by thread"). The HTTP burst server (800,000-element array per request, 54 collections, background free on): pause total
  1.60 to 1.68 s serial, 1.34 to 1.49 s at 2 threads, 1.35 to 1.47 s at 4, 1.29 to 1.42 s at 8; CPU +6 to 17%. The gain is about 15% because a collection's
  pause there is mostly the sweep (serial), not the mark. *What stands between this and default-on:* the sweep (the in-place registry compaction and the frees,
  more than half of a pause) and a measurement of the compiler's own runtime share (the collector is 9.6 G of 54 s of a self-build's instructions).
  three runs at 2 threads that took 38 to 42 s wall (user CPU 37 to 40 s, against 20 s serial) were the process running on this machine's efficiency
  cores (16 to 31 of its hybrid CPU), not the parallel mark: pinned to cores 16-23 the serial run takes 37.3 s (user 34.6 s) and 2 threads 35.6 s,
  pinned to cores 0-7 24.9 s and 22.3 s (`taskset`, ABLA_GC_TRACE pauses 6.0 s and 5.1 s against 4.6 s and 2.9 s). Timing runs on this machine
  must be pinned to one kind of core. (The gate's slot 3 is cores 16-23.)
  *The HTTP event servers now turn on background freeing and four collection threads* (httpEventServerCollector, called by the three
  `httpEventServer*` constructors; ABLA_GC_WORKERS overrides). A static (libc-free) program starts the helper and the workers with its own
  `abla_clone_create`, so no new libc import. Burst server (8 parallel /big, 5 rounds, 3 runs, cores 0-7): pause 2.0-2.2 s -> 1.0-1.1 s, burst 5.4-5.8 s -> 3.6 s, CPU the same, idle RSS 206 -> 188-199 MB. The batch compiler stays serial: a one-stage build's wall time is the same with 4 workers (4 cores 86.0-94.5 s -> 84.8-85.4 s, 16 cores 45.4-48.5 s -> 46.3-49.1 s) and its CPU 2% higher.
  *Default-on (2026-11-22, ablac-4e, branch gcsweep):* the sweep no longer has a serial part. Phase times (`ABLA_GC_TRACE=1`, `gc: phases us ...`) on the editor edit loop at 4 threads showed a pause of ~1.5 s over 13 collections split pages 13%, mark 27%, sweep 50% (pass A 28%, the serial registry compaction 13%, the index pass 12%). The sweep is now four parallel passes over registry slices (clear marks and count; place the kept entries and the unreachable headers, which go straight into the helper's chunk, using the dead mark worklist as the scratch array; copy back), its threads are every CPU the process may use (at most 8: the mutators are stopped and the passes wait on memory), and a program's request for collection threads is clamped to the CPUs. Paired runs (old and new compiler interleaved, cores 8-11,14-15, 4 workers): editor loop pauses 1,626 -> 1,441 ms (-11%), wall 19.4 -> 18.3 s, RSS -3%; burst server (event server, 800,000-string /big x 8 x 5, 43 collections) pauses 940 -> 917 ms (-2%; serial 1,314 ms, so 4 threads are -28%), burst wall 2.12 s either way; **the batch compiler** (one-stage build of src/orc_main.ab, 30 collections, 6 cores): 1,640 -> 1,083 ms of pause with 4 threads, wall 63.5 -> 59.8 s, user CPU 137 -> 134 s, so it is no longer worse and `ablac` now asks for 4 (runtimeMemorySetGcWorkers in orc_main.ab). Hand-mutated sweep passes (index off by one, copy of the wrong word, a kept entry not counted) all end in a trap or a crash under ABLA_GC_STRESS=1 with 4 threads (tools/test-gc-parallel.sh); a tagged header stored with its tag bit set is not caught by it (the allocator tolerates the free). The parallel mark also shares work earlier now (at every eighth push from 8 entries, not 128: a depth-first walk of a tree never reached 128 entries, so one thread traced a whole binary tree while the others slept): binary-trees depth 18 with 4 threads, pause total 1,217 -> 1,035 ms against 979 serial; the editor loop 1,530 -> 1,420 ms. Still opt-in for other programs (`memorySetGcWorkers`, the event servers and the editor do): a program that never turns background freeing on has no helper and no parallel collector; making that default is a separate decision (binary-trees spends 48% of its cycles in the serial collector, 29% of them on the header load of `CollectionSweep`; ablac-75's profile).
  *Default-on for plain programs, measured (2026-11-22, ablac-4e):* a program built with `memorySetBackgroundFree(true)` and `memorySetGcWorkers(4)` as its first statements against the same program plain (3 runs, 6 logical CPUs = 3 cores, GNU time, peak `Threads:`). Naive (threads always on a request): binary-trees depth 18 1.91 s, user 1.79 s, 232 MB, 1 thread -> 2.32 s, 3.97 s, 258 MB, 6-7 threads (+21% wall, 2.2x CPU); JSON parse+stringify x200 of 435 KB 5.8 s -> 4.4 s (-24%), user -7%, RSS 139 -> 146-200 MB; http-echo (one blocking connection) and one CPU: no change except +1 thread and +3% RSS. Background free alone (no threads) costs binary-trees +1% wall, +3% RSS, +1 thread. Cause: the parallel mark has no spare work to share on a binary tree (a depth-first walk kept under 128 stack entries, so no thread ever gave work: fixed, the test is from 8 entries every 8th push) and its per-object cost (a compare-and-swap, the page directory instead of the lazy registry lookup) only pays with real speedup, while every collection pays thread starts and joins. With the adaptive rule in host.ab (collections under 262,144 registry slots serial; otherwise parallel unless the cost per slot of consecutive collections in the two modes says serial, probing the other mode from the 2nd larger collection on): binary-trees 1.82 -> 1.85 s (+1.7%), user +9%, RSS +4%, JSON 4.97 -> 3.72 s (-25%), user -13%, RSS +33%, one CPU unchanged, the editor loop's pauses 1.45 to 1.84 s (serial 2.5 s, always-parallel 1.42 s) and the compiler's self build 1.28 s (serial 1.68 s, always 0.94 s). **A separate finding that is not about threads:** `tests/cases/fork-heap` built with `memorySetBackgroundFree(true)` takes 6.3 s instead of 0.15 s in about half the runs, also on master 805d906c1 and with ABLA_GC_WORKERS=0: every collection's stop is abandoned after 20 ms ("gc: stop abandoned (thread 3 not parked after 20 ms)") against a thread that allocates in a tight loop while the process forks, 25 to 150 times in a run. Background freeing is not safe to default on for programs that fork and run several threads until that is understood.
- [x] **Ownership-transfer audit (2026-11-20, ablac-4e, after todo #1039): two holes found and closed; the rest of the table is clean.** Method: a resource whose `drop()` counts, a scenario per syntactic position that stores or hands over a value, in two forms (the unmoved form must be refused; the `move(x)` form must compile and drop each object once), and every borrowed source (loop element, array element, field, parameter) against every store target. Refused as intended: `list[i] = x` (#1039), `[a, b]` literals, `append`, nested `grid[i][j] = x`, `holders[i].f = x`, `h.f = x`, `Holder(x)` and `Holder(inner = x)`, `Box(7, x)`, `val b = a`, `a = b`, `m ?? a`, `if (c) a else b`, `Map.set` (new and replacing), `Shared(a)`, `Mutex(a)`, `own` parameters (`consume(a)`, also in `defer`), `val x = list[0]`/`h.f` (place-move-required), `list[0] = list[1]`, a non-`move` closure capturing a resource, an element/field/parameter stored through any target (borrow-escape/place-move-required, 21 of 28 combinations); each `move` form drops once. **Holes**: (1) a `for` loop's element of an array, nested loops and `m.values()` stored, bound or returned (`for (x in list) other.append(x)`, `val y = x`, `Holder(x)`, `return x`: 7 of 7 targets accepted, 2 drops for 1 object): now ownership.borrow-escape, like a borrowed parameter; (2) a `when` arm naming a local (`val x = when (k) { 1 -> a else -> a }`): accepted and dropped twice, `if` branches were checked and `when` arms were not: now ownership.move-required. Both are tools/test-ownership-audit.sh (tests/cases/ownership-audit: refused programs with their messages, accepted forms with the drop count). Drop counts that are right (one drop per object): `clear`/`truncate` of an array of resources are refused (affine-drop), `Map.remove`/`clear`, replacing or nulling a field or a local, `takeAt`, an early `return`. Not covered: generators (`yield a`), `thread`/task capture beyond the closure rule, interface receivers, evaluator (`#`) runs of the same table.
- [ ] **The heap allocator: two cheap changes measured, neither pays (2026-11-19, ablac-4e). Do not retry them; the lever is allocation volume.** Frontend only (`--emit-llvm src/orc_main.ab`, P-cores 0-11,14-15, `perf stat cpu_core/cycles/u`): the allocator is ~17% of cycles (HeapAllocate 6.2%, HeapFromBins 4.2%, the merge pass 7.3%); 60% of HeapAllocate's samples sat on the heap lock's two locked instructions (the lock is taken on every allocation once the background-free helper exists). *Lock elision* (no lock while the program is one thread that owns the runtime and the helper is idle: the helper sets a done word as its last act, `FreeStart` clears it, ActiveThreads is 0): engages, HeapAllocate falls to 2.4% and its lock instructions to 0 samples, but the whole process does not move: minimum of 10 alternating runs 49.65 G cycles against 49.58 G, 82.6 G instructions in both. The sampled share was skid; the cost reappears where the fresh block is first touched. *Fewer merges* (merge trigger 4 MiB or 1/16 of the chunks, to 64 MiB or 1/4): 8 alternating runs, minimum 74.08 G against 75.32 G cycles, median 76.4 against 78.1, peak 1.816 against 1.823 GB: no gain. Cycles on this box swing 50-80 G between runs of one binary (other jobs): compare the minimum of alternating runs, and instructions. HeapFromBins' bit scan is a shift loop (no count-trailing-zeros intrinsic in the language).
- [ ] **Deferred: `where` clauses and `const` type parameters (André's decision #63).** Both stay reserved
  (`E_PARSE_NOT_YET_SUPPORTED`); no code asks for either. `where` would be sugar over the existing bounds
  (about 110 lines: parser, formatter, tests, docs) and must never make a class's methods conditional. `const`
  parameters (600 to 1,200 lines, medium risk) give nothing the language can use without a fixed-size array or
  vector type: revisit them together with one (the `abla/simd` blocks, crypto limb counts). Decided at the same
  time: the inference rule for bound instances (12ea2618) stays, and an interface's `type Item` is not reserved
  any more (a plain `E_PARSE_CLASS_MEMBER`); real associated types are not planned. The design report is
  `~/agents-memory/abla/ablac-reserved-generic-syntax-design.md`. Not covered by any of the three and seen in
  real code: static members on type parameters (a bound that gives `T.fromJson(...)`), which abla-one works
  around with function parameters.
- [ ] **Retire flat imports (decision #66, step 4).** Strict imports are the default (step 3); flat stays as the
  opt-out (`--flat-imports`, `visibility = "flat"` or `"program"`, `--strict-imports=warn`). Remove it, with
  those flags and keys, only once downstream has migrated: NovaKind (parked; its main isn't touched until André
  resumes it) and game-pandatrails build strict on their default branches, and the abla-* siblings' strict-imports
  branches (step 2) are on theirs. Then E_NAME_NOT_IMPORTED's opt-out help line goes too.
- [ ] **Module-scoped globals (André's decision #64).** Strict imports (`visibility = "imports"`) are the default;
  what the decision covers is making them the default and retiring flat packages. The compiler and the standard library are
  strict (the 2026-10-19 count of 102 in the compiler is 0). Strict mode's gaps are closed: extension functions and
  operators, and overloads, of modules a module doesn't import; ambiguity through `export import`
  (tools/test-strict-members.sh). `--visibility-report` lists those uses too (`member`, `overload`). Counts, the
  migration path and what breaks: ~/agents-memory/abla/ablac-module-scoped-globals-design.md. Decision #66 made
  strict the default (step 3); retiring flat is the entry above.

## Toolchain and project

- [ ] **Reduce serial compiler release preparation without slowing its output.** Keep the
  selected loop-MSSA/MemCpyOpt pipeline. On 2026-11-03 (LLVM23, frozen b6cda513 + alias fix),
  compact cleanup saved more build work but exceeded the <=0.3% produced-compiler slowdown
  limit. Importing small internal callees as `available_externally` into their calling
  parts, at thresholds16/32/64/128/256/512/1024 IR instructions, did not recover it:

  | Pipeline/import limit | Serial+plan+max worker G instructions | Readers emit | Fib build | Own emit | Stripped size |
  |---|---:|---:|---:|---:|---:|
  | selected control |220.43|−0.22%|0.00%|0.00%|+0.12%|
  | compact, no imports |193.03|+1.97%|+1.32%|+1.46%|−0.78%|
  | compact,64 |192.56|+1.60%|+1.24%|+1.23%|−0.35%|
  | compact,128 |193.16|+1.44%|+1.18%|+1.41%|+0.005%|
  | compact,1024 |198.65|+1.54%|+1.21%|+1.37%|+0.005%|

  Single sequential screening samples against the same stock stage2, not wall-time or final
  paired-median claims; fib includes matched first-link discovery. Frontend IR and fib ELF
  stayed identical. More imports raised total worker work495.35 ->587.85G (128 ->1024)
  without recovering compiler speed; size stayed within +1%. Moving late cleanup after the
  serial inlining CGSCC cost190.11G versus174.28G selected, with different bitcode; its
  produced compiler was not measured. Imports are dropped, not committed. A new approach
  should test cleanup's effect on serial CGSCC inline costs and decisions. Call-graph
  clustering and other reorderings remain unmeasured after this timebox, rather than disproved.
  Screened again 2026-11-08 for a byte-identical gain. `opt -time-passes` of
  `BOOTSTRAP_COMPILER_RELEASE_PASSES` over the compiler's own IR (22 MB of bitcode) took 24.2 s on one P-core
  under load; shares of that run: SROA 15.0%, the inliner 14.8%, InstCombine 9.4%, bitcode writing 8.6%
  (the one output write), EarlyCSE 7.6%, AlwaysInliner 7.3%, SimplifyCFG 6.1%, IPSCCP 4.4%, LICM 4.4%,
  GlobalOpt 3.4%, MemCpyOpt 3.0%, the verifier 2.3%. Output is byte-identical with `-disable-verify`
  (17,884,212 B both) for this input; that saves at most 2.3% and drops the check that catches a bad pass, so it
  is under the 10% bar and not worth the trade. Separate wall times of that command (30.4 and 33.9 s with the
  verifier, 33.2 and 24.8 s without) are load noise. How much of the inliner's 14.8% is cleanup inside the
  CGSCC was not measured separately; it is at most that, and the compact pipeline above (−12.4% of serial
  instructions) is the only variant that reached 10%, but it changes the bitcode. A byte-identical 10% would need
  the serial passes' work to shrink or to run in parallel, which these measurements don't show. Not pursued.

- [ ] **Drop the clean-up of old build transactions** (`bootstrapRemoveOldBuildTransactions` in `src/toolchain.ab`,
  its call in `src/orc_main.ab`, docs/programmable-builds.md) once no compiler up to 0.2.32, which made
  `build/.abla-build-transaction-<pid>`, is in use.
  Checked 2026-11-08: NovaKind's `gateway/toolchain/ablac-version` is still 0.2.32, so it stays until
  that moves (NovaKind's call). The abla-cli, abla-mjml, abla-qr and abla-saft CI pins moved to 0.2.50
  the same day (their CI steps pass with it); abla-s3's is 0.2.45, NovaKind's main pin 0.2.48.
- [x] **Released toolchains target Xtensa through the optional companion (v0.2.49 and later).** The toolchain archives
  bundle stock LLVM and no Xtensa patches ([llvm-xtensa.md](docs/llvm-xtensa.md)); the old Nix-built LLVM needs Nix's
  glibc 2.44. A separate glibc 2.35 companion and native companions for both Macs are published, the packaged
  `bin/abla-install-xtensa` installs them, and source routing is merged (`4b944cfc`). The release job now installs
  the published companion into the packaged toolchain and builds Xtensa objects with it, byte-identical to the Nix
  cohort's (`tools/test-release-xtensa.sh`; proved locally on 2026-11-17 against the real v0.2.61 Linux archive and the
  published 23.1.3-1 companion in the release job's Ubuntu 22.04 image). A release gives relocatable objects only:
  linking, boot/vector assembly and the ESP-IDF libraries stay the SDK's (see the user docs).
  `tests/cases/xtensa-routing/nix-objects.json` was regenerated on 2026-11-17: the 12 `tests/cases/f32/xtensa.ab` objects had
  grown (esp32 release 20316 to 21068 bytes) by two ordinary changes: `6a2f9a9d` (integer text below 100 reads a digit
  table; +728 bytes, in v0.2.55) and `ae0537de` (`ablaUnsafeCopyMemory` is `llvm.memmove`; +24 bytes, in v0.2.59). The 12
  `intrinsics.ab` objects did not move.
  #787: macOS refused publication of a 0555 staged directory with EACCES.
  Keep the root 0700 through rename and finalize it by handle afterward; an
  interrupted publish requires an operator to remove the incomplete version
  after ensuring no installer is running, then reinstall.
  #575 phases 1–2 (2026-11-06): [optional revision 23.1.3-1 is published](https://github.com/AndreBaltazar8/llvm-project/releases/tag/abla-xtensa-llvm-23.1.3-1)
  for Linux and both Macs; branch `feat-xtensa-companion` implements explicit verified installation.
  Source is `a2549329`; all three builds and clean Ubuntu 22.04 pass the Nix assembly/direct/optimized
  object hashes. Canonical catalog pins the published archive and manifest hashes. The installer
  passed all three hosts on both unpublished and
  [published inputs](https://github.com/AndreBaltazar8/ablac/actions/runs/42269233930), including real
  stat-preserved libLLVM tamper negatives. Phases 1–2 merged as `dffc60aa`. Phase 3 is
  implemented on `feat-xtensa-routing`, with a compiled SDK-density stage, explicit
  opt-out and build manifest, target-local tool/cache identity, static relocation and
  source-level literal alignment. Its 558 firmware bodies, alignments and 2,005
  normalized relocations match the SDK wrapper; package-import passes the 4 GiB cap.
  Final gates pass: stages 1–3 byte-identical, local and Linux CI 329/329, macOS
  host/fixed-point/Simulator green, four NovaKind DB-free programs, and the real
  installed firmware under 4 GiB. Default density is whole-object SDK-exact;
  opt-out matches every relocated field and links to identical bytes (L32R
  placeholder bits may differ). Source routing merged at `4b944cfc`. Phase 4 also
  passes the unmodified full embedded checker with the published portable cohort
  selected (21 fresh manifests; peak 3,152,424 KiB), plus a separate SDK-exact
  package-import build (3,137,848 KiB); both use the 4 GiB launcher and verify the
  cohort before/after. v0.2.48 does not contain routing. See
  [design and evidence](docs/design/xtensa-companion.md).
  #787 native installer: package the native command as the only installer. Probe run
  `43163669836` passed both installers on Linux and both macOS hosts. The same
  six-leg probe passed for the streaming native installer in run `43169366077`
  on `f9c09e2e`. The native
  streaming limits are 512 MiB compressed and 1 GiB unpacked; the explicit
  in-memory archive validation helper retains its smaller 128 MiB / 256 MiB limits.
- [ ] **v0.2.65 release-note draft: the Linux x86-64 compiler is statically linked (decision #90 A).** Publish this with the release:

  > The Linux x86-64 compiler (`ablac-x86_64-linux`) is statically linked: a static-pie executable with no loader, no libLLVM and no C library (its self-build is a fixpoint, which the release checks). Compile-time `nativeLibraries`/`dlopen` need `ablac-dynamic-x86_64-linux`, which ships beside it for one release; the packaged toolchain archive is still built from the dynamic compiler. `ablac-static-aarch64-linux` is the same compiler for AArch64 Linux.

  Switch work (tools/release-check.sh: the dynamic asset is compared with stage 2 and the default asset reaches its fixpoint; release.yml renames last, after the dynamic binary has been judged and packaged under its old name); the seed (tools/bootstrap-compiler.sh, release-pin.sh) is the static compiler from the release that ships it.
- [ ] **v0.2.49 release-note draft: Xtensa migration (planned break).** Publish this
  with the release; v0.2.48 does not implement the new routing:

  > Xtensa codegen now requires the optional companion; the former PATH-wrapper route is gone, and a missing cohort gives `E_XTENSA_LLVM_MISSING`.
  > Install explicitly with `<toolchain>/bin/abla-install-xtensa --version 23.1.3-1`; builds never download it automatically.
  > For source/custom setups set `ABLA_XTENSA_LLVM_ROOT=<cohort-root>` containing `manifest.json`, `bin/` and `lib/`; the updated ablac Nix shell already exports its store cohort.
  > Select `ABLA_ESP_CPU=esp32`, `esp32s2` or `esp32s3` (default `esp32`); extra LLVM features use `ABLA_XTENSA_FEATURES=+name,-name` (QEMU: `-mul32high`), not hidden llc wrapper flags.
  > `ABLA_XTENSA_NARROW=0` disables the extra SDK instruction narrowing, keeping literal placement/alignment repair; ESP-IDF and GNU boot/vector assembly/link tools remain separate requirements.

  **Exact abla-embedded setup changes** (checked against `da5a939`; this does not
  edit that repository):
  - Its current Makefile already runs Abla compilation through
    `nix-shell $(ABLA_PROJECT_ROOT)/shell.nix`. Point `ABLA_PROJECT_ROOT` at the
    updated ablac checkout and use its rebuilt compiler. No object recipe or
    new PATH entry is required: that shell's hook supplies
    `ABLA_XTENSA_LLVM_ROOT` unless an explicit value is already exported.
    For a non-default compiler checkout, also set `ABLA_COMPILER_ROOT` to the
    same checkout for `tools/check-source` (which uses that distinct variable).
  - Its own `shell.nix` is an ESP SDK shell, not ablac's compiler shell. A caller
    building there directly must either use a released toolchain with the
    companion installed next to its actual compiler image, or export
    `ABLA_XTENSA_LLVM_ROOT` to the manifested cohort before invoking Abla.
    If a Makefile runs the installer, make it an explicit setup target, never
    an automatic download in a build recipe. A user can run
    `<prefix>/bin/abla-install-xtensa --version 23.1.3-1`
    and export `<prefix>/lib/abla/xtensa-llvm/current` as the cohort root.
  - Preserve the existing per-example `ABLA_ESP_CPU` selection in
    `tools/build-example`; export any feature mask and `ABLA_XTENSA_NARROW`
    through the shell/Make invocation as well. A flag injected only by
    `tools/esp-llvm-bin/llc` no longer affects Abla's Xtensa path. Do not point
    `ABLA_LLVM_TOOLS` at the companion or prepend its private tools globally.
  - Keep `ABLA_ESP_LLVM_ROOT`, ESP-IDF setup, `tools/idf-project` and the SDK
    PATH wrappers for their separate GNU-as/link, RISC-V and direct-tool uses;
    `ABLA_ESP_LLVM_ROOT` is **not** the companion root. The full `make check`
    still uses ablac's development shell: its direct SDK-wrapper self-test
    needs patched `llvm-mc`, which the opt/llc/libLLVM-only companion does not ship.

  NovaKind final gate assertion counts: android-plan **52**, tool-rebuild **23**,
  native-build-roots **2**, operation-log-unit **31**, total **108**. The runner's
  raw result fields 53/24/3/31 include the first three PASS-summary lines;
  those are not extra assertions.
- [x] **Compiler GC trigger sensitivity at normalize → semantic.** A +0.84 MB parse
  increase in the Xtensa routing source moves normalization across a collection:
  `parse.normalize.end` is about 339 MB before, 168 MB after. High runs already
  retain another 50–60 MB before annotations (253–257 MB versus 196–200 MB),
  continuing to module-end (about 600–609 MB versus 550 MB). Frozen old/new
  compilers produce identical IR on each input; either shows the high mode under
  contention. CI three-round medians for old/new input are 1,496,012/1,548,292 KiB;
  local medians 1,297,016/1,319,716 KiB. Investigate collection placement without
  adding per-node state or trading frontend CPU for an RSS-only win. See
  [paired CI evidence](https://github.com/AndreBaltazar8/ablac/actions/runs/42297453462).
  Mechanism found 2026-11-08 (master `edfce209`, v0.2.50 seed, `--emit-llvm src/orc_main.ab` of the
  `dffc60aa` tree, 8 identical runs with `ABLA_COMPILER_MEMORY_TRACE=1`, per-stage markers added
  temporarily to `bootstrapPreSemanticPipeline`): 3 of 8 runs end at 1.50 GB and 5 at 1.40 GB. They
  are identical until `parse.normalize.end` (the first pressure collection falls inside normalization:
  309.5 MB to 160 MB, every run). The pre-semantic pipeline then runs the generics stage (160 to 344 MB)
  and expected types (to 385 MB) without a collection, and the next pressure collection (threshold the
  kept 160 MB plus the 256 MiB step) falls inside the overloads stage: it keeps 180-188 MB in five runs
  and 236-241 MB in three, so the high mode is a ~55 MB structure the overloads stage builds (live
  or not at the instant the step is crossed), and the heap stays that much larger to module end. The
  stages before it allocate within ±1 MB from run to run, enough to move the crossing across that
  structure, so a new input only changes how often. Tried (not kept; commit `774eb066` on branch
  `gc-pre-overloads`): collecting between expected types and overloads when the heap is at least
  256 MiB and twice what parsing kept: the high mode is gone (old input, six runs each: 1,337-1,447 MB with the
  change, median 1,433, against 1,388-1,505 MB, median 1,403, without it, where four runs were in the
  low mode and two at 1.50 GB; new input: 1,428-1,458 against 1,400-1,522), the emitted IR is identical,
  the self-build is 0.8% fewer instructions (66.78 G vs 67.29 G, five alternating runs), but the median
  peak rises 2.1%, the baseline's low mode being its best case, so the bar (median lower) is not met. Six
  runs an arm is thin: the gap is within the baseline's own 1.40/1.50 GB spread. A better fix would shorten what the overloads stage holds, not move the collection.
  Tried 2026-11-10 (master `6b8bd966`, branch `gc-probe-scope`, patch not kept): the overload probe's analyzers
  (`probe`, and the `full` check one) were locals of `bootstrapResolveOverloads`, so their state stayed rooted through
  the declaration rewrite that follows. Moving the probe into its own function that returns only the resolutions,
  the failure text and the check's difference (so both analyzers are out of scope when the rewrite allocates) left the
  `--emit-llvm src/orc_main.ab` IR byte-identical and did not move the modes. Peak RSS, `taskset -c 0-7`,
  alternating, 11 runs of the base and 10 of the change: base 1,468,828 and 1,473,696 KiB (2 runs) and nine from
  1,562,972 to 1,573,004; change 1,462,208, 1,463,188 and 1,465,028 (3 runs) and seven from 1,557,584 to 1,571,036.
  So the ~55 MB the high mode keeps is not the probe's dead state: it is live at the crossing, inside the stage's
  own analysis, which a narrower scope cannot release.
  Re-measured 2026-11-15 (master `6409ecd4` + #814's names-off/editor commits; `--emit-llvm` of this tree's
  `src/orc_main.ab`, absolute path, `taskset -c 0-7`, machine load 5-25): the bimodality is not
  there any more. The compiler of master before those commits, 10 runs: 1,721,716-1,742,524 KiB (a 1.2% spread,
  one mode). With them, 24 runs: 1,559,232-1,600,560 KiB (2.6%, continuous, no gap near the ~55 MB the high mode
  used to add: 23 of the 24 within 1,559,000-1,590,000). Not isolated, but the likely reason: the semantic identities (a string with the source path
  per name occurrence and per local) were a large part of what the stage holds, and with them gone the
  stage no longer moves the peak between two levels. No collection placement change tried or kept
  (nothing to fix; `gc-pre-overloads` stays unused). Closed; reopen if a run spread over 5% shows again.
- [ ] **Compiler speed: where a build's time goes (profiled 2026-11-15, master `6409ecd4` + #814's commits;
  nothing landed from it).** Method: `perf record -F 997/4999` of a self-hosted release build
  (`build src/orc_main.ab --no-cache`, stage 2) and of a small suite-like one (`tests/cases/modules/http-event.ab
  --fast`, 0.65 s idle, user 0.75 s, sys 0.17 s, 81k minor faults, maxrss 280 MB), phase times from
  `ABLA_COMPILER_MEMORY_TRACE=1` markers timestamped by the shell on the monotonic clock (`perf record -k monotonic`),
  samples attributed to phases by time. Release builds have no frame pointers, so `perf` call graphs do not chain
  Abla frames (no `-g` trees): attribute by time slice. Symbols are `abla_fn_<h>_<h>` hashes of the name and the
  parameters (`bootstrapLlvmFunctionSymbol`): to read them, print `symbol name` for every lowered function in a
  throwaway build (an `ABLA_SYMBOL_NAMES` stderr line in that function) and join.
  *Self-build* (47 s wall under load 10-14): the compiler process is the first ~8.5 s, serial; LLVM in children is the
  other ~39 s (codegen children 62% of all CPU samples, `opt` 29%, the compiler 8.6%, `ld.lld` ~0). The compiler's
  13.2 CPU-s: graph load + parse 1.3, normalize + pre-semantic pipeline 1.5, sema 1.1, IR lowering 3.6, LLVM module
  build 3.4 (27% in libLLVM), bitcode write + partition 1.5. The runtime heap and collector are 42% of it (5.6 s, 64% of
  lowering): collect + mark + consolidate 2.6 s, allocate/free/bins 1.6 s, strings/arrays the rest.
  *Small `--fast` build* (3 runs, 13,000 samples): the compiler process is 95% of CPU; LLVM 18%, heap + collector 25%
  (consolidate 4.0, allocate 3.9, collect 3.2, free 2.1, mark 1.1, bins 1.2), the compiler's own Abla code 54% spread
  over hundreds of functions, none above 1.6% self (`bootstrapEmitLlvmProgramPrepared`, the lexer 1.4,
  `BootstrapFunctionDeclarationIndex_find` 1.2, `bootstrapHashNameBytes` 1.2, `__ablaRuntimeStringBytesEqual` 2.3). CPU by
  phase: graph load 7%, parse 12%, pre-semantic 3%, sema 11%, lowering 25%, LLVM module build 19.5%, emit + link 22%.
  Lowering's top entries are whole-program summary walks, each its own traversal of every declaration's expression tree:
  `BootstrapCallers_collect`, `bootstrapCollectUsedAssignments`, `bootstrapRegionExpressionStoresModuleValue`,
  `bootstrapCollectDelegatedNames`, `bootstrapCollectEffectLocals`, `bootstrapRegionExpressionRetainsParameters`,
  `bootstrapExpressionUsesStm` (about 0.3-0.5% of the build's CPU each, ~3.5% together).
  *The collector*: mark-sweep, non-moving, non-generational; each pressure collection marks all live data (~400 MB on
  the self-build, threshold = kept + 256 MiB), so its cost is the mark of the live AST and IR, not the garbage. Levers
  tried on the small build, same tree, 10-12 alternating runs each, all dropped (<2% or worse): `MAP_POPULATE` on the 1 MiB
  heap chunks (sys 0.175 -> 0.156 s, wall unchanged); the merge trigger x4 (`__ablaRuntimeHostHeapMergeAt` 16 MiB / mapped >> 3:
  0.648 vs 0.641 s, same maxrss); skipping the pre-LLVM `runtimeMemoryRelease` and `bootstrapCollectAndRelease` when the
  heap is under 128 MiB (0.689 vs 0.666 s `--fast`, 2.275 vs 2.255 s release, +30-70 MB RSS: the work moves, it does not
  go away). Only a structural change moves it (a generational collector, or region allocation of the parsed AST, which is
  never garbage during a build); fewer collections cost memory, which the peak rule (`tools/test-compiler-memory-peak.sh`)
  forbids.
  *Analyzer summaries*: `bootstrapAnalyzer` builds the whole-program summaries (affine type names, mutable receivers,
  region calls, compile effects, the declaration/type/method/name indexes, `bootstrapProgramUsesStm`) per instance. An
  instrumented build counts the instances: `http-event --fast` 1 analyzer (1,328 declarations; prelude 37 ms of ~650,
  uses-Stm 2 ms), `hello --fast` 1 (784, 8 ms), `tools/ct/check` 1 (27 ms), `http-async` 4 (19,916 declarations total,
  129 ms), the compiler itself 5 (33,916, 421 ms of ~9 s). So caching across probe analyzers does not apply to the builds
  the suite makes; the four summaries are separate fixed-point analyses (a body re-walked when a method it calls joins the
  summary), not mechanically fusable; the realistic gain is ~3% of a small build for a refactor of passes spread over
  sema, ir and generics. Not done.
  What is left, in order of payoff: (1) the collector (above); (2) the lowering's per-pass tree walks, as one traversal
  that fills the used-assignment, delegated-name, effect-local and callers tables together; (3) `bootstrapEmitLlvmProgramPrepared`
  and the LLVM module build (19.5% of a small build, a third of it inside libLLVM: `LLVMVerifyModule`, `setValueName`).
  A change here must give byte-identical IR on the compiler's own source and a few suite cases.
  Re-profiled 2026-11-16 (master `5dc81c4c`, stage 2, `instructions:u`, one core): frontend (`--emit-llvm`) 3.73 G for
  `http-event` (61% of its `--fast` build, 18% of release), 8.52 G for abla-one's `gallery/web` (76% / 22%), 76.6 G for the
  self-build. So `--fast`, `run`, `serve` and the suite are frontend-bound; release builds are LLVM-bound. A `build --fast`
  discards LLVM value names already (`src/backend/llvm/core.ab`), so name discarding gains nothing there.
  *Permanent regions for the AST and IR: measured, not worth it.* The compiler's collections run through
  `__ablaRuntimeHostBackgroundSweep` (`orc_main.ab` turns background freeing on; `HeapStat` 5/6 are not collection counters).
  A scratch build stamped every object live at `parse.normalize.end` and counted the marked bytes of each later collection:
  the self-build collects only 7 times in all (5 after the stamp); the stamped (parsed and normalized) objects are
  ~95 MB of the 188-470 MB each collection marks (44%, 50%, 34%, 20%; 33% of the 1,440 MB marked in total). `http-event
  --fast` collects once, marking 24 MB, 12.5 MB of it stamped. Mark and sweep are about 11% of the frontend, so skipping
  the stamped third saves ~3-4% of the self-build frontend and ~2% of a small `--fast` build, for a collector change under
  the memory-peak rule. Not done. Scratch build: counters in `BackgroundSweep` and `HeapStat` 22-24/29, not kept.
  *The release preparation pipeline* (`BOOTSTRAP_COMPILER_RELEASE_PASSES`, the serial `opt` that is 26 s of the 47 s
  self-build; tried and declined 2026-11-15, nothing landed). Method: a variant of the constant, built as X1 (the
  current compiler builds the tree) and X2 (X1 builds it again, so X2 is "built with the variant"); the benefit is X2's
  own `--emit-llvm src/orc_main.ab` and the frontend of `tests/cases/modules/http-event.ab` (`perf stat -e
  instructions:u`, `cpu_core` line, 5 runs, spread <= 0.3%); the cost is `opt`'s instructions over the pre-opt module
  (deterministic; its wall and user times move with load by 20-50% and gave wrong answers). Baseline: 73.79 G, http-event
  4.510 G, opt 177.8 G. Per pass of the baseline (`opt -time-passes`, 23.7 s of passes + 3.3 s of analyses): SROA 3.7 s,
  Inliner 2.9, InstCombine 2.5, AlwaysInliner 2.0, BitcodeWriter 1.8, EarlyCSE 1.8, IPSCCP 1.6, SimplifyCFG 1.2,
  GlobalOpt 1.1; MemorySSA 1.0 (31% of the analyses).

  | Variant | opt work | compiler | http-event |
  |---|---:|---:|---:|
  | early-cse<memssa> -> early-cse<> | -2.2% | +0.15% | +0.24% |
  | the loop-mssa group (licm, rotate, unswitch) dropped | -8.8% | +0.52% | +0.69% |
  | the cgscc InstCombine dropped | -4.4% | +0.41% | -0.10% |
  | memcpyopt dropped | -2.5% | +0.38% | -0.04% |
  | the last simplifycfg dropped | -0.5% | +0.62% | 0.00% |
  | devirt<4> -> devirt<1> | +0.1% | -0.03% | 0.00% |
  | the early scalar block (simplifycfg, sroa, early-cse) dropped | -3.1% | +0.80% | |
  | openmp-opt, ipsccp, called-value-propagation dropped | -2.7% | +0.68% | |
  | always-inline dropped | not counted (user time +1.3 s) | +0.46% | |
  | the mem2reg/instcombine/simplifycfg block dropped | not counted (user time -0.4 s) | -0.05% | |
  | `-inline-threshold=100` | not counted | +0.23% | |
  | early-cse<> + loop group + cgscc InstCombine ("t2") | -17.0% | +0.75% | +0.99% |
  | the early block + ipsccp group + devirt<1> | -5.1% | +1.60% | +1.96% |
  | that + early-cse<> | -7.3% | +1.18% | +1.76% |
  | t2 + memcpyopt dropped | -19.6% | +1.07% | +0.98% |

  The chosen stack ("t2", branch `release-passes-cheaper` `b8dea026`, kept unmerged) made a self-build 47.2/50.1 s ->
  44.1/41.9 s (about -5 s), with stage 2 == stage 3 (`41e88e2a8a8a522a`), `tools/test-reproducible-elsewhere.sh --self`
  byte-identical and 16/16 of the self-hosted, compiler-memory, compiler-bitcode, analysis, codegen, fuzz and
  conformance tests. Declined: every user's compile would pay the +0.75-1% forever and only the compiler's own
  self-builds get the 5 s. Reopen only with a cut that costs the built compiler under ~0.2%: the table says the cheap
  ones are early-cse<memssa> -> <> (+0.15% for -2.2%) and nothing else; the rest of the serial `opt` is SROA, the
  inliner, InstCombine and always-inline, which cost quality to touch.
  *The allocator and the first collection* (2026-11-15; measured, declined, nothing landed). Instruction-level profile
  of `__ablaRuntimeHostHeapAllocate` (`perf annotate`): in the compiler's own build 44% of its samples are two locked
  instructions, `lock cmpxchg` 18.7% and `lock decq` 25.5%, the heap lock. The lock is on because the compiler enables
  the background-free helper (`src/orc_main.ab`: `runtimeMemorySetBackgroundFree(true)`) and the first collection's
  `__ablaRuntimeHostFreeStart` calls `__ablaRuntimeHostHeapShare()`: from then on every allocation and free takes the
  futex mutex (~3% of the self-build's frontend CPU). In a small build it is 5% of HeapAllocate (most never collect
  before the end). Not fixed: Drepper's mutex 2 needs the RMW at unlock to learn about waiters (no plain-store release),
  and dropping the lock between helper runs would race the thread-end hook (`999bc080` frees thread-locals from the
  heap). Elsewhere the allocate path has no hotspot (class index, free-list pop, parked accounting; the hot load is the
  popped block's next pointer, a cache miss). User programs are single-threaded by default and lock-free already.
  What does cost a mid-sized build is the first pressure collection: `memorySetCollectionGrowth(bytes)` puts it at
  live + bytes/2 (the compiler's 256 MiB step: ~135 MB), so `http-event --fast --no-cache` (272 MB RSS) collects once
  near the end for ~90 MB of RSS. `build --fast --no-cache` instructions (`cpu_core instructions:u`, 3 runs), master
  `9adebfd1`: base 5.81-5.85 G, RSS 272 MB; first collection at live + 3/4 step 5.44 G (-6.9%), RSS 365 MB (+93 MB),
  the compiler's own build peak 1,518,900-1,526,500 -> 1,521,000-1,546,300 kB (+0.5%), `files` (262 MB) and `http-async`
  (620 MB) unchanged; at a full step 5.44 G too but the self-build peak 1.52 -> 1.67 GB (+9%); with
  `ABLA_COMPILER_COLLECT_GROWTH_MB` 384/512 the self-build peak is 1.68/1.76 GB. Declined: it trades ~90 MB of peak for
  ~7% on the builds whose heap tops out between ~135 and ~200 MB, and shifts every user program that sets a growth, the
  memory-for-CPU trade the peak rule excludes (branch `gc-first-threshold` `490aece6`: one line in `host.ab`,
  `bytes / 2` -> `bytes * 3 / 4`; gc, heap, memory, runtime, collect and stress tests 21/21, stage 2 == stage 3).
- **Peak RSS swings with where a collection falls in the program's phases, not with the trigger (#677,
  recorded as a no-go for a trigger or marking fix).** (2026-11-09, master `0eaf983e`, branch
  `gc-schedule`.) `tests/benchmarks/json-megabyte.ab` at 170000, same binary and input: 912 MB in
  five of six runs and 1,946 MB in the sixth with address randomisation, 911.7 MB in eight of eight
  under `setarch -R`. The collection traces (tracked live bytes before and after each pressure
  collection, plus the bytes each root slot and each block layout marked) show why. The program holds
  one 338 MB parse tree at a time (`jsonParse` four times in a row, each previous tree dead once the
  next result is assigned). A collection at 495 MB tracked live either falls where the previous tree
  is already dead and the next not yet built (kept 157: roots 15 + 13 MB and the 128 MB text) or in the
  middle of the next parse, where that tree is live (kept 495: the `jsonParse` frame's slot holds
  338 MB). Nothing is retained wrongly: every marked byte is reachable from a rooted frame slot. The
  next threshold is live + half of live (742 MB), so the second case lets the following tree start
  over a heap that cannot be collected before 742 MB, and the peak is about 1.9 GB RSS. The ~1 MB of
  allocation that differs between runs (nothing in the benchmark is address dependent in what it keeps;
  the amount allocated before the collection differs slightly, so the collection lands on one side or
  the other) moves the crossing. Peak RSS also runs about 40% above tracked live (free lists, malloc
  fragmentation, the collector's tables). Tried as trigger changes (not kept; `ABLA_GC_RATIO` and
  `ABLA_GC_RETRY` knobs, commits on `gc-schedule`): (1) growth of 25% or 12% of live instead of 50%:
  the spread stays about ±25% across input sizes 140k to 180k (912 to 1,610 MB at 50%, 937 to 1,564 MB
  at 25%) and json-megabyte costs +5.8% (25%) and +9% (12%) instructions (trees, strings and maps do
  not change: small live heaps); (2) a second collection after a step of 12% or 25% of live when a
  collection of a heap of at least 128 MiB freed under 10%: removes the high mode on one build (1,101
  to 1,153 MB in 14 of 14 runs, against 1,900 in 9 of 14) but is +3.2% instructions, turns another
  build's stable 890 MB into 1,101 (12%) or 1,214 to 1,835 (25%), gave 2,149 MB in two of sixteen runs
  elsewhere (the others 1,237 to 1,245 against 1,389 to 1,421), and leaves the compiler's 1.41 to
  1.54 GB bimodality unchanged (8 runs each). A non-moving mark-sweep collector with a proportional
  trigger has this sawtooth by construction; only a trigger that collects after every few percent of
  growth (the instructions above) or knowing the program's phases would flatten it. Judge a runtime
  allocation cut (ablac-e5's to-string cut, +7% peak at 50%) by instructions and by the peak's median
  over many runs, not by one run.
- [ ] **Move Xtensa density legalization into companion 23.1.3-2.** The phase-3
  compiler stage mirrors the SDK's exact narrow encodings because `-mcpu=esp32`
  and explicit `+density` still leave 5,211 bytes across 199 firmware sections.
  Keep its frozen-script text differential until native selection replaces it.
  LLVM's inline-assembly literal creation must also set section alignment to 4
  (L32R requirement); normal compiler literal pools already do. Remove the
  compiler legalization only when all firmware bodies and alignments match.
- [ ] **Xtensa companion workflow publishing needs owner credentials.** In this fork, the manual
  workflow's `GITHUB_TOKEN` with Contents: write receives HTTP 403 creating a release, including after
  the exact source tag already exists. Revision 1 was published from the verified artifacts with the
  owner's token (draft then undraft, `--latest=false`). Wire an explicitly approved owner credential
  or retain that manual step; do not rebuild LLVM or weaken the three-platform gates to republish.
- [ ] **`make test` under 2 minutes after a compiler change too, and its tooling in Abla.** On 2026-11-01 at
  JOBS=30, starting at load 7.5 from other work: 154 s after a compiler change (about 3,850 CPU-seconds),
  115 to 119 s on a rerun with the same compiler (about 2,900; the suite's builds share the default cache, and
  `tools/run-tests.sh` clears it when the compiler changes). The cold run is the one left: this machine's
  8 fast cores and the rest (30 threads) do about 23.5 CPU-seconds a second however they're scheduled
  (JOBS=40, 48, 60: 158 to 162 s, on a quiet machine), so under 2 minutes needs about 2,800 CPU-seconds:
  less work per build. These measurements predate v0.2.31 and master 753d1d10's faster Linux builds; remeasure the full cold suite before using them as a current baseline. Starting test-self-hosted.sh late so it reuses builds saved 190 CPU-seconds and no wall time. A script that sets a compile-affecting `ABLA_*`
  variable or uses compile grants keeps `--no-cache`: the cache key ignores those variables, so a hit
  would pass without testing that mode. Over a whole run: LLVM 45% (`opt` 18% of all CPU), the frontend
  29%, libc 12%. Tried and dropped: glibc malloc tunables (no change); 
  Release builds' `opt`, `clang -flto` and LTO link stay: they are what those tests exercise. `tools/`
  is still 283 shell scripts; `tools/abla-test-driver` already runs `tests/abla-tests.json`, and
  `tools/run-tests.sh` and the scripts should move onto it.
  A script that changes what a build runs (a shim or wrapper on `PATH`, an empty `PATH`) also keeps
  `--no-cache`: a hit would pass without running it. Building the compiler itself: 67 s to about 54 s wall and
  153 to about 108 CPU-seconds on 2026-11-01, by doing only inlining and globalopt before the split;
  most of the rest is the frontend (about 10 s) and that step, both on one core.
  Whole-module O2 or O3 for the compiler itself instead of O1, split and O2 was tried on 2026-11-01: no faster
  (fib's `--emit-llvm` 3.28 G instructions split, 3.42 G O2, 3.28 G O3), and it takes about 120 s on one core.
  Removing unreachable `abla_fn_` functions before opt (local branch `prune-dead-functions`; hello world
  374 to 91) was tried on 2026-11-01 and not landed: release builds of small and mid-sized programs 6 to 19%
  less CPU, but no gain building the compiler (about 120 CPU-seconds either way; it comes out 7% smaller
  and its frontend 5% faster), and json-readers' readInteger 54% slower (16.6 to 25.6 ns), as LLVM inlines
  differently. Removing them after the inlining step keeps run times and saves nothing.
  By script on 2026-11-01 (CPU-seconds, about 4,000 in all with the crypto and SIMD tests): self-hosted
  480, doc-examples 310, ct-bridge 240, gc-growth 214, parity probes 185. Don't build gc-growth's stress
  run optimized: it runs 23x faster because collections move, so it would prove less. The frontend's
  hot spots are its lexer and string comparison, flat. 100 of 1,579 builds take 40% of build time: test
  programs importing the compiler, each compiled from scratch, which is what reuse between builds saves.
  Remeasured on master `8ccd7bb4` (2026-11-08), a stage1 compiler built from the v0.2.49
  seed, cold cache, `taskset -c 0-7`, JOBS=8, on a machine at load 12 to 16 from other work,
  in four chunks so each slot hold stayed under 10 minutes (the cache carries over between
  chunks): 331 commands, all passed, 277 s wall and 1,648 CPU-seconds in all (chunks
  `test-[a-c]` 84 s / 556 CPU-s, `[d-h]` 57 / 310, `[i-o]` 54 / 278, the rest 82 / 504).
  That is less than half the 3,850 above; at the 23.5 CPU-seconds a second this machine does
  with every core, it is about 70 s of wall time, so the 2-minute goal is met on a quiet
  machine and the 8-CPU slot is what takes longer. The longest commands (seconds, under
  contention): test-bignum-secret 71 (two `--no-cache` builds of one program, fast and
  release, plus an AArch64 build), test-ct 42, test-reproducible-elsewhere 42,
  test-json-ascii-spans 40, test-crypto-pure 39, test-compiler-memory-peak 36, test-uint256 34,
  test-crypto 34; the sum of every command's wall time is 1,657 s, so none is a serial
  bottleneck at JOBS=8.
  Critical path of the default `make test`, 2026-11-08. Run A: master `04aa6c7d` plus the step-4 test-driver
  moves, JOBS=30, 308 commands, 326 s wall and 2,050 CPU-seconds (the sum of `results.tsv`'s CPU column)
  at a load average of 30 to 50 from other work, so a command's wall time includes waiting for cores. Its
  longest commands (wall s, CPU-s in parentheses): test-bignum-secret 237 (54), test-ct 218 (43),
  test-json-ascii-spans 189 (114), test-uint256 165 (29), test-compiler-memory-peak 136 (25),
  test-reproducible-elsewhere 133 (82), test-crypto-pure 121 (54). The JOBS=8 figures above (277 s, 1,648
  CPU-seconds, 220 s as 1,750 over 8 CPUs) are the earlier chunked run, a different load. Timed alone in a
  slot (`taskset -c 0-7`, the installed v0.2.50 compiler, cold cache): test-bignum-secret 39.0 s wall for 38.9
  CPU-seconds, a short serial chain, so its 237 s in run A was waiting for cores; running its four independent
  sections side by side took 26.7 s (-31%) for 53.8 CPU-seconds (+38%), which only adds load to a CPU-bound
  suite, so it was not kept. test-self-hosted alone: 63 s wall and 216 CPU-seconds for 118 tests at 8 jobs;
  native-bootstrap-sema, the test with the longest wall time in it (61 s), is one `ablac build` of the sema
  module that takes 19.8 s wall (45.4 CPU-s) release, 24.9 s (25.3) `--o1` and 4.5 s (6.1) `--fast` when it
  has the machine to itself, and its program runs in 0.0 s: the 61 s was it sharing 8 CPUs with 117 other
  builds, and 216 CPU-seconds over 8 jobs is 27 s however the tests are cut. Splitting the driver cannot
  shorten it, and building that one test `--fast` would save 39 CPU-seconds (1.9% of run A) while taking the
  release pipeline off the largest program the driver builds: not changed. The seven suite scripts that wait
  for it (`serial_reason` in `tools/run-tests.sh`: they share build directories with its `suite-*` entries)
  took 45 s of wall time and 10 CPU-seconds in run A, the longest 20 s (test-borrow-lifetimes), and they are not
  duplicates to delete: five of them (borrow-lifetimes, eval-steps, floating-point, local-shadowing,
  nominal-scalars) are in `tools/test-fast-builds.txt`, so the recipe builds them at `--fast` and the driver
  entry builds them for release. On a quiet 32-thread machine the tail is then about 27 s of driver plus 20 s
  of those scripts, against a whole-suite CPU bound of 2,050 / 23.5 (the CPU-seconds a second this machine does
  with every core, above) = 87 s: the suite is CPU-bound there too, so the way to a shorter run is less CPU,
  as above. Not pursued.
  By CPU (2026-11-08, `tools/run-tests.sh` now records each command's user and system seconds
  as the fifth column of `results.tsv`; cold cache, JOBS=8, four chunks, 332 commands, 1,754
  CPU-seconds): test-self-hosted 95, test-reproducible-elsewhere 94, test-ct-bridge 91,
  test-doc-examples 71, test-bignum-secret 54, test-gc-growth 54, test-crypto-pure 51,
  test-math-v8 43, test-transactions 43, the compile-time parity probes 40, test-json-ascii-spans 36,
  test-uint256 31 and test-project-path-symbols 31. The top 15 are 791 CPU-seconds and the top 40
  1,196: a flat tail. Getting to 960 (under 2 minutes at JOBS=8 on CPUs 0-7) needs about 40% less
  CPU, and checking the biggest for duplicated work found little to share: test-bignum-secret's
  builds are two different programs, each in fast and release; test-self-hosted's 89 tests build
  distinct programs, and the seven of its `suite-*` entries that rerun a script also in the recipe
  (borrow-lifetimes, floating-point, nominal-scalars, unsafe-stack-memory, local-shadowing,
  eval-steps, borrow-duplicates) cost about 13 CPU-seconds; test-reproducible-elsewhere builds
  two things to compare them, so both builds are the test. Stripping `--no-cache` from
  test-uint256 gave 22.0 and 14.8 CPU-seconds against 18.5 and 25.0 as written: inside one
  suite run each program and flag set is built once, so the cache shares little. What is left
  is the cost of each compile (LLVM is 45%), a separate item.
  Fast-build screen of the biggest scripts outside `tools/test-fast-builds.txt` (2026-11-08, each run alone in a
  slot with `taskset -c 0-7`, the compiler `make ablac` builds from master `3fce16e3`, CPU-seconds release against
  `ABLA_TEST_FAST_BUILDS=1`, all passing both ways): doc-examples 70.8 / 23.8, generics 18.0 / 12.8, yaml 13.5 /
  10.7, affine-move 18.0 / 16.1, uint256 27.2 / 25.0, json-limits 23.9 / 24.6, crypto-encrypted-rsa 27.5 /
  32.9, math-v8 39.9 / 51.2, transactions 28.4 / 56.1: a program that computes a lot costs more unoptimised.
  Moved onto the list: doc-examples, generics, yaml and affine-move (they check what programs compute and
  what the compiler reports, not release code). In a default suite run their CPU went 69.5 / 19.2 / 21.4 / 18.9
  to 27.2 / 13.9 / 19.9 / 17.9 (129.0 to 78.9, -50.1 CPU-seconds); suite totals between runs differ by more than
  that (master changed in between), so the saving is per script: 50.1 of a cold-cache suite of 1,920 CPU-seconds
  (about 2.6%), under the 5% this lever was meant to reach. The release builds of the four still run in `make test-full` (4 passed). Left out:
  uint256 (explicit modes, 2 CPU-s), json-ascii-spans 114 CPU-s (word scans in optimised code),
  reproducible-elsewhere 82 (builds twice to compare), crypto-pure 54, bignum-secret 54 and ct 43 (release output
  or explicit modes), compiler-memory-peak 25.
  CI runs `make test`, so the release builds of the moved scripts run in the release process's `make test-full`
  gate (run by hand), not on every push, as for the 78 scripts already on the list.
  Cold baseline on master `d0a750ed` (2026-11-10, a stage 1 built by the installed v0.2.52, `make test`, JOBS=30, one
  slot hold, load average 22 to 38 from other work): 310 commands, all passed, 242 s wall, 2,656 CPU-seconds (the sum of
  `results.tsv`; 4,036 s of summed command wall time). CPU per command: test-ct 165 (240 s wall), test-self-hosted 144,
  test-reproducible-elsewhere 131, test-ct-bridge 125, test-json-ascii-spans 113 (138 s wall), test-doc-examples 96,
  test-crypto-pure 67, test-gc-growth 65, test-bignum-secret 59, test-math-v8 56; none is over 6.2% of the CPU.
  A cut tried and dropped: building test-json-ascii-spans' GC-stress program with `--fast` instead of release. The
  release build is the cheap one, because the stress run collects at every safe point and the unoptimized program
  spends far longer in them. Alternating pairs on 8 CPUs, user+sys CPU-seconds of the whole script: release 122 and
  112, `--fast` 216 and 250.
  Where the CPU goes, by process (2026-11-10, per-process `perf` of each script cold, fast-list env as in the suite; 310
  commands, 2,131 CPU-seconds in the gate run): test-ct 185 is python3 47% (the checker), llvm-objdump 29% (9,080 runs in 400
  checker runs, one per function read) and the compiler 12%; test-json-ascii-spans 123 is 95% the test programs running
  (GC stress ~70, `--fast` ~41, release ~6); test-self-hosted 113, test-ct-bridge 95 and test-doc-examples 72 are 78 to 93%
  the compiler in `--fast` builds (frontend and `--fast` code generation, shared across the builds of programs that import
  the compiler: a frontend-reuse item, not a script cut); test-reproducible-elsewhere 92 (opt 55%) and test-gc-growth 61
  (99.7% the program itself) are what they test; test-crypto-pure 58 is the compiler 39%, qemu 21%, llc and opt 20%.
  The bound: 2 minutes in the 8-CPU slot needs about 960 CPU-seconds (-55%), and test-level cuts give 5 to 6% of that
  (the two below, about -36 and -50 CPU-seconds), so the lever is per-build compile cost; on a quiet 32-thread machine
  the suite's CPU is about 91 s already. Cut: tools/ct/check-asm.py disassembles the functions of a check with one
  llvm-objdump run (test-ct 136 to 100 CPU-seconds, 133 to 98 s wall, every build/ct/*.log byte-identical, plus one log for a control: two names at one address, which a multi-name dump prints with the body under the last; a whole-object
  dump per process was slower, 204, since 400 runs each parse a large object for the few functions they read). Cut:
  test-json-ascii-spans' `--fast` and GC-stress passes run the boundary lengths (0 to 18 and four on each side of 128
  and 256) and the full 72-length schedule in all three modes runs under `make test-full` (RUN_TESTS_FULL=1 or
  JSON_SPANS_FULL=1): 83 to 32 CPU-seconds for the script here. Not done: the checker's inner loop (a state scan per
  step: `any(t.startswith("hdrp:") for t in state)` and the prefix scan in `write`) would take about 15 CPU-seconds more
  but changes what a security checker looks at; it needs ablac-19's read, not a drive-by edit.
  What is specific to programs that import `abla/compiler` (2026-11-10, master compiler `build/ablac.bin` of batch 21,
  instructions:u of `build --fast --no-cache`, ABLA_DEBUG=0, one pinned core): an empty program 1.300 G; with
  `abla/compiler` only (tests/cases/extension-fields/api.ab) 1.506 G (+16%), ct-bridge/retry-argument.ab 1.512 G,
  native-cstring/main.ab 1.594 G (+23%), compile-time-files/modes.ab (adds abla/fs and a compile-time action)
  1.630 G (+25%). The import is three modules (compiler entry 1,007 lines, bridge 276, parser 561, plus
  abla/unsafe), so about 110,000 instructions a line end to end. Sampling the empty and the modes build at 200,000
  instructions (the compiler's `abla_fn_` names mapped through the `"abla.source"` attributes of its own `--emit-llvm`,
  0 unmapped) and taking the difference, the added samples by phase: lexing and parsing 26% (`bootstrapLexWithTrivia`
  alone 8%, the parser's `parsePrimary` and `parsePostfixOn` 5%), the module graph, import validation, declaration
  indexes and name hashing 24% (`bootstrapValidateStrictImports`, `BootstrapModuleGraph.parse`,
  `bootstrapDeclarationBoundNamesIn`, `FunctionDeclarationIndex.find`, `bootstrapHashNameBytes`), runtime helpers 30%
  (array append, string equality, allocation: mostly what the two above call), sema and lowering 14%, libLLVM 5%
  (the extra functions are mostly dropped before code generation), libc 2.5%. Compile-time evaluation does not show:
  the action in modes.ab adds under 2.5%. So the extra cost is the module's source going through the frontend on every
  build, not evaluation; the lever is loading less of it (a module read for its contract only already exists; a lazy
  parse of the bodies of declarations nothing reaches would be the structural cut, and the staged-parse cache that
  saved about 4% (#638, closed) is the measured bound on caching what the frontend produces). No cut proposed.
  Tests that failed under load (2026-11-10 to 11, ablac-e6; all eight handled, branch `load-stable-final`): the cause in
  six was a wall-clock budget used as a test limit: `run-limited.sh`'s `ABLA_MAX_SECONDS` (test-http-server 15 s,
  test-dns-async 30 s, test-compiler-memory-peak 120 s, test-reproducible-elsewhere the launcher's 600 s), a fixed
  polling window (test-http-server's port line, 5 s; test-android-rpc-example's first request, 10 s; test-build-killed's
  120 s and 10 s waits), or a bound on how long a stage took (test-tls-faults 20 s, test-dns-async's 9 s "fast"
  bounds). The rule applied: a budget is CPU time (`ABLA_MAX_CPU_SECONDS`, prlimit, which load does not change) and the
  wall-clock limit only ends a hang (minutes); a wait polls while the process lives; an assertion says which event ended a
  wait (an NXDOMAIN answer, not "within 9 s"), not how fast. test-tls-unix's inherited-deadline and handshake checks used
  250 ms and 3 s timeouts and a 2 s bound: the stalled peers now trickle for 40 s and sleep a minute, so an enforced
  deadline (200 or 250 ms) and a missing one (40 s) are far apart and the bound sits between; its happy-path waits are a
  minute. A trap met on the way: `unixConnect` and `tcpConnectIpv4` reject a timeout over 10 s (the connect fails at
  once), the TLS upgrades take up to 600 s. Evidence (4x oversubscription: 32 busy loops on CPUs 0-7 next to the test,
  each hold under 9 minutes in the full-then-build slot pattern): test-http-server 575 runs, test-tls-faults 34,
  test-compiler-memory-peak 23, test-tls-unix 22, test-dns-async 22, test-build-killed 40, test-android-rpc-example 58,
  test-reproducible-elsewhere 21 (three runs a hold), all passing. Before the changes the same load did not reproduce the failures (test-http-server 20 of 20 and
  test-tls-faults 8 of 8 passed at 4x and 8x), so those fixes follow from the budgets, not from a failing run.
- [x] **Tests run on every push to master and on PRs** ([CI](docs/ci.md)): the Linux suite and an
  arm64 macOS host/fixed-point job. Tests only; releases still start by hand.
- [x] **Parser-derived formatter.** `ablac fmt` preserves comments and verbatim syntax,
  checks full AST/token parity and idempotence before atomic writes, and supports stdin,
  `--check` diffs and one line-width setting. See `docs/formatter.md`.
- [x] **Language server.** `abla-lsp` is the separate compiler-backed language server and
  transactional refactoring engine, using protocol 1 over `ablac analyze --stdio`.
  No native LSP adapter or Node dependency belongs in ablac.
  Duplicate builds across scripts, 2026-11-09 (master `544efc82`, stage1 built from the v0.2.49 seed; every compiler
  call of one full run logged through a wrapper passed as the compiler to `tools/run-tests.sh`: parent script, `ABLA_*`
  environment, arguments with the `-o` value removed, source-file hash; `JOBS=8`, cold cache, calls made by other
  compilers inside `test-self-hosted.sh` not seen): 2,479 `build` calls, 2,334 distinct (source, flags,
  environment) keys, so 145 repeats (5.8%). Only 16 repeats are across different scripts (14 keys): the four
  `--no-cache` hosted builds that `test-build-removed-outputs.sh` and `test-sidecar.sh` share, two invalid-program
  diagnostics shared by `test-diagnostic-hints.sh` and `test-null-operators.sh`, `math-v8/interface.ab`
  (`test-math-fast.sh`, `test-math-v8.sh`), `rsa-keygen/generate.ab` (`test-crypto.sh`, `test-crypto-pure.sh`) and
  six single-source programs the driver builds that a shell script builds again. The other 129 repeats are one script
  building the same thing again on purpose: `test-codegen-cache-race.sh` (30), `test-discovery-cache.sh`,
  `test-build-killed.sh`, `test-compile-effects.sh`, the fuzzer: scripts that test the cache or the build itself.
  1,371 of the 2,479 calls carry `--no-cache` (55%), so a shared cache would not reach them. A suite-wide cache
  for identical (source, flags) builds would save about 0.4% to 0.8% of the builds depending on the key (the key above:
  source hash, arguments without the `-o` value, `ABLA_*` environment; re-derived by ablac-f3 with 2,338 distinct
  keys, and with the `.ab` paths dropped 20 cross-script repeats), not CPU-weighted, but the shared ones are
  small cases: a measured no-go, nothing changed. The suite's CPU is in distinct builds (the
  frontend and LLVM per program), which is the compile-cost work above, not in repeats.
  2026-11-15 (ablac-9e, the gate of merge29: 409 commands, 5,692 s of wall and 5,039 CPU-seconds summed, so about
  711 s at JOBS=8 with perfect packing; run-tests already starts the longest first). The 20 longest, rerun with a
  compiler wrapper that logged each build: 1,454 builds, 982 of their about 2,300 CPU-seconds (43%); a release build
  1.2 CPU-seconds on average (421 of them), a `--fast` one 0.6 (795). Done on branch suite-speed: programs that are
  not under test as `--fast` code built release (x509 165 to 6 s of running its programs; test-ct's tools 364 to
  169 s), test-ct as four entries, compile-eval-shared-state without the `auto` tier (it is `jit`) and as two
  entries, tls-pure-interop's eleven builds up front four at once, the nested runners at 2 workers, and
  `make test-quick` (about two minutes: the guards, the commands under 5 s and the touched areas' tests).
  Open: **a release object cache.** A release build is one whole-module object, outside the codegen-unit cache
  (`--no-cache` or not): http-event built release took 2.2 s with and without the default cache, against 0.7 s for
  `--fast`. Keyed by the compiler, such a cache misses on every build after a compiler change, the case this item
  is about, and the repeats within one run are the 0.4% to 0.8% above, so it pays only for reruns with the same
  compiler (a failure's rerun, `make test` twice); the lever after a compiler change stays per-build compile cost.
  2026-11-17 (ablac-c2, a gate of a branch off master, 451 commands, 0 failures, 5,537 CPU-seconds of commands; a launcher
  wrapper logged each of the 5,239 compiler calls with its CPU and owning script): the compiler is 3,854 CPU-seconds (70%):
  1,808 release builds 1,586 s (0.88 each), 1,912 `--fast` builds 1,398 s (0.73), 1,062 `--emit-llvm` 415 s, `analyze` 167 s.
  The same source and flags built by two different scripts: 59 builds, 42 CPU-seconds (0.8%; the environment was not logged,
  so some differ in it): sharing builds is a no-go again, as on 2026-11-15. The release-heavy scripts are release on purpose
  (the tls ones for #822, parity and reproducible-elsewhere for the release output, aarch64's release half for coverage).
  No cut of 10% or more exists that keeps the tests' power. Two found and made: test-tls-faults polled `/proc` with a
  `readlink` process per process (about 2.3 CPU-seconds a look with 1,300 processes): 49.9 s to 13.3 s wall, 42.5 to 1.5
  CPU-seconds; and test-aarch64-linux, the longest single command (613 s of wall in that gate), builds its programs in
  workers (2 under the suite): 210.9 s to 86.2 s wall, CPU unchanged. The ranking by CPU: ct-bridge 230 (557 `--emit-llvm`
  calls), fuzz-abla 216, tls-pure-interop 207, self-hosted 187, aarch64 164, analysis-memory 109.
- [ ] **Editor analysis integration.** Grow opt-in graph-aware analysis and indexed positional
  queries from the compiler's own parser/type APIs. Update abla-lsp separately after the compiler
  capabilities are validated; use the same parser-derived `ablac fmt` for formatting.
- [ ] **Clean-bootstrap convergence.** Tiers 4 and 5 of `docs/reliability-roadmap.md`: two
  independent bootstrap routes that reach the same canonical compiler IR on fresh builders.
  Bounded first gate: manual Linux `bootstrap-convergence.yml` compares the pinned
  v0.2.45 route with v0.2.44 through the v0.2.45 source tag, raw pre-prune IR at
  identical logical paths, fixed points, provenance and compiler objects/binaries.
  This is historical-seed convergence within one lineage. It now gates each release: `tools/release-convergence.sh`
  dispatches it for the release's source commit, `tools/release-check.sh` requires a green run, and the seed manifest is
  written to the release notes. An independent translator (a second implementation of a frozen bootstrap subset; a design
  decision, since `docs/bootstrap.md` rejects a second compiler implementation) and target-independent maintenance remain open,
  as do both roadmap tiers.
- [ ] **Language editions and a deprecation policy,** and signed package identities above the
  immutable locks, when the ecosystem needs them (`docs/reliability-roadmap.md` section 8).

## Compile time and memory

- [ ] **Deferred: a compile-time generation reused across edits (#1022; decided 2026-11-19 with the lead).** The idea: key a
  generation by its slice (the declarations and support it lowers, the standard-library sources among them, the compile
  globals it reads, the compiler binary's identity and the host machine), and on a hit load its objects and skip the write
  analysis, analysis, lowering and emission. Not built, because it would rarely hit where it pays: the game client's slice
  is the whole game (`nativeRun` reaches 5,327 functions, 8,423 declarations), so almost any edit of the client is inside it
  and must miss, while an unchanged build is the build cache's already. The programs whose `#` sites reach little would hit,
  and their generations cost 0.3 to 2.5 s, mostly passes. Keys by whole file are simple but miss on an edit to an unreached
  function of a reached file; keys by declaration would hit there and need the slice's text per declaration. Revisit when a
  program has a large slice that stays stable while the code around it changes (a compile-time asset baker, say). Safeguards
  agreed if it is built: capability sites that already disable the object cache (filesystem.read, environment, network) also
  disable it, a trace line says hit or miss and why, `ABLA_COMPILE_EVAL_CACHE=0` turns it off, and a negative test edits a
  standard-library function the slice uses and expects a miss.

- [x] **Cached small blocks cannot be reused for another size (closed 2026-11-16, see the last paragraph).** The native lists
  (`__ablaRuntimeHostSmallLists`) use an adaptive 32 MiB floor and 128 MiB ceiling;
  the compiler explicitly caps them at 32 MiB. A smaller budget does not evict
  blocks already retained on the wrong size's list. Remeasured on `6c69d56c`
  (2026-11-05), three alternating triplets, release binaries, CPU6; GNU time
  `%M`, median MiB, not a sum over processes:

  | Program | Plain malloc/free | 32 MiB cap | Adaptive default |
  | --- | ---: | ---: | ---: |
  | trees | 227.02 | 227.01 | 227.04 |
  | strings | 160.25 | 160.45 | 159.28 |
  | maps | 124.71 | 123.78 | 124.05 |
  | json-readers (3000,100) | 116.77 | 150.75 | 167.87 |
  | json-megabyte (30000) | 183.69 | 266.59 | 215.10 |
  | sizes rising by 8 B, phase by phase | 70.84 | 111.56 | 111.58 |
  | sizes falling by 8 B, phase by phase | 70.71 | 100.43 | 100.42 |

  Synthetic phases retain 500,000 fresh flat strings at each length 8..56,
  release the phase, then collect. Final list walks confirm 32 MiB stranded in
  the first 48/56 B classes when rising, or the first 96 B class when falling.
  Separate unmanaged counters (not used for RSS) measure exact-class misses
  with a free block in either of the next two 8 B classes. Rates, 32 MiB / adaptive:
  trees 0/0%, strings 3.69/2.19%, maps 6.70/6.79%, json-readers 35.95/34.66%,
  json-megabyte 78.85/80.70%, rising phases 0/0%, falling phases 28.57/28.57%.
  A repeatedly visible free head can count many times: these are opportunities,
  not predictions of useful reuse. Reader counts reproduce exactly in repeats.

  Tried and dropped: (1) exact hit first, then at most two larger classes,
  at most 16 B slack; physical capacity in existing unused header+8 (no header
  growth), physical-class return/accounting, logical GC bounds unchanged;
  (2) age trimming after two collections without a class hit, bounded to 8 MiB /
  131,072 free calls per GC, with a rotating cursor; (3) their combination.
  No variant passes. With the adaptive default, fallback adds 2.18% strings
  instructions, trim adds 1.68% trees, and combined adds 2.52% trees / 2.97%
  strings. Megabyte peak rises 215.10 -> 301.36 / 318.44 / 302.98 MiB
  (fallback / trim / combined); reader only falls 167.86 -> 166.22 / 167.86 /
  166.21. At 32 MiB, combined helps megabyte 266.37 -> 189.59 MiB (trim alone
  also helps, to 206.26), but reader rises 150.75 -> 151.22 and trees instructions
  rise 4.49%. Rising-phase peak only falls 111.55 -> 107.75 with trim/combined;
  fallback cannot borrow smaller old blocks. Falling phases improve to 94.95 MiB
  with fallback/combined. Fib/nbody instructions stay within 0.00001%.
  Trimming opposes the adaptive reuse/exhaustion policy: discarding idle lists
  can leave room for a subsequent larger keep budget, while per-hit age tracking
  adds work. The nonlinear RSS is not attributable solely to cached-byte totals.
  Stopped at the failed runtime/RSS gates: no compiler self-build peak, firmware,
  GC-stress or threads success is claimed for these rejected variants.
  Screened 2026-11-08 (`docs/measurements/small-block-lists-screen-2026-11-08.md`, patch beside it): a
  lower floor (16, 8, 4 MiB), trimming the lists to the new budget at each collection, and freeing every list
  that saw no hit since the last sweep (its head unchanged, no per-hit cost). A lower floor costs trees
  +15% to +49% instructions, strings +31% to +45%, maps +11% to +18%, and gets json-readers 168 to 143 MiB
  (-14.9%, floor 8) for +5.2% instructions; trim changes nothing, freeing unhit lists changes json-readers by
  0 MiB and raises json-megabyte 218 to 298 MiB. No variant passes; not pursued. What would still be open is
  a signal that separates json-readers' use of its lists from trees' without a per-hit counter.
  Compiler self-build bound (2026-11-16): the compiler caps the lists at 32 MiB, and a self-build's
  cgroup peak (all its processes, systemd `Memory peak`) is 2.3 GiB, so recovering every cached byte
  would save at most 1.4% of peak memory, under the 2% bar; the screened variants cost 1.7% to 3%
  instructions on trees and strings. Closed, no change proposed.
  Prototypes, exact patches, scripts and raw data remain in
  `worktrees/ablac-small-remeasure/build/cache-lab/` (`report.md`, `summary.json`,
  `rss-runs.json`, `probe-{runs,rechecks}.json`, `screen-{runs,summary}.json`).
  Tried and dropped (2026-11-04): a host-only miss-path pool with4KiB pages and a
  strict1MiB reservation, exact-size lists first and libc fallback,16-byte slot strides
  but unchanged32-byte object headers. Fresh NovaKind icons saves11.81% instructions
  for35 vectors and4.19% for140 (five pairs, exact SVGs). MVC instead rises3.52% health,
  1.34% login,0.82% dashboard,0.80% query32 and0.93% invalid-login (three pairs, exact
  bodies); body16k rises0.22%. Five endpoints fail the0.5% regression bar. Stop at that
  gate: JSON/QR/compiler/firmware peaks and comprehensive threads/GC validation were not
  run; no memory-success claim. The native string smoke and its GC-stress run passed.
  Runtime source restored; prototype and raw data retained under
  worktrees/ablac-small-pool/build/pool-lab/{report.md,prototype.patch,summary.json}.
- [ ] **Non-Linux runtime baselines remain incomplete.** macOS arm64/Intel now have five-run
  v0.2.45→v0.2.47 runtime/RSS/size measurements (2026-11-06, CI42159997472;
  docs/macos-runtime-measurements.md plus checked-in raw data). Median-time geomeans
  +1.42%/−0.59%, all individual timing ranges overlap; JSON peaks broadly flat.
  Shared Darwin adapter growth adds 448–464 B on arm64, 456–4,560 B on Intel (page thresholds).
  This pair already contains the allocator/root-frame work in both arms, so its
  original pre-change baseline remains unmeasured. v0.2.47→v0.2.51 on the same runners
  (2026-11-09, CI42612637080, same page): median geomeans +1.63% arm64 / +0.71% Intel,
  every range overlapping; trees is up on both (+10.8% / +14.9%, as on Wasm below), maps' peak RSS
  +9.4% / +12.3% (Intel maps binary +4,096 B, arm64 https-client +16,512 B), nothing else beyond noise.
  The benchmark job takes the two tags as dispatch inputs. Wasm now has a baseline too:
  [docs/wasm-runtime-measurements.md](docs/wasm-runtime-measurements.md) (v0.2.45 to v0.2.51, eight programs under Node,
  nine to 25 rounds): sizes +1.5% at v0.2.50 and +3.4% at v0.2.51 (geomean), `trees` +10 to 20% in run time at v0.2.51 and
  back to v0.2.50's on master after the native null test, the rest inside the noise; tool in `tools/wasm-bench`.
  The other non-Linux targets still lack comparisons. No optimization
  selected from this noisy measurement. An earlier Darwin size-list try gained no
  cycles and raised peak memory.
- [x] **Strict-imports rechecks loaded standard-library modules on every build.** On 2026-11-03,
  the entire validation cost 41.46M instructions (2.27% of a fib `--fast` build) and
  104.59M (0.56% of a NovaKind tool build); the library-only saving is smaller. Not pursued.
  Remeasured 2026-11-08 on master `7ec1bdf4` as the most any cache could win: a compiler with a
  switch that returns from `bootstrapValidateStrictImports` before any work (every module of the
  standard library is strict, so the check runs in every build), user instructions of `build --fast
  --no-cache` on one P-core, three alternating pairs, best of each: fib 1,287.7 M against 1,261.1 M
  (-2.06%), maps 1,441.4 against 1,415.7 (-1.78%), string-helpers 1,901.6 against 1,869.3 (-1.70%),
  json-megabyte 5,077.7 against 5,016.1 (-1.21%). Even deleting the whole check stays under the 2%
  bar on three of the four programs, and a cache that must be keyed on the compiler, every module's
  contents, aliases, edges, manifests, target and report mode, and still runs for the program's own
  modules, would win a fraction of that: a measured no-go, nothing changed. (Both columns are the best of
  three, whole-build `instructions:u`, so each drop is the check's work plus its allocation and the collector
  pressure that goes with it; a cache's lookup and key hashing cost something too, so its real ceiling is a
  little below these drops.)
  Narrowing the scan can change diagnostics: it uses all loaded declarations, class members,
  visibility and module order. A safe cache must account for compiler/checker version, all
  ordered module contents, aliases and import/export edges, manifests, target and report mode;
  alternatively cache immutable per-module summaries and recompute against the complete graph.
  Test diagnostics and visibility reports across edits, collisions, alias and target changes.
  **Done without a cache** (2026-11-10, #741): the cost is the findings walk (skipping only it saves 23.3 M of the
  24.7 M the whole library check costs on an empty build; the visibility sets are 1.4 M), and most of that was two
  linear costs in `bootstrapStrictImportFindings`: `bootstrapDeclarationAt` scanned every declaration of the module
  for each candidate identifier that no visible module declares (a local `index` or `value` sharing a name with some
  global), and every declaration's bound names were computed up front. The declarations come in source order, so the
  enclosing one is now found by binary search (a step back to the last whose end is past the offset; unordered lists
  keep the scan) and the bound names at the first candidate that needs them. Diagnostics and visibility reports are
  identical to a master stage 2 (a 900-name clash program, https-client, empty, fib, maps, trees); user instructions of
  `build --fast --no-cache` on one P-core, three alternating pairs: empty 1,355.3 M to 1,336.1 M (-1.42%), fib
  1,456.2 to 1,436.5 (-1.38%), maps 1,623.2 to 1,595.2 (-1.73%). What remains of the check is the lexing it shares
  with the parser (memoised) and the token walk itself, about 0.3 to 0.4% of a small build; a per-module summary cache
  is not worth its risk.
- [ ] **`abla-compare`'s server builds only a few percent faster than on v0.2.31** (3.9 to 3.8 s,
  2026-11-02): its frontend is about 1.7 s of it and its O2 1.8 s, and neither shrank much.
  On 2026-11-03 its build ran 15% fewer instructions (frontend 6 to 10%, opt and llc 14%).
- [ ] **`abla-compare` headers-32 is slower with one worker** (2026-11-06):
  217,171 requests/s versus Zig's 255,180; Abla leads by 8% with six workers.
  A last-byte case-folded rejection filter before full header-name comparison
  passed differential, native, JIT, GC-stress and Wasm tests but had no clear
  speed win. Three alternating baseline/candidate pairs were 180,330/195,325,
  187,947/178,417 and 177,240/183,638 requests/s (+8.32%, -5.07%, +3.61%);
  ratio of medians +1.83%. Admission load was 11.34 (one-minute load average).
  At that load a three-pair screen cannot resolve effects under about 5%; other
  scenarios were not measured. Rejected patch and raw samples are in
  `worktrees/ablac-headers-32/build/headers-lab/`. No larger header-summary
  rewrite is planned for now.
  rewrite is planned for now.
  Remeasured 2026-11-10 on master `7c706497`'s runtime (oha 1.10, one worker on CPU 2, clients on CPUs 4 to 7, three alternating runs, not a quiet window): headers-32 Abla
  210,653 to 224,840 requests/s against Zig 228,291 to 242,594 (about -8%), and in instructions per request, which
  do not move with placement or load: Abla 40,711, 40,711 and 40,713 (each within 0.01%) against Zig 19,156 to
  19,028, cycles per request 10,448 / 10,059 / 10,331 against 4,954 / 4,931 / 4,829. The profile of Abla's
  server (instructions:u, 200,000 per sample): `httpAsciiEqualInsensitive` 18.8%, `HttpRequest.header` 18.0%,
  `httpParseRequest` 17.9%, `textFindSequence` 11.8%, then allocation (`HostAllocateGeneral` 8.1%, `ObjectBlock`
  4.4%, `ArrayAppendGrowing` 4.0%). The five lookups each walk up to 32 headers of one length, so the length test
  rejects nothing and the case-folding comparison runs on nearly every candidate. The last-byte rejection filter
  the 2026-11-06 note tried (no clear throughput win at load 11) is a 10.4% cut in instructions per request here:
  `HttpRequest.header` compares `(last byte | 32)` first, 40,553 to 36,354 (parameters 12,055 to 12,005, plaintext
  8,017 to 7,976), branch `http-header-filter` with `tests/cases/http-header-lookup`. A second cut, on branch
  `http-parse`: a header value's line end is found by a loop over at most 48 bytes and by the shared search only
  past it (the shared call costs about 150 instructions for a 12-byte value): headers-32 36,354 to 34,448
  (-5.2%; -15.1% against master's 40,553 with the filter), parameters 12,012 to 11,903, plaintext 7,985 to
  7,878 (alternating A/B, ±0.1% between runs), with the request-scan differential extended to line ends around
  the 48-byte window. Profile after both: `httpParseRequest` 35.0% (now including that loop), `HttpRequest.header`
  22.1% (about 47 instructions per candidate: array get, field loads and the size test, run for up to 32
  candidates by five lookups), `textFindSequence` 10.4% (now the header-block end search in `httpEventFrame`, over
  about 900 bytes), allocation about 12% (`HostAllocateGeneral` 7.1, `ObjectBlock` 3.4, `ArrayAppendGrowing`
  2.0), `httpAsciiEqualInsensitive` 4.6% (the real matches and the filter's false positives). What is left is
  structural: a header is an object with two substrings, and the lookup walks objects. A lowercase-name index built
  on the first `header()` call costs about what the lookups it replaces cost at five lookups and more for fewer,
  so it is not worth it; per-header laziness would change what `HttpRequest.headers` exposes. Stopping here.
  Tried and dropped (2026-11-10): `textFindSequence` is 9.4% of a plaintext request (the header block's end, `\r\n\r\n`,
  searched byte by byte in `httpEventFrame`). A version that skips eight bytes at a time while none is the first
  byte (the exact zero-byte test on the word xor the repeated byte, guarded by `__ablaRuntimePlatformUnalignedWords`) passed
  a differential against a plain search (every begin and end, sequences of one to nine bytes, first bytes at every word
  alignment) but did not pay: instructions per request plaintext 8,012 to 8,009, parameters 12,038 to 11,927,
  body-1k 10,870 to 10,939, headers-32 40,665 to 41,305 (+1.6%). A request has a `\r` every 20 to 30 bytes, so most
  words contain the first byte and the word test is overhead; searching for the rarer last byte of the sequence
  (`\n`) would face the same density. Not kept.
  Fixed cost of one keep-alive request in abla-compare's plaintext server (2026-11-10, master `9def8f6d`'s runtime, one pinned
  worker, instructions:u per request, Abla 8,023 against Zig 3,877; #759): the stages measured alone, each call inside a `region`
  as the server runs it (200,000 calls, minus the empty loop): `httpParseRequest` 1,922 (a two-header request), `httpEventFrame`
  3,045 (the parse plus the header-block end search 449, two header lookups and the version check), `httpEventResponse` 1,145,
  `httpText` 374, one `HttpHeader` object 149. Outside a region the same object costs 286 (glibc `malloc` is 43% of it), so
  numbers taken from a plain loop overstate allocation by about 2x. Allocation counts per request (gdb hit counts, 1,000
  requests over one connection): 15 object blocks, 4 array blocks, 4 string concatenations, 1 integer-to-text. Flat profile:
  `httpParseRequest` 15.6%, `textFindSequence` 9.0%, `httpEventResponse` 8.7%, `HttpEventServer.step` 7.6%,
  `processNoEscapeInputInRegion` 7.3%, the allocator 14.7% (`HostAllocateGeneral` 6.9, `ObjectBlock` 4.7, `ArrayBlock` 3.1),
  `webNoEscapeRoute` 5.8%, `HttpRequest.header` 3.8%, `httpEventFrame` 3.6%. Cut 1 (branch `http-objects`): the request is built
  with the accepted peer, not copied to attach it (one 8-field object per request): plaintext 8,023 to 7,834 (-2.4%),
  parameters 12,057 to 11,884, headers-32 40,645 to 40,455. Left and why not: the header objects and their two substrings
  are `HttpRequest.headers`' type; the two empty `parameterNames`/`parameterValues` arrays per request could be one shared
  empty array only if no caller appends to them (an API promise, about 250 instructions); the per-write `TcpConnection`
  is a resource that closes its descriptor when dropped, so reusing one object needs a change to the resource rules;
  `HttpEventFrame` (3 fields) is a return object of a public function. Word-wise scans of the header block do not pay
  (above). So the remaining gap to Zig is spread over about 20 sites of 100 to 400 instructions each, with no single cut over 3%.
  Where the event server's per-request objects live, and what the allocator costs (2026-11-10, #763, same setup, plaintext):
  the no-escape path (`httpEventServerNoEscapeHandler`, what abla-web's `webNoEscapeRoute` routes use) runs the whole request
  inside `processNoEscapeSlot`'s `region`, so the request, header, response and frame objects are bump-allocated and freed with
  the region: 7,853 instructions and about 2,800 cycles per request. The escaping path (`httpEventServer` with a router, or
  `httpEventServerHandler`) parses and dispatches outside a region, because the handler may keep the request or the response:
  the same handler costs 13,348 instructions and 7,800 cycles (+70% and 2.8x in the first run; cycles later read 15,000 to
  23,000 for both versions on a loaded machine, so quote instructions). Its profile (instructions, share of the request):
  `memoryPromoteString` 15.8% (the response copied out of the response region one byte at a time through `value[index]`, about
  2,100 instructions for 150 bytes; branch `promote-copy` copies it with one memory copy: 13,347 to 12,195, -8.5%),
  `httpParseRequest` 11.4%, `ObjectBlock` 9.3% (4.7% on the no-escape path), the collector's pressure collections 6.6% plus its
  page bitmaps 2.2%, `processSlot` 6.0%, `HttpEventServer.step` 4.4%. glibc `malloc` and `free` are under 1% of both paths
  (`_int_malloc` 0.7%, `memmove` 2.3%, `memset` 1.2%). A plain loop that creates objects outside a region spends 43% in
  `malloc`; that was measured, its cause was not. It fits a loop that frees nothing until a collection, so every object is
  a fresh `malloc`, while the server's blocks come back through the collector's lists and `malloc` is rarely reached, but
  that is an inference. So (1) the no-escape path has its objects in a region already; (2) the escaping path
  pays for managed-heap objects and their collection, not for `malloc`; (3) running the escaping path's request inside a region
  reset between requests would free objects a handler is allowed to retain (a stored `HttpRequest`, a response kept for a
  retry), so it needs the handler's promise not to retain, which is the no-escape handler type that exists. The lever for
  applications that use the router would be a no-escape form of `HttpRouter.dispatch` (abla-web's `webNoEscapeRoute` handlers
  already take that type), not a hidden region. Decided not to build it (ablac-d1, 2026-11-10): the servers that matter do not
  fit it. abla-web's generated server template and NovaKind's gateway call `httpEventServerHandler` with an escaping closure
  (middleware closures, per-request state), and NovaKind's main server hands `{ request -> novakindDispatch(router, request) }`
  to abla-one's `oneLiveServer`, which runs its own event loop (`web_live.ab`, no region) and whose handlers reach Postgres,
  sessions and files; none of them has been audited for a no-retention contract, and a type that forbids retention is not one
  they can adopt. What that loop does repeat is a parse: `OneLiveServer.httpWithPeer` parses each request head once to read
  Content-Length and again for the full request, then copies it to attach the peer.
- [x] **`abla-compare` json-strings-4k, one worker, rechecked** (2026-11-10, master `7c706497`'s runtime, the setup of the
  headers-32 entry; the 2026-11-06 matrix had Abla 91,781 requests/s against Rust 120,887, -24.1%, and a profile of
  52.3% `jsonPlainStringEnd` + 25.2% `jsonStringIsPlain`): instructions per request, three runs each, Abla 64,308
  (64,297 to 64,321) against Rust 98,864 to 100,001 and Zig 225,619 (the 2026-11-06 diagnostic had Abla at 181,371), so the
  ASCII word spans and the UTF-8 validator that landed since take Abla's cost per request to 35% below Rust's;
  requests per second in this placement are too load-dependent to quote (Abla 62,947 to 137,679 over the runs). No
  longer trails, nothing to cut.
- [ ] **`abla-compare` one-worker parameter routing trails Zig** (2026-11-06):
  parameters measured 276,924 versus 308,076 requests/s. The locked abla-web
  `webNoEscapeRoute` and stdlib `HttpRouter` both use `httpMatchPath`; the
  direct web routes do not have a precompiled route object. A bounded native
  segment-scan prototype retained the checked matcher for compile time and
  passed matcher/capture/precedence differential, GC-stress and hostless Wasm
  tests. On 2026-11-07, three alternating pairs gave median gains of 1.81%
  (parameters), 2.77% (parameters-16) and 1.54% (route-tail-128). Other
  scenario ratios of medians included context -4.22%, json-int64 -6.04%, and
  body-1k -4.87%; grouped samples may include drift, so those drops are not
  attributed to the change. They exceed the noise gate, so this is a no-go.
  Full samples, baseline/candidate binaries and the uncommitted prototype are
  in `worktrees/ablac-route-match` (`build/route-lab/measurement.json`).
  Remeasured 2026-11-10 on master `7c706497`'s runtime (string equality, maps and the packed
  slots changed since; abla-compare `baed16d`, one worker pinned to CPU 2, oha 1.10 on CPUs 4 to 7 in a
  slot hold, 6 s of load, three alternating runs, not a quiet window): parameters Abla 296,775 to 302,842
  requests/s against Zig (1 event, 2 handler threads) 226,259 to 250,883, so Abla leads by about 25% in this
  configuration and no longer trails; the 2026-11-06 quiet-window figures (276,924 against 308,076) used the
  harness's own placement and oha 1.16, so the two are not paired. Instructions per request, the number this
  placement does not disturb: parameters 12,055 (3 runs 11,994 to 12,078).
- [ ] **A map lookup waits on a cache miss** (2026-11-03): 83% of `__ablaRuntimeMapEntry`'s cycles in
  maps are the load of its slot from a 4 MB slot array. Slots are now 32-bit (two to an i64
  element: entry + 1 in the mask's bits, the hash's upper bits above them as a mark), halving the
  array. 2026-11-08, wall time on a pinned core: maps 0.220 s to 0.197 s (-10.5%); json-megabyte
  peak RSS +1.5% (the earlier 64-bit-to-two-slot prototype was +7.7%), time unchanged. Cycles and
  instructions still wait for a projects-e8 fair window. Instructions (bench-compare, 3 rounds):
  maps -9.3%, every other case within +-0.1%. maps' peak RSS is +12.2% (127 to 142 MB) though
  nothing is retained: tracked live after a forced collection is lower (6.6 against 8.8 MB at
  150000 entries), and with collections off its peak is 15% lower (177 against 210 MB). The
  program ends within one growth step of its first collection; the new layout allocates fewer
  bytes per entry, so that collection comes later in the run, when more is live. Other
  benchmarks' peaks move -0.5% to +1.6%.
- [ ] **`ablac test --o1` costs short suites build time** (2026-11-03): a bundle's build is about
  65% dearer than `--fast`'s (abla-qr: 28 G instructions against 17 G) for tests that run 10x
  faster; a suite of tests that each run in milliseconds is slower than before. `--fast` keeps
  the old profile; the `--o1` pipeline itself hasn't been trimmed as the release one was.
  Codegen-level screen (2026-11-04, three alternating cold pairs): keep LLVM Less. None
  with the same optimized IR cuts PDF build+run instructions 27.6%, but QR's rise 89.7%
  and its stripped executable grows 82%; NovaKind tool builds drop 53% (help smoke only).
  No single default wins: do not add a program heuristic. Worktree ablac-o1-codegen,
  build/codegen-lab/report.md has the raw build/run/size data.
  Remeasured on v0.2.53 (2026-11-10, the published install, `--fast` runtime pruning on; one `ablac test <file>` per test
  file of abla-qr 032dd0e and abla-pdf 68982d9; user instructions on one P-core, sampled, split by process into the
  compiler's (build) and the test program's (run); cold = an empty cache, warm = the same cache again):
  - Whole suites, build + run: QR `--o1` 266 G (20 s) cold and 189 G (11 s) warm, against `--fast` 1,922 G (154 s)
    and about 1,880 G. PDF `--o1` 159 G (19 s) cold and 14.5 G (1.4 s) warm, against `--fast` 260 G (21 s) and 200 G
    (13 s). `--o1` wins both suites cold and warm. QR's reader_test alone runs 1,719 G at `--fast` against 152 G.
  - Builds: cold, an `--o1` bundle costs 2.1 to 2.3 times its `--fast` build (PDF 148 G against 63 G; QR without
    reader_test 77 G against 37 G), dearer than the 65% of 2026-11-03, because pruning cut `--fast`. Warm, a bundle
    builds in 0.26 to 0.44 G in either mode (the cache): the `--o1` premium is paid only after an edit.
  - Where a cold `--o1` build goes (PDF reader_test, 37.6 G): libLLVM 67%, about 25 G, mostly machine code generation
    (SelectionDAG instruction selection, greedy register allocation, live ranges; IR passes about 5%). ablac's own
    frontend and lowering take 22%, about 8.4 G, the same as in its `--fast` build. libc takes 10%. In `--fast`, LLVM
    is 3.9 G.
  - Per file, `--fast` wins cold only on tests that run in under a gigainstruction: PDF reader 22 G saved, raster 21 G,
    writer 10 G, crypt 3 G; QR png, render and tables 1 to 3.5 G. Picking `--fast` for those alone would save PDF's
    cold suite about 36% (57 of 159 G) and QR's about 2%. It saves nothing warm.
  - Not proposed: no default change (`--o1` wins every suite), and no per-bundle threshold. Which tests run short is
    known only after running them, so it would need a record of past runs, and it would save only what one cold
    rebuild of the short bundles costs.
- [ ] **A map is built on boxed generic arrays.** maps spends 21% in `__ablaRuntimeMapEntry`, 12% in
  `abla_map_set`, 17% appending to and setting its parts' arrays (2026-11-02). Since string
  concatenation allocates out of line, maps runs 1.3% more instructions. 2026-11-08: the entry
  arrays already store int keys and values densely (an array takes its first element's kind), so
  only string keys and boxed values pay 24 bytes an entry; a dense string kind would need the
  collector to scan it, so the parts stay generic arrays. Instead a probe reads a key where it
  sits (boxed or dense) without building a value, a set hashes its key once, and the entry
  arrays append and store through inline in-place cases: maps -14.0% instructions and -15.6% cycles
  (best of 9, one P-core) against the packed slots alone; json-megabyte -0.7% / -2.0%; peaks
  within 0.5%. Compile cost: maps +5.7% instructions, json-megabyte +0.9%, stripped size +4.9% / +0.7%.
- [ ] **A call through a function value calls its wrapper directly only for a capture-free lambda kept
  in a `val`** (`bootstrapLlvmKnownFunctionValue`). A parameter that a caller's inlining makes
  constant still goes through `abla_llvm_call_indirect`'s copy and switch.
  Screened 2026-11-08 (v0.2.50's `--emit-llvm`, counting `call` sites of `abla_llvm_call_indirect` that
  `bootstrapLlvmKnownFunctionValue` does not already make direct): the compiler has 5 (3 in
  `bootstrapEmitPartitionedObject`, 2 in `bootstrapNativeBuildWithEmitterStateCache`: a few calls per
  build); the abla-compare server 7 (`webNoEscapeRoute`, `webInvokeScopedMiddleware` twice, the router's
  `dispatch`, `HttpEventServer` slot processing, a bearer-auth lambda), the websocket load server 9
  (`WebSocketServer` tls and release paths); `perf/dispatch.ab` (its `weigh` lambda is a `val`, so already
  direct), the other seven `perf/` benchmarks, `json-megabyte`, `json-readers` and `websocket-codec` have none.
  The server sites take handlers out of tables or fields, which are not provably one function, and a
  profile of the compiler's `--fast` self-build (every 20 M instructions) has no sample in the
  dispatcher at all. Under 1% on every benchmark and the self-build, below the bar, so nothing changed.
  I did not run the servers under load (the websocket harness needs its Bun client); their sites are the
  unprovable kind.
- [ ] **A benchmark's cycles can move 20% with the code unchanged.** `fib` at 2026-11-01 is byte-identical machine
  code at another address and takes 20% more cycles. `tools/bench-compare.py` (removed in #807, see git history at a8e65b35) reported instructions for that reason.
  Reproduced 2026-11-04 with string bulk copies: the new `memcpy` import moves fib's
  unchanged recursive body from 0x1de0 to 0x1e40 (start mod64 32 to 0, loop mod64 0 to32).
  Cycles rise 13.3% in five pairs and 18.6% in seven more, with unchanged instructions.
  A scratch link placing both bodies at 0x10620 restores cycles (five pairs: 2.132G vs
  2.136G, +0.19%). Screen release function/loop alignment separately over all13 programs,
  including the size cost of 64-byte alignment; do not tune the string-copy change to fib.
  Evidence: worktrees/ablac-string-copy/build/copy-lab/{report.md,alignment-runs.json}.
  Tried and dropped (2026-11-04): `--align-all-functions=6` (64 bytes) against
  `=5` (32 bytes), both retaining `--align-loops=32`, on 0d5e56ed + string-copy
  4132cb2a with the same frozen stage2 compiler. All16 release builds pass and their
  LLVM-generated function symbols meet the requested alignment; the ordinary CRT-free direct link
  is preserved. Stripped size rises **2.228% median over13 benchmarks**, or **1.919%
  over all16 programs**, failing the 0.5% median bar. These are two forced policies,
  not a claim that the current default aligns every function to32 bytes.

  | Program | 32-byte functions (B) | 64-byte functions (B) | Change |
  | --- | ---: | ---: | ---: |
  | fib | 12,912 | 13,360 | +3.470% |
  | sieve | 15,632 | 16,176 | +3.480% |
  | nbody | 41,296 | 42,096 | +1.937% |
  | trees | 15,024 | 15,536 | +3.408% |
  | strings | 18,288 | 18,992 | +3.850% |
  | maps | 22,256 | 22,896 | +2.876% |
  | dispatch | 16,816 | 17,392 | +3.425% |
  | matrix | 38,736 | 39,472 | +1.900% |
  | websocket-codec | 33,040 | 33,776 | +2.228% |
  | json-readers | 124,728 | 126,456 | +1.385% |
  | json-megabyte | 196,968 | 199,240 | +1.153% |
  | event-http-server | 138,624 | 140,096 | +1.062% |
  | https-client | 126,168 | 127,800 | +1.294% |
  | mvc | 241,984 | 243,968 | +0.820% |
  | qr | 484,016 | 487,568 | +0.734% |
  | icons | 1,146,768 | 1,155,728 | +0.781% |

  The saved-object relink controls add32/64/96 bytes of live read-only padding before
  text while preserving each policy's alignment. No new runtime sweep was started:
  the size bar already fails, so no cycle/variance advantage for64 bytes is claimed.
  The earlier default-policy fib placement control above has five samples per arm.
  Before/after copying: medians2.085/2.458G cycles, sample CV6.64/0.40%; the two
  fixed-placement controls: medians2.132/2.136G, sample CV4.27/7.67%. These data
  isolate placement only, not forced32-vs64 variance. Full size records,
  link commands/objects/controls and the prior variance calculation are in
  worktrees/ablac-align-screen/build/align-lab/. No production setting changed.

- [ ] **Temporaries spanning IR blocks never share a stack slot.** Every IR value that is
  not a scalar gets its own 24-byte slot. A value used only inside one IR block, defined by
  its first access and never a collection root gets `llvm.lifetime` markers, so LLVM can
  overlap those (a release server 1.5% smaller, the compiler 2.4%). The rest still keep
  their own slots: values that cross blocks (a `when`'s arms, a loop's body) and roots,
  whose slot addresses the root frame holds for the whole call. Liveness over the block
  graph (the borrow analysis computes one) would let markers cover the first; roots need
  their frame entry cleared where they die.
  Screened 2026-11-08 (master `3ceffa02`, v0.2.49 seed, stage1 with a temporary switch that lets a
  non-root value touched in several blocks take its markers from its first to its last access in
  instruction order, which is an upper bound: it ignores loops and branches, so real liveness keeps
  slots at least as long): the stripped compiler built with the switch is 7,605,840 bytes against
  7,606,192 (-0.005%), the websocket echo server 93,808 against 93,840 (-0.03%), and the compiler's
  `sub $n,%rsp` frame bytes over its 2,368 functions 757,520 against 764,624 (-0.93%). So block-graph
  liveness for non-root values would free under 1% of frame bytes and almost no code, below the
  bars (1% of size, 5% of peak stack); the switch is not kept and nothing changed. Roots, which hold
  most of the slots across blocks, are the part left, and need their frame entry cleared where they die.
  Screened 2026-11-10 (master `85f5e3f3`, v0.2.52 seed, branch `root-slots` at `7f86a598`):
  - No clearing is needed. Rooted values already share one `gc.block` array that a single memset
    zeroes, so two roots whose accesses don't overlap can take the same entry. The collector then
    scans a stale value, as it already does after a root dies.
  - The switch `ABLA_ROOT_SLOTS` colours rooted values by their first-to-last access in instruction
    order. Each interval is widened over every jump or branch back to an earlier label, repeated
    until nothing changes.
  - Results:
    - The compiler: its 1,317 functions with a root block hold 3,359 rooted values (beside 7,678
      rooted locals). Sharing puts the values in 2,113 entries. Frame bytes (`sub $n,%rsp`) go from
      773,512 to 744,512 (−3.75%); stripped size from 7,676,608 to 7,671,376 (−0.07%).
    - json-megabyte: frames −3.5%, size −0.05%. json-readers: frames −3.0%, size +0.24%.
    - The websocket servers and event-http-server: within ±0.1%.
    - The eight `perf/` benchmarks: byte-identical (after O2 they keep almost no root blocks).
  - gc-stress, lazy-root-frames and local-root-liveness pass with the switch on.
  - Below the bars (1% of size, 5% of peak stack), so the switch is not kept and nothing changed.
  - Rooted locals, twice as many entries, are what's left. They are named by text across
    `local.*`, `resource.peek` and `place.root`, and capture paths would need the same intervals.
    Even sharing a similar fraction (about −9% frame bytes) moves no code or instructions: the block
    is still one memset.

Measured on a 10K-function Wasm application (86 MB of LLVM IR). Its dev build's compiler,
collecting each time its heap grows by 256 MiB, peaks at about 1 GB and takes about 28 CPU
seconds (88 G cycles); never collecting, it takes about 24 (73 G cycles) and peaks at
10 GB. (Plain globals for the root frame until threads are enabled were tried: 5% faster
compiler, 1% slower fixed-step simulation; branch `perf/compile-memory-v2`.) Not yet done:

- [ ] **Where a `--fast` build's CPU goes** (2026-11-08, master `8cbb4a67`, stage1 from the v0.2.49 seed,
  `perf record -e instructions:u -c 400000 --inherit` of `build --fast --no-cache`; a function's
  `abla_fn_` name maps to its source name through the `"abla.source"` attribute of the compiler's own
  `--emit-llvm src/orc_main.ab`). `tests/cases/modules/unsafe-boundary.ab` and
  `examples/websocket-echo-server.ab` (about 3.6 G instructions each) split alike: the compiler's own code
  58 to 59%, in-process LLVM (opt and FastISel code generation together) 27%, libc (malloc, memset) 7 to 8%,
  the separate clang and ld.lld processes under 5%. Inside the compiler's share: runtime helpers 17 to 18%
  (`__ablaRuntimeStringBytesEqual` 4 to 5%, `ArrayAppend` plus `ArrayAppendGrowing` 4.5%,
  `ObjectBlock`/`AllocateOutOfLine` 2.5%, `MapEntry` 1%), module/hash/text utilities 8.5 to 10%
  (`bootstrapTextContains` 1.2 to 2%, the name hash 1.5 to 1.8%, the declaration index's `find` 1 to 1.5%),
  the parser 5%, the lexer 1.4 to 2%, the analyzer 2 to 5%, IR lowering 3 to 4%, the LLVM emission on the
  ablac side 4 to 5%. libLLVM itself is flat: no symbol over 1%. Nothing reaches 5% alone, so a 5% cut on
  `--fast` programs needs several of these together or a structural change (reusing the frontend's work on
  the standard library between builds). Done from it: `bootstrapReadRunningImageIdentity` hashed the 8.3 MB
  compiler image a word at a time with two modulo steps per word (1.3 to 1.6% of a build); two words a step
  gives the same two residues with half the divisions: 3,559.7 M to 3,550.8 M and 3,637.5 M to 3,628.3 M
  instructions (-0.25% each, three alternating runs; the executables are byte-identical).
  Screened 2026-11-08 (`docs/measurements/native-fast-screen-2026-11-08.md`): the in-process passes
  (`mem2reg`, `simplifycfg`) are 0.2% to 2.5% of the LLVM time and dropping them moves code generation by +7%,
  +6.6% and −11% on three programs; FastISel at -O0 is the cheapest code generator (SelectionDAG +34% to +62%,
  -O1 +156% to +190%); the DWARF line tables `--fast` carries by default are 7% to 9% of a build (up to 15% in a first run)
  (`--no-debug`: 9% to 17% smaller executables). Adding `sroa` or `instcombine` to `mem2reg` and `simplifycfg`
  changes the pair's total by +0.2% and -0.4% (`map`), -20.3% and -7.7% (`unsafe-boundary`), -1.4% and -0.8%
  (`string-helpers`). No setting reaches 10% on the small programs; not pursued.
  Call-site screen 2026-11-08 (master `3fce16e3`, a `-g` release compiler, `perf record --call-graph dwarf` at one
  sample per 1 M instructions of a `--fast` build of `unsafe-boundary.ab` (4.0 G) and per 20 M of the compiler's own
  `--fast` self-build (83.7 G); the DWARF inline frames name the source function; the two recordings are kept in
  `~/archive/ablac-callsites-2026-11-09/`): in the small build
  `__ablaRuntimeStringBytesEqual` is 3.6% with no caller above 0.2% (type-name comparisons in sema), `ArrayAppend`
  1.6% + 1.1% growing (the lexer 0.30%, `bootstrapLlvmEmitFunction` 0.18%), and `bootstrapTextContains` 2.2%, of which
  `bootstrapFloatBridgeMustPreload` (a scan of every module's whole source for "compiler", twice, with no stop at
  the first hit) 0.70%, `bootstrapCompileBuiltinEffect` 0.58%, `bootstrapCompileExternalEffect` 0.23%. In the
  self-build the same helpers are 3.0%, 2.3% + 0.9% and 0.6%, the biggest single call site 0.56% (`ArrayAppend` from
  `bootstrapLlvmEmitFunction`), `malloc`/`free` about 9% and the collector (`MemoryCollect`, marking) about 7.6%:
  no single site above 0.56%, so 3% would take about six such sites. Done: `bootstrapTextContains` calls `textFindSequence` (the tuned scan, same result)
  and the preload check scans once and stops at the first hit. Stage-1 compilers of master and of the change,
  `build --fast --no-cache`, user instructions, best of 2 to 3 alternating runs, outputs byte-identical: fib 1.288 G
  to 1.263 G (-1.93%), maps 1.442 to 1.417 (-1.74%), unsafe-boundary 3.656 to 3.557 (-2.70%), the self-build
  83.702 to 83.370 (-0.40%). The bar was 3% of the self-build: not met; the small builds, which the suite is made of, gain
  about 2%. (`bootstrapReadRunningImageIdentity` reads as 4.5% in the `-g` profile only because that image is 24.8 MB;
  the release compiler's is 8.3 MB.) One of two candidate stage-1 builds, run through the v0.2.50 seed, crashed at
  the 4 GiB address-space limit (`[abla-limit] process crashed`) and the rerun passed, the peak sensitivity above.
  Peak RSS of three stage-1 builds each through that seed (`ru_maxrss`, KiB): master at the v0.2.51 pin 1,420,024,
  1,513,132 and 1,412,392, the change 1,517,412, 1,407,812 and 1,417,600: both show the 1.41 and 1.51 GB modes
  of the item above, and the medians are 1,420,024 and 1,417,600 (-0.2%): no sign that the change raises the peak.
  The change's gate (stage 2 == stage 3, `make self-rebuild`, suite 312/312) ran before its rebase onto the pin;
  batch 2's combined gate on master (stage 2 == stage 3, self-rebuild, 317/317) covers the merged tip.
- [ ] **Reuse the frontend's work on the standard library between builds** (parked 2026-11-08; next in line after
  per-call boxing, lead 2026-11-19). It is the suite's structural lever: on 2026-11-19 the gate's suite was about
  6,800-7,500 CPU-seconds over about 490 commands, nearly all of it compiler calls, and after the per-test cuts
  (be0edb51, 2fbb1219, 3580e3ea, 710dbf4d: about 415 CPU-s) what is left is spread thin over many small builds
  (test-self-hosted: 450 builds of 0.2 to 2.5 s at --fast; the compile-eval shared-state test: 80 of about 1 s), each
  analysing the same standard library again. A build server is not the way (measured 2026-11-19): 20 module programs
  of the suite built `--fast --no-cache` in one process that kept one `BootstrapModuleState` between them (a hidden
  `--build-many-fast`, scratch only) took 107.0 and 107.1 G instructions against 107.3 and 103.4 G as 20 processes
  (+0.3% and -3.5%), the 18 binaries identical: what the shared parse saves, the longer-lived heap's collections take
  back. Today's fixed cost: an empty `main` is 1.65 G instructions to `--emit-llvm` (2.27 G built `--fast`), of which
  the runtime's allocator and collector 25.6%, loading, lexing and parsing 22%, analysis and the rewrite passes about
  18%, lowering 9.5%, the backend and libLLVM about 13%, the dynamic loader 4.9%; the allocator is ablac-4e's item.
  In the profile
  above the compiler's own code is 58 to 59% of a `--fast` build and the standard library's modules are
  most of what a small program imports, so lexing, parsing, analyzing and lowering them again each
  build is the largest block left. My estimate, not a measurement: if a build could load their analyzed
  and lowered form from a cache keyed on the module's sources and the compiler, a small program would drop by
  a quarter to a third of its instructions; the cost is a serialized form of the analyzer's and lowerer's
  state (declarations, indexes, inferred results) that must give byte-identical output.
  Measured (2026-11-08, `build/ablac.bin` of master, `perf stat -e instructions:u` on one P-core, `--fast
  --no-cache`; M instructions). An empty `main` costs 1,157. The same imports with an empty `main` (nothing
  reachable, so nothing lowered or sent to LLVM, but every imported module loaded, parsed, rewritten and
  analyzed): `abla/bits` 1,160; `abla/udp` program 1,606 (full 2,013); event-http-server 1,977 (full 3,649);
  https-client 2,241 (full 3,991); websocket-echo 2,346 (full 3,817); `unsafe-boundary.ab` (a 92 KB program) 2,178
  (full 3,602). So loading and analyzing the imports alone is 0 to 1,190 M over the empty build, 31% of
  websocket-echo. Where the time goes, from `perf script` sample order of the websocket-echo build (a sample is
  400 k instructions): load + lex + discovery/staged parse about 24%, the whole-program rewrite passes
  (receiver names, generics, expected types, overloads) 8%, semantic analysis 20%, IR lowering 20%, LLVM and
  link 28%. The import-only build splits alike up to lowering: parse 33%, rewrites 10%, analysis 28%. So for a
  small program the stdlib's frontend (parse through analysis) is about half of a build, more than the 25 to
  33% estimated above, but only the parse part is a per-module function. The existing discovery cache (parser
  data of unaliased modules, keyed by compiler image and content) is already in play on cached builds and
  gains little: an edited program with a warm discovery cache is 3,608 to 3,736 vs 3,817 M (-2 to -5%).
  What blocks a bigger cache: `BootstrapModuleGraph.parse` rewrites each module's text by the aliases,
  prefixes and shadows of the whole graph (`bootstrapRewriteModuleSource`), the rewrite passes after it run
  "over the whole raw program each round" and are not idempotent (frontend.ab), and sema consumes the merged
  declaration list, so analysis results are not per-module values.
  Built and measured (2026-11-08, branch `frontend-reuse`, stage1 from the same tree vs its seed; records of
  the staged parse in `BootstrapModuleState.acquireParsed` and, under `--no-cache`, discovery records for
  standard-library modules only; both keyed by the compiler image and the exact source; the staged key adds the
  module's own declaration names and the effect grant, not the other modules': a first key that included
  `dependencyFingerprint` missed on every edited program, because that fingerprint contains the program's own
  source). `--fast --no-cache`, records written by a build of a different program: udp-echo-once -8.9%,
  unsafe-boundary -4.8%, https-client -3.9%, websocket-echo -2.2%, event-http-server -1.3%; executables
  byte-identical in all; the build that fills a cold directory costs 2.5% more. Below the 8% bar for small
  builds (mean about 4%), so not merged: the staged parse of 17 of 18 modules is a hit and still saves only
  3.4% (130 M) of websocket-echo, because the parse is a small part of the "24%" above (loading, import
  scans, the rewrite and strict-import passes and lexing stay), and what remains is the whole-program rewrite
  and analysis, which are not per-module values. Next lever would be caching the analysis, not the parse.
  Design of a safe cache (as first designed; the built key above is narrower): immutable per-module records of the staged parse (declarations, bodies,
  handlers) for modules that are unaliased, have no compile-time actions/transforms/subparser registrations and
  no declaration edits, keyed by compiler image identity (size + sampled hashes as the discovery cache has,
  or a full content hash), the module's canonical path identity, the exact rewritten source text, the manifest
  visibility/strict flags and `syntaxOnly`/target; anything else is a miss, a record that fails validation is a
  miss, and `--no-cache` bypasses it. The graph still loads, resolves imports and rewrites every build, so
  diagnostics, strict-imports and visibility reports see the same inputs. Expected gain: parse is at most the
  24% above, minus decode cost and minus what the discovery cache already saves, so a ceiling of about 12 to
  16% and likely under the 15% bar; it reaches the bar only together with caching the rewrite or analysis
  stages, which needs the structural change above.
  Tried first, and not worth keeping (2026-11-08, `--fast` builds of `unsafe-boundary.ab` and
  `websocket-echo-server.ab`, three to four alternating runs): `__ablaRuntimeStringBytesEqual` comparing
  eight-byte words when both strings are 8-byte aligned (the precedent of `bootstrapNameEquals`):
  3,634 M vs 3,638 M and 3,556 M vs 3,556 M instructions, output identical: the compiler's strings are
  mostly unaligned (literals are `align 1`, names are slices of source text) or short, so the word path
  rarely runs, and an unaligned word load needs a new intrinsic the v0.2.49 seed cannot compile.
  `__ablaRuntimeArrayAppend` is already a fast path (room and kind check, one store); its 4.5% is the number
  of calls, not their cost.
- [ ] **A Wasm dev build's `opt` runs whole-module and serial.** In the compiler's driver
  (not a program embedding the toolchain) a development module of 150,000 or more
  instructions is cut into 8 code generation units after `opt` and generated by child
  compilers at once (`bootstrapEmitHeldWasmObject`, `codegen_units.ab`), so only `opt` is
  serial. Splitting the finished module was measured as not paying (llvm-split 6.5 s for an
  llc that goes 11.0 → 3.5 s; total cycles +16%, dev wasm +240 KB of data).
  Screened 2026-11-08 on master `d7aa0009`, `ABLA_KEEP_LLVM_TEXT=1` IR, external `opt` with
  the fast pipeline and `llc -O0` (CPU times; the machine ran at load 15 to 47, so wall
  times are rough):
  - game-glimpse's Wasm client (177 files, 46K lines; dev build 6.1 s, 11.4 MB of IR,
    887 KB of Wasm): `opt` 1.4 to 1.7 s, `llc` 0.7 to 0.8 s, the rest frontend. Even a
    perfect 4-way parallel `opt` (llvm-split before `opt`, 4 at once: 0.25 s wall) saves at
    most about 1.3 s of 6.1 (21%), under the 25% bar, and that client is below the
    units' minimum. Linked sizes of the split parts (1.50 MB) and the whole module (2.25 MB)
    differ for reasons the screen did not isolate (llvm-split promotes and drops
    differently), so the size bar was not judged.
  - A synthetic 6,000-function module (82 MB of IR, 6.6 MB of Wasm; generated by a
    script that writes `fnN(x, s)` functions chained to `fnN-1`, kept in the ablac-e6
    scratchpad, not in the tree): `opt` 24 s, `llc` 11 s serial, so `opt` is about 70% of
    the serial code generation side there. `-time-passes`: inliner 58% of `opt`,
    instcombine 14%, SROA 10%. Its chains make whole-module inlining blow up (parts' objects
    13.1 MB against 19.6 MB whole), so it can't judge partitioned `opt`'s size.
  - Dropping passes from the fast pipeline on the glimpse client: no early-cse `opt` 1.70 s,
    Wasm +4%; no instcombine 1.57 s, Wasm +8%; no inliner 0.87 s (−0.8 s, 13% of the
    build), Wasm −50% at the default inline threshold. Only the last moves the time, and
    it changes what the code generator and the debugger see.
  The 10K-function application behind the older figures was not found on this machine.
  Partitioning before `opt` loses cross-part inlining and needs that application (or one
  past ~50 MB of IR) and a size check (object within +1%) before anyone builds it.
  Remeasured 2026-11-10 (#745; master `44eac47c` stage 2, Panda Trails' client as `game/scripts/build-client.sh` builds it in
  dev mode: `ablac build .build-fast.ab -o out/builder --no-cache` in `game/src/client` over a read-only copy of
  game/src/{client,shared} with the engine and abla-ui symlinked; 3.1 MB of Wasm, a 7 MB `.debug.wasm`):
  8.8 s wall, 81.9 G user instructions, 955 MB peak (one run with `perf stat`; under `strace -f -tt` 10.8 s). By process,
  `perf record -e instructions:u`: the compiler process 84% (its own code 38.3%, the in-process libLLVM 32.9%, libc malloc
  and free 12.7%), the 9 code generation children (`exe`, libLLVM) 7.7%, `llvm-dwarfdump` 7.4%, `wasm-ld` 0.5%. By time
  (strace): one serial compiler process from 0.0 to 9.4 s (87% of the wall: the frontend, lowering, IR emission, `opt`
  and the bitcode for the units), then the 9 code generation children 9.46 to 9.82 s (0.36 s, 3%), two `wasm-ld`
  runs 0.08 s, two `llvm-dwarfdump` runs one after the other, `--debug-line` 0.19 s then `--debug-info` 0.28 s
  (0.47 s, 4.3%, for the source map), and 0.4 s more in the compiler process after them. The in-process libLLVM
  share (32.5% of the samples) is flat by symbol; a grouping of it by symbol name put the optimizer at about 9 points,
  which undercounts it (anonymous-namespace pass internals fell into "other"), so the call-graph profile below, with
  a release compiler built with `-g`, is the one to read. What would move the number: the compiler's own frontend, lowering and allocation (about 51% of
  all instructions, the work the "Where a `--fast` build's CPU goes" item is about), and, for a small, certain
  gain, running the two `llvm-dwarfdump` calls at the same time (-0.19 s, 2% of the wall) or producing the source map
  without them.
  Inclusive shares in a call-graph profile with a release compiler built with `-g` (`perf record --call-graph dwarf`;
  percentages of all samples of the build, the compiler process being 73.8% of them): `runPasses`, the in-process `opt`,
  **23.4%** (the inliner 9.6, InstCombine 5.8, SROA 3.8, EarlyCSE 2.2, SimplifyCFG 1.2), so a perfect 4-way parallel
  `opt` would take about three quarters of 23.4 / 73.8 of the serial process, roughly 2 s of 8.8 (22%): just under the
  25% bar, and the cross-part inlining that a split before `opt` loses is the inliner's 9.6%;
  `bootstrapEmitHeldWasmObject` 27.8% (that `opt` plus the unit cut: `bootstrapWriteCodegenUnits` 2.5%,
  `LLVMWriteBitcodeToFile` 2.2%, `LLVMCloneModule` 1.5%); LLVM function emission (`bootstrapLlvmEmitFunction`) 4.5%;
  `bootstrapPreSemanticPipeline` 7.6% (parse, modules); lowering (`BootstrapLowerer.lower`) 7.4%; `analyze` 5.4% and
  `bootstrapCtAnalyze` 3.7%; `bootstrapInstantiateGenericsIn` 3.5%; the source map 3.7% in the compiler after the cut below
  (the dwarfdump children are 6.3% on top). The source map is the part of a dev build's wall time that does not depend on how
  fast the frontend gets, and it is byte-for-byte reproducible work.
  Done (branch `wasm-sourcemap`, src/sourcemap.ab): the two dwarfdump runs start together and the line-table parse makes no
  substring per prefix test or field. Module, `.map` and `.debug.wasm` are byte-identical to the unchanged compiler's on
  the same sysroot (cmp, three builds each). The gain is smaller than the `--fast -g` profile suggested: by the strace
  timeline the dwarfdump phase goes from 0.451 s to 0.281 s and the tail after it from 0.29 to 0.25 s, about 0.2 s of a
  9.5 s build (2%), and user instructions fall 0.25% (71.0 G to 70.9 G): the release compiler's parse was already
  cheap, so a `--fast -g` compiler's profile overstates the source map's share.
- [ ] **A release Wasm module is optimized four times** (`opt` O1, clang's O2 pre-link,
  wasm-ld's LTO O3, wasm-opt -O3; for a large game client about 28, 27, 70 and 35 s of a
  165 s build). Dropping a pre-link stage does not pay: its work moves into the later ones.
  Measured on that client (two alternating rounds; runtime from a simulation module's
  ticks, three rounds of nine):

  | Path | Total | Client size | Runtime |
  |---|---|---|---|
  | as built (A) | 169 s | 6,423,340 B | baseline |
  | no clang O2 pre-link (B) | 167 s | +0.15% | same within noise |
  | no `opt` O1 (C) | 169 s | −1.8% | same within noise |

  C is a possible free size win; it would need a native release build's and a client's
  frame-time check before it changes anything. Measured again on 2026-10-19 (after value
  lifetimes and fewer safe points), C no longer pays for Wasm: the release client grows
  0.44% (6,167,821 → 6,194,818 B; build 107 → 102 s) and the simulation module is the
  same (−128 B, ticks equal under node). A native release server shrinks 0.55% and links
  9% faster (74 → 67 s) with the same simulation ticks, but the O1 there is where the
  universal ABI wrappers are specialized before they become internal (`ea5d004`: hot
  indirect calls keep their scalars), which a simulation doesn't exercise; it stays.
  With the LTO link in 4 partitions and wasm-opt sorting functions first (2026-10-10), the
  pre-link is the cheapest lever left in that stage. Without it, the link stage (pre-link,
  wasm-ld, wasm-opt) of the same client takes 756 G instructions instead of 925 G
  (−18%) and 73 s instead of 96 s, and the client is still 0.14% smaller than before
  partitions. It is blocked on runtime: the simulation module's fixed step is about 1.7%
  slower (best of five, two rounds: 655/659 µs against 644/646), and a HUD function grows
  1.8%. A pre-link at O1, or one limited to the functions it changes most, might recover it.
  A native server's release LTO link gains little from partitions: its time is the serial O2
  pipeline on the merged module, and code generation is 4-5 of its 36 s (ld.lld, 4
  partitions: 33 s, +4% instructions, +0.14 GB peak). It stays at one partition.
- [ ] **`llc`'s peak on a large Wasm module** (~1.9 GB for that client's 31 MB of bitcode,
  most of the build's peak): loading the module takes 0.5 GB, and the rest is machine code
  for every function held at once, because WebAssembly's code generation runs a module pass
  (`WebAssemblyMCLowerPrePass`) that needs all functions' machine code before any is freed.
  Writing no object (`-filetype=null`) still peaks at 1.93 GB, and without debug
  information at 1.84 GB, so no `llc` option cuts it. Smaller functions (the boxing item
  below) or fewer functions per `llc` (partitions, above) would.
  Remeasured 2026-11-08 on a synthetic 6,000-function dev module (82 MB of IR; peak RSS of
  the whole `ablac build`, one run each at load 30 to 40, so load-dependent): one object 1.68 GB, 8 code
  generation units 1.42 GB (−16%); the wall times (38.6 s against 50.4 s) are not comparable at that load. Units cut
  the peak a little and the child compilers each parse the module again, so the 1.9 GB of a
  single release `llc` is untouched: only fewer or smaller functions per `llc` would help.
- [ ] **Where the runtime benchmarks spend their instructions** (2026-11-08, master `e42b1b99`, release
  builds, `perf record -e cpu_core/instructions/u` pinned to one P-core, symbols named through each
  program's `abla.source` attributes). strings (2.07 G): `main` 20% (the inlined slice/indexOf loops),
  `__ablaRuntimeHostPressureCollect` 17.9%, `abla_to_string` 17.0%, `_int_malloc` 12.1%,
  `AllocateOutOfLine` 5.8%, `StringConcat4` 5.6%, memmove 4.4%. trees (12.35 G): the collector 33.4% plus
  `HostMarkPointer` 4.5%, `check` 20.9%, `make` 16.4%, `ObjectBlock` 14.9%, `abla_not_equal` 4.3%.
  dispatch (3.51 G): 99.7% in `main`, IPC 2.9, nothing to win in the runtime. json-readers (22.1 G):
  `readNumber` 15.1%, the collector 13.0%, `jsonParseValue` 7.9%, `HostMarkPointer` 7.1%, `next` 5.0%,
  `array_append` 5.0%, `appendText` 4.7%, malloc 4.6%, `abla_to_string` 3.9%. So the collector is 13 to 33% of
  three of the four (see "A collection still visits every allocation" below), and integer-to-text is 17% of
  strings. Done from it: `x == null` and `x != null` on a nullable value lowered to a boxed `null`
  constant, the generic `abla_not_equal` call (a wrapper that is not inlined), a boxed bool result and an
  `abla_as_bool` re-test, and made the `&&` join a boxed local; they are now one inline tag test
  (`value.is.null` / `value.is.not.null`, tag 1 is null) and a native `i1`. Instructions, baseline
  compiler against the change, same master: trees 12,403 M to 10,514 M (-15.23%), maps -3.03%,
  json-readers -0.33%, json-megabyte -0.12%, strings, dispatch, fib, matrix, nbody, sieve unchanged
  (+-0.00%); peak RSS within +-0.3% on all. `tools/test-null-compare.sh` pins the results (fast and
  release, and under `#`) and that the release IR has the inline test and no generic equality call.
  Left in `check`: each field read of a reference is still a boxed `abla_field_get_reference` call plus
  copies through value slots; `abla_to_string` has not been looked at.
- [ ] **trees: the field reads are not the cost any more** (2026-11-08, master `640898d5`, release build, the
  compiler of the null-compare change; ablac-e5's screen of "lower `tree.left` / `tree.right` to a typed
  load"). In the IR `check()` reads each nullable object field through `abla_field_get_reference` and boxes the
  result, but link-time inlining already collapses that: the machine code of `check` is 33 instructions, the
  two reads are two loads and two null tests (`test`/`setne`), and the rest is the boxed-argument convention
  (three stores to build each child's 24-byte argument, one call). A direct typed load would save a few
  instructions in a function that is 8.4% of the benchmark, so it cannot reach 5%; not built. Where trees'
  10,514 M instructions go (33.8 M objects, 311 a piece): the collector 86 (27.6%), `make` 82 (26.4%: the
  GC root frame push and pop, the safe-point check, and for each child a three-way tag test (null, or the
  declared class) that a child of the declared class cannot fail), the object block allocator 67 (21.7%:
  size-class free-list pop about 13, header, registry append, byte accounting and water marks the rest),
  `check` 26 (8.4%), malloc and free 22, other 27. What would move trees, in order of size: the collector's
  schedule and its visit of every allocation (ablac-39, #677); the allocator fast path (it touches seven
  globals per object); passing an object as a pointer instead of a boxed argument (per-call boxing);
  dropping the constructor's tag test when the argument's static type is the field's class (about 6
  instructions a child, 3% of trees at most).
- [ ] **The object allocator's fast path** (2026-11-08, master `3d2f2154`, release builds, instructions
  against the same compiler with only the runtime text changed; branch `alloc-fast`). Per object it was
  67 instructions (trees: 21.7%): the call into `ObjectBlock` with five callee-saved registers pushed and
  popped around the inlined allocator, the limit check, the size-class pop, three header stores, the
  registry append, an allocation count, the collector's address water marks (about 12 instructions), the
  live-byte counter, and the zeroing ladder. Done: (1) the water marks (`CollectionMinimum` / `Maximum`,
  read only by the marker's quick reject) are computed once a collection, from the page directory that
  the collection builds anyway and from the sorted large list, instead of on every allocation; (2) the
  allocation count is gone (the collections size their worklist by the registry's slots, which bound it);
  (3) an object's allocation (layout 5, a constant where it is inlined) first tries a straight-line path
  with no call: one thread (no heap lock yet), no region, a block waiting on its size's list, room in the
  registry and under the memory limit; anything else is the general allocation out of line. Trees
  10,514 M to 9,854 M instructions (-6.28%), strings -1.52%, maps -0.59%, json-readers -0.06%,
  json-megabyte +0.09%, the others unchanged; peak RSS within 1% everywhere (trees 226M both,
  json-megabyte 1045M to 1044M). Tried and dropped: the same fast attempt for every layout: trees -6.19%
  but strings +0.88% and json-readers +0.46%, because a program that allocates more between collections
  than the lists keep (the 64 MiB growth step against at most 32 MB kept) misses often, and a miss then
  pays the failed checks and a call. The live-byte and small-list counters are untouched (the collection
  trigger reads them).
  What is left of that path, measured on `alloc-fast` (2026-11-09): the guard chain is about 23
  instructions (size normalised to at least 1, the size class and the list head, a registry slot, room
  under the memory limit, no region), the pop with its header words and registry append about 13, then
  the zeroing. Tried: reading the size back from the block's header after the allocation, so that it
  needs no callee-saved register across the general path's call, a tail call for objects over 32 bytes
  and the zeroing as two to four overlapping stores instead of a ladder of compares: the prologue was
  already a single push in the release build, and trees fell by 0.44% (9,854 M to 9,810 M, 1.3
  instructions an object), everything else unchanged; dropped as not worth the dependence on the host
  header layout. The guards can only shrink by caching them in one flag that thread start, region begin
  and end and the limit setters keep in step (no thread, no region, no limit: the limit compare and the
  region test leave the path, about 8 instructions, 2.5% of trees), a stateful change whose failure is a
  region allocation or a missed memory limit; not done.
- **Per-call boxing in the lowering: two alias cuts measured, held; the rest is a no-go** (2026-11-08,
  master `04aa6c7d`). Branch `per-call-boxing` (not merged, kept for reference): a boxed `local.load` or a `parameter.load` (no default) whose value only
  feeds read-only runtime readers (string, field, array reads, `object.is`) and has no label,
  jump, branch, or same-name store between load and last use reads the local's or parameter's
  own slot instead of a copy (`bootstrapLlvmLocalLoadAliases`). `src/orc_main.ab --emit-llvm`:
  `alloca %AblaValue` 193,785 to 188,520 (-2.7%), instructions 1,213,775 to 1,187,445 (-2.2%),
  bytes 80.59 M to 79.24 M (-1.7%); `abla_i64` calls unchanged (16.3 K). Compile instructions:
  the compiler's own build -0.2%, benchmarks +0.1% to +0.3% (websocket-codec +0.7%); run instructions unchanged
  (+-0.1%). Allowing rooted locals added nothing. Tried and dropped: no slot for an unread
  `const.void`/`const.null` (one alloca fewer of 193,782).
  Why not further: of the 193 K slots, 25 K are `abla_string_static` constants (the
  copy-a-private-constant form is already dropped above: the Wasm grew), 22 K `field_get`
  results (`abla_field_get_reference`/`_string`), 9.7 K `abla_string_equal_bool` results,
  16 K `abla_i64`, and what a call receives must be a slot. Cutting them takes strings and
  object references in a non-slot form (a register pair, or a typed argument ABI for the runtime
  readers), which changes the runtime ABI: the large change this item described, not a cut.
  Held, not merged (ablac-45): the IR is smaller but nothing measurable is bought (self-build -0.2%, run
  instructions +-0.1%) and small programs compile +0.1% to +0.7% slower. The remaining boxing needs a
  runtime ABI change.
  Also tried and dropped earlier: boxing constants by copying a private constant value, and copying
  values with `memcpy`: fewer slots survived, yet the Wasm grew 0.5% to 15% (a string static holds its
  address in two 32-bit halves there, which LLVM cannot read back as one constant word). Kept slots are a
  poor proxy; measure the output.
- [ ] **Integer text allocates a block per conversion** (2026-11-08, master `51e5d0e3`; branch
  `to-string-cut`). `__ablaRuntimeToString` for an int takes a 32-byte block through the inlined allocator
  (free-list pop or malloc, registry append, byte accounting), writes the digits one divide at a time into it
  and points the string into the block: about 110 instructions a call, 17% of strings. The digit loop is not
  the cost: two digits a step with a pair table saved 0.5% of strings, the allocation is. A number below
  100 is now a window of a 200-byte text "0001...99" (a string's data pointer may point into read-only data,
  as a literal's does; a C string is a copy), with no allocation: strings -17.9% to -19.7% instructions
  (-27% to -32% cycles), json-readers -2.1%, maps -0.3% with the collector fixed (`ABLA_GC_GROWTH` ~1 TB so
  it never runs); a 1,000-entry table (3 KB) gives strings -19.2%, json-readers -3.9%, maps -2.3% the same
  way. With the default collection schedule the same changes move other benchmarks by -2 to +3.3% in
  instructions and, on json-megabyte, peak memory by -19% to +69%, in no order that follows the table size
  (table 100: maps -0.4%, json-readers +0.9..+1.1%, json-megabyte 1045M to 1737M; 256: maps +3.3%,
  json-readers -4.8%, megabyte 1767M; 1000: maps +2.4%, json-readers -5.2%, megabyte 846M; 10: maps 0.0%,
  json-readers +0.6%, megabyte 1127M). Cause: collections are scheduled by the bytes counted since the last
  one, so fewer counted allocations move every later collection and with it how much garbage is
  live at the peak (collector instructions 79 M to 141 M in maps; with the collector off the same builds
  are 2.3% cheaper). The cost of a collection scales with what it finds, so the benchmarks' totals depend
  on where the schedule lands, not on the conversion. An exact-size block through `AllocateOutOfLine`
  instead of the 32-byte scratch was worse everywhere (strings +2.1%, megabyte peak 1045M to 1701M).
  A single input size cannot judge it: the collector's schedule is a permanent sawtooth, and any shift of
  allocations flips a size's mode (json-megabyte at its default size: 1,046M to 1,723M). Judged across sizes
  (table 100, 2026-11-09, master `96f7d75b`, one compiler for both sides, alternating runs): json-megabyte at
  130k to 190k objects, 8 sizes, 3 runs each, median peak 1,102M against 1,121M (+1.7%; the mean +1.3%; some
  sizes lower, some higher by up to 30%); json-readers at 7,000 to 9,100 objects, peak 8 to 12% lower at every
  size and instructions -1.9% to +3.3% by size (median -0.1%), so its +1.3% at one size is the schedule;
  strings -17.0% instructions and -9.3% peak; fib, matrix, nbody, sieve, trees, dispatch and maps within
  +-0.02%.
- [ ] **Per-call boxing in the lowering.** 17% of the IR's instructions are
  `alloca %AblaValue` (146K in that program), with as many stores and loads around them
  and 29K `abla_i64` boxing calls. `opt`'s time is mostly the inliner, instcombine and SROA
  undoing it. Passing and returning scalars unboxed would shrink opt and llc time, the Wasm
  and run time together; it is the largest lever left, and a large change.
  Of the slots `opt` keeps in a 6.7K-function client, two thirds are passed to calls (the
  boxed argument ABI: string concatenation, field and array stores lead) and most of the
  rest were pinned by the runtime reading a value through `ablaRuntimeValueAddress`; the
  backend now addresses the slot itself there, which freed 21% of the kept slots.
  Tried and dropped: boxing constants by copying a private constant value (instcombine
  then passes the constant itself to read-only parameters) and copying values with
  `memcpy`. Fewer slots survived, yet the Wasm grew 0.5% to 15%. A string's static value
  holds its address in two 32-bit halves there, which LLVM cannot read back as one
  constant word, so checks on it stop folding, and the module initializer is never
  optimized, so its copies stay copies. Kept slots are a poor proxy; measure the output.
- [ ] **The overload probe is a second semantic analysis.** It types only the bodies that
  may come by a value of a candidate's owner type (647 of a 4,979-body client, 38 of which
  resolve something) and builds no compile-effect summary (nor, without regions, a region
  summary): about 1.2 s, against 3.2 s before. What is left is typing those bodies and
  every global. Typing candidate calls inside the main analysis instead was weighed and
  dropped: the analyzer reads other bodies syntactically (fresh values, borrow sources,
  region retention, no-escape inference), and in one pass those would see `a + b` where
  the rewritten program has `a.plus__N(b)`, with no cheap way to notice.
  Measured on the release compiler (instructions, one P-core; the probe run a second time
  and the difference taken, output identical): on `src/orc_main.ab --emit-llvm` (66.3 G)
  the probe types 52 of its bodies for 67 candidates, and the whole of it is 3.1%: the
  pre-filter (`bootstrapOverloadProbedBodies`) 2.4% and the analysis 0.7%. On
  `tests/cases/modules/overloads.ab` (0.93 G, mostly the prelude) it is 6% (filter 3%,
  analysis 2.3%). So a probe that cost nothing would not reach 3% of a compile of the
  compiler, and the pre-filter already admits only the bodies that name an owner type of a
  candidate. Tried and dropped: collecting a body's names only after a first scan finds it
  needs them (same IR): 0.36% fewer on orc_main, 1% more on overloads.ab, where most
  bodies need the second scan. The filter's cost is its per-declaration sets and the
  fixpoint over the whole program, not the bodies it admits; a per-spelling closure would
  admit fewer bodies but cannot win what the analysis (0.7%) costs.
- [ ] **A collection still visits every allocation.** It builds the page bitmaps from the
  whole registry and sweeps it all, garbage and live alike, freeing garbage one block at a
  time. Of that build's active time the marker is about 8%, free() 4% and the page release
  free() triggers (madvise) 3%. A collector whose cost followed what is live (pages with
  mark bits, or generations) would make frequent collections cheap. Tried and dropped:
  size-class free lists inside the runtime (35 G fewer instructions, no fewer cycles, and a
  2.9 GB peak from per-class fragmentation). A capped version of it was weighed and dropped too: on
  a game client's dev build the madvise of emptied nano blocks after the sweep is about 2.7%
  of samples and the page faults that follow stay low (~3.6k), so 2.7% is the most any
  retention could win, while the nano allocator already holds 450-550 MB above the live heap
  (partly used 16 KB blocks; 1.1-1.4 GB peak at ~665 MB live) that retained objects would
  only pin further. Without the nano zone (`MallocNanoZone=0`) that peak is 0.94 GB, but
  the compiler runs 17% more instructions and 15% more cycles. Sampled over a game client's dev build's front
  end, the collector is about 13% of samples, the page directory's build alone about 7%:
  each collection builds it afresh from the whole registry. Keeping it across collections
  (the sweep clears the bits of what it frees; a collection adds only what was registered
  since) would save part of that 7%, against the risk of a directory out of step with the
  heap.
  Measured again at `49e37da` with a collection trace (one line per collection): a game
  client's dev build collects 15 times and its release build 17 (two explicit), live
  before 269-651 MB, kept 13-505 MB. Over the dev build the page directory's builds take
  about 1.2 s (each walks the whole registry, garbage included, up to 7.8 M slots, and
  callocs a 512-byte bitmap per page), the sweeps about 1.3 s (up to 5.6 M `free` calls
  each; the nano allocator's madvise on emptied blocks is under them, not `8a1e627`'s
  pressure relief, which is about 6 ms) and marking and tracing 0.6 s. A larger collection
  step does not help: every garbage object is freed once whatever the step (256 → 512 MiB:
  instructions unchanged, peak +90 MB). Candidates: the directory kept across collections
  (above), and freeing a sweep's garbage in batches (Darwin's `malloc_zone_batch_free`)
  instead of one `free` each (a Darwin-only symbol: the host runtime serves Linux too).
  Since then the page directory is built from the registry alone, in one pass: an entry
  says whether its allocation is large, so the build reads no header (about 2% less wall
  time for a compiler emitting a large program; the sweep, `free` and madvise are what
  is left).
  Measured on Linux (2026-11-08, master `ea19ccb1`, a stage2 compiler with the build marked `@noinline`
  only to see it, `perf record -e instructions:u -c 20000000 --inherit` of `build --fast --no-cache
  src/orc_main.ab`, 14.6 s): `__ablaRuntimeHostCollectionPagesBuild` is 1.10% of the self-build's instructions;
  the rest of the collector is `HostMarkPointer` 2.6%, `PlatformMemoryCollect` (the sweep) 2.2%,
  `HostCollectionNearest` 0.7% and `PlatformFree` 0.5%, with libc's `free` (3.9% in all, not only the sweep's)
  below them. Keeping the directory across collections could win at most that 1.1%, under the 3% bar for the
  change and its risk of a directory out of step with the heap, so nothing changed. The 7% on the game
  client's front end is a much larger heap (up to 7.8 M registry slots per collection); the compiler's own
  build does not collect enough for it to matter.
  Per phase on trees (2026-11-09, master `0eaf983e`, release build, the collector's phases marked `@noinline` only
  to see them, `perf record -e instructions:u -c 2000000`; the collector is 29% of trees): the sweep 10.2%, the page
  directory's build 8.4%, tracing 5.6%, `HostCollectionLocate` 2.5%, `HostMarkPointer` 2.3%, libc `free` and
  `malloc` about 4%. The sweep and the build are per allocation, garbage included (30 and 24 instructions an object
  over 33.8 M objects). Keeping the registry, the lists and their counters in locals for the sweep's walk and the
  build's loop (nothing they call reads them): trees -1.04% instructions (11,742.5 M to 11,619.6 M), strings -0.5%
  (2,036.9 M to 2,026.7 M), maps -0.18%; the bar of 3% for the collector is not met. The bitmap word updated per
  entry could be held across entries of one page (3 instructions of about 24), under 0.5% and bitmaps can move on
  growth, so not tried. What would still cut it is a collector whose cost follows what is live.
  Directory kept across collections (asked for 2026-11-09), analysed and not built: in trees almost every
  allocation is registered, built into the directory once and swept once, so keeping the bits saves nothing
  and the sweep would pay to clear the bit of every garbage block (a page-table probe each, about the
  cost of the build it replaces); only a long-lived heap re-built every collection would gain.
  Done instead (branch `collector-maps`): a collection finds a candidate's allocation from the registry alone when
  the candidate is a payload's start (the word 32 bytes back is its registry slot and that slot names the header),
  and builds the page directory only when a candidate is not (strings' interior pointers, a raw-word block's
  words), under `ABLA_GC_STRESS=1` (which also checks the registry's answer against the directory's) or when
  `/proc/self/maps` is unreadable (non-Linux hosts). The registry's lookup reads the word before the candidate, a
  wild read for a garbage word in a scanned slot, so it reads only memory the process has mapped readable and
  writable (one parse of `/proc/self/maps` a collection, merged ranges, a last-range check before the binary
  search). Without the mapped-memory guard it was -6.4% on trees; a page-set guard built from the registry cost
  about 20 instructions an allocation and kept only -1.9%; the maps guard keeps -8.3%.
  The mapped ranges stay true for the whole marking: a foreground collection runs only with no other Abla
  thread active and outside a region, marking maps and unmaps nothing (the directory fallback only allocates),
  and the sweep, which frees, comes after. A process with 40,000 mappings (20,000 readable and writable ranges
  split by `mprotect`) costs 1.7 K instructions a line in a `--fast` build, so a list over 256 KiB gives up
  and builds the directory; a failed read does the same. `ABLA_GC_LOOKUP=directory|nomaps|untagged` forces each
  fallback and `memoryHeapStat(5)` / `(6)` count the collections that went each way (`tools/test-gc-lookup.sh`).
  Limits accepted (review of ablac-f3-2): the list holds only anonymous ranges (inode 0), so a file mapping read past
  its truncated end cannot fault the lookup; MTE tag mismatches and another thread's `munmap` during the marking
  (a foreign pthread from an FFI library) are not covered; the first collection issues one `openat`, which a
  seccomp profile that kills instead of answering an error would punish; the read buffer is one 260 KiB block
  freed after the marking, so its own range is never stale; after an interior pointer the directory is used for
  16 collections before the lazy lookup is tried again. The AArch64 system call numbers (56, 63, 57) are
  checked by reading only: no AArch64 run reaches the real calls (the libc-free guests answer `syscall` with
  the kernel's, and their tests pass through the lookup unchanged). The raw-word switch and the
  interior-pointer fallback are not told apart by the counters (both count a directory build).
  Release builds, instructions, vs master `98c5c7a2`: trees 11,742.5 M to 10,767.2 M (-8.3%), strings
  2,036.9 M to 1,926.6 M (-5.4%), maps 2,560.8 M to 2,500.1 M (-2.4%), same output.
  Where the collector's cycles go after the registry lookup and the locals (2026-11-09, master `85f5e3f3`, release build
  of `trees`, `perf record -e cycles:u` and `instructions:u`, the sweep marked `@noinline` only to see it):
  instructions put the sweep at about 10% of trees, but cycles put it at **30.7%** (`check` 21.4%, the object
  allocator 18.8%, the registry lookup `CollectionFind` 12.2%, `make` 8.3%, the rest of the collector under 4%).
  `perf annotate` of the sweep: 58.7% of its samples sit on the instruction after the load of a block's state word
  (`header + 24`): the sweep spends its cycles waiting for each garbage block's cache line, and the free-list push
  that follows writes the same line. The loop itself is about 17 instructions a garbage block, so cutting
  instructions cannot help; fewer touched lines could. A sketch, not built: record the mark in a side bitmap by
  registry slot, keep the size class in the registry entry, and hold freed blocks in per-class arrays of addresses
  instead of links written into the blocks, so the sweep never loads a garbage block's line; the first touch moves
  to the allocation that reuses the block, which writes the header (a store the store buffer absorbs, not a load
  that stalls). It would touch the registry's entry format, the allocator's fast path (alloc-fast), the
  free-list accounting and the collector's mark; its win is in cycles, not instructions, so it needs the quiet
  benchmark window to be judged (instructions will not move).
  Tried first, the cheap test of the same hypothesis (branch `sweep-prefetch`, an `ablaRuntimePrefetch`
  intrinsic lowered to `llvm.prefetch` for write, and the sweep asking for the state-word line of the block N
  registry entries ahead; instructions +1.0% on trees, one lookahead load and a prefetch per entry): `trees`,
  release, one pinned P-core, nine alternating rounds a hold inside a four-slot window, cycles:u medians: N=16
  4.473 G to 4.352 G (-2.7%), N=32 4.068 G to 4.014 G (-1.3%) (minimums -2.1% and -2.9%). A screen on a loaded
  machine had read -7.5% (N=8) and -13.8% (N=16) with ±30% spread between rounds of one binary: that was noise.
  Under the bar of -8% (and the padded second build was not run), so the prefetch is a no-go: the out-of-order
  window already overlaps the sweep's misses, and the sweep's 31% of cycles is not mostly waiting that a hint
  recovers. What remains open is touching fewer lines (the side-bitmap sketch above), which this does not
  support or rule out.
- [ ] **Name lookups in lowering.** Over a game server's `--emit-llvm` the method index's
  `find` was 200 of 3,552 samples, the declaration index's 148 and the name hashes 98 and
  76. Done: the method index hashes owner and name in place instead of a key string made
  per lookup, and the slot hash is FNV-1a (an xor and a multiply a byte; a word at a time
  would need the string's bytes flat, a rope's are not): about 4% of that `--emit-llvm`.
  (The runtime operation per opcode is a table, and the borrow liveness resolves successor
  blocks once.) The declaration index's `find`, counted per call site with a temporary
  counting build (2026-10-19): 1,001,428 lookups per server `--emit-llvm`, 49% repeating
  the site's previous name. The largest are runtime-operation marking (164k, 12% repeats),
  the current owner's declaration while lowering a method (66k, 100%), class and scalar
  checks (66k, 54%), field types (58k, 62%), globals (52k, 69%) and function result types
  (42k + 34k, 73%). Remembering the repeats would save about 1.5–2% of that emit (0.1 s),
  within the timing noise, so nothing changed; the one clean candidate, if lowering ever
  needs it, is caching the current owner's declaration while a method lowers. A sample of
  a compiler built without `-g` names functions
  `abla_fn_<a>_<b>`; the compiler's own `--emit-llvm` maps each to its source name
  through the function's `"abla.source"` attribute.
  Tried that candidate (2026-11-07, v0.2.49 seed, stage1 builds of master `3d918b58` with and
  without it; `lowerer.currentOwnerDeclaration` computed where each lowerer is made, used by
  `isField` and the current owner's `lowerFieldType`): the emitted IR is byte-identical on
  `src/orc_main.ab` (80,393,150 bytes), `tests/cases/modules/unsafe-boundary.ab`, `examples/websocket-echo-server.ab`
  (`tests/cases/simd/checks.ab` emits nothing in either compiler), and user instructions of `--emit-llvm` are unchanged
  within noise: 2,569.56M vs 2,568.29M (-0.05%), 2,703.18M vs 2,702.00M (-0.04%), 3,890.71M vs
  3,890.76M (0.0%), and `src/orc_main.ab` 66.08G vs 66.74G (+1.0%: run-to-run spread on that
  input is about 2%). The 66k owner lookups
  are about 0.007% of the instructions of the emit if a lookup costs about 100 (an estimate,
  not a measurement), so the owner cache is invisible; remembering every repeat (49% of 1M)
  would be about 0.07% by the same estimate, well under the 1% bar. The 4% sample share above
  was probably cache misses, which instruction counts do not see. A cache inside `find`
  itself is not possible: any write makes `find` a mutating receiver and 32 callers that
  only borrow the index fail `ownership.mutable-borrow`. Nothing changed.

- **A flattened rope's copy read inline** (2026-11-09, master `0762174d`, release builds, one P-core; not
  kept). `__ablaRuntimeStringData` sends every read of a rope through the noinline
  `__ablaRuntimeStringDataSlow`, even when the rope's flat copy exists (6.1% of json-megabyte's instructions,
  whose 15 MB document is built by concatenation). Reading the copy inline first (`__ablaRuntimeRopeFlat`, +40 and
  its fence once threads run): json-megabyte 81.10 G to 78.75 G (-2.9%), strings -0.3%, websocket-codec -0.2%,
  trees 0.0%, maps +0.1%, json-readers 0.0%, but stripped sizes grow where strings are read a lot:
  json-readers +2.8%, json-megabyte +2.2%, websocket-codec +1.4%, the rest +0.0% to +0.4% (hello and fib
  unchanged). In `__ablaRuntimeStringGetI64` alone (the byte read of a scanner's loop): json-megabyte -2.1%
  (79.39 G), json-readers 0.0%, sizes json-readers +1.8%, json-megabyte +1.4%, websocket-codec +0.9%,
  websocket-server-load +0.6%, the others 0.0%. Both exceed +0.5% on the size bar, so neither is kept. What
  would hold the gain without the size: a flat string value for the scanner (the parse entry points reading
  their `source` once into a flat string, which the rope's copy cannot give because a string value copies
  the rope pointer), or a smaller inline form.
- **JSON checked UTF-8 with the per-byte pass** (2026-11-09, master `0762174d`, release builds, instructions on one
  P-core): `jsonParse`, `jsonValidate` and `jsonDocument` ran `utf8Info` over the whole text (the per-byte
  `utf8Info` plus `utf8SequenceValid`, 12.3% and 8.3% of `json-megabyte` at 100,000 objects) before parsing. They
  now ask the runtime's validator first (`isValidUtf8`, which skips ASCII a word at a time and applies the same
  rules) and run `utf8Info` only to find the offset of invalid input. json-megabyte 81.11 G to 62.40 G
  (-23.1%), json-readers 22.20 G to 20.14 G (-9.3%); the error code and byte offset of invalid input are
  unchanged (`tests/cases/json-utf8`, passing with both the old and the new check).

- [ ] **Maps and string compares: what the batch bought and cost** (2026-11-10, release builds, instructions on one
  pinned P-core; `map-growth`, `string-equal`, `string-hash`, `bytes-equal`). The `maps` benchmark 2,422 M to 1,980 M
  (-18.3%: the live count bumped in place and a rehash with no removals keeping the entry arrays -11.5%, a string
  compared eight bytes at a time -3.6%, a string hashed eight bytes at a time -1.9%, the rest from the leaf compare);
  the compiler's own `--fast` self-build -1.4% (map-growth and string-equal), a further -2.5% (the leaf
  compare, which stops saving four registers on every call), -0.2% (the hash); `strings`, `json-readers` 0.0%,
  `json-megabyte` -1.0% (its count moves +-1% a run with where the collections land). Stripped bytes, cumulative:

  | Program | master | + map-growth | + string-equal | + string-hash | + bytes-equal |
  |---|---:|---:|---:|---:|---:|
  | maps | 25,984 | 26,560 | 26,688 | 27,520 | 27,712 (+6.65%) |
  | strings | 21,216 | 21,216 | 21,344 | 21,344 | 21,504 (+1.36%) |
  | json-megabyte | 197,160 | 197,704 | 197,832 | 198,696 | 198,888 (+0.88%) |
  | json-readers | 122,920 | 122,920 | 123,032 | 123,032 | 123,240 (+0.26%) |

  The hash body inlined at every map site is the largest step. Xtensa (xtensa-esp-unknown-elf object, the 23.1.3
  cohort): abla-embedded's `tests/package-import.ab` 144,824 B with every step (it uses neither maps nor string
  compares); a small program with a `Map<string, int>` and a string `==`: 30,904 B on master. `map-growth` split
  (each part alone on master): the in-place count bump -268 B (30,636), the rehash fast path +1,080 B (31,984,
  of which the dense-key shortcut about 140 B: the second copy of the rebuild loop and its 64-bit hash
  arithmetic is large on a 32-bit core); both together +860 B. The fast path is now hosted-only
  (`__ablaRuntimePlatformUnalignedWords()`), so Xtensa has the bump alone, 30,636 B (-268 B against master),
  and `string-equal`, `string-hash` and the `bytes-equal` split add +0 there (the word paths fold away behind the
  same predicate). Out-of-lining the hash (a noinline wrapper for the rehash) and the int finalizer
  did not shrink it (31,804 B and 32,088 B), so they were not kept. The string hash is random-like
  (`docs/measurements/map-hash-2026-11-10.md`: about 1.3 probes at the table's load, a little worse than
  FNV-1a only where keys differ in their last bytes), unseeded as FNV-1a was.

## Tried, not pursued

- **X25519/Ed25519 field on five 51-bit limbs (2026-11-19): measured in the shape that was cheap to try, no gain; the full rewrite is deferred.** The
  product alone on 51-bit limbs (25 `mulq` per multiplication, 15 per square, 128-bit sums, 2^255 = 19 on the wrapped ones) under the existing ten-limb storage
  (pairs of limbs packed on the way in, split on the way out; `ablaU128NativeMul()` on x86-64 and AArch64), bit for bit equal to the old field on the
  x25519 and ed25519 reference tests, gave X25519 121 us -> 128 us and an Ed25519 public key 145 us -> 150 us, handshakes unchanged. Why: the 32 x 32 -> 64
  product is already about three instructions, the multiplication is only about 40% of the ladder (callgrind: products 12.4% of a handshake benchmark, the ladder
  30%; the rest is the carries, add/sub, the swaps and the load/store of ten limbs), and the new product is about 320 instructions (26 `mulq`, spilling) against
  about 400. A gain needs the whole field on five 64-bit limbs (add, sub, swap, carry and weak reduction on five words, the comb table and the constants converted,
  new constant-time fixtures on four targets): estimated 1.6x on X25519 and Ed25519, about 20% of a TLS 1.3 server handshake. Not worth a rewritten constant-time
  core now; revisit if handshakes per second on small machines becomes the limit. The benchmark is `tests/cases/tls-pure/handshake-bench.ab`.

- **Hardware SHA-256 (x86 SHA-NI, ARMv8 SHA2) behind a runtime CPU check (2026-11-19): sized, not built.** It is compiler work like the CLMUL path: the intrinsic names in
  `src/simd_types.ab` and their type rules in `src/sema.ab`, the LLVM lowering in `src/backend/llvm/simd.ab` (`llvm.x86.sha256rnds2`, `sha256msg1`, `sha256msg2`;
  `llvm.aarch64.crypto.sha256h`, `sha256h2`, `sha256su0`, `sha256su1`), a `@target` feature "sha" (`+sha,+sse4.1,+ssse3` / `+sha2`), the runtime check in
  `abla/simd/target` (cpuid leaf 7 bit 29; AArch64 hwcap), a compile-time-interpreter fallback for each intrinsic (the tiers must agree), the block function in the
  stdlib for both ISAs (about 60 and 40 lines), `tools/ct/check` decoding and tainting the new instructions or refusing them, and tests of both paths (every known answer
  and a differential, the software path forced). `src/` changes mean two-stage validation. About 700-900 lines in all. Gain: SHA-256 compression is about 10% of a TLS 1.3
  server handshake before the wrapper fix (`fa1accaf`) and less after it, so 6-8% per handshake, and 5-10x on bulk SHA-256 (PBKDF2, content hashing). Decided not worth
  it for handshakes alone (ablac-74, 2026-11-19); worth reopening if bulk SHA-256 hashing becomes a cost somewhere.

- **#762 serving compile-time action results from a record: correct, but 8-9% where 15% was the bar**
  (2026-11-11, branches `action-record` / `action-serve` local, rebased copy `action-serve-m` at `f52deee5` on master `b404276a`; the
  journal itself, step (a), is on master). Design: (a) an ordered journal of every compiler-API call an evaluation
  made, with digests of arguments and answers (function handles by canonical identity plus number); (b1) a record per
  evaluation under `ABLA_ACTION_RECORDS` (code key = structural syntax digest of the call and of each body entered,
  positions excluded; the journal; the inputs read, with presence; the result), and a verdict on every build (first, hit
  agrees, miss: code / N answers / input changed, DISAGREE keeps both records, `ABLA_ACTION_RECORDS_STRICT=1` fails the
  build); (b2) `ABLA_ACTION_SERVE=1`: a sealed record answers an evaluation before it runs when the compiler binary digest, the
  grants, an order-dependent skeleton of all declarations (names, signatures, kinds: a handle means what it meant), the full
  code of every module entered, the inputs and the replayed pure queries are unchanged; only `compiler.transform` handlers
  are served (a hit re-stages the recorded modules and re-records the inputs), only evaluations that ran clean, asked their
  queries before staging, and made no effect but reading (any other effect, a staged-file read, a compile var or an
  unknown value kind makes one unservable). Records must be mode 0700/0600 or are not read or written. Correctness
  evidence: served builds are byte-identical to unserved ones (NovaKind 9c62c61b copy: unchanged rebuild, body edit, locale
  edit; small tests compare the executable and the build's diagnostics), 34 NovaKind builds with zero DISAGREE (30
  unchanged, touched-identical files, an unrelated and a relevant environment variable), the corpus (27 evaluations) and the
  edit matrix (body edit: hit; `@server` signature or a function added before: miss; locale edit: Catalog misses on
  `locales/en.json`); damaged records (cut at 11 places, one byte changed, forged version and count with a valid seal, a
  directory or record open to others, another compiler, two builds writing at once, unset vs empty) are misses. Two
  bugs found on the way: a DISAGREE on Catalog was the input list taking the build's own reads between actions (fixed:
  reset at each outermost evaluation), and an unreadable compiler image would have shared one key (now no key).
  Timing (NovaKind app.ab frontend only, `--emit-llvm` in its pinned tree, sampled instructions, 20 M per sample, release
  builds, slot 3): unserved 15,763 / 15,870 / 15,665 / 15,897 samples (mean 15.79 k); first (recording) build 16,297 and
  16,063 (+2.7%); served, unchanged: 14,450 / 14,529 / 14,393 / 14,485 (mean 14.46 k, **-8.4%**); body edit unserved 15,668 /
  15,876 against served 14,371 / 14,349 (**-9.1%**). Before the fixes below the recording build was +63% and the served one
  +51%. What cost: each handle digest asked `compilerFindFunction`, a linear scan of every declaration building a string per
  extension and method (thousands of handles x tens of thousands of declarations): an identity index built once per
  evaluation took recording from +63% to +2.7% (appends joined once and the journal trace printed only on request did
  not move it). Why it stops at 8-9%: in the plain frontend the evaluator's own symbols are about 13% of the
  instructions, so even a free replay would not reach 15%; this build replays all 80,042 recorded queries of
  `oneRemoteGenerate` on a hit, which costs about as much as asking them (the saving is the interpretation around the
  queries). The other evaluations in the frontend are not servable (`parserAt` externs, value-returning `#` sites,
  the lock write). Not measured: the switch-off path against master (instructions in noise was asked for). What would have to
  change: a hit that trusts a digest of the reflected surface instead of replaying every query (every allowed query
  would have to be shown a function of the skeleton plus annotation arguments, and `compilerBinding*` values of a module
  that is not entered are not), and a larger share of the frontend inside served evaluations (the action's own file reads,
  the JSON/parser evaluations). Nothing landed; the journal (a) stays.

- **JSON ASCII word scans without a short-string fast path** (2026-11-06/07,
  published v0.2.48/v0.2.49). Scanning JSON strings a word at a time won 66-77%
  on json-strings-4k but cost short strings: an inlined scan lost 5.7% on
  items-128 and 7.7% on roles-64; an outlined one 4.4% on items. Scalar
  prefixes (K=32, K=128) and length gates (`size > 64`, `end - begin > 32`)
  still added +0.17% to +0.27% items-128 instructions, with all three items
  throughput pairs negative (K=32 -0.82%, K=128 -0.74%). What shipped instead:
  the serialize side (128-byte prefix, then the word scan; strings-4k +16.3%)
  and the parse side (a 128-byte prefix whose head tests the common ASCII byte
  first, then the word scan; strings-4k +49.2%). Labs:
  `~/archive/ablac-json-gate-2026-11-07/`.

- **Skipping the erased float formatter's second analysis** (2026-11-07,
  master `1a9db095`): a program that erases a float to `any` and interpolates
  an `any` is analyzed once to find that out, then parsed and analyzed again
  with the formatter bridge loaded. On `json-document.ab` plus a two-line
  `"$value"` of an erased `1.5` (`--fast --no-cache`), a sampled profile
  (every 200,000 user instructions) of the compiler process puts the whole
  increase over the same program erasing an integer at about 57M
  instructions: ~18M in the compiler itself (the second pass plus lowering the
  formatter) and ~39M in LLVM compiling the formatter's code (+35,624 bytes
  of executable). Avoiding the second pass would save at most ~1.7% of that
  compile and only for such programs; programs without the pair build
  byte-identically already. Not worth the risk of loading the bridge early.
  The bridge is preloaded whenever any loaded module mentions `compiler` and
  has compile-time actions, which takes in every `abla/json` program. Counting
  only the program's own imports of `abla/compiler` and its own actions saved
  0.5% of the instructions of a JSON program without erased floats (4.12 to
  4.10 billion) but cost 36% on one with them (4.35 to 5.94 billion): its
  second compilation replays the JSON library's compile-time actions. Kept.

- **STM inline logged-access fast paths** (2026-11-05, #499, base
  `444eebde`): rejected one same-protocol prototype. Inline the stable first
  read and first logged write; keep snapshot extension, retry, direct undo and
  repeated-write handling out of line. Seven alternating baseline/candidate
  pairs per scenario on CPUs 4,8,10,14, release builds without cache, returned
  42 in all 56 runs. Disjoint cycles fell 21.65% by ratio of medians, but the
  median within-pair change was only -9.53%, below the required 10% improvement
  (individual pairs ranged from -30.88% to +19.10% under load). Instructions
  fell 14.91%. Shared and forced-logged single cycles fell 11.86% and 15.93%
  by ratio of medians (median pair: -13.04% and -19.44%). Direct single
  regressed: instructions +14.82% (680.26M to 781.06M per 800,000 blocks),
  cycles +9.84% by ratio of medians, +7.16% median pair. The stripped scenario
  binary grew from 47,120 to 47,504 bytes (+0.815%, above the 0.5% cap).
  Stop: no runtime changes retained, no second variant or clock prototype.
  Raw pairs, binaries and rejected patch remain in worktree `ablac-stm-fast`,
  `build/stm-fast-lab/{screen.json,final-summary.json,rejected-prototype.patch}`.
  These are aggregate worker cycles, not latency; correctness/stress gates
  beyond the scenario counters were not run for the rejected change.

- [ ] **Full contract-shape library loading needs a namespace design, not a
  local import fix** (2026-11-05). Eager full loads broke compile-time provider
  order; preserving ordinary order then leaked implementation helpers and
  aliases into the flat namespace. Canonically hiding shape-only libraries
  required transitive internal bindings, generated-module type names and
  intrinsic/effect classification to change as well. On isolated NovaKind,
  customer-editor-state produced 6,151 semantic errors in the direct-only
  prototype, then 171 after internal transitive qualification, while v0.2.45
  built both source snapshots cleanly. Keep the loading model stable for the
  immediate fix: validate the retained contract surface and avoid projecting
  dependency implementation functions as remote externs. Revisit full library
  bodies only with an explicit design for flat sibling visibility, aliases,
  generated code, compile-time registrations and intrinsics. Worktree
  `ablac-contract-shape-namespace` retains the rejected prototypes and controls;
  they are not approved production changes.

- **Further user-release O2 trimming** (2026-11-04, LLVM23, master827d288a):
  14 configurations were screened with the actual held-module compiler on NovaKind's
  tool, the MVC server and QR; promising ones then reached the 13 benchmarks.
  Only the two late SROAs passed the strict runtime +0.3% / size +0.5% bars:
  all 16 whole executables are byte-identical. Their removal is implemented;
  O2 work falls 0.652% / 0.457% / 0.391% on NovaKind / MVC / QR, whole-build
  instructions 0.337% / 0.199% / 0.181% in the cold screen. Keep both early SROAs.
  Other screens, with O2 deltas in the same NovaKind / MVC / QR order:

  | Removal | O2 instructions | Result |
  |---|---|---|
  | Final InstCombine | -2.37% / -2.41% / -2.68% | Sampled runtimes pass, but fib 12,696 -> 12,760 bytes (+0.5040958%, 64 bytes) misses the size bar; combining late SROAs does not cure it. |
  | Post-GVN InstCombine | -3.20% / -3.87% / -3.53% | Nbody +2.3748% instructions in three alternating pairs; real-program gates alone had passed. |
  | CGSCC EarlyCSE-MemSSA | -2.25% / -1.93% / -1.00% | QR reader +0.793%, NovaKind icon conversion +5.419% instructions. |
  | Last JumpThreading | -1.12% / -1.07% / -1.14% | QR size +0.540% exceeds the bar. |
  | MemCpyOpt | -1.48% / +1.38% / +0.67% | Removing it creates more downstream work on MVC and QR. |
  | Final SROA alone | -0.24% / -0.15% / -0.20% | Exact executables on all three; included in the combined cleanup. |
  | Late CGSCC SROA alone | -0.39% / -0.28% / -0.20% | Exact executables on all three; included in the combined cleanup. |
  | Last VectorCombine | -0.18% / -0.15% / -0.23% | Small gross saving, changed code; not promoted. |
  | AggressiveInstCombine | -0.47% / -0.54% / -0.25% | Small gross saving, changed code; not promoted. |
  | Post-inline function attributes | -0.44% / +0.39% / -0.48% | Mixed small result; not promoted. |
  | DFAJumpThreading | -0.01% / -0.02% / +0.07% | Exact executables, no useful build gain. |
  | LoopSink | +0.03% / +0.01% / +0.13% | Exact executables, no build gain. |

  Runtime coverage: the 11 standard runnable benchmarks, QR's nine cases,
  six MVC HTTP workloads (including a 16 KiB POST), and NovaKind's help and
  conversion of 35 real Android vector icons without DB/S3. Not every rejected
  candidate reached every runtime gate; no unmeasured parity is claimed.
  Known earlier GVN/indvars/SLP/first-SROA/tail-call losses were not repeated.
  External `opt` replay is only for pass CPU attribution: bitcode use-list order
  and local-name context change some decisions from the held C API. Candidates
  used the actual compiler with a scratch pass override and fresh caches.
  JSON benchmark clock/rate fields must be normalized for output comparisons;
  keep counts, booleans and errors. Shared-load wall/cycles are not a gain claim.
  Raw report: `worktrees/ablac-user-o2-screen/build/o2-lab/report.md`, with
  pipeline files, payload/input provenance, per-case counters and binaries.

- **Interface dispatch after LLVM inlining** (2026-11-04, `fbc4effa`):
  the dispatch benchmark runs 90 M calls in 3.512 G instructions. Its three
  steady paths take 40/37/40 instructions (39 on average); no calls or
  allocations remain in the hot loop. Precise-distribution sampling gives
  `Shape.area` 22.43% self / 45.95% inclusive, matching the assembly counts
  (22.22% / 46.15%). The earlier generic `instructions/upp` attribution of
  40.49% / 62.62% overrepresented branches; use this CPU's
  `inst_retired.prec_dist` for per-instruction attribution. LLVM already shares
  the tag/null checks and descriptor loads across all three `ObjectIs` tests;
  a class-key/switch-only change would not recover those costs again.
  Two candidates remain: preserve exact-constructor provenance for immutable,
  noncaptured, non-affine interface locals (`val s: Shape = Square(n)` still
  dispatches), keeping declared type/borrow/drop metadata separate; or move
  the receiver's four hot box stores into the cold slow-get/no-witness paths,
  preserving GC roots (10.25% whole-benchmark instruction upper bound).
  Concrete and `is`-refined calls already go directly to their witness; a sole
  implementer still retains its guard/fallback, even for a sealed interface.
  Park both ideas: the benchmark is genuinely polymorphic, other benchmark
  sources have no interface methods, and no server gain was established.
  Read-only probes, sampling controls and the proposal:
  `worktrees/ablac-dispatch-report/build/dispatch-lab/report.md`.

- **Remaining QR template bounds/kind checks after scalar array getters**
  (2026-11-03, `8111ac68`): extra post-inline LICM leaves `templateScore`'s
  complete executable byte-identical: no cheap check recovery. Across all
  functions it saves 2.95% reader instructions and 1.85% median cycles but
  adds 2.43% O1 build work; geometry-only saves 2.07%, chiefly arithmetic
  motion. Keep the checks and the current O1 pipeline. Raw scoped controls:
  `worktrees/ablac-test-profile/build/qr-licm-lab/report.md`.

- **Remaining native `--fast` boolean FastISel fallbacks** (2026-11-03,
  after `c7f021de`): a scratch post-fast pass widened all 386 boolean selects
  to i8 and added zeroext to 188 known i1-returning definitions and 1,989
  direct calls, without changing signatures. It removed the intended misses
  (629 to 112 body blocks; 616 argument fallbacks unchanged), but three
  alternating cold NovaKind tool builds used 20.436 to 20.300 G instructions
  (-0.67%, below the 2% bar), peak +0.02%, fast size +0.69%. No production
  legalization or ABI change retained. Raw hook, counters and replay checks:
  `worktrees/ablac-fast-nova-profile/build/fast-bool-lab/`.

- **Telling LLVM a class-typed field holds an object.** A read of a
  field whose type is a class that is neither optional nor affine was followed by
  `llvm.assume(address != 0)`, so what reads the object next could drop its null check
  (branch ct/noalias-params, 657395e). Every producer fills such fields (constructors,
  the compile-time lift, assignment), and only affine fields can be moved out. On a
  game's simulation it made no measurable difference, alone or on top of the
  field-slot alias tags (native 42/42 us a tick with mobs, WebAssembly within 1%). An
  `assume` would turn any producer missed later (extension fields with defaults,
  generics) into undefined behaviour instead of a trap, so it isn't worth carrying.

- Word-wise name hash in the compiler (`bootstrapHashNameBytes`, src/sema.ab). It builds
  each eight-byte word from eight byte loads and is about 1.5% of a self-build profile;
  one unaligned `ablaUnsafeLoadI64` would give the same hash. Not pursued (ablac-d1,
  2026-11-10): a 1.5% ceiling realises well under 1%, and it would put an unsafe
  unaligned load in the compiler's own source for that.
- What a NovaKind `--fast` build waits on, against the self-build (ablac-52, 2026-11-10,
  master c8fb910b, a release compiler built with `ABLA_DEBUG=1` for readable symbols;
  `perf record -F 499 -g` around `pinned-build app.ab --fast --no-cache` in the repro
  worktree at NovaKind 9c62c61b, two compiler processes, shares of each). Ranked by what
  the self-build's profile (collector about 4%, malloc/free 11%, name hash 1.5%) doesn't
  show:
  1. Interface conformance by scanning every declaration: `bootstrapClassInterfaces`
     11.1% / 12.4% and `bootstrapInterfaceIndexIn` 5.7% / 3.5% (with the
     `__ablaRuntimeStringBytesEqual` they feed, 2.6% / 5.2%). Each query walks all
     declarations comparing `kind` and `name` strings: callers are `bootstrapInferWhen`
     through `bootstrapTypeConformsIn` (5.6% / 3.8%), `bootstrapInterfaceImplementers`
     in lowering (3.5% / 6.8%) and `bootstrapMethodDeclarationIndex` (1.9%). Both walks are
     pure functions of the declarations, so one name -> (interface indices, class
     interfaces) table built once per declaration array would turn each query into
     a lookup. Expected share: most of 17–20% of the build in the first process and
     about 16% in the second; the first cut.
  2. `bootstrapGenericOwnershipCall` 5.5% in the first process (not in the self-build's
     top list); look at it after 1.
  3. `bootstrapRegionExpressionRetainsParameters` 1.3%.
  Common to both (not NovaKind-specific): collector `HostMarkPointer` 14% /
  `PlatformMemoryCollect` 10% in the first process (24%, against the self-build's 4%),
  libc malloc/free about 8%.
  Not done: the `--fast` NovaKind HEAD does not build offline here (its locked
  abla-s3/abla-soap revisions need `.abla/packages` prepared); this is the 9c62c61b tree.

- What the collector costs in a NovaKind `--fast` build, and who triggers it (ablac-52,
  2026-11-10, master dd199bfb sources, NovaKind repro tree 9c62c61b,
  `perf record -e instructions:u -c 8M -g`, 70,845 samples, all processes). Pressure
  collections (`__ablaRuntimeHostPressureCollect` and below) are 11.9% of the whole
  build's user instructions (14% of the compiler process alone); one explicit collect
  after the build in the driver is 2.0%. Attributing each collection's samples to the
  function that allocated when the threshold was crossed (a proxy for allocation volume,
  since the trigger point is arbitrary) spreads it across the phases, no single
  culprit: analyzer 3.5% (`recordTypedExpression` 1.3%, `bootstrapAnalyzer` 0.7%, the
  string-set adds 0.7%), lowering 3.2% (`bootstrapLowerIdentifier` 0.9%, `catchUp` 0.8%,
  `emitControl` 0.7%), compile-time evaluation 2.7% (`bootstrapEvalScalar` 0.9%,
  `evaluateBlock` 0.6%, strings 0.3%), delegated properties 1.4%, generics 0.9%. The
  instructions spent in the allocation entry itself are only 2.7% of the build. So there
  is no one allocation site to remove; the cost is the pacing: the next collection
  waits for `max(live / 2, collection growth)` more bytes, so each allocated byte pays
  for about two marked bytes of the live heap. Waiting for `live` instead would roughly halve
  the 11.9% at the price of up to 50% more heap before a collection, against a build
  whose peak is already 3.5 GB: a peak-RSS trade, not a free cut. Not changed; if the
  bar for peak is relaxed for `--fast` builds, `memorySetCollectionGrowth` from the driver
  is the experiment (no runtime change needed). Evaluator-local cuts exist but are small
  (`bootstrapEvaluateLocal` allocates an "uninitialized" value it overwrites and a
  one-element array for the escape check on every local, about one allocation pair
  per local declaration): worth doing only with a count of locals evaluated.

- Compile-effects key and membership test (ablac-52, 2026-11-10): `bootstrapDelegatedCompileEffectsIn`
  is 2.6% self in a `--fast` self-build profile; building the `name#arity` key only when
  the name is bound (not for every call expression) and returning at the first match in
  `bootstrapAffineNamesContain` gave the same binary (md5 equal) and no measurable change
  in instructions (a `--fast` self-build, three alternating pairs: 182.4 / 134.0 / 130.9 G
  before, 183.4 / 135.1 / 138.4 G after; the run-to-run spread, with cold-cache first runs,
  is larger than 3%). Not pursued: the function's cost is its walk over every expression, not
  the two strings.

- Generic ownership sites (ablac-52, 2026-11-10): `bootstrapGenericOwnershipSites` re-walks every
  declaration's expression tree for each pending instance, which is quadratic, and
  `bootstrapGenericOwnershipCall` was 5.5% of one process's cycles in a NovaKind `--fast` build
  (tree walks missing the cache). In instructions it is about 0.55% of the whole build, so a
  one-pass call-site index would be a sub-bar cut. Not pursued.

- What is left of the interface scans after the one-pass implementers (ablac-52, 2026-11-10,
  NovaKind `--fast`, instruction profile with the `iface-index` compiler): `bootstrapClassInterfaces`
  is still 3.3% of the whole build (the scan inside `bootstrapTypeConformsIn`, 3.1% of it from
  `bootstrapInferWhen`'s `is` arms, the rest from `bootstrapMethodDeclarationIndex`) and
  `bootstrapInterfaceIndexIn` 1.5%. Remembering the answer per analyzer, including the `when`
  arm check, did nothing (26,546 samples × 8M before against 26,650 after, one run in
  six an outlier at 30,119): every arm asks a different (class, interface) pair, and a new
  analyzer is built per generic instantiation and probe, so the memo starts cold. What would
  work is an index that lives with the declarations (name -> the class and extend declarations
  carrying it, built once per declaration array, as `BootstrapDeclarationNameIndex` is),
  which is the screen already parked at −1.1% before the one-pass implementers; the ceiling
  now is about 4.8% of a NovaKind build, 0 on the self-build.

- Design: a declaration-name index for the interface scans (ablac-52, 2026-11-10; no code,
  waits for the src freeze). Where it lives: `BootstrapDeclarationNameIndex` already exists
  per analyzer (`analyzer.declarationNames`, name -> the nodes of the declarations carrying it,
  in declaration order) and is used guarded by `nodeDeclarations.size == declarations.size`,
  else by a scan (sema.ab near the method-declaration lookups). The scans to replace take
  `declarations` only: `bootstrapClassInterfaces` (find the class and `extend` declarations
  named `name`), `bootstrapInterfaceIndexIn` (the first `interface` named `name`) and
  `bootstrapInterfaceAncestors` (one IndexIn per hop). Plan: give the three an optional
  `names: BootstrapDeclarationNameIndex?` (null = today's scan), pass `analyzer.declarationNames`
  when its size guard holds, so a compile-time edit that appends declarations makes the index
  stale-by-size and falls back to the scan (nothing is invalidated in place; the analyzer
  builds a new index with its declarations). Call sites: analyzer `conformsTo` (sema ~7502),
  the `when` arm check and sealed cover (~16204, 16294, 16298), Transactional classes (~16621),
  method tables (~2945, 2979, 3150, 6890), `bootstrapMethodDeclarationIndex`; the evaluator's
  (eval.ab ~8541, 10355, 10375) and lowering's (ir.ab ~3464, 3775, 5840) use their own
  declaration arrays and keep the scan until they carry an index. The first cut is the `when`
  arm check and `bootstrapMethodDeclarationIndex` (3.1% + 0.9% of a NovaKind build, the
  analyzer's own array, whose index already exists), then the rest. Expected: about 4%
  of a NovaKind `--fast` build on top of the one-pass implementers; 0 on the self-build;
  output unchanged (the lists are built in the same order). Bars as for iface-index:
  byte-identical binaries and IR, instructions by sampled alternating runs, RSS.
  The size guard only sees appends, so the index must also survive an in-place replacement
  at the same count. By reading: the places that write `declarations[i] = …` or
  `truncate(0)` and re-append are all in the staged parser (`staged_parser.ab`: a transform's
  annotation at ~283, the artifact-slice rename of `main` at ~1266, the dropped extension
  fields at ~428 and the removed declarations at ~455), they run while the
  `BootstrapParseResult` is being built, and each analyzer builds its `declarationNames` from
  the array it is handed after that; none of these names is a class, extend or interface.
  What is not proven is that no analyzer outlives an edit of its own array (a probe analyzer
  during compile-time evaluation); so the guard would also check, per node it visits, that
  `declarations[node].name == name` (a renamed or replaced slot falls back to the scan), and the
  test is a staged transform that annotates a class and one that drops an extension field
  followed by a conformance query through the index, compared with the scan's answer.
  Prototype measured (branch iface-names, local, ablac-52, 2026-11-10): the `when` arm check, the
  analyzer's `conformsTo` and the method-declaration defaults through the name index (a
  per-node name check, size guard, scan fallback): NovaKind `--fast` build, sampled
  instructions (×8M), alternating, one run per slot hold: `iface-index` 26,540 / 26,597 /
  26,700, with the index 25,843 / 25,935 (a first run after a fresh build was 29,456 each time a
  new compiler was first measured; excluded, it is a cold-cache run) = −2.7% of the whole build.
  Under the ceiling above because the evaluator's and lowering's own scans remain.
  With the evaluator's `when` `is`-test through its own index as well (branch iface-names
  d007c1b8): 26,636 / 26,594 / 26,548 samples (iface-index) against 25,851 / 25,859 (first
  run after a build, 29,386, excluded) = −2.8%, binary and NovaKind app.ab byte-identical; peak RSS
  of the build (median of three alternating) 3.63 GB against 3.81 GB, inside the +-4% spread
  of single runs but not demonstrably equal. The evaluator site adds nothing beyond the
  analyzer's. What is left in the profile is lowering's own scans (ir.ab ~3464, 3775, 5840), not
  tried; the cut stays unlanded (bar: -3% on its own, RSS not worse).
  Correction and result (ablac-52, 2026-11-10): the profile with the name-index compiler showed
  what was left of `bootstrapTypeConformsIn` under `bootstrapInferWhen` was
  `bootstrapWhenCoversSealed` (every class against a full declaration scan, per sealed `when`),
  not lowering. With that through the name index too (branch iface-names 9118db2d on iface-index):
  NovaKind `--fast` build 23,196 / 23,226 / 23,250 / 23,389 samples (x20M instructions) against
  26,569 / 26,532 / 26,640 for iface-index alone = -12.5% of the whole build (-21% against master's
  ~29.5k). Identical: `--emit-llvm` of 524 programs against a master-built compiler, the NovaKind
  app.ab binary (same md5 in 14 builds). Peak RSS of the build, 7 alternating each: median 3.640 GB
  (3.51-3.78) against 3.637 GB (3.41-3.89). Small programs, pinned to one core, 4 alternating: the
  counts are bimodal run to run (a --fast build of `empty` is 1.427 G or about 1.59 G with either
  compiler); the floors agree to 0.06% (empty 1.4270 / 1.4272, fib 1.4295 / 1.4291, maps 1.6968 /
  1.6978 G). The transform-edit test is tests/cases/interfaces/index-edits.ab. Not covered: the
  Transactional-classes scan and the generic_types / generics call sites keep the scan.
- Type text without module prefixes (ablac-52, 2026-11-10): `bootstrapSourceVisibleType` (parser.ab)
  sliced the type for every character to compare with `__abla_module_`; with the profile at 2.4%
  of the frontend process, a first-character test (`type[index] == 95`) before the slice gives the
  same strings and, on a NovaKind `--fast` build, 23,147 / 23,257 / 23,198 / 23,159 samples
  against 22,969 / 23,075 / 23,097 (first run after a build excluded) = -0.6%. Sub-bar alone; kept as
  branch slice-guard (one line) to ride along with a larger src batch. About two dozen other
  places slice a string per character to compare it (`slice(index, index + n) == literal`);
  none shows in the NovaKind profile above 0.5%.
- What is left in a NovaKind `--fast` frontend after the name index (ablac-52, 2026-11-10; the
  iface-names compiler, instructions:u at 8M with call graphs, inclusive shares of the whole
  build; the compiler process proper is about a third of it, the LLVM children the rest).
  (1) The staged-parser evaluation, `BootstrapModuleGraph.parse` 13.2% (`bootstrapApplyGeneratedModules`
  9.9%, `BootstrapEvaluator.evaluate` 7.8% of it `evaluateLocal` / `evaluateIf` ~6 each): the
  interpreter running NovaKind's subparser handlers. It is interpreted by design in every mode:
  `ABLA_COMPILE_EVAL` defaults to `interp` ("while the native tier is completed", compile-time.md),
  and the native tier runs only the sites of a slice built after type checking, while handlers
  run during parsing. `ct_bridge.ab` has the scaffolding for native handler entries
  (`ctBridgeEntrySource` writes the `subparser` entry, `ctBridgeEnterEntry` / `EntryArgument` /
  `EntryResult` carry its arguments and result) but nothing outside it calls it: routing the
  staged parser to it is a project (a slice before type checking, handler compiler-API calls
  through the bridge, a cache by handler fingerprint), not an interpreter cut.
  (2) The collector's pressure collections, 7.9% (pacing, above). (3) Generics instantiation,
  `bootstrapInstantiateGenericsIn` 4.9% and flat: allocation and collection are over half of
  it (MarkPointer 1.0, malloc 0.7, MemoryCollect 0.6), the largest compiler function under it is
  0.18%; no cut. Then the analyzer 6.5% (`infer` 5.1%) and the parser proper 3.9%.
  Instructions, not cycles (`-e instructions:u`, same tree, master c8fb910b sources): the
  frontend process (`pid` of the compiler proper) is 20.8% of the whole build's user
  instructions; the other ~79% is LLVM in the per-module child processes. Of the whole
  build, `bootstrapClassInterfaces` is 3.1%, the string compares it feeds 1.3% and
  `bootstrapInterfaceIndexIn` 0.8%: 5.2% together, about a quarter of the frontend
  process. So the cut's ceiling is about 5% of a `--fast` NovaKind build (the
  17–20% above were cycle shares of the frontend process's own samples, not of the
  build).
  Tried, neutral: remembering `conformsTo`'s answers per analyzer (key type and
  interface) on top of the one-pass `bootstrapInterfaceImplementers` took the NovaKind
  `--fast` build from 29,609 / 29,455 / 29,465 to 27,645 / 27,568 / 27,715 samples (×20M
  instructions) with the one-pass rewrite alone at the same level (27,495 / 27,545):
  no further gain, so not kept (a cache with no effect is only a place for stale answers).

- Status of the declaration-name index (ablac-52, 2026-11-10): the prototype records above
  describe branch iface-names; its final form (analyzer sites, the evaluator's is-test and sealed
  `when` coverage, -12.5% of a NovaKind `--fast` build, identical output) goes in the src batch
  after v0.2.53 with the one-pass `bootstrapInterfaceImplementers`, so "not landed" above
  means "not alone".

- Staged-parser handlers in a NovaKind `--fast` build, counted (ablac-52, 2026-11-10, NovaKind repro tree 9c62c61b, a
  counter on each handler invocation): 919 invocations of 6 handlers: `oneRemoteCallParse` 394,
  `ablaJsonParseValue` 299, `oneRemoteDecodeParse` 214, `oneRemoteParse` 10, `oneThemeParse` 1,
  `ablaJsonParseStringifiedValue` 1. The staged parse is 13.2% of the build's instructions
  (about 3,000 samples of 20 M), so at most about 3.3 M instructions per invocation in the
  interpreter, and 99% of the invocations are three handlers. `ABLA_COMPILE_EVAL=jit` changes
  nothing for them: whole-build samples 23,124 / 23,082 interp against 23,550 / 23,503 jit
  (+1.8%), and the trace lists only seven sites as interpreted ("reaches
  `compilerApplyTransform`, which takes a function"); the handlers are not sites at all, since they
  run before the slice exists. Break-even for a native handler path: one JIT generation per
  handler (3 hot ones) against about 900 x 3.3 M = 3 G interpreter instructions per build
  (13% of it); a generation (code generator + LLVM JIT of a slice with the handler's reachable
  declarations) costs of the order of 100-300 M instructions, so the native path wins if the
  handlers can be generated before parsing finishes and the slice is cached across builds by
  the handler's fingerprint (the `ct_bridge.ab` entry scaffolding exists, unused). Expected
  share: up to about 10 of the 13% of a `--fast` NovaKind build; not a rider, a project after
  the batches. Design in short: (1) slice = the handler's reachable declarations from the
  declarations parsed so far (handlers can only reach what the import graph has already parsed);
  (2) entry from `ctBridgeEntrySource(..., "subparser")`, the cursor as a bridge handle; (3) anything
  the bridge cannot take (a function argument, a capability provider written in Abla) keeps the
  handler in the interpreter, as for sites; (4) test: the same syntax out, handler by handler,
  interpreter against native, including the diagnostics; (5) cache key: the handler's declaration
  fingerprint plus the compiler version. The 3.3 M per invocation is an upper bound (the 13.2%
  also holds the generated modules and the import parse); a perf split of the handler
  frames alone would sharpen it before the project starts.
  Correction (ablac-52, 2026-11-10, same tree): the handlers are not where the interpreter's
  time goes. A counter on `BootstrapEvaluator.evaluate` steps around each handler invocation
  (919 invocations) gives 1.57 M steps in handlers out of 21.8 M evaluator steps counted up to
  the last handler (7%): `oneRemoteCallParse` 0.82 M, `oneRemoteDecodeParse` 0.42 M,
  `ablaJsonParseValue` 0.27 M, the other three 0.06 M. Extension finalizers were invoked 0 times.
  So 93% of the evaluator's work in a NovaKind `--fast` frontend is compile-time code that is
  neither a subparser handler nor a finalizer (top-level actions, `#` expressions and compile
  functions they call), and a native handler path would reach at most about 7% of the
  interpreter's 13.2% (under 1% of the build): the "up to 10 of the 13%" above is withdrawn.
  The call-graph attribution of that work to `bootstrapApplyGeneratedModules` was the sampled
  stack's nearest named frame (the evaluator is entered through inlined code there), not a
  statement about generated modules. Next measurement: which top-level action or `#` expression
  the 20 M steps belong to (a step counter per action).
- Where the compile-time evaluator's steps go in a NovaKind `--fast` build, per top-level evaluation (ablac-52,
  2026-11-10, NovaKind repro tree 9c62c61b; a local counter around the outermost `evaluate`, 958 top-level
  evaluations, 58.2 M evaluator steps): three calls are 97%: `novakindServerLock` (server.lock
  check, source offset 952) 25.8 M steps, `oneRemoteGenerate` (generated remote client, offset
  33,345) 20.2 M, and `novakindCatalog` (i18n.ab, offset 5,533) 10.6 M; the 919 handler calls
  (`ablaJsonParseValue` 3-7 K steps each, `oneThemeParse` 36 K) are 1.6 M together. In the
  `ABLA_COMPILE_EVAL=jit` trace of the same build the seven sites left interpreted include
  offset 5,533 (the catalog, "reaches `compilerApplyTransform`"); the other two heavy sites
  are not in the list, so they ran native. The two numbers fit as follows: at roughly 600-1,000
  instructions per step (13.2% of the build's ~460 G instructions over 58 M steps) the two
  native sites carried 46 M steps = 28-46 G instructions in the interpreter, and the jit
  build is 8 G instructions slower overall, so its generation (code generator and in-process
  LLVM JIT of the slice) costs about 36-54 G: as much as the interpreting it replaced. The
  lever is therefore not the interpreter nor the routing but the generation: a cache of the
  generation by fingerprint across builds (what `jit_cache.ab` does for the REPL/test
  runner?) would make the jit tier a gain of up to 28-46 G of ~460 G (6-10% of a warm
  `--fast` build) for these sites, plus the catalog if `compilerApplyTransform` is taken.
  Not measured: the generation time itself (the trace prints no times).
- Correction and the warm build (ablac-52, 2026-11-10; replaces the "generation cache" reading above): the
  `ABLA_COMPILE_EVAL=jit` trace of the NovaKind build has no `generation N:` note at all, so jit
  compiled no slice: the three heavy calls are top-level actions evaluated by the staged
  parser before type checking, not jit sites (only `novakindCatalog`, i18n.ab@5533, is a site,
  and it stays interpreted: it reaches `compilerApplyTransform`, which takes a function). The
  jit build's +1.8% is the extra analysis pass alone. A second identical build with a warm cache
  (private `ABLA_CACHE_DIR`, no `--no-cache`, same counters) takes the same 58,217,570 steps
  in the same 958 evaluations (wall 82 s cold, 71 s warm: the saving is LLVM's codegen
  and link caches): docs/compile-time.md says "an action that runs code ... disables the
  whole-program native object cache for that build. Every build then runs it again". NovaKind
  passes `--no-cache` everywhere (no recorded reason; its runner uses a private cache dir per
  compile against concurrent sweeps) and caches whole programs itself by a stamp of every input,
  so after a one-line edit each affected program pays the full 58 M steps (about 13% of the
  build's instructions, 36-61 G) again.
  Two ways out. (A) Make the three actions cacheable by journaling: key = the action's
  expression and the fingerprint of every declaration it reaches (its own and the
  functions it calls), the grants (`filesystem.read` / `environment` only, journaled
  as for builds) and the compiler's identity; value = what the action did to the
  compilation (the generated modules' sources, staged writes, `compile var` changes,
  diagnostics); revalidate the journal, replay the value on a hit. Saves up to the whole 13% of
  a `--fast` build where an edit touches none of the action's inputs; the risk is the value's
  completeness (an action's side effects on the compile globals and on later actions), tested by
  identical build output cold, warm and with a deliberately stale input, and a case with an action
  that writes (uncacheable, must still run). (B) A native parse-phase path for actions: needs
  a slice from the declarations parsed so far; generating a slice costs about what the
  interpreter does (jit's analysis alone is +1.8%, and the in-process LLJIT generation is not
  measured), so B pays only together with a cache of its own: A first. Review: ablac-e5
  (evaluator), ablac-39 (cache keys).
- Effects of the three NovaKind compile-time actions, from their sources (ablac-52, 2026-11-10; the key a result
  cache would need; abla-one at the revision NovaKind's repro tree pins, locale files under `locales/`):
  (1) `novakindServerLock` is a TRANSFORM (`#compiler.transform`, app.ab) running `oneServerLock("server.lock")`
  (abla-one lock.ab): it walks `compiler.functionsAnnotated("server")` and, for every such
  function, its name, each parameter's name and type and the result type, and through
  `compilerFindClass` / `compilerClassField*` the fields of every class they reach; reads
  `server.lock` (`Path.exists` / `readText`, `filesystem.read`), compares, and calls
  `compiler.writeFile` only when the text differs (`filesystem.write`, which the app grants, so a
  build that uses it is uncacheable by the capability rule even when nothing is written), and
  may `generateModule("one_server_lock", ...)` for a problem. Depends on: the set and the
  signatures of the `@server` functions and the field lists of the classes they reach, plus
  the file. An edit to a screen file that touches none of those invalidates nothing.
  (2) `oneRemoteGenerate` (abla-one remote.ab) walks the same `@server` functions and
  `generateModule("one_remote_<part>", code)` for each part of the generated client, plus a
  problems module; same reflection dependency (signatures and reachable classes), no file reads.
  (3) `novakindCatalog` (`val novakindTranslations = #novakindCatalog()`, domain/i18n.ab): reads
  `NOVAKIND_CATALOG_ENTRY` / `_ALSO` (environment), `locales/en.json`, `locales/pt-PT.json` and, when
  the entry is set, the source files it lists; no reflection over the program; depends on those
  inputs only. Honest key: (3) is exactly the journal the build cache already has
  (`filesystem.read` + `environment`); (1) and (2) need the key to include a digest of the
  reflected facts (the `@server` list, signatures, reachable class fields), which the action
  itself defines by the compiler API calls it makes: record each reflective query's answer in the
  journal and revalidate by replaying the queries on the new program (cheap against the action's
  25 M and 20 M steps, which are mostly string building), so an edit to one screen invalidates
  none of the three, and an edit to an `@server` signature invalidates (1) and (2) only. A catch:
  the write grant makes the whole build uncacheable, so (1) must be split into "read and compare"
  (cacheable) and "write" (only on a changed text, which is the invalidating case anyway).

- Kept closures retain their original body for later interpreted calls, but cannot yet be lifted to run time after a later compile-time transform. Preserve the original typed owner/capture layout before admitting this case; identical lambda text alone is insufficient when an enclosing binding changes type. (#803)

- #796 (fixed): kept callable compile globals across a lowering edit: `tests/cases/compile-global-graph/round-retry.ab` gave `11,12` under interp but `12,12` under jit/auto (a native closure is positional and ran the edited body). A pass that changes declarations now interprets a site that makes a closure or reaches a compile global that may hold one (`ct_jit.ab`); the retry control runs in interp, jit and auto.

### #803 kept-global graph cost (2026-11-12)

Synthetic graph: N ordinary roots each hold an array sharing a two-element
array, plus one scalar field. Timings below are total keep + restore milliseconds
per site, with initial seeding excluded. The one-root cases use the first root
(the old codec's best case), 200 sites; all-root changes use 10 sites. The batch
prototype restores/re-encodes the whole graph. The node store materializes only
reached nodes, keeps stable IDs, and writes no files for unchanged keeps.

| Roots | Site work | Old root codec | Batch prototype | Node store |
| ---: | --- | ---: | ---: | ---: |
| 128 | read one root | 0.033 | 2.1 | 0.046 |
| 512 | read one root | 0.033 | 13.8 | 0.046 |
| 2048 | read one root | 0.034 | 143.1 | 0.046 |
| 128 | change one root | 0.034 | 2.3 | 0.068 |
| 512 | change one root | 0.031 | 13.9 | 0.076 |
| 2048 | change one root | 0.033 | 142.1 | 0.083 |
| 128 | change every root | 49.7 | 2.5 | 6.3 |
| 512 | change every root | 790.0 | 17.5 | 29.3 |
| 2048 | change every root | 13130.7 | 200.3 | 122.2 |

These are local Linux measurements, not NovaKind timings. Single-root reads
stay below twice the old best-case cost and constant in unrelated roots;
whole-graph work grows linearly. There is no persistent bundle cache.

## Secrets in strings: an owner type (SecretBytes)

A string value has no owner information: a slice is a view and a concatenation beyond 64 bytes a rope, so a wipe can zero what was made
from the string or leave the rest of a bigger buffer (the audit and fixes: `cryptoOwnedCopy`/`cryptoWipeString` in abla/crypto,
tools/test-wipe-sources.sh, tests/cases/crypto-pure/wipe-views.ab). Decided not to do now: a `resource class SecretBytes` (like
`CryptoPassword`: native buffer, copy in at the boundary, wipe and free on drop, `bytes()` lends a fresh copy) for long-lived secrets
(traffic secrets, record keys, identity scalars, private keys). Estimated cost (2026-11-15): about 30 fields in TlsClient, TlsServer,
TlsRecordProtection and Tls12Keys, 12 keysched return types and the 70 `tlsWipe` sites; no public crypto API change; mechanical but wide.
It buys ownership, not erasure: every per-use copy is a string again. Erasure everywhere needs aes, chacha, hmac, hkdf, x25519 and p256
to take owners or addresses (about 40 public functions). Revisit if a wipe bug appears that the lint does not catch.

## TLS 1.2 session resumption (decided against for now, 2026-11-15)

abla/tls/pure resumes TLS 1.3 sessions (PSK with tickets). TLS 1.2 has no resumption: every 1.2 connection is a full handshake. Cost if done: the RFC 5077
ticket extension in both hellos, NewSessionTicket before ChangeCipherSpec, the abbreviated handshake (the server's Finished first), the extended master secret
bound into the session (RFC 7627 section 5.3), a TLS 1.2 ticket format and its tests: about the size of the TLS 1.3 change again. Benefit: small. Our TLS 1.2 is a
compatibility floor (ECDHE with AEAD and the extended master secret only), nearly every server that matters speaks 1.3, and a resumption would save one ECDHE and
one signature (about 5 ms for P-256 on x86-64). Revisit only if a 1.2-only peer shows up where handshake time matters (an embedded target with a slow CPU).

## HTTP/2 client: what is left (2026-11-15)

abla/http/async speaks HTTP/2 when `HttpAsyncOptions.http2` is true (abla/http/h2: HPACK, H2Client; docs/networking.md, docs/design/http2-client.md). Left open on purpose:
- `http2` is off by default for one release; after it, decide the default (release notes say so). Flip it only with tools/test-http2.sh green on the release.
- Responses stay fully buffered (`maximumResponseBytes`); a streaming body API would need a change to HttpAsyncCompletion, not only to h2.
- No server side, push, priorities (RFC 9218), `Upgrade: h2c`, or extended CONNECT (RFC 8441). HTTP/3 is a separate protocol.
- The h2o interop of the design was not run (h2o is not in the pinned nix packages of the dev shell); nghttpd, `h2load` and `openssl s_server` are.

## Known upstream LLVM miscompiles

- [x] **instcombine: `0.0 / (0.0 * v)` becomes a signed zero (LLVM 23.1.x; found by the differential fuzzer, seed 100097, 2026-11-21).** `%v = sitofp i64 %n
  to double; %m = fmul double 0.0, %v; %d = fdiv double 0.0, %m` is NaN for every finite `v`, and `opt -passes=instcombine` (also `default<O1>` and `<O2>`) of the
  pinned 23.1.3 rewrites it to `copysign(0.0, %v)` (and a following `fmul` gains `nnan ninf`): the program prints 0 in release, the compile-time jit and
  both Wasm modes, `nan` in `--fast` and the interpreter. The IR is plain IEEE: our emitter sets no fast-math flag on that path (the backend never sets one),
  and the pre-optimisation IR of the fuzz program has `fmul double 0.0, %x` / `fdiv double 0.0, %m` with none. Compiler Explorer: clang 22.1.0 and older keep
  the `fdiv` (correct), 23.1.0 has the miscompile, trunk (24.0.0git c80ecb8d) folds it to `ret double +qnan` (correct): fixed after the 23.1 branch by llvm-project PR #202482, commit bcb4e7d061ac (2026-07-18, "[InstCombine] Fix 0.0 / x -> 0 folds when the divisor may be zero", SimplifyDemandedUseFPClass; `CanIgnoreZeroByZeroNan`); 23.1.0 is not an ancestor of it. The
  4-line case is `tests/cases/llvm-miscompiles/fdiv-zero-by-zero-times-value.ll`; it is now run (see below; before #93 it would fail until LLVM was bumped to a release with the
  fix). Whether to report it upstream (or ask for a 23.1.x backport) is André's decision; the report text is in ~/agents-memory (llvm-fdiv-zero-report.md).
  Until the bump, a program that computes `0.0 / (0.0 * x)` with a non-literal `x` gets 0 instead of NaN in optimised builds; the fuzzer's seed 100097 shows it.
  Fixed in our LLVM (decision #93): `nix/llvm-instcombine-fdiv-zero.patch` backports #202482 (the fork build plus the patch, release tag
  `llvm-23.1.3-xtensa-3`); `tools/test-llvm-miscompiles.sh` runs the case on the shell's `opt`, `tests/cases/fuzz-differential/fdiv-zero-by-zero-times-value.ab` runs it in
  every mode, and the static compilers link archives of the patched build (tools/static-llvm-env.sh; AArch64: the arm64 workflow's).
- [ ] **macOS still has the instcombine fdiv miscompile (owner TBD).** The macOS compiler's in-process libLLVM and the clang of its LTO prepare step are Homebrew's
  stock 23.1.x, so `0.0 / (0.0 * v)` is still 0 in optimised macOS builds (the fuzz case `tests/cases/fuzz-differential/fdiv-zero-by-zero-times-value.ab`
  shows it; v0.2.65 lists it under known issues). Fix: a patched macOS LLVM, the fork's Mac build as in #579's companion cohort, with
  `nix/llvm-instcombine-fdiv-zero.patch` applied.
- [x] **Correctly rounded `sinh`, `cosh`, `tanh`, `asin`, `acos`, `erf`, `erfc`, `log1p`, `log2`, `log10`, `expm1` (static libc, #1045).** Done: src/static_libc/bigfloat.ab and crmath.ab (clean-room, arbitrary precision, one rounding after Ziv's check), tests/cases/libc-correct-rounding and tools/test-static-libm.sh (MPFR). What stays: a host libm that does not round correctly (older glibc, macOS) can still differ from a folded constant in the last bit; `cbrt` and the float forms (computed in double and rounded again) are not claimed correctly rounded.
