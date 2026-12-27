# Tasks and threads

`task { ... }` creates a cooperative coroutine; `await` drives it to completion
and obtains its result. It does not imply another processor is running it.
`thread { ... }` starts a concurrent job. On native targets it runs on an
operating-system thread. Awaiting it joins the thread and gives its result.

The example shares no mutable state. A thread may read a `val` around it that
holds a number, `bool`, `string` or enum. See [two workers sharing file jobs](../concurrency.md#two-workers-ordered-results)
for a complete example. To share state between threads, use
`Shared`, `Mutex` and `Weak` according to the ownership rules; an ordinary
mutable object cannot simply be captured and changed by several threads.
Printing after each `await` gives this program a deterministic output order.

For a queue of jobs, use a [Channel](../concurrency.md#channels).
Close it to let workers finish queued jobs, or
[cancel it](../concurrency.md#cooperative-cancellation) to discard them.
For workers waiting in a transaction, see
[stopping workers with a TVar](../concurrency.md#stopping-workers-in-a-transaction). See
[tasks and threads](../concurrency.md) for capture rules and synchronization
and [ownership](../ownership.md) for shared handles.

[Runnable source](../../tests/cases/tour/11-concurrency.ab):

```abla run source=../../tests/cases/tour/11-concurrency.ab
import "abla/io"

fun main {
    val cooperative = task { 20 + 22 }
    println("task ${await cooperative}")
    val worker = thread { 6 * 7 }
    println("thread ${await worker}")
}
// output:
// task 42
// thread 42
```

## Threads in a browser

In a `wasm32-wasi-threads` build, a dedicated worker runs guest main and
a shared-memory pool runs the children. The [Wasm threads guide](../wasm-threads.md)
builds and runs a real `Mutex` and `await` example.

Games controlling collection from a frame loop can
[mark and budget sweep work](../standard-library.md#scheduling-sweep-in-a-frame-loop)
on targets that support incremental sweeping. Threaded Wasm sweeps eagerly.

[Previous](10-modules.md) · [Tour](README.md) · [Next](12-targets.md)
