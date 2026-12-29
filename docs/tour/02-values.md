# Values and types

Use `val` for a binding assigned once and `var` for a binding you reassign.
The compiler infers the type from the initializer, or you can write it after
`:`. Here the inferred type of `count` is `int`. `string` holds text and `bool`
holds `true` or `false`. String templates embed `$name` or `${expression}`.

`int?` may hold an integer or `null`. `a ?? b` evaluates `b` only when `a` is
null. A `val` binding does not by itself freeze the object it refers to; the
ownership chapter explains mutation and borrowing.

Use `count += 1` to write `count = count + 1` and `count -= 1` to write
`count = count - 1` when updating a mutable local.

See [types](../language.md#types) and the [text API](../stdlib/text.md).

## Converting numbers

A numeric type name is a function: `f64(n)` and `f32(n)` make a float from an integer, `int(x)`, `u8(x)` and `i32(x)`
make an integer from a float. A float becomes an integer by dropping its fraction, and a float outside the range stops at
the type's end (`u8(300.0)` is 255); an integer converted to a narrower integer keeps its low bits (`u8(300)` is 44). No
import is needed for the conversion itself (printing the float directly or in a template needs `abla/float/text`). See [numbers and conversions](../language.md#types).

[Runnable source](../../tests/cases/tour/02-conversions.ab):

```abla run source=../../tests/cases/tour/02-conversions.ab
import "abla/float/text"
import "abla/io"

fun main {
    val items = 7
    val average = f64(items) / 2.0
    val whole = int(average)
    val clipped = u8(300.0)
    val wrapped = u8(300)
    println("$average $whole $clipped $wrapped")
}
// output:
// 3.5 3 255 44
```

## Text methods without an import

Common methods on `string`, arrays, maps and integers work with no `import` line for them: `trim()`, `parseInt()`,
`removePrefix()`, `splitOnce()` and `getOrDefault()` among them. The compiler loads the library module the first time a
program calls one. `splitOnce` gives a pair, or `null` when the separator is absent, so `?? return` (from the errors chapter)
leaves `main` for a line without `=`, and `val (key, value) = ...` names both parts. The [language reference](../language.md)
lists the names.

[Runnable source](../../tests/cases/tour/02-library.ab):

```abla run source=../../tests/cases/tour/02-library.ab
import "abla/io"

fun main {
    val raw = "  width=42  "
    val (key, value) = raw.trim().splitOnce("=") ?? return
    val doubled = (value.parseInt() ?? 0) * 2
    println("${key.removePrefix("wi")} $doubled")
}
// output:
// dth 84
```

[Runnable source](../../tests/cases/tour/02-values.ab):

```abla run source=../../tests/cases/tour/02-values.ab
import "abla/io"

fun main {
    val name: string = "Ada"
    var count = 2
    count += 1
    val active: bool = count > 0
    val optional: int? = null
    println("$name: $count, active=$active")
    println("fallback: ${optional ?? 10}")
}
// output:
// Ada: 3, active=true
// fallback: 10
```

[Previous](01-hello.md) · [Tour](README.md) · [Next](03-functions.md)
