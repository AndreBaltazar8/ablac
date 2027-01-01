# Coming from Kotlin

## Five differences to check even if the port compiles

### 1. Objects compare by identity

Two Kotlin data class instances can be equal because their constructor
fields are equal. In Abla, `==` on objects asks whether both names refer to
the same instance. A [copy](language.md#copy-with-selected-fields-replaced)
is a new instance. Arrays and maps also compare by identity.
For Kotlin’s `contentEquals` on scalar arrays, use
[`sameElements`](stdlib/arrays.md#comparing-array-contents). For arrays of
objects, pass the comparison to `sameElementsBy`.

```abla
import "abla/io"
import "abla/array/equality"

class Point(val x: int, val y: int = 0)
fun Point.samePosition(p: Point): bool = this.x == p.x && this.y == p.y

fun main {
    val p = Point(y = 3, x = 2)
    val other = p.copy()
    val (x, y) = other
    val same = [p].sameElementsBy([other]) { a, b -> a.samePosition(b) }
    println("${[x, y].sameElements([2, 3])} $same")
    println("$x $y ${p == other} ${p.samePosition(other)}")
}
// output:
// true true
// 2 3 false true
```

### 2. A return leaves the lambda

A `return` inside Kotlin's inline `map` can leave the enclosing function.
In Abla it returns one result to `mapped`. To stop at the first match,
return from a loop in the enclosing function.

```abla
import "abla/io"

fun firstEven(xs: array<int>): int? {
    for (x in xs) if (x % 2 == 0) return x
    null
}

fun main {
    val xs = [2, 3]
    val ys = xs.mapped { n -> if (n == 2) return n else n * 2 }
    println("${ys[0]} ${ys[1]} ${firstEven(xs) ?? -1}")
}
// output:
// 2 6 2
```

### 3. String positions count UTF-8 bytes

Kotlin/JVM indexes UTF-16 code units. Abla's `s[i]` reads a byte,
so interpolating it prints a number. For a Unicode code point use
`codePointSlice` with an exclusive end. The [text helpers](stdlib/text.md)
`uppercase` and `lowercase` change ASCII letters only. Splitting on an
empty separator returns the whole string in one piece.

```abla
import "abla/io"
import "abla/text"

fun main {
    val text = "éA"
    println("${text.size} ${text[1]} ${text.codePointSlice(1, 2)}")
    println("${"café".uppercase()}")
}
// output:
// 3 169 A
// CAFé
```

### 4. An int has the width of Kotlin Long

Use `i32` when you need Kotlin Int arithmetic. Both widths wrap. Use
`addChecked` from `abla/integer` for an `int` sum that returns `null` on
overflow. Integer division rounds toward zero in both languages.

```abla
import "abla/io"

fun main {
    val wide = 2147483647
    val narrow = i32(wide)
    println("${wide + 1} ${narrow + i32(1)} ${-7 / 3} ${-7 % 3}")
}
// output:
// 2147483648 -2147483648 -2 -1
```

### 5. A val can own a mutable array

A Kotlin `List` gives a read-only view. An Abla array literal gives its
owner a mutable array, even when the binding is a `val`. Assigning the array
to a second local lends it to that name. Change it through the original
owner, or use `mapped` to build a separate array.

```abla
import "abla/io"

fun main {
    val items = [1, 2]
    items.append(3)
    val separate = items.mapped { x -> x }
    separate[0] = 9
    println("${items.size} ${items[0]} ${separate[0]}")
}
// output:
// 3 1 9
```

## Familiar forms

| Kotlin | Abla |
| --- | --- |
| `data class` | Write `class` with `val` fields as above. |
| A sealed class hierarchy | Use a [sealed interface](language.md#interfaces) and a class for each case. |
| `name?.let { … }` | For a stable local, use `if (name != null) { … }` and refer to `name` inside. |
| `x ?: fallback`, `x!!` | Use `x ?? fallback` or check for `null` before using the value. |
| A property in the class body, `var hits = 0` | Declare it in the constructor with a default: `class Counter(val name: string, var hits: int = 0)`. |
| `when { a > b -> … }` | `when` matches a value. Between conditions, write `if (a > b) … else if (a == b) … else …`. It gives a value too. |
| `n.toString()`, `n.toDouble()` | `"$n"` and `f64(n)` |
| `mutableSetOf<String>()`, `ArrayDeque<Int>()` | `set<string>()` from [`abla/collections/set`](stdlib/arrays.md#hash-sets) and `deque<int>()` from `abla/collections` |
| `Map<Color, Int>` with an enum key | Use the variant's number: `Map<int, int>`, `counts.set(color.value, n)`. `Color.fromValue(key)` gives the variant back. |
| `in 200..299` in a `when` | Use `if (status >= 200 && status <= 299)`. |
| `xs.map { it + 1 }` | Write `xs.mapped { x -> x + 1 }`. Lambda parameters have explicit names. |
| `xs.sortedByDescending { it.score }` | Import [`abla/array/sort`](stdlib/arrays.md#sort-by-a-key) and use `xs.sortedByKey({ x: Row -> x.score }, descending = true)` for an array of `Row`. |
| `parts.joinToString(",")` | Import `abla/text` and use `parts.join(",")`. |
| `try` and `catch` | Handle [Result](stdlib/result.md) with `when`, or propagate a failure with `?? return` in a function returning a Result. |
| `File(...).bufferedReader().use { … }` | For a small file check `Path(name).readTextResult().succeeded` and use the same result's `text`. For larger files see [line readers](stdlib/system.md). |

For `groupBy`, build a map of arrays. Keep the keys in a separate array if
you need the order in which the groups first appeared.

```abla
import "abla/io"

fun main {
    val groups = Map<string, array<int>>()
    for (status in [200, 404, 201]) {
        val key = if (status >= 200 && status <= 299) "ok" else "other"
        val group = groups.get(key) ?? []
        group.append(status)
        groups.set(key, group)
    }
    val ok = groups.get("ok") ?? []
    println("${ok.size}")
}
// output:
// 2
```
