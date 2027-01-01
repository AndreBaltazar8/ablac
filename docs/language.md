# The Abla language

This is the reference for the Abla language: what each construct means, its
rules, and the diagnostics you get when a rule is broken. The documentation
tests compile the examples and check what they print, except for a few short
excerpts that aren't complete programs.

Porting a program? See [Coming from C#](coming-from-csharp.md), [Coming from Rust](coming-from-rust.md), [Coming from Kotlin](coming-from-kotlin.md), [Coming from Go](coming-from-go.md), [Coming from Python](coming-from-python.md) or [Coming from JavaScript](coming-from-javascript.md).

Larger topics have their own pages:

- [ownership.md](ownership.md): who may change a value and who cleans it
  up (`var`/`own` parameters, `move`, resources, borrows, `Shared`, `Mutex`)
- [compile-time.md](compile-time.md): running code during compilation (`#`,
  `compile fun`, `compile val`, capabilities)
- [concurrency.md](concurrency.md): `defer`, generators, tasks and threads
- [regions.md](regions.md): scoped allocation with `region { ... }`
- [compiler-api.md](compiler-api.md) and [subparsers.md](subparsers.md):
  extending the compiler

Contents: [design rules](#design-rules) ·
[programs](#programs) · [lexical structure](#lexical-structure) ·
[values and variables](#values-and-variables) · [types](#types) ·
[functions](#functions) · [classes](#classes) ·
[delegated bindings](#delegated-bindings) ·
[overloads and operators](#overloads-and-operator-functions) ·
[expressions](#expressions-and-operators) ·
[control flow](#control-flow) · [ownership](#ownership-and-resources) ·
[regions](#scoped-allocation-regions) · [memory](#memory-management) ·
[compile time](#compile-time-execution) ·
[transactions](#transactions) · [modules](#modules-and-imports) ·
[annotations](#annotations) ·
[GPU kernels](#gpu-kernels) ·
[trusted and native code](#trusted-native-implementations)

## Design rules

1. Compile time and runtime use the same language and library model.
2. Compile-time effects are explicit at the call site with `#`.
3. Source is expression-oriented and semicolons are optional.
4. Diagnostics identify a source span and explain the expected construct.
5. The compiler output and module graph are deterministic.
6. Native access is capability-based and isolated in declared modules.
7. Compiler reflection uses stable handles rather than mutable implementation
   objects.

## Programs

A program is a module with a `fun main`. `main` takes no parameters
(`main.parameters` otherwise): the arguments come from `processArgument(index)`,
index 0 the first, and `processArgumentCount()` in `abla/process/arguments`. An
`int` result sets the process exit status. A `void` result gives status 0.
If you omit the result type, Abla infers it. For example, when `count()`
returns 7, `fun main { count() }` exits with 7 and
`fun main: void { count() }` discards the call's result and exits with 0. On Linux and macOS, the shell
sees only the low eight bits (0–255), so returning 256 means success (0)
and returning -1 gives 255. Printing comes from the
standard library's `abla/io`:

```abla
import "abla/io"

fun main: int {
    println("Hello, world!")
    3
}
// output:
// Hello, world!
// exit: 3
```

- `ablac build hello.ab -o hello` builds an executable; `ablac run hello.ab`
  compiles and runs it in one step ([toolchain.md](toolchain.md)).
- A module without `main` can't be built on its own (`E_NO_MAIN`); it is
  imported by others.
- Command-line arguments come from `abla/process`
  (`processArgumentCount()`, `processArgument(i)`).
- `exit(code)` from `abla/process/exit` ends the program immediately.
  `panic(message)` prints the message and exits with
  status 101. In a plain native executable a direct call in your code
  also prints its location, for example `at app.ab:5:17`, when available.
  This is a single line. For a [stack trace](debugging.md),
  build with `--backtrace` or debug information (`-g`, on by default for
  `build --fast`). The runtime panics the same way, with the reason, on a division
  by zero, an index out of bounds or, in a native executable, a stack
  overflow (`panic: stack overflow`).

```abla
import "abla/io"
import "abla/process/exit"

fun check(n: int): int {
    if (n < 0) panic("negative input: $n")
    n
}

fun main: int {
    println("${check(2)}")
    if (check(1) == 1) exit(7)
    0
}
// output:
// 2
// exit: 7
```

## Lexical structure

**Source and identifiers.** Source is UTF-8. Identifiers are ASCII letters,
digits and `_`, not starting with a digit. Unicode identifiers are reserved
for a later version.

**Comments.** `// to end of line` and `/* block */`. Block comments nest.

**Keywords.** These are reserved everywhere: `await`, `break`,
`class`, `compile`, `continue`, `defer`, `do`, `else`,
`extern`, `false`, `for`, `fun`, `generator`, `if`, `import`, `in`,
`interface`, `noescape`, `null`, `resource`, `return`, `task`, `thread`,
`true`, `trusted`, `until`, `val`, `var`, `when`, `while`, `yield`. These
are keywords only in one position and ordinary identifiers elsewhere:
`by` (after a binding's name), `own` and `const` (before a parameter name), `region`
(before `{`), `operator` (before `fun`), `type` (at the start of a
declaration), `move` (before `{`).

**Statements.** A newline ends a statement where a statement can end. `;`
separates statements explicitly and is never required. A line that starts
with a binary `+` or `-` followed by a space, or with `.`, continues the
expression on the line above:

```abla
import "abla/io"

fun main {
    val total = 1 +
        2
    val adjusted = 10
        - 4
    val prefix = "abcdef"
        .slice(0, 3)
    val x = 1; val y = 2
    println("$total $adjusted $prefix ${x + y}")
}
// output:
// 3 6 abc 3
```

A sign glued to a number at the start of a line (`-1`) begins a new
statement, so `if (found) return i` followed by `-1` on the next line returns
`-1` from the function rather than computing `i - 1`.

**Integer literals** are decimal, hexadecimal (`0x2a`) or octal (`0o600`),
with optional `_` separators (`1_000_000`, `0xFF_FF`, `0o7_55`). Octal digits
are `0` through `7`; `8`, `9`, and an empty `0o` or `0x` prefix are errors, and so is a literal larger than 18446744073709551615 (`E_PARSE_INTEGER_RANGE`; one above `9223372036854775807` is the `int` with those bits, which `u64(...)` reads as written). **Floating literals** need a fractional part or
an exponent (`1.5`, `2e3`, `1.25e-2`) and have type `f64`. A **character literal**
is one ASCII byte in single quotes (`'a'`, `'\n'`, `'\x41'`, `'\u{41}'`) and is an integer constant, the byte's value:
`'a'` is `97`, so `"abc"[1] == 'b'`, and it fits any integer type that holds it (`val c: u8 = 'z'`; `'\xFF'` is `255`, so `val b: i8 = '\xFF'` is `integer.narrowing`). It is written like a
string's escapes (`\n \r \t \b \0 \\ \' \"`, `\xHH` for any one byte, `\u` for a code point below 0x80); a `"` needs no escape in
it, and a `'` does. `''`, a literal of more than one character, a non-ASCII character (`'é'`: write the string `"é"`) and a
`\u` above 0x7f are errors (`E_PARSE_CHAR_EMPTY`, `E_PARSE_CHAR_LENGTH`, `E_PARSE_CHAR_NON_ASCII`), and so is one with no
closing quote on its line (`E_PARSE_CHAR_UNTERMINATED`). It works as a [`when`](#control-flow) arm, and a repeated value
(`'a'` after `97`) is `when.duplicate`.

**Strings** are written `"..."` and may span lines. They hold bytes, and
the source text is UTF-8. Escapes: `\n`, `\r`, `\t`, `\b`, `\0` (the zero
byte), `\"`, `\'`, `\\`, `\$`, `\xHH` (any one byte), and `\uXXXX` or `\u{H}`
to `\u{HHHHHH}` (a Unicode code point, stored as its UTF-8 bytes; surrogates
`D800`-`DFFF` and values above `10FFFF` aren't code points). Any other
backslash sequence is an error (`E_PARSE_INVALID_ESCAPE`): write `\\` for a
backslash. `$name` and `${expression}` insert values:

```abla
import "abla/io"

fun main {
    val name = "Abla"
    val count = 3
    println("$name has ${count + 1} letters")
    println("price: \$5, tab:\t|, hex: \x41, unicode: \u00e9 \u{1F600}")
    println("two
lines")
    println("con" + "cat")
}
// output:
// Abla has 4 letters
// price: $5, tab:	|, hex: A, unicode: é 😀
// two
// lines
// concat
```

`$name` takes the longest identifier after the `$` and nothing more, so
`"$a.b"` inserts `a` followed by the text `.b`; use `${a.b}` for a member.
A `$` that isn't followed by a letter, `_` or `{` is ordinary text (`"$5"`,
`"cost: $"`), and `\$` always is.

With `import "abla/io"`, `println(n)` writes exactly what `println("$n")` writes
for an integer or a `bool`. The same applies to `print`, which omits the newline.
For `f32` and `f64`, also import `"abla/float/text"`. The argument runs once.
This shorthand applies only to direct calls when no ordinary call matches.
Passing `println` as a function value still gives a function taking a string.

A template may insert strings, integers of any width (in decimal, a `u64`
unsigned), a `char` (as its character), a nominal scalar (as the value it
wraps), `bool`, and `f64`/`f32` (with `import "abla/float/text"`; without it
the error says so). Other types are `string.interpolation:<type>`.
A class that declares `: Text` is inserted as its `text()`: `"${p}"` is
`p.text()`. `Text` is `interface Text { fun text(): string }`, declared by
`import "abla/text/render"`, and it is opt-in: a class with a `text()` method that
does not declare it is still `string.interpolation:<class>`, and the help says
how to implement it (the editor offers the fix). A class gets it by `: Text`, by
`extend C : Text` with `fun C.text(): string`, or through an interface that
extends `Text`; generic code can require it (`fun <T: Text> show(v: T)`). A
resource class can't implement it (a resource class doesn't conform to a plain
interface): write `${r.text()}` there. Enums, nominal scalars and the built-in
types are inserted as above, and a primitive is not a `Text`. With
`import "abla/text/render"`, `println(value)` and `print(value)` take a `Text` too
(they write what the template would; a string and a call with no argument
still go to `abla/io`'s, which the program imports as well).
See [print your own values](tour/04-classes.md#print-your-own-values)
for a runnable template example, and the [text reference](stdlib/text.md#display-a-class-as-text)
for a native console example.

A nullable value must be checked for `null` first
(`string.interpolation:nullable:...`). A template made only of literal text
and top-level `val`s holding such strings is folded into one constant at
compile time.

When a known non-printable value is passed to an expression-bodied helper
that unconditionally interpolates its `any` parameter, the call is rejected.
Such helpers accept nullable printable values, writing `null` for null. In
`$mvcview`, use `{node value}` for an `MvcHtml` child.

When an unsupported value has already been erased to `any`, native interpolation
panics with its runtime tag; WebAssembly traps without a message. An `f32` or
`f64` erased to `any` keeps its float kind and interpolates as it would typed
(`1.5`, `NaN`, `-Infinity`). A program that erases floats and interpolates an
`any` gets the float formatter; others build without it. Equality through
`any` compares a value's kind as well as its bits: a boxed float never equals an
integer, an `f32` never equals an `f64`, and two function values are equal only
when they call the same function. Two floats of one kind compare as typed `==`
does: a `NaN` equals nothing and `0.0` equals `-0.0`. A float on the other side
of `==`, `!=` or a `when` case is boxed before it is compared, so the answer is
the same as between two erased values: an erased `0` is not `0.0`, an erased
string is not either, and a float literal is an `f64` there, so an erased `f32`
equals `f32(1.5)` and not `1.5`.

### Raw text blocks

Triple quotes write a raw string. Backslashes, `$`, braces and one or two
quotes are literal; there are no escapes or interpolation. A triple quote
ends the block, so concatenate another string to include three quotes or a
computed value.

```abla
val one = """a "quote", $HOME and \n"""
val two = """
    first line
      second line
    """
// one is: a "quote", $HOME and \n
// two is: first line\n  second line
```

A single-line block starts and ends on the same line, without indentation
processing. `""""""` is empty. For a multiline block, only spaces or tabs may
follow the opener on its line. The closer sits on its own line: the exact
spaces and tabs before it are removed from each nonblank content line. A
nonblank line that lacks that prefix is an error at that line. A whitespace-only
line is permitted even when shorter or differently indented; if it lacks the
prefix, it becomes empty. If it has the prefix, extra whitespace is preserved.

The newline after the opener and the newline before the closer are excluded;
add an empty last line for a trailing newline. CRLF is normalized to LF in a
multiline block. Other bytes are preserved, and a zero-indented closer strips
nothing. Use ordinary strings and `+` for values, escapes, or a literal
`"""` sequence. Raw blocks can occur inside `${...}` in ordinary strings.


## Values and variables

`val` declares a binding that is assigned once; `var` one that can be
reassigned. The type comes from the initializer unless you write it:

```abla
import "abla/io"

val greeting = "hello"
var visits = 0

fun visit(): void {
    visits += 1
    return
}

fun main {
    val limit: int = 3
    var answer: int
    if (limit > 2) answer = 42 else answer = 0
    visit()
    visit()
    println("$greeting $visits $answer")
}
// output:
// hello 2 42
```

- A typed local `var` may be declared without a value (`var answer: int`).
  Every path must then assign it before it is read. An untyped declaration
  without a value (`local.uninitialized-type`) and a `val` without a value
  (`local.uninitialized-val`) are rejected.
- Assigning a `val` is `assignment.immutable` (`global.immutable` at the
  top level); assigning a `val` property is `field.immutable`.
- Top-level `val`/`var` are initialized before `main` runs, in dependency
  order: a global whose initializer reads another global, directly or
  through the functions and methods it calls, in this module or another, is
  initialized after it. Otherwise globals keep declaration order: each one
  is initialized in its turn, right after the globals it needs that aren't
  initialized yet (earliest declared first). A global whose initializer
  calls into the standard library still goes before the globals declared
  after it, so `val seen = items.size` declared after `val filled = fill()`
  sees what `fill()` appended. A
  cycle (`val a = b + 1` with `val b = a + 1`, also through functions or
  across modules) is a compile error, `global.initialization-cycle:a->b->a`,
  at run time and under `#` alike, so no initializer can see a global that
  isn't initialized yet. Code in a lambda counts for the initializer it is
  written in, since it may run there. `nativeFunctionAddress(f)` among the
  words of a static table (`nativeStaticU32s` and its kin) is the one name
  that isn't a read: the table holds the address and runs nothing.
- A local lives from its declaration to the end of its block. A local in a
  nested block may shadow an outer local, a parameter or a field; the outer
  one is visible again after the block, including to closures that captured
  it. A parameter or local always shadows a global of its name, of this
  module or any other: the standard library's `cell` parameter stays itself
  in a program with a global `val cell`.
- Two locals of one block can't share a name (`local.duplicate`), and a
  function's or lambda's body can't redeclare one of its parameters
  (`local.shadows-parameter`).

```abla
import "abla/io"

val greeting = "$salutation, $name"   // initialized after both
val salutation = "Hello"
val name = pick()
fun pick(): string = names[1]          // `name` needs `names` first
val names = ["Ada", "Grace"]

fun main {
    println(greeting)
}
// output:
// Hello, Grace
```

```abla error
val a = b + 1
val b = twice(a)
fun twice(n: int): int = n * 2
fun main: int = a
// error: global.initialization-cycle:a->b->a
```

```abla
import "abla/io"

fun scaled(width: int, flag: bool): int {
    var result = width
    if (flag) {
        val flag = 2          // shadows the parameter inside this block
        result = width * flag
    }
    if (flag) result else 0   // the parameter again
}

fun main {
    println("${scaled(21, true)}")
}
// output:
// 42
```

## Types

| Type | Values |
|---|---|
| `bool` | `true`, `false` |
| `i8`, `i16`, `i32`, `i64` | signed integers; `int` is `i64` |
| `u8`, `u16`, `u32`, `u64` | unsigned integers |
| `uint256` | unsigned 256 bits, with [`abla/uint256`](stdlib/uint256.md) |
| `int256` | signed 256 bits, with [`abla/int256`](stdlib/int256.md) |
| `uint128` | unsigned 128 bits, with [`abla/uint128`](stdlib/uint128.md) |
| `int128` | signed 128 bits, with [`abla/int128`](stdlib/int128.md) |
| `f32`, `f64` | IEEE floating point; a literal is `f64` unless its context wants `f32` |
| `char` | a byte-sized character code |
| `string` | immutable UTF-8 text, indexed by byte |
| `array<T>` | a growable sequence |
| `Map<K, V>` | a hash map with `string`, `int` or enum keys |
| `T?` | `T` or `null` |
| `(A, B) -> R` | a function; see [functions](#functions) |
| `void` | no value: the type of an empty block |
| `never` | no value ever: the type of a call that doesn't return |
| `any` | any value (used by low-level code) |
| `T*` | a native pointer, only in [trusted code](#trusted-native-implementations) |

Classes, interfaces and nominal `type`s add named types, and the standard
library adds `Task<T>`, `Thread<T>`, `Generator<T>`, `Cell<T>`, `Shared<T>`,
`Weak<T>`, `Mutex<T>` and `Borrow<T>`.

### Integers

Arithmetic and bitwise operators require both operands to have the same
integer type. Fixed-width `+`, `-` and `*` wrap around at their width;
division rounds toward zero and `%` takes the sign of the dividend. To mix
widths, convert explicitly with the type's name: `u32(value)`, `i16(value)`.
Narrowing keeps the low bits; widening sign-extends a signed source and
zero-extends an unsigned one. No conversion allocates.
For `int`, import [`abla/integer`](stdlib/numbers.md#ablainteger) to use `addChecked`, `subChecked` and `mulChecked`, which return `null` on overflow.

```abla
import "abla/io"

fun main {
    val small = u8(250) + u8(10)
    println("$small ${i8(200)} ${u32(-1)}")
    println("${-7 / 2} ${-7 % 3} ${9223372036854775807 + 1}")
    println("${1 << 4} ${-8 >> 1} ${-8 >>> 60} ${5 & 3} ${5 | 3} ${5 ^ 3} ${~0}")
}
// output:
// 4 -56 4294967295
// -3 -1 -9223372036854775808
// 16 -4 15 1 7 6 -1
```

- Division by zero panics with `division by zero`, and `%` with a zero divisor
  panics with `remainder by zero` (exit status
  101, like [`panic`](#programs)); under `#` it is the compile-time error
  `E_EVAL_DIVISION_BY_ZERO`. A divisor that is always zero (a `0` literal, or
  a constant expression or top-level `val` that comes to 0) is the error
  `division.zero`. The one quotient too large for its type, the smallest
  signed value divided by `-1`, wraps to itself, and its remainder is 0.
  Unsigned types divide unsigned. The same holds at every width and at
  compile time.

```abla
import "abla/io"

fun main {
    val smallest = -9223372036854775807 - 1
    println("${smallest / -1} ${smallest % -1} ${i8(-128) / i8(-1)}")
    val none = smallest - smallest
    println("${7 / none}")      // panic: division by zero
}
// output:
// -9223372036854775808 0 -128
// exit: 101
```

- `>>` is arithmetic for signed types and logical for unsigned ones; `>>>`
  is always logical. A shift count may have any integer type. A count that
  is negative or at least the width gives zero.
- Mixing types (`f64 + int`, `string + int`) is `arithmetic.type`. Mixing
  bit-operation types is `bitwise.type`.
- The wide types `uint256`, `int256`, `uint128` and `int128` follow the same rules
  at their width (division by zero, the smallest signed value divided by `-1`,
  shift counts, `>>` arithmetic for the signed ones) and at compile time. Each is
  used after importing its module (`wideint.import` otherwise). They have no
  literals: a value comes from a conversion with the type's name (`int128(-7)`) or from text or
  bytes. Comparing one with an `int`
  is `comparison.type` and mixing two of them in arithmetic is `arithmetic.type`;
  none is a `Map` key (`map.key-type`) or a `when` subject (`secret.when`), and an
  `@export` function can't use one in its signature (`simd.export`). See [numbers](stdlib/numbers.md).

- An `int` where a narrower integer type (`u8`, `i32`, `char`, ...) is wanted is
  `integer.narrowing`: an argument of a function, method or constructor, and
  also an initializer of a declared local, an assignment to a `var`, a field or
  an element, an element of an array literal, and a result (`return` or an
  expression body). Write `u8(value)` to keep the low bits. An integer literal
  that fits needs no conversion (`take(200)`, `val a: u8 = 255`), nor does an
  `if` or `when` whose results all are such literals, or a block that ends in
  one (a function body `{ log(x); 0 }` returning `u32`); one that does not fit
  (`val a: u8 = 256`) is the error. A lambda's body is such a place when the
  expected function type names the result: `take({ x -> 0 })` against
  `(int) -> u32` is a `(int) -> u32`; a body that is an int value
  (`{ x -> x }`) is still a function of another type, refused.
- An integer literal beside an integer narrower than `int` (or a `u64`) takes its type in `+ - * / % & | ^` and in an array literal: `b + 1` for a `u8` is a `u8`
  and wraps at 8 bits like `b + b` (`250 + 10` is 4), `[b, 1]` is an `array<u8>`, and a `u64` is wanted by `take(5)` and `val x: u64 = 5`. It must fit, as an argument must
  (`b + 300` is `integer.narrowing`). A narrower integer (`i8`, `u8`, `i16`, `u16`, `i32`, `u32`) beside an `int` that is no literal is widened to `int` in
  `+ - * / % & | ^`: `b + n` is an `int` (it does not wrap at 8 bits as `b + b` does), as an `int` argument takes a `u8` as it is. Only to `int`: a `u64` is not widened
  (`arithmetic.type`: write the conversion), nor is one narrow type to another (`u8 + u16`), and `val c: u8 = b + n` is `integer.narrowing`. The widening is in
  operators only: an array literal of a `u8` and an `int` (`[b, n]`) does not widen (write `[int(b), n]`).

### Floating point

`f64` is the default. A number converts to another type of number by the type's name, as an integer does to
another width: `f64(n)` and `f32(n)` for an integer or the other float (the nearest value, ties to even), and `int(x)`, `u8(x)`, `i32(x)` and
the rest for a float. A float to an integer truncates toward zero and saturates at the integer type's ends, and NaN is 0, the same on every
target and at compile time (`u8(300.0)` is 255, `int(-2.9)` is -2, `i32(1e30)` is 2147483647); an integer to an integer wraps (`u8(300)` is 44),
and so does nothing else. Text, a `bool` or an array is no number to convert (`type.constructor-argument`). `abla/float` has the same
conversions as functions (`f64FromInt`, `f64ToInt`, `f32FromInt`, `f32ToInt`, `f64ToF32`, `f32ToF64`, ...) and converts to and from bit
patterns. `abla/math` has `sqrt`, `pow`, `sin`, `floor`, `mathPi` and the
rest. `abla/float/text` prints shortest round-trip text and is needed to
put a float in a template:

```abla
import "abla/io"
import "abla/float"
import "abla/float/text"
import "abla/math"

fun main {
    val r = 2.5
    val area = mathPi * r * r
    println(f64Text(area))
    println("${f64ToInt(floor(area))} ${f64FromInt(3) / 2.0}")
    val small: f32 = 0.1
    println(f64Text(f32ToF64(small)))
    println("$small ${small * 2.5} ${sqrt(small) < 1.0}")
}
// output:
// 19.634954084936208
// 19 1.5
// 0.10000000149011612
// 0.10000000149011612 0.25 true
```

A float literal takes `f32` where the context wants one: a declared type (a
local, a global, a field, a parameter and its default, a result, an array's
elements, a store into any of these) or an `f32` on the other side of an
operator (`a * 2.0`, `1.0 < a`). Arithmetic over nothing but literals takes it
as a whole (`val third: f32 = 1.0 / 3.0`). The value is the `f32` nearest the
digits themselves, not the nearest `f32` to the nearest `f64`, and a literal
past the largest `f32` is `float.f32-range`. One too small for any `f32` is
zero. Nothing else converts: an `f64` variable where an `f32` is wanted stays an
error (`local.initializer`, `arithmetic.type`, `array.element-type`), and so
does `a * 2` with an integer. Literal cases of a `when` over an `f32` take
their width from the subject, as operands of `==` do.

Both operands of float arithmetic must have the same width. In a template an
`f32` is written as the `f64` of the same value, so `0.1` as an `f32` reads
`0.10000000149011612`. A float to
integer conversion (`f64ToInt`, `f32ToInt`, `f32ToI32`, `f32ToU32`) truncates toward zero
and saturates: a value beyond the integer type gives its smallest or largest
value, and NaN gives 0, on every target. Floats work at compile time too, with
identical results. The sign and payload bits of a NaN produced by arithmetic
are unspecified and may differ between compile time and run time.

### Strings

A `string` is immutable UTF-8. `size` is its length in bytes; `text[i]` is
the byte at `i` as an `int`. `text.slice(begin, end)` copies bytes up to
but excluding `end`. `text.slice(begin)` uses the string's size as the end
and evaluates the receiver and start once each. `+` concatenates two strings. `for (b in text)` iterates over the bytes,
each an `int`, so `"$b"` is a number and not the character: copy text with `slice`. An
index or a range outside the string panics, like an array index
(`slice 3..10 out of bounds for string of size 5`).
`text.getOrNull(i)` from `abla/text` returns `null` on an invalid byte index.
`<`, `<=`, `>` and `>=` compare strings byte by byte (lexicographically, so a prefix comes first and
`"Z" < "a"`), the same at run time and at compile time:

```abla
import "abla/io"

fun main {
    println("${"apple" < "banana"} ${"app" < "apple"} ${"Zebra" < "apple"} ${"b" >= "b"}")
}
// output:
// true true true true
```

`abla/text` adds the usual helpers (`split`, `trim`, `startsWith`,
`indexOf`, `replace`, ...) and code-point access; see
[standard-library.md](standard-library.md).

### Arrays

```abla
import "abla/io"

fun main {
    val words = ["a", "b"]
    words.append("c")
    val grid = filledArray(3, 0)
    grid[1] = 5
    println("${words.size} ${grid[1]} ${grid.size}")
    words.truncate(1)
    println("${words.size} ${words[0]}")
    words.clear()
    val empty: array<int> = []
    println("${words.size} ${empty.size}")
}
// output:
// 3 5 3
// 1 a
// 0 0
```

- An array literal takes the type expected of it: a typed local or
  top-level value, a function's result or `return`, an argument of a
  top-level function or constructor, or a store into a receiver of known
  type (`xs.append(v)`, `xs[i] = v`, `m.set(k, v)`, `x = v`, `o.field = v`,
  a method's argument), declared or inferred: `val rows = makeRows()` then
  `rows.append([null])` makes `[null]` the element type `makeRows` gives
  `rows`. That type's element type flows into
  nested literals and lambdas, and `null` fits a `T?` element
  (`val rows: array<array<int?>> = [[1, null], []]`). Without such a type,
  the elements must share one, `[]` and `null` taking the others'
  (`[[1], []]` is an `array<array<int>>`, `["x", null]` an
  `array<string?>`); otherwise it is `array.element-type`.
- An empty literal needs an expected type, or names it: `array<int>()` is
  `[]` as an `array<int>`, usable wherever an expression goes
  (`val names = array<string>()`, `total(array<int>())`).
- `reserve(n)` makes room for at least `n` elements in total. Smaller requests leave the capacity alone. The size and contents stay the same. A count outside `0..72057594037927935` panics.
- `append(value)` adds at the end, `truncate(n)` keeps the first `n`
  elements (all of them when `n` is at least the size), `clear()` removes
  all, and `filledArray(count, value)` creates a filled array.
- Reading or writing outside the array panics (exit status 101) with the
  reason, such as `index 5 out of bounds for array of size 3`; so do a
  negative count to `truncate` (`truncate to a negative size (-1)`) and to
  `filledArray` (`filledArray with a negative size (-2)`). Under `#`
  the same text is a compile-time error (`E_EVAL_OUT_OF_BOUNDS`). The same
  holds for a string index or slice. Default native executables also print
  the source location of an out-of-bounds array access or string index
  when available (for example, `at app.ab:5:17`).
- Changing an array you received as a parameter needs a `var` parameter
  ([ownership.md](ownership.md#parameters-borrow-var-and-own)). An array of
  resources owns its elements.
- `isEmpty()` and `isNotEmpty()` (on arrays, strings and maps: `size == 0` and `size > 0`) and `first()` and `last()` (the
  element, or `null` when the array is empty) need no import. For numbers, booleans, enums and strings,
  `first` and `last` return [optional values you can keep](stdlib/arrays.md#read-the-ends-when-present).
  They lend objects, nested arrays and resources:
  a resource stays in the array (`takeAt(0)` moves one out, and `removeLast()` of abla/array), and the array can't change while the element is
  used. The element of an object is read-only through the result; change it through its index (`xs[xs.size - 1].count = 3`).
  `any` and `all` of abla/array (a test, tried on each element until one decides: they look at resources without moving
  them) and its `contains` need no import either. `contains` is written for integers, floats, `bool` and `string` only: `==` on an object is identity, so there is
  no `contains` for them (`xs.any { x -> x.id == 3 }` says what is meant).

```abla
import "abla/array"
import "abla/io"

fun main {
    val words = ["ada", "alan", "grace"]
    val none: array<string> = []
    println("${words.isEmpty()} ${none.isEmpty()} ${words.first() ?? "-"} ${words.last() ?? "-"} ${none.last() ?? "-"}")
    println("${words.contains("alan")} ${words.any { w -> w.size > 4 }} ${words.all { w -> w.size > 4 }}")
}
// output:
// false true ada grace -
// true true false
```

```abla
import "abla/io"

fun makeRows() {
    val rows: array<array<string?>> = []
    rows
}

fun main {
    val rows = makeRows()         // inferred: array<array<string?>>
    rows.append([null])           // an array<string?>
    rows.append([null, "b"])
    println("${rows.size} ${rows[0][0] == null} ${rows[1].size}")
}
// output:
// 2 true 2
```

An empty `[]` with no type written takes one from where it goes (`val none: array<string> = []`, an argument, a field) or, for a
local (`val out = []`), from its first `append`: `out.append("x")` makes it an `array<string>`, and the elements read, loop and map
with that type from there on, as a `Map()` local's do after its first `set`. Before that first append (or in a lambda made before
it) the element type is still unknown, so `out[0]` is a type error there; a value of another type after it is `append.value`. A first
append of `null` or `[]` gives no type: the local stays as it was.

```abla
import "abla/io"

fun main {
    val xs = [1, 2, 3]
    xs.truncate(10)          // keeps all three
    println("${xs.size}")
    println("${xs[5]}")      // panics: index 5 out of bounds for array of size 3
}
// output:
// 3
// exit: 101
```

The reason goes to standard error: `panic: index 5 out of bounds for array
of size 3`.

`array.getOrNull(i)` from `abla/array` borrows the
element like ordinary indexing. It returns `null` for a negative index or
one at or beyond the array size. A stored `null` gives the same result.

### Maps

To group by several fields, use a single unambiguous key. For example,
concatenate a fixed-width ISO date (`YYYY-MM-DD`) with the shop name.
The first ten bytes always identify the date, even if the shop name
contains digits or hyphens.

`Map<K, V>` is a built-in hash map with `string`, `int` or enum keys. Its type
must be declared where it is created, or named by the constructor:
`Map<string, int>()` is `Map()` as a `Map<string, int>`:

```abla
import "abla/io"

fun main {
    val ages: Map<string, int> = Map()
    ages.set("ada", 36)
    ages.set("alan", 41)
    val age = ages.get("ada")              // int?
    if (age != null) println("ada is $age")
    println("${ages.has("alan")} ${ages.remove("alan")} ${ages.size}")
    for (name in ages.keys()) println("key $name")
}
// output:
// ada is 36
// true true 1
// key ada
```

`set` gives back the value it stored, where the value is used. So an entry can be made the first time its key comes up:

```abla
import "abla/io"

class Stats(var files: int = 0, var bytes: int = 0)

fun main {
    val totals = Map<string, Stats>()
    for (size in [10, 32]) {
        val stats = totals.get("txt") ?? totals.set("txt", Stats())
        stats.files += 1
        stats.bytes += size
    }
    val txt = totals.get("txt") ?? return
    println("${txt.files} files, ${txt.bytes} bytes")
}
// output:
// 2 files, 42 bytes
```

As the last statement of a body without a declared result type, or of one declared `void`, `set` gives nothing, and so does a
`return m.set(k, v)` there. In `fun f() = m.set(k, v)`, which has no body, the value is used. A map of resources owns what it
stores, so there `set` never gives the value back.

For a `Map<K, int>`, `counts.addTo(key, delta)` adds an `int` and returns `void`.
A missing key starts at zero and is inserted even when `delta` is zero. An
existing key keeps its place. The sum wraps just like ordinary `int` addition.
Use `counts.addTo(word, 1)` to count each word as it arrives.

`get` returns `V?`; `isEmpty()` and `isNotEmpty()` need no import; `import "abla/map"` adds
`getOrDefault(key, fallback)` for values that are integers, floats, `bool` or `string` (`m.get(key) ?? fallback` for others); `remove` returns whether the key was present; `keys()`
and `values()` return arrays in insertion order; `clear()` empties the map.
The objects in `values()` still belong to the map, so a function can't return `m.values()` of its own map: append each value to a new array and return that.
For a large read-only loop, take `keys()` and `values()` once each without changing the map between calls, then read both arrays at the same index to avoid allocating a `MapEntry` for every pair.
A `Map()` with no type takes one from where it goes (`val m: Map<string, int> = Map()`, an argument, a field) or, for a local
(`var seen = Map()`), from its first `set` or `addTo`. For example, `seen.set("a", true)` makes it a `Map<string, bool>`. Reading one before
anything types it is `map.untyped` (write `Map<string, int>()`), other key types (a class, `bool`, a float, another integer type) are
`map.key-type`, and a constructor type that isn't `Map<K, V>` is `map.type`.

For objects with mutable fields, `entries()` would give each object a second
owner. Read the values one at a time instead.

```abla
import "abla/io"

class Counter(var hits: int)

fun main {
    val counts = Map<string, Counter>()
    counts.set("home", Counter(3))
    for (page in counts.keys()) {
        val counter = counts.get(page) ?? continue
        println("$page ${counter.hits}")
    }
}
// output:
// home 3
```

### Nullable types

`T?` holds a `T` or `null`. A nullable value can't be used as a `T` until
the compiler can see it isn't `null`. Checking a local variable or parameter
narrows it on the path where the check holds, and after an `if` whose
branch leaves the block (`return`, `break`, `continue`, or a call of type
`never` such as `panic(…)`, alone or ending the branch's block):

```abla
import "abla/io"

class Node(val value: int, val next: Node?)

fun describe(node: Node?): string {
    if (node == null) return "missing"
    "found ${node.value}"            // `node` is a Node here
}

fun sum(start: Node?): int {
    var total = 0
    var current = start
    while (current != null) {
        total += current.value
        current = current.next       // the loop tests the new value again
    }
    total
}

fun main {
    val list = Node(1, Node(2, Node(3, null)))
    println(describe(list.next))
    println(describe(null))
    println("${sum(list)}")
}
// output:
// found 2
// missing
// 6
```

- `x != null` and `null != x` narrow the true branch; `==` narrows the false
  branch. `!`, and the guaranteed paths of `&&` and `||`, carry the facts
  through.
- A checked local `var` still accepts `null`. After assigning a
  possibly null value, moving the value or passing it as a `var` argument,
  check again. Assigning a non-null value establishes the same fact as a check.
  A loop must establish it on every trip. Only paths that reach the read count.
- An existing use that accepts the nullable type keeps it (including overload
  selection and the inferred type of `val row = r`), but a copy of a checked
  value can itself be read as non-null where required.
- If a closure or worker can reassign the variable, or you read a field or
  global, copy it into a `val` first and check the copy. For a resource or
  another value with a single owner, use the ownership rules below.
- Using a nullable value as non-null is an error that names the type, such
  as `member:nullable:Node.value` or `arithmetic.type@..:nullable:i64:i64`.
- In a `when` whose subject is a nullable local or parameter, the arms after
  a `null ->` arm see the non-null type. An `is T ->` arm sees it as `T`
  wherever it stands, and an arm shared by `is` patterns only
  (`is A, is B -> ...`) sees the non-null type.
- `a?.b` and `a ?? b` handle a nullable value in one expression; see
  [null-safe operators](#null-safe-operators).

For example (an arm sharing the `null` arm's body, as in `"b", null -> ...`,
is not narrowed):

```abla
import "abla/io"

fun label(name: string?): string = when (name) {
    null -> "nobody"
    else -> "${name.size} letters"
}

fun main {
    println("${label(null)}, ${label("Ada")}")
}
// output:
// nobody, 3 letters
```

### Null-safe operators

`a?.b` reads `b` from `a` only when `a` isn't `null`, and is `null`
otherwise. `a ?? b` is `a`'s value when it isn't `null`, and `b` otherwise:

```abla
import "abla/io"

class Node(val value: int, val next: Node?, val name: string?)

fun Node.plus(n: int): int = this.value + n

fun second(list: Node?): int = list?.next?.value ?? 0

fun firstValue(node: Node?): int {
    val value = node?.value ?? return -1   // leave the function on null
    value * 10
}

fun main {
    val list = Node(1, Node(2, null, "two"), null)
    val none: Node? = null
    println("${second(list)} ${second(none)}")
    println("${list.next?.name?.size ?? 0} ${list.name ?? "anonymous"}")
    println("${none?.plus(5) ?? -1} ${firstValue(list)} ${firstValue(none)}")
}
// output:
// 2 0
// 3 anonymous
// -1 10 -1
```

- After `?.`, the rest of the postfix chain (member reads, calls, indexing,
  further `?.`) runs only when the receiver isn't `null`, and the whole chain
  is `null` otherwise: `a?.b.c` is `a.b.c` or `null`, and a skipped call
  evaluates none of its arguments. Parentheses end the chain: `(a?.b).c`
  reads `c` from a nullable value, which is `member:nullable:...`.
- The type of `a?.chain` is the chain's type made nullable; a chain ending in
  a `void` call is a `void` statement (`node?.close()`).
- `a ?? b` evaluates `b` only when `a` is `null`. Its type is `a`'s non-null
  type when `b` has that type, and nullable when `b` is nullable or `null`.
  `b` must have `a`'s type (`null-default.type:<T>:<U>`); an integer literal
  is an `int`, so write `i32(0)` for an `i32` default.
- `??` groups to the right (`a ?? b ?? c` is `a ?? (b ?? c)`). It binds more
  loosely than arithmetic and ranges and more tightly than comparisons:
  `a ?? 1 + 2` is `a ?? (1 + 2)`, and `a ?? 0 < n` is `(a ?? 0) < n`.
- The right side of `??` may be `return`, `break` or `continue` (also
  `break@label` / `continue@label`), which leave as an `if` branch does:
  `val x = y ?? return`.
  With `import "abla/integer"`, `numbers.append(text.parseInt() ?? continue)`
  appends only valid integers. If parsing returns `null`, `continue` skips
  the append and any remaining statements in that iteration.
- Each side is evaluated at most once, left to right. The left side must be
  able to be `null`: `?.` on a value that can't be is `safe-call.non-null:<T>`
  (use `.`), and `??` after one is `null-default.non-null:<T>`.
- A line may start with `?.` or `??`, continuing the expression above.
- `a?.b` is not a place: `a?.b = x` is `E_PARSE_ASSIGNMENT_TARGET`. Check
  `a != null` on a `val`, then assign through `.`.
  A call may change its receiver: `a[0]?.append(x)` is allowed where
  `a[0].append(x)` is.
- Ownership: `a ?? b` hands `a`'s value on, so a resource on the left must be
  given away, as `move(t) ?? Ticket(0)` (`ownership.move-required` otherwise).
  `a?.b` reads through a parameter or a `val` in place; any other receiver (a
  call's result, a `var`, a field) is read once into a hidden `val`, so a
  fresh resource is dropped after the chain, and a resource in a `var` or a
  field can't be the receiver.
- Both behave the same at compile time.

```abla error
fun main {
    val count = 3
    val shown = count ?? 0
}
// error: null-default.non-null:i64
```

### Nominal types

`type Name = underlying` declares a distinct name for a primitive type. It
costs nothing at run time, but the compiler keeps the two apart:

```abla
import "abla/io"

type UserId = int

fun UserId.next(): UserId = UserId(this + 1)
fun idNumber(id: UserId): int = id

fun main {
    val id = UserId(41)
    val raw: int = id
    println("user ${idNumber(id.next())} $id")
    println("${raw + 1}")
}
// output:
// user 42 41
// 42
```

- `UserId(41)` converts an `int` to a `UserId`. An `int` is not accepted
  where a `UserId` is required (`function.argument:...:UserId:i64`).
- The other direction is implicit: a `UserId` is accepted where an `int` is,
  as an argument, a typed local, a result, an operand, an index or in a string
  template. Arithmetic produces the underlying type, so wrapping the result is
  explicit.
- Inside an extension of a nominal type, `this` is the underlying value.
- `type` is a keyword only at the start of a declaration.

### Enums

`enum Name { A, B = 5, C }` declares a nominal integer type (see above) with its variants as constants. A variant has the number
written after `=`, or the previous variant's plus one (the first is 0). `enum Wire: i32 { ... }` picks the integer type (`i8`, `u8`,
`i16`, `u16`, `i32`, `u32`, `i64`, `u64`; `int` when none is written). Variants are separated by commas or new lines. Like `type`,
`enum` is a keyword only at the start of a declaration.

```abla
import "abla/io"

enum Button { Sm, Md = 5, Ghost, Danger }

fun Button.label(): string = when (this) {
    Button.Sm -> "small"
    Button.Md -> "medium"
    Button.Ghost, Button.Danger -> "other"
}

fun main {
    val b = Button.Ghost
    println("$b ${b.value} ${b.label()}")
    val read = Button.fromValue(5)
    if (read != null) println(read.label())
    println(if (Button.fromValue(4) == null) "none" else "some")
}
// output:
// Ghost 6 other
// medium
// none
```

- **No cost.** An enum value is its integer at run time, so it costs nothing, converts out as a nominal type does, and in an `extern`
  or `@export` signature is its integer type. Extension functions work on it, and `this` is the enum.
- **Variants.** `Button.Ghost` is the only way to write one. A number is not a `Button`: `Button(7)` is `enum.construct`, an `int` is
  not accepted where a `Button` is wanted, and `button == 5` is `enum.compare`. `==` and `!=` compare two values of one enum; `<` and
  the other orderings are `enum.order` (the order of the variants is not their meaning: compare `.value`s).
- **Names and numbers.** `"$b"` is the variant's name, `b.value` its number (of the enum's integer type), and `Button.fromValue(n)` the
  variant numbered `n`, or `null` (`n` is an integer of any width, read as an `int`: a `u64` above the largest `int` is read by its bits): a
  number from outside is checked where it arrives. A `u64` enum holds numbers up to 18446744073709551615 and an `i64` one the whole
  `i64` range.
- **`when`.** A `when` over an enum with an arm for every variant needs no `else`; leaving one out is `when.non-exhaustive`, which
  names the missing variants. A subject that can be `null` also needs a `null` arm. A variant written twice is `when.duplicate`.
- **Declaration checks.** Two variants with one number (`E_PARSE_ENUM_DUPLICATE_VALUE`, also when `= ` is left out and the previous
  plus one repeats a number), two with one name (`E_PARSE_ENUM_DUPLICATE_NAME`), a number the type does not hold, or a variant with no number after the
  largest one of its type (`E_PARSE_ENUM_RANGE`, which shows the number as written), a
  type that is no integer type (`E_PARSE_ENUM_UNDERLYING`), a number that is not an integer literal (`E_PARSE_ENUM_VALUE`), a variant
  with data (`E_PARSE_ENUM_VARIANT_DATA`: a variant with data is a class implementing a `sealed interface`), no variants
  (`E_PARSE_ENUM_EMPTY`) and a variant named `fromValue` (`E_PARSE_ENUM_VARIANT`) are errors.
- **Arithmetic.** An enum is a nominal integer: `Button.Sm + 1` is the `int` 1, as for any nominal type, and a `Button` is accepted
  where its integer type is wanted (`take(Button.Md)` for an `int` parameter). Use `fromValue` to go back.
- **Map keys.** An enum can be the key of a `Map`, a `Set` or `countBy`: `Map<Button, int>`. The map compares the variants' numbers, `keys()` and
  `entries()` give the variants back in insertion order, and a key of another enum or a plain `int` is an error.
- **Limits.** A variant carries no data. A value an `extern` function returns
  that is no variant is not checked: read it with `fromValue`.

```abla error
// error: when.non-exhaustive:Button
enum Button { Sm, Md, Ghost }

fun label(b: Button): string = when (b) {
    Button.Sm -> "small"
    Button.Md -> "medium"
}

fun main: int = label(Button.Sm).size
```

### Function types

`(A, B) -> R` is a function taking `A` and `B` and returning `R`;
`T.(A) -> R` is one with a receiver. Parameter modes are part of the type:
`(var: Counter) -> int` and `(own: Ticket) -> int` differ from
`(Counter) -> int`. `Fn`, `FnMut`, `FnOnce` and `FnNoEscape` describe what a
closure does with its captures
([ownership.md](ownership.md#closures-and-ownership)). Generic arguments are
written `Type<A, B>`.

A `?` at the end belongs to the result: `(int) -> int?` and `Fn(int) -> int?`
are functions whose result may be `null`. Put the function type in parentheses
when the function itself may be missing:

```abla
import "abla/io"

fun price(cents: int, discount: (Fn(int) -> int)?): int =
    if (discount == null) cents else discount(cents)

fun firstHit(ids: array<int>, find: Fn(int) -> string?): string {
    for (id in ids) {
        val name = find(id)
        if (name != null) return name
    }
    "none"
}

fun main {
    println(price(500, null))
    println(price(500, { cents -> cents - 100 }))
    println(firstHit([1, 2, 3], { id -> if (id == 2) "gear" else null }))
}
// output:
// 500
// 400
// gear
```

Besides the built-in types (`array`, `Map`, `Task`, `Shared`, the `Fn`
family and the others listed above), a program's own generic classes take
type arguments: `Box<int>` ([generics](#generics)).

### `void` and `never`

An empty block, and a `while` loop, have type `void`. A function whose
result type is `void` returns nothing. Its body may still end in an
assignment: an assignment's value is the assigned value, but in a `void`
function (or method, extension or lambda) a trailing assignment just ends the
body:

```abla
import "abla/io"

var count = 0

fun bump(): void {
    count = count + 1
}

fun main {
    bump()
    bump()
    println("$count")
}
// output:
// 2
```

A trailing call does the same: a `void` function (or method, extension, `compile fun`
or lambda) may end in a call whose value is dropped, so `fun note(): void { log.append(1) }`
and `fun run(): void { count() }` need no `return`, even when `count` returns an `int`. A body
that has no result type is not affected: it still takes the type of what it ends in.

Any other trailing expression with a value (`fun f(): void { 1 + 2 }`) is
`function.result:f:void:i64`; end such a body with `return`.

`never` is the type of an expression that can't complete, such as a call to
`exit` or `panic`, or a `while (true)` loop with no `break`. It fits
wherever a value is expected, so a diverging branch doesn't change the type
of an `if` or `when`. A function declared `never` must not be able to return
or fall through (`function.result:<name>:never:...`).

## Functions

```abla
import "abla/io"

fun area(width: int = 80, height: int = width / 2): int = width * height

fun describe(name: string, count: int): string {
    val plural = if (count == 1) "" else "s"
    "$count $name$plural"
}

fun greet {
    println("hello")
}

fun main {
    greet()
    println(describe("file", 2))
    println("${area()} ${area(height = 30)} ${area(height = 30, width = 100)}")
}
// output:
// hello
// 2 files
// 3200 2400 3000
```

- The body is a block, whose last expression is the result, or `= expression`.
  `return value` leaves early.
- A function with no parameters may omit `()`: `fun greet { ... }`,
  `fun main: int = 0`.
- The result type may be omitted: `fun inc(a: int) = a + 1` infers `int`
  from the body (joined with what its `return`s give), and callers use it as
  they would a declared one (below).
- Parameters may have defaults, which may refer to earlier parameters.
  Arguments may be passed by name after the positional ones, to functions,
  constructors, methods and extension functions. Each argument (and a method
  call's receiver, first) is evaluated once, in source order. A method's
  default reads the receiver's fields (an extension's through `this`), never
  a caller's variable of the same name. A named call by plain name in a method
  or extension function goes to the receiver's method when one has those
  parameters, as `this.name(...)` would; otherwise it goes to the top-level
  function. A default left out of a named call keeps its callee's meaning: the
  caller's locals and fields don't hide the globals and functions it names. Only
  a default that can't move out of the caller is `E_NAMED_ARGUMENT_HIDDEN`: one
  calling a constructor or foreign function that the caller's local or field
  hides, when its type has a type parameter no earlier parameter gives. Pass the
  argument. For overloaded named calls, the compiler first types supplied
  positional arguments in the caller's scope, then matches names and types
  against each candidate. A known receiver selects its class's method or
  extension, including that declaration's parameter order and defaults.
  Selection never evaluates arguments or defaults. Equal candidates remain
  `E_NAMED_ARGUMENT_TARGET`; if a type cannot yet be inferred before generic
  instantiation, it does not eliminate a candidate or justify a guess. Unknown, duplicate, out-of-order or
  missing required names are errors (`E_NAMED_ARGUMENT_UNKNOWN`,
  `_DUPLICATE`, `_ORDER`, `_REQUIRED`).
- Parameters borrow their arguments; `var` and `own` change that
  ([ownership.md](ownership.md#parameters-borrow-var-and-own)).
- Recursion is limited by the thread's stack. Running out of stack panics
  with `panic: stack overflow` on standard error and exit status 101:

```abla
import "abla/io"

fun depth(n: int): int {
    val local = [n, n + 1]
    if (n == 0) return local[0]
    local[1] + depth(n - 1) + local[0]
}

fun main: int {
    println("deep")
    depth(100000000) % 256   // panics: stack overflow
}
// output:
// deep
// exit: 101
```

An inferred result works the same for functions, methods, extensions and
compile funs, at runtime and under `#`:

```abla
import "abla/io"

fun sign(n: int) = if (n < 0) -1 else 1
class Counter(var count: int) {
    fun next() = count + 1
}
fun Counter.label() = "counter ${this.next()}"

fun main: int {
    val s = sign(-5)
    println("$s ${Counter(1).label()} ${#sign(3)}")
    s + 43
}
// output:
// -1 counter 2 1
// exit: 42
```

An inferred function can't call itself, directly or through other inferred
functions, because its type would depend on itself; declaring the result type
of one function in the cycle is enough:

```abla error
fun factorial(n: int) = if (n <= 1) 1 else n * factorial(n - 1)
fun main: int = factorial(5)
// error: function.result-cycle:factorial
// error: give it a result type
```

### Const parameters

A parameter marked `const` takes a value known where the function is called, and each distinct set of const
arguments gets the function a copy of its own, built with those values as constants: an `if` they decide keeps only
the branch it takes before the code is lowered, so a copy pays nothing for the choices its constants made.

```abla
import "abla/io"

fun scale(const factor: int, const negate: bool, x: int): int {
    if (negate) return -(x * factor)
    x * factor
}

fun scaleTwice(const factor: int, x: int): int = scale(factor, false, scale(factor, false, x))

fun main {
    println("${scale(3, false, 5)}")
    println("${scale(3, true, 5)}")
    println("${scaleTwice(2, 5)}")
}
// output:
// 15
// -15
// 20
```

- A const parameter is an `int` or a `bool` (`const.type`), without a default (`const.default`).
- Its argument is a literal of its type (`3`, `-1`, `true`; `true` for an `int` is `const.argument-type`) or a
  const parameter of the calling function, which is how `scaleTwice` passes `factor` on. Anything else, an
  expression, a local or an ordinary parameter, is `const.argument:<f>:<n>`. So a program's copies are finite:
  recursion that passes a const parameter on reuses its own copy, and recursion that would change it (`down(n - 1)`)
  is refused. A program gets at most 1024 copies in all (`const.copies`).
- An `if` is folded when its test is made of literals and const parameters with `!`, `&&`, `||`, `==`, `!=`, `<`,
  `<=`, `>` and `>=`. `&&` and `||` are decided from their left side, as they run: `if (fast && a[i] > 0)` folds
  when `fast` is false, but `if (a[i] > 0 && fast)` stays, since its left side runs first (and may stop the program
  with an index out of range).
- Only top-level functions take const parameters (`const.site`); such a function is not overloaded
  (`const.overloaded`), is called rather than used as a value (`const.function-value`), and its body doesn't
  declare a local, lambda parameter or loop variable named like one (`const.shadowed`).
- Each copy is named `<function>__abla_const_<argument>_…`, each argument in decimal (`m` before a negative one's
  digits) or `true`/`false`: `scale(3, false, x)` calls `scale__abla_const_3_false`, and `scale(-2, true, x)`
  `scale__abla_const_m2_true`. The name is stable, and in a program with const parameters no declaration's name
  may contain `__abla_const_` itself (`const.reserved`). It is what a `@kernel` function's copies are called in the PTX,
  so the host launches one by it: `device.launch("scaleBy__abla_const_3", …)`. Or a plain kernel calling the copy
  gives it an ordinary launch name:

```abla fragment
@kernel
fun scaleBy(const factor: int, x: KernelF32Buffer, y: KernelF32Buffer, n: int) {
    val i = kernelGlobalId()
    if (i < n) y.store(i, x.load(i) * f32FromInt(factor))
}

@kernel
fun scaleBy3(x: KernelF32Buffer, y: KernelF32Buffer, n: int) {
    scaleBy(3, x, y, n)   // launched as "scaleBy3"
}
```

A const function is checked once as written, its const parameters as ordinary ones, and its copies are built; the
function itself, and a `@kernel` one's annotation and `@launchBounds`, stay only for that check (its copies have them).
An `@export`, `@exportChecked` or `@exportLocal` stays on the function itself, which then takes its const parameters
as ordinary ones; its copies aren't exported.

### Extension functions

`fun Type.name(...)` adds a function that is called like a method. The
receiver may be any type: a class, a scalar, `array<int>`, `Map<string, int>`
or a nullable `string?`. A type of a module imported under an alias is
written as anywhere else: `fun geo.Square.label()` (and an extension field
`var geo.Square.tag: int = 0`) adds to that module's `Square`. Inside it,
`this` is the receiver, and the receiver's fields and methods are in scope
by name, as in a method:

```abla
import "abla/io"

class Point(val x: int, val y: int)

fun Point.length2(): int = x * x + y * y
fun int.isEven(): bool = this % 2 == 0
fun array<int>.total(): int {
    var sum = 0
    for (value in this) sum = sum + value
    sum
}

fun main {
    val values = [1, 2, 3]
    println("${Point(3, 4).length2()} ${10.isEven()} ${values.total()}")
}
// output:
// 25 true 6
```

An extension of an interface is found on every class that implements it, as
the interface's own members are: with `fun Shape.twice()`, `Square(2).twice()`
calls it with the square, and `Ok(1).isOk()` finds abla/result's
`fun <T> Result<T>.isOk()`. The more specific comes first: the class's own
method or extension of the name, then a direct interface's before an inherited
one's (`Solid: Shape`), and one written for an interface's instance
(`fun Holds<int>.describe()`) before the generic one.

### Extension fields

`var Type.name: T = default` adds a field to a class from outside it, as an
extension function adds a method. It is read and written like a declared
field, `p.label` and `p.label = "x"`, and inside the class's methods and
extension functions by name alone:

```abla
import "abla/io"

class Point(val x: int)

var Point.label: string = "none"
var Point.hits: int = this.x * 10
val Point.created: int = 0

fun Point.describe(): string = "$label:$hits"

fun main {
    val p = Point(3)
    println(p.describe())
    p.label = "named"
    p.hits = p.hits + 1
    p.created = 7
    println("${p.describe()} ${p.created}")
}
// output:
// none:30
// named:31 7
```

- **Type and default:** the type is written, and the default is required
  (`= null` for an optional type). An object that never had the field set
  reads the default, which may use `this` (the object) and its fields.
  Nothing happens at construction: a default runs at each read of an unset
  field and is not kept, so defaults should be pure.
- **Through a mutation:** a field used as the place a mutation goes through
  keeps its default from then on, so the mutation stays. Examples are
  `n.items.append(x)`, `n.items[0] = x`, `n.box.value = 3` and a map's
  `set`. A plain read never stores anything.
- **`val`:** an extension `val` takes one assignment per object. A second
  one stops the program (`field.extension-reassigned:Point.created`), and
  under `#` it is `E_EVAL_EXTENSION_REASSIGNED`.
- **Owner:** the owner is a class, from any module or package. Scalars,
  strings, arrays, nominal types and interfaces have no object to hold one
  (`field.extension-owner`).
- **Names:** a member of the class with the same name is an error
  (`field.extension-shadows`). So are two extension fields of one class with
  the same name, in any modules (`symbol.duplicate`, as for extension
  functions).
- **Ownership:** an extension field never changes what its class is to code
  that doesn't see it. A field of an affine type (a resource, `Shared`,
  `Weak`, `Mutex`) is allowed only on a class that is affine already
  (`field.extension-resource`). Such fields are dropped with the object,
  after its declared fields, from the last set to the first.
- **Access cost:** an extension field is reached by name, a little more
  slowly than a declared field, which stays at its fixed slot.

`#` code reads and writes extension fields the same way, and the compiler
API lists, adds and removes them ([compiler-api.md](compiler-api.md#extension-fields)).

### Lambdas and closures

A lambda is written in braces. Parameters, if any, come before `->`; their
types may be omitted where the expected function type supplies them. A call
whose last argument is a lambda may put it after the parentheses (a
*trailing lambda*), and omit empty parentheses:

```abla
import "abla/io"

fun apply(value: int, transform: (int) -> int): int = transform(value)
fun double(n: int): int = n * 2
fun compose(f: (int) -> int, g: (int) -> int): (int) -> int = { x: int -> g(f(x)) }

fun main {
    println("${apply(5, double)}")
    println("${apply(5) { n -> n + 1 }}")
    val add = { a: int, b: int -> a + b }
    val incremented = compose(double, { n -> n + 1 })
    val constant = { -> 42 }
    println("${add(2, 3)} ${incremented(10)} ${constant()}")
    var calls = 0
    val count = { calls += 1 }
    count()
    count()
    println("$calls")
}
// output:
// 10
// 6
// 5 21 42
// 2
```

- A lambda captures variables, not copies: `count` above changes the outer
  `calls`. Captures outlive the call that created them, and `this` is
  captured the same way.
- Braces alone are a lambda, not a block: `{ println("x") }` where a statement
  goes makes a lambda that nothing calls, and its body never runs. The compiler
  refuses one whose value is dropped (`E_PARSE_DISCARDED_LAMBDA`): before another
  statement, or last in a loop body, a `defer` or a `: void` function. To run
  statements in a scope of their own, write `if (true) { ... }`. A lambda last
  in any other block is that block's value (a function may return one).
- A function name is a function value (`apply(5, double)`).
- Any expression of function type can be called: `adder(2)(3)`,
  `handlers[0]()`, `(pick())(x)`. `button.onClick(event)` calls a method
  named `onClick` if there is one, and otherwise a property of function
  type with that name.
- Parameter types also come from where the lambda is stored: a built-in
  method's element type (`callbacks.append({ x -> x + 1 })` on an
  `array<(int) -> int>`, `Map.set`), an index assignment, an array literal
  of a declared type, a field or a variable of function type.
- A call by name looks for an *applicable* candidate level by level: a
  local or parameter, then a member of the receiver, then a top-level
  function ([classes](#classes) has the details). So a callback parameter
  named like a global function calls the callback.
- `return` inside a lambda returns from the lambda.
- Where the expected function type returns an interface, the lambda returns it, as a function
  declared so does: `val shape: (int) -> Shape = { k -> Square(k) }` with `class Square: Shape`,
  or `{ k -> Ok(k > 0) }` as a `(int) -> Result<bool>`. Its body and each `return` may be any class
  that implements it (`return.type` otherwise), and the result keeps a function's checks: a
  closure that changes a capture is still `FnMut`, a region's memory still stays in the region.
  That holds for a lambda that returns a lambda too (`(int) -> (int) -> Shape`).
- A parameter may be `var`, as a function's may: `{ var c: Counter -> c.value += 1 }`, or
  `{ var c -> ... }` where the expected function type is `(var: Counter) -> ...`. The caller
  lends the value for the call and the lambda changes it in place, with the rules of a function's
  `var` parameter ([ownership.md](ownership.md#closures-and-ownership)).
  Where the expected type says `var`, the lambda says it too: `{ c -> ... }` there is another
  function type (`function.argument`). A lambda that starts `{ var f: (int) -> int ...` starts
  with a local of a function type, as before, so a `var` parameter can't be given a function type.
- Lambdas that change a capture are `FnMut`, and `move { ... }` lambdas are
  `FnOnce`. Both are affine
  ([ownership.md](ownership.md#closures-and-ownership)).
- Braces whose first member is a declaration (`{ fun f() ... }`) are a
  compile-time declaration block, not a lambda
  ([compile-time.md](compile-time.md#declaration-blocks)).

## Classes

A class declares its properties in its primary constructor: `val` for
read-only, `var` for mutable. A `val` field is still readable by callers.
You can mark a top-level class `private` to keep it in its module, but
you cannot mark an individual constructor field `private`.

The class body holds methods. Inside a method,
the receiver's properties and methods are in scope by name, and `this` is
the receiver itself:

```abla
import "abla/io"

class Point(val x: int, val y: int = 0) {
    fun plus(other: Point): Point = Point(x + other.x, y + other.y)
    fun describe(): string = "($x, $y)"
}

class Account(val owner: string, var balance: int) {
    fun deposit(amount: int): void {
        balance += amount
        return
    }
}

fun main {
    println(Point(3, 4).plus(Point(x = 1)).describe())
    val account = Account("ada", 10)
    account.deposit(5)
    println("${account.owner}: ${account.balance}")
}
// output:
// (4, 4)
// ada: 15
```

- A property is read and assigned by its bare name inside a method
  (`balance += amount`), and so is a method called (`describe()`); `this.` in
  front of it means the same and is not needed. A lambda in a method does the
  same: it reads and assigns the receiver's properties by name, with no
  capture to write. `this.name` is needed only where a nearer name hides the
  property: a parameter, local, lambda parameter or loop variable of the same
  name (`this.count = count`), or a member named like a scalar conversion
  (`this.u32(x)`); and `this` alone is needed to hand the receiver on
  (`list.add(this)`). The editor can drop the redundant ones
  ([`W_REDUNDANT_THIS`](diagnostics.md)).

```abla
import "abla/io"

class Counter(var count: int, val step: int) {
    fun bump(): void {
        count += step
        return
    }

    fun reset(count: int): void {
        this.count = count
        return
    }

    fun later(extra: int): int {
        val add = { n: int -> count + n }
        add(extra)
    }
}

fun main {
    val counter = Counter(1, 5)
    counter.bump()
    println("${counter.count} ${counter.later(10)}")
    counter.reset(100)
    println("${counter.count} ${counter.later(1)}")
}
// output:
// 6 16
// 100 101
```

- Construction is a call: `Point(3, 4)`, with defaults and named arguments
  like any function (`constructor.arity`, `constructor.argument`).
- A name in a method resolves level by level: a local or parameter, then a
  member of the receiver, then a top-level declaration. A plain read
  (`scale`) takes the first level that has the name. A call (`scale(v)`)
  takes the first level with an *applicable* candidate: a method, or a
  property of function type, that takes the arguments: that many of them (a
  method's defaults may be left out, and named arguments must name its
  parameters), each of a type the parameter accepts where the code shows it
  (a literal, a declared local, parameter or field, a constructor call, a
  function's declared result; other arguments are checked against the
  candidate found). A property that isn't a function never captures a call,
  and a method that can't take the arguments lets the search continue:
  `label(7)` beside a method `label(text: string)` calls a top-level
  `label(n: int)`. With no applicable candidate
  anywhere, the error names the innermost one. A scalar conversion's name
  (`u32(x)`, `int(x)`, `f64(x)`, ...) always means the conversion: a member
  named `u32` never captures it and is called as `this.u32(...)`.
- A class body contains methods (`fun`, `operator fun`, `trusted fun`,
  `noescape fun`) and [lazy properties](#lazy-values-by-lazy),
  `val name: T by lazy { body }`, and nothing else: every other property
  belongs in the constructor (`E_PARSE_CLASS_MEMBER`), with a default value
  if callers may leave it out: `class Counter(val name: string, var hits: int = 0)`.
- Objects are references: assigning one shares it. Changing an object through
  a parameter needs a `var` parameter, and the compiler checks aliases
  ([ownership.md](ownership.md#changing-objects-through-references)).
- A method that changes `this` is detected automatically, and the receiver
  is then treated like a `var` argument.
- A name means the innermost thing it names: a parameter or local (lambda
  parameters and loop variables included), then a property or method of the
  receiver (in a method or an extension function), then a top-level
  declaration. A method calls the receiver's other methods by plain name,
  and a parameter named like a top-level function calls the parameter.
- `resource class` declares a type whose objects have one owner and an
  optional `drop()`
  ([ownership.md](ownership.md#resources-values-with-one-owner)).

```abla
import "abla/io"

fun scale(x: int): int = x * 10
fun bump(x: int): int = x + 1

class Camera(val scale: int) {
    fun bump(): int = 7
    fun calc(v: int): int = scale(v) + scale + bump(v) + bump()
}

fun main {
    println("${Camera(2).calc(4)}")   // 40 + 2 + 5 + 7
}
// output:
// 54
```

### Copy with selected fields replaced

A non-generic class without a `copy` member or extension supports
`value.copy(field = replacement)` when the caller can name its primary
constructor and every field can be copied from a borrowed receiver. The
compiler supplies omitted fields from the receiver and calls the primary
constructor with all the values. Constructor defaults are therefore not run
again. The new instance shares its untouched arrays, objects and callbacks.
Object equality compares identity, so `p == p.copy()` is false even when all
the fields are equal. Compare the fields whose values matter to you.
The receiver and each supplied argument are evaluated once, in source order.

```abla
import "abla/io"

class Point(val x: int, val y: int = 0)

fun main {
    val original = Point(2, 9)
    val shifted = original.copy(x = 7)
    println("(${shifted.x}, ${shifted.y})")
}
// output:
// (7, 9)
```

A written `copy` keeps its usual calling rules. A factory returning a value
does not grant the caller access to a hidden constructor. Resource and
affine values cannot be duplicated by this operation. A delegated field
also needs an explicit copy method so that the class can define how its
delegate is rebuilt.

### Destructuring

`val (a, b) = value` reads the fields of a class's primary constructor, in order, into names of the code's own. `var` makes the names
mutable. A `_` takes a field and binds nothing. The value is evaluated once.

```abla
import "abla/io"
import "abla/tuple"

class Reply(val status: int, val body: string)

fun reply(): Reply = Reply(201, "made")
fun bounds(): Pair<int, int> = Pair(3, 9)

fun main {
    val (status, body) = reply()
    val (low, high) = bounds()
    val (_, text) = reply()
    for ((first, second) in [Pair(1, 2), Pair(3, 4)]) println("$first $second")
    println("$status $body ${high - low} $text")
}
// output:
// 1 2
// 3 4
// 201 made 6 made
```

- **The names are the use site's own.** The class keeps its field names (`reply().status` still works); the pattern names the fields by place, so renaming
  a field cannot break a destructuring and reordering the constructor's parameters changes what each name holds.
- **A `for` takes a pattern too:** `for ((key, value) in map.entries())`: each element is destructured, and the names are the loop body's. With the
  position of each element (`for (i, x in xs)`) the element may be a pattern: `for (i, (key, value) in map.entries())`; the index comes first.
- **Which classes.** Any class (generic ones included: `Pair<int, string>`) whose primary constructor parameters are `val` or `var` fields. The pattern
  names every field: a count that differs is `E_DESTRUCTURE` naming both counts. The properties of the class body (`by lazy`) are not constructor fields and
  are not counted. The value's type must be known where the pattern is written; a value of a type parameter `T` is not a class there.
- **Equality.** Nothing changes: `==` on an object is identity. A `Pair` is a class like any other.
- **Not yet.** A class with a resource or borrowed field, and a class that is a resource itself, cannot be destructured (a destructuring would have to move the
  fields out): `E_DESTRUCTURE`. A destructuring is not a lambda parameter (`{ (a, b) -> ... }`): destructure the parameter in the first line of the body.
  `_` stays an ordinary name everywhere else.

`abla/tuple` has `Pair<A, B>(first, second)` and `Triple<A, B, C>(first, second, third)`: classes to return two or three values from a function.
`Map`'s `entries()` (`abla/map`) gives `array<MapEntry<K, V>>`: `MapEntry` has `key` and `value`, and `for ((key, value) in map.entries())` reads both
without searching the map again for each key.

### Interfaces

An interface names a set of methods. A class conforms to it, and its values
then stand wherever the interface is expected. A call through an interface
value runs the method of the value's class.

```abla
import "abla/io"

interface Shape {
    fun area(): int
    fun describe(): string = "shape of ${this.area()}"
}

class Square(val side: int) : Shape {
    fun area(): int = this.side * this.side
}

class Circle(val radius: int) : Shape {
    fun area(): int = 3 * this.radius * this.radius
    fun describe(): string = "circle"
}

fun total(shapes: array<Shape>): int {
    var sum = 0
    for (shape in shapes) sum = sum + shape.area()
    sum
}

fun main {
    val shapes: array<Shape> = [Square(2), Circle(1)]
    println("${total(shapes)} ${shapes[0].describe()} ${shapes[1].describe()} ${Square(3).describe()}")
}
// output:
// 7 shape of 4 circle shape of 9
```

- **Members.** An interface member is a method signature. A member without a
  body names its result type (`interface.member-untyped`). A member with a
  body is a *default*: it runs for a class that has no method of that name,
  with `this` the instance. The class's values have that member too
  (`Square(3).describe()`), a direct call of the default body, without the
  class comparison a call through an interface value makes. An interface has
  no fields. A field-like need is a method, which an
  [extension field](#extension-fields) can back.
- **Conformance.** A class names its interfaces after its fields
  (`class Square(…) : Shape, Named`). `extend Square : Printable` at top level
  does the same for a class declared elsewhere, in any module. A class
  conforms only to the interfaces it names or that `extend` adds: matching
  methods alone don't make it conform.
- **Witnesses.** Each member is answered by the class's method of the same
  name, parameter types and modes, and result type. Failing that, an
  extension function `fun Square.member(…)` answers it, and then the
  interface's default. A member nothing answers is
  `interface.missing-member:Shape.area:Square`. A method of that name with
  another signature is `interface.member-signature`. A name that isn't an
  interface is `interface.unknown`.
- **Upcasts** are implicit: a `Square` passes, stores and returns where a
  `Shape` is expected, and a `Square?` where a `Shape?` is. The branches of an
  `if` or `when`, and the elements of an array literal, that are classes
  sharing exactly one interface have that interface's type.
- **`as?`** takes an interface value back to a class:
  `shape as? Square` is the `Square` when the value is one, and `null`
  otherwise (a nullable interface value too). A class that doesn't conform to
  the interface can never be the result, so naming one is an error
  (`interface.cast`).
- **`is`** asks the same as an expression: `shape is Square` is a `bool`
  (it is written `(shape as? Square) != null`). Where the test holds,
  `shape` (a parameter or a `val`) has the type: in the `then` of an
  `if`, on the right of `&&`, and in the `else` of `!(shape is Square)`;
  it is still a `Shape` elsewhere. A generic class written without
  type arguments takes the value's: `result is Ok` for a `Result<int>` tests
  `Ok<int>`, in an expression and in a `when` arm (`is Ok -> result.value`),
  also in a generic function (`generic.cast-arguments` when the value's type
  gives none).
  Where the test does not hold (the `else`, and the rest of the block after
  an `if` that leaves where it holds, `if (result is Err) return …`, or after
  a `when` whose `is Err` arm leaves), a value of a sealed interface with one
  class left is that class: `result.value` of the `Ok`, as a value is not null
  after `if (x == null) return`. The tests that leave add up: of `A`, `B`
  and `C`, after `if (x is A) return` and `if (x is B) return` (or a `when`
  arm and an `if`), `x` is the `C`. With two or more classes left, a nullable
  value or a `var`, it keeps its type.
- **Inheritance.** `interface Solid : Shape, Named { … }` extends other
  interfaces. A `Solid` stands wherever a `Shape` is expected, a class that
  conforms to `Solid` conforms to `Shape` too and answers its members, and a
  call on a `Solid` reaches the members it inherits. An interface may declare
  a parent's member again, with the same signature
  (`interface.member-conflict` otherwise), to give it a default of its own.
  When a class has no method for a member, the default of the most specific
  of its interfaces answers. Two unrelated defaults are
  `interface.default-ambiguous`: the class then writes its own. An interface
  can't extend itself (`interface.inheritance-cycle`).
- **Ownership.** A plain interface's values copy freely, so a resource class
  can't conform to one (`interface.resource-into-plain`). Nor can a class
  that holds a resource in a field, such as `Ok<Ticket>` of
  `class Ok<T>(val value: T) : Result<T>` (`interface.affine-into-plain`):
  behind the plain interface the resource would never be dropped, so declare
  the class and the interface `resource`. A
  `resource interface` is the opposite: every class conforming to it is a
  resource class (`interface.plain-into-resource`), and its values are
  resources, with one owner, moved with `move(x)` and dropped through the
  class they are an instance of. A resource interface extends only resource
  interfaces, and a plain one only plain ones. `drop` is each class's own, never an
  interface member. `as?` on a resource interface's value isn't supported
  (`interface.cast-resource`): a `when` arm `is A` tests it instead. Parameter modes (`var`, `own`, a borrow)
  apply to interface parameters as to class ones.

```abla
import "abla/io"

interface Printable {
    fun print(): string
}

class Point(val x: int, val y: int)

fun Point.print(): string = "($x, $y)"

extend Point : Printable

fun show(item: Printable): string {
    val point = item as? Point
    if (point != null) "point ${point.print()}" else item.print()
}

fun main {
    println(show(Point(1, 2)))
}
// output:
// point (1, 2)
```

An interface value is the instance itself, so taking one costs nothing and
an object's layout never depends on its interfaces. A call through one
compares the instance's class with each class that conforms and calls that
class's witness. An instance of any other class goes to the runtime's one
fallback, which stops the program with `interface.no-witness:Shape:<class>` (the class's symbol).
That can't happen in a program today: an interface value only ever comes from a
class that conforms. The fallback is where a conformance added at run time
would be found.

```abla
import "abla/io"

resource interface Handle {
    fun id(): int
}

resource class File(val number: int) : Handle {
    fun id(): int = this.number
    fun drop(): void {
        println("close ${this.number}")
    }
}

fun finish(own handle: Handle): int = handle.id()

fun main {
    val handle: Handle = File(3)
    println("finished ${finish(move(handle))}")
}
// output:
// close 3
// finished 3
```

Compile-time code (`#`) calls through interfaces with the same results, an
interface value made at compile time lifts into the program as its instance,
and the [compiler API](compiler-api.md#interfaces) reads and declares
interfaces and conformances.

#### Sealed interfaces and `is`

A `sealed interface` is a sum type. Every class conforming to it, and every
interface extending it, is declared in the same file as the sealed interface
(`interface.sealed-foreign` otherwise), so its classes are all known. A
`when` over an interface value tests the class with `is`, and in an arm with
one `is`, a subject that is a local or parameter (not a `var`) has the type
tested. In the `else` after `is` arms it is the class they leave, when only one
is left (after a `null` arm too): `is Circle -> …` and `else -> shape.side`.
A `when` over a sealed interface with an `is` arm for each of its
classes (an interface arm covers the classes conforming to it, and a
nullable subject also needs `null ->`) needs no `else`. Over any other
interface, more classes may come from other modules, so it needs one.

```abla
import "abla/io"

sealed interface Expr

class Num(val value: int) : Expr
class Add(val left: Expr, val right: Expr) : Expr
class Neg(val operand: Expr) : Expr

fun evaluate(expr: Expr): int = when (expr) {
    is Num -> expr.value
    is Add -> evaluate(expr.left) + evaluate(expr.right)
    is Neg -> -evaluate(expr.operand)
}

fun main {
    println("${evaluate(Add(Num(2), Neg(Num(5))))}")
}
// output:
// -3
```

An arm can name several classes (`is A, is B -> ...`). There the subject
keeps the interface's type, since it may be either class, so the arm calls
what the interface declares. With a nullable subject such an arm also sees
it as not null, wherever it stands (decision #166). An arm that shares its
body with `null` (`is A, null -> ...`) is not narrowed:

```abla
import "abla/io"

sealed interface Shape {
    fun name(): string
}

class Circle(val radius: int) : Shape {
    fun name(): string = "circle"
}
class Square(val side: int) : Shape {
    fun name(): string = "square"
}
class Dot(val x: int) : Shape {
    fun name(): string = "dot"
}

fun label(shape: Shape?): string = when (shape) {
    is Circle, is Square -> "a ${shape.name()}"   // Shape, not null
    is Dot -> "a dot at ${shape.x}"               // Dot
    null -> "nothing"
}

fun main {
    println(label(Square(2)))
    println(label(Dot(4)))
    println(label(null))
}
// output:
// a square
// a dot at 4
// nothing
```

`is` arms on a resource interface's value see it as its class without
moving it. An `is` naming a type that isn't a class conforming to the
subject's interface (or an interface extending it) is `when.is-type`.

An interface may take type parameters too (`interface Source<T>`); see
[generic interfaces](#generic-interfaces).

## Delegated bindings

A delegated binding looks like an ordinary `val` or `var`, but every read and
every write of it goes through an object you choose: the *delegate*. Use one
when a value needs a policy attached to it (clamping, validation, logging,
counting, a value kept somewhere else) without making every use site call
that policy by hand.

```abla
import "abla/io"

class Clamped(var current: int, val minimum: int, val maximum: int) {
    fun getValue(): int = current
    fun setValue(next: int): void {
        current = if (next < minimum) minimum else if (next > maximum) maximum else next
        return
    }
}

fun main {
    var volume: int by Clamped(40, 0, 100)
    println("start: $volume")
    volume = 140                // calls setValue(140); the delegate keeps 100
    println("after 140: $volume")
    volume -= 150               // getValue, then setValue(-50); it keeps 0
    println("after -= 150: $volume")
}
// output:
// start: 40
// after 140: 100
// after -= 150: 0
```

`var volume: int by Clamped(40, 0, 100)` evaluates `Clamped(40, 0, 100)` once
and stores that object. From then on, `volume` in an expression means
`getValue()` on the stored object and `volume = x` means `setValue(x)`.

### The delegate contract

- The delegate is an instance of a class with a zero-argument `getValue()`
  method. Its result type is the *exposed* type: what `volume` reads as.
- A delegated `var` also needs `setValue(next: T): void`, where `T` is the
  exposed type. A delegated `val` needs no setter and cannot be assigned
  (`assignment.immutable`).
- The type annotation is optional: `var volume by Clamped(40, 0, 100)` takes
  its type from `getValue()`. When it is written, `getValue()` must return
  exactly that type.
- `by` works on local and top-level `val`/`var`, on `compile val` /
  `compile var`, and on class properties
  ([below](#delegated-class-properties)). It does not work on a function's
  parameters (`E_PARSE_DELEGATED_PARAMETER`).

### When the accessors run

- Every read calls `getValue()` once. That includes reads inside string
  templates and the read half of a compound assignment.
- Every assignment evaluates its right-hand side once and calls `setValue()`
  once. `volume -= 150` is one `getValue()` and one `setValue()`.
- The value of an assignment expression is the value that was *assigned*, not
  what the delegate kept. `val attempted = (volume = 140)` sets `attempted` to
  `140` even though `volume` reads back `100`. No extra `getValue()` call is
  made to find out.

```abla
import "abla/io"

class Counted(var current: int, var reads: int, var writes: int) {
    fun getValue(): int {
        reads += 1
        current
    }
    fun setValue(next: int): void {
        writes += 1
        current = next
        return
    }
}

fun main {
    var score by Counted(0, 0, 0)
    score = 10                 // 1 write
    score += 5                 // 1 read, 1 write
    val copy = score           // 1 read
    println("score $score")    // 1 read
    val attempted = (score = 7)
    println("assigned $attempted; reads ${(^score).reads}, writes ${(^score).writes}")
}
// output:
// score 15
// assigned 7; reads 3, writes 3
```

### Reaching the delegate: `^name`

Prefix `^` names the stored delegate object instead of the exposed value. Its
static type is the delegate's class, so you can read its fields, call its
methods, and pass it to functions under the usual parameter and ownership
rules. On a delegated `var`, `^name = replacement` swaps in a new delegate:

```abla
import "abla/io"

class Clamped(var current: int, val minimum: int, val maximum: int) {
    fun getValue(): int = current
    fun setValue(next: int): void {
        current = if (next < minimum) minimum else if (next > maximum) maximum else next
        return
    }
}

fun widen(var policy: Clamped): void {
    policy.current = policy.maximum   // a `var` parameter may mutate the delegate
    return
}

fun main {
    var volume: int by Clamped(40, 0, 100)
    println("limit ${(^volume).maximum}")
    widen(^volume)
    println("widened to $volume")
    ^volume = Clamped(5, 0, 10)      // replace the delegate itself
    volume += 100
    println("new policy: $volume")
}
// output:
// limit 100
// widened to 100
// new policy: 10
```

`^` binds to the name after it: `^volume.maximum` reads the delegate's field,
the same as `(^volume).maximum`, and a call or an index after it applies to
the delegate too (a binding has no members of its own).

```abla
import "abla/io"

class Clamped(var current: int, val minimum: int, val maximum: int) {
    fun getValue(): int = current
}

fun main {
    val volume by Clamped(40, 0, 100)
    println("${^volume.maximum} ${(^volume).maximum} $volume")
}
// output:
// 100 100 40
```

The rules for `^`:

- Only a delegated `var` can have its delegate replaced; on a `val` that is
  `E_DELEGATE_REPLACE_VAL`.
- The replacement must have the same class as the current delegate
  (`E_DELEGATE_TYPE_MISMATCH`).
- The replacement expression is evaluated first. Then the old delegate is
  dropped, if it is a resource.
- `move(^name)` is rejected (`E_DELEGATE_MOVE_PROJECTION`): it would leave the
  binding with no delegate to call.
- `val alias = ^name` borrows the delegate. Replacing it while `alias` is
  still used later is `E_DELEGATE_BORROW_CONFLICT`.
- `^` on an ordinary binding is `E_NOT_DELEGATED` ("`n` has ordinary
  storage"). Between two integer expressions, `^` is XOR.

### Closures, ownership and lifetime

A closure captures the binding itself, not a snapshot of its value. Each call
of the closure goes through the delegate that is current at that moment,
including one installed by `^name = ...` after the closure was created.

```abla
import "abla/io"

class Box(var current: int) {
    fun getValue(): int = current
    fun setValue(next: int): void {
        current = next
        return
    }
}

fun main {
    var value by Box(1)
    val read = { value }
    value = 7
    println("after assignment: ${read()}")
    ^value = Box(11)
    println("after replacement: ${read()}")
}
// output:
// after assignment: 7
// after replacement: 11
```

The delegate may be a `resource class`. It is dropped exactly once: when the
binding goes out of scope, or when `^name = replacement` replaces it. A
getter may not hand out an owned affine value (`E_DELEGATE_AFFINE_VALUE`), but
it may return a view tied to the delegate, as in
`fun getValue(): borrow(this) Ticket`.

A top-level delegated binding is initialized in the normal top-level
initializer order, and its delegate expression runs once.

### Delegated class properties

A constructor's `val` or `var` property may be delegated too:
`var volume: int by Clamped(40, 0, 100)`. The object's field holds the
delegate, and `mixer.volume` reads and writes through it, under the same
contract as a delegated local.

```abla
import "abla/io"

class Clamped(var current: int, val minimum: int, val maximum: int) {
    fun getValue(): int = current
    fun setValue(next: int): void {
        current = if (next < minimum) minimum else if (next > maximum) maximum else next
        return
    }
}

class Mixer(val name: string, var volume: int by Clamped(40, 0, 100), val gain: int) {
    fun louder(): void {
        volume += 30               // in a method, the bare name works the same way
        return
    }
    fun limit(): int = ^volume.maximum
}

fun main {
    val mixer = Mixer("main", 3)   // `volume` takes no argument
    mixer.volume = 140             // setValue(140): the delegate keeps 100
    println("${mixer.name}: ${mixer.volume}, limit ${mixer.limit()}")
    mixer.^volume = Clamped(5, 0, 10)
    mixer.louder()
    println("new policy: ${mixer.volume}, limit ${mixer.^volume.maximum}")
}
// output:
// main: 100, limit 100
// new policy: 10, limit 10
```

- **Construction.** A delegated property takes no constructor argument:
  positional arguments skip it (`Mixer("main", 3)` sets `name` and `gain`),
  and naming it is `E_NAMED_ARGUMENT_DELEGATED`. Its `by` expression runs at
  each construction, in parameter order, like a default, so it may read the
  parameters before it: `class Account(val start: int, var balance: int by
  Counted(start))`. It may not read itself, a later parameter, an earlier
  delegated property or `this` (`E_DELEGATE_INITIALIZER_SCOPE`).
- **Access.** `obj.name` calls `getValue()`, `obj.name = v` calls
  `setValue(v)` and is worth `v`, and `obj.name += v` is one of each, as for
  a delegated local. Inside the class's methods (and through `this` in its
  extension functions) the bare name means the same.
- **The delegate.** `obj.^name` is the delegate object, and
  `obj.^name = replacement` replaces it on a `var` property, with the
  replacement's class checked and the old delegate dropped if it is a
  resource. Inside the class's methods `^name` is the same as `this.^name`.
  The rules and diagnostics of [`^name`](#reaching-the-delegate-name) apply,
  and `^` after `.` on a property that isn't delegated is `E_NOT_DELEGATED`.
- **Types.** The type annotation is optional, as on a local:
  `var hits by Counted(0)` takes the getter's type. The delegate's getter and
  setter are checked with the class, whether or not the property is used.
- **Ownership.** The field's type is the delegate's class, under the usual
  rules: a `resource class` delegate makes its class affine (declare the class
  `resource class`), and it is dropped with the object or when replaced.
- **Under `#`.** Everything above behaves the same in compile-time code.
- **Reflection.** `compiler.fieldsOf(type)` lists a delegated property with
  the class's other properties; `compiler.fieldIsDelegated(type, name)` tells
  it apart and `compiler.fieldDelegateType(type, name)` is its delegate's type
  ([compiler-api.md](compiler-api.md#class-and-type-reflection)).
- An [extension field](#extension-fields) can't be delegated
  (`field.extension-delegate`).

### At compile time

Delegated bindings behave the same under `#`, inside `compile fun`, and as
`compile val` / `compile var`. The getter's and setter's effects count as the
binding's effects, so a getter that reads the environment needs the
`environment` capability like any other caller (`compile.effect-denied`). The
compiler's binding reflection (`compiler.findBinding`,
`compiler.bindingIsDelegated`, `compiler.bindingDelegateType`, ...; see
[compiler-api.md](compiler-api.md#binding-reflection)) reports a binding's
delegation, exposed and delegate types, mutability, accessor handles,
whether replacement is allowed, and the `by` span. Reflection describes the
declaration only. The live delegate object is reachable only through
`^name` in source.

```abla
import "abla/io"

class Box(var current: int) {
    fun getValue(): int = current
    fun setValue(next: int): void {
        current = next
        return
    }
}

compile fun staged(): int {
    var value by Box(5)
    value += 1
    value * 7
}

fun main {
    println("${#staged()}")
}
// output:
// 42
```

### Diagnostics

| Code | Cause |
|---|---|
| `E_DELEGATE_GETTER_MISSING` | The delegate has no zero-argument `getValue()`, or it doesn't return the declared type |
| `E_DELEGATE_SETTER_MISSING` | A delegated `var` whose delegate has no `setValue(T): void` |
| `E_NOT_DELEGATED` | `^` applied to something that isn't a delegated binding |
| `E_DELEGATE_REPLACE_VAL` | `^name = ...` on a delegated `val` |
| `E_DELEGATE_TYPE_MISMATCH` | `^name = ...` with a delegate of a different class |
| `E_DELEGATE_MOVE_PROJECTION` | `move(^name)` |
| `E_DELEGATE_AFFINE_VALUE` | `getValue()` returns an owned affine value |
| `E_DELEGATE_BORROW_CONFLICT` | The delegate is replaced while a borrow of it from `^name` is still used |
| `E_NAMED_ARGUMENT_DELEGATED` | A constructor argument names a delegated property |
| `E_NAMED_ARGUMENT_HIDDEN` | A default left out of a named call calls a constructor or foreign function the caller hides, and its type has a type parameter no earlier parameter gives |
| `E_DELEGATE_INITIALIZER_SCOPE` | A delegated property's `by` reads itself, a later parameter, an earlier delegated property or `this` |
| `E_PARSE_DELEGATED_PARAMETER` | `by` on a function's parameter |

### Lazy values: `by lazy`

`val name: T by lazy { body }` is a value computed at its first read: the
body runs then, once, and every later read returns what it gave. It is
written at top level or in a class body (the one property a class body may
declare), and a program has `lazy` without importing anything.

```abla
import "abla/io"

var built = 0

val table: array<int> by lazy {
    built = built + 1
    [1, 4, 9]
}

class Request(val raw: string) {
    val words: array<string> by lazy {
        built = built + 10
        [raw + "-first", raw + "-second"]
    }
}

fun main {
    println("before: $built")
    println("${table[1]} ${table.size}, built $built")
    val request = Request("get")
    println("${request.words[0]} ${request.words.size}, built $built")
}
// output:
// before: 0
// 4 3, built 1
// get-first 2, built 11
```

- **Where.** At top level, and in a class body as `val name: T by lazy
  { body }` with its type written (not a `var`, not another delegate, not in
  a generic class yet, `E_PARSE_CLASS_MEMBER`). A class's lazy property
  takes no constructor argument; its body may read `this`, the fields and the
  other lazy properties, since it runs after construction. An
  [extension field](#extension-fields) can't be lazy
  (`field.extension-delegate`).
- **Once, also across threads.** Threads that read a value first at the same
  time run its body once: one runs it, the others wait for its value. A
  thread may read a lazy top-level value whose type a thread may share as a
  plain `val` (a scalar, a string, a function, `Shared`, `Mutex`, `Weak` or a
  `TVar`), and what the body reaches is checked as the thread's own code
  (`thread.shared-global`). After the first read, a read is one load.
- **Reading itself.** A body that reads its own value is refused where the
  compiler sees it (`global.initialization-cycle`) and panics where it
  doesn't (through a function value), rather than looping.
- **Regions.** The body runs outside any `region { }` the first read is in,
  so the value outlives the region. The region stays open meanwhile, and
  nothing in the program collects while a region is open, also at the memory
  limit, where the program panics. Read a value that takes long to compute
  once at startup, not first in a request.
- **Copies.** `value.copy(...)` works on a class with lazy properties: the
  copy computes its own at its first read, and naming one in the call is
  `E_AUTO_COPY`.
- **Under `#`.** A value read by compile-time code is computed at compile
  time; the program computes its own at its first read.
  `compiler.fieldIsLazy(type, name)` tells a class's lazy property apart
  ([compiler-api.md](compiler-api.md#class-and-type-reflection)).

## Overloads and operator functions

Functions, extension functions and methods may share a name when their
parameter types differ. `operator fun` gives an arithmetic operator a
meaning for a type:

```abla
import "abla/io"
import "abla/float/text"

class Vec(val x: f64, val y: f64)

operator fun Vec.plus(other: Vec): Vec = Vec(this.x + other.x, this.y + other.y)
operator fun Vec.minus(other: Vec): Vec = Vec(this.x - other.x, this.y - other.y)
operator fun Vec.times(k: f64): Vec = Vec(this.x * k, this.y * k)
operator fun f64.times(v: Vec): Vec = Vec(this * v.x, this * v.y)
operator fun Vec.unaryMinus(): Vec = Vec(-this.x, -this.y)

fun describe(v: Vec): string = "(${f64Text(v.x)}, ${f64Text(v.y)})"
fun describe(n: int): string = "#$n"
fun describe(text: string): string = "\"$text\""

fun main {
    val a = Vec(1.0, 2.0)
    val b = Vec(0.5, 0.5)
    println(describe(a + b * 2.0 - -a))   // a.plus(b.times(2.0)).minus(a.unaryMinus())
    println(describe(0.5 * a))            // the receiver may be a scalar
    println("${describe(7)} ${describe("seven")}")
    var total = Vec(0.0, 0.0)
    total += a                            // compound assignment uses `plus` too
    println(describe(total))
}
// output:
// (3, 5)
// (0.5, 1)
// #7 "seven"
// (1, 2)
```

- Each call resolves at compile time to the one candidate whose parameters
  accept the arguments, preferring the most exact type matches. Two equally
  good candidates are `call.overload-ambiguous`, and no candidate is
  `call.overload-no-match`. Two declarations with the same parameter types
  are `symbol.duplicate`.
- The operator names are `plus` (`+`), `minus` (`-`), `times` (`*`), `div`
  (`/`), `rem` (`%`), `unaryMinus` (prefix `-`), `and` (`&`), `or` (`|`), `xor`
  (`^`), `inv` (prefix `~`), `shl` (`<<`) and `shr` (`>>`). An operator applies when
  its receiver is the left operand's type and it accepts the right operand.
  Otherwise the expression is ordinary arithmetic, unchanged.
- A parameter default may call an overload or use an operator function
  (`class Rec(var season: int = Config.season())`). A call that leaves the
  parameter out, a constructor's or a named call's included, uses the
  candidate the default's arguments select.
- Overloads are resolved before code generation, so they cost nothing at run
  time. Named arguments and function references don't choose between
  overloads.

## Generics

A function, an extension function, a class or a class's method may take
type parameters, written `<T>` (several: `<K, V>`) before a function's name
or after a class's:

```abla
import "abla/io"

class Box<T>(val value: T) {
    fun get(): T = this.value
}

class Pair<A, B>(val first: A, val second: B)

fun <T> first(items: array<T>): T = items[0]

fun <T, R> array<T>.mapped(f: (T) -> R): array<R> {
    val out: array<R> = []
    for (item in this) out.append(f(item))
    out
}

fun <K, V> Map<K, V>.valueOr(key: K, fallback: V): V {
    val found = this.get(key)
    if (found != null) found else fallback
}

fun main {
    println("${first([3, 4])} ${first(["a", "b"])}")   // T is int, then string
    val words = [1, 2].mapped { n -> "n$n" }           // R is string, from the lambda
    println(words[1])
    val box = Box(7)                                   // a Box<int>
    val small: Box<u8> = Box(200)                      // T from the expected type
    println("${box.get() + 1} ${small.get()}")
    val ages: Map<string, int> = Map()
    ages.set("ada", 36)
    println("${ages.valueOr("ada", 0)} ${ages.valueOr("bob", -1)}")
    println(Pair("x", 2.5).first)
    println("${first<int>([9])} ${Box<string>("written").get()}")
}
// output:
// 3 a
// n2
// 8 200
// 36 -1
// x
// 9 written
```

- **Type arguments are inferred** from a call's arguments (an extension's
  from its receiver too) and from the type expected of the call's result (a
  typed local's initializer, a returned value, a function's body, and the
  branches of an `if` or `when` and a block's last expression in those),
  never across statements. A
  lambda argument's parameters take their types from what is inferred
  before it, and its result can bind a type parameter (`R` above). They may
  be written out: `first<int>(xs)`, `Box<int>(1)`. A type parameter nothing
  binds is `generic.cannot-infer:<f>:<T>`, the wrong number written out is
  `generic.arity:<f>:<expected>:<written>`.
- **Monomorphized.** Each use names one copy of the generic for its type
  arguments (an instance): `Box<int>` and `Box<string>` are two classes,
  each compiled as if written out, so a call costs what a call of an
  ordinary function costs. Every module that uses `Box<int>` uses the same
  copy. A generic no code uses produces no code.
- **The body is checked once**, with each type parameter a type that has
  nothing but what every type has (`==`, being passed and stored). Calling
  a method or reading a field of a `T` is an error at the generic
  (`member:T.size`), unless a bound gives it that member (below).
- **Each instance is checked too**, with its own types. Ownership follows
  the type arguments: an instance holding a resource is a resource
  (`Box<Ticket>` is one, `Box<int>` is not), and an error that only an
  instance has names it (`context[generic-instance]: twice<Ticket>`).
  Every method of a generic class is part of each instance, so a method
  that copies a field of type `T` (`fun get(): T = this.value`) keeps that
  class from holding a resource. `own value: T` owns a resource argument
  and copies any other.
- **Defaults and delegates** are filled in with each call's type
  arguments: with `fun <T> boxedOr(value: T, box: Box<T> = Box(value))`,
  `boxedOr(1)` makes a `Box<int>` and `boxedOr("s")` a `Box<string>`. A
  generic class's property may be delegated (`var value: T by Slot(start)`),
  and its delegate is the instance its type arguments name.
- **Names in a generic's body** resolve where the generic is written, in
  every instance: its module's `private` declarations and, in a
  strict-imports package, its module's imports, whichever module uses it. A
  `private` generic is its module's alone (`name.private`), and another
  module's public generic of the same name is another generic.
- **Invariant.** `Box<Square>` is not a `Box<Shape>`.
- A generic whose instances make ever larger instances (`deep(Box(x))` in
  `deep`) is `generic.instantiation-depth:<f>`. A generic function may not
  share its name with another function (`generic.overload:<f>`). An extension
  is different: beside a generic one (`fun <T> Box<T>.show()`), one written for
  an instance (`fun Box<int>.show()`, `fun array<int>.last()`) is the more
  specific, and a call on that instance is its; every other instance calls the
  generic one (a program's own `fun Result<int>.isOk()` beside abla/result's, too).
  A generic function is called, not passed as a value
  (`generic.reference:<f>`). `where` clauses and `const` type parameters are
  reserved syntax ([Bounds](#bounds) says what was decided).
- **At compile time** generics behave as at run time: `#first([1, 2])`
  evaluates the instance the call names. `#` code in a generic's body runs
  per instance ([below](#compile-time-code-per-instance)).

Ownership errors in a concrete generic instantiation point to the first caller
in source order. A note keeps the helper's location and the instance's type
arguments. If that instance has several callers, the diagnostic adds
"and N other call sites". Nested generic helpers trace back to their caller;
errors in a generic definition itself keep the definition's location. If no
caller can be recovered, the original helper location is retained.

### Generic methods

A class's method may take type parameters of its own, besides its class's:

```abla
import "abla/io"

class Bag<T>(val items: array<T>) {
    fun <U> remap(f: (T) -> U): Bag<U> {
        val out: array<U> = []
        for (item in items) out.append(f(item))
        Bag(out)
    }

    fun <U> fold(start: U, step: (U, T) -> U): U {
        var total = start
        for (item in items) total = step(total, item)
        total
    }
}

fun main {
    val bag = Bag([1, 2, 3])
    val words = bag.remap { n -> "n$n" }
    println("${words.items[2]} ${bag.fold(0) { total, n -> total + n }} ${bag.remap<string> { n -> "$n!" }.items[0]}")
}
// output:
// n3 6 1!
```

- A call binds the method's type parameters as a generic function's call
  does (its arguments, the type expected of its result), and the class's
  from the receiver. Written out, the type arguments name only the method's
  own: `bag.remap<string>(…)`.
- It is made per receiver instance and type arguments, a direct call like
  any method's, and reaches what any method reaches: the class's fields and
  methods, its module's `private` names, a delegated property's delegate
  (`this.^level`), `this` of a resource class. `#` code in it runs per
  instance. A class without type parameters may have generic methods too.
- A method's type parameter may not reuse a name of its class's
  (`generic.method-shadows`). An interface's method takes no type parameters
  of its own (`generic.interface-method`): a call through an interface value
  would need each class's instance for each type argument. So a class's
  generic method doesn't answer an interface member either.
- Diagnostics and debug information name it by its class: `Bag.remap`.

### Bounds

`<T : Shape>` bounds a type parameter by an interface, and `<T : Shape &
Named>` by several. The body may then call the bounds' members on a `T`
(and pass a `T` where a `Shape` is expected), and every type argument must
be the interface or a class conforming to it, declared or by `extend`.
Each instance calls its class's own method, with no dispatch; an interface
type argument (`totalArea<Shape>(…)`) dispatches as any interface value
does.

```abla
import "abla/io"

interface Shape {
    fun area(): int
}

interface Named {
    fun name(): string
}

class Square(val side: int) : Shape, Named {
    fun area(): int = this.side * this.side
    fun name(): string = "square"
}

class Rect(val width: int, val height: int) : Shape {
    fun area(): int = this.width * this.height
}

fun <T : Shape> totalArea(items: array<T>): int {
    var total = 0
    for (item in items) total = total + item.area()
    total
}

fun <T : Shape & Named> describe(item: T): string = "${item.name()} of ${item.area()}"

class Gallery<T : Shape>(val items: array<T>) {
    fun largest(): int {
        var best = 0
        for (item in this.items) if (item.area() > best) best = item.area()
        best
    }
}

fun main {
    println("${totalArea([Square(2), Square(3)])} ${totalArea([Rect(2, 5)])}")
    println(describe(Square(4)))
    println("${Gallery([Rect(1, 2), Rect(3, 3)]).largest()}")
}
// output:
// 13 10
// square of 16
// 9
```

A bound tells you which methods exist. If an implementation changes the
element, the loop also needs [write access](ownership.md#parameters-borrow-var-and-own).
Put `var` on the array parameter even when the error points at the loop variable.

```abla
import "abla/io"

interface Actor { fun step(): int }

class Ball(var x: int) : Actor {
    fun step(): int { this.x += 1; this.x }
}

fun <T : Actor> advance(var actors: array<T>) {
    for (actor in actors) actor.step()
}

fun main {
    val team = [Ball(2)]
    advance(team)
    println(team[0].x)
}
// output:
// 3
```

A type argument that doesn't satisfy a bound is
`generic.bound:<f>:<T>:<type>:<interface>` (`totalArea([1, 2])`, or
`Gallery<string>` written as a type), and a bound that names no interface
is `generic.bound-not-interface:<f>:<T>:<bound>`.

### Generic interfaces

An interface takes type parameters as a class does: `interface Source<T>`
declares one interface per type argument, and `Source<int>` is one of them.
A class conforms to an instance (`class Numbers : Source<int>`, or `extend
Pair : Source<int>`), a generic class may conform to the instance for its
own type argument (`class Repeat<T> : Source<T>`), and an interface may
extend an instance (`interface Sized<T> : Source<T>`). Default members are
written once and run with each instance's types.

A generic function's parameter of an instance (`source: Source<T>`) takes
a value of any class conforming to one, and its type arguments come from
that conformance: `count(Numbers(3))` is `count<int>`. A bound may be an
instance, one naming the bounded parameter itself among them, so that
`<T : Ordered<T>>` takes a type that compares with its own kind. A value
of an instance's type dispatches as any interface value does. A `sealed
interface Result<T>` is sealed per instance: a `when` over a `Result<int>`
with an `is` arm for each of its classes' instances (`is Ok<int>`, `is
Failed<int>`) needs no `else`. A generic class's type arguments also come
from the interface instance expected of it: where a `Result<int>` is
expected, `Failed("bad")` is a `Failed<int>` (`class Failed<T> : Result<T>`).

```abla
import "abla/io"

interface Source<T> {
    fun at(index: int): T?
    fun all(): array<T> {
        val items: array<T> = []
        var index = 0
        var more = true
        while (more) {
            val item = this.at(index)
            if (item != null) items.append(item) else more = false
            index = index + 1
        }
        items
    }
}

class Numbers(val limit: int) : Source<int> {
    fun at(index: int): int? = if (index < this.limit) index * index else null
}

class Words(val words: array<string>) : Source<string> {
    fun at(index: int): string? = if (index < this.words.size) this.words[index] else null
}

fun <T> count(source: Source<T>): int = source.all().size

fun <T> allOf(source: Source<T>): array<T> = source.all()

interface Ordered<T> {
    fun compare(other: T): int
}

class Money(val cents: int) : Ordered<Money> {
    fun compare(other: Money): int = this.cents - other.cents
}

fun <T : Ordered<T>> largest(items: array<T>): T {
    var best = items[0]
    for (item in items) if (item.compare(best) > 0) best = item
    best
}

fun main {
    println("${allOf(Numbers(4))[3]} ${count(Numbers(3))} ${count(Words(["a", "b"]))}")
    val words: Source<string> = Words(["q"])
    println(words.at(0) ?? "-")
    println("${largest([Money(5), Money(9), Money(2)]).cents}")
}
// output:
// 9 3 2
// q
// 9
```

A type argument outside a bound that is an instance reads as one in
`generic.bound` (`generic.bound:largest:T:i64:Ordered<i64>`).

A bound that is an instance also binds the type parameters it names, from the
bounded type's conformance: in `fun <T, C : Source<T>> firstOf(c: C): T?`, a
`Numbers` that conforms to `Source<int>` makes `T` `int`, a `Repeat<string>`
makes it `string`, and an interface value `Source<int>` itself makes it `int`.
This runs after the arguments have bound what they bind (an argument that binds
`T` first wins, and a mismatch is `generic.bound`), and again for a bound
naming a parameter another bound bound (`<A, S : Source<A>, K : Sink<A>>`). A
type that conforms to two instances of the interface (`class Both : Marker<int>,
Marker<string>`) or to none leaves `T` open, so `generic.cannot-infer` stands
and the type arguments are written out (`idOf<int, Both>(…)`).

**Not in the language (decision #63).** Three generic forms were reserved; this is what was decided for each.

- **Associated types (`type Item` in an interface):** not planned. The failure they were reserved for, a bound
  that names its element type (`fun <T, C : Source<T>> firstOf(c: C): T?`), is the inference rule above. The
  reservation is dropped: `type Item` in an interface is an ordinary parse error
  (`E_PARSE_CLASS_MEMBER`), like any other member that is not a method.
- **`where` clauses:** deferred, still reserved (`E_PARSE_NOT_YET_SUPPORTED`). They would only restate what bounds say; if
  they come, they are sugar over `<T : Bound>` and never change what a class's methods are.
- **`const` type parameters (`class Matrix<const N: int>`):** deferred, still reserved (`E_PARSE_NOT_YET_SUPPORTED`).
  They are worth building together with a fixed-size array or vector type, not alone.

### Generic ordering

Use `<T: Ordered>` to compare values of the same type with `<`, `>`, `<=`,
and `>=`. Numeric scalars, `char`, strings, and nominal types over those
scalars satisfy the bound. Generic instances use the concrete scalar
operators, with byte order for strings and the usual floating-point
comparisons for NaN and signed zero.

Classes can opt into ordering through `Comparable<T>` from `abla/order`.
A class that implements `Comparable` over its own type satisfies `Ordered`.
The four relational operators compare the result of `left.compareTo(right)`
with zero. The operands are evaluated once, from left to right. Values
that compare to zero may still be unequal. The `==` and `!=` operators
retain their usual equality rules.

```abla
import "abla/io"
import "abla/order"

class Job(val priority: int, val name: string) : Comparable<Job> {
    fun compareTo(other: Job): int =
        if (this.priority < other.priority) -1
        else if (this.priority > other.priority) 1
        else 0
}

fun <T: Ordered> greater(a: T, b: T): T = if (a > b) a else b

fun main {
    val bigger = greater(3, 9)
    println("$bigger")
    val best = greater(Job(2, "read"), Job(5, "write"))
    println(best.name)
}
// output:
// 9
// write
```

Use `<T: Comparable<T>>` when the body needs to call `compareTo` directly.
A comparable scalar satisfies `Ordered` through its operators. An existing
user-defined interface such as `Ordered<T>` continues to work as an
interface bound.

### Compile-time code per instance

`#` code in a generic's body is evaluated for each instance, and in it a
type parameter is its type argument's type handle
([compiler API](compiler-api.md#generics)). An `if` whose condition is a
`#` type query on the type parameters (`compiler.typeConformsTo(T, "I")`,
`compiler.isResource(T)`, and `!`, `&&`, `||` of them) is decided for each
instance before the instance is checked, and keeps only the branch it
takes: the other may use what only some type arguments have. That is how a
generic specializes, with no specialization feature. The generic's own
check decides it for `T` by its bounds.

```abla
import "abla/io"
import "abla/compiler"

interface Hashable {
    fun hash(): int
}

class Key(val n: int) : Hashable {
    fun hash(): int = this.n * 31
}

class Note(val text: string)

fun <T> fingerprint(value: T): int =
    if (#compiler.typeConformsTo(T, "Hashable")) value.hash() else -1

fun <T> describe(value: T): string = "${#compiler.typeName(T)}: ${fingerprint(value)}"

fun main {
    println(describe(Key(2)))
    println(describe(Note("n")))
}
// output:
// Key: 62
// Note: -1
```

## Expressions and operators

Everything that can produce a value is an expression, including `if`, `when`
and blocks. From the tightest binding to the loosest:

| Level | Operators | Notes |
|---|---|---|
| postfix | `f(x)`, `a.b`, `a?.b`, `a[i]`, trailing lambda | `a?.b` skips the rest of the chain when `a` is `null` ([null-safe operators](#null-safe-operators)) |
| prefix | `-` `+` `!` `~` `#` `^` `await` | `#` applies to the whole postfix chain after it; `^name.member` reaches into the delegate |
| multiplicative | `*` `/` `%` | |
| additive | `+` `-` | |
| shift | `<<` `>>` `>>>` | |
| range | `..` `until` | not chainable |
| null default | `??` | right-associative; the right side may be `return`, `break` or `continue` |
| comparison | `<` `<=` `>` `>=` | |
| equality | `==` `!=` | |
| bitwise | `&`, then `^`, then `\|` | looser than `==`, as in C |
| logical | `&&`, then `\|\|` | short-circuit |
| assignment | `=` `+=` `-=` `*=` `/=` `%=` `&&=` `\|\|=` | right-associative |

`yield` takes the whole expression after it.

Two traps follow from the table:

- Bitwise operators bind more loosely than comparisons, so
  `x & 1 == 0` means `x & (1 == 0)`, which is `bitwise.type` (its help says
  to parenthesize). Write
  `(x & 1) == 0`.
- `^name` projects a delegated binding, and member access after it applies
  to the delegate: `^volume.maximum` is `(^volume).maximum`
  ([delegated bindings](#delegated-bindings)). Between two integers, `^` is
  XOR.

An assignment is an expression whose value is the assigned value. Arithmetic
compound assignment `place op= value` means `place = place op value`, so operator
functions apply to it. The place is evaluated twice, so it may contain only
names, literals, fields and indexes, never a call
(`E_PARSE_COMPOUND_ASSIGNMENT_TARGET`). Only names, fields, indexes and
`^name` can be assigned (`E_PARSE_ASSIGNMENT_TARGET`).

Boolean compound assignments update a mutable local or ordinary field of
type `bool`. `ready &&= check()` reads `ready`, calls `check()` only when it
was true, and assigns the resulting Boolean. `ready ||= check()` calls it
only when `ready` was false. The receiver of a field is evaluated once,
before the field is read. The assignment expression returns the assigned
value. For a subscript, global, or delegated binding, write the read and
assignment explicitly.

`==` and `!=` compare integers, floats, booleans and strings by value
(strings by their text; `NaN != NaN`). On class objects, arrays, maps and
closures they compare identity: whether both sides are the same object. Two
separately created objects with equal fields are not `==`. A nullable
reference compares to `null` by whether it holds a value. To compare
contents, write a function, such as a field-by-field `equals`. The same rules
hold at compile time. `<`, `<=`, `>` and `>=` order numbers, strings and objects of
a class that implements [`Comparable`](#generic-ordering) over its own type.
Anything else is `comparison.type`.

## Control flow

`if` and `when` are expressions when every branch produces a compatible
value. `when` compares its subject with each arm in order and takes the
first match; an arm may list several values:

```abla
import "abla/io"

fun describe(n: int): string = when (n) {
    0 -> "zero"
    1, 2 -> "small"
    else -> "other"
}

fun sign(n: int): int = if (n < 0) -1 else if (n > 0) 1 else 0

fun main {
    for (i in 0..3) print("${describe(i)} ")
    println("")
    val answer = when (sign(-5)) {
        -1 -> "negative"
        else -> "not negative"
    }
    val flag = true
    val word = when (flag) {
        true -> "yes"
        false -> "no"
    }
    println("$answer $word")
}
// output:
// zero small small other 
// negative yes
```

- A `when` with a value must be exhaustive. A `bool` subject may list `true`
  and `false`, an [enum](#enums) subject its variants, and a
  [sealed interface](#interfaces) subject an `is` arm for each of its classes.
  Any other subject needs a final `else` (`when.non-exhaustive`).
  `else` must be the last arm and appear once (`when.else-last`,
  `when.else-duplicate`). A repeated arm is `when.duplicate`: a repeated literal, or a constant (a named top-level `val`, a negated literal, `1 + 2`) of a value an earlier arm has.
- The subject is evaluated once. Arms may match integers, booleans, strings
  and `null`, and an interface subject `is A`: an instance of the class `A`,
  or of a class conforming to the interface `A`.
- An `if` without `else` is a statement.

Without a value, `when` takes the first arm whose condition is true. It means
the same as a chain of `if … else if`:

```abla
import "abla/io"

fun size(n: int): string = when {
    n > 100 -> "big"
    n > 10 || n < 0 -> "odd"
    else -> "small"
}

fun main {
    println("${size(500)} ${size(-1)} ${size(3)}")
    val n = 7
    when {
        n > 5 -> println("more than five")
    }
}
// output:
// big odd small
// more than five
```

- Each arm has one `bool` condition (`if.condition`): join several with `||`
  (`E_PARSE_WHEN_COMMA`). Conditions after the first true one aren't evaluated.
- A type test names its value: `shape is Circle -> shape.radius`
  (`E_PARSE_WHEN_SUBJECT`). The arm sees `shape` as a `Circle`, as in an `if`.
- `else` comes last (`E_PARSE_WHEN_ELSE`). Without it, the `when` is a statement,
  like an `if` without `else`.

Loops are statements. `for (x in source)` iterates over an array, the bytes
of a string, a generator, or a range: `a..b` includes `b`, and `a until b`
stops before it. A range is an ordinary `array<int>`. The loop variable is a
`val` (`assignment.immutable` if assigned).

```abla
import "abla/io"

fun firstNegative(values: array<int>): int {
    for (v in values) {
        if (v < 0) return v
    }
    0
}

fun main {
    for (i in 0 until 3) print("$i ")
    for (b in "ab") print("$b ")
    println("")
    var i = 0
    while (true) {
        i += 1
        if (i % 2 == 0) continue
        if (i > 7) break
        print("$i ")
    }
    println("")
    var n = 10
    do {
        n -= 3
    } while (n > 0)
    println("$n ${firstNegative([3, -2, -5])}")
}
// output:
// 0 1 2 97 98 
// 1 3 5 7 
// -2 -2
```

An array loop takes the length **once**, when the loop starts. It reads
the element at each index as it goes. Appending elements won't add more
iterations. Removing elements can skip a shifted value or leave a later
index out of bounds, which stops the program.

To keep only some elements, use `filter` from `abla/array/query`. To remove
items in place, walk the indices backwards so the elements that shift
have already been visited.

```abla
import "abla/io"
import "abla/array/query"

fun main {
    val a = [1, 2]
    for (x in a) {
        print("$x")
        if (x == 1) a.append(3)
    }
    println(" size=${a.size}")

    val values = [0, 0, 1]
    val kept = values.filter { x -> x != 0 }
    println("kept ${kept.size}")

    var i = values.size
    while (i > 0) {
        i -= 1
        if (values[i] == 0) values.removeAt(i)
    }
    println("left ${values.size}")
}
// output:
// 12 size=3
// kept 1
// left 1
```

`for (i, x in xs)` binds the position of each element as well: `i` is an `int` counting from 0, `x` the element, both `val`s. It works over
every source a `for` takes (an array, the bytes of a string, a range, a generator). The position is the element's, so `continue` still counts
it, and a lambda made in the body keeps the `i` of its own pass. Labels and `@unroll` go before the loop as always. (The compiler reads it as
a counter beside the plain loop, `val i = counter` at the top of the body, so nothing else changes: `for ((i, x) in xs)` is not this form.
A `val i` of your own in the body is a duplicate, as any second `val` of a name in a block; a `val x` shadows the element, as it does in a plain `for`.)

```abla
import "abla/io"

fun main {
    for (i, name in ["a", "b", "c"]) {
        if (i == 1) continue
        print("$i:$name ")
    }
    println("")
    for (i, b in "hi") print("$i=$b ")
    println("")
}
// output:
// 0:a 2:c 
// 0=104 1=105 
```

A range counts down with `downTo` and in steps with `step`, in the header of a `for`: `9 downTo 0` is 9, 8, ... 0 (both ends included), `0 until 10 step 3`
is 0, 3, 6, 9, `0..10 step 5` is 0, 5, 10, and `10 downTo 0 step 4` is 10, 6, 2. Both ends and the step are read once, before the loop. A step is a whole number of 1
or more (a literal below 1 is a parse error, `E_PARSE_FOR_STEP`; another stops the program: `panic: a step is a whole number of 1 or more, got 0`), and a range with no element runs nothing.
The ends and the step are `int`s here (a narrower integer type widens, which a plain `0 until n` does not), and the number of elements is worked out so that no end or step wraps: `0 until 5 step 9223372036854775807` runs once, and `9223372036854775807 downTo -9223372036854775808 step 9223372036854775807` three times. A loop of 2^63 elements or more is not supported: the program stops when the loop starts (`panic: a range of 9223372036854775808 or more elements can't be looped over`, as for `9223372036854775807 downTo -9223372036854775808`, which has 2^64), where it used to run nothing. A full `@unroll` needs literal ends. `i, x` count the elements
(`for (i, x in 10 downTo 0 step 5)` is 0:10, 1:5, 2:0). They are loop forms, not arrays: `val r = 5 downTo 0` is an error (`0 until n` as a value is an `array<int>`).

```abla
import "abla/io"

fun main {
    for (i in 3 downTo 1) print("$i ")
    for (i in 0 until 10 step 4) print("$i ")
    for (i, x in 9 downTo 0 step 4) print("$i:$x ")
    println("")
}
// output:
// 3 2 1 0 4 8 0:9 1:5 2:1 
```

- `break` leaves the innermost loop; `continue` starts its next iteration.
  Outside a loop they are `break.outside-loop` and `continue.outside-loop`.
- A loop may have a label: a name followed directly by `@` (no space), before
  `while`, `do` or `for`. `break@name` leaves the loop labeled `name` and
  `continue@name` starts its next iteration (a `do … while` tests its
  condition first), from any loop inside it; the `@` and the name follow the
  keyword with no space. They may stand wherever `break` and `continue` may,
  including the right side of `??`. Leaving runs the drops and `defer`s of
  every scope left, innermost first, and compiles to a plain jump. A labeled
  `do { … } while (false)` is a block with several exits:

  ```abla
  import "abla/io"

  fun classify(n: int): string {
      var kind = "small"
      done@ do {
          if (n < 0) { kind = "negative"; break@done }
          outer@ for (row in 0 until n) {
              for (column in 0 until row) {
                  if (column * row == 6) { kind = "six"; break@done }
                  if (column > 2) continue@outer
              }
          }
      } while (false)
      return kind
  }

  fun main {
      println("${classify(-1)} ${classify(2)} ${classify(4)}")
  }
  // output:
  // negative small six
  ```

  A label names a loop of the same function only: one no loop around the
  jump has (a lambda doesn't see its caller's loops) is
  `break.unknown-label:<name>` / `continue.unknown-label:<name>`, and a loop
  inside another taking the outer one's label is `loop.label-shadowed:<name>`:

  ```abla error
  fun main {
      rows@ for (row in 0 until 3) {
          rows@ while (true) break@rows   // error: loop.label-shadowed:rows
          continue@columns                // error: continue.unknown-label:columns
      }
  }
  ```

  A label is unrelated to an annotation, which is `@name` before a
  declaration or, as with `@unroll` below, before a loop and its label.
  A `while (true)` that `break@` its own label can end, so its
  type is `void`, not `never`.
- `@unroll(n)` before a loop (on its line or the one above, before any
  label) asks the optimizer to copy its body `n` times per iteration, and
  `@unroll` alone to unroll it fully, which needs a constant trip count: a
  `for` over `a until b` or `a .. b` with integer literals. It is a hint, on
  the CPU and in a [kernel](#gpu-kernels) alike (CUDA's `#pragma unroll`): it
  never changes what the loop computes, an unoptimized (`--fast`) build
  ignores it, and `@unroll(1)` keeps a loop rolled. Between the parentheses,
  spaces and comments, also comments over several lines, are allowed around the
  count. Outside comments, the count must start on the line of the `(`: a line
  end before it is `E_PARSE_UNROLL_COUNT`, and so are any other text after the
  count and a count that is not a whole number from 1 to 9999. After the count,
  a line end that is not inside a comment or a string, or the end of the file,
  before the `)` is `E_PARSE_EXPECTED_TOKEN`. `@unroll` on a loop
  without a constant trip count is `unroll.trip-count`, and `@unroll` before
  anything but a loop is `E_PARSE_UNROLL_TARGET`:

  ```abla
  import "abla/io"

  fun main {
      var total = 0
      @unroll
      for (i in 0 until 4) total = total + i
      @unroll(2) while (total < 100) total = total * 3
      println("$total")
  }
  // output:
  // 162
  ```
- `return` leaves the innermost function or lambda; a bare `return` returns
  `void` (`return.type`, `return.outside-function`).
- Conditions must be `bool` (`if.condition`, `while.condition`,
  `do-while.condition`).
- All of these behave the same at compile time.

## Ownership and resources

Ownership has its own page, [ownership.md](ownership.md). In brief:

- Plain values (`int`, `bool`, `f64`, `string`, ...) are copied. Ordinary
  class objects, arrays and closures are *managed references*: they are
  shared freely and collected automatically, but a function changes an
  object it receives only through a `var` parameter, and an alias may not
  observe a change made after it was taken
  ([details](ownership.md#changing-objects-through-references)).
- `resource class` declares an *affine* type, whose values have one owner.
  Ownership moves with `move(x)`, and `drop()` runs exactly once when the last
  owner goes away
  ([details](ownership.md#resources-values-with-one-owner)). A class that
  stores an affine value is affine too.
- Parameters borrow by default. `var p: T` borrows exclusively for one call;
  `own p: T` takes ownership
  ([details](ownership.md#parameters-borrow-var-and-own)).
- Iterating over an array of resources borrows each element, and iterating
  over `move(array)` takes each one out
  ([details](ownership.md#collections-of-resources)).
- `Shared<T>.get()` views and `borrow(source)` results are tied to their
  owner by a control-flow check (`E_BORROW_CONFLICT`)
  ([details](ownership.md#borrowed-views-and-borrow-results)).
- `Cell<T>`, `Shared<T>`, `Weak<T>` and `Mutex<T>` make sharing explicit
  ([details](ownership.md#sharing-cell-shared-weak-mutex)).
- Closures are `Fn`, `FnMut` or `FnOnce` depending on what they do to their
  captures; `move { ... }` moves resources into a closure
  ([details](ownership.md#closures-and-ownership)).

## Scoped allocation regions

`region { ... }` runs a block whose allocations are all reclaimed when it
ends. Only a scalar result (`int`, `bool`, `f64`, ...) may leave it; the
compiler rejects anything that would let a region-owned value outlive the
block. See [regions.md](regions.md) for the rules and an example.

Inside the block, a store is allowed when it goes into an object the region
made and that holds only region memory or memory the region may keep. An
object made from an outer value, or one whose field was set to an outer
array, is no longer the region's own, and storing a region string through it
is refused, since the string would then sit in memory that outlives it.
[regions.md](regions.md#storing-into-the-regions-own-objects) lists what
counts as the region's own, through calls, `val` lambdas and block values.

## Memory management

Ordinary objects, arrays, strings and closures are reclaimed by a precise
garbage collector, cycles included. Resources are destroyed
deterministically instead ([ownership.md](ownership.md)), and regions
reclaim whole blocks of allocations at once.

- Hosted native programs collect automatically, under allocation pressure:
  every allocating function is a possible collection point. Wasm and
  freestanding programs collect only when they call `memoryCollect()`.
- `memorySetManualCollection()` switches a hosted program to manual
  collection. A call to it that `main` can reach compiles the program
  without the automatic collection points.
- `memorySetLimit` and `memorySetCollectionGrowth` turn on pressure
  collection on any target.
- Every program has a hard limit on the total memory it allocates, one GiB
  by default, adjustable with `abla/memory`. Exceeding it is a controlled
  panic, raised before the allocation happens. A program whose reachable
  data stays just under its limit also reaches that panic, instead of
  collecting on nearly every allocating call.
- Native buffers owned by resources stay in place until they are dropped or
  their region ends.

See [standard-library.md](standard-library.md) for `abla/memory`.

## Compile-time execution

Compile-time execution has its own page, [compile-time.md](compile-time.md).
In brief:

- `#expression` evaluates an expression during compilation and stores the
  result in the program as a constant. `#` binds to the operand right after
  it, call and member chain included: `#f() + 1` is `(#f()) + 1`
  ([details](compile-time.md#expression)).
- `compile fun` declares a function that exists only during compilation;
  ordinary functions work in both phases
  ([details](compile-time.md#compile-fun)).
- A top-level `#expression` is an action, run for its effect after semantic
  analysis ([details](compile-time.md#top-level-actions)).
- `compile val` / `compile var` hold one value for the whole compilation,
  shared by every compile-time evaluation
  ([details](compile-time.md#compile-val-and-compile-var)).
- Files, environment, processes, network, clock and randomness need a
  capability, authorized in `abla.toml` and requested with
  `#compilerGrant` ([details](compile-time.md#capabilities-files-environment-processes-network)).
- Reflection, transforms and generated code are the `abla/compiler` module
  ([compiler-api.md](compiler-api.md)).

Typed deferred-expression reflection also exposes deterministic state access
paths. Paths are rooted at semantic parameters, receivers, locals, or globals
and retain field, constant/dynamic index, `Cell`, delegate, and conservative
wildcard projections. Function summaries propagate those paths through calls
by substituting resolved arguments; recursion or an unavailable body widens to
an explicit unknown result. Extensions may compare read and write paths for
prefix-aware invalidation and may lift a recorded expression into a generated
function only by listing explicit, ownership-safe captures (see
[compiler-api.md](compiler-api.md)).

## Compile-time subparsers

`$name` invokes a registered compile-time subparser at the current source
cursor. The handler returns an ordinary expression, so its result is usable at
runtime or under `#`. Handlers may delegate delimited regions back to the Abla
expression parser, which makes parser stacks and template interpolation
possible. Registration staging, cursor ownership, determinism, and hygiene are
specified in `docs/subparsers.md`.

A handler may record a deferred extension request containing a syntax handle,
payload, namespace, and Abla finalizer. The finalizer can inspect the syntax and
target declaration metadata, then return one bounded virtual module. The
combined handwritten/generated program passes normal semantic, ownership,
effect, IR, and backend validation atomically. Generated identifiers carry a
compiler-only hygiene marker that source and ordinary syntax builders cannot
mint. Complete overload/conversion maps and populated generic substitutions
remain later refinements.

## Cleanup, generators, tasks, and threads

These have their own page, [concurrency.md](concurrency.md). In brief:

- `defer { ... }` runs cleanup when the enclosing block ends, however it
  ends; several `defer`s run last-registered first
  ([details](concurrency.md#defer)).
- `generator { ... yield value ... }` produces a `Generator<T>` for a `for`
  loop. It is lazy: the body runs as far as the next `yield` each time the
  loop asks, and leaving the loop early closes it, running its `defer`s
  ([details](concurrency.md#generators)).
- `task { ... }` is a cooperative coroutine (`Task<T>`); `await` runs it
  and returns its result ([details](concurrency.md#tasks)).
- `thread { ... }` starts an OS thread (`Thread<T>`); `await` joins it. A
  thread may capture a `val` holding a number, `bool`, `string` or enum,
  `Shared`, `Mutex` and `Weak` handles, `TVar`s and channels
  ([details](concurrency.md#threads)).

## Transactions

A `TVar<T>` is a variable that threads share and change only inside
`atomic { ... }`: each `atomic` block runs as one indivisible step (a
transaction). Other threads see all of its writes or none of them, and a
block that read something another thread changed meanwhile runs again by
itself. A `TVar` is a [delegate](#delegated-bindings), so a binding or a
class property delegated to one reads and writes through the transaction:

```abla
import "abla/io"

class Account(val owner: string, var balance: int by TVar(0)) {
    fun deposit(amount: int): void {
        balance += amount
        return
    }
}

fun transfer(from: Account, to: Account, amount: int): bool = atomic {
    if (from.balance < amount) false
    else {
        from.balance -= amount
        to.deposit(amount)     // a helper that reaches a TVar: fine inside `atomic`
        true
    }
}

fun main {
    val ada = Account("ada")
    val bob = Account("bob")
    atomic { ada.deposit(50) }
    println("${transfer(ada, bob, 30)} ${transfer(ada, bob, 30)}")
    println(atomic { "${ada.balance} ${bob.balance}" })
}
// output:
// true false
// 20 30
```

- `TVar(value)` makes one (`TVar<int>`, ...); `getValue()` and `setValue(v)`
  read and write it, and `var x by TVar(v)` (a local, a global or a class
  property) does that through `x`. Its type may not be a resource or affine
  (`stm.resource:TVar<T>`). `TVar` is the generic class `TVar<T>` of
  `abla/stm`, which a program that names it has without importing it (a
  declaration of its own called `TVar` wins); its instances are the
  runtime's transactional variables themselves, so making, reading and
  writing one costs what the runtime's calls do.
- A delegate class conforming to `abla/stm`'s `Transactional` interface (as
  `TVar` does) is a transactional delegate: a binding delegated to one may
  be read and written inside `atomic` and shared by threads, as one
  delegated to a `TVar` may. Such a class's own `getValue` and `setValue`
  are checked as any code a transaction runs (their effects, what they
  change), so a library delegate built on TVars works like a TVar.
- `atomic { ... }` is an expression worth its block's value. Inside another
  transaction it joins that one: both commit together.
- `retry` gives up the attempt and waits until a TVar the block read changes,
  then runs it again: a block that can't proceed yet (an empty queue, a
  balance too low) just says so. `retry` is a name like any other: a local or
  function called `retry` hides it. Reading the clock cannot wake a waiting
  transaction. For a deadline, have a timer change a TVar the transaction
  reads before `retry` (see [waiting with a deadline](concurrency.md#waiting-with-a-deadline)).
- `atomic { a } orElse { b }` runs `b` when `a` retries, after undoing what
  `a` wrote; when `b` retries too, the whole transaction waits for a change
  to anything either read. `orElse` may follow another `orElse`.
- When no other execution can overlap it, a transaction runs directly with
  an undo log. A `retry` that no `orElse` takes panics when no peer can
  change what the block read (`retry can never wake`). A panic contained by
  a checked export rolls the transaction back.
- On `wasm32-wasi-threads`, overlapping transactions use per-worker logs.
  A worker waiting in `retry` publishes its roots so a shared collection can
  proceed. The target uses legacy WebAssembly exception handling to unwind
  reachable transaction attempts, including plain `atomic` blocks that
  conflict. Ordinary `wasm32-wasi` uses that exception path for an
  `orElse` alternative that can reach `retry`.
- `#` code runs transactions as plain code, with the same results.

```abla
import "abla/io"

var stock: int by TVar(10)

// Takes `wanted` from the stock, or whatever is left, or nothing.
fun take(wanted: int): int = atomic {
    atomic {
        stock -= wanted
        if (stock < 0) retry   // undone: the next alternative runs
        wanted
    } orElse {
        atomic {
            if (stock == 0) retry
            val left = stock
            stock = 0
            left
        } orElse { 0 }
    }
}

fun main {
    println("${take(4)} ${take(4)} ${take(4)} ${take(4)} ${#take(12)}")
}
// output:
// 4 4 2 0 10
```

Threads share TVars like `Shared` handles: a thread may capture one, and a
global `TVar` or a global delegated to one is a global threads may reach
([concurrency.md](concurrency.md#threads)). To pass jobs between threads,
use a [Channel](concurrency.md#channels). This example shows how `retry`
works with a single slot. Two producers retry while the slot is full and
the consumer retries while it is empty.

```abla
import "abla/io"

var slot: int by TVar(0)      // 0: empty

fun produce(from: int, count: int): int {
    for (value in from until from + count) {
        atomic {
            if (slot != 0) retry
            slot = value
        }
    }
    count
}

fun main {
    val one = thread { produce(1, 100) }
    val two = thread { produce(101, 100) }
    var sum = 0
    for (index in 0 until 200) {
        sum += atomic {
            if (slot == 0) retry
            val taken = slot
            slot = 0
            taken
        }
    }
    println("${await one + await two} values, sum $sum")
}
// output:
// 200 values, sum 20100
```

### What a transaction may do

An attempt that conflicts is thrown away and run again, so a transaction may
change only what can be put back. The compiler checks:

| Diagnostic | Cause |
|---|---|
| `stm.outside-atomic:<what>` | A TVar (or `retry`) reached outside any transaction: a function or method that reaches one outside an `atomic`, itself or through what it calls, runs only inside a transaction, and `main`, a global's initializer, a lambda (other than a transaction's body) and a top-level action can't be inside one |
| `stm.effect:<effect>` | A transaction's body, or anything it calls, prints or reads the standard streams (`io`), touches the file system (`filesystem`), the network (`network`) or native code (`native`), or starts a thread or task (`thread`). Reading the clock, random numbers and the environment is allowed |
| `stm.resource:<name>` | A `TVar` of a resource or affine type (`stm.resource:TVar<Ticket>`), or a resource-typed local declared in a transaction (`stm.resource:ticket`): an abandoned attempt would skip its drop |
| `stm.value:<type>` | A `TVar` of a type that can change once made ([what a TVar can hold](#what-a-tvar-can-hold)) |
| `stm.outside-mutation:<what>` | Inside a transaction, a change to anything but a TVar or what the transaction made (its own locals and the objects they hold): assigning a captured local, a global or a field, changing an outside object (a field, an element, a mutating method, a `var` argument), replacing an outer delegate, or calling a function that changes a global. A local that was given an outside object (`val q = log.lines`) is that object, and a lambda passed to a `var` parameter runs in the transaction, so its changes count too |
| `stm.control:return` | `return` inside a transaction's body, which is a closure: it would leave only the block |
| `stm.orElse-type:<a>:<b>` | The alternatives of an `orElse` have unrelated types |

```abla error
import "abla/io"

var balance: int by TVar(10)

fun main: int = atomic {
    println("balance $balance")
    balance
}
// error: stm.effect:io:println
```

### What a TVar can hold

A TVar holds values that never change once made: numbers, `bool`, `string`,
enums, another `TVar` or a channel, optional forms of these, and classes whose
fields are all `val`s of such types. To change an object, assign a new one:

```abla
import "abla/io"

var seat: Seat by TVar(Seat("free", 0))

class Seat(val name: string, val version: int)

fun reserve(name: string): bool = atomic {
    val free = seat.name == "free"
    if (free) seat = Seat(name, seat.version + 1)
    free
}

fun main {
    println("${reserve("Ana")} ${reserve("Rui")} ${atomic { seat.name }}")
}
// output:
// true false Ana
```

An array, a map, a function or a class with a `var` field is
`stm.value:<type>`. Code could keep such an object after the transaction and
change it while another thread reads it. For a queue between threads use a
[channel](concurrency.md#channels). For a list or map that threads share, put
it in a resource class behind a [`Mutex`](ownership.md#sharing-cell-shared-weak-mutex).

## Modules and imports

Each source file is a module. `import "path"` makes another module's
top-level declarations available. A path is relative to the importing file,
except `abla/...`, which names a standard-library module. `as name` binds the
module to an alias instead, so its declarations are reached as
`name.declaration`:

```abla file=shapes/geometry.ab
class Rect(val width: int, val height: int)

fun area(rect: Rect): int = rect.width * rect.height

val unit = Rect(1, 1)
```

```abla file=shapes/ids.ab
private var issued = 0

fun nextId(): int {
    issued = issued + 1
    issued
}
```

```abla
import "abla/io"
import "shapes/ids.ab"

fun main {
    println("${nextId()} ${nextId()}")   // `issued` isn't visible here
}
// output:
// 1 2
```

```abla
import "abla/io"
import "shapes/geometry.ab" as geo

fun main {
    val r = geo.Rect(3, 4)
    println("${geo.area(r)} ${geo.area(geo.unit)}")
}
// output:
// 12 1
```

- Imports are top-level declarations. A module is loaded once however many
  modules import it. Two modules may import each other: a cycle of imports
  is allowed, and each module sees the other's declarations. (A cycle of
  *packages* is `E_PACKAGE_CYCLE`, see [packages.md](packages.md).) A path
  that names no file is `E_IMPORT_NOT_FOUND`.
- Without an alias, a module's public top-level declarations are available
  by their short names. Two imports can expose the same name. A type
  annotation considers type declarations, and a call considers callable
  declarations. Functions from different modules participate in the same
  overload ranking, so argument types can select one of them. A use with
  equally good candidates from different modules reports
  `E_IMPORT_UNQUALIFIED_AMBIGUOUS` at the name, naming the modules. Qualify
  the use through an import alias to select a module. Local bindings and the
  importing module's own declarations still hide imported declarations.
  Use `--strict-imports=error` to check for collisions at the import itself,
  including names the module never uses. See the
  [overlapping import examples](tour/10-modules.md#when-imports-share-a-name).
- [Strict imports](#strict-imports) are the default. Import a module to use
  its public declarations, or import a module that passes them on with
  `export import`. A module with the deprecated `visibility = "flat"`
  setting can also see public names from modules it never imports.
- Two modules that both declare a name (`symbol.duplicate`) are
  kept apart by aliasing one import, or, when one module stands in for the
  other, by a [remap](packages.md#import-remaps) in the root `abla.toml`,
  which gives every module of the build the same one.
- An alias belongs to the importing module only, and it is a compile-time
  namespace, not a value (`E_IMPORT_ALIAS_USED_AS_VALUE`). It reaches the
  module's own declarations and those its `export import`s pass on; two passed
  on under one name are `E_IMPORT_ALIAS_MEMBER_AMBIGUOUS` unless the module
  declares the name itself. Importing a
  module doesn't expose the aliases *it* uses. Other alias errors:
  `E_IMPORT_ALIAS_DUPLICATE` (one alias bound twice),
  `E_IMPORT_ALIAS_TARGET_DUPLICATE` (one module imported twice),
  `E_IMPORT_ALIAS_MEMBER_UNKNOWN`. The compiler also rejects aliases of the implicit runtime module
  `abla/runtime/self` (`E_IMPORT_RUNTIME_ALIAS`).
- `private` before a top-level declaration (`fun`, `val`, `var`, `class`,
  `interface`, `type`, an extension function or field) makes it visible only
  in its own module. Two modules may each have a private declaration of one
  name, and another module's private name never clashes with or hides a
  public one. Using one from another module is `name.private`, through an
  alias `E_NAME_PRIVATE`, and `@export` on one is `private.export`.
  (`internal`, for a package, is reserved.) The standard library never reads
  a program's global `val`s and `var`s (`library.program-global`).
- A program's declaration named like a built-in (`Cell`, `Shared`, `Mutex`,
  `Map`, `filledArray`, `move`) hides the built-in in its own module and in
  the modules that import it, as a type too (`val c: Cell = Cell(1)`). Other
  modules, and the standard library, keep the built-in.
- Names are lexical: code resolves names as the module it is written in
  sees them. A module's `#` code sees its private declarations. So do the
  modules generated for it (the members `compiler.addConformance` adds, a
  `compilerGenerateModule` source): they see names as the module that
  requested them does. So does a subparser's expansion: a name its handler
  builds (`syntaxIdentifier`, `syntaxCall`, `syntaxAssign`) means what it
  means in the module that invokes the subparser. A generic's body sees
  names as the module that declares it does, wherever it is instantiated.
- A declaration's identity (for native symbols and reflection) comes from
  the module that defines it, not from an importer's alias, so renaming an
  alias renames nothing in the output.
- Compile-time and run-time code import the same modules. Each declaration
  is kept or dropped for its phase.

An import argument may also be a compile-time *source provider* call that
returns an `ImportSource`, such as `github("owner/repository")`. Providers,
`abla.lock` and vendoring are described in [packages.md](packages.md):

```abla fragment
import github("AndreBaltazar8/abla-mvc") as mvc
```

### Strict imports

Imports are strict: each module sees its own declarations and those of the
modules it imports without an alias, and nothing else. That is the default
for a package that doesn't say, and what `visibility = "imports"` in its
`abla.toml` says explicitly; a package can still opt out (below). `export import "path"` imports a module
and passes its declarations on, as if declared here, to the modules that
import this one:

```toml file=abla.toml
visibility = "imports"
```

```abla file=shapes/facade.ab
export import "geometry.ab"
import "ids.ab"

fun describe(rect: Rect): string = "${area(rect)} #${nextId()}"
```

```abla
import "abla/io"
import "shapes/facade.ab"

fun main {
    val r = Rect(2, 3)    // geometry.ab's, passed on by the facade
    println("${area(r)} ${describe(r)}")
}
// output:
// 6 6 #1
```

A name the module reaches any other way, here through the facade's own
import, is `E_NAME_NOT_IMPORTED`, and its `help:` line is the import to add:

```toml file=abla.toml
visibility = "imports"
```

```abla error
import "shapes/facade.ab"

fun main: int = nextId()
// error: E_NAME_NOT_IMPORTED
// error: add: import "./shapes/ids.ab"
```

#### Methods of built-in types need no import

Selected standard library methods on built-in types (`string`, `array<T>`, `Map<K, V>`, the integer types) need no import: a call
`"  x ".trim()` finds `trim` in `abla/text` without a line for it. There are 42 such names: `abla/text` has `trim`, `trimStart`, `trimEnd`, `startsWith`,
`endsWith`, `contains`, `indexOf`, `lastIndexOf`, `split`, `splitWhitespace`, `join`, `replace`, `uppercase`, `lowercase`, `repeat`, `padStart`,
`padEnd`, `sorted`, `isValidUtf8`, `codePointAt`, `codePointSlice`, `codePointCount`, `removePrefix`, `removePrefixOrNull`, `removeSuffix`, `removeSuffixOrNull`, `substringBefore`, `substringAfter`, `substringBeforeLast`,
`substringAfterLast` and `splitOnce`; `abla/array` has `mapped`, `appendAll`, `removeLast`,
`removeAt`, `sortedBy`, `any`, `all`, `sorted` and `contains`; `abla/integer` has `parseInt` and `countLeadingZeros`; `abla/map` has `getOrDefault`
and `entries`. The list is `src/prelude.ab`'s table, which `tools/test-prelude-index.sh` checks against the library.

For `lines`, `ifEmpty` and `splitExact`, import `abla/text`. For `removeLastOrNull`, import `abla/array`.
For `getOrNull`, import the receiver’s module (`abla/text` or `abla/array`).
Free functions need imports too (`textJoin` still is `E_NAME_NOT_IMPORTED`, and so is `println`, which stays in `abla/io`).

```abla
import "abla/io"

fun main {
    val words = "  one two  three ".trim().splitWhitespace()
    println("${words.size} ${words.join("-")} ${"42".parseInt() ?? 0}")
}
// output:
// 3 one-two-three 42
```

- The module is loaded for a program that calls one of the names as a member (`.name(`, `.name {`) in any of its files, and for no other: a program
  that calls none builds as before, at the same cost. A call is found by its text, before types are known, so `contains` and `sorted`, which two modules
  declare for different receivers, load both, and a name in a string loads its module for nothing.
- A name that a class or an extension function of your program (or of a module it imports) declares too, as `Path.entries()` of `abla/fs` is a
  `entries`, is not searched for in the prelude, since the call may be that one's: the call is `method.unknown` with the import to add, as it was.
- Your own declaration wins, without an error: an extension function you write for the same receiver and parameter types (`fun string.trim(): string`),
  in any module of the program, takes the library's place, with or without `import "abla/text"`. One with other parameter types is an overload, and both
  stay when the module is imported (a name you declare is not searched for in the prelude, below). A member of a class of yours with the name is unaffected.
- An explicit `import "abla/text"` still works and still counts as a use. It is reported as unused (`W_UNUSED_IMPORT`) when nothing in the module
  uses what it declares: the line was needed for the methods before, and is not now.

#### An index for a directory

A directory's modules can be fronted by one file that only `export import`s
them, an *index*. A module that uses several of the directory's files imports
the index, one line where it imported each file:

```abla file=shapes/index.ab
export import "geometry.ab"
export import "ids.ab"
```

```abla
import "abla/io"
import "shapes/index.ab"

fun main {
    println("${area(Rect(2, 3))} ${nextId()}")   // geometry.ab's and ids.ab's, through the index
}
// output:
// 6 1
```

- Name it `index.ab`, beside the files it fronts. A directory is not a module
  path: `import "shapes"` brings in no declaration (an unused import), and
  `import "shapes/index.ab"` is the index. (A library's entry file does the same for the whole library:
  `ablac new name --lib` makes `src/lib.ab` an index over its modules.)
- The index passes on only what the files declare without `private`; a file it
  does not list stays out of reach (strict imports say `E_NAME_NOT_IMPORTED`).
  When two files expose the same short name, a module importing the index
  resolves each use as if it had imported both files.
- A file of the directory imports its siblings directly, not through the index:
  a file that imports the index it is part of makes a cycle of imports.
- Importing the index loads every file it lists, used or not, as importing each
  would; list what the directory's users need, and give a directory's rarely
  used files an index of their own.

- A module that isn't strict passes on everything it reaches, as today. A
  strict package may import a flat one and the other way round.
- The standard library is a strict package. A module that fronts another
  passes it on with `export import`, so `import "abla/fs"` gives `Path`
  although `abla/fs` declares nothing itself; `abla/net`, `abla/random` and
  `abla/process` do the same. The runtime the compiler adds to every program
  (`abla/runtime/self` and its target's platform module) and `abla/stm` are
  seen by every module without an import. A library module's other files
  (such as its native bindings) aren't API: a flat program reaches their
  names through the module that imports them, and a strict one doesn't, which
  E_NAME_NOT_IMPORTED says.
- A class's own members, named arguments and a declaration's own parameters
  and locals aren't looked up this way. Aliases, `private` and
  `E_IMPORT_UNQUALIFIED_AMBIGUOUS` work as in any module.
- An extension function or extension operator is seen only where its module
  is: a call `p.doubled()` or `p + q` that resolves to one of a module this
  one doesn't import (an import under an alias counts: a member call has no
  qualifier) is `E_NAME_NOT_IMPORTED`, with the import to add. An extension
  declared in its receiver type's own module (`fun Point.tripled()` beside
  `class Point`) is one of the type's methods and is seen wherever the type
  is; one of a built-in type (`string.startsWith` of `abla/text`) is not.
- Only the overloads a module sees are candidates. When only an overload of
  a module it doesn't see fits, the call is `E_NAME_NOT_IMPORTED` naming that
  module. When a seen one fits, it is chosen even if an unseen one would fit
  better.
- Names passed on by `export import` participate in the same use-site lookup
  as direct imports. An imported module's own declaration of a name hides
  what it passes on under that name.
- A subparser's text (`$mvcview <main class="shell">…`) is the subparser's to
  read: a word there that names a declaration elsewhere is no use of it. The
  expressions the subparser parses from the source as Abla
  (`parserParseAblaExpression`) are code, and their names are checked as any
  other.
- Flat is the opt-out, for code that hasn't been migrated: `visibility = "flat"`
  (or the older spelling `"program"`) keeps a package flat, where every module
  sees every name the program declares, and `--flat-imports` (on `ablac build`,
  `test` or `run`) builds a program whose manifest doesn't say flat (a package that says `visibility = "imports"` stays strict); a
  repository whose scripts call the compiler many times sets the manifest key
  instead. With `--strict-imports=warn` it
  also builds flat, and each diagnostic strict imports would give it is a
  warning, with its `help:`. A module strict only by default says how to opt
  out in a second `help:` line of its `E_NAME_NOT_IMPORTED`. Flat is deprecated
  and goes away once downstream code has migrated (decision #66): the flag or a
  flat manifest prints one `warning[W_FLAT_IMPORTS_DEPRECATED]` per build and
  place, which `ABLA_ALLOW_FLAT_IMPORTS=1` silences ([packages](packages.md)).
- To migrate, `ablac build app.ab -o app --flat-imports --visibility-report report.tsv`
  builds as usual and writes every name each module would lose, with the
  import to add, and each extension, operator and overload call that relies
  on a module it doesn't import (a seventh column says `member` or
  `overload`); `ablac run tools/fix-imports.ab -- report.tsv` adds those
  imports. A new import that makes a name ambiguous needs an alias, which the
  next build reports.
- A name from a standard-library file that isn't a module's entry (`abla/yaml/document.ab`, say) is internal: the error
  names the public module(s) that offer the surface. Nor can the file itself be imported: by name it isn't found, and by
  its absolute or relative path it is an `E_IMPORT_INTERNAL` (as the target of an `[imports]` remap, an
  `E_IMPORT_REMAP_INVALID`) that says it is part of the library's own implementation (a copy of the file in your project is
  your project's own code). That list is data in the file's
  header, a `// public: abla/yaml` comment (`none` when nothing public offers it); every such file
  has one, and tools/test-strict-imports.sh checks that the modules it names exist. This holds for flat modules too (a
  dependency's `visibility = "flat"` doesn't open them). A function of the library that takes a raw address is kept this
  way (`private`, or in a module's `raw.ab`/`core.ab`): `aesWipe(16, 8)` in a program is an `E_NAME_NOT_IMPORTED`, and
  tools/test-trusted-raw-addresses.sh lists the few public exceptions. The library's own tests and tools import such a file
  by name under `--stdlib-internals` ([toolchain](toolchain.md)).
  Two traps when splitting a library module this way: a module imports its other file without an alias (an `as core` import
  puts every name that file passes on with `export import` under the alias, program-wide, so a name such as `cryptoFailed` stops
  resolving for the other modules), and the standard library's modules see the names of what the program imports even where they
  don't import it themselves, so every module that uses the library must be built after a split, not only the one that moved.

### Contract imports

`import contract "path" as name` exposes another module's function
signatures, annotations, defaults, ownership modes and data shapes, without
adding its implementations to this program. It is for code that calls across
a boundary (a client calling a server): a compile-time extension must
replace every contract call with real client code, as an RPC subparser does:

```abla fragment
import contract "../backend/counter.ab" as counter

val request = $rpc(counter.incrementRemotely(41))
```

A contract call left in the program fails with
`E_CONTRACT_CALL_NOT_CONSUMED`. Contract extraction doesn't run the other
module's initializers or compile-time actions, and it follows only the
imports its declaration shapes need, so the backend's private dependencies
and capabilities stay out of the client. Ordinary dependencies reached for
those shapes contribute type declarations, rather than turning their helper
functions into remote contracts. An explicit contract import keeps the root
module's function signatures regardless of annotations or import order.
Strict-import checks apply to the retained contract surface; when a module
is also imported normally, its full implementation is checked as usual.
A contract's fingerprint excludes
function bodies: changing a signature, annotation, default or data shape
changes it, and a body-only edit does not.

A program can import a module normally and as a contract, as a web server that
also runs its client code does. The implementation is in the program, and code
importing the module normally calls it directly. Code importing it as a contract
still makes contract calls, consumed as in a client build: `backend.remoteIncrement`
there is the contract function, not the implementation, and the data shapes are the
module's own classes. A module one contract's shapes need is also the real one if
the program has its implementation.

### Console programs

Portable console programs import `abla/io`; each target supplies the
implementation behind the same API. `print` and `println` write standard
output, and `eprint` and `eprintln` write standard error.
`readInputLine()` returns `InputLine(text, available, errorCode = 0)`.
Check for a positive `errorCode` before testing `available`. With no error,
`available` is false at EOF and true for an empty line. The shorter `readLine()` returns `""` at the
end of input.

## Annotations

An annotation is `@name` or `@name(argument)` before a declaration (or,
for `@unroll`, before a loop). A declaration may carry several, each at
most once.

| Annotation | On | Effect |
|---|---|---|
| `@export("symbol")` | top-level function | publishes it under a stable foreign symbol; an array of names publishes aliases |
| `@exportChecked("symbol")` | top-level function | the same, with the panic-containing checked ABI |
| `@inline` | function, method | asks the backend to inline it |
| `@noinline` | function, method | keeps it out of line (`noinline.function`, `noinline.inline` if combined with `@inline`) |
| `@naked` | trusted function | emits the body as raw assembly without a prologue ([llvm-backend.md](llvm-backend.md)) |
| `@kernel` | top-level function | a GPU kernel: checked against the kernel subset and also compiled for CUDA ([GPU kernels](#gpu-kernels)) |
| `@section("name")` | function | places it in a linker section ([llvm-backend.md](llvm-backend.md)) |
| `@unroll`, `@unroll(n)` | `for` or `while` loop | asks the optimizer to unroll it fully, or `n` times per iteration, on the CPU and in kernels ([control flow](#control-flow)) |
| `@wasmImport("module")` | `extern:"c"` declaration | imports it from that Wasm module; `["module", "field"]` also renames it ([toolchain.md](toolchain.md)) |
| `@hostImport` | `extern:"c"` declaration | the application that loads the shared library defines it: a macOS dylib leaves it undefined (an ELF library leaves any undefined symbol to the loader), and any other symbol the library does not find fails its link |

Other annotation names are kept as metadata for compile-time code to read
(`compiler.annotation`, `functionsAnnotated`; see
[compiler-api.md](compiler-api.md)).

```abla
import "abla/io"

@inline
fun square(n: int): int = n * n

@noinline
fun cube(n: int): int = n * n * n

@export("example_add")
fun add(left: int, right: int): int = left + right

fun main {
    println("${square(3)} ${cube(2)} ${add(1, 1)}")
}
// output:
// 9 8 2
```

Exports:

- Exported signatures use scalar types. `bool`, `char`, `f32`, `f64` and
  every 8- to 64-bit integer type keep their exact width. In WebAssembly,
  narrow integers travel in the `i32` lane. Classes and arrays are not
  exported. A `string` parameter becomes a `(pointer, length)` pair that the
  adapter copies. A `string` result requires a target that provides a handle
  with data, length and release functions (see [native declarations](#native-declarations)).
  [Browser modules](browser.md) accept string parameters but cannot return
  strings directly.
- A program may publish up to 128 named exports.
- A scalar-only unchecked export calls the function directly. A checked
  export returns a status and contains panics.
- Naked-assembly exports with several names share one definition. Other
  exports get one adapter per name.
- A program entered only through its exports never runs `main`, which is what
  publishes a program's globals to the collector. The first export that reaches
  a reference global does it instead, whether the initializer is constant or not.

## GPU kernels

A `@kernel` function is a GPU kernel written in ordinary Abla (#1233,
[design/gpu-kernels.md](design/gpu-kernels.md)). It runs once per thread of a
launch, finds its thread with abla/kernel's ids, and reads and writes memory
only through its buffers: `KernelF32Buffer`, `KernelU32Buffer`,
`KernelU16Buffer` and `KernelU8Buffer`. A buffer is an address and an element
count: an index outside it loads 0 and stores nothing, on every backend.
Besides one element at a time:

- `KernelF32Buffer.load4(i)` and `store4(i, v)` move four elements as an
  `f32x4`, and `KernelU32Buffer.loadU32x4(i)` and `storeU32x4(i, v)` move four
  words as a `u32x4`, each one 16-byte access on a GPU when the four are inside
  the buffer and aligned;
- `KernelU32Buffer.loadU32x2(i)` and `storeU32x2(i, v)` move two words as a
  `u32x2`, one 8-byte access when the two are inside and aligned;
- `KernelU8Buffer` reads packed data such as GGML blocks at any alignment with
  `loadU16`, `loadU32`, `loadU32x2` and `loadU32x4`, and a signed byte with
  `loadS8`.

A kernel also makes its own vectors with `f32x4(a, b, c, d)`,
`u32x4(a, b, c, d)` and `u32x2(a, b)`, and passes and returns them as any
value. Ordinary code does not make a buffer from an address: abla/kernel/cuda's
`CudaKernelMemory.floats()`, `words()`, `halves()` and `raw()` give the device
memory's, and a trusted function that owns host memory and keeps it alive
builds one for the CPU (the raw constructors are trusted-only,
[#1226](#trusted-native-implementations)).

A kernel taking several buffers of one kind (a batch of streams) takes them as
one parameter, `KernelBuffers<B, N>` (B a buffer type, N a literal from 1 to 8,
else `E_PARSE_KERNEL_BUFFERS_COUNT`): the GPU gets N (address, count) pairs with
no table to load, `get(index)` picks one (free when the index is a literal, an
`@unroll` loop variable or a const parameter; otherwise a choice among the N),
and a literal index outside 0..N-1 is `kernel.buffers-index`. The host passes
them with `CudaKernelArguments.buffers([b0, b1, ...])`, exactly N, and the CPU
backend takes `KernelBuffers<B, N>(arrayOfN)`.

A thread's own small array is a `KernelArray<T>(count)` of `f32`, `int` or
`u32`, all 0 at first, read with `get(index)` and written with `set(index,
value)` (CUDA's `float acc[4]`). On a GPU it lives in registers, so its count
is a literal from 1 to 1024 (else `kernel.array-size`) and every index a
literal, the variable of an `@unroll` loop over literal bounds, or `+`, `-`,
`*` or `%` of those (else `kernel.array-index`); an index outside it reads 0
and writes nothing, as a buffer's does:

```abla
import "abla/kernel"

@kernel
fun sums(x: KernelF32Buffer, out: KernelF32Buffer, n: int) {
    val i = kernelGlobalId()
    if (i < n) {
        val acc = KernelArray<f32>(4)
        @unroll
        for (k in 0 until 4) acc.set(k, x.load(i * 4 + k))
        out.store(i, (acc.get(0) + acc.get(1)) + (acc.get(2) + acc.get(3)))
    }
}
```

A kernel that would otherwise test a flag or a size in every thread (one kernel for every variant, or a C++
template per variant) takes them as [const parameters](#const-parameters): each call's constants give the kernel a
copy of its own, a kernel of its own named `<kernel>__abla_const_<argument>_…` in the PTX, with the branches its
constants decide gone before it is lowered. On the CPU backend it is called as any kernel is:

```abla
import "abla/kernel"
import "abla/io"
import "abla/float"
import "abla/unsafe/memory"
import "abla/unsafe/memory/raw"

/** y[i] = x[i] times `scale`, squared when `square`. */
@kernel
fun scaleRow(const scale: int, const square: bool, x: KernelF32Buffer, y: KernelF32Buffer, n: int) {
    val i = kernelGlobalId()
    if (i < n) {
        val v = x.load(i) * f32FromInt(scale)
        y.store(i, if (square) v * v else v)
    }
}

// The two calls are two kernels, `scaleRow__abla_const_2_false` and `scaleRow__abla_const_3_true`, and neither tests
// `square` when it runs.
trusted fun main {
    val n = 4
    val memory = nativeByteBuffer(n * 8)
    val base = nativePointerAddress(memory.address)
    val x = KernelF32Buffer(base, n)
    val y = KernelF32Buffer(base + n * 4, n)
    for (i in 0 until n) x.store(i, f32FromInt(i + 1))
    kernelRunCpu(1, n) { scaleRow(2, false, x, y, n) }
    println("${f32ToInt(y.load(0))} ${f32ToInt(y.load(3))}")
    kernelRunCpu(1, n) { scaleRow(3, true, x, y, n) }
    println("${f32ToInt(y.load(0))} ${f32ToInt(y.load(3))}")
}
// output:
// 2 8
// 9 144
```

### Launch names of const kernels

Each copy of a kernel with const parameters is a kernel of its own, and its launch name is fixed:
`<kernel>__abla_const_<argument>_<argument>…`, the const arguments in parameter order, an `int` in decimal with `m`
before a negative one's digits, a `bool` as `true` or `false`. `offset(-3, true, …)` is
`offset__abla_const_m3_true` and `offset(2, false, …)` is `offset__abla_const_2_false`. A copy exists when Abla code
calls the kernel with those constants (here, the CPU path); the host launches it by that name:

```toml file=abla.toml
nativeLibraries = ["cuda"]
```

```abla
import "abla/kernel"
import "abla/kernel/cuda"
import "abla/io"
import "abla/text"
import "abla/float"
import "abla/unsafe/memory"
import "abla/unsafe/memory/raw"

/** x[i] plus `by`, or twice `by` when `twice`. */
@kernel
fun offset(const by: int, const twice: bool, x: KernelF32Buffer, n: int) {
    val i = kernelGlobalId()
    if (i < n) x.store(i, x.load(i) + f32FromInt(if (twice) by * 2 else by))
}

trusted fun main {
    val n = 256
    var device = cudaKernelDevice()
    val memory = if (device.ready()) device.allocate(n * 4) else null
    if (memory != null) {
        // On the GPU, each copy by its launch name.
        val arguments = cudaKernelArguments().buffer(memory.floats()).integer(n)
        device.launch("offset__abla_const_m3_true", 1, n, arguments)
        device.launch("offset__abla_const_2_false", 1, n, arguments)
    } else {
        // Without one, the same copies on the CPU.
        val host = nativeByteBuffer(n * 4)
        val x = KernelF32Buffer(nativePointerAddress(host.address), n)
        kernelRunCpu(1, n) { offset(-3, true, x, n) }
        kernelRunCpu(1, n) { offset(2, false, x, n) }
    }
    for (line in kernelPtx().split("\n")) {
        if (line.contains(".entry")) println(line.slice(line.indexOf(".entry ") + 7, line.indexOf("(")))
    }
}
// output:
// offset__abla_const_m3_true
// offset__abla_const_2_false
```

A plain `@kernel` that calls a copy gives it a launch name of its own choosing, as `scaleBy3` does in
[const parameters](#const-parameters).

The same function runs:

- on the CPU through `kernelRunCpu(groups, groupSize) { kernel(...) }`, which
  runs each thread in turn on the calling thread (a subgroup there is one
  thread);
- on CUDA from the PTX the compiler builds for every `@kernel` of the program,
  which `kernelPtx()` returns and abla/kernel/cuda loads and launches (the
  program lists `nativeLibraries = ["cuda"]`; the driver compiles the PTX, no
  CUDA toolkit is needed; the build needs LLVM's `opt` and `llc`, as cross
  targets do);
- on Metal from the Metal Shading Language source the compiler writes for the
  same kernels, which `kernelMsl()` returns, for Metal's
  `newLibraryWithSource:options:` (one `kernel void` per kernel under its
  name; built only when the program calls `kernelMsl()`).

A kernel, and every function it calls, may use:

- `bool`, the integer types, `f32` and `f64` scalars and the `f32x4`,
  `u32x4` and `u32x2` vectors; arithmetic, comparison and bit operators;
  `if`/`when`, loops
  (also with [`@unroll`](#annotations)) and `return`; calls to other such
  functions (not recursive); the buffers, also in `val` locals;
- the ids `kernelGlobalId`, `kernelLocalId`, `kernelGroupId`, `kernelGroupIdY`
  and `kernelGroupSize`;
- the group's shared memory, `kernelSharedF32(count)` and
  `kernelSharedU32(count)` with a constant `count`, `kernelSharedF32Dynamic()`
  and `kernelSharedU32Dynamic()` sized by the launch
  (`CudaKernelDevice.launch`'s `sharedBytes`, `kernelRunCpuShared` on the CPU;
  CUDA's `extern __shared__`), and `kernelBarrier()` (CUDA's `__shared__` and
  `__syncthreads`);
- the subgroup, 32 lanes on CUDA and 1 on the CPU, so a kernel written for any
  size runs on both: `kernelSubgroupLane` and `kernelSubgroupSize`; and,
  called by every lane of the subgroup together (under a branch that only some
  lanes take, they are undefined on CUDA, as `kernelBarrier()` is for a group):
  `kernelSubgroupSum` and `kernelSubgroupMax`; the shuffles
  `kernelSubgroupShuffleXor` (a lane's value from lane xor distance,
  `__shfl_xor_sync`), `kernelSubgroupShuffle`, `kernelSubgroupShuffleUp` and
  `kernelSubgroupShuffleDown`, each with an `Int` form such as
  `kernelSubgroupShuffleXorInt` (`__shfl_sync`, `__shfl_up_sync`,
  `__shfl_down_sync`; `kernelSubgroupShuffle(v, 0)` broadcasts lane 0's; on a
  GPU every distance and lane, literal or not, negative too, is taken modulo
  32, its low five bits, as `shfl.sync` takes it: 32 is 0, 40 is 8, -1 is 31); the
  votes `kernelSubgroupBallot` (a mask from 0 to 2^32 - 1), `kernelSubgroupAny`
  and `kernelSubgroupAll`; and `kernelSubgroupBarrier()` (`__syncwarp`);
- `kernelFma`, `kernelSqrt`, `kernelRsqrt`, `kernelExp`, `kernelTanh`, `kernelSigmoid`, `kernelF16ToF32`,
  `kernelCountTrailingZeros` (64 for 0) and abla/float's bit and conversion
  functions; the half-precision conversions on packed bits in ints (no f16 or
  bf16 type): `kernelBf16ToF32`, `kernelF32ToBf16` and `kernelF32ToF16` (round
  to nearest even), `kernelF16x2Fma` and `kernelBf16x2Fma` (two binary16 or
  bfloat16 lanes, each rounded once, `__hfma2`),
  `kernelF32ToE4m3x2(high, low)` and `kernelE4m3x2ToF16x2` (FP8 E4M3,
  saturating like `cvt.rn.satfinite.e4m3x2.f32`; a module using them targets
  sm_89, Ada) and `kernelRoundToInt` (`__float2int_rn`), each the GPU's
  instruction on CUDA and an exact integer version on the CPU, the same bits on
  both (NaN results 0x7fff);
- `kernelDp4a(a, b, c)` (the dot product of four signed bytes plus `c`, CUDA's
  `__dp4a`) and `kernelBytePerm(a, b, selector)` (four of eight bytes,
  `__byte_perm`);
- the tensor-core products `kernelMmaF16(a, b, c)` and `kernelMmaBf16` (m16n8k16,
  f32 sums) and `kernelMmaS8` (m16n8k32, 32-bit int sums as `u32x4` words), PTX
  `mma.sync` with every lane of the subgroup calling them together, each holding
  its `u32x4` A, `u32x2` B and C fragments in the PTX ISA's layout (their doc
  comments give it); GPU only: on the CPU backend they stop the program;
- the SIMD-group tiles `KernelTileF32`, `KernelTileF16` and `KernelTileBf16`
  (an 8 x 8 matrix that the 32 lanes of a subgroup hold together, each lane a
  part of it in a layout no kernel sees), in `val` and `var` locals:
  `KernelF32Buffer.loadTile(index, stride, transposed)`,
  `KernelU16Buffer.loadTileF16` and `loadTileBf16` (element
  (r, c) is the buffer's `index + r * stride + c`, or `index + c * stride + r`
  when `transposed`, from device memory or from shared memory such as
  `kernelSharedU16(count)`), `KernelF32Buffer.storeTile(index, stride, tile)`,
  `kernelTileFillF32(value)`, `kernelTileFillF16` and `kernelTileFillBf16`,
  and the products `kernelTileMmaF16(a, b, c)`, `kernelTileMmaBf16` (exact
  products, f32 sums) and `kernelTileMmaF32`, each `c + a b`. The tile
  functions are convergent: the whole subgroup must reach every tile call,
  each of its lanes calling it together with the same arguments, never under
  a branch or in a loop iteration that only some lanes take (on CUDA such a
  call is undefined, as for the subgroup operations above, and Metal does
  not reconverge the lanes for it). A tile's rows are at least 8 elements
  apart. A load or store is checked as a whole: a tile any of whose 64
  elements is outside the buffer, or whose stride is below 8 (a negative one
  too), loads as zeros and stores nothing, and in a kernel a literal stride
  below 8 is refused when the program is built (`kernel.tile-stride:stride`),
  for the CPU backend too. A negated literal counts as the int it gives:
  `-0xfffffffffffffffc` is 4 and `-9223372036854775808` the minimum int, both
  refused. A tile is opaque: only the loads, the fills and the
  products make one, and only the products and `storeTile` read its elements.
  Its `storage` field is the CPU backend's, whose elements no code can read
  (`name.private`), and no code makes a tile from an array
  (`constructor.argument`); host code on the CPU backend can only make a tile
  again from another tile's storage (`KernelTileF32(t.storage)` or
  `t.copy()`, the same tile), which a `@kernel` cannot (`kernel.operation`).
  On CUDA a lane holds two elements, the f16 and bf16 products are
  `mma.sync` m16n8k8 and the f32 product moves its operands with shuffles;
  on Metal they are `simdgroup_matrix` values; on the CPU, where a subgroup is
  one thread, that thread holds each whole tile and sums every element's
  products in f64, rounding once. The sums are within f32 rounding of the exact
  product on every backend, but not the same bits. A kernel's own parameters
  cannot be tiles (`kernel.type`);
- `KernelU32Buffer.atomicAdd` and `KernelF32Buffer.atomicAdd` (one indivisible
  add, giving the old value) and `kernelFence()` (CUDA's `__threadfence`), with
  which the last group to finish can combine every group's results: each group
  adds its result to a zeroed element, fences and adds one to a counter, and
  the group whose add sees the number of groups minus one fences and reads the
  results back with `atomicAdd(index, 0)`. Both sides use the atomic add, as
  Metal keeps plain device memory coherent only within a threadgroup
  (`sumGroups` in `tests/cases/kernel/msl-shared.ab`).

Anything else (a string, an array, a class value, a closure, an
allocation, I/O, a native call) is refused when the program is built, naming
what and where:

| Diagnostic | Meaning |
|---|---|
| `kernel.operation:<what>` | an operation outside the subset (a string, an allocation, ...) |
| `kernel.call:<name>` | a call to something a kernel cannot run (an extern, a native intrinsic) |
| `kernel.recursion:<name>` | a call back into a function the kernel is already in |
| `kernel.type:<type>` | a value of a type a kernel cannot hold (a buffer in a `var`, a class) |
| `kernel.signature:<detail>` | a kernel that returns a value, or that the program does not lower |
| `kernel.launch-bounds:<name>` | an `@launchBounds` on a function that is not a `@kernel`, or with an argument that is not a literal in range |
| `kernel.name:<name>` | a `@kernel` entry whose name starts with `abla_` |
| `kernel.tile-stride:stride` | a tile load or store whose stride is a literal, or a negated one, below 8 as an int: its rows would overlap |
| `kernel.toolchain:cuda` | `opt` or `llc` failed to build the PTX |

A kernel's name is its PTX symbol, and names starting with `abla_` are the compiler's own (its helpers' symbols are
`abla_k_<name>`), so a `@kernel` entry named with the `abla_` prefix is refused with `kernel.name:` and its name.
The tested case, `tests/cases/kernel/refused-name.ab`, is this one entry point, which `tools/test-kernels.sh` builds
and expects to fail with that diagnostic naming `abla_k_answer`:

```abla error
import "abla/kernel"

@kernel
fun abla_k_answer(out: KernelU32Buffer) {
    out.store(kernelGlobalId(), 1)
}
// error: kernel.name:abla_k_answer
```

For Metal, a kernel's parameters travel in one `constant <name>_args&`
argument struct at `[[buffer(0)]]`: fields in source order, a buffer as a
(`device` pointer, `unsigned long` element count) pair, a
`KernelBuffers<B, N>` as N of those pairs, an `int` or `u64` as 8 bytes, a
`u32`, `i32` or `f32` as 4, with natural alignment. A field is named after
its parameter (a buffer's count `<name>_count`, the pairs of a group
`<name>_<k>` and `<name>_<k>_count`), with `_1`, `_2`, ... after it where an
earlier parameter's field has that name (a scalar `out_count` after a buffer
`out` is the field `out_count_1`). The host fills it with
`setBytes` (up to 4 KB) or an argument buffer, each pointer being its
buffer's `gpuAddress`, which needs Metal 3 (Apple silicon, macOS 13 or
later). The ids arrive as Metal's
`[[thread_position_in_grid]]`, `[[thread_position_in_threadgroup]]`,
`[[threadgroup_position_in_grid]]`, `[[threads_per_threadgroup]]`,
`[[thread_index_in_simdgroup]]` and `[[threads_per_simdgroup]]` attributes,
`@launchBounds` becomes `[[max_total_threads_per_threadgroup(N)]]`, and the
text ends with the same `// abla-kernel` and `// abla-kernel-bounds` manifest
lines as the PTX. The subgroup operations are Metal's own `simd_sum`,
`simd_max`, `simd_shuffle`/`simd_shuffle_xor`/`simd_shuffle_up`/
`simd_shuffle_down` (a literal distance modulo 32; a negative or non-literal
one picks the lane at run time from its low five bits, keeping a lane's own
value where CUDA's would: the lanes of CUDA's `shfl.sync` in every case),
`simd_ballot`,
`simd_any`, `simd_all` and `simdgroup_barrier`, an `Int` shuffle moving its
two 32-bit halves separately. `kernelSharedF32`/`kernelSharedU32` are
`threadgroup` arrays at the top of the kernel (declared in each kernel that
reaches them and passed down to the helpers that use them: Metal has
threadgroup variables only in a kernel's own scope); the dynamic block is a
`threadgroup uchar* [[threadgroup(0)]]` parameter with its byte count at
`[[buffer(1)]]` (the host sets the block's size with
`setThreadgroupMemoryLength` and the 4-byte count with `setBytes`).
`kernelBarrier()` is
`threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device)`,
`kernelFence()` the device-scope fence
`atomic_thread_fence(mem_flags::mem_device, memory_order_seq_cst, thread_scope_device)`,
which Metal has only from language version 3.2 (macOS 15 or later), so a host
compiles the library at 3.2 when any kernel uses `kernelFence()` (bf16 tiles
need 3.1, macOS 14; the rest 3.0, the floor). The fence orders a thread's
accesses but makes no plain device load or store coherent between
threadgroups (Metal's are coherent only within one), so words handed between
groups go through the atomic adds, which are device-coherent, on both sides.
The atomic adds are
`atomic_fetch_add_explicit(..., memory_order_relaxed)` on `device` or
`threadgroup` `atomic_uint` and on `device atomic_float` (a threadgroup
float add is a compare-and-swap loop, Metal adding floats atomically in
threadgroup memory only from Metal 4.1). The vector, narrow and aligned
loads and stores are packed `float4`/`uint4`/`uint2` accesses or byte-by-byte
little-endian reads, bounds-checked as the scalar loads are; `store4` is one
16-byte `float4` store when its four elements are inside and 16-byte aligned,
else the elements inside one by one as on the CPU and in PTX, and
`store4Aligned` a plain `float4` store. The
half-precision and FP8 conversions, `kernelDp4a` and `kernelBytePerm` are
small integer helpers giving the CPU backend's bits (bf16 by shifts; no MSL
`bfloat`); `kernelF16x2Fma` is Metal's own `fma` on `half2`. The tiles are
`simdgroup_float8x8`, `simdgroup_half8x8` and `simdgroup_bfloat8x8` (bfloat
needs Metal 3.1): a fill is `make_filled_simdgroup_matrix`, a load a
`simdgroup_load` behind the whole-tile check (a `half` or `bfloat` pointer
over the `ushort` buffer, with Metal's own transpose flag), a store a checked
`simdgroup_store` and a product `simdgroup_multiply_accumulate` into an f32
matrix.
`kernelExp`/`kernelTanh`/`kernelSigmoid`/`kernelRsqrt`/`kernelSqrt` are
Metal's `precise::` forms and `kernelFma` is `fma`, within a few ulp of
CUDA's rather than its bits. Signed `+`, `-` and `*` wrap as on the CPU and
in CUDA (computed in the unsigned type where overflow is not proven away,
signed overflow being undefined in Metal) and narrow to 32 bits where the
compiler proves operands and result fit; an `int` operation on two literals
is done in `long`. A `KernelBuffers` group's `get` picks its buffer where it
runs, and a local is read where the program reads it (copied when a write in
the same expression could follow). A `KernelArray` is a `thread` array
and `@unroll` a `#pragma unroll`. A helper called with both device and
threadgroup memory is emitted once per address-space combination of its
buffer parameters (Metal pointers carry their address space), each with a
symbol of its own: `abla_k_<name>`, a `__tg<k>` for each parameter k in
threadgroup memory, and `_1`, `_2`, ... after it where that is another
function's helper. Control flow
is structured (Metal has no `goto`): loops are `while (true)`
with `break` and `continue`, and a labelled `break@` or `continue@` across
loop levels sets a flag the loops it leaves test as they end. What the Metal
lowering does not have is refused when the program is built, only for a
program that calls `kernelMsl()`:

| Diagnostic | Meaning |
|---|---|
| `kernel.metal-unsupported:irreducible-cfg` | a loop entered other than through its header |
| `kernel.metal-unsupported:f64` | an f64 value, which Metal does not have |
| `kernel.metal-unsupported:name` | a kernel named after a C++ or Metal keyword (`device`, `kernel`, `unsigned`, ...) |
| `kernel.metal-unsupported:mma-sync` | `kernelMmaF16`/`kernelMmaBf16`/`kernelMmaS8`: PTX's mma.sync fragment layouts, which Metal's simdgroup matrices do not share (the tiles run on both) |
| `kernel.metal-unsupported:bf16x2-fma` | `kernelBf16x2Fma`: the Metal lowering has no bfloat16 pair fma rounded once yet (`kernelF16x2Fma` it has) |
| `kernel.metal-unsupported:<feature>` | anything else the Metal lowering cannot express: the kernel still builds for CUDA with `kernelPtx()` |

The emitted MSL can be checked on Linux, without Xcode, with the helpers in
`tools/msl` (C++20, used only by the compiler's tests). `tools/msl/metal_stdlib`
is a stub of Metal's header (`device`, `constant` and `threadgroup` as clang
address spaces, the Metal types and builtins, the SIMD-group matrices, and no
`double`): `clang++ -std=c++20 -fsyntax-only -x c++ -nostdinc++
-DABLA_MSL_CHECK -I tools/msl kernels.metal` type-checks a program's
`kernelMsl()` text. `tools/msl/cpu/metal_stdlib` runs that text on the CPU,
one thread per lane, a barrier per threadgroup that every thread of the group
must reach (a thread returning before it fails the run) and 32-lane SIMD
groups (its use is in `tests/cases/kernel/msl-run.cpp`; link with
`-pthread`, Linux only). Neither is Metal: the stub declares Metal's names
for clang's C++ and the runner runs the text as C++ on CPU threads, so
neither checks a language version, Metal's own rules or its memory
coherence. The text is compiled as Metal only by Metal itself, with
`newLibraryWithSource:options:` on a Mac. `tools/test-kernels.sh` fails when
a `tools/msl` header is missing (they are part of the checkout), skips both
checks only where there is no `clang++`, and the runner on a host other
than Linux.

A `@kernel` entry may declare `@launchBounds(threads)` or
`@launchBounds(threads, minGroups)` (CUDA's `__launch_bounds__`): the most
threads per group (1 to 1024), and the fewest groups a multiprocessor should
hold at once, both literals. The PTX gets `.maxntid` and `.minnctapersm`, so
the compiler can spend registers up to that limit, and `CudaKernelDevice.launch`
refuses a group of more threads.

Differences from the CPU remain: on a GPU an integer division by zero gives 0
(the CPU stops the program); `kernelFma` rounds once there (twice on the CPU);
`kernelRsqrt`, `kernelExp`, `kernelTanh` and `kernelSigmoid` compute what CUDA C's `rsqrtf`, `expf`, `tanhf` and `1.0f / (1.0f + expf(-x))` do
there (within 2 ulp; on the CPU through f64); and the CPU runs a group's threads one after
another, so `kernelBarrier` works there only in groups of one thread (a larger
group stops the program). A kernel must not depend on the first three; one
that strides by `kernelGroupSize()` runs on both.

Every buffer access above is checked, which costs a compare and a branch per
load. A kernel that shows its indexes are inside can skip them on the unchecked
fast path: `loadUnchecked(index)` on every buffer, `KernelF32Buffer.load4Aligned`
and `store4Aligned` (one 16-byte load or store at a 16-byte-aligned address),
`loadU32x4Aligned` and
`loadU32x2Aligned` on `KernelU32Buffer` and `KernelU8Buffer` (the same for
four and two words), and
`KernelU8Buffer.loadU16Aligned` and `loadU32Aligned`. They are trusted-only
([#1226](#trusted-native-implementations)), so the kernel, and any function
of it that calls one, is a `trusted fun` whose comment gives the argument. On
a GPU nothing checks them: an index outside reads whatever memory is there, and
a misaligned wide load faults the launch. The CPU backend checks them anyway and
stops the program, so a CPU run of the kernel finds a wrong index. The usual
shape checks once, before its loop, that the loop's loads are inside
(`size()`) and aligned (`isAligned(index, bytes)` on every buffer, which reads
no memory, since a buffer may start at any offset into device memory), then runs
the loop with unchecked loads, and otherwise the same loop with checked ones.

What makes a small kernel fast is the latency of its dependent memory rounds,
measured on an RTX 4090 against CUDA C:

- Issue independent loads before their first use, so they are in flight
  together. A loop whose loads each wait on a check, or on the previous
  iteration, waits a full memory latency per load. A loop with a constant trip
  count (`while (k < 18)`) unrolls, so its loads go out together;
  `@unroll(n)` asks for it where the count is not constant
  ([control flow](#control-flow)).
- Keep helpers on the hot path branch-free: compute both candidates and choose
  with an `if` value (a select) rather than returning early. An early return
  becomes a real branch, and loads after it cannot be scheduled before it.
- Decide a fast path from parameters and buffer sizes, not from a value the
  kernel loaded. The GPU assembler must treat a branch on loaded data as
  divergent, so subgroup operations under it (`kernelSubgroupSum`, for
  one) become outlined calls.
- An `int` is 64 bits, so index arithmetic costs two registers a value and
  several instructions a multiply. Where registers limit how many groups fit
  (1024 threads a group leave 64 a thread), `i32` loop counters help.
- Convert small integers to `f32` from an `i32` (`f32FromI32`), not from an
  `int`: a 64-bit conversion is a slow instruction of its own. Decoding a
  signed byte as `f32FromI32((i32(bits) << i32(24)) >> i32(24))` is one
  conversion; `f32FromInt` of a compare and select made a Q8_0 matrix-vector
  kernel a third slower on bandwidth-bound shapes.

```abla fragment
import "abla/kernel"

@kernel
fun vadd(a: KernelF32Buffer, b: KernelF32Buffer, c: KernelF32Buffer, n: int) {
    val i = kernelGlobalId()
    if (i < n) c.store(i, a.load(i) + b.load(i))
}
```

## Trusted native implementations

Raw native operations (pointers, raw memory, foreign functions that take
pointers) are declared `trusted`, and only a `trusted` function, or a
[`trusted` block](#trusted-blocks) inside an ordinary one, may call them.

**Use the library's checked types before writing a `trusted` function.** Memory:
`NativeByteBuffer` (owned) and `NativeView` (memory the program does not own: a
mapped file, a driver's staging buffer; one trusted `nativeView(address, bytes)`
call makes it) read and write 8- to 64-bit integers and floats at any offset with
bounds checks, and `SecureFile.map()` gives a file's bytes the same way
([standard library](standard-library.md#architecture-notes)). Descriptors: a
`TcpConnection.detach()` gives a `SocketId` that closes, sets nonblocking, reads,
writes and reports its pending error, and a `SecureFile` writes (`write`,
`writeBuffer`, `writeView`) and closes
([networking](networking.md#sockets-kept-by-number-socketid)). A one-line
`trusted fun byteAt(address: int)` or `closeDescriptor(descriptor: int)` is
usually one of these; write a `trusted` function, or a `trusted` block, when none of them fits, and put
the safety argument in it:

```abla fragment
trusted extern:"intrinsic" fun platformRead(address: i64*): int

trusted fun checkedRead(buffer: NativeBuffer, offset: int): int {
    if (offset < 0 || offset + 8 > buffer.capacity) 0
    else platformRead(buffer.pointerAt(offset))
}
```

Calling `platformRead` from an ordinary function is an error
(`native.trust:platformRead`). Calling the checked wrapper is ordinary safe
code: the `trusted` function is where the safety argument lives. A dependency
may define a `trusted` function, or declare an `extern`, only when the root
manifest names it under `[dependencyCompileCapabilities]` as
`name = ["trusted.native"]` and `abla.lock` pins its digest; otherwise the
build fails with `E_PACKAGE_TRUSTED_DENIED`
([packages.md](packages.md#trusted-and-extern-code-in-a-dependency)). The root
project and the standard library define trusted code freely.

### Trusted blocks

When only a few lines of a function need the raw operation, mark those lines
and nothing else. `trusted("reason") { … }` is a block expression whose value
is its last expression.

The [ownership tour](tour/05-ownership.md#keep-native-trust-local)
shows how to read one byte from a static literal inside the block.

- The reason is required: a string literal, not empty and without `${}`. It is
  the safety argument, next to the code that relies on it, and the review tools
  list it.
- Inside the block the rules are those of a `trusted` function's body: trusted
  externs, the standard library's trusted-only declarations and fields, and
  other trusted functions may be used. Types, ownership, regions and bounds
  checks are unchanged. The same use in the rest of the function is still
  `native.trust`, so a raw access added later outside the block is refused.
- A lambda, `thread`, `task` or `generator` body made inside a block is not
  trusted, as it may run after the block: it needs a block of its own. (A
  `trusted fun`'s lambdas are trusted.)
- A dependency's block needs the same `trusted.native` grant as a `trusted`
  function ([packages.md](packages.md#trusted-and-extern-code-in-a-dependency)).
- `--warn-unused-trusted` (and the editor's hint) names a block that uses
  nothing needing trust, and a `trusted` function whose only trusted uses are in
  blocks of their own.

A project's own `extern` declarations without `trusted` can be called from
ordinary code (decision #139). They are the project's own unchecked boundary:
nothing checks what the native function does with its arguments. For a native
function that takes or returns an address, declare it `trusted extern` and call
it through a trusted wrapper that checks its arguments, as `checkedRead` does
above. A dependency's `extern` declarations need the root's `trusted.native`
line ([packages.md](packages.md#trusted-and-extern-code-in-a-dependency)).

The same rule covers the standard library's raw-address functions (decision
#130, #1226): the declarations of `abla/unsafe` that take, make or call a raw
address or pointer (`nativePointerAddress`, `nativePointerFromAddress`, the
`callNative*` family, raw loads and stores, MMIO) and the raw constructors of
`NativeByteBuffer`, `NativeI64Cell` and `NativePointerCell` can be used only
from trusted code: a call, a constructor call or a reference to the function as
a value from an ordinary function is `native.trust:<name>`, and the help names
the safe way (`nativeByteBuffer(capacity)` for a buffer) or says to wrap the use
in a trusted function. The allocating factories and the checked methods (`load`,
`store`, `pointerAt`, `close`, ...) stay open to ordinary code, and so do the
functions that only produce the address of storage or code that lives as long as
the program (`nativeStaticAllocate`, `nativeStaticBytes`, `nativeStaticU32s` and
their mutable, linked, section and thread-local forms, `nativeLinkerSymbolAddress`,
`nativeFunctionAddress`), so a module value such as
`val table = nativeStaticU32s([nativeFunctionAddress(handler)])` needs no trusted
function: the address cannot dangle, and using it still needs trusted code.
Use function addresses in these tables only on 32-bit targets, where each
address fits in one word.
A field of a class whose raw constructor is restricted (`closed` of a buffer or a
cell, `error` of a `CudaKernelDevice`) can be read anywhere, but written only
from trusted code (decision #161): its own functions rely on what it holds, so
`buffer.closed = false` in an ordinary function is
`native.trust:NativeByteBuffer.closed`. The standard library's other classes
that own raw memory or a native handle are sealed the same way (decision #165):
`ByteBuffer`, `AesKey`, `AesGcmKey`, `RsaPrivateKey`, `Keccak`,
`LlvmOrcSession` and `LlvmOrcGeneration` are made by their factories
(`byteBuffer()`, `aesGcmKeyOwner(...)` and each module's functions) and changed
by their own methods; constructing one or writing its fields from an ordinary
function is `native.trust:<Class>` or `native.trust:<Class>.<field>`. Their
fields stay readable, except one a class changes in place: `ByteBuffer`'s
`stage`, which its appends write, so a string read from it could change under
whoever holds it (decision #193). Reading `buffer.stage` outside a trusted
function is `native.trust:ByteBuffer.stage`; `stagedText()` and `piece(i)` give
the staged bytes, which no later append changes.
`abla/llvm/orc` and `abla/llvm/aot` are trusted-only as a whole (decision
#192): they compile and run native code, or hand LLVM objects to native code
that frees them, the power of an `extern:"c"` declaration. Every function of
the two modules (`llvmOrcCreateSession`, a session's `addText` and `lookup`,
`llvmAotEmitObjectFile`, `llvmHostCpuName`, ...) is `native.trust:<name>`
from an ordinary function, and their raw LLVM declarations are private to them
(`name.private`). A session's and a generation's native handles (`jit`,
`dylib`, `holds`, `tracker`, `hold`) are trusted fields, so an ordinary
function that has a session reads none of them (`native.trust:LlvmOrcSession.holds`);
`status` and `closed` stay readable. A dependency that uses them does so from a trusted function,
so it needs the root's `trusted.native` line like any other trusted code
([migrating-to-v0.2.80.md](migrating-to-v0.2.80.md#12-ablallvmorc-and-ablallvmaot-are-trusted-only)). The
string wipes `cryptoWipeString` and `tlsWipe` are trusted-only too, because
they zero whatever string they get, a shared or immutable one included: a
module wipes the strings it made through a private trusted wrapper. In v0.2.72 a restricted use is a warning (`warning[E_SEMANTIC]: native.trust:...`,
"from 0.2.73"); from v0.2.73 it is an error. The list for `abla/unsafe` is
`tools/unsafe-trusted-only.tsv`. Every restricted declaration, there and in the
other modules (`abla/bytes`, the crypto modules, `abla/kernel`,
`abla/sys/linux`, `abla/llvm/orc`, `abla/llvm/aot`, `abla/tls/pure/keysched`), carries the standard
library's own `@__abla_trusted_only` marker, which a program cannot use
(`annotation.reserved`).

```abla fragment
import "abla/unsafe/memory"
import "abla/unsafe/memory/raw"

trusted fun addressOf(buffer: NativeByteBuffer): int = nativePointerAddress(buffer.address)

fun main {
    val buffer = nativeByteBuffer(8)      // ordinary code: the factory
    println("${addressOf(buffer) != 0}")  // the raw address, through a trusted function
    buffer.close()
}
```

Object addresses are runtime-internal. The intrinsics that yield the address of
a value, an object, a field, a cell or an array (`ablaRuntimeValueAddress`,
`ablaRuntimeValueWord0`, `__ablaRuntimeWord0`, `__ablaRuntimeWord1`,
`__ablaRuntimeObjectAddress`, `__ablaRuntimeFieldAddress`,
`__ablaRuntimeFieldAddressScan`, `__ablaRuntimeFieldAddressIndexed`,
`__ablaRuntimeCellAddress`, `__ablaRuntimeArrayAddress`,
`__ablaRuntimeObjectDescriptor`), the field-slot accessors
(`ablaRuntimeLoadSlotU8`, `ablaRuntimeLoadSlotI32`, `ablaRuntimeLoadSlotI64`,
`ablaRuntimeStoreSlotU8`, `ablaRuntimeStoreSlotI32`, `ablaRuntimeStoreSlotI64`)
and the placed field accessors (`__ablaRuntimeFieldLoad`,
`__ablaRuntimeFieldStore`), are called only by
modules under `abla/runtime` and by the code the compiler generates for
compile-time evaluation. A call from anywhere else, trusted or not, is an error
(`native.runtime-internal:ablaRuntimeValueWord0`). The compiler and the backend
rely on no other code holding those addresses: an object can move or change
layout, and LLVM is told that raw memory never aliases a field slot.

Raw memory you allocate (`abla/unsafe/memory/raw`, `abla/unsafe/native`, C
allocations) stays yours to address. A function value's id, the one thing the
bridge and similar tools needed from a value's words, is
`ablaRuntimeFunctionId(f)`: the function a value calls, 0 for a value that
isn't a function.

```abla error
import "abla/runtime/scalar"

trusted fun word(value: any): int = ablaRuntimeValueWord0(value)

fun main: int = word(1)
// error: native.runtime-internal:ablaRuntimeValueWord0
```

`extern:"kind"` declares a function implemented outside Abla:

| Kind | Implemented by |
|---|---|
| `extern:"c"` | a C-ABI symbol, linked from libc or a declared native library |
| `extern:"intrinsic"` | the compiler, for raw memory and runtime operations |
| `extern:"host"` | the hosted platform runtime (`abla/platform/host`) |
| `extern:"compiler"`, `extern:"parser"` | the compiler, at compile time only (`abla/compiler`) |
| `extern:"inline-assembly"` | a template of target assembly ([llvm-backend.md](llvm-backend.md)) |

`noescape` on a declaration promises that it doesn't keep any Abla value it
receives, which lets region-owned values be passed to it
([regions.md](regions.md)). `trusted` and `noescape` are independent.

```abla
extern:"c" fun labs(value: int): int

fun main: int = labs(-5)
// exit: 5
```

A program may define a symbol it also declares: an `@export("name")` function and an `extern:"c"` declaration of
`name` are one function to the linker (a host test does this to stand in for a platform's native layer). The
declaration and the definition must have the same signature, the same parameter count, parameter types and result
(a nominal scalar is its underlying type), or the build fails with `extern.export-mismatch`, which names both
places; a C prototype isn't checked against its definition, so a mismatch would otherwise link and misbehave. A
declaration with no export in the program, and an export nobody declares, are as before. The standard library's own
declarations, methods and `@exportChecked` functions (whose ABI isn't the declared one) aren't compared.
The program's own calls of such a symbol are direct calls to the exported function (not through the exported
symbol), so they are inlined like any internal call; on a microcontroller target the usual "an exported function is
not inlined" rule leaves them out.

`@exportLocal("name")` (or an array of names) defines such a symbol for the program's own declarations only: the
function has internal linkage, it is in the output only when one of the program's calls reaches it, and it is never a
symbol foreign code can call. A hook an interface module declares and a platform module supplies costs nothing in a
program that never calls it, where an `@export` stays a global symbol the linker keeps. The signature is checked as
for `@export`; a local export that no `extern:"c"` declaration of the build names is an error
(`export.local-unbound`). Use `@export` for a symbol something outside the program (ESP-IDF, a host app) calls.

## Native declarations

Prototype-compatible `extern:"c"` declarations are supported by the C ABI
native module. Portable standard-library APIs do not expose C strings or
variadic functions. Native declarations must use ABI-safe types; conversions
between `string` and `cstring` are explicit or generated by a declared adapter.

A compiler may link the platform's C library for its own host runtime (the
macOS compilers link libSystem; the static Linux compiler links none). The language ABI itself does
not require libc. Freestanding targets provide allocation, panic, I/O, and
process hooks through a target runtime.

The current native ABI maps Abla `int` to C `int64_t`, `bool` to C `_Bool`,
`cstring` inputs to `const char*`, explicit `T*` to opaque native pointers, and
`void` directly. A `string` supplied to a declared `cstring` parameter receives
a generated NUL-terminated input adapter. A `cstring` result is rejected
at the declaration. For borrowed NUL-terminated text, declare a pointer
result, check for null and copy it with `nativeCString` from
`abla/unsafe/memory` while the pointer is valid.
Other types require an explicit adapter rather
than an unchecked cast. Native libraries are registered explicitly in the VM
and linked explicitly for generated code.

Two modules can declare the same C symbol. On native targets the declarations
must agree on the parameter count and the kind of each argument and result
(pointer, integer or floating point). They can differ in width, and a
declaration returning `void` can ignore the result. Each call uses its own
declaration, so check the widths against the header. Wasm requires matching
lowered types, including widths and the result.
For instance, one module can pass a `cstring` and another an explicit
pointer to the same function. The compiler uses each declaration's
conversion rules. If the declarations conflict, check both locations
against the C header. The compiler cannot check the header for you.

For a working example with string input, a pointer out-parameter and a
callback, see [Call SQLite and receive a row](packages.md#call-sqlite-and-receive-a-row).

Export adapters are a separate, manifest-described boundary. Their current
borrowed `string` input is length-delimited `(const uint8_t*, uint64_t)`, not a
C string. The adapter validates the pair and copies it into Abla ownership, so
the caller retains and may immediately reuse or release its buffer after the
call. The ABI manifest records `ownership: borrowed` and
`calleeAction: copy`.

An exported `(int) -> int` callback parameter lowers to a C callback taking an
explicit context pointer followed by `int64_t`. It is borrowed synchronously
for that exported call. The Abla function may invoke it directly, but export
validation rejects storing, returning, capturing, or forwarding it, so the
foreign pointer cannot outlive its caller-owned context. The manifest records
the callback signature, C calling convention, call lifetime, forbidden
retention, and the requirement that it not unwind across the ABI.

Checked export adapters are opt-in through `exportCheckedFunction`. Their C ABI
returns an `int32_t` status and moves the normal result to an out-pointer. A
panic becomes status `1`; its bytes are copied into a caller-owned buffer and
the full length is reported even when that buffer truncates the message.
A successful call sets the reported error length to zero when its pointer is
non-null. Status `2` reports invalid boundary output pointers. This contains control flow
and restores the runtime's recovery/root frames, but cleanup is abortive and
external side effects are not transactional. Direct exports remain explicitly
uncontained. Targets that do not advertise the required runtime capability
reject checked exports.

An exported `string` result is copied into an opaque foreign handle rather than
leaking the tracked `%AblaValue` or an interior runtime pointer. Callers inspect
it through the manifest-named data/length functions and must call the release
function exactly once. Its bytes remain valid until release. The initial handle
allocator is available on libc-backed targets; a libc-free extension must
provide its own compatible allocation contract before selecting this result
ABI.

## Compatibility baseline

The original examples establish the initial compatibility suite:

- functions, calls, trailing lambdas, and extension functions;
- variables, arrays, classes, interfaces, and annotations;
- arithmetic, comparisons, `if`, `when`, `while`, and `do while`;
- nullable values and pointers;
- imports and C externals;
- compile-time execution and compiler-context transformations.

Compatibility means accepted useful syntax and intended results, not matching
the prototype's LLVM text, unchecked casts, races, accidental `i32` ABI, or
known TODO behavior.
