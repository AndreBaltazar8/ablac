# Functions and control flow

Parameters and return types follow `:`. An expression body uses `=`; a block
returns its last expression, while `return` leaves early. Named arguments can
be written in a different order. Omitted arguments use the declared defaults.

`if` is an expression: both branches below produce a string. `1..3` includes
both ends; `0 until 3` would stop before 3. A loop can accumulate into a `var`.
Use `when` for several alternatives as programs grow.

See [functions](../language.md#functions) and
[control flow](../language.md#control-flow).

[Runnable source](../../tests/cases/tour/03-functions.ab):

```abla run source=../../tests/cases/tour/03-functions.ab
import "abla/io"

fun price(quantity: int, unit: int = 5, shipping: int = 0): int =
    quantity * unit + shipping

class Shop(val unit: int) {
    fun total(quantity: int): int = unit * quantity
}

fun label(value: int): string {
    if (value == 0) return "empty"
    if (value < 10) "small" else "large"
}

fun main {
    println("${price(3)} ${price(2, shipping = 3)}")
    println("${price(2, shipping = 3, unit = 7)} ${price(unit = 7, quantity = 2)}")
    val shop = Shop(unit = 5)
    println("${shop.total(quantity = 2)}")
    var total = 0
    for (n in 1..3) total += n
    println("$total is ${label(total)}")
}
// output:
// 15 13
// 17 14
// 10
// 6 is small
```

## Choosing arguments by name

In `price(3)`, the first argument supplies `quantity`. The two defaults give
you three items at 5 each with no shipping charge.

For two items with a shipping charge of 3, write **`price(2, shipping = 3)`**.
The label lets you skip `unit` and keep its default of 5. Writing
`price(2, 3)` would set the unit price to 3 and give a total of 6 instead of 13.

Put positional arguments first. After the first label, name every remaining
argument. You can reorder the named arguments, as in
`price(2, shipping = 3, unit = 7)`. Each supplied expression runs once in
the order you write it. Then omitted defaults run in parameter order.
A default can use an earlier parameter.

The same rules apply to [constructors and methods](04-classes.md).
In `Shop(unit = 5).total(quantity = 2)`, the constructor takes `unit`
and the method takes `quantity`. The method reads `unit` from the shop.

## Fixing a named call

Each call below has one mistake. The compiler
suggests `shipping` for the misspelling in the first call.

```abla error source=../../tests/cases/tour/03-arguments.ab
fun price(quantity: int, unit: int = 5, shipping: int = 0): int =
    quantity * unit + shipping

class Shop(val unit: int) {
    fun total(quantity: int): int = unit * quantity
}

fun main {
    price(2, shiping = 3)
    price(2, quantity = 3)
    price(unit = 7, 2)
    price(unit = 7)
    Shop(unit = 5).total(unit = 2)
}
// error: E_NAMED_ARGUMENT_UNKNOWN
// error: did you mean `shipping`?
// error: E_NAMED_ARGUMENT_DUPLICATE
// error: E_NAMED_ARGUMENT_ORDER
// error: E_NAMED_ARGUMENT_REQUIRED
// error: E_NAMED_ARGUMENT_TARGET
```

| Error | What to change | Corrected call |
|---|---|---|
| `E_NAMED_ARGUMENT_UNKNOWN` | Match the spelling in the declaration. | `price(2, shipping = 3)` |
| `E_NAMED_ARGUMENT_DUPLICATE` | The first `2` already supplies `quantity`. Choose one quantity. | `price(3)` |
| `E_NAMED_ARGUMENT_ORDER` | Give the final `2` a label. | `price(unit = 7, quantity = 2)` |
| `E_NAMED_ARGUMENT_REQUIRED` | Supply `quantity`, which has no default. | `price(2, unit = 7)` |
| `E_NAMED_ARGUMENT_TARGET` | Check the method on this receiver. Here `total` takes `quantity`. | `Shop(unit = 5).total(quantity = 2)` |

## Updating a flag: `&&=` and `||=`

`ready &&= check()` keeps `ready` true only while every check passes, and it
calls `check()` only while `ready` is still true: once the network check fails,
the printer is never checked. `warned ||= cond` sets a flag once a condition
holds. See [operators](../language.md#expressions-and-operators).

[Runnable source](../../tests/cases/tour/03-logical.ab):

```abla run source=../../tests/cases/tour/03-logical.ab
import "abla/io"

fun check(name: string, ok: bool): bool {
    println("checking $name")
    ok
}

fun main {
    var ready = true
    ready &&= check("disk", true)
    ready &&= check("network", false)
    ready &&= check("printer", true)
    var warned = false
    warned ||= !ready
    println("ready $ready, warned $warned")
}
// output:
// checking disk
// checking network
// ready false, warned true
```

[Previous](02-values.md) · [Tour](README.md) · [Next](04-classes.md)
