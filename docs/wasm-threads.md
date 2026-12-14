# WebAssembly threads

Use `wasm32-wasi-threads` when Abla threads need to work on the same state.
The generated launcher starts guest main in a dedicated worker and schedules
`thread { ... }` jobs on a pool of child workers. All instances use the same
shared WebAssembly memory, with a separate stack for each worker.

## Build a threaded program

Save this program as `app.ab`. The two threads use cloned handles to one
`Mutex`. Each call to `with` holds the lock while it updates the counter, so the
first update returns 1 and the second returns 2, regardless of which thread
gets the lock first. `await` joins the child and returns its result.

```abla
import "abla/io"

resource class Counter(var value: int)

fun increment(var counter: Counter): int {
    counter.value += 1
    counter.value
}

fun main {
    val counter = Mutex(Counter(0))
    val childCounter = counter.clone()
    val child = thread { childCounter.with(increment) }
    val parentResult = counter.with(increment)
    val childResult = await child
    println("Sum of results: ${parentResult + childResult}")
}
// output:
// Sum of results: 3
```

Save the following manifest as `abla.toml` in the same directory. The
filesystem capability lets the launcher generator write its output files.
The three memory settings below show their defaults and can be omitted.

```toml
compileCapabilities = ["filesystem.write"]
wasmSharedMemoryMaxBytes = 1073741824
wasmThreadStackSlots = 8
wasmThreadStackBytes = 1048576
```

Save this build helper as `generate.ab`. It stages the launcher and its
support files alongside the Wasm module.

```abla fragment
import "abla/compiler"
import "abla/wasm/threads/build"

#compilerGrant("filesystem.write")

val emitted = #wasmEmitThreadLauncher("build/threads")

fun main: int = if (emitted) 0 else 1
```

Run these commands from the directory containing the three files. The
threaded target requires Binaryen's `wasm-opt` version 132 or later.

```sh
mkdir -p build/threads
ablac build app.ab --target wasm32-wasi-threads -o build/threads/app.wasm
ablac build generate.ab --fast -o build/generate
./build/generate
```

## Load it in a browser

Serve `build/threads` from HTTPS or localhost. Set both headers so the page
can use shared memory, and serve `app.wasm` with the `application/wasm`
content type.

```http
Cross-Origin-Opener-Policy: same-origin
Cross-Origin-Embedder-Policy: require-corp
```

Save this as `build/threads/index.html` and open it through the server.
Keep all the generated `.mjs` files next to `app.wasm`.

```html
<!doctype html>
<meta charset="utf-8">
<title>Abla Wasm threads</title>
<pre id="output"></pre>
<script type="module">
import { runAblaThreads } from "./abla-threads.mjs";

const output = document.querySelector("#output");
const decoder = new TextDecoder();
try {
    const code = await runAblaThreads({
        moduleUrl: new URL("./app.wasm", import.meta.url),
        childCount: 1,
        memory: new WebAssembly.Memory({ initial: 256, maximum: 16384, shared: true }),
        write(_worker, _fd, bytes) {
            output.textContent += decoder.decode(bytes, { stream: true });
        },
    });
    output.textContent += decoder.decode();
    if (code !== 0) output.textContent += `Guest exited with status ${code}\n`;
} catch (error) {
    output.textContent += `${error.message}\n`;
}
</script>
```

The example displays `Sum of results: 3`. The loader resolves to guest main's
exit code, rejects on worker failure, and shuts down the cohort on exit.

Guest main and child workers can read realtime and monotonic clocks through
`abla/process/time`. The loader maps each worker's clock onto the same
high-resolution timeline using its time origin. Synchronous sleeps block
the calling guest worker and let the browser page continue handling events.

## Load it in Node.js

Use the same generated launcher. Node needs a module loader for local files
and a `worker_threads` adapter for the browser-style worker events used by
the launcher. Save this adapter and entry point as `build/threads/run.mjs`,
then run `node build/threads/run.mjs` from the project directory.

