# Coming from Go

A `thread` starts immediately. Keep its handle to collect the result with
`await`. The block that keeps the handle waits for the thread at its end.
`thread { ... }` without a handle runs on like a goroutine, and like one it
stops when `main` returns. A `task` waits until you await it. See
[Threads](concurrency.md#threads).

## Channels and a bounded pool

Import `abla/channel` for `Channel<T>`, like a buffered channel in Go. Use
`jobs.send(42)` for `jobs <- 42` and `jobs.receive()` for `<-jobs`. (In Abla
`slot <- 42` compares `slot` with negative 42.) The capacity is at least 1.
`send` waits for space and returns `false` if the channel closes.
`receive` returns `null` once the channel is closed and empty, so
`receive() ?? break` does what `range` does. See
[Channels](concurrency.md#channels) for what a channel can carry.

```abla
import "abla/io"
import "abla/channel"

fun main {
    val factor = 2
    val jobs = Channel<int>(4)
    val workers: array<Thread<int>> = []
    for (i in 0 until 2) {
        workers.append(thread {
            var total = 0
            while (true) {
                val job = jobs.receive() ?? break
                total += job * factor
            }
            total
        })
    }
    for (n in 1 until 11) jobs.send(n)
    jobs.close()
    var sum = 0
    for (worker in move(workers)) sum += await worker
    println("$sum")
}
// output:
// 110
```

One immutable settings object suffices. Clone its handle **before**
starting each worker because capture moves the handle. Awaiting consumes
a thread, so move the array into the loop or take one handle out with
`workers.takeAt(0)`.

To sort an array of records by job ID, import [`abla/array/sort`](stdlib/arrays.md#sort-by-a-key)
and keep the copy from `rows.sortedByKey { r -> r.id }`.

## Cancellation, timeouts and select

To stop a pipeline, `cancel` its channels: every blocked `send` and
`receive` returns. Check a stop flag, a `TVar<bool>`, between CPU-bound steps.

On Linux, a producer blocked in `send` can't poll for Ctrl-C. Submit a
bounded batch with `trySend`, then give `received` up to two milliseconds
to wait for a signal. Keep polling while the workers finish. Here the
producer owns the queue, so no other thread can close it during submission.

```abla
import "abla/channel"
import "abla/process/signal"

fun main: int {
    val watch = watchSignals([signalInterrupt])
    if (!watch.started) return 1
    defer { watch.close() }
    val jobs = Channel<int>(2)
    val done = TVar(0)
    val worker = thread {
        var sum = 0
        while (true) {
            val job = jobs.receive() ?? break
            sum += job
            atomic { done.setValue(done.getValue() + 1) }
        }
        sum
    }
    var sent = 0
    var signal = 0
    while (atomic { done.getValue() } < 100) {
        val stop = sent + 8
        while (sent < 100 && sent < stop && jobs.trySend(sent)) sent += 1
        signal = watch.received(2)
        if (signal != 0) break
    }
    if (signal == 0) jobs.close() else jobs.cancel()
    val total = await worker
    if (signal != 0) return 128 + signal
    if (total == 4950) 0 else 1
}
```

`cancel` drops queued work. The worker still finishes its current job.
Always join it before returning.

For Go's `select` over several channels, try
[one inbox with tagged messages](concurrency.md#serving-more-than-one-source)
when you control the senders. Abla has no direct equivalent across independent
channels. With `TVar`s you can wait on several conditions.

`orElse` tries the next arm when the first retries. Unlike Go's `select`,
the first ready arm wins. Here a timer changes a TVar after 20 ms. The
first arm has no input, so the second completes the wait. The timer is
also joined. For a long deadline, let the timer check a stop flag between
short sleeps so successful work can finish early.

```abla
import "abla/io"
import "abla/process/time"

var ready: bool by TVar(false)
var stop: bool by TVar(false)

fun main {
    val timer = thread {
        sleep(20)
        atomic { stop = true }
    }
    val result = atomic {
        if (!ready) retry
        "ready"
    } orElse {
        if (!stop) retry
        "timeout"
    }
    await timer
    println(result)
}
// output:
// timeout
```

## Dial and drain

Pair `tcpListenAddress` with `tcpConnect`. This [TCP](networking.md)
example expects one connection. It stops accepting, closes the listener
and joins both ends. The connect, read and write timeouts are in
milliseconds. They do not interrupt a blocking `accept()`.

```abla
import "abla/net"
import "abla/io"

resource class Peer(val socket: TcpConnection)

fun main: int {
    val server = tcpListenAddress(ipv4Loopback(0))
    if (server.descriptor < 0) return 1
    val port = server.localPort()
    val client = thread {
        val conn = tcpConnect(ipv4Loopback(port), 5000)
        conn.descriptor >= 0 && conn.writeNetwork("x", 5000).succeeded()
    }
    val socket = server.accept()
    if (socket.descriptor < 0) return 2
    val peer = Shared(Peer(move(socket)))
    val handler = thread {
        val data = peer.get().socket.readWithTimeoutResult(1, 5000)
        data.hasData() && data.bytes == "x"
    }
    server.close()
    val sent = await client
    val received = await handler
    if (!sent || !received) return 3
    println("drained")
    0
}
// output:
// drained
```
