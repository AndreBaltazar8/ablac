# Handling expected failures

Represent an expected absence with a nullable result. Check for `null` before
using the value, or supply a fallback with `??`. Here `divide` returns null
before dividing by zero. In `showAnswer`, `?? return` leaves the function
when the result is absent. On the next line, `result` has type `int`.
Inside a loop, use `?? continue` to skip an item or `?? break` to end the loop.
Use a separate `if` when the missing case needs its own work.

For a failure the caller needs to explain, import [`abla/result`](../stdlib/result.md).
Here `orFail` turns a missing quotient into an error with a code and a message.
In `label`, `?? return` unwraps a success or passes the same failure back to
the caller, even though the success type changes from `int` to `string`.
Use `when` to handle both outcomes. Read the message from `result.error.message`.

There is no general exception handler. `panic` terminates the program with status 101 and is not
a recoverable error value and does not run pending `defer` cleanup.

See [nullable types](../language.md#nullable-types),
[diagnostics](../diagnostics.md), and [debugging](../debugging.md).

[Runnable source](../../tests/cases/tour/06-errors.ab):

```abla run source=../../tests/cases/tour/06-errors.ab
import "abla/io"
import "abla/result"

fun divide(numerator: int, denominator: int): int? {
    if (denominator == 0) return null
    numerator / denominator
}

fun showAnswer(numerator: int, denominator: int): void {
    val result = divide(numerator, denominator) ?? return
    println("answer $result")
}

fun checkedDivide(numerator: int, denominator: int): Result<int> {
    divide(numerator, denominator).orFail("divide.zero", "cannot divide by zero")
}

fun label(denominator: int): Result<string> {
    val value = checkedDivide(12, denominator) ?? return
    Ok("answer $value")
}

fun main {
    showAnswer(12, 3)
    showAnswer(12, 0)
    val missing = divide(12, 0)
    println("fallback ${missing ?? -1}")
    for (denominator in [3, 0]) {
        val result = label(denominator)
        when (result) {
            is Ok<string> -> println(result.value)
            is Err<string> -> println(result.error.message)
        }
    }
}
// output:
// answer 4
// fallback -1
// answer 4
// cannot divide by zero
```

[Previous](05-ownership.md) · [Tour](README.md) · [Next](07-collections.md)
