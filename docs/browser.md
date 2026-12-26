# A browser button that fetches data and calls Abla

The [split bill example](tour/12-targets.md#call-abla-from-a-browser-button)
takes numbers. Here the page fetches a name and a score on each click.
Abla formats the label and returns the next score. JavaScript owns the DOM
and waits for the network **before** calling the synchronous Wasm exports.

## Build the module

Save these files together in an empty directory. First, `badge.ab`:

```abla file=badge.ab
@export("badge")
fun badge(name: string, score: int): string = "${name}: $score"

@export("nextScore")
fun nextScore(score: int): int = score + 1
```

Then `build.ab`:

```abla run
import "abla/wasm/build"

val built = #wasmBuildModule(
    "badge", "badge.ab", "badge.wasm", fast = true, cache = false, javascript = true
)

fun main: int = if (built) 0 else 1
```

Run `ablac build build.ab --fast -o build-badge`. Serve `badge.wasm` and
`badge.js` together. Keep `badge.d.ts` alongside them for TypeScript.
The loader supplies the imports and resolves the Wasm URL relative to
the JavaScript module. Each `await load()` creates a fresh instance.
JavaScript bindings are opt-in, single-threaded and support numbers,
booleans, text and functions returning nothing. Use the
[raw host interface](toolchain.md#browser-host-imports) for custom
imports. A guest export called `load` is available as `guest.load`.
Avoid `then`, which would make the guest look like a Promise.

## Pass text in both directions

Call `guest.badge("Zoë", 41)` to get `"Zoë: 41"`. Strings are copied as
UTF-8. Lone JavaScript surrogates become U+FFFD. Invalid UTF-8 in a
result raises a TypeError. The wrapper releases the result in either
case. Don't call back into the same instance while an export is running.
Standard output and standard error go to `console.log` and `console.error`
one line at a time. A partial line appears when the call finishes, even
if it fails.

For `int` and other 64-bit integers pass a safe integer or a `bigint`.
For example, write `9007199254740993n` to preserve every digit. The
result is a number when safe, otherwise a bigint. Fractional integer
arguments raise a TypeError and out-of-range values raise a RangeError.
Use a number for smaller integers and floats, and true or false for bool.

## Run the page

Save this as `score.json` in UTF-8:

```json file=score.json
{"name":"Zoë 🎈","score":41}
```

Save the page as `index.html`:

```html file=index.html
<!doctype html>
<meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'self'; script-src 'self' 'wasm-unsafe-eval'">
<title>Score</title>
<button disabled>Refresh</button>
<pre></pre>
<output></output>
<script type="module" src="./page.js"></script>
```

Save the click handler as `page.js`. The policy allows Wasm compilation
without allowing JavaScript string evaluation.

```js file=page.js
import {load} from "./badge.js";
const button = document.querySelector("button");
const label = document.querySelector("pre");
const next = document.querySelector("output");
const guest = await load();
button.disabled = false;
button.onclick = async () => {
  const response = await fetch("score.json");
  if (!response.ok) throw Error("HTTP " + response.status);
  const {name, score} = await response.json();
  label.textContent = guest.badge(name, score);
  next.textContent = String(guest.nextScore(score));
};
```

For a local server with no packages to install, save this as `serve.mjs`
and run `node serve.mjs` in the same directory. It serves only the five
files the page needs.

```js file=serve.mjs
import {createServer} from "node:http";
import {readFile} from "node:fs/promises";
const types = new Map([
  ["/page.js", "text/javascript"], ["/index.html", "text/html"], ["/badge.js", "text/javascript"],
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
and run `node check.mjs`. For Node versions without module detection,
put `{"type":"module"}` in a local `package.json` first.

```js file=check.mjs
import {readFile} from "node:fs/promises";
import {load} from "./badge.js";
const guest = await load(await readFile("badge.wasm"));
console.log(guest.badge("Zoë 🎈", 41));
console.log(guest.nextScore(41));
```

## Read a panic

For a deliberate fault, replace `nextScore` (keep its `@export`) in
`badge.ab`, rebuild, reload and click again.

```abla fragment
fun nextScore(score: int): int {
    val scores = [10, 20]
    scores[score]
}
```

The loader throws an Error with the message
`index 41 out of bounds for array of size 2`. Every later call on that
instance throws the same error. This also applies if a stack overflow
or a host exception interrupts the Wasm call. Argument checks that fail
before the call leave the instance usable. Call `load()` again to start fresh.

## Call your own HTTP service

To save a task, use the bindings for immediate feedback and send JSON to
your HTTP route with `fetch`. Check the status before treating the change
as saved. Validate the submitted title again on the server. A caller can
skip the page entirely. For a database-backed route see
[sharing one PostgreSQL connection](networking.md#share-one-postgresql-connection).

Serve the generated `.js` as `text/javascript` and `.wasm` as
`application/wasm` from the same directory URL. Use explicit routes for
the page and each asset. The loader fetches relative to its own URL, so
a route that returns the HTML page for a missing Wasm file can produce a
misleading WebAssembly error. Check the URL, status and response body
in the browser's Network tab. Keep the two files from the same build.