```js
import { readFile } from "node:fs/promises";
import { Worker, isMainThread, parentPort, workerData } from "node:worker_threads";
import { runAblaThreads } from "./abla-threads.mjs";

function createWorker(url) {
    const worker = new Worker(new URL(import.meta.url), {
        workerData: { entry: url.href },
    });
    const adapter = new EventTarget();
    worker.on("message", data => adapter.dispatchEvent(new MessageEvent("message", { data })));
    worker.on("messageerror", error => adapter.dispatchEvent(new MessageEvent("messageerror", { data: error })));
    worker.on("error", error => adapter.dispatchEvent(Object.assign(new Event("error"), { error })));
    worker.on("exit", code => adapter.dispatchEvent(Object.assign(new Event("exit"), { code })));
    adapter.postMessage = (...args) => worker.postMessage(...args);
    adapter.terminate = () => worker.terminate();
    return adapter;
}

if (isMainThread) {
    process.exitCode = await runAblaThreads({
        moduleUrl: new URL("./app.wasm", import.meta.url),
        childCount: 1,
        memory: new WebAssembly.Memory({ initial: 256, maximum: 16384, shared: true }),
        createWorker,
        loadModule: async url => WebAssembly.compile(await readFile(url)),
        write(_worker, fd, bytes) {
            (fd === 2 ? process.stderr : process.stdout).write(bytes);
        },
    });
} else {
    globalThis.self = new EventTarget();
    self.postMessage = (...args) => parentPort.postMessage(...args);
    await import(workerData.entry);
    parentPort.on("message", data => self.dispatchEvent(new MessageEvent("message", { data })));
}
```

## Embed a freestanding module on the page

The page-main embedding is for browser engines whose guest exports need
page-owned APIs. Build the module with `#wasmBuildModule(..., threads = true)`
from `abla/wasm/build`. Emit its JavaScript adapters with
`#wasmEmitPageMainLauncher(outputDirectory)` from `abla/wasm/threads/build`.
Grant the build helper `filesystem.write` to stage the adapters.

Import `prepareAblaPageMain` from `abla-thread-page-main.mjs` and pass the
compiled `WebAssembly.Module` and the engine's `imports` object. The helper
uses the linked memory limits and supplies `env.memory`, scheduler imports,
and clock imports. The engine provides its remaining host functions. Use the
optional synchronous `onMemory(memory)` callback to initialize their memory
views before guest globals initialize. Refresh your views when the memory
buffer changes. Set
`childImportsUrl` to a module with a default import factory to provide
worker-specific functions. A child calling a page-only function fails with
the qualified import name.

Wait for preparation before calling `invoke(name, ...args)`. It returns a
Promise for the guest result. Queue input and frame calls in the engine
while an invocation is pending. The loader rejects re-entry, including a
synchronous callback from a guest import. Call `close()` to retire the
instance and terminate its children. The engine must cancel or settle its
own suspending imports and discard the retired instance and memory.

Page-main requires cross-origin isolation, WebAssembly JSPI
(`WebAssembly.promising` and `WebAssembly.Suspending`), and
`Atomics.waitAsync`. Bootstrap reports missing capabilities. Use the
dedicated-worker main launcher for a worker-safe workload on hosts without
those capabilities.

Page guest calls can suspend on contended heap and scheduler locks, joins,
mutexes and conditions, TVar `retry` and sleep. They resume through the same
invocation Promise. Short waits can poll within a bounded per-entry budget.
The host yields to the browser on longer waits. Workers keep native
blocking waits.

## Run a page-main example

The page calls the guest's `answer` export, which
starts a child job and awaits its result. Save these files in one directory.

```abla file=page-guest.ab
@export("answer")
fun answer(): int {
    val job = thread { 6 * 7 }
    await job
}
```

Save this as `abla.toml` so the build helper can write the launcher's files.

```toml file=abla.toml
compileCapabilities = ["filesystem.write"]
```

Save this as `page-build.ab`. The module and its generated launcher
go beside the build helper.

```abla build
import "abla/compiler"
import "abla/wasm/build"
import "abla/wasm/threads/build"

#compilerGrant("filesystem.write")

val module = #wasmBuildModule("page-example", "page-guest.ab", "page-guest.wasm",
    fast = true, cache = false, threads = true)
val launcher = #wasmEmitPageMainLauncher(".")

fun main: int = if (module && launcher) 0 else 1
```

