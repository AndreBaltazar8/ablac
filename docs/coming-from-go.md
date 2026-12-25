# Coming from Go

A `thread` starts immediately. Keep its handle to collect the result with
`await`. Leaving the scope also joins any remaining threads. A `task` waits
until you await it. See [Threads](concurrency.md#threads).

## Channels and a bounded pool

In Abla `slot <- 42` compares `slot` with negative 42. A delegated TVar
uses `slot = 42` inside `atomic`. For a small bounded queue, check the
capacity and update the array in one transaction. `retry` waits for a
change to a TVar the transaction read. Closing lets workers drain the
remaining jobs. This recipe copies the queue on each update, so keep it
short.

```abla
import "abla/io"

var jobs: array<int> by TVar([])
var closed: bool by TVar(false)
resource class Settings(val factor: int)

fun take(): int? = atomic {
    if (jobs.size == 0) {
        if (!closed) retry
        null
    } else {
        val copy = jobs.mapped { x -> x }
        val value = copy.takeAt(0)
        jobs = copy
        value
    }
}

fun main {
    val settings = Shared(Settings(2))
    val workers: array<Thread<int>> = []
    for (i in 0 until 2) {
        val config = settings.clone()
        workers.append(thread {
            var total = 0
            while (true) {
                val job = take() ?? break
                total += job * config.get().factor
            }
            total
        })
    }
    for (n in 1 until 11) {
        atomic {
            if (jobs.size == 4) retry
            val copy = jobs.mapped { x -> x }
            copy.append(n)
            jobs = copy
            true
        }
    }
    atomic { closed = true }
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

## Cancellation, timeouts and select

A stop flag is cooperative. In a pipeline, check it **inside** both the
send and receive transactions before they can retry, so cancellation wakes
blocked workers on either side. Check it between CPU-bound steps too.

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

resource class Target(val port: int)
resource class Peer(val socket: TcpConnection)

fun main: int {
    val server = tcpListenAddress(ipv4Loopback(0))
    if (server.descriptor < 0) return 1
    val target = Shared(Target(server.localPort()))
    val client = thread {
        val conn = tcpConnect(ipv4Loopback(target.get().port), 5000)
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
