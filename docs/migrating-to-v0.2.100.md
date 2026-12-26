# Migrating to v0.2.100

If you are upgrading from v0.2.91 or earlier, also read the
[v0.2.92 migration guide](migrating-to-v0.2.92.md).

## A TVar holds only values that cannot change

A `TVar` used to accept any type except a resource. Reading one that held an
array, a map or an object with a `var` field gave you that object, and nothing
stopped code from keeping it and changing it after the transaction, while
another thread was reading it. The compiler now refuses such a TVar with
`stm.value:<type>`.

A TVar can hold numbers, `bool`, `string`, enums, another `TVar`, a channel,
optional forms of these, and classes whose fields are all `val`s of such types.
Programs that use only those need no change.

**Items passed from one thread to another.** Use a channel in place of a
list in a TVar and `retry`:

```abla
import "abla/channel"
import "abla/io"

fun main {
    val jobs = Channel<int>(16)
    val worker = thread {
        var sum = 0
        while (true) {
            val job = jobs.receive()
            if (job == null) break
            sum += job
        }
        sum
    }
    for (job in 1 until 5) jobs.send(job)
    jobs.close()
    println("${await worker}")
}
// output:
// 10
```

**A list or map that several threads change.** Put it in a resource class
and share that through a `Mutex`:

```abla
import "abla/io"

resource class Visits(val pages: Map<string, int>)

fun visit(var visits: Visits): int {
    val count = (visits.pages.get("home") ?? 0) + 1
    visits.pages.set("home", count)
    count
}

fun main {
    val visits = Mutex(Visits(Map<string, int>()))
    val shared = visits.clone()
    val worker = thread { shared.with(visit) }
    visits.with(visit)
    await worker
    val total = visits.with { var v -> v.pages.get("home") ?? 0 }
    println("$total")
}
// output:
// 2
```

The compiler refuses to let `with` return the list or map itself, so all
use of it stays under the lock.

**An object with a `var` field.** Make the field a `val` and assign a new
object inside `atomic`:

```abla
import "abla/io"

class Seat(val name: string, val changes: int)

var seat: Seat by TVar(Seat("free", 0))

fun main {
    atomic { seat = Seat("Ana", seat.changes + 1) }
    println(atomic { seat.name })
}
// output:
// Ana
```
