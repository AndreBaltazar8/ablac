# Results: a value or why there is none

`abla/result` is for a call whose input can be wrong: a file, a socket, a body, a line of text. Its type says it can fail and says why:

```abla
import "abla/io"
import "abla/integer"
import "abla/result"

fun parsePort(text: string): Result<int> {
    val number = text.parseInt().orFail("port.number", "a port is a number", text)
    when (number) {
        is Ok<int> -> if (number.value >= 1 && number.value <= 65535) number else failed<int>("port.range", "a port is 1 to 65535", text)
        is Err<int> -> number
    }
}

fun main {
    for (text in ["8080", "70000", "web"]) {
        val port = parsePort(text)
        when (port) {
            is Ok<int> -> println("port ${port.value}")
            is Err<int> -> println("${port.error.code}: ${port.error.message} (${port.error.detail})")
        }
    }
}
// output:
// port 8080
// port.range: a port is 1 to 65535 (70000)
// port.number: a port is a number (web)
```

| | |
|---|---|
| `Result<T>` | a `sealed interface`: `Ok<T>` or `Err<T>`. `when` must name both (`when.non-exhaustive` otherwise) |
| `Ok<T>(value)` | the value |
| `Err<T>(error)` | the failure; `T` is the type the call would have returned, so the pair is one `Result<T>` |
| `Failure(code, message, detail = "")` | `code` is stable and meant for a program to branch on, `message` is for a person, `detail` is what the code can't say (the input). One class for the whole library, so a failure moves up through layers as it is |
| `failed<T>(code, message, detail = "")` | `Err<T>(Failure(...))` |
| `result.valueOrNull()` | the value, or `null`: the bridge to `T?` (`?? default`, `?? return`); the reason is dropped |
| `result.unwrap()` | the value, or a `panic` naming the failure (`unwrap of an Err: disk.full: no space left`, with `: detail` after the message when the `Failure` has a detail), for a caller that has shown it can't fail: a test, `main` |
| `value.orFail(code, message, detail = "")` | the bridge from `T?`: `Ok` of the value, or `Err` when it is `null` |

Which type says what: `T?` is *absent* (a lookup, `parseInt`: there is no reason to give), `Result<T>` is *failed, and here is why*, `panic` is a bug (an index, a division). A failure of the world must never be a panic.

A failure passes through layers by being rebuilt for each layer's `T`: `is Err<int> -> Err<string>(port.error)`, as `portLabel` does in tests/cases/modules/result.ab (three layers: text, port, label). The error is the same `Failure`, so nothing is converted. Not yet written shorter: see "Propagation" below.

## A resource as the value

A plain `Result` refuses a payload that is a `resource class`: the value would be let go unreleased (`interface.affine-into-plain:Result<Ticket>:Ok<Ticket>`). `ResourceResult<T>`, `ResourceOk<T>` and `ResourceErr<T>` are the same shape for a resource:

```abla
import "abla/io"
import "abla/result"

resource class Ticket(val number: int) {
    fun drop(): void { println("released ${this.number}") }
}

fun issue(number: int): ResourceResult<Ticket> {
    if (number < 0) return ResourceErr<Ticket>(Failure("ticket.negative", "no ticket for a negative number"))
    ResourceOk<Ticket>(Ticket(number))
}

fun main {
    val result = issue(7)
    when (result) {
        is ResourceOk<Ticket> -> {
            val ticket = move(result.value)       // the arm owns the ticket now
            println("got ${ticket.number}")
        }
        is ResourceErr<Ticket> -> println(result.error.message)
        else -> println("not reached")
    }
}
// output:
// got 7
// released 7
```

A resource interface can't be `sealed`, so the `when` needs an `else` arm, and the compiler does not check that both classes are named. There is no `unwrap` or `valueOrNull` for it: a resource moves out of `ResourceOk` in the arm.

## Notes

- **A `when` over a generic `Result` checks the classes the program makes.** `Err<int>` exists in a program only when something builds one (`failed<int>(...)`, an `Err<int>(...)`); a `when` that misses `Err<int>` in a program that never builds one is accepted, and refused as soon as one does.
- **`Failure` is not generic.** A library's own error type is its own `sealed interface`; `Result` forces nothing on it.
- **Existing APIs are not changed.** The classes with an `error: string` field and the `T?` results stay; new APIs may return `Result`.

## Propagation (planned, not built)

Every layer above rebuilds the `Err` by hand (`is Err<int> -> Err<string>(port.error)`). The planned shorter form, after this module has shipped and the seed knows it, is `??` with `return` on a `Result`, the sibling of `x ?? return` on a `T?`:

```
val number = parseNumber(text) ?? return      // Err(e): return Err<R>(e) from a function returning Result<R>
```

It is a desugar in the parser like the one `??` already is (`{ val t = parseNumber(text); if (t != null) t else return }`): the subject is held in a local, and the `Err` arm returns `Err<R>(t.error)` where the function's result is `Result<R>`:

```
{ val t = parseNumber(text)
  when (t) {
      is Ok<int> -> t.value
      is Err<int> -> return Err<R>(t.error)
  } }
```

It would be legal only in a function whose result is a `Result<R>` (a new error, `result.propagate-type`), and only as a `val` initializer like `x ?? return`. `result ?? default` on a `Result` stays `result.valueOrNull() ?? default`: the operator would not mean two things. A new syntax needs a seed release before `src/` or the stdlib use it.
