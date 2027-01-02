# Scoped allocation regions

`region { ... }` runs a block whose allocations are all freed at once when
the block ends: no garbage collection, no per-object work. It suits work that
builds a lot of temporary data and keeps only a small answer, such as parsing
one request, compiling one expression or analysing one file. The compiler
checks that nothing allocated in the region is still reachable when the
memory is reused.

A region's result must be a scalar (`int`, `bool`, `f64`, ...), because
anything allocated inside it is about to be freed:

```abla error
fun main {
    val text = region {
        "a" + "b"
    }
}
// error: region.result:string
```

Nor can the block store a region-allocated value anywhere that outlives it:

```abla error
class Item(val name: string)

fun main {
    var saved = Item("outer")
    val n = region {
        saved = Item("inner")
        0
    }
}
// error: region.escape:assignment.saved
```

Strings built inside the region count too, including the result of `+` and
of a `when` branch:

```abla error
fun main {
    var saved = ""
    val n = region {
        val name = "a"
        saved = name + "b"
        0
    }
}
// error: region.escape:assignment.saved
```

To keep a text, copy it out with `memoryPromoteString` and store the copy, or make it the region's result. The copy belongs to
the memory around the region: in a region inside another it is still freed when the outer one ends, unless it is copied out
there too.

```abla
import "abla/io"
import "abla/memory"

fun main {
    var kept = ""
    val size = region {
        val text = "a" + "b"
        kept = memoryPromoteString(text)
        text.size
    }
    println("$kept $size")
}
```

A map keeps what it is given, so `set` is a store like an append: a key or a value built in the region cannot go into
a map outside it.

```abla error
fun main {
    val names: Map<string, string> = Map()
    val n = region {
        names.set("first", "a" + "b")
        0
    }
}
// error: region.escape:map.set
```

```abla error
fun main {
    val counts: Map<string, int> = Map()
    val n = region {
        counts.set("k" + "1", 1)
        0
    }
}
// error: region.escape:map.set.key
```

A `TVar` outside the region is the same: its `setValue` keeps the value.

The same holds for what a function or an extension keeps in its receiver: `buffer.appendChunk(text)` on a `ByteBuffer`
outside the region keeps `text` itself (a chunk of 256 bytes or more is kept by reference), and an extension that stores
its argument in `this` is a retaining call like a method. The check is conservative, as an append's is: a string literal
(not region memory, but not told apart from a built one) stored into a map or an array outside the region is refused too,
and so is any `ByteBuffer` append on an outer buffer. Build the value outside the region, or keep the container inside it.
`tools/test-region-stores.sh` lists one program per kind of store.

A helper called from a region can write a scalar literal or a value from a
known module place into module storage. This check covers direct field writes,
built-in index stores, array `append` and map `set`. For a map, both the key
and value must qualify.

**Trust rule for the standard library.** The extension check is not applied to calls made from the standard library's own
modules. `abla/http/event` keeps connection state in the server object from inside a `region`, and that is safe only
because it promotes what it stores (`memoryPromoteString`) before the store; the compiler does not
verify this. The rule is: a standard library extension that stores into its receiver while a caller's region may be open
must promote the value first. Known gap: nothing checks it (a lint that finds a store into `this` of a value that did not
come from a promote call, in a function a region can reach, is not written).

```abla error
import "abla/stm"

fun main {
    val shared = TVar("x")
    val n = region {
        atomic { shared.setValue("a" + "b") }
        0
    }
}
// error: region.escape:setValue
```

A `Mutex`, a `task` and a `thread` made inside the region are region objects as
well: the handle lives in the region's memory, so it can't be stored in a
variable that outlives the region either (`thread` and `task` handles are
awaited inside the block):

```abla error
resource class Item(var name: string)

fun main {
    var saved = Mutex(Item("outer"))
    val n = region {
        saved = Mutex(Item("in" + "ner"))
        0
    }
}
// error: region.escape:assignment.saved
```

A function the region calls is held to the same rules: one that stores what
it is given, or builds, in a module value cannot be called inside a region,
however deep the call:

```abla error
var names: array<string> = []

fun remember(name: string): int {
    names.append(name)
    names.size
}

fun rememberFile(index: int): int = remember("file$index")

fun main {
    val n = region {
        rememberFile(1)
    }
}
// error: region.call-retention:rememberFile
```

A method call is held to the method it calls: when the receiver's type is a
class (or has an extension of that name), only that class's method counts, so
`counter.dispatch(x)` stays callable in a region even if an unrelated
`Keeper.dispatch` stores its argument. A call on an interface value may reach
any implementation, so it is refused when any method of that name may retain.

The rest of this page gives the complete rules.

## Why a checked form

