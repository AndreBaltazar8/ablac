# LLVM native backend

LLVM is the current production-quality native backend and will remain an
optional hosted accelerator. Because LLVM is implemented in C++ and needs a C
library (the static compiler links it on Abla's own), it cannot prove the final
freestanding self-host goal. The required
baseline Abla machine-code/ELF backend is planned in
[full-self-hosting.md](full-self-hosting.md).

The compiler has one production pipeline:

```text
Abla source
  -> self-hosted frontend and typed IR
  -> Abla-authored LLVM backend
  -> LLVM object emission
  -> native linker
  -> executable
```

The bootstrap form emits deterministic textual LLVM IR and invokes `llc`.
The final compiler binds LLVM 23's C API from Abla, runs the O2 pipeline, and
emits the object in-process. Both consume the same verified `BootstrapProgram`
and tagged-value ABI as the compile-time evaluator. Production
LLVM modules contain the value runtime itself: scalars, closures/cells, arrays,
objects, strings, formatting, equality, and non-recursive rope flattening are
emitted by Abla. Programs without host-capability imports also emit their own
allocator wrappers and raw-syscall panic path, link no project C symbols, and
do not initialize the host argument bridge. Programs importing filesystem,
process, network, or memory facilities conservatively select the tracked shared
allocator so compound values created on either side of the ABI can be safely
grown and reset.

## Reproducibility contract

- Target triple and data layout are explicit compiler inputs.
- Functions, globals, symbols, constants, and metadata are emitted in stable
  source/IR order.
- What the compiler names after a place in the source (a lambda's function,
  a generator's state slots, a generated module's declarations, a
  subparser's `parserSiteKey`) is named after the function, method or global
  that holds it and its offset there, never its position in the file: a line
  or an import added above a declaration leaves the IR byte-identical
  (`tools/test-stable-names.sh`). A lambda's number counts the functions
  lowered in its owner before it, not in the program, so a function added
  in another module renames no lambda (`tools/test-lambda-ordinal.sh`).
- LLVM optimization level and pipeline are versioned compiler inputs.
- Object and executable comparisons normalize platform metadata that is not
  semantically controlled; LLVM IR snapshots remain byte-identical.
- Every native fixture must agree with compile-time evaluation where both
  execution modes are defined.

## Bootstrap handoff

1. Stage 0 compiles the Abla compiler while its LLVM backend is being brought
   up.
2. The Abla compiler emits LLVM IR for ordinary fixtures and then for its own
   complete source graph.
3. LLVM emits objects and the host linker links the compiler; its Abla runtime
   is already part of the program object.
4. That compiler repeats the build and produces equivalent LLVM/object output.
5. The in-process LLVM binding replaces the `opt` and `llc` subprocesses.
6. The selected host/linker surface is expressed by Abla platform modules;
   only the operating-system and LLVM foreign ABIs remain external.

The guarded compiler launcher remains mandatory throughout this process. A
backend or optimizer defect must fail at its address-space or time limit rather
than consuming the development machine.

Fixed-size LLVM scratch storage is emitted in each function's entry block.
Emitting `alloca` inside an Abla loop is forbidden: LLVM retains that storage
until the function returns, so even a tiny call-argument array would otherwise
grow the native stack on every iteration. The native self-host gate compiles
the complete compiler twice and includes a 250,000-iteration regression under
a 64 MiB process limit.

Semantic inference and IR lowering flatten same-operator `&&` and `||` trees
before visiting their operands. This accepts parser- or subparser-generated
left/right association, preserves left-to-right short-circuit behavior and
cumulative nullable refinements, and avoids recursively entering the large
general expression frames once per operand. `tools/test-deep-logical.sh`
generates 2,048 ordered operands and verifies the exact short-circuit index.

Before emission, a conservative scalar plan proves `i64` and `bool` SSA values
from constants, typed parameters and direct calls, native declarations,
arithmetic, comparisons, and scalar locals. A local is native only when every
store agrees on one scalar type. Proven values have no `AblaValue` slot unless
an actual use crosses a dynamic, aggregate, capture, indirect-call, or other
boxed boundary. Native local allocas remain in the entry block so LLVM's O2
promotion turns straight-line and control-flow storage into SSA registers and
PHI nodes. Unsupported operations retain the boxed runtime path unchanged.

The resulting object backend is used by `ablac build`; the same module is the
input to the Abla-authored persistent ORC session used by `run` and `repl`.
The command and capability contract is defined in
`docs/toolchain.md`.

Native C calls preserve declared `i64`, `bool`, `cstring`, explicit pointer,
and `void` ABI types. Strings are adapted only for `cstring` inputs; native
`cstring` results remain rejected because their ownership cannot be inferred.
Explicit pointer values are trusted-platform opaque handles. Ordinary
functions cannot call raw pointer intrinsics; checked buffers currently enforce
bounds and closed state while affine ownership, borrowed views, and automatic
drop insertion are completed.

Trusted native dispatch includes exact void-call families for graphics ABIs:
pure `i32` arguments through six lanes and a trailing pointer after as many as
four `i32` lanes. Pure `f32` arguments and one- or two-`i32` prefixes cover up
to four float lanes; public wrappers take ordinary Abla `f64` values and the
intrinsic performs the explicit native `f32` truncation. Matching `f64`
families pass one through four double lanes without truncation. The
standard-library wrapper name, semantic allowlist, and LLVM signature
classifier must agree exactly; callers cannot select a wider or
shape-compatible approximation. Boundary tests call exported Abla functions
by their dynamic addresses and verify native-width truncation plus argument
position.

The wider OpenGL registry batch extends that same exact lowering through eleven
`i32` lanes, trailing and grouped pointers, 64-bit offset/size arguments, and
mixed integer/float state layouts. Each normalized signature retains its own
intrinsic name and LLVM function type; no variadic or width-erasing fallback is
used.

Generated native surfaces can use the closed
`ablaUnsafeCallExact_<Result>_<Argument>...` intrinsic grammar instead of
adding every new layout to a compiler allowlist. Results are one of `Void`,
`I8`, `U8`, `I16`, `U16`, `I32`, `U32`, `I64`, `U64`, `Address`, `F32`, or
`F64`; arguments
are one of `Pointer`, `I8`, `I16`, `I32`, `I64`, `F32`, or `F64`, with at most
32 arguments. The compiler validates every token, emits a non-variadic LLVM
function type, performs explicit native-width truncation, and applies the
declared result extension. This is an unsafe code-generation boundary, not a
dynamic FFI: ordinary runtime strings cannot choose a signature.

Unsafe pointer offsets lower through integer address arithmetic for every
offset, including zero. This keeps boxed `AblaValue` storage out of native
structure addressing and is covered by a zero-offset store regression.

## Code generation units

A development (`--fast`) build's module is optimized whole and then, if it is
large, generated as a fixed number of units, by child compilers at once
(`src/codegen_units.ab`). This covers the in-process emitters: a WebAssembly
development module, and a Mach-O development executable's object (an object or
library artifact is one object). Release builds stay one whole-module object
and are unchanged.

The cut is made after optimization, so inlining and every other module-wide
decision is the one a one-object build makes; only the code generator runs per
unit, and the code of each function is the same post-optimization IR.

1. The parent gives every function and global variable with local linkage a
   hidden external name, `__abla_unit.<name>`, so a unit can name what another
   defines. A private constant whose address nothing compares (`unnamed_addr`)
   is named after its contents instead (`__abla_unit.c.<hash>`), and constants
   of the same contents are merged: LLVM numbers the names it reuses
   (`abla.division.error.7`), so a constant added anywhere would rename the
   ones after it, and every function naming them would change. The parent then
   works out the plan: unit 0 holds the data (every global variable, the
   module's inline assembly, the `llvm.*` arrays), and each function goes to
   one of the other units by a hash of its source file (the last three parts of
   its debug information's path, so where the project or the standard library
   is doesn't matter; else its name). Where a function goes depends on
   nothing an edit elsewhere changes, so an edit changes only the units of the
   files it touches. A unit no function went to isn't run. It writes the
   module once as bitcode (`<object>.units.bc`) with the plan
   (`<object>.units.plan`) and frees its own copy.
2. Each child (`ablac --codegen-unit <kind> <triple> <bitcode> <plan> <index>
   <object> <cache> <salt>`) reads the module lazily: function bodies are read
   only when something needs them. It declares the functions of other units
   (their calling convention, visibility and attributes carried over), so
   their bodies are never read, and links what is left into an empty module,
   which reads its own bodies and leaves out what nothing kept names. The
   units other than 0 declare the global variables, and the WebAssembly
   exception tag is unit 0's inline assembly. An alias of something the unit
   doesn't define is replaced by a declaration of its name.
3. The parent combines the unit objects into the build's one file: a
   WebAssembly object by a relocatable link (`wasm-ld -r`, which links the
   DWARF sections too), a native object as an archive of them (`llvm-ar` with
   no times or owners; members `unit0.o`…), which the executable's link loads
   whole (`-force_load`). The build cache keeps that one file, as before.

The code generation cache: before it generates its unit, a child hashes the
unit's module, as the code generator gets it, into a key (two 64-bit hashes of
its bitcode, seeded with the target, the compiler's image and the LLVM
library's version). An object under that key in the cache
(`<cache directory>/codegen/<key>.o`) is that unit's, generated by any build of
any program, and is used as it is; else the child generates it and moves it
there. The key names the whole input of the code generator, so nothing in the
cache can be stale and nothing invalidates it: `--no-cache` leaves it on, and
`ABLA_CODEGEN_CACHE=0` turns it off. The unit's object is copied from the cache
to where the unit's object would be (`unit<n>.o`, cloned where the file system
can), so a build gives the same bytes whether it reused its units, generated
them, or ran without the cache. Past
`ABLA_CODEGEN_CACHE_MB` (2048) megabytes, a build removes the oldest objects
(by when they were written) down to three quarters of that, never its own. An
edit to one function generates its file's units again (and the data's when a
constant changed), not the rest: its line numbers are part of its code, so the
functions after it in its file change too, but no other file's.

By default a module of at least 150,000 instructions uses eight code units
plus the data unit. On x86-64 Linux, native `--fast` executables in the range
80,000–149,999 use four code units if the CPU, memory and job limits allow
at least two workers while leaving one CPU free. Otherwise they use one object.
On the same host, a balanced `run` that links native libraries can also use
four units under those resource limits. It splits after optimization when
at least 20,000 instructions remain.
These layouts have distinct cache keys. Within a layout, changing the number
of workers leaves the object bytes unchanged. `ABLA_CODEGEN_JOBS` limits
concurrency. An explicit `ABLA_CODEGEN_UNITS` or `ABLA_CODEGEN_UNITS_MINIMUM`
overrides the automatic four-unit choice. One unit disables splitting.
Units run only in the compiler's
own driver, whose image is the child; a program that embeds the toolchain
writes one object. `ABLA_CODEGEN_UNITS_TRACE=1` prints the cut on standard
error.

Units are not byte-identical to the one-object build (sections and symbols are
laid out per unit, and local names carry the `__abla_unit.` prefix in the
image's symbol table and a WebAssembly module's name section), but a units
build is reproducible: the same module gives the same bytes. The final image's
defined external symbols, imports, exports and tag section are those of the
one-object build (`tools/test-codegen-units.sh`).

Debug information on macOS: an executable's debug map names its objects, and
the debugger reads their DWARF there. For a units build it names the archive's
members (`<object>(unit3.o)`), so the archive holds the debug information, as a
one-object build's object does, and names no directory: a copy of the project
at another path builds the same archive. (A relocatable `ld -r` would not carry
the DWARF through: it writes a debug map naming the unit objects' paths.)

A child holds the module's globals and metadata and its own share of the
function bodies, not the whole module.

## Module initializer

A program's globals are initialized, in source order, by one function
(`__bootstrap_globals`) that runs before `main` (or a module's first export).
A program with large literal tables makes it large: a few hundred kilobytes
of `Item(field = …, …)` literals compiled to a WebAssembly function of
several megabytes, past what engines compile (V8 refuses a function body over
7,654,321 bytes). Two cuts bound it, both keeping the order of every store:

- An initializer of more than 131,072 IR instructions is cut at the ends of
  globals into pieces of about 8,000 (`__bootstrap_globals_0`, `_1`, …) that
  it calls in order before the rest. Its values each keep a stack slot (it is
  not optimized), so the pieces also keep its frame well inside a WebAssembly
  module's 1 MiB stack; what remains is numbered from 0 like the pieces, so
  it holds slots only for its own values.
- An array literal in a global's initializer spanning at least 256 KiB of
  source computes each element spanning at least 256 bytes (other than a
  string or number literal, which is one instruction) in a function of its
  own (`__bootstrap_globals_element_<n>`), and passes the results to the same
  array construction.

The pieces get what the initializer gets: no pressure safe point, and in
WebAssembly `optnone` and `noinline`, so LLVM doesn't join them again. A
release build's Binaryen pass inlines a function with one caller, so it joins
pieces back, but only up to its own bound on a function's size (about 400 KB),
far under the engines' limit. A program under both bounds compiles as before.

Not done yet, measured: a table of literal objects costs about 140–150 bytes of
WebAssembly per field in the initializer (one global of 100 items of a
100-field class: 1.51 MB in a `--fast` build, 1.39 MB in release, its largest
function nearly all of it). Fields left to their defaults cost the same, since
the defaults are computed per item. Two steps would shrink it:

- *(B)* Optimize the outlined element functions in release (they are `optnone`
  like the initializer, which is only worth it for one long straight-line
  body). Half a day to measure.
- *(A)* Emit an object literal whose fields are all constants as data, as an
  all-constant array literal already is (`abla.table.*`), so the initializer
  copies it instead of building it field by field. About two days; gates: the
  release and `--fast` sizes of such a table, a large client's modules equal
  or smaller, interpreter parity, and collector stress on a table-heavy
  program.

## Typed inline assembly

Target packages may declare a `trusted noescape extern:"inline-assembly"`
function whose first two parameters are literal template and LLVM-constraint
strings. Any remaining parameters and the result must be native scalar types.
The typed IR stores result type, constraints, and template as separate fields;
LLVM sees a side-effecting inline-assembly call and can still inline callers,
remove unreachable package functions, and optimize the surrounding scalar
graph. The compiler contains no opcode or register-name table.

`@naked` is the constrained top-level whole-function code-generation
annotation. A naked function's sole expression must call the same generic
inline-assembly boundary without value operands. LLVM then suppresses generated
entry/exit code and the assembly performs its own return. `@naked` neither
exports the symbol nor names an architecture; `@export` and target-owned
subparsers remain separate. This keeps the ABI escape hatch explicit while all
architecture syntax stays in importable Abla modules.

`@section("name")` is the independent, target-neutral object-section policy.
It applies to a top-level runtime function and, when that function is exported,
to its foreign ABI entry as well. A target package can therefore keep a
cache-critical or startup leaf resident in a linker-defined code section
without teaching the compiler any platform name. It does not export or retain
the function by itself, so internal functions remain eligible for inlining and
dead-code elimination.

On a Mach-O target (macOS, iOS) a section is named by segment and section, so an ELF-style name maps by one
rule: `.text.NAME` becomes `__TEXT,__NAME,regular,pure_instructions`, any other `.kind.NAME` `__DATA,__NAME`;
dots in NAME become underscores and NAME is cut to 14 characters (a Mach-O section name is 16 with its `__`).
A name that already has a comma is taken as a Mach-O specifier. ELF targets use the name as written.

The `build/ablac run` path drives LLVM ORC in-process through the typed
C ABI. It resolves the exported Abla runtime, looks up `main`, and invokes it
without AOT object emission or linking. The bootstrap compiler uses the same
Abla binding in a separate runner until the C bootstrap path is retired. The
current ORC API associates modules with resource trackers and proves
load/execute/reclaim/reload in one process. The expression REPL uses that path;
persistent declaration state and in-process network swapping are next.
