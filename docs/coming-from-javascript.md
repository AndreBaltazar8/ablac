# Coming from JavaScript

A few habits matter when porting a script. These examples come from an
inventory, a log report and a game loop.

## Check the value you mean

An `if` condition must be `bool`. Use `!= null` for presence, `!= ""`
for nonempty text and `.size > 0` for a nonempty array. A zero can be real
data. For a [JSON](json.md) field, `getInt` already returns zero for a
missing key. Use `intOrNull` with `??` to supply your own default.
To reject wrong types, handle the null case explicitly. For a large
inventory, check both the input byte and node limits with `jsonDecode`.

Classes take constructor arguments directly. A named argument uses `=`.
Share behaviour through a field or an interface with default methods.
Here the lot uses the item's reorder check. Set the quantity before
creating the lot. While the lot still borrows the item, changing the
original conflicts with that borrow.

```abla
import "abla/io"
import "abla/json"

class Item(var quantity: int, val reorder: int = 5) {
    fun low(): bool = quantity <= reorder
}
class Lot(val item: Item, val expiry: string?)

fun main {
    val row = jsonParse("{\"reorder\":0}").value
    val item = Item(2, reorder = row.intOrNull("reorder") ?? 5)
    item.quantity = 1
    val lot = Lot(item, null)
    val date = lot.expiry
    if (date != null && date != "") println(date)
    println("${lot.item.quantity} low=${lot.item.low()}")
}
// output:
// 1 low=false
```

## Keep the array a call returns

`sortedBy` takes a predicate that answers “does the first element come
before the second?” Bind the copy it returns. `filter` and `mapped`
also return new arrays. Use `append` to add to the original.

A [for loop](language.md#control-flow) takes the array length once.
Appending won't extend the loop. Removing can skip an element and stop
the program at an invalid index. Filter out spent items, or remove them
in place by walking indices backwards.

```abla
import "abla/io"
import "abla/array/query"

fun main {
    val turns = [10, 0]
    turns.append(2)
    val live = turns.filter { n -> n > 0 }
    val sorted = live.sortedBy { x, y -> x < y }
    println("first ${sorted[0]}, original ${turns[0]}")
}
// output:
// first 2, original 10
```

## Handle failures where they happen

Use [Result](stdlib/result.md) for recoverable failures. Handle the two
cases with `when`, or use `?? return` to pass a failure to your caller
when it also returns a `Result`. For [dates](stdlib/security-and-dates.md),
`utcIso8601Parse` returns a nullable millisecond count. A timestamp needs
`Z` and either no fraction or exactly three fractional digits. Check for
rejected log lines before grouping by UTC day. For numeric offsets or
longer fractions use [rfc3339Parse](stdlib/security-and-dates.md#log-timestamps-with-offsets).

```abla
import "abla/io"
import "abla/date"
import "abla/result"

fun day(stamp: string): Result<string> {
    val time = utcIso8601Parse(stamp) ?? return failed<string>("log.date", "Invalid timestamp")
    return Ok(utcDate(time).isoDate())
}

fun main {
    for (stamp in ["2024-01-01T23:00:00Z", "2024-01-01T23:00:00-03:00"]) {
        val result = day(stamp)
        when (result) {
            is Ok<string> -> println(result.value)
            is Err<string> -> println(result.error.code)
        }
    }
}
// output:
// 2024-01-01
// log.date
```

## Count bytes and divide deliberately

String size and indexing use UTF-8 bytes. Ordering compares bytes, so it
can differ from JavaScript's UTF-16 order. For Unicode scalars use
`abla/text`. A displayed character may contain several scalars.
Dividing two integers truncates towards zero. Convert before dividing
for a fractional average.

```abla
import "abla/io"
import "abla/text"
import "abla/float/text"

fun main {
    val face = "😀"
    println("${face.size} ${face.codePointCount()} ${face < "Ａ"}")
    val total = 5
    println("${total / 2} ${f64(total) / 2.0}")
}
// output:
// 4 1 false
// 2 2.5
```