The runtime can reclaim a whole allocation generation in constant time, but
a raw numeric checkpoint is not a safe lifetime model:
`memoryReset(checkpoint)` can invalidate an array, object, string or closure
while an ordinary binding still refers to it. The raw primitive therefore
remains an internal mechanism, trusted-only (`memoryCheckpoint` and `memoryReset` are refused outside trusted code,
`native.trust`), and source code uses the checked lexical form.

## Surface

The source form is an expression-oriented lexical region:

```abla
import "abla/io"

class Document(val words: array<string>)

fun parseDocument(source: string): Document {
    val words: array<string> = []
    var start = 0
    var index = 0
    while (index <= source.size) {
        if (index == source.size || source[index] == 32) {
            if (index > start) words.append(source.slice(start, index))
            start = index + 1
        }
        index += 1
    }
    Document(words)
}

fun countWords(document: Document): int = document.words.size

fun main {
    val count = region {
        val document = parseDocument("scoped allocation regions reclaim memory")
        countWords(document)
    }
    println("$count words")
}
// output:
// 5 words
```

Everything `parseDocument` allocates (the `Document`, its array, the word
strings) belongs to the region and is reclaimed when it ends; only the integer
leaves it.

Entering the expression creates an affine allocation domain. Heap allocations
performed transitively by calls in the body belong to that domain. Normal
lexical destruction runs first; the region is reset only after every live
affine value in the body has been dropped. Nested regions close in LIFO order.

The body may produce an allocation-independent result (`void`, `bool`, numeric
or character scalar). Strings, arrays, objects, closures, `Shared`/`Weak`
handles, native pointers, and structural values containing any of them cannot
cross the boundary. A later explicit promotion operation may deep-copy a
supported immutable value into the parent region; silently retaining it is
never promotion.

## Escape rules

A region-owned value cannot be:

- returned, broken, or continued across the region boundary;
- assigned to a local declared outside the region;
- stored in an outer/global object field or array;
- captured by a closure that can leave the region;
- passed to a parameter or native declaration whose effect permits retention;
- placed in a `Shared` control block whose lifetime can outlive the region.

Reading an outer value is allowed. Writing an allocation-independent scalar to
an outer mutable binding is allowed. Mutating an outer heap object from a
region requires a proven non-retaining operation; this is deliberately based on
an inferred effect summary rather than on the spelling of the function.

Functions and methods carry a compact inferred region effect:

- which parameters may be retained in a result, receiver, global, or closure;
- whether the function writes heap-backed global state;
- whether a mutable receiver can retain a region-owned argument;
- for trusted/native functions, an explicit non-retention contract checked at
  the trusted boundary.

The current analyzer computes native-call retention, receiver retention, and
heap-parameter mutation to a call-graph fixed point. This catches both direct
stores and wrappers that forward an outer receiver or parameter to a retaining
method. Unknown foreign code is retaining by default. `noescape extern`
asserts that no Abla-managed argument survives the call; it does not grant
permission to perform unsafe work, so `trusted` remains an independent
capability boundary. A `noescape` contract on an Abla function or method is
checked against its inferred effects. These summaries become typed-module
interface data when separate compilation lands. `FnNoEscape(A) -> R` carries
the same non-retention guarantee through a function value. Ordinary named Abla
functions and non-capturing lambdas satisfy that slot when their bodies and
transitive calls prove them non-retaining; opaque callbacks remain
conservatively retaining.

## Storing into the region's own objects

A store is refused when what it stores into may be outer memory, so the compiler follows, for every container a store
or a retaining call reaches, whether it is the region's own: made in the region, and holding only what the region made
or what the region may keep. Storing a region value into the region's own object is always allowed, at any depth:

```abla
import "abla/io"

class Keeper(var log: array<string>) {
    fun keep(value: string): void {
        this.log.append(value)
        return
    }
}

fun main {
    val n = region {
        val k = Keeper([])
        val items: array<string> = []
        k.log = items
        k.log.append("a" + "b")
        k.keep("c" + "d")
        val rows: array<array<string>> = [items]
        for (row in rows) row.append("e" + "f")
        k.log.size
    }
    println("$n")
}
// output:
// 3
```

The region's own are literals, constructor calls whose arguments are the region's own, calls of functions that return
what they make, the fields and elements of the region's own objects, and the loop variable over one of them.
An object stops being the region's own as soon as it may hold outer memory, and stores through it are then refused.

**Made from an outer value.** `Keeper(outer)` is made in the region, but its field is the outer array:

```abla error
class Keeper(var log: array<string>)

fun main {
    val outer: array<string> = []
    val n = region {
        val k = Keeper(outer)
        k.log.append("a" + "b")
        0
    }
}
// error: region.escape:append
```

