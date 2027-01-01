# Arrays

The `array<T>` type, indexing, `append`, `reserve`, `truncate`, `clear` and `takeAt` are built into
the language ([arrays](../language.md#arrays)), as are `isEmpty()`, `isNotEmpty()`, `first()` and `last()`, which need no import.
The [automatic methods](../language.md#methods-of-built-in-types-need-no-import)
`removeLast`, `removeAt`, `appendAll`, `mapped`, `sortedBy`, `sorted`, `any`, `all` and `contains` also need no import.
Import `abla/array` for `removeLastOrNull` and `getOrNull`.

| Task | Example | Import |
|---|---|---|
| [Read either end](#read-the-ends-when-present), or use a fallback | `values.first() ?? 0` or `values.last() ?? 0` | None |
| [Read an index](#read-a-possibly-missing-index) that might be out of range | `values.getOrNull(i)` | `abla/array` |
| [Copy a range](#copy-a-range) or a suffix | `values.slice(1, 3)` or `values.slice(1)` | `abla/array/slice` |
| [Append another array](#appending-another-array) of copyable elements | `values.appendAll(more)` | None |
| [Check for a value](#looking-for-an-element) | `values.contains(5)` | None |
| [Compare contents in order](#comparing-array-contents) | `xs.sameElements(ys)` | `abla/array/equality` |
| [Sort by two fields](#sort-by-two-fields) | `jobs.sortedBy { a, b -> … }` | None |
| [Sort by a key](#sort-by-a-key) | `jobs.sortedByKey { j -> j.name }` | `abla/array/sort` |
| [Find the first positive number](#filtering-counting-and-totals) | `values.firstOrNull { n -> n > 0 }` | `abla/array/query` |

`first()`, `last()`, `getOrNull(i)` and `firstOrNull { ... }` return the element
or `null` if they find none. For an array of nullable elements,
`getOrNull(i)` also returns `null` for a stored `null`.

The built-in `filledArray(count, value)` creates a fresh mutable array with
`count` copies of one value. It works with numbers, booleans, characters
and strings. A zero count gives an empty array, and a negative count
panics. It requires no import.

```abla
import "abla/io"

fun main {
    val columns = filledArray(6, 0)
    columns[0] = 9
    println("${columns.size} ${columns[0]} ${columns[1]}")
}
// output:
// 6 9 0
```

| Function | Result |
|---|---|
| `values.takeAt(index)` | The move-out primitive: removes and returns the owned element at `index`, preserving the remaining order and capacity. |
| `values.removeAt(index)` | A helper for `takeAt(index)`. |
| `values.removeLast()` | Removes and returns the last element in O(1). |
| `values.removeLastOrNull()` | Removes and returns the last element in O(1), or returns `null` when the array is empty. A stored `null` is removed and also returns `null`. |

These operations work for ordinary and resource elements, at runtime and compile
time. They remove the slot before returning the value, without dropping or closing
it. The caller owns the result: it can move it elsewhere or let its normal scope
cleanup drop it. Array cleanup drops only the elements still in the array.
A discarded resource result is also dropped normally.

An invalid index panics before changing the array. An empty `removeLast()` panics
with `index -1 out of bounds for array of size 0`. Removing the last element is
O(1); removing an earlier element shifts the following elements and takes O(n).
For a FIFO queue use [a deque](#double-ended-queues) with `removeFirstOrNull()`
instead of repeatedly calling `takeAt(0)`.
Successful removals keep capacity and do not allocate storage. Mutating a shared receiver,
or removing while its resource element is borrowed, is rejected.

```abla
import "abla/array"
val values = [10, 20, 30]
val middle = values.takeAt(1) // 20; values now contains [10, 30]
val last = values.removeLast() // 30; values now contains [10]
```

## Read the ends when present

`values.first()` and `values.last()` are the first and last element, or `null`
when the array is empty, so each caller chooses a fallback with `??`.
`isEmpty()` and `isNotEmpty()` say whether there is any element. None of them
needs an import.

```abla
import "abla/io"

fun main {
    val drafts = ["draft", "sent"]
    val none: array<string> = []
    println(drafts.first() ?? "none")
    println(none.first() ?? "none")
    println("${drafts.isNotEmpty()} ${none.isEmpty()}")
}
// output:
// draft
// none
// true true
```

For numbers, booleans, enums and strings, you can return the optional
value, store it or append it to an array of optional values. To append
to an array of numbers, handle the empty case first.

```abla
import "abla/io"

fun top(stack: array<int>): int? = stack.last()

fun duplicateTop(var stack: array<int>) {
    val value = top(stack) ?? return
    stack.append(value)
}

fun main {
    val stack: array<int> = []
    val history: array<int?> = []
    history.append(stack.last())
    duplicateTop(stack)
    println(stack.size)
    stack.append(7)
    history.append(top(stack))
    duplicateTop(stack)
    println(stack[1])
    println(history[0] == null)
    println(history[1] ?? 0)
}
// output:
// 0
// 7
// true
// 7
```

Objects, nested arrays and resources are still borrowed. Change an object's
field through the array index. To move a resource out, use `takeAt(0)` or
`removeLast()`. The array can't change while the resource is borrowed.

## Read a possibly missing index

Import `abla/array` for `values.getOrNull(index)`.
It follows the same rules as `first()` for an element in range. A missing position
and a stored null both return `null`. The
[checked indexing example](../tour/07-collections.md#look-up-an-index-that-may-be-missing)
shows how to choose a fallback.

## Copy a range

`items.slice(begin, end)` returns a new array from `begin` up to but
excluding `end`. `items.slice(begin)` goes to the end. Both forms panic
unless `0 <= begin <= end <= items.size`. An empty range is valid.
The copy is shallow. Replacing an element does not change the original
array, but objects in both arrays still refer to the same instances.
Resource elements cannot be copied.

```abla
import "abla/array/slice"
import "abla/io"

fun main {
    val items = [10, 20, 30]
    val tail = items.slice(1)
    tail[0] = 99
    println("${items[1]} ${tail[0]} ${tail.size} ${items.slice(1, 2).size}")
}
// output:
// 20 99 2 1
```

## Looking for an element

`values.any { value -> ... }` is `true` when the test is true of some element
and `values.all { value -> ... }` when it is true of every one; each stops at
the first element that decides, `any` of an empty array is `false` and `all` of
one is `true`. They only look at the elements, so they work for resources (a
typed parameter, `{ ticket: Ticket -> ticket.seat == 3 }`) and never move or drop one.

`values.contains(x)` compares with `==`, so it exists for the element types whose
`==` compares values: integers, floats, `bool` and `string`. On an object, an array
or a map `==` is identity, so a `contains` would only find the same object; it is
not defined for them, and the error says to write `values.any { value -> ... }`
with the comparison you mean.

```abla
import "abla/array"
import "abla/io"

class Order(val id: int, val paid: bool)

fun main {
    val orders = [Order(1, true), Order(2, false)]
    println("${orders.any { order -> !order.paid }} ${orders.all { order -> order.id > 0 }}")
    println("${[3, 5, 8].contains(5)} ${["a", "b"].contains("c")}")
}
// output:
// true true
// true false
```

## Comparing array contents

`xs == ys` checks whether both names refer to the same array. Import
`abla/array/equality` to compare lengths and elements in order. For the
same scalar types as `contains`, `sameElements` compares each pair with
`==`. Even an array compared with itself fails this check if it contains NaN.

Use `sameElementsBy` for objects, nested arrays or a comparison of your
own. Different lengths give `false` without calling the predicate. Otherwise
it runs from left to right and stops at the first mismatch.

Both helpers stop at the first difference, so timing can reveal where it is.
For secret tokens or MACs, use `constantTimeEquals(left, right)` from
`abla/crypto` on equal-length byte strings at runtime.

```abla
import "abla/array/equality"
import "abla/io"

class Row(val id: int, val name: string)

fun main {
    val old = [Row(1, "Sue")]
    val current = [Row(1, "Susan")]
    val idsMatch = old.sameElementsBy(current) { a, b -> a.id == b.id }
    println("${[1, 2].sameElements([2, 1])} $idsMatch")
}
// output:
// false true
```

## Filtering, counting and totals

These are in `abla/array/query`: `import "abla/array/query"` first (a call without it is `method.unknown`, and its help names the import). `any`'s rule for resources holds for the ones that only look: `count`, `firstOrNull`, `indexOfFirst`, `sum`, `sumOf` and the `maxOf`/`minOf` family borrow each element.
`filter` copies the kept elements into a fresh array, so it needs copyable elements, as `mapped` does (numbers, strings, arrays of those, classes of plain fields or of a generic class; not a resource).

| Call | Result |
|---|---|
| `values.filter { v -> test }` | a fresh array of the elements the test is true of |
| `values.count { v -> test }` | how many |
| `values.firstOrNull { v -> test }` | the first such element (as for `first()`), or `null` |
| `values.indexOfFirst { v -> test }` | its position, or `-1` |
| `values.sumOf { v -> int }` | the total (`0` for an empty array), wrapping on overflow. Use `sumOfChecked` to detect overflow. |
| `ints.sum()`, `floats.sum()` | the total. Integer `sum()` wraps on overflow. Use `sumChecked()` to detect it. |
| `ints.sumChecked()`, `values.sumOfChecked { v -> int }` | the total as `int?` (`0` for an empty array). Both stop at the first overflowing addition and return `null`, without calling the block on later elements. |
| `values.maxOf { v -> int }`, `values.minOf { v -> int }` | the largest (smallest) of what the block returns; an empty array panics |
| `values.maxOfOrNull { v -> int }`, `minOfOrNull` | the same, `null` for an empty array |

`sumOf`, `maxOf` and `minOf` take a block that returns an `int`; for floats and strings write a loop (`sum()` does take an `array<f64>`). They are meant to become one
generic function each once the language has an `Ordered` bound (a number or a string, anything with `<`), which will accept every program that uses them today.
A map's `entries()` is an array, so all of these work on it: `scores.entries().maxOf { e -> e.value }`.

```abla
import "abla/array/query"
import "abla/io"

class Order(val id: int, val total: int)

fun main {
    val orders = [Order(1, 40), Order(2, 90), Order(3, 25)]
    val big = orders.filter { order -> order.total > 30 }
    println("${big.size} ${orders.count { order -> order.total < 30 }} ${orders.sumOf { order -> order.total }} ${orders.maxOf { order -> order.total }}")
    println("${(orders.firstOrNull { order -> order.total > 50 })?.id ?? -1} ${orders.indexOfFirst { order -> order.id == 3 }}")
}
// output:
// 2 1 155 90
// 2 2
```

To remove the first matching value, find its index first. `removeAt` expects
an index, even on an array of integers. Guard against `-1` when there is no
match.

```abla
import "abla/array/query"
import "abla/io"

fun main {
    val recent = ["tea", "coffee", "tea"]
    val index = recent.indexOfFirst { item -> item == "tea" }
    if (index >= 0) recent.removeAt(index)
    for (item in recent) println(item)
}
// output:
// coffee
// tea
```

## Counting occurrences

Import `abla/array/count` to count how often each string or integer occurs.
Use `frequencies()` for the elements themselves, or `countBy` to choose a
`string`, `int` or enum key for each element. For example, count words and then
count them by their size in bytes.

```abla
import "abla/array/count"
import "abla/io"
import "abla/text"

fun main {
    val words = "red blue red".splitWhitespace()
    val counts = words.frequencies()
    for (word in counts.keys()) println("$word ${counts.get(word) ?? 0}")
    val bySize = words.countBy { word -> word.size }
    println("Three bytes: ${bySize.get(3) ?? 0}")
}
// output:
// red 2
// blue 1
// Three bytes: 2
```

Both return a fresh `Map<K, int>` with keys in order of first occurrence.
An empty array gives an empty map. `countBy` calls the block once per element
in array order. For a key that never occurred, `get` returns `null`.
To keep counting in the same map, use `counts.addTo(key, 1)`.

## Appending another array

When you know roughly how many elements are coming, call `values.reserve(n)` to make room for `n` elements in total without changing the size or contents.
A smaller request does nothing. A negative count or one above 72,057,594,037,927,935 panics.

`values.appendAll(more)` appends each element of `more` to the end of `values`,
in order, and leaves `more` as it was. The elements must be copyable: moving
resources from one array to another is a loop that takes each one. An array
can't be appended to itself (pass a copy).

```abla
import "abla/array"
import "abla/io"

fun main {
    val names = ["ada"]
    names.reserve(3)
    names.appendAll(["alan", "grace"])
    println("${names.size} ${names[2]}")
}
// output:
// 3 grace
```

## Transforming each element

`values.mapped { value -> ... }` returns a fresh array. It calls the block once
per element in input order, and an empty input produces an empty result. The
block may change what it captures (append to an array, set a map key): `mapped`,
`sortedBy`, `any` and `all` take an `FnMut` and don't keep it. Both
element types must be copyable. Resource elements require a loop that transfers
ownership explicitly.

```abla
import "abla/array"
import "abla/io"

fun main {
    val sizes = ["pear", "fig", "apple"].mapped { word -> word.size }
    println("${sizes[0]} ${sizes[1]} ${sizes[2]}")
}
// output:
// 4 3 5
```

## Sorting

The automatic sorting methods use a stable merge sort, O(n log n), that returns a new array and leaves the receiver
unchanged:

| Function | Result |
|---|---|
| `values.sortedBy { a, b -> a.key < b.key }` | A copy ordered by `less`, a strict "comes before" test. Elements neither of which comes before the other keep their order. To order by one field, [`sortedByKey`](#sort-by-a-key) is faster. |
| `values.sorted()` | A copy in ascending order. Import `abla/array/query` for element types other than `int` and `string`. The element type must satisfy [`Ordered`](../language.md#generic-ordering). |

String values sort in byte order. Floating-point NaNs sort last and retain
their input order. The elements are copied, so use these with copyable
element types. For a class with mutable fields, use [`sortedByKey`](#sort-by-a-key):
the new array holds the same objects, so a change through either array shows in both. To order by two fields,
sort by the second one first, because ties keep their order. For resources, sort an array of
row indices and use them to look up the original rows. The `sortedStrings(strings)` function in `abla/text` gives
the same string order.

### Sort by a key

To order objects by one field, or when comparing two elements costs more
than reading their keys, use
`sortedByKey` from `abla/array/sort`. It calls the block once per
element in input order and returns a new array. The key must satisfy
`Ordered`. Ties keep their input order, even with `descending = true`.
NaNs come last in both directions. A panic in the block stops the sort.
With number keys it is several times faster than `sortedBy` on long arrays.

```abla
import "abla/array/sort"
import "abla/io"

class Job(val name: string, val priority: int)

fun main {
    val jobs = [Job("zip", 1), Job("mail", 2), Job("copy", 2)]
    val byName = jobs.sortedByKey { j -> j.name }
    val rush = jobs.sortedByKey({ j: Job -> j.priority }, descending = true)
    println("${byName[0].name} ${rush[0].name} ${rush[1].name}")
}
// output:
// copy mail copy
```

Import `abla/array/query` for `values.min()` and `values.max()` on arrays whose
elements satisfy `Ordered`. Each returns the first element tied for the
extreme. A floating-point NaN anywhere makes the result NaN. Use
`minOrNull()` and `maxOrNull()` for an empty array, where `min()` and `max()`
panic.

```abla
import "abla/array"
val words = ["pear", "fig", "apple"]
val byLength = words.sortedBy { a, b -> a.size < b.size } // ["fig", "pear", "apple"]
```

### Sort by two fields

Compare the second field only when the first two keys are equal. Here a
higher priority comes first, then names in ascending order.

```abla
import "abla/io"

class Job(val name: string, val priority: int)

fun main {
    val jobs = [Job("zip", 2), Job("mail", 1), Job("copy", 2)]
    val ordered = jobs.sortedBy { a, b ->
        if (a.priority == b.priority) a.name < b.name else a.priority > b.priority
    }
    for (job in ordered) println(job.name)
}
// output:
// copy
// zip
// mail
```

### Ordered queries

Import `abla/array/query` to sort an array of any
element type that meets `Ordered` or to find its minimum or maximum. Existing `array<int>.sorted()`
and `array<string>.sorted()` calls keep working with their usual imports or
the prelude. The existing `minOf` and `maxOf` still return a key selected by
the caller. The [ordered query example](../tour/07-collections.md#choose-an-extreme-or-sort)
uses these methods on an array of `i32`.

## Double-ended queues

`abla/collections` provides `Deque<T>` for copyable values. Start with
`deque<T>()`. `append(value)` adds at the back and `prepend(value)` adds at the
front, both in amortized O(1) time. `first()` and `last()` read either end.
`removeFirstOrNull()` and `removeLastOrNull()` remove and return the value.
All four take O(1) time and return `null` on an empty deque. For nullable
elements, they also return `null` for a stored null. Use `isEmpty()` or
`size()` to check for elements before removing one.
`values()` takes O(n) time and space to make a front-to-back array snapshot
that remains independent of later inserts and removals.

For a steady integer FIFO, a plain array can be faster below about 40
elements. The native release benchmark crosses over between 32 and 48
elements. The exact point depends on the element type and target.

```abla
import "abla/collections"
import "abla/io"

fun main {
    val pending = deque<string>()
    pending.append("regular")
    pending.prepend("urgent")
    println(pending.first() ?? "none")
    for (name in pending.values()) println("queued $name")
    println("sent ${pending.removeFirstOrNull() ?? "none"}")
    println("remaining ${pending.size()}")
}
// output:
// urgent
// queued urgent
// queued regular
// sent urgent
// remaining 1
```

## Hash sets

Import `abla/collections/set` for `Set<K>`. `set<K>()` creates an empty set and
`setOf(values)` keeps the first occurrence of each array element in order.
Keys are `int`, `string` or an enum, with the same integer and byte equality as `Map`.

- `add(key)` returns `true` for a new key. A duplicate keeps its position.
- `has(key)` tests membership. `remove(key)` returns `true` for a key it removes.
  Removing and reinserting a key moves it to the end.
- `size()` counts keys, `isEmpty()` checks for zero keys, and `clear()` removes every key.
- `values()` returns an insertion-order array snapshot. Use `for (key in keys.values())`
  to iterate. Later edits to either collection leave the other's membership intact.

Import `abla/collections/render` for `asText()`. The adapter reads the set's
current keys when it is rendered. Integers appear in decimal and strings in
quotes. Quotes and backslashes are escaped, and other bytes outside printable
ASCII appear as `\xHH`. Import `abla/text/render` to pass the adapter to `println`.

```abla
import "abla/collections/set"
import "abla/collections/render"
import "abla/io"
import "abla/text/render"

fun main {
    val labels = setOf(["draft", "sent", "draft"])
    println(labels.asText())
    labels.remove("draft")
    labels.add("draft")
    println("${labels.asText()}")
}
// output:
// set{"draft", "sent"}
// set{"sent", "draft"}
```
