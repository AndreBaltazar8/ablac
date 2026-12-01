# A built-in `by lazy` (#199)

Status: decided (#200: every A) and being built in slices (#1324): top-level values (slice 1), threads (slice 2) and
class fields (slice 3) are built; converting the first users is next. André, on #199: keep `request.headers` eager,
and design a built-in `by lazy` anyway.
Where the build differs from or adds to the text below, it says "As built".

Background: the #172 prototype (branch lazy-64, docs/design/lazy-properties.md there) showed today's `by` can't
express a cached value. A getter that fills a cache mutates its delegate, so every reader that borrows the object is
`ownership.mutable-borrow`; the prototype needed three compiler exemptions, and one of them hid a real hole (a first
read inside a region stored region memory in an object that outlives it).

## Where it would be used

A survey of the standard library, the compiler and the sibling repos found 77 hand-written lazy initialisations:

| where | sites | what |
|---|--:|---|
| standard library | 11 | the HPACK Huffman tree, the system trust store (abla/tls/pure, behind a TVar), JSON's key index, the `openat` probe, a few tables and runtime free lists |
| compiler (src) | 25 | the standard-library index (walks the stdlib directory; most builds never need it), the ORC session, 12 environment-variable flags (`-1` sentinels), named-argument probes |
| abla-pdf | 28 | AES and SHA tables built at every start, used only by encrypted PDFs |
| abla-grad | 6 | kernel specs, the tokenizer's inverse alphabet, kernel sources |
| abla-web, abla-graphics, abla-postgres, abla-redis, abla-mvc, abla-one, abla-cli, abla-testrunner | 0 | |

71 of the 77 are **module globals**; 6 are class fields. 50 hold heap values. So `by lazy` is mostly a top-level
feature, and a lazy top-level `val` is new in one way that matters: today a thread may reach a global only if no other
thread can change it (a scalar, a string, a function, a handle), and a lazy one is written once, possibly by whichever
thread reads it first. One site, the trust store cache, is already shared between threads and deliberately does not
keep an empty result: the design should say whether `by lazy` can express "don't cache this".

## The proposal, with the questions

```abla fragment
val standardIndex: Map<string, array<string>> by lazy { bootstrapWalkStandardLibrary() }

class HttpRequest(val method: string, ...) {
    val cookies: array<HttpCookie> by lazy { httpParseCookies(this.header("Cookie")) }
}
```

`by lazy { body }`: the body runs at the first read and its value is kept; every later read returns it. The type is the
annotation, or the body's. Reads look like any `val`.

### Q1. Where is it allowed?

- **A (recommended):** top-level `val` and class `val`. Locals are left out (a local is already evaluated where it is
  written; deferring it saves nothing the code can't by moving it).
- B: also locals and `compile val`.
- C: top-level only (most of the survey), class fields later.

As built (slice 3, ablac-e2: within #200, and nothing wider): a class body accepts `val name: T by lazy { body }`
only (the type written; not `var`, not another `by`, not in a generic class yet: its `by` would need the class's type
arguments). The parser makes it a trailing delegated property `val name: T by lazyField<T>()` (abla/lazy's
AblaLazyField: state and value, no body), the body a method `__ablaLazyBody_<name>` (it reads `this` naturally), and a
reader `{ if (^name.begin()) ^name.finish(__ablaLazyBody_<name>()); ^name.kept() }` that delegated_properties.ab
turns every read into. No closure over `this`: in a resource class that would move the object. abla/lazy's classes are
left out of the mutable-receiver and region-call summaries (their write-once is the point), so a read through a
borrowed parameter or inside a region is a plain read. Sealed as X9 sealed AblaLazy (ablac-f0): AblaLazyField's
constructor is trusted-only and its fields trusted, lazyField (the parser's call) is a trusted maker of its own arrays,
and begin and finish are trusted-only extensions the trusted reader alone calls, so no program can make one with an
outer array or keep a region's value in one (tests/cases/region-stores/lazy-field-*). language.md and
docs/migrating-to-v0.2.81.md say "class bodies may now declare lazy vals".

### Q2. What may the body read?

- **A (recommended):** in a class, `this` and every field, since it runs after construction (unlike today's `by`
  initialiser, which may not read `this`: E_DELEGATE_INITIALIZER_SCOPE). Reading itself, directly or through a call, is
  a panic at run time ("lazy value read while it is being computed"), not an endless loop.
- B: only the constructor's parameters, as today's `by`. Simpler to check, but most class uses read other fields.

### Q3. Regions (the hole the prototype found)

The first read can happen inside a `region { }` (the event server renders responses in one) while the object, or the
global, lives outside it. Whatever the body allocates must not be region memory.

- **A (recommended):** the body runs on the ordinary heap: the compiler suspends the region's allocator for the first
  read's body (a thread-local switch, as `memoryPromoteString` does for one value) and restores it after. Reads in a
  region then just work, and the value outlives the region. Cost: two stores on the first read only.
- B: a first read inside a region is refused statically (`region.lazy-first-read`) unless the object was made in the
  same region. Sound, but most reads are not provably "not the first", so in practice every lazy read in a region would
  be refused.
- C: a first read inside a region panics at run time. Simple, and a program finds out only when that path runs.

### Q4. Threads

A lazy top-level `val` (and a lazy field of an object inside `Shared` or `Mutex`) can be read first by two threads at
once.

- **A (recommended): run once.** A per-value state word: the first reader takes it with a compare-and-swap, runs the
  body, publishes the value with release ordering and wakes waiters; other first readers wait (a futex, as the runtime's
  mutexes do). The body runs exactly once, so side effects in it (a file read, a log line) happen once. A body that
  reads the same lazy value from another thread it waits on deadlocks; the same-thread case is Q2's panic. Cost: one
  acquire load per read after the first (a plain load on x86-64 and a `ldar` on AArch64).
- B: race and publish. Both run the body, a compare-and-swap keeps the first result, the loser's is dropped. No
  waiting, no deadlock, but the body may run twice, so a body with effects is wrong under it.
- C: refuse lazy values a thread can reach (`thread.lazy-global`, and lazy fields in a type put in `Shared`). Simplest,
  but it rules out the trust store, the one shared site the survey found.

As built (slice 2): the state is one word in an array AblaLazy holds (abla/lazy), worked by abla/runtime/memory's
__ablaRuntimeOnce*: 0, 2, or the claiming thread's token + 1 (a thread-local address), so the same-thread read is still
Q2's panic. The lock and condition are one pair for the whole runtime, made at the first contended claim, and the body
runs outside them, so a body may read other lazy values. One thread running: no lock at all. A lazy global passes
thread.shared-global when its value type is one a plain `val` may have there (a scalar, a string, a function, a
Shared, Mutex, Weak or TVar); its body's reach is checked as the thread's code. On a host whose runtime lock is
pthread's, a waiting reader waits in pthread_cond_wait, as a waiting transaction (`retry`) does.

"Don't cache this result" (the trust store's empty case): **A (recommended)** leave it out: such a value is a function
with a cache, written by hand as today. B: a body may `return` a marker meaning "not yet" (`lazyRetry()`), and the next
read runs it again.

### Q5. Freeze

`memoryFreeze` (docs/design/frozen-heap.md, designed, not built) copies an object graph into read-only pages. A lazy
value not computed yet can't be written there later.

- **A (recommended):** freezing forces every lazy value in the graph first (the copy runs its bodies), so a frozen
  object's lazy values are plain fields.
- B: a frozen object's uncomputed lazy value is computed on every read and never kept. No surprise work at freeze time,
  but each read pays the body.
- C: freezing a graph with an uncomputed lazy value is refused (a panic naming the class).

### Q6. Extension fields

An extension field can't be delegated today (`field.extension-delegate`), and its storage is looked up by name (slow on
hot paths).

- **A (recommended):** stays refused (`field.extension-lazy`). A lazy value belongs in the class or at top level.
- B: allowed, with the by-name lookup's cost on every read.

### Q7. Copies, equality and reflection

As built: `copy(...)` gives the copy a new AblaLazyField (the `by`, as a construction fills it in), and naming a lazy
property in it is E_AUTO_COPY. `compiler.fieldIsLazy` is a `compile fun` over fieldDelegateType (no new compiler
extern). An extension field stays refused by today's `field.extension-delegate` (no new code).


- `copy(...)` (copy with selected fields replaced): **A (recommended)** the copy starts with its lazy values not
  computed, since a replaced field may change them; B the copy shares the computed ones (wrong when a field they read
  was replaced).
- Equality and hashing of data classes don't read lazy values (they aren't constructor fields).
- `compiler.fieldsOf(type)` lists them; `compiler.fieldIsLazy(type, name)` tells them apart.
- `^name` (the delegate) is not exposed: there is no delegate object.

### Q8. A body that panics

- **A (recommended):** the panic ends the program as any panic does; under Q4 A nothing is left half-published (the
  state word goes back to "not computed" only if the panic is contained at compile time, where `#` code reports it).
- B: the value is marked failed and every later read panics with the first message.

### Compile time

The same rules under `#`, in `compile fun` and the JIT tier. A lazy top-level `val` read at compile time is computed at
compile time, in the compile-time heap, and is not carried into the program (the program computes its own at its first
read), so a lazy global never turns a compile-time value into a run-time one by accident.

## Cost

Storage: the value's slot plus one state word (none at all for a top-level value on a single-threaded target, where the
slot's emptiness is the state). A read after the first: a load of the state word (acquire), a compare and a branch, then
a load of the value, all inlined; the first read is a call. That is what the hand-written sentinel pattern costs today,
without the `-1`/empty-array conventions. The #172 numbers don't apply here: they measured the cost of keeping a request
head for later, not of the lazy machinery.

As built (#1324): the state word and the slot are fields of the AblaLazy holder, and the compiler reads fields of a
class object through the runtime's field access (about 20 instructions each), so a read through `getValue` costs about 50
instructions (measured, release: 52 for a read in a loop, against 12 for an eager value). A top-level `val name: T by lazy
{ body }` whose written type is a string, an array or a class that is not a resource therefore has a cache global of its
own, `__abla_lazy_cache_name`, a `var T?` that is null until a read has kept the value (ir.ab: bootstrapAddLazyCaches
adds it after the value's declaration, before lowering, so analysis, `#` evaluation and the editor never see it;
bootstrapLowerLazyRead reads it). A read is a load of the cache and a test of its tag, about 30 instructions in a loop;
a read that finds it null calls `getValue` (whose first computation is out of line, `lazyFirstValue`) and stores the value
it returns. Every thread that finds it null stores the same kept value, so the cache needs no lock of its own, and a
thread that sees the pointer sees the object, which was published before (an address dependency orders the loads, as it
does for the old hand-written caches). The value is computed outside any region, so what the cache holds outlives one. Not
cached, and still read through `getValue`: a value of a number, nullable, function or resource type, a lazy value without
a written type, a `var`, and a class property. A bare check and load (a few instructions) needs an acquire load of a
flag on a global in the backend and a typed value global; that is not built.

## What it would replace first

The standard-library index in sema.ab (a flag and a Map), the 12 environment-variable flags in src, `hpackTreeCache`,
the abla-pdf crypto tables (nine tables built at every start), and `ctNativeOrcSessions` (an array used as "maybe").

## Not proposed

A general user-defined delegate with interior mutability (letting any `getValue` fill itself through a shared borrow):
the write-once rule is what makes `lazy` sound, and every user delegate would need the same region, thread and freeze
rules.
