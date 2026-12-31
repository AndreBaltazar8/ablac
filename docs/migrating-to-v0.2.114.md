# Migrating to v0.2.114

v0.2.112 and v0.2.113 were never published, so their changes reach you in this
version. Read the [v0.2.113 migration guide](migrating-to-v0.2.113.md) too.

## A `Mutex.with` callback can return an object

It could only return numbers and other plain values, so a worker needed an
object of its own to move a job into. Nothing has to change, but that object is
no longer needed: a callback can return a value it took out with `takeAt` or
`take`, a value it put a new one in place of, or a new one.

```abla
import "abla/io"

class Job(var cost: int)
resource class Queue(val jobs: array<Job>)

fun main {
    val queue = Mutex(Queue([Job(3)]))
    val job = queue.with { var q -> if (q.jobs.size == 0) null else q.jobs.takeAt(0) }
    if (job != null) println(job.cost)
}
// output:
// 3
```

Returning a value the `Mutex` still holds stays an error, as does a new object
that points at one:

```abla error
class Job(var cost: int)
resource class Queue(val jobs: array<Job>)

fun main {
    val queue = Mutex(Queue([Job(3)]))
    val job = queue.with { var q -> q.jobs[0] }
}
// error: ownership.shared-escape
// error: take it out with `takeAt` or `take`
```

A callback can also return text now. Text never changes, so it is a copy
already.

[Ownership](ownership.md#one-name-for-what-a-mutex-or-shared-owns) has the whole
rule.
