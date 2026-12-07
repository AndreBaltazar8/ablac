# Migrating to v0.2.83

This page is for changes in v0.2.83 that can stop a build or change what a
program does. More are added as they land, so it isn't a complete list yet.
The [release notes](https://github.com/AndreBaltazar8/ablac/releases) cover
the release. If you are coming from an older release than v0.2.82, read
[the v0.2.82 page](migrating-to-v0.2.82.md) too.

| Change | What you may see | Section |
|---|---|---|
| A class that holds a resource, given as a plain interface | `interface.affine-into-plain:<interface>:<class>` | [1](#1-a-class-that-holds-a-resource-and-a-plain-interface) |
| `val (a, b) = value` destructures a class; `abla/tuple` has `Pair` and `Triple`; `abla/map` has `MapEntry` and `Map.entries()` | nothing breaks for a program that does not use them; a program that imports `abla/map` and has its own `entries` extension on a `Map` may call the library's instead | [2](#2-destructuring-pair-triple-and-mapentry) |
| `request.parseJson()` without a JSON Content-Type | the error's `message` changed (its `code` did not) | [3](#3-the-message-of-unsupported_media_type) |
| A type in a signature that nothing declares, in code nothing uses | `type.unknown:<name>` | [4](#4-a-type-nothing-declares) |
| A `when` over a sealed generic interface that misses a class, also one nothing makes | `when.non-exhaustive:<interface>` | [5](#5-a-when-over-a-sealed-generic-interface-names-every-class) |
| A closure that changes a captured array or map, given where a plain function type is taken | `function.argument:…` with help naming `FnMut` | [6](#6-a-closure-that-changes-a-captured-array-or-map) |
| `result ?? return` in a function that returns a `Result<R>` hands the failure to the caller | nothing breaks: it was an error before (`null-default.non-null`); on a `Result` anywhere else it is now `result.propagate-type:<type>` | [7](#7-result--return) |
| Something after the expression of a one-line `fun`, `val` or `var` declaration, on its line | `E_PARSE_STATEMENT_SEPARATOR` for text that was skipped without a word | [8](#8-text-after-the-expression-of-a-declaration) |

## 1. A class that holds a resource, and a plain interface

A class that holds a resource in a field (directly, through another such class, in an array or map of resources, in a nullable field, or through a generic's
type argument, as `Ok<Ticket>` of `class Ok<T>(val value: T) : Result<T>`) is affine: it has one owner and its `drop` has to run. A plain interface's values copy
freely, so behind one the resource was never dropped. v0.2.82 built that and leaked the resource without a word. It is now
`interface.affine-into-plain:<interface>:<class>`, for a conformance written on the class and for one added with `extend`, as a resource class always was
(`interface.resource-into-plain`).

```abla error
// error: interface.affine-into-plain:Named:Kept
resource class Ticket(val number: int) {
    fun drop(): void {}
}

interface Named {
    fun name(): string
}

class Kept(val ticket: Ticket) : Named {
    fun name(): string = "kept"
}

fun main: int = 0
```

**Fix:** declare the interface and the class `resource`. Every class that conforms to a resource interface is then a resource class, and its values are moved and
dropped as one ([language.md](language.md#interfaces)).

```abla
import "abla/io"

resource class Ticket(val number: int) {
    fun drop(): void {
        println("drop ${this.number}")
    }
}

resource interface Named {
    fun name(): string
}

resource class Kept(val ticket: Ticket) : Named {
    fun name(): string = "kept"
}

fun main: int {
    val k = Kept(Ticket(7))
    println(k.name())
    0
}
// output:
// kept
// drop 7
```

A program that has no such class is unchanged. The classes that hit it are the ones made with a resource that sit behind an interface the program wrote as a plain one
(a `Result<T>` of `Ok<T>` and `Err<T>` used with a resource `T` is the usual case).

## 2. Destructuring, Pair, Triple and MapEntry

`val (a, b) = value` and `for ((a, b) in values)` read the fields of a class's primary constructor in order
([language.md](language.md#destructuring)). A `(` after `val` or `var` was a parse error before, so no existing program changes meaning.

The standard library gains three classes and a method:

- `abla/tuple`: `Pair<A, B>` and `Triple<A, B, C>`.
- `abla/map`: `MapEntry<K, V>` and `Map<K, V>.entries(): array<MapEntry<K, V>>`.

**What may break.** A program that imports `abla/map` and declares its own extension `entries` on a `Map` (to list the keys with their values) may
have a call of it resolved to the library's `entries()`, whose result is an `array<MapEntry<K, V>>`: a type error where the result is used. **Fix:** use
the library's (`for ((key, value) in map.entries())`), or rename yours. A program's own class named `Pair`, `Triple` or `MapEntry` is not affected: its
own declaration is the one its code names, also when it imports `abla/tuple` or `abla/map`. A program that imports neither module is unchanged.

## 3. The message of unsupported_media_type

`HttpRequest.parseJson()` on a request with a missing or non-JSON Content-Type is refused as before, with the code `unsupported_media_type` and no parsing. Only the
`message` of its `JsonError` changed, from "HTTP request Content-Type is not a JSON media type" to "Content-Type must be application/json (or a media type ending in
+json)", so a response made from it says what to send. A client or test that compares the text, rather than the code, has to be changed; the code is the thing to match.

## 4. A type nothing declares

A type that a class field, a method or function parameter or result, a global or an interface member writes was checked only where a value met it, so a
declaration nothing used could name a type that does not exist (a misspelled or never-imported class) and still build. It is now `type.unknown:<name>`
at the declaration, once for the name however many places write it:

```
class Session(val user: Usr)   // type.unknown:Usr
```

**Fix:** write the name as declared, or import its module. Nothing changes for a program whose signatures name only types it declares or imports. The check
does not read a `compile fun`'s types, a generic's template, or generated code.

The check also names an unknown type argument of a known generic (`Box<Nope>`) and an unknown extension receiver (`fun Nope.size(): int`).

## 5. A `when` over a sealed generic interface names every class

A `when` over a `sealed interface` with a type parameter (`Result<T>` with `Ok<T>` and `Err<T>`) must have an arm for each class that conforms to it, applied
to the subject's type arguments. It used to ask only for the classes the program happened to make, so `when (r) { is Ok<int> -> ... }` built as long
as the program made no `Err<int>`, and became an error in an unrelated later edit that made one. It is `when.non-exhaustive` now, whether or not one is made,
and the help names the missing arm (`no arm for `is Err<int>``):

```
sealed interface Result<T>
class Ok<T>(val value: T): Result<T>
class Err<T>(val message: string): Result<T>

fun value(r: Result<int>): int = when (r) {
    is Ok<int> -> r.value        // when.non-exhaustive: no arm for `is Err<int>`
}
```

**Fix:** add the arm (`is Err<int> -> ...`) or an `else` arm. A program whose `when` over such an interface already named every class is unchanged.

## 6. A closure that changes a captured array or map

A closure that calls a built-in method that changes a captured array or map (`append`, `takeAt`, `truncate`, `clear`; `set`, `remove`, `clear`, `take`), directly,
through a field or through an element, is a `FnMut`, as one that writes a captured field already was. A parameter, field or constructor argument of a plain
function type (`() -> void`) does not take a `FnMut`, so a program that passed such a closure there no longer builds: the argument is refused as a function of
another mode.

```
fun run(f: () -> void): void { f() }

fun main: int {
    val xs: array<int> = [1]
    run({ -> xs.append(2) })     // refused: the closure is an FnMut, `f` is a plain function type
    0
}
```

**Fix:** take the function as a `var` parameter of a `FnMut` type (`fun run(var f: FnMut() -> void)`), or keep the changed array or map where the closure
doesn't capture it. The standard library's helpers that call a function at once and don't keep it (`mapped`, `sortedBy`, `any`, `all`, `kernelRunCpu`,
`kernelRunCpuGrid`, `kernelRunCpuShared`) take a `FnMut` now, so such a closure is passed to them as it was before. A `var` parameter of an `FnMut` type also takes
a plain function that is not a place of its own (a function's name, a function parameter passed on, a field).

## 7. result ?? return

`abla/result` gains a way to pass a failure up: in a function whose declared result is `Result<R>`, `val x = call() ?? return` takes the value of a `Result<T>`, and on an `Err`
returns `Err<R>` with the same `Failure` ([results](stdlib/result.md#propagation-result--return)). It was an error before (`null-default.non-null`), so no program changes meaning. The error for a
`Result` that `??` can't be used on is now `result.propagate-type:<type>`; a default is written `result.valueOrNull() ?? default`.

## 8. Text after the expression of a declaration

The rest of the line after the value of a `fun f() = value`, `val x = value` or `var x = value` was skipped without a word: `fun main(): int = 0 "open` and
`fun main(): int = 0 )` built. It is now `E_PARSE_STATEMENT_SEPARATOR` (`expected a newline, `;`, or `}` after statement`), as it was for a statement in a block. A program
that built with such text had it ignored: the line was written with a typo, or with something that never ran.

**Fix:** delete the text, or put it on a new line (or after a `;`) as its own declaration or statement.
