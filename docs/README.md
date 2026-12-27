# Abla documentation

Start with the [README](../README.md) for what Abla is and how to build the
compiler. The documents below are grouped by what you are trying to do.

New to Abla? Start with [the learning path](tour/README.md): install the
compiler, then work through short chapters with runnable, output-checked
examples. The [compact guide](guide.md) is a single-page refresher.

## Writing Abla

| Document | What it covers |
|---|---|
| [language.md](language.md) | The language reference: syntax, declarations, types, ownership, control flow, modules |
| [Coming from C#](coming-from-csharp.md) | Tasks, byte offsets, integer widths, text, JSON defaults and sorting |
| [Coming from Rust](coming-from-rust.md) | Ranges, equality, ASCII text, eager mapping, threads and results |
| [Coming from Kotlin](coming-from-kotlin.md) | Identity, lambda returns, text indexing, integer widths and mutable arrays |
| [Coming from Go](coming-from-go.md) | Channels, worker pools, cancellation and TCP shutdown |
| [Coming from Python](coming-from-python.md) | CSV grouping, columns, division, rounding, slices and a recursive directory walk |
| [Coming from JavaScript](coming-from-javascript.md) | TypeScript and Node, optional JSON fields, parallel requests, sorting, dates and strings |
| [ownership.md](ownership.md) | Who may change a value and who cleans it up: `var`/`own` parameters, `move`, resources, borrows, `Shared`/`Mutex`, closures |
| [editors.md](editors.md) | What the editor checks when you save |
| [concurrency.md](concurrency.md) | `defer`, generators, tasks and threads |
| [regions.md](regions.md) | `region { ... }`: scoped allocation and its escape rules |
| [security.md](security.md) | What Abla checks for you and what your program still must do: trusted code, regions, dependencies, compile-time grants, `$html`, HTTP, TLS, signed releases |
| [standard-library.md](standard-library.md) | Every `abla/...` module, by task, with links to their API pages |
| [stdlib/text.md](stdlib/text.md), [stdlib/system.md](stdlib/system.md), [stdlib/numbers.md](stdlib/numbers.md), [stdlib/security-and-dates.md](stdlib/security-and-dates.md), [stdlib/testing.md](stdlib/testing.md) | Library API pages: text, files and processes, math, hashing and dates, testing |
| [json.md](json.md) | `abla/json`, `$json` and `$jsons` |
| [A small web service](web-service.md) | Validate JSON, share state and test a server on a free port |
| [networking.md](networking.md) | Sockets, HTTP, WebSocket, TLS and JWT |
| [migrating-from-tls-hosted.md](migrating-from-tls-hosted.md) | Replace the removed hosted TLS and crypto APIs |
| [migrating-to-v0.2.80.md](migrating-to-v0.2.80.md) | Changes prepared as v0.2.80, which was never published and ships in v0.2.81: what can stop a build or change behaviour, each with the fix |
| [migrating-to-v0.2.81.md](migrating-to-v0.2.81.md) | Changes in v0.2.81 that can stop a build or change behaviour; more are added as they land |
| [migrating-to-v0.2.82.md](migrating-to-v0.2.82.md) | Changes in v0.2.82 that can stop a build or change behaviour; more are added as they land |
| [migrating-to-v0.2.83.md](migrating-to-v0.2.83.md) | Changes in v0.2.83 that can stop a build or change behaviour; more are added as they land |
| [migrating-to-v0.2.85.md](migrating-to-v0.2.85.md) | Changes in v0.2.85 that can stop a build or change behaviour; more are added as they land |
| [migrating-to-v0.2.86.md](migrating-to-v0.2.86.md) | Changes in v0.2.86 that can stop a build or change behaviour; more are added as they land |
| [migrating-to-v0.2.89.md](migrating-to-v0.2.89.md) | Changes in v0.2.89 that can stop a build or change behaviour (import ambiguity, generic ordering, `Text`, arrays typed by their first append); also covers v0.2.87 (never released) and v0.2.88 |
| [migrating-to-v0.2.90.md](migrating-to-v0.2.90.md) | Assertion failure output and the page-main stack reservation |
| [migrating-to-v0.2.91.md](migrating-to-v0.2.91.md) | Compile-time generic integer stores and updated diagnostic help |
| [migrating-to-v0.2.100.md](migrating-to-v0.2.100.md) | What a TVar can hold, with a channel, a Mutex or a new object in place of the rest |
| [migrating-to-v0.2.92.md](migrating-to-v0.2.92.md) | Region values escaping through captured variables, bare top-level compile calls, and the incremental typing default |
| [diagnostics.md](diagnostics.md) | How to read compiler errors, and what each code means |
| [debugging.md](debugging.md) | Debug builds, stack traces, panics |
| [Make a program faster](make-a-program-faster.md) | Profile a CSV report, count allocations and check the result |

## Compile time

| Document | What it covers |
|---|---|
| [compile-time.md](compile-time.md) | `#expression`, `compile fun`, top-level actions, `compile val`/`compile var`, capabilities, limits, declaration blocks |
| [compiler-api.md](compiler-api.md) | The `abla/compiler` module: reflection, transforms, generated code, exports |
| [subparsers.md](subparsers.md) | `$name` subparsers: parsing your own syntax at compile time |
| [programmable-builds.md](programmable-builds.md) | Building other programs, Wasm modules and libraries from compile-time code |
| [packages.md](packages.md) | `import github(...)` and other source providers, `abla.lock`, vendoring |

## Tools and targets

| Document | What it covers |
|---|---|
| [platforms.md](platforms.md) | Coverage tiers, compiler hosts, runtime targets, release assets and remaining platform gaps |
| [targets.md](targets.md) | Target selection, release platforms and evidence for cross-target coverage |
| [stdlib/ios-build.md](stdlib/ios-build.md) | iOS SDK selection, static libraries, exported C ABI and XCFramework packaging |
| [playground.md](playground.md) | The compiler in a page: the front end as a Wasm module, running programs with the evaluator, the release package |
| [browser.md](browser.md) | Call Abla from a browser button, fetch JSON, pass text and numbers, and read a Wasm panic |
| [wasm-threads.md](wasm-threads.md) | Building and loading shared-memory Wasm programs in browsers and Node.js |
| [toolchain.md](toolchain.md) | `ablac build`, `run`, `repl`, `serve`, `package`; targets and Wasm |
| [llvm-backend.md](llvm-backend.md) | How code is emitted; `@naked`, `@section`, inline assembly |
| [freestanding.md](freestanding.md) | Programs without libc or an operating system |
| [performance.md](performance.md) | Fast builds and fast programs: `--fast` or release, the build cache, measuring by instructions, runtime tips; the measurement log |
| [macos-runtime-measurements.md](macos-runtime-measurements.md) | Native Mac v0.2.45/v0.2.47 timings, RSS and binary sizes |
| [wasm-runtime-measurements.md](wasm-runtime-measurements.md) | WebAssembly module size and Node run time of the benchmark programs, v0.2.45 to v0.2.51 |
| [constant-time.md](constant-time.md) | What `abla/ct` promises, what `tools/test-ct.sh` reads on each target, and what it does not cover |

## The compiler project

[status.md](status.md), [bootstrap.md](bootstrap.md),
[self-hosting.md](self-hosting.md), [full-self-hosting.md](full-self-hosting.md),
[reliability-roadmap.md](reliability-roadmap.md), [ci-security.md](ci-security.md), [reproducibility.md](reproducibility.md),
[compile-effect-path-performance.md](compile-effect-path-performance.md) and
[original-audit.md](original-audit.md) record the state and the plans of the
compiler itself. [coverage.md](coverage.md) tracks which features are
documented and tested.

## Examples

Every Abla code block in these documents is checked by
`tools/test-doc-examples.sh`, which `make test` runs. The word after `abla` in
the block's fence says what is checked:

| Fence | Checked |
|---|---|
| ` ```abla ` | A complete program. It must compile. If it declares `fun main`, it is run. |
| ` ```abla build ` | A complete program that is compiled but not run (a server, a program that reads input). |
| ` ```abla error ` | A program that must fail to compile. Each `// error: TEXT` comment in it names text the diagnostics must contain. |
| ` ```abla fragment ` | Not compiled: syntax shown out of context. |
| ` ```abla file=NAME ` | Not compiled on its own: written as `NAME` next to the later programs of the same document, so they can import it. |

A runnable program states what it prints with an `// output:` comment followed
by one `//` line per output line, and its exit status with `// exit: N`
(when a program has an `// output:` block, its expected exit status is 0
unless it says otherwise):

```abla
import "abla/io"

fun main: int {
    println("Hello, world!")
    3
}
// output:
// Hello, world!
// exit: 3
```

A ` ```toml file=abla.toml ` block applies to the next program only, which is
how a document shows a compile-time capability grant.

The same tool checks that every relative link names an existing file and,
when it has a `#anchor`, a heading in that file.

Run the checks for one document while editing it:

```sh
tools/test-doc-examples.sh build/ablac docs/language.md
DOC_EXAMPLES_FILTER=language.md:120 tools/test-doc-examples.sh build/ablac
```
