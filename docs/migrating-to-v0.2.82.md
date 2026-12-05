# Migrating to v0.2.82

This page is for changes in v0.2.82 that can stop a build or change what a
program does. More are added as they land, so it isn't a complete list yet.
The [release notes](https://github.com/AndreBaltazar8/ablac/releases) cover
the release. If you are coming from an older release than v0.2.81, read
[the v0.2.81 page](migrating-to-v0.2.81.md) too.

| Change | What you may see | Section |
|---|---|---|
| A method that keeps its argument, called on the result of a function value inside a region, is refused; the result of a call of a named function that makes its object is accepted | `region.call-retention:` for code that built before; code that was refused now builds | [1](#1-the-result-of-a-function-value-in-a-region) |
| A cast to a type the value already has succeeds | `x as? I` was `null` for an instance of a class that conforms to `I`; `interface.cast` errors for `Square? as? Square` and `Square as? Shape` are gone | [2](#2-a-cast-to-a-type-the-value-has-succeeds) |
| A resource that an `if`, `when` or block gives to a borrowing parameter is dropped at the end of its statement | a `drop` that did not run now runs, once for each such temporary | [3](#3-a-resource-given-to-a-borrowing-parameter-by-a-branch-is-dropped) |
| A chain of `??` and an else-if chain share one limit of 2500 links | `E_PARSE_NESTING` for code nobody writes by hand | [4](#4-the-limit-on-chains-of--and-else-if) |
| Two `when` arms with one constant value are `when.duplicate`, also for named constants | `when.duplicate:integer:7` for a `when` whose second arm could never run | [5](#5-two-arms-of-a-when-with-one-constant-value) |
| A single quote starts a character literal (`'a'`) | a `'` outside a string or comment was an error before; now it begins a literal, with its own errors | [6](#6-character-literals) |
| A function declared `: void` may end in a call whose value is dropped | nothing breaks; a trailing `return` is no longer needed there | [7](#7-a-void-function-may-end-in-a-call) |
| `isEmpty`, `isNotEmpty`, `first` and `last` exist on arrays (`isEmpty` and `isNotEmpty` also on strings and maps), with no import | a program's own extension of that name on an array, a string or a map is `generic.overload:` or `symbol.duplicate:` | [8](#8-isempty-isnotempty-first-and-last-on-arrays-strings-and-maps) |
| A function body that ends in a local has no value | `fun main { val y = 2 }` exited with 2, the local's value; it exits with 0 | [10](#10-a-body-that-ends-in-a-local-has-no-value) |
| A top-level function with no body is an error at its declaration | `E_PARSE_MISSING_BODY` for `fun f(): int` and nothing after it; it failed in IR emission with no place, or was dropped unused | [11](#11-a-function-with-no-body) |
| `enum` declares an enum at the start of a declaration | an identifier named `enum` still works; `enum Name { ... }` was a parse error before | [9](#9-enums) |
| `abla/args` is a new module | nothing changes for a program that does not import it; a program's own `Cli`, `CliFlag`, ... only clash if it imports `abla/args` | [12](#12-ablaargs) |
| `for (i, x in xs)` binds the position as well | it was a parse error; nothing that built changes meaning | [13](#13-for-i-x-in-xs) |
| `downTo` and `step` in the range of a `for` | they were parse errors; no identifier named `downTo` or `step` changes (they are words only after a `for` range) | [14](#14-downto-and-step) |

## 1. The result of a function value in a region

A call inside a `region { }` that keeps a value the region made, past the
region's end, is refused, because the value is freed when the region ends
([regions.md](regions.md)). The checker reads the body of a named function it
calls. It cannot read the body of a function value (a lambda, or any
`(A) -> B` held in a local, an element, a field or a parameter), so what a
function value returns may be an object from outside the region. From
v0.2.82, a method that keeps its argument (it stores it in the receiver or in
a module value), called on the result of a call of a function value, is
`region.call-retention:` of the function that makes the call. The same holds
for a result that is stored where it outlives the region. v0.2.81 built
these, also when the function value was a fresh lambda that returns the
object made beside it:

```abla error
// error: region.call-retention:record
import "abla/io"

interface Journal { fun add(line: string): void }

class Log(var text: string) : Journal {
    fun add(line: string): void {
        this.text = this.text + line
        return
    }
}

fun record(line: string): void {
    val pick = { journal: Journal -> journal }
    pick(Log("start")).add(line)
    return
}

fun main {
    val n = region {
        record("a" + "b")
        0
    }
    println("$n")
}
```

The refusal is by design an over-refusal for a function value that does
return a fresh object: the checker cannot tell it from one that returns an
outer object that `add` would write into. These still build, because nothing
is kept by a method of the result: a function value whose result is given to a
method that only reads (`pick(Log("start")).count()`, with `count(): int` in
the interface), a lambda over numbers and strings, and a function value
called with a made object whose result is not given to a method that keeps
its argument.

**Fix:** make the object where you use it (`val log = Log("start")` and
`log.add(line)`), or call a named function. The result of a call of a named
function is judged by the function's body, and when every result of it is an
object made in the call, or one of its arguments that was made in the region,
it is an object of the region. This was refused by v0.2.81 and builds now:

```abla
// output: 0
import "abla/io"

interface Journal { fun add(line: string): void }

class Log(var text: string) : Journal {
    fun add(line: string): void {
        this.text = this.text + line
        return
    }
}

fun same(journal: Journal): Journal = journal

fun record(line: string): void {
    same(Log("start")).add(line)
    return
}

fun main {
    val n = region {
        record("a" + "b")
        0
    }
    println("$n")
}
```

A function that takes a function value and calls it with an object made in
the region is `region.call-retention:` of that function, as in v0.2.81.

v0.2.82 also finds more calls that keep a value than v0.2.81 did: a call with
named arguments is read as its call, also for a method; a parameter given to a
constructor whose object is a call's receiver is reached by the call
(`Wrap(s).inner.push(w)`); a generic function that stores into a module value
(`fun <T> add(var a: array<T>, x: T)` with a global `array<Sink>`) keeps what
it is given; and what an `if` or `when` picks is read branch by branch. The
fix for these is the one in [section 17 of the v0.2.81
page](migrating-to-v0.2.81.md#17-regions-find-more-calls-that-keep-a-value):
make the call outside the region, pass a value made outside it, or return the
region's result and store it after the region.

The rest of the way to the region fuzzer's clean runs (`tools/region-fuzz`, in `make test`) adds the same kind of refusal for the shapes it found:
a function that stores into an argument, called with a module value, an alias of one or a call's result; a setter or a helper of a holder
(generic or not) that pushes into its argument; a lambda's parameter that something outer flows into; a function value kept and called later;
a local `Map` that holds a made object; an object or array made where it is written (a literal too) given to a function that stores it into a
module value; and a text template that interpolates anything but text written out (`add(strings, "x${w}")`), which is built in the region, so the
module array kept a text the region then freed. Each is `region.call-retention:`, `region.parameter-retention:` or `region.receiver-retention:`
and has the same fixes.

## 2. A cast to a type the value has succeeds

`x as? T` is `x` when it is an instance of `T`, and `null` when it is not.
Before v0.2.82, a cast to the type the value already has did not follow that:
an interface value cast to its own interface was `null` at run time, a
nullable class cast to its class (`Square? as? Square`) and a class cast to an
interface it conforms to (`Square as? Shape`) were refused with
`interface.cast`, and a cast to an interface the value might have tested the
interface's name against the class, which is never true. Now these casts
cannot fail, so they are a null check at most, and a cast to an interface the
value may have tests the classes that conform to it:

```abla
// output:
// kept
// kept
// kept
import "abla/io"

interface Shape { fun area(): int }

class Square(val side: int) : Shape {
    fun area(): int = side * side
}

fun main {
    val shape: Shape = Square(3)
    val same = shape as? Shape
    val maybe: Square? = Square(2)
    val square = maybe as? Square
    val asShape = Square(4) as? Shape
    println(if (same == null) "null" else "kept")
    println(if (square == null) "null" else "kept")
    println(if (asShape == null) "null" else "kept")
}
```

v0.2.81 stops this program with `interface.cast` for the second and third
casts, and answers `null` for the first. A program that depended on the
`null` changes: take the check out, or compare the value with `null` where
you meant that. A resource class is still refused (`cast-resource`). A chain
of `as?` (`x as? A as? B`) is `x` when it is an instance of both, and builds
in time for thousands of links.

## 3. A resource given to a borrowing parameter by a branch is dropped

A resource that an `if`, a `when` or a block picks and gives to a borrowing
parameter is dropped at the end of its statement (or of the condition it is
in), as one made by a call is, in compiled code and under `#`. The branch
that is not taken makes nothing. Before, nothing dropped it, so its `drop`
did not run, and a program whose `drop` has an effect now sees it once for
each such temporary:

```abla
// output:
// closed 1
// used 1
import "abla/io"

resource class Handle(val id: int) {
    fun drop(): void { println("closed $id") }
}

fun make(id: int): Handle = Handle(id)
fun idOf(handle: Handle): int = handle.id

fun main {
    val first = true
    val id = idOf(if (first) make(1) else make(2))
    println("used $id")
}
```

v0.2.81 prints only `used 1`. A resource held in a local, an array element
or `this` is unchanged. **Fix:** a program that relied on the resource staying
open past its statement should keep it in a local (`val handle = if (first)
make(1) else make(2)`), where it is dropped at the end of the block as before.

## 4. The limit on chains of `??` and else-if

A chain of `??` and an else-if chain are both lowered as an `if` in the
`else` of the one before, and the cost of lowering grows with the square of
the length, so the two share one limit: past 2500 links together (only the
right side counts, through parentheses and arguments too) the parser reports
one `E_PARSE_NESTING`, "an else-if or `??` chain of more than 2500 links (the
two count together)", and ends the file. The longest chain in the compiler's
own sources has far fewer. **Fix:** split a longer chain into functions, or
use a `when`.

## 5. Two arms of a `when` with one constant value

`when.duplicate` used to compare the text of literal arms, so `1` twice was
refused but two named constants with one value were not: the second arm could
never run. From v0.2.82 an arm that is a constant integer (a literal, a
negated one, `ONE + 1`, a top-level `val` of such a value) is compared by its
value, and an arm that is a top-level `val` of a string or boolean literal by
that literal, so `A` and `B` after `val A = 7` and `val B = 7` are
`when.duplicate:integer:7`, and so are `7` and `A`. A program that has such a
`when` was reading the second arm as dead code. **Fix:** delete the arm that
never ran, or correct the constant that was mistyped.

```abla error
// error: when.duplicate:integer:7
val FIRST = 7
val SECOND = 7

fun classify(value: int): int = when (value) {
    FIRST -> 1
    SECOND -> 2
    else -> 0
}

fun main: int = classify(7)
```

## 6. Character literals

`'a'` is the byte value of one ASCII character, an integer constant: `text[i] == 'a'` instead of `text[i] == 97`. Nothing that built
before changes meaning, because a `'` outside a string, a raw string or a comment was a parse error (`'a'` gave "expected an
expression"); quotes inside strings and comments are text as before. A literal that is not one ASCII byte is refused, with the string to
write instead:

```abla error
// error: use a string for non-ASCII text: "é"
fun main: int = if ("é".size == 2 && 'é' == 233) 1 else 0
```

Do not use character literals in code that a v0.2.81 compiler must build (a library that supports the older release): its lexer reads
`'a'` as an error. The compiler's own sources and the standard library keep numbers until a release with literals is the seed.

## 7. A `void` function may end in a call

A function, method, extension, `compile fun` or lambda whose result type is
`void` may end in a call whose value is dropped. v0.2.81 refused
`fun note(): void { log.add(1) }` when `add` returned a value
(`function.result:note:void:i64`) and asked for a `return` after it. Nothing
that built before changes: a `return` there is still valid, `: void` is still
valid, and a function with no result type still takes the type of what it ends
in. Nothing to do; a trailing `return` that only ended such a body can be
deleted.

## 8. `isEmpty`, `isNotEmpty`, `first` and `last` on arrays, strings and maps

Every program has `isEmpty()` and `isNotEmpty()` on arrays, strings and maps (`size == 0` and `size > 0`) and `first()` and `last()` on arrays
(the element, or `null` when there is none), with no import: they are declared in the runtime module that every program loads. Extension
names are program-wide, so a program that wrote its own extension with one of these names now has two:

```abla error
// error: generic.overload:isEmpty
import "abla/io"

fun <T> array<T>.isEmpty(): bool = this.size == 0

fun main {
    println("${[1].isEmpty()}")
}
```

The error says the name is a member every program has from v0.2.82. A string's own `fun string.isEmpty()` is `symbol.duplicate:string.isEmpty`. An extension written for exactly one receiver type (`fun array<int>.last()`) is not a duplicate: it is the more specific one, and a call on that type is its. **Fix:** delete yours; the built-in one answers the same
question. A method of your own class named `isEmpty`, `first` or `last`, and a free function of that name, are not affected: they are looked
up on their own receiver.

`first()` and `last()` of an array lend the element, as `Map.get` does: for a resource it can't be moved out through the result and the
array can't change while the result is used; for an object the result is read-only (change the element through its index).

`import "abla/array"` also adds `any`, `all` and `contains`, and `import "abla/map"` `getOrDefault`. `contains` and `getOrDefault` exist for integers, floats,
`bool` and `string` (where `==` compares values); a program that wrote its own `array<int>.contains` and imports `abla/array` has two. On other types they
are `method.unknown:` or `map.member:` with a help line saying what to write (`xs.any { x -> ... }`, `m.get(key) ?? fallback`).

Under `#`, the compile-time interpreter now treats the result of a function declared `borrow(x) T` or `borrow(x) T?` as a borrow, as the compiled
program does: before, a resource such a function lent was dropped once with the local that held it and again with its owner when the function
ended, so `#` printed a different drop log than the compiled program.

## 9. Enums

`enum Button { Sm, Md = 5, Ghost }` declares a nominal integer type with variants (`Button.Ghost`), a `when` over it that needs no `else`,
`"$b"` printing the name, `b.value` and `Button.fromValue(n)` (see [language.md](language.md#enums)). `enum` is a keyword only where a
declaration starts, so no identifier named `enum` changes (none exists in the repositories we build). `enum Name { ... }` was a
parse error before; nothing that built before changes meaning.

Do not use enums in code that a v0.2.81 compiler must build (a library that supports the older release): its parser does not read
`enum`. The compiler's own sources and the standard library keep their constants until a release with enums is the seed.

## 10. A body that ends in a local has no value

A function or a `main` with no result type takes the type of what it ends in, and a block that ends in a `val` or `var` has no value. v0.2.81 typed
such a body `void` and then returned the local's value anyway, so a program whose last statement declared a local exited with that local:

```abla
// exit: 0
fun main { val y = 2 }
```

exited with 2 and now exits with 0. A `main` that means to return its last value ends in the expression (`y`), or says `: int`.

## 11. A function with no body

A top-level `fun` or `compile fun` written with no body (`@export("trigger") fun trigger(): int` and nothing after it) passed the front end and
failed in IR emission with no place (`E_IR_EMISSION`, or `E_LLVM_INSTRUCTION_UNSUPPORTED` for a call of one), and an unused one was dropped without a
word. It is `E_PARSE_MISSING_BODY` at its declaration. **Fix:** write the body; a foreign function is an `extern` declaration, and an interface's members and a
class's methods may still have none where the language gives them theirs.

```abla error
// error: E_PARSE_MISSING_BODY
fun trigger(): int

fun main: int = 0
```

## 12. abla/args

`import "abla/args"` reads a tool's flags, options and positionals and makes its usage and help text ([stdlib/args.md](stdlib/args.md)). It is a new module: no
program that builds today imports it, so nothing changes meaning. A tool that parses `processArgument(i)` by hand keeps working; the differences when it moves over
are the ones the hand-written loops usually get wrong: a value that is not a number is an error (it was often the default), a missing value or an unknown option is an error
(it was often a positional), and `--name=value` and `--help` are understood.

## 13. for (i, x in xs)

`for (i, x in xs)` gives the loop the position of each element (see [language.md](language.md#control-flow)). It was a parse error, so no program
that built changes meaning. The compiler makes a counter beside the loop, named so that no program can write or reach it. Do not use it in code that a v0.2.81 or v0.2.82
compiler must build (a library that supports the older release): its parser reads `for (i, x in xs)` as an error. The compiler's own sources and the
standard library keep their counters until a release with it is the seed.

## 14. downTo and step

`for (i in 9 downTo 0 step 3)` and `for (i in 0 until n step 2)` count down and in steps ([language.md](language.md#control-flow)). `downTo` and `step` are words only
where a `for` range ends, so a variable or function of either name keeps working (`for (i in 0 until step)` reads the variable). They were parse errors after a range, so nothing that
built changes meaning. Like the indexed `for`, do not use them in code that an older compiler must build, and the compiler's own sources and the standard library keep
their counting loops until a release with them is the seed. The compiler makes locals named `__abla_from_N`, `__abla_to_N`, `__abla_step_N` and `__abla_k_N` around such a loop.
