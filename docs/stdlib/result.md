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

When a function changes from `T?` to `Result<T>`, update its callers too.
For example, replace `port == null` with `port is Err` and handle the failure
there. In the success branch, use `port.value` where you used the number.
The result itself is never null, so `?.` cannot select the success branch.

| | |
|---|---|
| `Result<T>` | a `sealed interface`: `Ok<T>` or `Err<T>`. `when` must name both (`when.non-exhaustive` otherwise) |
| `Ok<T>(value)` | the value |
| `Err<T>(error)` | the failure; `T` is the type the call would have returned, so the pair is one `Result<T>` |
| `Failure(code, message, detail = "", status = 0, cause = null)` | `code` is stable and meant for a program to branch on, `message` is for a person, `detail` is what the code can't say (the input), `status` a protocol's number for it (an HTTP status, an exit code; 0 for none), `cause` the `Failure?` this one wraps when a layer gives a code of its own for a failure from below. One class for the whole library, so a failure moves up through layers as it is |
| `failed<T>(code, message, detail = "", status = 0, cause = null)` | `Err<T>(Failure(...))` |
| `ok()` | `Ok<void>`: a `Result<void>` that went well, for a step that can fail but gives nothing back ([below](#a-step-with-no-value-resultvoid)) |
| `result.isOk()`, `result.isErr()` | whether the call went well, whether it failed |
| `result.failureOrNull()` | the `Failure`, or `null` when the call went well (`step().failureOrNull()?.message`) |
| `result.withDetail(text)` | the same result, an `Err`'s detail with `text` added before it (`"text: detail"`, or `text` alone when it had none), its code, message, status and cause kept: context a layer adds as the failure passes up |
| `result.valueOrNull()` | the value, or `null`: the bridge to `T?` (`?? default`, `?? return`); the reason is dropped |
| `result.unwrap()` | the value, or a `panic` naming the failure (`unwrap of an Err: disk.full: no space left`, with `: detail` after the message when the `Failure` has a detail, ` (status n)` when it has a status, and `; caused by ...` for each cause, at most 8), for a caller that has shown it can't fail: a test, `main` |
| `value.orFail(code, message, detail = "")` | the bridge from `T?`: `Ok` of the value, or `Err` when it is `null` |

> **A `Result<T?>`:** `valueOrNull()` is `null` both for an `Ok(null)` (a call that went well and gave no value) and for an `Err`. Ask `isOk()` (or
> `when`) to tell them apart before you read the value.

After `if (result is Err) return …` (or a `when` whose `is Err` arm returns) the rest of the block sees `result` as the `Ok`:
`result.value`, no `when`, no `unwrap` ([language](../language.md#sealed-interfaces-and-is)).

Which type says what: `T?` is *absent* (a lookup, `parseInt`: there is no reason to give), `Result<T>` is *failed, and here is why*, `panic` is a bug (an index, a division). A failure of the world must never be a panic.

A failure passes through layers by being rebuilt for each layer's `T`: `is Err<int> -> Err<string>(port.error)`, as `portLabel` does in tests/cases/modules/result.ab (three layers: text, port, label). The error is the same `Failure`, so nothing is converted. Written shorter: see "Propagation" below.

`failed` and `Ok` take their type from where the result goes, as other generic calls do: in a function declared `Result<int>`,
`failed("port.range", "...")` is a `Result<int>` and `Ok(number)` an `Ok<int>`; the `<int>` is needed only where nothing says
the type (`val r = failed<int>(...)`). A lambda whose expected function type returns a `Result<T>` returns one too:
`{ k -> Ok(k > 0) }` is a `(int) -> Result<bool>` there.

## Handling a discarded result

A statement that drops a `Result` or `Task<Result<T>>` gets
[`W_DISCARDED_RESULT`](../diagnostics.md). Handle the result with `when`,
or pass a failure to your caller with `?? return` in a function returning
`Result`. If an operation is deliberately best effort, give the result an
underscore-prefixed name. Await a task first so the operation runs.

A [thread](../concurrency.md#getting-an-error-back-from-a-worker) starts
immediately. Leaving its handle unused waits for the thread at scope exit
but loses its result. For a `Thread<Result<T>>`, use `when (await worker)`
to handle both outcomes.

```abla
import "abla/result"

fun recordVisit(): Result<void> = failed<void>("log.full", "Log is full")

fun main {
    val _ignored = recordVisit()
    val visit = task { recordVisit() }
    val _logged = await visit
}
```

## A resource as the value

Use `ResourceResult<T>` when the caller will own a resource. A plain
`Result<T>` cannot hold a resource such as `Ticket`. Trying to return
`Ok<Ticket>` as a `Result<Ticket>` gives `interface.affine-into-plain`. Bind the value of
`when` to a local so the rest of the function can use it directly.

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

fun showTicket(number: int): Result<void> {
    val result = issue(number)
    val ticket = when (result) {
        is ResourceOk<Ticket> -> move(result.value)
        is ResourceErr<Ticket> -> return Err<void>(result.error)
        else -> return failed<void>("unexpected", "Unknown ticket result")
    }
    println("got ${ticket.number}")
    ok()
}

fun main {
    val error = showTicket(7).failureOrNull()
    if (error != null) println(error.message)
}
// output:
// got 7
// released 7
```

The `ResourceOk` arm moves the ticket into the local binding. When
`showTicket` returns, the ticket is released once. The `ResourceErr` arm
returns the original failure. A resource interface cannot be `sealed`,
so `when` needs an `else` arm for other implementations. The compiler
does not require both named arms if you supply a fallback.

Use this pattern for [opening a CSV file](csv.md#stream-rows-from-a-file),
too. `ResourceResult` has no `unwrap` or `valueOrNull` and does not support
`?? return`. The caller chooses how to handle each arm.

## Notes

- **A `when` over a generic `Result` checks the classes the program makes.** `Err<int>` exists in a program only when something builds one (`failed<int>(...)`, an `Err<int>(...)`); a `when` that misses `Err<int>` in a program that never builds one is accepted, and refused as soon as one does.
- **`Failure` is not generic.** A library's own error type is its own `sealed interface`; `Result` forces nothing on it.
- **Existing APIs are not changed.** The classes with an `error: string` field and the `T?` results stay; new APIs may return `Result`.

## Propagation: `result ?? return`

A function that returns a `Result<R>` passes a failure up with `?? return`, the sibling of `x ?? return` on a `T?`:

```abla
import "abla/io"
import "abla/integer"
import "abla/result"

fun parseNumber(text: string): Result<int> = text.parseInt().orFail("number.parse", "not a number", text)

fun parsePort(text: string): Result<int> {
    val number = parseNumber(text) ?? return      // Err: leave with the same Failure, as a Result<int>
    if (number >= 1 && number <= 65535) Ok<int>(number) else failed<int>("port.range", "a port is 1 to 65535", text)
}

fun portLabel(text: string): Result<string> {
    val port = parsePort(text) ?? return          // a different R: Err<string>, the Failure kept
    Ok<string>("port ${port}")
}

fun main {
    for (text in ["8080", "70000", "web"]) {
        val label = portLabel(text)
        when (label) {
            is Ok<string> -> println(label.value)
            is Err<string> -> println("${label.error.code}: ${label.error.detail}")
        }
    }
}
// output:
// port 8080
// port.range: 70000
// number.parse: web
```

On an `Ok` the expression is the value; on an `Err` the function returns `Err<R>(failure)` with `R` the payload of its own declared result type, and the `Failure` is the same object, so
nothing is converted between layers. It is written as the parser writes it (the subject is held in a local first, so it is evaluated once):

```
{ val t = parseNumber(text)
  val t_ok = t as? Ok
  if (t_ok == null) return Err<R>(t.__ablaResultFailure())
  t_ok.value }
```

One type test decides (`Ok` takes the arguments of `t`, as in `t is Ok`). The helper `__ablaResultFailure` is the compiler's own, in `abla/result`; a program does not write it. Rules:

- It is only legal in a function whose declared result is `Result<R>` (a block body or an `=` body). In any other function, in a lambda (a `return` there leaves the lambda) or with
  a value of another type it is `result.propagate-type:<type>`.
- `result ?? default` is not a default: a Result is never null, so it is `result.propagate-type` too. Take a default through the bridge: `result.valueOrNull() ?? default`. The
  operator does not mean two things.
- For a `ResourceResult`, `?? return` gives `result.propagate-type:ResourceResult<T>`. [Bind the result of `when` and move the resource](#a-resource-as-the-value).
- `x ?? return` on a nullable is unchanged in a function that returns `void`; in a function that returns a `Result<R>` a bare `x ?? return` takes a Result, so on a nullable it is `result.propagate-subject:<type>` (write `x ?? return failed<R>(code, message)`).
- The compiler's own sources and the standard library do not use it before the next seed release.

The statement form passes a failure up and drops the value: `send(header) ?? return` is a whole statement, the step's value
(if it has one) unused. A condition is checked by returning the failure, as any early return is written:

```abla
import "abla/result"

fun reserve(seats: int, free: int): Result<int> {
    if (seats <= 0) return failed("seats.count", "reserve at least one seat")
    if (seats > free) return failed("seats.full", "not enough free seats", "$seats > $free")
    Ok(free - seats)
}
```

`withDetail` adds what this layer knows before passing the failure on, the code and message kept:
`connect(host).withDetail("host $host") ?? return` gives a `Failure` whose detail is `host db1: ...` (before what the detail already said).

## A step with no value: `Result<void>`

A step that can fail but gives nothing back returns `Result<void>`, and ends in `ok()`. Its caller writes the statement form:

```abla
import "abla/io"
import "abla/result"

fun send(bytes: int): Result<void> {
    if (bytes < 0) return failed("send.negative", "cannot send a negative count")
    ok()
}

fun handshake(host: string): Result<void> {
    send(1) ?? return
    send(-1).withDetail("host $host") ?? return
    ok()
}

fun main {
    val failure = handshake("db1").failureOrNull()
    if (failure != null) println("${failure.code}: ${failure.message} (${failure.detail})")
}
// output:
// send.negative: cannot send a negative count (host db1)
```

`ok()` is `Ok<void>` (its value is the one value of `void`); `Ok<void>()` without it is `E_NAMED_ARGUMENT_REQUIRED`, which says to
write `ok()`. `when`, `isOk`, `failureOrNull`, `unwrap` and `?? return` work on it as on any `Result<T>`.
