# Cleanup, generators, tasks and threads

This page covers code that doesn't run straight through from top to bottom:
cleanup that runs when a scope ends (`defer`), sequences produced on demand
(`generator`), cooperative coroutines (`task`) and operating-system threads
(`thread`).

- [`defer`](#defer)
- [Generators](#generators)
- [Tasks](#tasks)
- [Threads](#threads)
- [Cooperative cancellation](#cooperative-cancellation)
- [Two workers, ordered results](#two-workers-ordered-results)
- [At compile time](#at-compile-time)
- [Diagnostics](#diagnostics)

Tasks and threads need a hosted target (Linux or macOS). Generators and
`defer` work everywhere.

## `defer`

`defer { ... }` registers cleanup that runs when the enclosing block ends,
however it ends: by falling through, or by `return`, `break` or `continue`.
Several registrations in one block run in reverse order, last registered
first, and before the block's resources are dropped.

```abla
import "abla/io"

fun process(items: array<string>): int {
    println("open")
    defer { println("close") }
    for (item in items) {
        defer { println("  done $item") }
        if (item == "skip") continue
        println("  handle $item")
    }
    if (items.size > 2) return items.size
    defer { println("only when small") }
    0
}

fun main {
    println("result ${process(["a", "skip"])}")
    println("result ${process(["a", "b", "c"])}")
}
// output:
// open
//   handle a
//   done a
//   done skip
// only when small
// close
// result 0
// open
//   handle a
//   done a
//   handle b
//   done b
//   handle c
//   done c
// close
// result 3
```

- A `defer` is registered when execution reaches it. The last one above is
  never reached on the `return items.size` path, so it doesn't run there.
- The body must be a block that produces `void` (`defer.result`); a final
  assignment such as `defer { depth -= 1 }` counts as a statement, as at the
  end of a `void` function. It can't `return`, `break` or `continue` out of
  itself (`defer.control`).
- A `defer` inside a loop body runs at the end of every iteration, including
  one cut short by `continue` or `break`.
- A panic ends the program without running pending `defer`s.

## Generators

A generator produces a sequence of values, one `yield` at a time, for a
`for` loop to consume. Its type is `Generator<T>`, where `T` is the type of
the yielded values:

```abla
import "abla/io"

fun countdown(from: int): Generator<int> = generator {
    var n = from
    while (n > 0) {
        yield n
        n -= 1
    }
}

fun evensUpTo(limit: int): Generator<int> = generator {
    for (i in 0..limit) if (i % 2 == 0) yield i
}

fun main {
    for (n in countdown(3)) println("$n")
    var sum = 0
    for (even in evensUpTo(10)) sum += even
    println("sum of evens: $sum")
}
// output:
// 3
// 2
// 1
// sum of evens: 30
```

- `yield value` gives one value to the consumer. `yield` takes the whole
  expression after it: `yield k * 10` yields `k * 10`.
- A generator body must contain at least one `yield` (`generator.empty`).
  `yield` outside a generator is `yield.outside-generator`.
- Yielded values can't be borrowed views or affine values (`yield.affine`).
  Every `yield` in one generator must have the same type (`yield.type`).
- A generator is single-pass: iterate over it once.
- Generators can be nested: a generator body may iterate another generator.

A generator is lazy. Creating one runs nothing; each time its `for` loop asks
for the next value, the body runs from where it stopped up to the next
`yield`, keeping its locals as they were. So the producer and the consumer
take turns, and a generator may go on forever, since its consumer decides
when to stop:

```abla
import "abla/io"

fun naturals(): Generator<int> = generator {
    defer { println("closed") }
    var n = 0
    while (true) {
        println("producing $n")
        yield n
        n += 1
    }
}

fun main {
    for (n in naturals()) {
        println("got $n")
        if (n == 1) break
    }
    println("done")
}
// output:
// producing 0
// got 0
// producing 1
// got 1
// closed
// done
```

- Leaving the loop early, by `break` or by `return` from inside it, closes
  the generator: its pending `defer`s run and what it owns is dropped, last
  first. Finishing the body does the same. A generator that is dropped
  without being iterated, or before it is finished, is closed when it is
  dropped.
- What a generator owns: affine values it captures, which move into it when
  it is created, and the affine locals of its body that are alive at a
  `yield`.
- `yield` is a statement of the generator's body: of a block, a branch of a
  statement `if` or `when`, or a loop body. It has no value, so it can't be
  part of an expression (`generator.yield-position`). It can't be inside a
  `region` either: while the generator waits at a `yield`, its consumer runs,
  and what the consumer allocates would land in the region and be freed with
  it.
- A generator is compiled into a resumable state machine (`src/generator.ab`),
  the same at run time, under `ablac run`, on WebAssembly and at compile
  time. A body's locals that live across a `yield` are kept in the
  generator, between steps, and a loop without a `yield` in it keeps its
  locals on the stack.

## Tasks

A task discarded as a statement never starts there. The same applies to a task created with `val job = task { … }` or `val job = makeTask()` if you never use `job`. The compiler warns by default, even at the end of a `void` body. Use `await` to run it or bind it to `val _ignored` to discard it deliberately. Threads start on creation.

`task { ... }` creates a cooperative coroutine of type `Task<T>`, where `T`
is the body's result. It doesn't start yet. `await` runs it, waits for it
to finish and returns its result. A task runs on the current OS thread, and
awaiting a task from inside a task doesn't block that thread.
If an `await` never returns, see [My program never finishes](debugging.md#my-program-never-finishes)
to distinguish a busy loop from a task waiting for input.

```abla
import "abla/io"

fun parse(text: string): int {
    println("  parsing $text")
    text.size
}

fun main {
    val first = task { parse("alpha") }
    val second = task { parse("be") }
    println("tasks created")
    val total = await first + await second
    println("total $total")
    val outer = task {
        val inner = task { parse("nested") }
        await inner * 10
    }
    println("${await outer}")
}
// output:
// tasks created
//   parsing alpha
//   parsing be
// total 7
//   parsing nested
// 60
```

- `await` binds tightly: `await first + await second` adds two results.
- A task is affine: `await` consumes it, and it can't be copied. To await
  tasks kept in an array, iterate over `move(array)`:
  `for (job in move(jobs)) total += await job`. Awaiting a borrowed element
  is `ownership.await-borrow`
  ([ownership.md](ownership.md#collections-of-resources)).
- `await` applies to a `Task` or a `Thread` (`await.type`).
- A task's result can't be a borrowed view or an affine value
  (`task.affine-result`).
- A panic inside a task ends the whole program at once, exactly as on the
  main thread: the message goes to standard error and the exit status is
  101. `await` doesn't catch it.

## Threads

To pass values between threads, see [Channels](#channels).

`thread { ... }` starts an operating-system thread immediately and returns
a `Thread<T>`. `await` joins it and returns its result. A thread that goes
out of scope without being awaited is joined then, so no thread outlives
the scope that started it.

```abla
import "abla/io"

resource class Counter(var value: int)

fun addBatch(var counter: Counter): int {
    counter.value += 10
    counter.value
}

fun main {
    val state = Mutex(Counter(0))
    val forWorker = state.clone()
    val worker = thread { forWorker.with(addBatch) }
    val mine = state.with(addBatch)
    val theirs = await worker
    println("results add up to ${mine + theirs}")
    println("final value ${state.with(addBatch) - 10}")
}
// output:
// results add up to 30
// final value 20
```

Whichever thread takes the lock first sees 10 and the other sees 20, so the
two results always add up to 30.

A thread shares nothing by accident:

- A thread body may capture only `Shared<T>`, `Mutex<T>` and `Weak<T>`
  handles, which move into the thread, `TVar<T>`s, which change only in
  [transactions](language.md#transactions), and [channels](#channels). Clone a handle first if the
  parent needs it too (`thread.capture-type`).
- It can't assign to a captured variable (`thread.capture-mutation`) or name
  a mutable top-level `var` (`thread.mutable-global`).
- Every global it reaches, in its body or through the functions, methods and
  function values it calls, must be one no other thread can change: a `val`
  of a scalar, a string, a function, or a `Shared`, `Mutex` or `Weak`
  handle, a `TVar` or a channel (or an optional one of those), a `val` or `var`
  delegated to a `TVar` (`var balance: int by TVar(100)`; replacing its
  delegate in a thread is `thread.mutable-global`), or a compile-time value. A class
  instance, an array, a map or a `var` is `thread.shared-global:<name>`:
  put the data in a resource class and use `Mutex` for changes or `Shared`
  for reading, as in the [worker example](#two-workers-ordered-results).
  The runtime's own globals are its
  business. A standard-library `val` marked `@threadShared` (abla/json's
  shared empty values, float text's tables) was reviewed as never changed
  once built, so threads share it; the annotation is accepted only in the
  standard library (`threadShared.library`) and only on a `val`
  (`threadShared.val`). A `task` runs on its starter's thread and is not
  checked.
- Its result can't be a borrowed view or an affine value.

A panic inside a thread also ends the whole process at once, with the
message on standard error and exit status 101; other threads don't keep
running, and `await` doesn't catch it.

```abla
import "abla/io"

fun main: int {
    println("starting")
    val worker = thread {
        val values = [1, 2, 3]
        values[7]            // panics on the worker thread
    }
    await worker
}
// output:
// starting
// exit: 101
```

The worker's reason, `panic: index 7 out of bounds for array of size 3`,
goes to standard error, the same for a task and under `ablac run`.

```abla error
fun main {
    var hits = 0
    val worker = thread { hits += 1 }
    await worker
}
// error: thread.capture-mutation
```

To share a mutable counter, define a resource class for it and wrap an instance in a `Mutex`
([ownership.md](ownership.md#sharing-cell-shared-weak-mutex)).

## Channels

A `Channel<T>` from `abla/channel` hands values to receivers oldest first.
Pass its capacity when creating it. Any number of threads can use the same
channel directly, without cloning it.

| Call | What it does |
|---|---|
| `send(value)` | waits for room, then queues `value`; `false` once the channel is closed |
| `trySend(value)` | queues `value` if there is room now; `false` if not |
| `receive()` | waits for the oldest value; `null` once the channel is closed and empty |
| `tryReceive()` | the oldest value if there is one now, else `null` |
| `close()` | refuses further sends; what is queued can still be received |
| `cancel()` | refuses further sends and drops what is queued, so every waiting thread returns |

Choose a capacity of at least 1. `Channel<int>(0)` panics. A send or receive
that no other thread could ever complete also panics. A failed `trySend`
can mean full or closed, and `tryReceive()` can return `null` for either
an empty or a finished channel.

Both threads keep what is sent, so a channel carries only values no thread
can change: numbers, `bool`, `string`, enums, a `TVar` or another channel,
and classes whose fields are all `val`s of such types. An array, a map, a
function, a resource or an optional value is `channel.element:<type>`.

A transaction can't use a channel, because an abandoned attempt couldn't
take back what it sent (`stm.effect:thread`), and neither can code that runs
at compile time.

### Closing a results queue

The last sender closes the queue. Then `receive()` returns the remaining
values followed by `null`. The collector can stop without knowing how many
results to expect.

If the collector waits for that `null` before closing the queue itself,
it waits for its own next step. Joining the workers before draining the
queue can also deadlock when a worker is blocked on a full queue.

Here each worker subtracts one from a shared count after its last send.
Only the one that sees zero closes the queue, outside the transaction.

```abla
import "abla/io"
import "abla/channel"

fun main {
    val jobs = Channel<int>(4)
    val results = Channel<int>(4)
    val left = TVar(2)
    val workers: array<Thread<void>> = []
    for (i in 0 until 2) {
        workers.append(thread {
            while (true) {
                val job = jobs.receive() ?? break
                results.send(job * job)
            }
            val last = atomic {
                left.setValue(left.getValue() - 1)
                left.getValue() == 0
            }
            if (last) results.close()
        })
    }
    val sender = thread {
        for (n in 1 until 11) jobs.send(n)
        jobs.close()
    }
    var sum = 0
    while (true) {
        val n = results.receive() ?? break
        sum += n
    }
    await sender
    for (worker in move(workers)) { await worker }
    println("$sum")
}
// output:
// 385
```

### Serving more than one source

Give progress updates and commands one inbox so the main loop can sleep
until either arrives. Each sender posts a final message. Only the receiver
closes this inbox, after it has seen both final messages.

```abla
import "abla/io"
import "abla/channel"

class Event(val progress: bool, val value: int, val finished: bool)

fun main {
    val inbox = Channel<Event>(2)
    val stream = thread {
        for (i in 1 until 21) inbox.send(Event(true, i, false))
        inbox.send(Event(true, 0, true))
    }
    val commands = thread {
        for (i in 1 until 11) inbox.send(Event(false, i, false))
        inbox.send(Event(false, 0, true))
    }
    var progress = 0
    var work = 0
    var done = 0
    while (done != 2) {
        val msg = inbox.receive() ?? break
        if (msg.finished) done += 1
        else if (msg.progress) progress += msg.value
        else work += msg.value
    }
    await stream
    await commands
    inbox.close()
    println("progress $progress work $work")
}
// output:
// progress 210 work 55
```

### Cancelling a stream

`cancel()` immediately discards queued values for **every** receiver.
On failure, cancel the input to wake blocked producers and close the output
normally if earlier results still matter.

To give up at a deadline, let a timer cancel the channel. It looks at a
`TVar` between short sleeps, so finished work doesn't wait for it:

```abla
import "abla/io"
import "abla/channel"
import "abla/process/time"

fun main {
    val answers = Channel<int>(1)
    val finished = TVar(false)
    val timer = thread {
        val end = monotonicMilliseconds() + 20
        while (!atomic { finished.getValue() }) {
            if (monotonicMilliseconds() >= end) {
                answers.cancel()
                break
            }
            sleep(1)
        }
    }
    val answer = answers.receive()
    atomic { finished.setValue(true) }
    await timer
    println(if (answer == null) "too late" else "$answer")
}
// output:
// too late
```

### Ctrl-C while waiting for input

On Linux, keep the reader and signal watch on the main thread. A Ctrl-C
wakes [the watched read](stdlib/system.md#interruptible-standard-input).
The worker finishes the lines already accepted. A watch cannot wake a
blocked `send`, so the worker must keep draining the queue.

```abla build
import "abla/channel"
import "abla/io"
import "abla/io/lines"
import "abla/io/lines/signal"
import "abla/process/signal"
import "abla/result"

fun main: int {
    val watch = watchSignals([signalInterrupt])
    if (!watch.started) return 1
    defer { watch.close() }
    val lines = Channel<string>(4)
    val worker = thread {
        while (true) {
            val line = lines.receive() ?? break
            println(line)
        }
    }
    val input = stdinLines()
    var status = 0
    while (true) {
        val next = input.readLineWatching(watch, 65536)
        if (next is Err) {
            if (next.error.code == "io.signal") status = 130
            else {
                eprintln(next.error.message)
                status = 1
            }
            break
        }
        val line = next.value ?? break
        lines.send(line)
    }
    lines.close()
    await worker
    status
}
```

## Cooperative cancellation

A worker decides when to stop. Use a shared flag to ask it to finish,
then `await` it. The flag must wake workers waiting for work, too. In
a [transaction](language.md#transactions), read the flag **before**
`retry` so that changing it wakes the waiting transaction.

Here two workers share one slot for positive job numbers. Zero means
the slot is empty. The parent starts one job, waits for a worker to
take it, then asks both workers to stop. Whoever took the job finishes
it before checking the flag again.

```abla
import "abla/io"

var job: int by TVar(0)
var cancelled: bool by TVar(false)

fun takeJob(): int = atomic {
    if (cancelled) 0 else {
        if (job == 0) retry
        val taken = job
        job = 0
        taken
    }
}

fun worker(): int {
    var total = 0
    while (true) {
        val n = takeJob()
        if (n == 0) break
        total += n * n
    }
    total
}

fun main {
    val first = thread { worker() }
    val second = thread { worker() }
    atomic { job = 7 }
    atomic {
        if (job != 0) retry
        cancelled = true
    }
    println("total ${await first + await second}")
}
// output:
// total 49
```

Cancellation takes effect at the next check. A long computation can
check the flag between chunks. Setting it cannot interrupt a blocking
system call. If a producer can block on a full slot, it should read
the same flag before retrying.

### Give a task a deadline

Awaiting two tasks in sequence runs them one at a time. To run a timer
alongside the work, start a thread. Here the timer sets a flag after
50 milliseconds and the task checks it between short steps. If the task
finishes early, it sets the same flag so the timer can finish too.

```abla
import "abla/io"
import "abla/process/time"

var stop: bool by TVar(false)

fun main {
    val timer = thread {
        val deadline = monotonicMilliseconds() + 50
        while (!atomic { stop } && monotonicMilliseconds() < deadline) {
            sleep(5)
        }
        atomic { stop = true }
    }
    val job = task {
        var ticks = 0
        while (ticks < 100 && !atomic { stop }) {
            sleep(5)
            ticks += 1
        }
        atomic { stop = true }
        ticks
    }
    val completed = await job
    await timer
    println("stopped: ${atomic { stop }}")
}
// output:
// stopped: true
```

The number of completed steps depends on scheduling. The deadline asks
the job to stop at its next check. Give any blocking operations their
own timeouts. Leaving the scope also waits for a live thread, so simply
returning after a timer fires can still leave the caller waiting.

### Waiting with a deadline

A clock read inside a transaction cannot wake `retry`. Give the timer a
flag to change and read it alongside the
[queue](language.md#transactions). Here no item arrives, so the timer
wakes the waiting reader. If the timer fires first, the reader sees the
flag on its first attempt.

```abla
import "abla/io"
import "abla/process/time"

var item: int by TVar(0)
var expired: bool by TVar(false)

fun main {
    val timer = thread {
        sleep(40)
        atomic { expired = true }
    }
    val result = atomic {
        if (item == 0 && !expired) retry
        item
    }
    println("got $result")
    await timer
}
// output:
// got 0
```

Zero marks an empty slot. If an item arrives early, the reader can take
its value immediately, but the final `await` still waits for the timer.
Use the stop flag above when the timer should finish early too.

## Two workers, ordered results

Save these two files in the same directory as the program,
including the final newline in each. Save the program as `jobs.ab` and run
`ablac run jobs.ab` from that directory.

```text file=tea.txt
tea
```

```text file=coffee.txt
coffee
milk
```

A thread can read an immutable global string. Even a read-only **local**
string, integer or array cannot be captured directly. Put the filenames
in a resource class and use `Shared` for read access. Give each worker a
handle by cloning before the first `thread` moves the original.

```abla
import "abla/fs"
import "abla/io"

resource class Files(val names: array<string>)
resource class Cursor(var next: int)
class Count(val index: int, val text: string)

fun work(files: Shared<Files>, jobs: Mutex<Cursor>): array<Count> {
    val results: array<Count> = []
    while (true) {
        val i = jobs.with { var cursor -> cursor.next += 1; cursor.next - 1 }
        if (i >= files.get().names.size) break
        val name = files.get().names[i]
        val read = path(name).readTextResult()
        if (!read.succeeded) {
            results.append(Count(i, "$name: error ${read.errorCode}"))
            continue
        }
        var lines = 0
        for (byte in read.text) if (byte == 10) lines += 1
        results.append(Count(i, "$name: lines=$lines bytes=${read.text.size}"))
    }
    results
}

fun main {
    val files = Shared(Files(["tea.txt", "coffee.txt", "tea.txt"]))
    val jobs = Mutex(Cursor(0))
    val otherFiles = files.clone()
    val otherJobs = jobs.clone()
    val first = thread { work(files, jobs) }
    val second = thread { work(otherFiles, otherJobs) }
    val left = await first
    val right = await second
    val output = filledArray(left.size + right.size, "")
    for (batch in [left, right]) {
        for (item in batch) output[item.index] = item.text
    }
    for (line in output) println(line)
}
// output:
// tea.txt: lines=1 bytes=4
// coffee.txt: lines=2 bytes=12
// tea.txt: lines=1 bytes=4
```

The lock protects only the next index. Each worker reads its file after
`with` returns, so a slow read leaves the other worker free to take a job.
The parent starts both workers before awaiting either one. It prints by
index so even repeated filenames stay in input order. The counts are LF
bytes and total bytes, as in `wc -lc`.

## At compile time

`defer`, generators, tasks and `await` work at compile time, under `#`,
exactly as at run time: a generator is as lazy there, running the same state
machine. A generator, task or thread can't be the result of a `#`
expression ([compile-time.md](compile-time.md#expression)).

## Diagnostics

| Code | Meaning |
|---|---|
| `defer.result` | the `defer` body produces a value |
| `defer.control` | `return`, `break` or `continue` inside a `defer` body |
| `generator.empty` | a generator body with no `yield` |
| `generator.result` | a generator body whose last expression has a value |
| `generator.yield-position` | a `yield` inside an expression or a `region` |
| `generator.body`, `task.body`, `thread.body` | `generator`, `task` or `thread` without a `{ ... }` body |
| `yield.outside-generator` | `yield` outside a `generator { }` |
| `yield.type` | yields of different types in one generator |
| `yield.value` | a `yield` without a value |
| `yield.affine` | yielding an affine value or a borrowed view |
| `await.type` | `await` on something that isn't a `Task` or `Thread` |
| `ownership.await-borrow` | `await` on a borrowed task, such as a loop element |
| `task.affine-result`, `thread.affine-result` | a task or thread whose result is affine or borrowed |
| `await.operation` | `await` without an operand |
| `thread.capture-type` | a local capture must be a `Shared`, `Mutex` or `Weak` handle, a `TVar` or a `Channel` |
| `channel.element:<type>` | a channel of a type whose values could change after they are sent |
| `thread.capture-mutation` | a thread body assigns to a captured variable |
| `thread.mutable-global` | a thread body names a mutable top-level `var` |
| `thread.shared-global:<name>@<offset>` | a thread reaches a global another thread may change or alias |
| `threadShared.library:<name>`, `threadShared.val:<name>` | `@threadShared` outside the standard library, or not on a `val` |
