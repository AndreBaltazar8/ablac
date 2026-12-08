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

[Previous](06-errors.md) · [Tour](README.md) · [Next](08-compile-time.md)
