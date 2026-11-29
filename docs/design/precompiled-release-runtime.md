# Release builds re-optimize the same runtime every time: measurement and design (2026-11-28)

Question (ablac-e2, from a5's profile): how much of a small release build's time goes into optimizing and generating
code for runtime functions that are the same in every program, and is there a way to stop redoing that work while the
program's own code still gets the same runtime code inlined into it? The bar: build it if it saves more than 10% of a
release hello's CPU. The `--fast` side of the same question is [precompiled-fast-runtime.md](precompiled-fast-runtime.md),
which `--fast` builds now use (a prebuilt `runtime.o` per compiler identity, `fast-runtime-v1`).

## Measurements

Unless noted: `perf stat -e task-clock,instructions:u` of `ablac build` inside the toolchain shell, each build with
its own cache directory warmed first by building a *different* program (so the fast runtime and the other per-compiler
entries are cached, and the measured program's own output is not), two runs each, which agreed to 1-3%. A `--no-cache`
or a copied cache directory makes a `--fast` build compile its prebuilt runtime again (1.4 s instead of 0.4 s for
hello): that compares the wrong things.

| Program | `--fast` | release | release over `--fast` |
|---|---:|---:|---:|
| hello (installed 0.2.79) | 0.40 s, 1.66 G | 1.11 s, 4.70 G | +0.71 s |
| JSON parse/stringify (installed 0.2.79) | 1.51 s, 5.23 G | 3.55 s, 13.57 G | +2.04 s |
| hello (stage 2 of 132c53bcb) | 0.40 s, 1.60 G | 1.15 s, 4.72 G | +0.75 s |

Neither compiler above uses the prebuilt release collector (`release-collector-v1`, GA85): its hook is installed only
in the static compiler (`staticLldInstall`, shim version 4 or later), and both are dynamic builds. The collector moves
host.ab's cold paths out of the program's module, by its own measurement cold hello -5% and cold JSON -1% in
instructions (`runtime/abla_release_collector.h`), so on the static toolchain the saving below is a few points smaller
in absolute terms and still far above the bar. A master stage 2 repeats the table in the combined hold below.

Where a release hello's instructions go (`perf record -e instructions:u` by DSO and libLLVM symbol, stage 2 of 132c53bcb):
LLVM's IR passes 44%, the compiler itself 29%, LLVM's code generation (selection, scheduling, register allocation, MC)
16%, libc 6%. Against `--fast`, the extra is mostly LLVM: about 0.93 G more in IR passes and 0.31 G more in code
generation, 0.23 G more in the compiler.

**How much of the module is the same in every program.** The module a release build hands LLVM (`--emit-llvm`, before
optimization: 2,102 `alloca`s in hello's), compared function by function between hello and the JSON program, after
renumbering module-local constants (`@abla.division.error.14` against `.11`, the only difference in most): of hello's
374 functions and 17,353 IR instructions, **367 functions and 16,797 instructions (96.8%) are identical in the JSON
program**; the 7 that differ are `main`, `abla_llvm_call_indirect` (the program's dispatch) and five functions
specialized by what the program uses. In JSON the same shared set is 16,797 of its 38,798 instructions (43%): the rest
is the JSON, text and file modules and the program.

**What LLVM spends on the shared part.** LLVM 23's own `opt` and `llc` on those modules, instructions, with the parse of
the text IR (`opt -passes=verify`) subtracted from `opt`; `default<O2>,globaldce` is the stock pipeline (the release
pipeline drops 20 of its passes and does about 14% less, `BOOTSTRAP_HOST_RELEASE_*`). The "design" modules keep the
program's own functions, turn each shared function of at most T IR instructions into an `available_externally` copy (so
the inliner still sees it) and every other shared function into a declaration (what a prebuilt object would provide):

| Module | O2 passes | `llc -O2` | functions after O2 |
|---|---:|---:|---:|
| hello as built today | 1,156 M | 684 M | 52 |
| hello, shared copies up to T = 100 | 104 M | 37 M | 3 |
| hello, T = 40 | 29 M | 35 M | 3 |
| hello, no copies | -5 M | 32 M | 2 |
| hello, every shared function as an *optimized* copy | 373 M | 32 M | 2 |
| JSON as built today | 5,438 M | 2,693 M | |
| JSON, T = 100 | 4,296 M | 1,984 M | |

The last row is the worst case of the design: the shared functions optimized once as the object's module would be
(exported, `default<O2>`), and all 63 bodies left after that linked into the program's module as
`available_externally` copies (`llvm-link`), so the inliner can take any of them, the large single-caller ones included.
Optimized copies are cheap to optimize again: 0.41 G against today's 1.84 G (-78%). The program's own code does change
shape: today's hello `main` calls five runtime functions after inlining, the worst-case one calls the program's
initializer and one runtime function (the object's own O2 had already folded their callees in). Whether that costs run
time is the benchmarks' question.

So for hello **92% of LLVM's work** (1.84 G to 0.14 G) is the shared runtime, about 1.6 G of the build's 4.7 G
instructions (roughly 35% of a release hello, well over the 10% bar); for JSON it is 22% of LLVM's work (8.1 G to
6.3 G), about 1.8 G or 12% of its 13.6 G build. (A standalone `opt` is not the in-process pipeline, so these are the
share, not the exact saving; the in-process measurement comes with the implementation.)

## Design: a prebuilt release runtime, linked, with inlinable copies of its bodies

The `--fast` runtime object already solved most of what a runtime object has to get right (the note above: a fixed ABI for
its entry points, demand, policies in the key, identity, reproducibility, `--no-cache`): `bootstrapFastRuntimeProduce`
builds `host.ab`'s runtime as one object through a nested build, the program's `host.ab` becomes the view that declares
its exports (`bootstrapFastRuntimeApply`), and the object is cached per compiler identity in `fast-runtime-v1` or shipped
in the toolchain. The release collector (`release-collector-v1`, GA85) does the same for the collector's region in
release builds. A release runtime is the third instance:

1. **The split is by function, in the LLVM module, decided by digest.** The fast runtime's split is a curated list
   of host.ab's allocator and collector functions, cut at the source (`src/fast_runtime.ab`): it does not cover what a
   release build re-optimizes (text, arrays, the io bridges, `abla/runtime/self`), and extending a curated list to them
   is the wrong tool. The release collector cuts at the LLVM module by a predicate, but in the static compiler's C++ shim
   only. The release runtime does it through LLVM's C API (`LLVMCloneModule`, `LLVMDeleteFunction`,
   `LLVMLinkModules2`, linkage setters), so the dynamic compiler gets it too:
   - **The producer** (on first use, or seeded by the packager with `ABLA_SEED_RELEASE_RUNTIME=1`) builds a module of
     the runtime with every runtime function a root (a synthetic entry, as the fast runtime's
     `abla/runtime/__fast_runtime.ab`), records each function's **digest** (its body before optimization, module-local
     constants renumbered, as in the comparison above), exports them all (hidden), runs the release pipeline once and
     writes `runtime.o` and `inline.bc` (below) from that one module.
   - **A program** compares its module's runtime functions with the record: a function whose digest matches, and whose
     runtime callees all match too (their bodies were optimized together in the object), becomes a declaration, or an
     `available_externally` copy from `inline.bc`. Any other function stays in the program's module and is optimized
     there as today. So nothing has to be known in advance about which runtime functions a program specializes (the five
     of hello's 374 above, the dispatch, per-program tables): they fail the digest and stay.
2. **The object's identity.** Keyed like the fast runtime (compiler image, LLVM version, target, the runtime's sources)
   plus the release policy set (inline threshold, stack guard, background freeing, float demand); cached in
   `release-runtime-v1` and shipped in the toolchain beside the fast runtime's. It sits beside the release collector with
   a record of its own, not inside it (ablac-49): their keys change for different reasons (the program set against the
   runtime source), so one does not invalidate the other, and each can be turned off alone when bisecting; where both
   apply, the collector's region is not taken from the runtime object. From the fast runtime's split (ablac-49): a
   mutable runtime global both sides would define is defined in the object and declared hidden in the program
   (`bootstrapLlvmShareFastRuntimeGlobals`, `tools/test-fast-runtime-globals.sh`); everything not exported is
   internalized.
3. **The inlinable copies.** `inline.bc` holds the object's optimized bodies, from the same module in the same run, so an
   inlined copy and the linked body cannot differ. A program's build links the ones it uses into its module as
   `available_externally` definitions: the inliner sees the same optimized bodies (`EliminateAvailableExternally` drops
   the copies after inlining, so they cost no code generation), and every call not inlined goes to the object. Which
   bodies: every runtime function today's module inlines into a single caller, whatever its size, and the others up to
   a size set from the run-time benchmarks (ablac-e2); the worst case, all of them, still saves 78% of LLVM's work above.

What it keeps and what it changes:

- **The ABI at the boundary**: a digest covers the function's signature as well as its body, since the compiler picks
  some of it per program; and `bootstrapLlvmBridgeValuesByPointer` (`src/backend/llvm/runtime.ab`), which strips
  `byval` from a runtime bridge after `cgscc(function-attrs)` by what the program does with it, has to leave a function
  the object provides as the object built it (the fast runtime note's point 1).

- **Same inlined code, by construction, for what LLVM inlines today from a small callee**: the copy is the object's
  optimized body, which is what today's module inlines after its own simplification. What can differ: today a large
  *internal* runtime function with one caller in the program is inlined whole (LLVM's last-call-to-static bonus); with
  the object it is a call. So every runtime function that today's module inlines into a single caller goes into
  `inline.bc` whatever its size (or stays in the program's module), and the size threshold for the others is set from
  the run-time benchmarks, not fixed. The bar (ablac-e2): the programs' run time stays within noise, on the eight perf
  benchmarks and abla-compare's server (instructions per run and per request); faster builds do not pay for slower
  programs.
- **Code size**: an object linked with `--gc-sections` keeps only what the program reaches, as the fast runtime does.
- **Debug info and `-g`**: the object's DWARF is program-independent, as the fast runtime's is (`<abla>` unit).

Not chosen:

- **Cache the program's own optimized module per runtime function** (B of the fast note): misses for the same reason
  there (the reachable set and the bridges' ABI differ per program), and saves only code generation.
- **Prune unreachable runtime functions in release builds** (as `--fast` does since v0.2.53): a release branch did this
  in 2026-11 (hello 374 to 91 functions, 6 to 19% less CPU on small release builds) but changed inlining (`readInteger`
  54% slower). It also leaves the 91 reached runtime functions to be optimized in every build (their share of the 92%
is to measure in the hold).

## Status: built behind `ABLA_RELEASE_RUNTIME_OBJECT=1`, off by default

`src/release_runtime.ab` and `bootstrapReleaseRuntimePlan` (`src/toolchain.ab`), checked by
`tools/test-release-runtime.sh` (hello: 437 functions taken from the object, the same output and the same executable,
each runtime variable defined once). Rules found while building it, beyond the design above:

- **The producer prints a line.** With an empty `main`, LLVM infers none of the runtime's parameter and memory
  attributes that function-attrs gives a program that prints, so most digests would differ.
- **The producer's attribute pass reaches every local function.** `cgscc(function-attrs)` visits only functions
  reachable from an entry, so `bootstrapLlvmBridgeValuesByPointer` left `byval` on the bridges hello never calls, and
  their digests differed from programs that do call them. The producer adds a temporary function that stores the
  address of every local definition, runs the pass, and deletes it (stores, not a constant array: a constant stays a use
  of each function after its global is deleted).
- **Constants only read are shared**; others stay in the program (one definition per runtime variable).
- **A function called once is exported marked `alwaysinline`.** Kept local (in the program's module) it costs about a
  third of the compile saving; exported plain it loses the last-call bonus (binary-trees +5.4% instructions per run).
  Marked, the object folds it into its caller as before, and the program's `available_externally` copy drops the mark.
- **Where it applies**: release executables on x86-64 Linux with no native libraries, OpenSSL, platform runtime imports
  or collector region. The compiler's own build links LLVM, so it never takes from the object: the self-build is the
  same with the flag on and off (byte-identical stage 2, 109.8 s against 110.1 s).

Measured (stage 1 of the branch, pinned to one core, instructions; outputs identical on every arm):

| Program | Compile, off | Compile, on | Change | Stripped size, off → on | Run, off → on |
|---|---:|---:|---:|---:|---:|
| hello | 4,537–4,620M | 3,084–3,167M | −32% | 54,200 → 58,264 B | — |
| JSON | 13,310–13,357M | 12,198–12,232M | −8% | 134,392 → 146,928 B | noise (3,065–3,531M) |
| binary-trees 18 | 6,216–6,661M | 5,553–5,629M | −15% | 57,032 → 73,344 B | 15,724M → 15,750M |
| regex-redux | | | | | 556M → 556M, 48 ms both |

The bench suite (`tools/bench-languages/run`, five samples, on a loaded machine) has run time within noise on
binary-trees, fannkuch, n-body, spectral-norm, mandelbrot, fasta and JSON (wall /C 2.064 → 2.066, 1.318 → 1.319,
1.142 → 1.138, 1.027 → 1.027, 1.003 → 0.997, 1.289 → 1.251, 1.125 → 1.105). Its cold builds clear the cache before
every compile, so with the flag on each one also pays the producer (about twice the compile time): the saving is for
builds after the first per compiler and cache, or a toolchain that ships the object. Size grows mostly by one function
of about 9 KB present twice (the program's copy and the object's).

Left: default on in a commit of its own (with the server's per-request instructions, and the producer's cost on a cold
cache weighed or the object shipped in the toolchain), then the size duplicates.
