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