**A field set to an outer value**, directly (`k.log = outer`), through another object's field that holds one
(`k3.log = k2.log`), or by a method or function that sets it (`k.adopt(outer)`, `linkInto(k, outer)`). Such a call is
allowed when it only sets the object's own fields: the object is the region's, so the field store itself frees nothing
early. What follows is judged with the field holding the outer array:

```abla error
class Keeper(var log: array<string>) {
    fun keep(value: string): void {
        this.log.append(value)
        return
    }
    fun adopt(other: array<string>): void {
        this.log = other
        return
    }
}

fun main {
    val outer: array<string> = ["o"]
    val n = region {
        val k = Keeper([])
        k.adopt(outer)
        k.keep("a" + "b")
        k.log.size
    }
}
// error: region.receiver-retention:Keeper.keep
```

A function that sets the field and then appends through it in one call does more than set its own fields, and the call
is refused (`region.parameter-retention:linkAndKeep#0`).

**A copy of an outer object.** `outer.copy()` is a new object, but its array fields are the outer object's arrays.

**A parameter of a function the region calls.** `fun stash(var box: Box, value: string) = box.items.append(value)`
keeps `value` in `box`'s array: a call with an outer `box` is refused (`region.parameter-retention:stash#0`), and a
call with a box the region made, or one that stores only scalars into `box`, is allowed.

A `val` bound to a lambda in the region gives, when called, what its body gives with the call's arguments in place of
its parameters: `val make = { x: array<string> -> [x] }` makes `make(inner)` the region's own when `inner` is. The
locals the body reads are those it captured where it was declared, so a call made after one of them was rebound to
outer memory is judged with the outer value:

```abla error
class Keeper(var log: array<string>) {
    fun keep(value: string): void {
        this.log.append(value)
        return
    }
}

fun main {
    val outer: array<string> = ["o"]
    val n = region {
        var inner: array<string> = ["i" + "j"]
        val k = Keeper([])
        val get = { inner }
        inner = outer
        k.log = get()
        k.keep("a" + "b")
        k.log.size
    }
}
// error: region.receiver-retention:Keeper.keep
```

A call is not followed, and its result is not the region's own, when the lambda is bound with `var`. A `var` can be
rebound to another lambda, and in a loop a rebinding later in the body runs before the next call, so no single body
stands for the call. Bind each lambda to its own `val` instead (`val first = { [made] }` and `val second = { inner }`, then
call the one you mean). Nor is a call followed when the lambda has parameters and its body declares a local, holds a lambda or a `for`
loop, or calls one of its parameters, or when the call passes named arguments.

The value of a block (`if`, `when`, `{ ... }`) is judged with that block's own locals: a `val` the block declares
counts as its initializer, so a block local that shadows a region local of the same name is never mistaken for it. When
the value still names a block local that cannot be followed, it is not the region's own:

```abla error
var kept: array<string> = ["o"]

fun pick(): array<string> = kept

fun main {
    val n = region {
        val x: array<string> = ["a" + "b"]
        val y = if (kept.size > 0) {
            val x = pick()
            x
        } else x
        y.append("r" + "s")
        y.size
    }
}
// error: region.escape:append
```

The other direction is checked too: an element or field of the region's own object is region memory, so it cannot be
stored outward. `for (part in parts) names.append(part)`, with `parts` made in the region and `names` outside it, is
refused (`region.escape:append`). `tools/test-region-stores.sh` holds one program for each of these forms, the allowed
ones (`ok-*`) and the refused ones.

## Control flow and staging

Early `return`, `break`, and `continue` need typed cleanup edges that drop the
region's affine values and reset exactly once. Until those edges are emitted and
verified, the first implementation rejects such exits from a region body.
Panics may terminate the process; recoverable exceptions require the same
cleanup edge before they can be introduced.

Compile-time and runtime regions use the same typing and escape rules. The
compile-time evaluator may reclaim its own graph representation differently,
but it cannot accept a program the native backend rejects. A compile-time region
cannot use filesystem, network, or process capabilities unless those effects
are independently granted.

## Adoption gate

The first production consumer is the REPL's transactional work. One expression
performs parsing, semantic analysis, IR construction, output consumption,
affine cleanup, and reset inside one region. The emitted text and JIT generation
are consumed and the ORC tracker is removed before reset; only scalar status
changes cross the boundary. Input buffering remains outside the region because
it deliberately persists unread bytes between expressions.

The baseline gate covers direct and transitive calls, outer locals, globals,
fields, arrays, receiver methods, control-flow exits, result escape, false
`noescape` contracts, nested compile-time/runtime regions, destruction before
reset, native/evaluator parity, and 128 bounded REPL JIT generations. Explicit promotion,
cleanup-bearing non-local exits, exceptions, and persistence of effect summaries
in separately compiled interfaces remain later extensions.
