# Cleanup, generators, tasks and threads

Use a **task** for work you want to run later on the current thread. Start a
**thread** when work must proceed while the caller does something else.
`await` gets the result of either.

- [Which tool for what](#which-tool-for-what)
- [Tasks](#tasks) and [threads](#threads)
- [Sharing data](#sharing-data) and [two workers, ordered results](#two-workers-ordered-results)
- [Channels](#channels), [closing a results queue](#closing-a-results-queue) and
  [serving more than one source](#serving-more-than-one-source)
- [Cooperative cancellation](#cooperative-cancellation), [deadlines](#give-a-task-a-deadline)
  and [Ctrl-C](#ctrl-c-while-waiting-for-input)
- [`defer`](#defer) and [generators](#generators)
- [At compile time](#at-compile-time) and [diagnostics](#diagnostics)

Tasks and threads need a hosted target such as Linux, macOS or Windows.
See [WebAssembly threads](wasm-threads.md) for the threaded Wasm target.
Generators and `defer` work everywhere.

## Which tool for what

| You want to | Use |
|---|---|
| do work at the same time as the caller, or while it waits | a [thread](#threads) |
| prepare work now and run it later on the same thread | a [task](#tasks) |
| hand jobs, results or events from one thread to another | a [`Channel`](#channels) |
| let several threads change one list, map or object | a resource class in a [`Mutex`](#a-counter-with-a-mutex) |
| let several threads read one object that stays the same | a resource class in a [`Shared`](ownership.md#sharing-cell-shared-weak-mutex) |
| share a counter, a flag or a few small values that change together | a [`TVar`](language.md#transactions) changed inside `atomic` |

Two tasks never run at the same time. To use more processors, or to go on
while a file or a server is slow, you need threads.

With a `Mutex`, take what you need and do slow work after `with` returns,
because the other threads wait for the lock. An `atomic` block can run more
than once, so it can't print, touch files or the network, or send on a
channel. Use `retry` in it to wait until a value changes.

## Tasks

`task { ... }` creates a cooperative coroutine of type `Task<T>`. Its body
starts when you await it. Here the first two tasks run in order.

```abla
import "abla/io"

fun main {
    val first = task { "alpha".size }
    val second = task { "be".size }
    val total = await first + await second
    println("total $total")
    val outer = task {
        val inner = task { 6 }
        await inner * 10
    }
    println("${await outer}")
}
// output:
// total 7
// 60
```

`await` binds tightly and returns the body's result. A task awaiting
another task cooperates without blocking the OS thread.

A discarded task never starts. The compiler warns by default for a task
dropped as a statement, even at the end of a `void` body, or an unused
`val job = task { … }` or `val job = makeTask()`. To discard one deliberately,
bind it to `val _ignored`.

## Threads

`thread { ... }` starts an operating-system thread immediately. You can do
other work before joining it with `await`. A block that keeps the handle
waits at its end for a thread you didn't await. So does one that keeps it in
an array.

```abla
import "abla/io"

fun main {
    val worker = thread { 6 * 7 }
    println("started")
    println("answer ${await worker}")
}
// output:
// started
// answer 42
```

A `Task<T>` or `Thread<T>` handle is affine. You cannot copy it or await it twice.
Save the result if you need it twice. For an array of handles use
`for (job in move(jobs)) total += await job`, since you can't await a
[borrowed element](ownership.md#collections-of-resources). Neither kind
of work can return a borrowed view or an affine value. If an await never
returns, see [My program never finishes](debugging.md#my-program-never-finishes).

### A thread whose handle you don't keep

Nothing waits for a thread written as a statement of its own, `thread { ... }`.
It runs on after the block that started it. When `main` returns, the program
ends and stops the thread where it is. If its work must finish, have it say so
on a [channel](#channels):

```abla
import "abla/channel"
import "abla/io"

fun save(done: Channel<string>) {
    val out = done
    thread { out.send("saved") }
}

fun main {
    val done = Channel<string>(1)
    save(done)
    println(done.receive() ?? "nothing")
}
// output:
// saved
```

With `val worker = thread { ... }` instead, `save` would return only once the
thread has ended. `val _ignored = thread { ... }` waits too.

In 0.2.117 each thread without a handle leaves about 12 KB of memory and its
stack's address space behind when it ends. Don't start one for every request
of a server.

### C calls and garbage collection

A garbage collection stops every thread of the program for a moment. A thread
that is inside a C function counts as stopped, so the others can collect
while it waits there or computes. This holds for every `extern:"c"` function
and every call through a C function's address, with no annotation. When the
call returns during a collection, the thread waits for the collection to end.

- **Callbacks.** An Abla function that C calls back, by address or by an
  exported name, runs like any other Abla code: it may allocate and collect.
  Entering it has a small cost, and none when it and what it calls
  only compute with numbers, `bool`s and raw memory.
- **Addresses.** The memory an argument points into is kept until the call
  returns. An address stored in a C structure is good until the function that
  took it (`nativeStringDataAddress`, `nativeCStringAddress`) returns, or in
  a loop until the same line takes the next one. So fill the structure and
  call C in one function. For anything C keeps longer, copy the bytes into a
  `nativeByteBuffer`, which is never collected, and close it when C is done.
- **Regions.** While a `region { }` is open on a thread, nothing in the
  program collects, also during that thread's C calls. Make long C calls
  outside regions.
- **Jumps.** C must not `longjmp` past an Abla callback in a program with
  threads: another thread's collection may still read the skipped frames. It
  also skips the callback's cleanup.
- **Exits.** C may end a thread that Abla started, with `pthread_exit` or
  `pthread_cancel`, while that thread is in a C call. What the thread held is
  let go and collections go on, but its cleanup does not run: an open file
  stays open, a mutex stays locked, and awaiting it gives no usable result.
  Not supported: asynchronous cancellation (`PTHREAD_CANCEL_ASYNCHRONOUS`),
  ending the main thread, ending a thread that C started while it is in an
  exported function (except on Android), a program that links its C library
  statically, and iOS and Windows.

Each call costs about 7 ns more in a program that has started a thread, and
less than 1 ns in one that has not.

### Getting an error back from a worker

Leaving the scope waits for a worker, but it does not check the worker's
return value. For a failure you can handle, return a
[`Result`](stdlib/result.md) and check it in the caller.
An unused local of type `Thread<Result<T>>` gets
[`W_DISCARDED_RESULT`](diagnostics.md). Start its name with `_` only if
you mean to ignore failures.

```abla
import "abla/io"
import "abla/result"

fun cost(quantity: int): Result<int> {
    if (quantity < 1) return failed<int>("qty.range", "quantity must be positive")
    Ok(quantity * 25)
}

fun main {
    val worker = thread { cost(0) }
    val result = await worker
    when (result) {
        is Ok -> println("cents ${result.value}")
        is Err -> println(result.error.message)
    }
}
// output:
// quantity must be positive
```

For several requests, start all the threads before awaiting any of them.
Each thread can build its own [HTTP client](networking.md#what-went-wrong-during-a-request).
Give it a `deadlineMilliseconds` for the whole exchange. A timeout on
each read alone can let a slow response keep the worker busy.

## Sharing data

A thread **captures** a local when it uses a name from the enclosing
function. It can't assign to a captured variable. What it may capture:

- A `val` or a loop variable holding a number, `bool`, `string` or enum.
  The thread gets its own copy. A `var` or a parameter can still be
  assigned to, so copy it into a `val` first.
- `Shared<T>`, `Mutex<T>` and `Weak<T>` handles move into the thread.
  Clone a handle first if the caller still needs it.
- A [channel](#channels) or [TVar](language.md#transactions) can be used
  directly by several threads. Change a TVar only inside a transaction.

A thread can read an immutable global string, but cannot use an ordinary
global `var`, even indirectly. See [global access](#global-access) for the
rules on variables delegated to a TVar.

```abla
import "abla/io"

fun main {
    val greeting = "hello"
    val jobs: array<Thread<string>> = []
    for (i in 1 until 4) jobs.append(thread { "$greeting $i" })
    for (job in move(jobs)) println(await job)
}
// output:
// hello 1
// hello 2
// hello 3
```

For a simple shared count, use `val hits = TVar(0)`. Increment it with
`atomic { hits.setValue(hits.getValue() + 1) }` and read it with
`atomic { hits.getValue() }`. Keep the read and increment in the same
transaction so two workers cannot lose an update.

### A counter with a Mutex

```abla error
fun main {
    var hits = 0
    val worker = thread { hits += 1 }
    await worker
}
// error: thread.capture-mutation
```

Put the counter in a resource class. A [Mutex](ownership.md#sharing-cell-shared-weak-mutex)
gives one caller at a time access to it inside `with`. Cloning the handle
shares the same counter.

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
    val finalCount = state.with { var c -> c.value }
    println("final value $finalCount")
}
// output:
// results add up to 30
// final value 20
```

One caller sees 10 and the other 20, in either order. The sum is always 30.

Lists and objects inside a Mutex have [one name](ownership.md#one-name-for-what-a-mutex-or-shared-owns):
the compiler refuses a program that keeps another one outside, where it could
be changed without the lock.

A callback can return a value that is new or that it took out, so a worker
gets its next job in one call and runs it after the lock is released:

```abla
import "abla/io"

class Job(var cost: int)
resource class Queue(val jobs: array<Job>)

fun work(queue: Mutex<Queue>): int {
    var total = 0
    while (true) {
        val job = queue.with { var q -> if (q.jobs.size == 0) null else q.jobs.takeAt(0) }
        if (job == null) return total
        total += job.cost
    }
    total
}

fun main {
    val queue = Mutex(Queue([Job(3), Job(4), Job(5)]))
    val other = queue.clone()
    val worker = thread { work(other) }
    val mine = work(queue)
    println(mine + await worker)
}
// output:
// 12
```

`q.jobs[0]` in place of `takeAt(0)` is refused: the job would still be in the
queue.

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

Here `Shared` gives both workers read access to the filenames. Each worker
gets its own handle. A Mutex protects the next index.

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

Read the file **after** releasing the lock so the other worker can take a
job. Starting both before awaiting either lets them overlap. Printing by
index keeps input order even for repeated filenames. The counts are LF
bytes and total bytes, as in `wc -lc`.

## Channels

A `Channel<T>` from `abla/channel` delivers values oldest first. Its capacity
must be at least 1. This sender closes the channel after its last message.

```abla
import "abla/io"
import "abla/channel"

fun main {
    val jobs = Channel<string>(1)
    val sender = thread {
        jobs.send("tea")
        jobs.send("coffee")
        jobs.close()
    }
    while (true) {
        val job = jobs.receive() ?? break
        println(job)
    }
    await sender
}
// output:
// tea
// coffee
```

Any number of threads can send and receive.

| Call | What it does |
|---|---|
| `send(value)` | waits for room, then queues `value`; `false` once the channel is closed |
| `trySend(value)` | queues `value` if there is room now; `false` if full or closed |
| `receive()` | waits for the oldest value; `null` once the channel is closed and empty |
| `tryReceive()` | the oldest value if there is one now, `null` both when empty and when finished |
| `close()` | refuses further sends; what is queued can still be received |
| `cancel()` | refuses further sends and drops what is queued, so every waiting thread returns |

`Channel<int>(0)` panics. So does a send or receive that no other thread
could ever complete. On Linux that includes a program whose threads all wait
for each other, in a send, a receive or an `await` of a thread: it stops with
`receive can never finish: …` instead of hanging. The usual cause is a channel
nobody closed. The check needs every thread to be waiting in one of those
three ways, so a thread that sleeps, reads input or waits for a `Mutex`
keeps the program going, and so does a thread started by C code.

Both threads keep what is sent, so a channel carries only values no thread
can change: numbers, `bool`, `string`, enums, a `TVar` or another channel,
and classes whose fields are all `val`s of such types. An array, a map, a
function, a resource or an optional value is `channel.element:<type>`.

A transaction can't use a channel, because an abandoned attempt couldn't
take back what it sent (`stm.effect:thread`), and neither can code that runs
at compile time.

### Wake a worker after a commit

A shop can save an order and mark its day's total stale in the same
database transaction. After commit, call `trySend` on a one-slot channel.
Each wake tells the worker to rebuild **all** stale totals. If the slot
is full, the pending wake covers that order too. This works only if the
channel stays open until all producers finish and each rebuild checks
the saved state. For one message per order, use `send` instead.

Wake once at startup too. A process can stop between commit and send.
Open the worker's database connection on its own thread. Update the
totals and clear the stale marks in one transaction so a concurrent sale
can't lose its mark. Leave a failed update marked for retry.

Here the two amounts stand for orders already saved when the worker starts.

```abla run
import "abla/channel"
import "abla/io"

fun main {
    val wake = Channel<int>(1)
    wake.send(1)
    val queued = wake.trySend(1)
    println("$queued")
    val worker = thread {
        while (true) {
            val signal = wake.receive() ?? break
            if (signal == 1) {
                var total = 0
                for (amount in [125, 250]) total += amount
                println("$total cents")
            }
        }
    }
    wake.close()
    await worker
}
// output:
// false
// 375 cents
```

### Two receivers waiting for each other

Here each worker waits for the other to send first. The main thread waits
for the left worker. Neither worker reaches its send.

```abla build
import "abla/channel"

fun main: int {
    val a = Channel<int>(1)
    val b = Channel<int>(1)
    val left = thread { val n = b.receive() ?? 0; a.send(n); n }
    val right = thread { val n = a.receive() ?? 0; b.send(n); n }
    val x = await left
    x + await right
}
```

On Linux the program stops with `receive can never finish: …`. To see where
each thread waits, save it as `cycle.ab`, build with
`ablac build cycle.ab --fast -o cycle` and start `gdb ./cycle`:

```text
(gdb) catch syscall exit_group
(gdb) run
(gdb) thread apply all bt
```

The first `cycle.ab` line in each stack shows two `receive` calls on
different queues, and `main` in its `await`. On macOS the program hangs:
press Ctrl-C in lldb and use `bt all`.
Send an initial value into `a` before starting the workers to let the right
worker go first. See [debugging a wait](debugging.md#my-program-never-finishes).

### Closing a results queue

The last sender closes the queue. The collector can read until `null`
without knowing how many results to expect.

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

## Cooperative cancellation

Choose a way to wake the waiting operation. A shared flag works between
steps of a computation. Setting it cannot interrupt a blocking system call.
Give blocking operations their own timeouts.

### Cancelling a stream

`cancel()` immediately discards queued values for **every** receiver.
On failure, cancel the input to wake blocked producers and close the output
normally if earlier results still matter. If you stop reading results early,
cancel the results channel too before awaiting workers. Otherwise a worker
can be stuck sending to a full channel that nobody reads.

For a deadline on the whole stream, let a timer cancel the channel.
Here the timer checks a `TVar` between short sleeps so it can exit early.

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

### Stopping a periodic worker

A timer can be asleep or blocked sending to a full channel when the
reader stops. Here the reader cancels after three ticks. A blocked send
wakes up and returns `false`. A sleeping worker finishes its sleep before
it sees the cancellation at the next send.

```abla
import "abla/io"
import "abla/channel"
import "abla/process/time"

fun main {
    val ticks = Channel<int>(1)
    val timer = thread {
        var tick = 0
        while (true) {
            sleep(10)
            tick += 1
            if (!ticks.send(tick)) break
        }
    }
    for (i in 0 until 3) {
        val tick = ticks.receive() ?? break
        println("tick $tick")
    }
    ticks.cancel()
    await timer
    println("stopped")
}
// output:
// tick 1
// tick 2
// tick 3
// stopped
```

### Give a task a deadline

The timer thread sets a flag after 50 milliseconds. The task checks it
between steps and sets it on completion so the timer can finish early too.
Simply returning would still join the timer.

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

The number of completed steps depends on scheduling.

### Ctrl-C while waiting for input

On Linux, keep the reader and signal watch on the main thread. A Ctrl-C
wakes [the watched read](stdlib/system.md#interruptible-standard-input).
The worker finishes the lines already accepted. A watch cannot wake a
blocked `send`, so the worker must keep draining the queue.

For a directory scan, put the producer and the result printer on separate
threads. Keep the main thread free to call `watch.received(1)` while
workers are active. On Ctrl-C set a shared stop flag in a TVar and close
the jobs channel to wake a blocked sender. Have the producer stop when
`send` returns `false` and workers check the flag between
[file chunks](stdlib/system.md#hash-a-file-in-chunks). A read in progress
can still block. Keep draining results until the workers finish, join all
threads and return 130. Count processed files on the printer thread and
send progress to stderr so stdout stays usable as data.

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

### Stopping workers in a transaction

Read the stop flag **before** `retry` inside a
[transaction](language.md#transactions). Changing the flag then wakes the
transaction. Producers waiting for a full slot to clear need the same check.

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

### Waiting with a deadline

A clock read inside a transaction cannot wake `retry`. Give the timer a
flag to change and read it alongside the
[slot](language.md#transactions) in the same transaction. Here no item arrives, so the timer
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

## `defer`

`defer { ... }` registers cleanup when execution reaches it. On fallthrough,
`return`, `break` or `continue`, the block runs its cleanups last registered
first, before dropping its resources. In a loop this happens every iteration.
A panic skips pending cleanups.

```abla
import "abla/io"

fun process(items: array<string>) {
    defer { println("closed") }
    for (item in items) {
        defer { println("done $item") }
        if (item == "skip") continue
        if (item == "stop") return
        println("handle $item")
    }
    defer { println("finished") }
}

fun main {
    process(["a", "skip"])
    process(["stop"])
}
// output:
// handle a
// done a
// done skip
// finished
// closed
// done stop
// closed
```

The final registration is skipped on the early return. A cleanup block must
produce `void`. A final assignment counts as a statement. A cleanup cannot
`return`, `break` or `continue` out of itself.

## Generators

A `Generator<T>` yields values of type `T` on demand. Iterate it once. Creating it
runs nothing. Each step of a `for` loop resumes the body with its locals
intact until the next `yield` or the end. Generators may iterate other
generators.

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

The consumer can stop even an infinite sequence.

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

Finishing the body, leaving the loop by `break` or `return`, or dropping
an unfinished or unused generator closes it. Pending cleanups run and
owned values drop in reverse order. Affine captures move in at creation.
The generator also owns the affine locals alive at each `yield`.

- Every generator needs a `yield`. All yields must have the same type.
  Borrowed views and affine values cannot be yielded.
- `yield k * 10` yields the whole expression. The `yield` itself has no value.
  Use it as a statement in a generator block, a statement `if` or `when`
  branch, or a loop. A `region` cannot span a yield because the consumer's
  allocations would land in that region and be freed with it.

## Panics

A panic in a task or thread ends the whole process with status 101.
`await` cannot catch it.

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

The program prints `panic: index 7 out of bounds for array of size 3`
to standard error. The same happens in a task and under `ablac run`.

## Global access

A thread's global access rules apply through functions, methods and function
values it calls. A task stays on its starter's thread and has no such check.

- Allowed globals include compile-time values and a `val` holding a scalar,
  string, function, `Shared`, `Mutex` or `Weak` handle, TVar, channel or
  optional form of these.
- A `val` or `var` delegated to a TVar works too, as in
  `var balance: int by TVar(100)`. A thread cannot replace the delegate.
- For an ordinary class, array or map use a resource class with `Shared` for
  reads or `Mutex` for changes.
- Runtime globals are internal. Only a standard library `val` can carry
  `@threadShared`, after review that it never changes once built. Examples
  include shared empty JSON values and float formatting tables.

## At compile time

Under `#`, `defer`, generators, tasks and `await` work as at run time.
A [compile-time expression](compile-time.md#expression) can't return a generator,
task or thread.

The compiler builds the same resumable generator state machine
(`src/generator.ab`) for native code, `ablac run`, WebAssembly and compile
time. Locals live across a yield stay in the generator. A loop without
a yield keeps its locals on the stack.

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
| `thread.capture-type` | a local capture must be a `val` holding a number, `bool`, `string` or enum, a `Shared`, `Mutex` or `Weak` handle, a `TVar` or a `Channel` |
| `channel.element:<type>` | a channel of a type whose values could change after they are sent |
| `thread.capture-mutation` | a thread body assigns to a captured variable |
| `thread.mutable-global` | a thread body names a mutable top-level `var` |
| `thread.shared-global:<name>@<offset>` | a thread reaches a global another thread may change or alias |
| `threadShared.library:<name>`, `threadShared.val:<name>` | `@threadShared` outside the standard library, or not on a `val` |
