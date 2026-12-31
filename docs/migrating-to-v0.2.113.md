# Migrating to v0.2.113

If you are upgrading from v0.2.99 or earlier, also read the
[v0.2.100 migration guide](migrating-to-v0.2.100.md).

## What a Mutex or Shared holds has one name

A program could put a list in a `Mutex` and keep its own name for it, then
change the list without the lock while another thread was using it. The
compiler now refuses that, with `ownership.shared-alias` where the value goes
in and `ownership.shared-escape` inside a `with` callback. It concerns values
that can be changed: lists, maps, objects with a `var` field, and closures that
captured one.

**A list made before the Mutex.** Hand it over:

```abla
resource class Names(var all: array<string>)

fun main {
    val names = ["tea", "coffee"]
    val shared = Mutex(Names(move(names)))
    shared.with { var n -> n.all.append("milk"); 0 }
}
```

**A list from a parameter or an object.** Store a copy: whoever passed it still
has it.

```abla
import "abla/io"

class Settings(var colors: array<int>)
resource class Work(var colors: array<int>)

fun main {
    val settings = Settings([1, 2])
    val work = Mutex(Work([]))
    work.with { var w ->
        val colors: array<int> = []
        for (color in settings.colors) colors.append(color)
        w.colors = colors
        0
    }
    settings.colors.append(3)
    println("${work.with { var w -> w.colors.size }}")
}
// output:
// 2
```

**A result taken out under the lock.** Put a new value in its place in the same
callback, on every path:

```abla
import "abla/io"

class Job(var id: int)
resource class Queue(var jobs: array<Job>)
class Batch(var jobs: array<Job>)

fun main {
    val first = [Job(1), Job(2)]
    val queue = Mutex(Queue(move(first)))
    val batch = Batch([])
    queue.with { var q -> batch.jobs = q.jobs; q.jobs = []; 0 }
    batch.jobs[0].id = 10
    println("took ${batch.jobs.size}, left ${queue.with { var q -> q.jobs.size }}")
}
// output:
// took 2, left 0
```

**One job at a time.** A `Mutex.with` callback cannot return a `Job` directly.
Give each worker its own holder and move the job into it with `takeAt`
(or `take` for a map). Indexing with `q.jobs[0]` would leave the job in the
queue too. Process the job after the lock is released.

```abla
import "abla/io"

class Job(var cost: int)
resource class Queue(val jobs: array<Job>)
class Batch(var job: Job? = null)

fun main {
    val queue = Mutex(Queue([Job(3)]))
    val batch = Batch()
    queue.with { var q ->
        if (q.jobs.size > 0) batch.job = q.jobs.takeAt(0)
        0
    }
    val job = batch.job
    if (job != null) println(job.cost)
}
// output:
// 3
```

**A counter that a payload changes in its `drop`.** Give the payload a clone
of a `Mutex` that holds the counter.

[Ownership](ownership.md#one-name-for-what-a-mutex-or-shared-owns) has the whole
rule and what it does not see.
