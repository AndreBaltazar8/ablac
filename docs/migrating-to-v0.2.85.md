# Migrating to v0.2.85

This page is for changes in v0.2.85 that can stop a build or change what a
program does. More are added as they land, so it isn't a complete list yet.
The [release notes](https://github.com/AndreBaltazar8/ablac/releases) cover
the release. If you are coming from an older release than v0.2.84, read
[the v0.2.83 page](migrating-to-v0.2.83.md) too (v0.2.83 was tagged but never
published; its changes are in v0.2.84), and the pages before it for an older
release than v0.2.82.

| Change | What you may see | Section |
|---|---|---|
| Something after the expression of a one-line `fun`, `val` or `var` declaration, on its line | `E_PARSE_STATEMENT_SEPARATOR` for text that was skipped without a word | [1](#1-text-after-the-expression-of-a-declaration) |
| `f64(n)`, `f32(n)`, `int(x)`, `u8(x)` convert between integers and floats; an integer literal beside a narrower integer takes its type (`b + 1`); a narrower integer beside an `int` in arithmetic is an `int` (`b + n`) | nothing that compiled changes meaning; a call with an integer literal to overloads of `u64` and another integer width is now `call.overload-ambiguous` | [2](#2-number-conversions-integer-literals-and-widening) |
| A call of one of 33 library extension functions on a built-in type (`trim`, `split`, `removeLast`, `parseInt`, ...) without the module's import | it builds now; your own extension of the same name and receiver wins silently where the import made it `symbol.duplicate`; `W_UNUSED_IMPORT` may now be reported for an `abla/text`, `abla/array`, `abla/integer` or `abla/map` import | [3](#3-library-extension-functions-on-built-in-types-need-no-import) |
| `abla/result` gains `ok()`, `isOk()`, `isErr()`, `failureOrNull()` and `withDetail(text)`; `Failure` gains `status` and `cause` | your own generic `fun <T> Result<T>.isOk()` (or one of the others) is `generic.overload:isOk`; your own `fun ok()` and one written for an instance (`fun Result<int>.isOk()`) still win | [4](#4-ablaresult-ok-isok-iserr-failureornull-and-withdetail) |
| An extension written for an instance of a generic class beside a generic one of the same name (`fun Box<int>.show()`, `fun <T> Box<T>.show()`) | **changes meaning:** a call on a `Box<int>` calls `Box<int>`'s, where it called the generic one | [5](#5-the-more-specific-extension-on-a-generic-classs-instance) |
| An extension of an interface is found on a class that implements it (`Square(2).twice()` with `fun Shape.twice()`, `Ok(1).isOk()`) | it builds now, where it was `method.unknown`; nothing that built changes | [6](#6-an-interfaces-extension-on-its-classes) |
| A lambda whose expected function type returns an interface returns it (`{ k -> Ok(k > 0) }` as a `(int) -> Result<bool>`); a `when` whose first arm is `null` is nullable | they build now, where they were `local.initializer`, `function.argument` or `function.result`; a wrong `return` in such a lambda is `return.type` | [7](#7-lambdas-returning-an-interface-and-a-when-whose-first-arm-is-null) |
| Where `x is T` does not hold, a value of a sealed interface with one other class is that class (the `else`, after `if (r is Err) return …`) | `r.value` builds after the early return; **can change meaning:** a call there that has an extension or overload for that class picks it where it picked the interface's | [9](#9-the-one-class-left-after-x-is-t-does-not-hold) |

## 1. Text after the expression of a declaration

The rest of the line after the value of a `fun f() = value`, `val x = value` or `var x = value` was skipped without a word: `fun main(): int = 0 "open` and
`fun main(): int = 0 )` built. It is now `E_PARSE_STATEMENT_SEPARATOR` (`expected a newline, `;`, or `}` after statement`), as it was for a statement in a block. A program
that built with such text had it ignored: the line was written with a typo, or with something that never ran.

**Fix:** delete the text, or put it on a new line (or after a `;`) as its own declaration or statement.

## 2. Number conversions, integer literals and widening

Three additions, all of what was an error, so no program that compiled reads differently:

- **`f64(n)`, `f32(n)`, `int(x)`, `u8(x)`, `i32(x)`... convert between integers and floats**, and between `f32` and `f64`, with no import. An integer to a float is the nearest
  value (ties to even); a float to an integer truncates toward zero and saturates at the integer type's ends, NaN being 0 (`u8(300.0)` is 255, `int(-2.9)` is -2, `i32(1e30)`
  is 2147483647), the same on every target and at compile time. `f64FromInt`, `f64ToInt` and the rest of `abla/float` stay.
- **An integer literal beside an integer narrower than `int` (or a `u64`) takes its type**, as a float literal beside an `f32` does: `b + 1` for a `u8` is a `u8` and wraps at
  8 bits like `b + b` (`250 + 10` is 4). It works for `+ - * / % & | ^`, in an array literal (`[b, 1]`), and where a `u64` is wanted (`take(5)`, `val x: u64 = 5`). It must fit, as
  an argument must: `b + 300` and `b + -1` are `integer.narrowing`. A variable adopts nothing (the next item).

- **A narrower integer (`i8`, `u8`, `i16`, `u16`, `i32`, `u32`) beside an `int` in `+ - * / % & | ^` is widened to `int`**: `b + n` for a `u8` b and an `int` n is an `int` and does not
  wrap at 8 bits. Only to `int`: a `u64` is not widened (an `int` has no place for its top half), two narrower integers of different types are still `arithmetic.type`, and
  a result stored in the narrow type is `integer.narrowing`. The width of a sum now depends on the types of its operands, so a value moved from `u8` to `int` changes what the
  sums around it compute:

  ```
  val b: u8 = 250
  val n = 10
  b + b      // 244: u8 and u8 wrap at 8 bits
  b + 1      // 251: the literal is a u8
  b + n      // 260: an int, since n is one (an error before: write int(b) + n)
  (b + b) + n    // 254: the u8 sum wraps first
  ```

**What can change:** `f(5)` where `f` is overloaded for `u64` and for another integer width such as `i32` was `f(i32)`, since a `u64` took no literal; it is now
`call.overload-ambiguous:f(i64)`, as `f(u8)` and `f(i32)` already were. Give the call the type: `f(i32(5))`.

## 3. Library extension functions on built-in types need no import

The 33 extension functions the standard library declares on `string`, `array<T>`, `Map<K, V>` and the integer types (the list is in
[the language guide](language.md#methods-of-built-in-types-need-no-import)) resolve without `import "abla/text"`, `"abla/array"`, `"abla/integer"` or `"abla/map"`.
Nothing that built before stops building, and these can change:

- **Your own extension of the same name and receiver wins.** With the import, `fun string.trim(): string` was `symbol.duplicate:string.trim`; now yours is
  used and the library's is left out, with no message. A program that renamed its function to get past that error keeps working. An extension with other
  parameter types (`fun string.trim(chars: string)`) is an overload and both stay, with the import.
- **`W_UNUSED_IMPORT` for an import that only these names needed.** `import "abla/text"` in a module that only calls `trim` is still a use. The warning
  appears for an import that named a module for methods your own declarations now replace, and the line can go.
- **A module is loaded when a call names it.** A program that called none of the names has no change in what it compiles; one that called them with
  the import loads the same modules. One that now omits the import loads the module at the first call. `contains` and `sorted` load both
  `abla/text` and `abla/array`, because the receiver's type is not known when the call is found. A call is found by its text: a name in a comment is not,
  a name in a string is, and loads its module for nothing.
- **A name your program or a loaded library module also declares is not found.** A class or an extension function of the program, or a library module
  that is loaded (`Path.entries()` of `abla/fs`), with a method of the same name keeps the prelude from loading a module for that name, since the call may
  be that one's: a call that needs it is `method.unknown`, and its help says to import the module, as before.

**Fix:** none needed. To keep the explicit lines (they still work), leave them; to drop them, delete the `import "abla/text"`-style lines whose
warnings you see.

## 4. abla/result: ok(), isOk, isErr, failureOrNull and withDetail

`ok()` is the `Result<void>` of a step that went well and gives nothing back (`Ok<void>()` without it is `E_NAMED_ARGUMENT_REQUIRED`, which now says to write
`ok()`); `isOk()`, `isErr()` and `failureOrNull()` read a result without a `when`; `withDetail(text)` adds a layer's context to an `Err`'s detail as it passes up
(`connect(host).withDetail("host $host") ?? return`). See [results](stdlib/result.md).

A program that declared one of these names itself:

- **A generic extension of the name on `Result<T>`** (`fun <T> Result<T>.isOk(): bool`) is `generic.overload:isOk`: two generic extensions of one name on one receiver.
- **One written for an instance** (`fun Result<int>.isOk()`) is the more specific one ([5](#5-the-more-specific-extension-on-a-generic-classs-instance)): it is called
  on a `Result<int>`, abla/result's on every other.
- **A top-level `fun ok()`** of the program is the one a call names, as before.

`Failure` gains two fields after `detail`, both with a default, so `Failure(code, message)` and `Failure(code, message, detail)` mean what they did:
`status: int = 0`, a protocol's number for the failure (an HTTP status, an exit code), and `cause: Failure? = null`, the failure it wraps. `failed`
takes them too, `withDetail` keeps them, and `unwrap`'s panic names them (`(status 502); caused by tls.verify: ...`, at most 8 causes). A
program that matched `unwrap`'s panic text sees the same text for a failure with neither.

**Fix:** delete your generic extension (abla/result's does the same), or give it another name.

## 5. The more specific extension on a generic class's instance

Beside a generic extension (`fun <T> Box<T>.show()`), one written for an instance of the class (`fun Box<int>.show()`) is now the one a call on that instance
makes, as `fun array<int>.last()` already was for an array. It was the generic one, with no message: the one written for the instance was never called.
Nested instances (`Box<Box<int>>`) and several type parameters (`Pair<int, string>`) are the same.

```abla
import "abla/io"

class Box<T>(val value: T)

fun <T> Box<T>.show(): string = "a box"
fun Box<int>.show(): string = "a box of ${this.value}"

fun main {
    println("${Box(3).show()}; ${Box("x").show()}")
}
// output:
// a box of 3; a box
```

v0.2.84 printed `a box; a box`.

**Fix:** none if the instance's extension is what you meant. If a program relied on the generic one there, delete the instance's or give it another name.

## 6. An interface's extension on its classes

An extension of an interface (`fun Shape.twice()`) was found only on a value typed as the interface: `Square(2).twice()` was `method.unknown`, and
`Ok(1).isOk()` needed a value typed `Result<int>`. It is now found on every class that implements the interface, generic ones included
(`fun <T> Result<T>.isOk()` on an `Ok<int>`). The more specific comes first: the class's own method or extension of the name, then a direct
interface's before an inherited one's, then one written for an interface's instance (`fun Holds<int>.describe()`) before the generic one. A class
that implements no such interface is `method.unknown`, as before.

**Fix:** none: a call that built found the class's own member, which still comes first.

## 7. Lambdas returning an interface, and a `when` whose first arm is `null`

Both were errors, so nothing that built changes:

- **A lambda where the expected function type returns an interface returns it.** `val f: (int) -> Result<bool> = { k -> Ok(k > 0) }` and
  `{ k -> Square(k) }` as a `(int) -> Shape` were `local.initializer` (or `function.argument` as an argument): the lambda's type returned the body's
  class. Its body and each `return` are now checked against the interface, as a named function's are against its declared result: a `return` of
  another type is `return.type`. A closure that changes a capture is still `FnMut`, and a lambda that returns a lambda passes the expected inner type on.
- **A `when` whose first arm is `null` is nullable.** `when (k) { 0 -> null; else -> Box(k) }` was typed `void`, so a function declared `Box?` with it as
  its body was `function.result`. It is a `Box?`, as the same `when` with its `null` arm later was.

## 8. `x is T` is an expression, and a generic class can be named bare in `is`

Nothing that built changes:

- **`value is Type` is a `bool`.** It is `(value as? Type) != null`, and where it holds (the `then` of an `if`, the right side of `&&`, the `else` of
  `!(value is Type)`) a parameter or `val` has the type. A generic class written without type arguments in `is` or `as?` takes the value's:
  `result is Ok` for a `Result<int>` tests `Ok<int>`, and an `is Ok ->` arm of a `when` does the same (`generic.cast-arguments` when the value's type
  gives none).
- **`abla/result` no longer has `__ablaResultFailed` and `__ablaResultValue`.** They were the compiler's own, for `result ?? return`, which now
  holds the result and tests it once with `as? Ok`; a program that called them (they were never documented) writes `result is Err` or `result.valueOrNull()`.

**Fix:** none for programs that built, bar the helpers above.

## 9. The one class left after `x is T` does not hold

Where a test `x is T` does not hold, a parameter or `val` of a sealed interface with one class left besides `T` has that class's type: in the `else`
of the `if`, in the rest of the block after an `if` that leaves where the test holds (`if (result is Err) return …`), and after a `when` whose
arms that leave are `is` arms with one class left beside them (`is Err -> return …`). `result.value` then builds without a `when`. With two or
more classes left, a nullable value or a `var`, the value keeps its type, as before.

A program that built sees one difference: in those places the value's type is the class, so a call with an extension or an overload written for
the class (`fun Square.label()` beside `fun Shape.label()`) now picks the class's, the more specific one, in compiled code and in `#` code alike.

**Fix:** none, unless the class's extension was not meant for that call: then call the interface's through a value of its type
(`val shape: Shape = s`).
