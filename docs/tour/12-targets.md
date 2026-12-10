# Building for targets

A normal `ablac build` selects the host. Try this example as a native executable
with `ablac build targets.ab -o targets`. The test runs it on the current host;
that does not prove it runs on every platform.

The built-in `--target` names are `x86_64-linux`, `aarch64-linux`,
`x86_64-macos`, `arm64-macos`, `x86_64-windows`, `aarch64-windows` and
`x86_64-windows-freestanding`. The Windows targets build hosted programs;
`x86_64-windows-freestanding` is for programs with their own entry and no runtime. Cross-linking can require the target SDK and libraries.
The built-in Wasm targets are `wasm32-wasi` and `wasm32-wasi-threads`.
Freestanding Wasm modules, Android and iOS use their build libraries.
Start with the platform's build example. Linux programs are libc-free by
default unless their dependencies require a C library; no opt-in flag is needed.

See [target selection and evidence](../targets.md),
[programmable builds](../programmable-builds.md),
[Wasm](../freestanding.md), and [iOS](../stdlib/ios-build.md).

[Runnable source](../../tests/cases/tour/12-targets.ab):

```abla run source=../../tests/cases/tour/12-targets.ab
import "abla/io"

fun main {
    println("Built for the selected host target")
}
// output:
// Built for the selected host target
```

## Put guest code on the browser page

Available from v0.2.90. Use the [page-main example](../wasm-threads.md#run-a-page-main-example)
when guest exports need browser APIs that belong to the page. The build is
freestanding, with `#wasmBuildModule(..., threads = true)`. Prepare the guest
from JavaScript and await its named exports. Child jobs still run in workers.
A command-style program that only needs WASI can use the dedicated-worker
main instead.

[Previous](11-concurrency.md) · [Tour](README.md) · [Next](13-repl.md)
