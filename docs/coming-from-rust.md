# Coming from Rust

## Five differences to check even if the port compiles

### 1. `0..4` visits five numbers

Rust's `0..4` becomes `0 until 4`. Use `0..4` in Abla for Rust's
`0..=4`. This matters when starting a fixed number of workers or
[indexing an array](stdlib/arrays.md).

```abla
import "abla/io"

fun main {
    val inclusive = 0..4
    val exclusive = 0 until 4
    println("${inclusive.size} ${exclusive.size}")
    for (i in 0 until 4) println("$i")
}
// output:
// 5 4
// 0
// 1
// 2
// 3
```

### 2. Compare the contents explicitly

Rust's `Vec` compares elements and a struct can derive `PartialEq`.
Abla's default `==` on arrays and class instances compares identity.
Two successful parses can produce distinct trees with the same contents.
Use [`sameElements`](stdlib/arrays.md#comparing-array-contents) for scalar arrays
and `sameElementsBy` to choose which fields to compare.

```abla
import "abla/array/equality"
import "abla/io"

class Num(val n: int)

fun main {
    val a = Num(7)
    val b = Num(7)
    val xs = [1, 2]
    val ys = [1, 2]
    println("${a == b} ${a.n == b.n} ${xs == ys} ${xs.sameElements(ys)}")
}
// output:
// false true false true
```

### 3. Word boundaries and case conversion are ASCII

Rust's `split_whitespace` splits at a nonbreaking space. Abla's
`splitWhitespace` keeps it inside a word. Only ASCII letters change
case with `lowercase`. Both languages measure string length in bytes.
See [text and Unicode](stdlib/text.md).

```abla
import "abla/io"
import "abla/text"

fun main {
    val words = "a\u{a0}b".splitWhitespace()
    val name = "ÉTÉ".lowercase()
    println("${words.size} $name")
}
// output:
// 1 ÉtÉ
```

### 4. A mapped array is ready immediately

Rust's iterator `map` runs as the consumer asks for items. Abla's
`mapped` runs the block for every element and returns a new array.
Use a loop with `break` if you want to stop at the first match.

```abla
import "abla/io"

fun main {
    var calls = 0
    val squares = [1, 2, 3].mapped { n -> calls += 1; n * n }
    println("$calls ${squares[0]}")
}
// output:
// 3 1
```

### 5. Check the integer width

An unconstrained integer in Rust defaults to `i32`. Abla's `int` is
signed and 64 bits wide. Use `addChecked` when a total could overflow.

```abla
import "abla/io"
import "abla/integer"

fun main {
    val n = 2147483647
    val fits = 9223372036854775807.addChecked(1) != null
    println("${n + 1} $fits")
}
// output:
// 2147483648 false
```

## Familiar forms

| Rust | Abla |
| --- | --- |
| `Vec<i64>` and `push` | `val xs: array<int> = []` then `xs.append(1)`. The owner can change the array through a `val`. |
| `pop()` | Import `abla/array` and use `xs.removeLastOrNull()`. |
| `HashMap` and `entry` for counts | Use `counts.set(w, (counts.get(w) ?? 0) + 1)` on a `Map<string, int>`, or import `abla/array/count` and use `words.frequencies()`. |
| Stable `sort_by_key` | Import [`abla/array/sort`](stdlib/arrays.md#sort-by-a-key) and keep the result of `xs.sortedByKey { x -> x.score }`. |
| Enum variants with payloads | Use a [sealed interface](language.md#interfaces), a class per variant and `when` with `is` arms. |
| `Option<T>` and `unwrap_or` | Use `T?` and `value ?? fallback`. |

### Clone the handle before starting a thread

A [mutex](concurrency.md) owns a resource. Each worker takes its own
handle to that same resource. Clone before capture to keep using the
original. The lock lasts for the `with` block. Return a scalar such as
an index and do the slow work outside the block.

```abla
import "abla/io"

resource class Counter(var n: int)

fun main {
    val counter = Mutex(Counter(0))
    val workers: array<Thread<int>> = []
    for (i in 0 until 4) {
        val q = counter.clone()
        workers.append(thread { q.with { var j -> j.n += 1; j.n } })
    }
    var total = 0
    for (worker in move(workers)) total += await worker
    val count = counter.with { var j -> j.n }
    println("$count $total")
}
// output:
// 4 10
```

### Propagate a failure

[Result](stdlib/result.md) takes one type argument. The failure is a
`Failure` with a code and a message. In a function returning a `Result`,
`?? return` passes the failure to the caller, like Rust's postfix `?`.

```abla
import "abla/io"
import "abla/integer"
import "abla/result"

fun quantity(text: string): Result<int> {
    val n = text.parseDigits().orFail("number", "expected digits") ?? return
    if (n == 0) return failed<int>("zero", "expected a positive quantity")
    Ok<int>(n)
}

fun main {
    for (text in ["7", "0", "bad"]) {
        val result = quantity(text)
        when (result) {
            is Ok<int> -> println("${result.value}")
            is Err<int> -> println(result.error.code)
        }
    }
}
// output:
// 7
// zero
// number
```