Run `ablac build page-build.ab --fast -o page-build` and then
`./page-build`. Save the page below as `index.html`. Serve the directory
with the [same isolation headers and Wasm content type](#load-it-in-a-browser)
in a browser with JSPI and `Atomics.waitAsync`. The page displays `42`.

```html
<!doctype html>
<meta charset="utf-8">
<title>Abla page-main example</title>
<output id="answer"></output>
<script type="module">
import { prepareAblaPageMain } from "./abla-thread-page-main.mjs";

const module = await WebAssembly.compileStreaming(fetch("./page-guest.wasm"));
const page = await prepareAblaPageMain({ module, childCount: 1, imports: {} });
try {
    document.querySelector("#answer").textContent = String(await page.invoke("answer"));
} finally {
    await page.close();
}
</script>
```

## Size memory and the worker pool

| Manifest key | Default | What it controls |
| --- | --- | --- |
| `wasmSharedMemoryMaxBytes` | 1 GiB | The maximum size of the whole shared linear memory. Use a multiple of 65,536 bytes from the module's required initial size up to 4 GiB. |
| `wasmThreadStackSlots` | 8 | The number of child stacks to reserve at link time. Guest main has an additional stack. Page-main also reserves one maintenance stack. Use a positive integer. |
| `wasmThreadStackBytes` | 1 MiB | The size of each stack. Use a positive multiple of 16 bytes. The combined reservation, including guest main and scheduler storage, must fit in 64 MiB. |

Supply fresh shared `WebAssembly.Memory` for each run. Its sizes are in
64 KiB pages. The examples start with 16 MiB and set a maximum of
16,384 pages (1 GiB). The initial size must cover the module's required
initial memory, including the full linked stack reserve. If you change the
manifest maximum, use that maximum in pages in the host code.

Set `childCount` when calling the loader to choose how many children to start.
The default uses the host's reported hardware concurrency, or one if
unavailable. The loader caps requests above the linked reservation and warns
once. To increase the cap, raise `wasmThreadStackSlots` and rebuild.

## Garbage collection

Use `memoryCollect()` to reclaim unreachable objects in the shared heap. Use
`memorySetCollectionGrowth()` or `memorySetLimit()` to enable collections under
allocation pressure. During a collection, workers pause at safepoints or at
audited blocking waits such as `await`. If a worker cannot pause before the
deadline, the collector abandons that attempt and `memoryCollect()` returns zero.

Threaded WASI batches some small array allocations. Busy caches can grow
their batches while holding at most 64 KiB per worker, including metadata.
The runtime reconciles the batches before a collection and before reporting
`memoryLiveBytes()`. The historical
peak in `memoryHeapStat(6)` can undercount by at most 256 KiB if cached
allocations are freed between samples. If a heap limit or an exact heap query
requires reclaiming unused allocation credit and the workers cannot pause
after repeated stop attempts, the operation traps with the credit still held.

In page-main mode, a dedicated maintenance worker handles allocation pressure
and collection requests from the page. It has a separate stack and TLS and
does not consume any of the job pool's `childCount` slots. The page publishes
its guest roots at runtime waits and between invocations. It resumes guest work
after the collector releases the stop. Page collection requests during
module initialization return zero. The launcher starts the maintenance worker once
initialization has published the page's roots.

## Transactions

Workers can share `TVar` values and transact with `atomic { ... }`. A
`retry` waits for a version change on a TVar that the transaction read.
The collector can see the worker's roots while it waits. See
[Transactions](language.md#transactions) for `retry` and `orElse`.

## Current limits

- When the module exports both `__ablaWasiReadEnter` and `__ablaWasiReadLeave`,
  the launcher brackets the stdin wait so other workers can collect. It resumes
  the reader before copying input into guest memory.
- The default launcher provides console I/O and process exit, with empty
  arguments and environment. Unsupported WASI Preview 1 imports can link,
  including unused imports retained by fast builds. Calling one fails with
  the WASI function's name. A custom worker entry passed as `workerUrl` can
  call `serveAblaThread({ createImports })` to supply additional handlers.

## When to use worker mode

Use [WebAssembly worker modules](programmable-builds.md#webassembly-worker-modules)
when jobs can take a typed input and return a result independently. Each
worker owns its linear memory, and the generated channel moves jobs and
results between the host and the pool. This mode works in browsers without
cross-origin isolation. Use the threaded target when workers need shared
state and Abla's `thread`, `Mutex`, and `await` semantics.

For the language rules on capture and joining, see
[Threads](concurrency.md#threads). For other Wasm targets, see
[Target support](targets.md).
