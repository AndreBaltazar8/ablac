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

## Call Abla from a browser button

Split a bill in cents, rounding each share up. The page handles input and
calls a single Wasm function. This needs no threads or isolation headers.

In an empty directory, save [share.ab](../../tests/cases/tour/share.ab).
`@export` gives JavaScript a stable function name. Abla `int` is a Wasm
`i64`, so JavaScript calls `share(1000n, 3n)` and gets `334n`. For a form
field with these bounds, check that `input.valueAsNumber` is a safe integer
and convert it with `BigInt`. The browser accepts `1e2` and `1.0` as whole
numbers, but `BigInt` cannot parse those strings directly.

A `string` parameter takes a pointer to bytes in Wasm memory and a 64-bit
byte count, so passing a JavaScript string directly won't work. Keep labels
in JavaScript and return a number from Abla. To send text both ways,
see [Fetch JSON and pass UTF-8 bytes](../browser.md).

```abla file=share.ab source=../../tests/cases/tour/share.ab
@export("share")
fun share(cents: int, people: int): int = (cents + people - 1) / people
```

Save [share-build.ab](../../tests/cases/tour/share-build.ab) beside it.
The build library registers `wasm32-module` inside the build program.
Use `#wasmBuildModule` here instead of passing that name to `--target`.

```abla run source=../../tests/cases/tour/share-build.ab
import "abla/wasm/build"

val built = #wasmBuildModule("split", "share.ab", "split.wasm", fast = true, cache = false)

fun main: int = if (built) 0 else 1
```

Run `ablac build share-build.ab --fast -o split-build` to produce
`split.wasm`. Save this page as `index.html` in the same directory.

```html file=index.html
<!doctype html>
<meta charset="utf-8">
<title>Split a bill</title>
<form>
  <label>Bill in cents <input type="number" value="1000" min="0" max="99999999" required></label>
  <label>People <input type="number" value="3" min="1" max="999" required></label>
  <button disabled>Split</button>
  <output></output>
</form>
<script type="module">
const { instance } = await WebAssembly.instantiateStreaming(fetch("split.wasm"));
const form = document.querySelector("form");
form.onsubmit = event => {
  event.preventDefault();
  const values = Array.from(form.querySelectorAll("input"), input => input.valueAsNumber);
  if (!values.every(Number.isSafeInteger)) {
    form.querySelector("output").value = "Enter two whole numbers.";
    return;
  }
  const [bill, people] = values.map(BigInt);
  const amount = instance.exports.share(bill, people);
  form.querySelector("output").value = amount + " cents per person";
};
form.querySelector("button").disabled = false;
</script>
```

Serve the directory over HTTP with `application/wasm` for `.wasm` files.
For example, with Node.js and npm, run `npx http-server . -a 127.0.0.1 -p 8080`
and open [the page](http://127.0.0.1:8080/). Click **Split** to see
`334 cents per person`. Change the party size to four and click again for
`250 cents per person`.

### Printing from an exported function

If you add `println`, the module needs a host function to write the bytes.
Run `ablac build share-build.ab --fast -o split-build --wasm-imports` to see the names. For a module that
imports only `abla_host.write`, replace the page's instantiation line with
the following code. The function runs when the page calls the export.

```js
const out = new TextDecoder(), err = new TextDecoder();
const imports = {
  abla_host: {
    write(fd, ptr, length) {
      const bytes = new Uint8Array(instance.exports.memory.buffer, ptr >>> 0, length);
      if (fd === 2) console.error(err.decode(bytes, {stream: true}));
      else console.log(out.decode(bytes, {stream: true}));
      return length;
    }
  }
};
const { instance } = await WebAssembly.instantiateStreaming(fetch("split.wasm"), imports);
```

Supply each [host import](../toolchain.md#browser-host-imports) under its
module and field name.

### Standard input in the browser

The [playground](https://abla.dev/playground) evaluator feeds the **Standard
input** box to `readLine()`. Its experimental direct Wasm mode has no stdin.
A [WASI command](../targets.md#wasi-preview-1-commands) gets stdin from a
WASI host. A bare browser module has no stdin, so pass form values to an
export as above.

## Put guest code on the browser page

Use the [page-main example](../wasm-threads.md#run-a-page-main-example)
when guest exports need browser APIs that belong to the page. The build is
freestanding, with `#wasmBuildModule(..., threads = true)`. Prepare the guest
from JavaScript and await its named exports. Child jobs still run in workers.
A command-style program that only needs WASI can use the dedicated-worker
main instead.

[Previous](11-concurrency.md) · [Tour](README.md) · [Next](13-repl.md)
