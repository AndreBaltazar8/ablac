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

## Design: a prebuilt release runtime, linked, with inlinable copies of its small functions

The `--fast` runtime object already solved most of what a runtime object has to get right (the note above: a fixed ABI for
its entry points, demand, policies in the key, identity, reproducibility, `--no-cache`): `bootstrapFastRuntimeProduce`
builds `host.ab`'s runtime as one object through a nested build, the program's `host.ab` becomes the view that declares
its exports (`bootstrapFastRuntimeApply`), and the object is cached per compiler identity in `fast-runtime-v1` or shipped
in the toolchain. The release collector (`release-collector-v1`, GA85) does the same for the collector's region in
release builds. A release runtime is the third instance:

1. **The object.** The same split as the fast runtime, produced with the release profile (`inprocess-o2`, the release
   pipeline and code generation), keyed like the fast runtime with the release policy set (inline threshold, stack
   guard, background freeing, float demand) added, cached in `release-runtime-v1` and seeded by the packager
   (`ABLA_SEED_RELEASE_RUNTIME=1`, beside the fast runtime's in `tools/package-linux-*.sh`). It sits beside the release
   collector with a record of its own, not inside it (ablac-49): their keys change for different reasons (the program set
   against the runtime source), so one does not invalidate the other, and each can be turned off alone when bisecting;
   the collector's region is left out of the runtime object's split where both apply. From the fast runtime's split
   (ablac-49): a mutable runtime global both sides would define is published and declared hidden on the program's side
   (`bootstrapLlvmShareFastRuntimeGlobals`, `tools/test-fast-runtime-globals.sh`); everything not exported is
   internalized; the key includes the runtime source and the tools' identity.
2. **The inlinable copies.** When the object is built, the functions LLVM's inliner would take into a caller (after the
   object's own O2: small, or marked `alwaysinline`, such as the allocation fast path and the array and string accessors)
   are also written as optimized bitcode (`inline.bc`, beside `runtime.o`), from the same module in the same run as the
   object, so an inlined copy and the linked body cannot differ. A program's build links `inline.bc` into its
   module as `available_externally` definitions of the object's exports: the inliner sees the same optimized bodies
   (`EliminateAvailableExternally` drops the copies after inlining, so they cost no code generation), and every call not
   inlined goes to the object. The copies are already optimized, so their own passes are cheap (the T = 40 and T = 100
   rows above).
3. **What stays in the program's module.** Its own functions, the dispatch (`abla_llvm_call_indirect`), and any runtime
   function whose body depends on the program (the five specialized ones above): the split is by the fast runtime's rule,
   which already keeps per-program tables and bridges out of the object.

What it keeps and what it changes:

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

## Next

1. One combined hold (slot 4): a master stage 2, then the table above (hello and JSON,
   release and `--fast`) and the `opt`/`llc` split on its modules, so the bar is checked against what v0.2.80 ships.
2. If it still clears 10% of a release hello: build the object and `inline.bc` behind `ABLA_RELEASE_RUNTIME_OBJECT` (off, then on), check
   the eight benchmarks, the server, the reproducibility of the executable with and without the cache, and the suite.
