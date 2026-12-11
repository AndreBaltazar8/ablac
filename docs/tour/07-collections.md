# Arrays and maps

An `array<T>` grows with `append`, has a `size`, and supports iteration. A
`Map<K, V>` associates keys with values; `get` returns a nullable value because
the key might not exist. Explicit type arguments keep an empty map's intended
key and value types clear. When a missing key means there is nothing more to
do, bind it with `val count = counts.get(key) ?? return` in a function that
returns `void`. Use `?? 0` when zero is the right fallback.

The example uses integer values so iteration and map storage copy those values.
Resources and borrowed views have additional ownership rules; do not assume
that copying an integer and transferring a resource are the same operation.
If an array can be empty, `first()` and `last()` give `null` instead of an element, and `isEmpty()` asks the question
([reading the ends](../stdlib/arrays.md#read-the-ends-when-present)).

Use `for (n in numbers)` to read the values directly. When you also need the
position, write `for (i, n in numbers)`: `i` counts from 0, so the last index is
one less than the size. To read every entry of a map, `import "abla/map"` and
write `for ((key, value) in counts.entries())`.

## Start an empty local array

An untyped local `[]` takes its element type from its first `append`.
Read its elements after that append. If the first value is `null` or
another empty array, write the intended type on the declaration.

[Runnable source](../../tests/cases/tour/07-first-append.ab):

```abla run source=../../tests/cases/tour/07-first-append.ab
import "abla/io"

fun main {
    val labels = []
    labels.append("draft")
    labels.append("sent")
    println("${labels[0]} has ${labels[0].size} bytes")
}
// output:
// draft has 5 bytes
```

## Filtering and totals

`import "abla/array/query"` adds `filter`, `count`, `firstOrNull`, `sum`, `maxOf` and their relatives (without the import
the compiler's message names it). A block takes the element as a parameter and returns what to test or add up; `filter`
copies the kept elements into a new array. A `Map()` with no type arguments takes its key and value types from its
first `set`; read before any `set`, it is an error, and `Map<string, int>()` says the types outright.

[Runnable source](../../tests/cases/tour/07-query.ab):

```abla run source=../../tests/cases/tour/07-query.ab
import "abla/array/query"
import "abla/io"

fun main {
    val prices = [12, 5, 30, 8]
    val large = prices.filter { p -> p > 10 }
    println("${large.size} large, ${prices.count { p -> p < 10 }} small, total ${prices.sum()}")
    println("first over 20: ${(prices.firstOrNull { p -> p > 20 }) ?? -1}, largest ${prices.maxOf { p -> p }}")
}
// output:
// 2 large, 2 small, total 55
// first over 20: 30, largest 30
```

[Runnable source](../../tests/cases/tour/07-map-inferred.ab):

```abla run source=../../tests/cases/tour/07-map-inferred.ab
import "abla/io"

fun main {
    var seen = Map()
    seen.set("a", true)
    seen.set("b", false)
    println("${seen.size} keys, a is ${seen.getOrDefault("a", false)}, c is ${seen.getOrDefault("c", false)}")
}
// output:
// 2 keys, a is true, c is false
```

To update a counter by key, bind the key once and read and write that entry.
For example, `counts.set(id, (counts.get(id) ?? 0) + delta)` starts at zero
when the key is absent.

See [arrays](../language.md#arrays), [maps](../language.md#maps), and
[array operations](../stdlib/arrays.md).

[Runnable source](../../tests/cases/tour/07-collections.ab):

```abla run source=../../tests/cases/tour/07-collections.ab
import "abla/io"

fun main {
    val numbers = [2, 3]
    numbers.append(5)
    var sum = 0
    for (n in numbers) sum += n
    val counts: Map<string, int> = Map()
    counts.set("sum", sum)
    println("${numbers.size} items, sum ${counts.get("sum") ?? 0}")
    println("absent ${counts.get("absent") ?? -1}")
    for (i, n in numbers) println("[$i] $n")
}
// output:
// 3 items, sum 10
// absent -1
// [0] 2
// [1] 3
// [2] 5
```

## Choose an extreme or sort

Import `abla/array/query` for `min()` and `max()`,
and to sort other ordered element types with `sorted()`. Use
`minOrNull()` or `maxOrNull()` when the array can be empty. `maxOf` does
something different: it returns a key chosen by your function.

[Runnable source](../../tests/cases/tour/07-ordered-query.ab):

```abla run source=../../tests/cases/tour/07-ordered-query.ab
import "abla/array/query"
import "abla/io"

fun main {
    val weights: array<i32> = [i32(8), i32(3), i32(5)]
    val ordered = weights.sorted()
    println("min ${weights.min()}, max ${weights.max()}")
    println("${ordered[0]} ${ordered[1]} ${ordered[2]}")
}
// output:
// min 3, max 8
// 3 5 8
```

## Look up an index that may be missing

Import `abla/array` or `abla/text` for `getOrNull`.
A negative index or one at or beyond the size returns `null`. A string
index counts bytes, so it can select one byte of a multibyte character.

[Runnable source](../../tests/cases/tour/07-checked-index.ab):

```abla run source=../../tests/cases/tour/07-checked-index.ab
import "abla/array"
import "abla/io"
import "abla/text"

fun main {
    val names = ["pear", "fig"]
    val text = "é"
    println(names.getOrNull(1) ?? "missing")
    println(names.getOrNull(2) ?? "missing")
    println("${text.getOrNull(1) ?? -1}")
}
// output:
// fig
// missing
// 169
```

[Previous](06-errors.md) · [Tour](README.md) · [Next](08-compile-time.md)
