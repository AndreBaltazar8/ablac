# Classes and interfaces

A class lists constructor properties as `val` or `var`. Methods name those
properties directly (`width`, not `this.width`; `this.` is only needed when a parameter or
local has the same name). An interface declares operations; the class explicitly
names the interfaces it implements after `:`. Merely having matching method
names does not make a class conform.

`describe` accepts any `Shape`, so it can work with other shapes without
knowing their concrete class. The interface call selects the implementation
of the actual value passed in.

See [classes](../language.md#classes) and
[interfaces](../language.md#interfaces).

[Runnable source](../../tests/cases/tour/04-classes.ab):

```abla run source=../../tests/cases/tour/04-classes.ab
import "abla/io"

interface Shape {
    fun area(): int
}

class Rectangle(val width: int, val height: int) : Shape {
    fun area(): int = width * height
}

fun describe(shape: Shape): string = "area ${shape.area()}"

fun main {
    val rectangle = Rectangle(3, 4)
    println(describe(rectangle))
}
// output:
// area 12
```

## Print your own values

Implement `Text` from `abla/text/render` to choose what an instance displays.
Its `text()` method supplies both the string template and `println(point)`.
Import `abla/io` for ordinary strings and `println()` without arguments.
Run this example with `ablac run`. The [text reference](../stdlib/text.md#display-a-class-as-text)
shows a direct call to the console overload.

[Runnable source](../../tests/cases/tour/04-text.ab):

```abla run source=../../tests/cases/tour/04-text.ab
import "abla/io"
import "abla/text/render"

class Point(val x: int, val y: int) : Text {
    fun text(): string = "(${x}, ${y})"
}

fun main {
    val point = Point(3, 4)
    println("start at $point")
}
// output:
// start at (3, 4)
```

## Give a class an order

`<T: Ordered>` lets a generic function use the comparison operators.
Integers and strings already satisfy the bound. A class can implement
`Comparable<Self>` from `abla/order`, replacing `Self` with its own type.
Return a negative number, zero, or a positive number from `compareTo`.
Zero ties the order; equality still follows its own rules.

[Runnable source](../../tests/cases/tour/04-order.ab):

```abla run source=../../tests/cases/tour/04-order.ab
import "abla/io"
import "abla/order"

class Job(val priority: int, val name: string) : Comparable<Job> {
    fun compareTo(other: Job): int =
        if (priority < other.priority) -1
        else if (priority > other.priority) 1
        else 0
}

fun <T: Ordered> higher(a: T, b: T): T = if (a > b) a else b

fun main {
    println("${higher(2, 5)}")
    println(higher(Job(2, "read"), Job(5, "write")).name)
}
// output:
// 5
// write
```

## Sealed interfaces and `when`

A `sealed interface` lists all its classes in its own module, so a `when` with
an `is` arm for each class, and `null ->` for a nullable value, needs no
`else`. In an arm with one `is`, the value has that class's type
(`shape.side`). An arm can name several classes (`is Rectangle, is Dot`); there
the value keeps the interface's type, not null, so the arm calls what `Shape`
declares. See
[interfaces](../language.md#interfaces).

[Runnable source](../../tests/cases/tour/04-sealed.ab):

```abla run source=../../tests/cases/tour/04-sealed.ab
import "abla/io"

sealed interface Shape {
    fun area(): int
}

class Square(val side: int) : Shape {
    fun area(): int = side * side
}
class Rectangle(val width: int, val height: int) : Shape {
    fun area(): int = width * height
}
class Dot : Shape {
    fun area(): int = 0
}

fun describe(shape: Shape?): string = when (shape) {
    is Square -> "square of side ${shape.side}"
    is Rectangle, is Dot -> "area ${shape.area()}"
    null -> "no shape"
}

fun main {
    println(describe(Square(3)))
    println(describe(Rectangle(2, 5)))
    println(describe(null))
}
// output:
// square of side 3
// area 10
// no shape
```

## Testing a class: `is`

`shape is Circle` is a bool, and where it holds (the `then` of an `if`, the right side of `&&`) `shape` has the class's
type. After `if (shape is Circle) return ...` the rest of the block knows what is left: with one class remaining in a
sealed interface, `shape` is a `Square` there, so `shape.side` needs no `when`.

[Runnable source](../../tests/cases/tour/04-narrowing.ab):

```abla run source=../../tests/cases/tour/04-narrowing.ab
import "abla/io"

sealed interface Shape {
    fun area(): int
}

class Circle(val radius: int) : Shape {
    fun area(): int = 3 * radius * radius
}
class Square(val side: int) : Shape {
    fun area(): int = side * side
}

fun describe(shape: Shape): string {
    if (shape is Circle) return "circle of radius ${shape.radius}"
    "square of side ${shape.side}"
}

fun main {
    println(describe(Circle(2)))
    println(describe(Square(3)))
    val shape: Shape = Square(4)
    val large = shape is Square && shape.side > 3
    println("large square: $large")
}
// output:
// circle of radius 2
// square of side 3
// large square: true
```

## Enums

An `enum` names a fixed set of values. A `when` with an arm for every variant needs no
`else`, as for a sealed interface; `"$size"` is the variant's name and `Size.fromValue(n)` the
variant numbered `n` (counting from 0), or `null`. An enum carries no data: for variants
with fields, use a sealed interface and a class for each. See
[enums](../language.md#enums).

[Runnable source](../../tests/cases/tour/04-enums.ab):

```abla run source=../../tests/cases/tour/04-enums.ab
import "abla/io"

enum Size { Small, Medium, Large }

fun Size.price(): int = when (this) {
    Size.Small -> 2
    Size.Medium -> 3
    Size.Large -> 4
}

fun main {
    val size = Size.Medium
    println("$size costs ${size.price()}")
    val read = Size.fromValue(2)
    if (read != null) println("size 2 is $read")
}
// output:
// Medium costs 3
// size 2 is Large
```

[Previous](03-functions.md) · [Tour](README.md) · [Next](05-ownership.md)
