# Coming from JavaScript

Porting JavaScript or TypeScript from Node? These examples come from an
inventory, a deployment report and a game loop.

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
For one key calculation per element, import [`abla/array/sort`](stdlib/arrays.md#sort-by-a-key) and use `rows.sortedByKey { r -> r.name }`.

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

## Fetch two feeds in parallel

A TypeScript field `team?: string` can become `val team: string? = null`
in a constructor. Callers may omit it. To distinguish an absent JSON key
from an explicit `null`, check `row.has("team")` before applying a default.
`intOrNull` also returns `null` for the wrong type. If the default is
only for missing or null values, reject a quoted number separately.

```abla
import "abla/io"
import "abla/json"

fun main {
    val parsed = jsonParse("""[{}, {"minutes":0}, {"minutes":"123"}]""")
    if (!parsed.succeeded) {
        eprintln("Invalid JSON")
        return
    }
    for (row in parsed.value.values) {
        if (row.get("minutes").isNull()) println("5")
        else {
            val minutes = row.intOrNull("minutes")
            if (minutes == null) println("bad minutes")
            else println("$minutes")
        }
    }
}
// output:
// 5
// 0
// bad minutes
```

`Promise.all` can wait for requests already in flight. An Abla `task`
starts when awaited, so awaiting two blocking calls in sequence runs
one at a time. For two independent feeds, start both [threads](concurrency.md)
before joining either. This test substitutes a fixed HTTP response and
prints results in input order even if the second thread finishes first.

```abla
import "abla/http"
import "abla/io"

fun load(path: string): string {
    val client = httpClient("localhost", { request: string, limit: int, timeout: int ->
        HttpTransportResult("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok", true)
    })
    val reply = client.send(httpGet(path))
    if (!reply.succeeded || !reply.complete) return "network failure"
    if (reply.response.status != 200) return "HTTP ${reply.response.status}"
    "$path ${reply.response.body}"
}

fun main {
    val eu = thread { load("/eu") }
    val us = thread { load("/us") }
    val feeds = [await eu, await us]
    for (feed in feeds) println(feed)
}
// output:
// /eu ok
// /us ok
```

For a local [HTTP server](networking.md) replace the client with
`httpIpv4Client("127.0.0.1:8080", "127.0.0.1", 8080, deadlineMilliseconds = 2000)`.
Pass just the path and query to `httpGet`. For many feeds, bound the
number of workers. Merge the responses on the calling thread. To print
a map of mutable groups in key order, sort `groups.keys()` with
`.sortedBy { a, b -> a < b }` and look up each group.

## Handle failures where they happen

Use [Result](stdlib/result.md) for recoverable failures. Handle the two
cases with `when`, or use `?? return` to pass a failure to your caller
when it also returns a `Result`. For [dates](stdlib/security-and-dates.md),
`utcIso8601Parse` returns a nullable millisecond count. A timestamp needs
`Z` or an offset such as `-03:00` and either no fraction or exactly three
fractional digits. Check for rejected log lines before grouping by UTC day.
For other fraction lengths use [rfc3339Parse](stdlib/security-and-dates.md#log-timestamps-with-offsets).

```abla
import "abla/io"
import "abla/date"
import "abla/result"

fun day(stamp: string): Result<string> {
    val time = utcIso8601Parse(stamp) ?? return failed<string>("log.date", "Invalid timestamp")
    return Ok(utcDate(time).isoDate())
}

fun main {
    for (stamp in ["2024-01-01T23:00:00Z", "2024-01-01T23:00:00-03:00", "2024-01-01T23:00:00"]) {
        val result = day(stamp)
        when (result) {
            is Ok<string> -> println(result.value)
            is Err<string> -> println(result.error.code)
        }
    }
}
// output:
// 2024-01-01
// 2024-01-02
// log.date
```

Use `utcIso8601` to format UTC milliseconds. Invalid dates such as
2026-02-29 are rejected even when JavaScript rolls them into March.

## Count bytes and divide deliberately

String size and indexing use UTF-8 bytes. `text.slice(start)` copies
the suffix from that byte offset. Choose a character boundary. An explicit
end offset is exclusive. Negative offsets panic.
`uppercase()` changes ASCII letters only and `trim()` leaves nonbreaking
spaces in place. Ordering compares bytes, so it can differ from
JavaScript's UTF-16 order. For Unicode scalars use
`abla/text`. A displayed character may contain several scalars.
Dividing two integers truncates towards zero. Convert before dividing
for a fractional average. For `mean.toFixed(1)` use `f64Fixed(mean, 1)`
from `abla/float/fixed`.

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
