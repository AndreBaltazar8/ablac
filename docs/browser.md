# A browser button that fetches data and calls Abla

The [split bill example](tour/12-targets.md#call-abla-from-a-browser-button)
takes numbers. Here the page fetches a name and a score on each click.
Abla formats the label and returns the next score. JavaScript owns the DOM
and waits for the network **before** calling the synchronous Wasm export.

## Build the module

Save these files together in an empty directory. First, `badge.ab`:

```abla file=badge.ab
import "abla/bytes"
import "abla/io"

@wasmImport(["page", "byteAt"])
trusted noescape extern:"c" fun byteAt(index: int): int

@export("badge")
fun badge(length: int, score: int): int {
    val name = byteBuffer()
    for (i in 0 until length) {
        val byte = trusted("The page returns one byte or -1 and retains nothing") { byteAt(i) }
        if (!name.appendByteValue(byte)) return -1
    }
    println("${name.toText()}: $score")
    score + 1
}
```

Then `build.ab`:

```abla run
import "abla/wasm/build"

val built = #wasmBuildModule("badge", "badge.ab", "badge.wasm", fast = true, cache = false)

fun main: int = if (built) 0 else 1
```

Run `ablac build build.ab --fast -o build-badge --wasm-imports`. The build
file produces `badge.wasm`. The page supplies both listed functions,
`page.byteAt` and `abla_host.write`.

## Pass text in both directions

Save this as `badge.mjs`. Abla `int` crosses as JavaScript `BigInt`, including
the result of `byteAt`. The three arguments of `write` and its result are
Wasm `i32` and use JavaScript numbers.

```js file=badge.mjs
export async function connect(module, show) {
  let bytes;
  const out = new TextDecoder(), err = new TextDecoder();
  const instance = await WebAssembly.instantiate(module, {
    page: {
      byteAt(i) { return BigInt(bytes[Number(i)] ?? -1); }
    },
    abla_host: {
      write(fd, ptr, length) {
        const data = new Uint8Array(instance.exports.memory.buffer, ptr >>> 0, length);
        if (fd === 2) console.error(err.decode(data, {stream: true}));
        else show(out.decode(data, {stream: true}));
        return length;
      }
    }
  });
  return (name, score) => {
    if (typeof name !== "string" || !Number.isSafeInteger(score) || score < 0)
      throw Error("Expected a name and a nonnegative integer score");
    bytes = new TextEncoder().encode(name);
    return instance.exports.badge(BigInt(bytes.length), BigInt(score));
  };
}
```

A direct `string` parameter expects a pointer into module memory and a
64-bit **byte** count. Passing a JavaScript string can give
`Cannot convert undefined to a BigInt` for the missing count. Don't guess
an address. For short labels the example makes one call per UTF-8 byte
instead. The trusted block relies on the synchronous callback above.

By default, browser exports cannot return a `string`. Here `println` sends
the label through `write`. Read the bytes during the call. Memory can
grow between calls, and a character can span two writes.

For a single-threaded module, `javascript = true` in `wasmBuildModule`
enables a different host contract. A string result is a handle. Use the
`data` and `length` exports named in the result's `.wasm.abi.json` entry,
copy the UTF-8 bytes from the current memory buffer, then call its
`release` export exactly once, even for an empty string. The byte count
is a JavaScript `BigInt`. If the module imports `abla_host.panic`, supply
a callback that copies the message from memory during the call. Its
arguments are the byte address and byte count, both 32-bit integers.
The module traps on return from the callback. Discard that instance.

## Run the page

Save this as `score.json` in UTF-8:

```json file=score.json
{"name":"Zoë 🎈","score":41}
```

Save the page as `index.html`:

```html file=index.html
<!doctype html>
<meta charset="utf-8">
<title>Score</title>
<button disabled>Refresh</button>
<pre></pre>
<output></output>
<script type="module">
import {connect} from "./badge.mjs";
const button = document.querySelector("button");
const label = document.querySelector("pre");
const next = document.querySelector("output");
const module = await WebAssembly.compileStreaming(fetch("badge.wasm"));
const badge = await connect(module, text => label.textContent += text);
button.disabled = false;
button.onclick = async () => {
  const response = await fetch("score.json");
  if (!response.ok) throw Error("HTTP " + response.status);
  const {name, score} = await response.json();
  label.textContent = "";
  next.textContent = String(badge(name, score));
};
</script>
```

For a local server with no packages to install, save this as `serve.mjs`
and run `node serve.mjs` in the same directory. It serves only the four
files the page needs.

```js file=serve.mjs
import {createServer} from "node:http";
import {readFile} from "node:fs/promises";
const types = new Map([
  ["/index.html", "text/html"], ["/badge.mjs", "text/javascript"],
  ["/badge.wasm", "application/wasm"], ["/score.json", "application/json"]
]);
createServer(async ({url}, res) => {
  if (!types.has(url)) return res.writeHead(404).end();
  try {
    const data = await readFile(url.slice(1));
    res.writeHead(200, {"Content-Type": types.get(url)}).end(data);
  } catch {
    res.writeHead(404).end();
  }
}).listen(8080, "127.0.0.1");
```

Open [the page](http://127.0.0.1:8080/index.html) and click **Refresh**.
Expect `Zoë 🎈: 41` and `42`. If loading fails, check the browser console
and the response types. A missing import prevents instantiation.

To check the same bridge without a browser, save this as `check.mjs`
and run `node check.mjs`:

```js file=check.mjs
import {readFile} from "node:fs/promises";
import {connect} from "./badge.mjs";
const module = await WebAssembly.compile(await readFile("badge.wasm"));
const badge = await connect(module, text => process.stdout.write(text));
console.log(String(badge("Zoë 🎈", 41)));
```

## Read a panic

For a deliberate fault, insert these two lines before `println` in
`badge.ab`, rebuild, reload and click again.

```abla fragment
val scores = [10, 20]
println("${scores[score]}")
```

The console shows `panic: index 41 out of bounds for array of size 2`
on standard error, then a Wasm trap such as `RuntimeError: unreachable`.
With no [write import](toolchain.md#browser-host-imports) you may see
only the trap. Keep the exception visible. Reload before trying again.
