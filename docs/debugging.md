# Debugging Abla programs

A build with debug information maps the machine code back to Abla: every
lowered expression carries its file, line and column into DWARF line tables,
each function is named after its declaration, and native code keeps a
frame-pointer chain. Debuggers, crash reports and browser developer tools then
show Abla stacks and sources.

For a wrong value, start with `ablac build app.ab --fast -g -o app` so
you can inspect locals and step through calls. Use the same build if an
optimized panic trace lost the line you need. For a failure that only
appears with optimization, or to profile the program, use
`ablac build app.ab -g -o app` and expect line tables only.

An optimized native `-g` build keeps separate calls for panic sites and
array bounds failures so the stack can identify the failing line. Its
machine code can differ slightly from the default build. Check performance
changes again with the default build.

## Where to start

- **Panic.** Read the line after the message. A plain executable can
  print `at index.ab:4:5` without a stack. Open line 4, column 5.
  If stderr lists return addresses, keep that executable and run
  `ablac symbolize ./app crash.txt` on its complete stderr. For
  `ablac run`, follow the replay commands it prints.
- **Wrong value.** Print the inputs and the first intermediate value
  you can predict. If a bill for 199 and 101 cents comes to 2 dollars,
  print each contribution before adding it. Integer division gave 1 and
  1. Add the cents first. In GDB, if the entry is `src/main.ab`, try
  `directory src` before `run` if a breakpoint finds a line but cannot
  show its source.
- **Different output from a built program and `ablac run`.** Start both
  in the same directory with the same arguments, environment and input.
  Pass program arguments after `--` in `ablac run app.ab -- input.csv`.
  For a relative file, print `currentDirectory().text` and check
  [`readTextResult()`](stdlib/system.md) instead of treating a failed
  read as an empty file. Both calls need `abla/fs`.
- **Slow or growing.** Start with [profiling](#cpu-profiling-with-perf)
  or [compare live memory after collections](#when-a-map-keeps-growing).

## When a build has debug information

| Build | Debug information |
| --- | --- |
| `ablac build … --fast` (development) | on |
| `ablac build …` (release: O2, and for WebAssembly LTO + wasm-opt) | off |
| `-g` / `--debug` | on, for any build (a release WebAssembly module then skips wasm-opt, whose rewrite would lose the line tables) |
| `--no-debug` | off, for any build |
| `ABLA_DEBUG=1` / `ABLA_DEBUG=0` | on / off when no flag says otherwise; also reaches the programs a build program (`buildProgram`, `wasmBuildModule`) builds |

`ablac run --built` builds as `ablac build` does in its profile (`--o1` by
default), with debug information for `--fast` or when `ABLA_DEBUG` asks;
`ablac run` (in process) and `ablac serve` execute without debug information. The setting is
part of the build cache's identity, so switching it never reuses the other
kind of object.

An in-process `ablac run` or `ablac run --fast` has no stack. For a direct
`panic` call, an out-of-bounds array or string index, an invalid slice,
or integer division or remainder by zero in your code, look for
a line such as `at app.ab:12:5` below the message. During live reload, a
function already running keeps its original locations. New calls use the
edited file's lines. If a thread selects the old function just before reload
but enters it just afterwards, it reads the new locations. Reordering sites
in that edit can then put the report on a neighbouring line. When the location is unknown, the panic can print
commands for finding it. Pass the same program arguments to the development
executable and symbolize its panic before rebuilding.

```sh
ablac build app.ab --fast -o app
./app 2> crash.txt
ablac symbolize ./app crash.txt
```

With `--built` or `--release`, the executable replaces the compiler and
prints no extra hint. If it already printed addresses, use that same
binary from `build/.abla-run/` before running again. For example, for
`app.ab` you can capture the stack and read it with these two commands.

```sh
ablac run --built --fast app.ab 2> crash.txt
ablac symbolize build/.abla-run/app.ab crash.txt
```

For a path like `src/app.ab`, the executable is `build/.abla-run/src_app.ab`.

What a debug build contains:

- **Line tables** (DWARF 5). Each instruction's location is the Abla
  expression it was lowered from; an implicit return belongs to the body's
  last line. An optimized build (`-g` on a release build) has line tables only:
  its optimizations would leave variables wrong.
- **Variables and their types** in a native development build (`--fast`):
  parameters and locals by their source names
  ([Variables](#variables)).
- **Source paths relative to the project.** A native object's compilation
  directory is `.` (like clang's `-fdebug-compilation-dir=.`) and a source is
  named relative to the entry source's directory, the project root: `ablac build
  d/main.ab`, `cd d && ablac build main.ab` and `ablac build /abs/d/main.ab` give
  the same bytes, naming `main.ab` and `sub/helper.ab`. A source outside the
  root that the build named relatively keeps a `..` path from it; the standard
  library's (and any other absolute file outside the root) keep their absolute
  paths, which `--path-prefix-map OLD=NEW` rewrites (clang's
  `-fdebug-prefix-map`: `--path-prefix-map $ABLA_SYSROOT=/abla` makes the object
  the same on every machine; a build that gives it skips the build cache).
  If the entry is `src/main.ab` and you
  start GDB from the project root, type `directory src` before `run`.
  Otherwise a breakpoint can stop at the right line but show
  `No such file or directory` instead of source. In LLDB use
  `settings set target.source-map . /path/to/project/src`. The working
  directory never reaches the object, so a copy of a project built from its own
  root gives the same object, and a shared build cache (`--cache-dir`) serves
  both (tools/test-reproducible-paths.sh). A WebAssembly module's DWARF keeps
  absolute paths, which browser developer tools resolve as file URLs.
- **Readable symbols.** Each emitted function is named
  `<module>.<declaration>`: `renderer.Renderer.draw` for the method `draw` of
  `Renderer` in `renderer.ab`, `exit.panic` for `panic` in
  `abla/process/exit/entry.ab` (an `entry.ab` takes its directory's name),
  `main.update.lambda` for a lambda in `update`. Exported symbols keep their
  export names. Global initializers and compiler-generated drops have no
  source position and no line rows.
- **Frame pointers** on native targets (`"frame-pointer"="all"`), so unwinders
  and crash reporters walk the whole Abla stack.
- **A stack on a crash** (hosted executables): `panic(message)` and the
  runtime's own panics (an index out of bounds, a division by zero, a stack
  overflow, the memory limit) print `panic: <message>` and the stack, then
  exit with status 101; a trap (a failed internal check), a bad memory access
  or an abort prints `fatal signal` and the stack before the process ends
  with the signal as before (a bad memory access with its address, as a
  release build names it). The frames are
  named by the symbol table; on macOS the image's load address follows, for
  `atos`. Return addresses are printed one byte back, inside their calls, so
  `atos`/`addr2line` report the call's line. A release build prints the same
  `panic: <message>` (exit status 101) without the stack, and a bad memory
  access (a SIGSEGV or SIGBUS the kernel raised) as
  `fatal signal: a bad memory access at 0x0000000000000010` before the process
  ends by the signal. On Linux the faulting instruction and the program's
  load address follow, so `ablac symbolize <program> <that text>` names the
  function from one crash, with no core needed:

  ```text
  fatal signal: a bad memory access at 0x0000000000000010
  the faulting instruction (ablac symbolize <program> names it):
  0x000055d1c3a4f1e7
  load address 0x000055d1c3a00000
  ```

  An instruction outside the program is a shared library's (libLLVM's, in the
  compiler). The report says so and names the library and the offset from
  where it is loaded, read from `/proc/self/maps`, for
  `llvm-symbolizer --obj=<library> <offset>`:

  ```text
  fatal signal: a bad memory access at 0x000000000000000c
  the faulting instruction, outside the program (a shared library's):
  0x00007f56745b4020
  load address 0x0000558ecde96000
  /nix/store/...-llvm-23/lib/libLLVM.so.23 + 0x0000000004a1c020
  ```

## A failure without a panic

A returned [`Err`](stdlib/result.md) or an HTTP 500 is an ordinary return.
Even with `-g` there is no crash stack. If you only see a message, print
the error code and, for safe test data, the detail. Search for the code
and break where the failure is created. By the time the caller inspects
the result, the failing function has already returned.

For a 500, try the same request through the [router](networking.md#http-routing)
without a server. Save this as `dispatch.ab`.

```abla
import "abla/io"
import "abla/http"

fun find(req: HttpRequest): HttpResponse {
    val id = req.routeParameter("key")
    if (id == "") return httpText("lookup failed", 500)
    httpText(id)
}

fun main {
    val router = httpRouter()
    router.get("/users/:id", find)
    val reply = router.dispatch(httpGet("/users/42"))
    println("${reply.status} ${reply.body}")
}
// output:
// 500 lookup failed
```

Build with `ablac build dispatch.ab --fast -o dispatch`. In
`gdb ./dispatch`, use `break dispatch.ab:6`, then `run` and `info locals`.
The string `id` has length zero. The route calls its parameter `id`,
but the handler asks for `key`. Change the lookup to
`req.routeParameter("id")` and the response becomes `200 42`.

## Native: lldb, atos, crash reports

On macOS the executable's DWARF stays in its object file (`<output>.o`, kept beside the
output; Mach-O executables point at it, as with any unlinked debug map). Keep
the object next to the executable, or run `dsymutil <output>` to gather a
`.dSYM` that travels with it.

```sh
ablac build app.ab -o build/app --fast
lldb build/app -o 'breakpoint set -n _exit' -o run -k bt   # stops at a panic
```

```text
* frame #2: app`self.__ablaRuntimePanicIndex at entry.ab:742:5
  frame #4: app`app.inner at app.ab:5:5
  frame #5: app`app.middle at app.ab:10:5
  frame #6: app`app.main at app.ab:14:18
```

On Linux, GDB can stop at the exit system call even when the executable
has no `_exit` symbol. This also catches normal exits. For a panic, look
for status 101 and follow the stack back to your first Abla frame.

```sh
ablac build app.ab -o build/app --fast
gdb -q build/app -ex 'catch syscall exit_group' -ex run -ex bt
```

Breakpoints take Abla files and lines (`breakpoint set -f app.ab -l 10`) or
the readable names as a pattern (`breakpoint set -r 'app\.middle$'`; lldb reads
a plain dotted name as a C++ scope). gdb takes them as they are
(`break app.middle`, `break app.ab:10`).

### My program never finishes

On Linux, a program whose threads all wait for each other in channels and
`await` stops by itself with a panic such as `receive can never finish: …`.
[Two receivers waiting for each other](concurrency.md#two-receivers-waiting-for-each-other)
shows how to see every thread's place. For any other hang, look at where the
program waits.

Build with `ablac build app.ab --fast -o app`, start `gdb ./app`, then type
`run` with the program's usual arguments. When it stops making progress,
press Ctrl-C and type `bt`. Find the first frame in your code. Use
`frame 3` (replace 3 with its number), then `list` and `info locals`.

* If the stack leads into a loop, type `continue`, interrupt again and
  check whether the value in the loop condition changes.
* If the stack shows `readInputLine` inside a task, the task may be waiting
  for input. Follow the frames back to the caller of `await`. Try supplying
  a line or closing stdin. For a program with several threads, use
  `thread apply all bt` to see which one can make progress.

For an unattended reproduction on Linux, `timeout -k 2s 5s ./app` asks the
program to stop after five seconds and kills it two seconds later if needed.
Use the debugger separately to see where it waits.

### Variables

A development build (`--fast`) describes parameters and
locals, by the names the source gave them, with types that read their values
as Abla wrote them (tools/test-debug-variables.sh):

| Abla | Shown as |
| --- | --- |
| `int`, `float`, `bool` (and the sized integers) | the number or bool |
| `string` | `{data = "pt=5", length = 4}` (a rope's `data` is null) |
| an `enum` | the variant's name: `Green` (in a class's field `{tag, flags, value = Green}`) |
| an instance of a class | its fields: `{class = 0x… <Point>, extension = 0, x = 2, y = 3}` (the first two are its header). A field that holds another instance is a pointer to it: `print customer.home.number` |
| a value of an interface, a `Result` | the header alone, which names the class it has: `{class = 0x… <Circle>, extension = 0}`. Read its fields through that class: `print *(Circle_ref)&shape` |
| a nullable instance | a pointer to it, `0x0` for null: `print *maybe` |
| a nullable string, number, bool or enum | `{tag, flags, value}`, where `tag` 1 is null: `print nickname.value` |
| a `Map` | `{size, keys, values}`, the two arrays in the order the keys were added: `print ages.keys.data[0]`, `print ages.values.data[0]` |
| an array | a pointer to `{length, capacity, kind, data, …}`. Its elements: `print *items.data@items.length` (gdb), `parray 3 items->data` (lldb) |
| `array<Item>`, `array<Item?>` | the same; each element of `data` is a pointer to an instance: `print *items.data[0]`, `print items.data[0].cents` |
| any other value (`any`, a function, a `Set`, ...) | the universal value `{tag, flags, word0, word1}` (`tag` 1 is null), its type named as Abla writes it |

A local shows from its declaration to the end of its block, so one that hides another shows alone, and the hidden one
shows again after the block. A variable that a lambda captured shows its current value, in the lambda and in the
function that declared it. `finish` prints the number that a function returned. The program's top-level variables print by their
names too: `print total`.

An array keeps its elements in one of two forms, which `kind` tells: 0 for universal values, 1 for numbers, 2 for bools, 6 for
arrays and maps, 7 for instances. `data` has the form that the type starts with. When `kind` is the other one, read the elements under the second name:
`print items.boxed[0]` where `kind` is 0 (a null was stored in an `array<Item?>`), `print values.words[0]` where an `array<any>`'s
is not 0, or an `array<array<int>>`'s (the address of the row). An `f32` is one field further: `print values.data[0].value`. The top byte of `capacity` is `kind`.

```text
(gdb) break probe.ab:18
(gdb) run
Breakpoint 1, probe.describe (p=..., label=...) at probe.ab:18
(gdb) info args
p = {class = 0x7ffff7f77390 <Point>, extension = 0, x = 2, y = 3}
label = {data = 0x7ffff7fb2744 "pt", length = 2}
(gdb) print *label.data@label.length
$1 = "pt"
(gdb) info locals
table = {size = 1, keys = 0x7ffff7dec1a0, values = 0x7ffff7dec1e0}
note = {tag = 1, flags = 0, value = {data = 0x0, length = 0}}
text = {data = 0x7ffff7dec0d0 "pt=5", length = 4}
maybe = 0x7ffff7dec020
items = 0x7ffff7dec070
ratio = 3.75
total = 5
```

For a wrong total, break on the line that uses the quantity and unit price.
With a string `label`, an integer array `items` and an object `item`, inspect
the inputs together before stepping past the calculation.

```text
(gdb) info locals
(gdb) print *label.data@label.length
(gdb) print *items.data@items.length
(gdb) print item.cents
(gdb) next
```

For a nonempty string with non-null `data`, the bounded string print reads exactly
`label.length` bytes. A plain `print label` can show neighbouring data in
a shared buffer. Check the preview before sharing a debugger transcript.

If a parameter shows `<optimized out>` even on the first body line,
try a breakpoint at the function entry or in the body where you use it.

`step` also enters the runtime's functions, such as the one that joins a string's parts. To pass over them in gdb, type
`skip -gfi 'abla/runtime/*/*'` once, or put that line in `~/.gdbinit`. gdb says `.debug_names not created by gdb;
ignoring` when it starts: it builds its own index instead, and nothing is missing.

On a one-line loop, GDB can spend a long time in `next` before the
source line changes. To skip the loop, disable the breakpoint on it
(for example, `disable 1`), set a temporary breakpoint at the next
executable line (`tbreak slow.ab:5` if line 4 holds the loop), then
`continue`. Check where GDB sets the breakpoint. An optimized build
can omit that line. To stop inside the loop, put its body on a separate
line and build with `--fast -g`.

The universal value's four words read as numbers (`tag` 1 is a null; its type carries the Abla name). The tests read
these values with gdb. lldb reads the same descriptions, but its output for enums, maps, nullables, interfaces and captured variables was not tried.
What reads how, without the VS Code extension: gdb shows every row above as it is (a string as
`{data = 0x… "pt=5", length = 4}`); lldb shows a string as `(data = "pt=5", length = 4)`, and arrays as a pointer
(`parray 3 items->data`). The extension's Abla adapter (abla-lsp, `src/dap-proxy.ts`, over lldb-dap) shows a string
as its text, an array as `length N` that expands to its elements, and a null `any` as `null`; a null `string?` shows there
as its `tag` 1, and a `Map` as its `size`, `keys` and `values`.

`--fast` still optimizes a little (O1), so a variable can read
`<optimized out>` after its last use: for a debugger, build with `--fast -g`,
which keeps parameters and number and bool locals readable until the function
returns and runs up to about 12% slower. (Not in the standard library, nor in a
function with very many of both locals and returns.)
The calls through the dispatch table appear between frames as `<function>.boxed` (`probe.main.lambda.boxed`,
the entry the table calls) without a line, and `step`/`next` pass through
them. A release build with `-g` has no variables.

The stack a debug build prints on its own resolves with `ablac symbolize`,
given the program and the text it printed (a file, or standard input): each
frame's function and file:line:column, with the functions inlined into it
(the LLVM symbolizer on the program, which the released compiler carries; atos on macOS, with the load address the text
names). The program must be the very one that crashed. On macOS a release
`-g` build writes `<output>.dSYM` beside the program (dsymutil's bundle of its
DWARF, since the objects its debug map names are gone after the build); keep
it with the program, where atos and lldb find it.

The first application frame is shown above the full trace. It may be an
inlined caller. If no application line survives, check that you have the exact
executable and its matching debug file before trying to reproduce the crash.

By default, generic methods read as `Result<Stock>.unwrap` and frames at
line zero are skipped. Use `ablac symbolize --raw build/app crash.txt` to
see the tool's original names and all frames.

```sh
build/app 2> crash.txt
ablac symbolize build/app crash.txt
```

```text
First application frame: app.inner at app.ab:7:12
…
#2 self.__ablaRuntimePanicArrayIndex at …/stdlib/abla/runtime/self/entry.ab:1912:5
#3 self.__ablaRuntimeArrayIndex at …/stdlib/abla/runtime/self/entry.ab:2928:37
    (inlined by) self.__ablaRuntimeArrayGetWordOther at …/entry.ab:3172:19
#4 self.__ablaRuntimeArrayGetI64 at …/stdlib/abla/runtime/self/entry.ab:3156:12
    (inlined by) app.inner at app.ab:7:12
    (inlined by) app.middle at app.ab:10:31
    (inlined by) app.main at app.ab:13:16
```

By hand, `atos -o build/app -l <load address> <address>` (macOS) or
`addr2line -f -i -e build/app <address less the load address>` (Linux) can locate
a frame. GNU `addr2line` can miss calls inlined into `main`. On Linux try
`llvm-symbolizer --inlining --obj=build/app <address less the load address>`
for the full inline chain.

On x86-64 Linux the runtime of a `--fast` program is a prebuilt object (the
toolchain ships it, or the first `--fast` build in a cache compiles it), and its
debug information names the standard library's files under
`/abla-toolchain/stdlib` rather than where this toolchain is installed, so that
the object is the same wherever it was built. `ablac symbolize` puts the
installed standard library back. A debugger is told once (the standard library
is `<toolchain>/share/abla/stdlib` in a package, `stdlib` in a source tree):

```sh
# gdb
set substitute-path /abla-toolchain/stdlib /path/to/toolchain/share/abla/stdlib
# lldb
settings set target.source-map /abla-toolchain/stdlib /path/to/toolchain/share/abla/stdlib
```

addr2line prints the `/abla-toolchain/stdlib/...` names as they are.

macOS crash reports (`~/Library/Logs/DiagnosticReports`) show the readable
names for every frame thanks to the frame-pointer chain.

### A release build that names its stack: `--backtrace`

`ablac build --backtrace` makes a release build (optimized as usual, no debug
information, no symbol table) that prints the stack on a panic or a fault, as
a debug build does, each frame named by a table of the program's functions
built into it. A fault's stack starts at the faulting instruction:

```text
fatal signal: a trap, a bad memory access or an abort
stack (return addresses: ablac symbolize <binary> <log>):
0x000055718bd589d9 in sema.BootstrapStringSet.slotOf (the faulting instruction)
0x000055718b770b5e in sema.BootstrapStringSet.add
0x000055718bb55645 in overload.bootstrapOverloadAddNames
…
0x000055718b7aa8f3 in main
load address 0x000055718b500000
```

A plain native executable prints no stack. A direct call to `panic` in
your code or a compiler check such as integer division by zero can still
give you a line like `at packet.ab:3:17` after the message. Only the file
name is included. Default native builds also point to an out-of-bounds
array read or write or a string index. For a slice, a development build
or a check inside a library, use `-g` or `--backtrace` to see the stack.

Asking for `--backtrace` costs about 9 KB
on a small program, up to 7% in speed from its frame pointers, and a
`.debug` (or `.dSYM`) file beside the program that needn't ship (the numbers
are under [Cost](#cost)). There is no run-time switch: what a program prints
when it dies is decided when it is built.

A frame is named by the function its address is in, so a function inlined
into another shows as the one it was inlined into. On Linux (and Windows:
below) the build also
writes `<output>.debug` beside the program: the same build's line tables,
which the program itself doesn't carry, tied to it by its build id and a
debug link. Keep it with the program (it needn't ship): `ablac symbolize`
(and gdb) find it there and add file:line and the inlined calls to the
stack the program printed. Frames outside the program
(the C library's, in a program that links it) are left unnamed. Without
`--backtrace` a release build is byte for byte what it was.

On macOS, a `--backtrace` build on a Mac writes `<output>.dSYM` beside the
program instead (dsymutil's bundle, tied to it by the image's UUID) and strips
the program's debug map. `ablac symbolize` gives atos the bundle's DWARF, and
lldb finds the bundle beside the program.

A WebAssembly module's host walks its stack, so there `--backtrace` (on the
build that runs `wasmBuildModule` or `buildProgram`) keeps the module's name
section, its functions under their readable names, and a trap's stack in a
browser or Node names them:

```text
RuntimeError: unreachable
    at crash.wasm.self.__ablaRuntimePanic (wasm://wasm/crash.wasm-948bddf2:wasm-function[5]:0x16c6)
    at crash.wasm.crash.crash (wasm://wasm/crash.wasm-948bddf2:wasm-function[8]:0x1c1e)
```

`--backtrace` also changes how a module dies. For the names alone, `--wasm-names`
(or `ABLA_WASM_NAMES=1`, for a build a build program starts) keeps the name
section and changes nothing else: every other section, the code among them, is
the bytes of the release build, so a profile of the module (a browser's
profiler, `node --cpu-prof`) shows its functions by name. Without it a release
module has no name section.

### Windows

A hosted Windows program (`--target x86_64-windows`) reports how it
died as a Linux one does, through a vectored exception handler its `main`
installs. Every build says what ended it: a panic its message (status 101), a
stack overflow `panic: stack overflow` (status 101), a bad memory access
`fatal signal: a bad memory access at 0x…` and any other exception its code.
The process then ends with the exception's code as its status (0xC0000005 for
an access violation), as Windows would end it, without the error-reporting
dialog. A `--backtrace` build prints the stack too, named as on Linux; a `-g`
or `--fast` build prints it unnamed:

```text
fatal signal: a bad memory access at 0x0000000000000010
stack (return addresses: ablac symbolize <binary> <log>):
0x0000000140001f1e in crash.main.boxed (the faulting instruction)
0x0000000140009b74 in main
0x0000000140009eb5 in abla_windows_start
0x00006fffffec48ac
load address 0x0000000140000000
```

The stack is unwound by the system (`RtlVirtualUnwind`) over the unwind
tables that a `-g` or `--backtrace` build gives every function; a release
build imports neither the unwinder nor those tables.

`ablac symbolize` gives the stack's file:line as on Linux. A `-g` or
`--fast` program carries its DWARF. A `--backtrace` program carries neither
DWARF nor a symbol table: the build writes `<output>.debug` beside it (the
same build's line tables, named by the program's debug link), which
`ablac symbolize` and llvm-symbolizer find there:

```sh
crash.exe store 2> crash.txt        # on Windows
ablac symbolize crash.exe crash.txt
```

By hand, llvm-symbolizer takes each address less the load address plus the
image's preferred base (0x140000000). The frames past
`abla_windows_start` are the system's. An exception that a system library
raises and handles itself never reaches the report, since only an exception
raised by the program's own code is reported. A stack overflow prints no
stack, because the handler runs on what is left of the overflowed one.
tools/test-windows-crash.sh checks all of this under Wine.

## WebAssembly: browser developer tools

A debug module (`artifact = "module"` on a WebAssembly target) is published with
two files beside it:

- `<module>.debug.wasm` — the module with its DWARF;
- `<module>.map` — a source map from code offsets to Abla file:line:col, with
  the sources inlined. A frame inside a function's inlined calls maps to the
  call in that function, so each frame of a stack reads at its own line.

The module itself keeps its `name` section (functions are named as above, so
stack traces read `at renderer.Renderer.draw (…wasm-function[812]:0x1a2b)`; a
function's dispatch-table entry, often where its body was inlined, is
`<name>.boxed`: `probe.main.lambda.boxed`),
drops its DWARF, and names both files in custom sections — `sourceMappingURL`
and `external_debug_info` — as URLs relative to its own. Serve the two files
next to the module; a hosting page that fails to serve them only loses the
debugging. Release modules have none of this.

Developer tools in Chromium-based browsers:

- **Without extensions**, the source map works: the Sources panel lists the
  Abla files (under `file://`), and breakpoints and stepping work by line in
  them. The call stack shows the readable names.
  The map puts the standard library's sources on its ignore list (`ignoreList`,
  and `x_google_ignoreList` for older Chromium), so stepping over a line does
  not stop in the runtime code inlined into it, and those frames are hidden by
  default.
- **With the "C/C++ DevTools Support (DWARF)" extension** (Chrome Web Store),
  developer tools read `<module>.debug.wasm` instead: Abla sources, line
  breakpoints and stepping that follows inlined calls. Enable *Settings →
  Experiments → WebAssembly Debugging: Enable DWARF support* if your version
  still lists it. The DWARF names absolute source paths; when the sources live
  elsewhere, map them under the extension's options (*Path substitutions*).

A host that catches traps can symbolize their stacks itself: read the
module's `sourceMappingURL` section (`WebAssembly.Module.customSections`), fetch
the map, decode its mappings (one generated line; the column is the module
byte offset that stack frames print as `:0x…`), and look up each frame's
offset — the greatest mapped offset at or below it.

## When a map keeps growing

A rising heap can mean the program still needs every value it has stored.
Run with `ABLA_GC_TRACE=1` and compare the live bytes **after** successive
collections. If they keep increasing, print the sizes of long-lived maps at
the same points. A [memory census](make-a-program-faster.md#count-what-the-loop-creates)
can show what kinds of objects accumulate.

This cache is meant to keep one record per user. Try changing the key to
`"$user"` and run it again. With a request number in the key it adds 10,000
entries per batch. With the user alone it stays at 100.

```abla
import "abla/memory"
import "abla/io"

fun main {
    val cache = Map<string, string>()
    for (batch in 0 until 8) {
        for (i in 0 until 10000) {
            val user = i % 100
            cache.set("$user/$batch/$i", "cached record $user/$i")
        }
        memoryCollect()
        println("$batch ${cache.size} ${memoryLiveBytes()}")
    }
}
```

The collection here makes checkpoints comparable. Remove it after the
experiment. Collection cannot free entries still reachable through the map.

## Collector stress: `ABLA_GC_STRESS=1`

A value that some function fails to keep rooted is only freed when a
collection happens to run while it is unrooted, which under normal pressure
can take millions of allocations. Run a hosted native program with
`ABLA_GC_STRESS=1` to make every safe point collect: the program reads the
variable once at startup, and then each allocating function collects on entry
(and a loop that allocates on every 1,024th pass over its back edge, so building
a long list doesn't walk it once per node).
A missing root then frees its value at once, and the next use of it fails
close to the cause.

```sh
ABLA_GC_STRESS=1 build/app
```

The collector also **poisons what it frees**: both sweeps fill each freed block
with `0xDB` bytes (`0xDBDBDBDBDBDBDBDB` as an `int`) before the block goes back to
the heap. Without the variable a freed block keeps its old bytes until it is
reused, so a use after free often still "works": a string reads right, a native
C string still holds its path. Under stress it reads garbage at once. An `int`
or an address that comes out as `-2604246222170760229`, a string of `\xDB`
bytes, or a pointer to such a block means the value was freed while something
still held it: look for an address kept as an integer past a safe point
(`nativeCStringAddress` copies are collected allocations too, so a native table
must live in a native buffer, not in such copies), or a value that no root
holds. Run a program once plain and once under stress and compare; the suite
does this in `tools/test-gc-stress-io.sh`, where each program must exit 42 both
ways.

Expect the program to run much slower (each collection walks the whole heap),
so use small inputs. The variable changes nothing else: results and output
are the same as without it, unless the program uses freed memory. A program in manual collection mode
(`memorySetManualCollection()`) has no safe points, so it is unaffected.
WebAssembly modules don't read it. Without the variable it costs nothing:
the safe point's check is the same compare either way.

A program can also stress a part of itself: `memorySetStress(true)` and
`memorySetStress(false)` from `abla/memory` turn stress on and off, and
`memorySetStressStride(n)` makes only every `n`-th safe point collect while it
is on (1, the default: every one). A stride keeps a long run within a time
budget; a stop another thread asked for is never skipped. `memoryHeapStat(14)`
counts the collections that finished, so a test can check that its window
really collected.

The compiler itself is such a program, and under `ABLA_GC_STRESS=1` its fixed
work (the prelude and the standard library) collects at every safe point: a
hello build, or a three-module editor session, takes longer than ten minutes.
`ABLA_COMPILER_GC_STRESS=<scope>[:<stride>][,...]` stresses its heap only while
it runs one part: `ct` (a native compile-time call of a generation that can start
threads), `analysis` (each request the analysis service handles) or
`analysis-edit` (those after the service's first analysis). The compiler then
writes `abla-gc-stress <label> collections <n> stops <m>` to standard error for
each window (the label is `ct`, or `analysis` and the request's method): its
collections of the compiler's heap, and those that stopped other threads. `tools/test-ct-threads-heap-stress.sh` and
`tools/test-analysis-gc-stress.sh` use it.

### Poison only: `ABLA_GC_POISON=1`

`ABLA_GC_POISON=1` poisons what each collection frees, as stress does, but
collects no more often than usual. Use it when a program is too large to run
under stress, and make collections more frequent some other way: a smaller
growth (`ABLA_GC_GROWTH=<bytes>`, or `memorySetCollectionGrowth`). For the
compiler itself, `ABLA_COMPILER_COLLECT_GROWTH_MB` sets its own step (default
512 MB; 1 collects every megabyte). A block freed while something still held
its address then reads as `0xDB` bytes at the next use, not as its old bytes.
The program reads the variable once at startup, and stress already includes
it. `tools/test-ct-readback-collect.sh` builds with both variables: a
compile-time reply buffer kept only as an `int` was freed by a collection
inside the code that filled it.

```sh
ABLA_GC_POISON=1 ABLA_GC_GROWTH=1048576 build/app
```

### Reset poison: `ABLA_MEMORY_RESET_POISON=1`

A memory reset (trusted code's `memoryReset`, and the compiler's own: one per function emitted, one per object partition)
frees every allocation made after its checkpoint. `ABLA_MEMORY_RESET_POISON=1` poisons those allocations instead and
never reuses them, so a value older than the checkpoint that still points into one, such as a cache filled lazily
inside it, reads `0xDB` bytes at its next use instead of what a later allocation put there. Memory grows by everything
the resets would have freed, so it is for one build or one run. The program reads the variable once at startup.

```sh
ABLA_MEMORY_RESET_POISON=1 build/ablac build --project tests/cases/kernel-cuda --emit object -o /tmp/k.o
```

### Safe point audit: `ABLA_GC_POLL_AUDIT=1`

A safe point compares one count inline and skips the collector's pressure check while the bytes allocated stay inside a
window the last full check opened (it is sized so the check would return at once anyway). `ABLA_GC_POLL_AUDIT=1` keeps
every safe point on the full path and checks each one a window would have skipped: if the check would not have returned at
once there, the program panics with `gc poll audit: a skipped safe point would have collected`. It is for testing the
runtime (tools/test-gc-adaptive-pressure.sh). The program reads the variable once at startup.

## valgrind, rr, perf and heaptrack (Linux)

### Valgrind

A program's heap is invisible to valgrind's memcheck by default: the runtime
takes its memory from the system, not from a malloc valgrind replaces, so
memcheck reports "no leaks are possible" and nothing about objects. A build
made with `ablac build --valgrind` (or `ABLA_VALGRIND=1`, for the builds a build program
starts; x86-64 and AArch64 Linux, another target is refused with
`E_BUILD_VALGRIND_TARGET`) tells memcheck about it with valgrind's client requests,
issued by the instruction sequence itself, not by a library. Each object is a
malloc-like block from its allocation to its free, whether a call such as a
buffer's `close()` or a collection frees it, so a read or write of a freed
object, or past an object's end, is reported where it happens with the stacks
of its allocation and its free. A small object waits on its size's free list and
stays reported as freed until it is allocated again; a larger one goes back to the
runtime's heap, whose chunk is then the heap's, so a use of it after that is not
reported. The runtime marks the memory it takes back for itself, and such a build
skips the collector's stack wipe and its poison (`ABLA_GC_POISON`), which memcheck
would report as invalid writes. Any other build leaves the requests out entirely.

```sh
ablac build app.ab -o app --fast --valgrind
valgrind --error-exitcode=9 ./app
```

`tools/test-valgrind.sh` runs standard-library programs this way, with and
without `ABLA_GC_STRESS=1`, and requires that memcheck reports nothing. It
also requires reports for two planted uses of freed memory read through the
runtime's `memcpy` (`tests/cases/valgrind/use-after-free.ab`) and for a
planted runtime bug (built from a copy of the standard library whose collector
writes into each object it has just freed, reported in the sweep), and that a
plain build next to a valgrind one shares no prebuilt runtime object.
From a compiler checkout you can also pass `--suppressions=tools/valgrind.supp`.
That file currently contains no suppressions. An application does not need it.

### rr record and replay on x86-64

Build a native executable and run rr from the source directory so GDB can
resolve the relative DWARF paths. The same executable that runs directly
also runs under rr, including Abla's libc-free startup and raw Linux syscalls.

```sh
ablac build app.ab -o app --fast
rr record -o app.trace ./app
rr replay app.trace
```

In the replay debugger, set a breakpoint such as `break app.main`, then use
`continue` and `bt` to inspect the recorded stack. Use `reverse-next` to step
back a source line, or `reverse-continue` to find an earlier breakpoint hit.
`rr replay -a app.trace` replays the trace without a debugger.
rr needs supported CPU counters and permission to use them. If recording
fails before the program starts, check whether rr can record a system
utility on the same machine. On a hybrid Intel system that reports zero
branch events on an efficiency core, pass `rr record --bind-to-cpu=N` with
the number of a performance core. Linux lists those CPUs in
`/sys/bus/event_source/devices/cpu_core/cpus`.
[rr system requirements](https://github.com/rr-debugger/rr/wiki/Will-rr-work-on-my-system)

### CPU profiling with perf

Use `-g` to profile optimized code. A development build with `--fast`
can spend most of its time in helpers that disappear under optimization.
Keep the executable with its symbols. A user-space event records application and runtime call stacks
through their frame pointers. Give the program enough work for samples
to reach the functions you want to measure. Check the sample count at
the top of the report. With only a handful of samples, repeat the work
inside the program before trusting the percentages.

```sh
ablac build app.ab -o app -g
perf record -e cpu-clock:u --call-graph fp -- ./app
perf report --stdio
perf script
```

The report groups samples by symbol. `perf script` shows individual
stacks with module-qualified names such as `app.update`. Keep the matching
executable available when reading the capture later. If a native library
omits frame pointers but provides unwind tables, record with
`--call-graph dwarf`. Use `perf script -F +srcline` to include source lines.

Inlining can put a helper's work under its caller, even `main`. Look at
source lines and callers together. To see the samples in each function
itself, use `perf report --stdio --no-children`.

| Frame name or suffix | What to look for |
|---|---|
| `ablaTextFindSequence` | Repeated searches, including splitting a string |
| `__ablaRuntimeArrayTakeShift` | Removing an item near the front of an array |
| `__ablaRuntimeArrayAppendGrowing` | Growing an array beyond its capacity |
| `__ablaRuntimeHostHeapAllocate` | Allocating managed objects |
| `__ablaRuntimeHostLazyStep` | Deferred collector work during allocation |

GNU `addr2line` and `perf` can miss a function inlined into `main`.
For a frame such as `main+0x70b`, find the address of `main` in the
executable with `nm -n app` and add the offset. For example, if `main`
starts at `0xf960`, ask LLVM for the inline chain at `0x1006b`:

```sh
llvm-symbolizer --obj=app 0x1006b
```

Use the address in the ELF file. A live process may have loaded the
executable at a different base address.

Rebuild both versions with the default `ablac build app.ab -o app` and
[compare them](performance.md#measuring) on the same input. Debug information
and frame pointers can change the timings.

[perf record reference](https://github.com/torvalds/linux/blob/master/tools/perf/Documentation/perf-record.txt)

### Allocation profiling with heaptrack

For a dynamically linked Linux program that calls a C allocator, build
with debug information and run heaptrack on the executable. Pass the
capture path printed by heaptrack to `heaptrack_print` to see the allocation
stacks with Abla function names and source lines.

```sh
ablac build app.ab -o app --fast
heaptrack --record-only ./app
heaptrack_print -f CAPTURE
```

On x86-64 Linux, the Abla runtime manages its heap through raw syscalls.
Heaptrack's allocator hooks record C allocations, such as an explicit
`malloc` call in foreign code. A libc-free executable has no dynamic loader
to install those hooks. Use the valgrind build above for Abla-managed
object allocations, or [collector tracing](#collector-trace-abla_gc_trace1)
for live bytes and collection costs.
[Heaptrack allocator API](https://github.com/KDE/heaptrack/blob/master/src/track/heaptrack_api.h)

## Cost

Debug information leaves release builds untouched. In a development build of
a large browser program (about 6,900 functions) it adds roughly 100 KB to the
served module (the name section), a source map of a few MB and a debug module
of a few tens of MB that only developer tools load, and some seconds of
build time (code generation with line tables, and the map). `--no-debug`
skips all of it. A native development build's variables and types add about
40% to its executable (168 KB to 240 KB for tests/cases/debug-variables, 154
KB to 220 KB for tests/cases/action-journal/queries.ab) and 2% to 11% to its
build time.

`--backtrace` adds the walk and the table to a release executable: 9 KB to
hello (30 KB to 39.5 KB) and binary-trees (36 KB to 45.6 KB), with a
57 KB and 65 KB `.debug` file beside them; to the compiler
itself (about 3,250 functions) 116 KB of names and 52 KB of table, offset by
smaller code. Its frame pointers cost up to 7% in speed (binary-trees +6.9%,
fannkuch +1.8%, fasta +1.2%, mandelbrot and spectral-norm unchanged) and
nothing measurable in the compiler's build time. On a WebAssembly module the
name section is the whole cost: 496 bytes on tests/cases/wasm-backtrace (7,576
to 8,072), 653 on binary-trees, about 100 KB for 6,900 functions.

## Collector trace: `ABLA_GC_TRACE=1`

`ABLA_GC_TRACE=1` writes one line to standard error for each collection, `gc: live <bytes> bytes before, <bytes> after, <n> ms, mapped <bytes> parked <bytes>` (live bytes by the heap's own count, the heap's chunks mapped and the freed bytes parked on its lists),
and a line for each stop that parked threads (`gc: stopped <n> thread(s)`) or was abandoned and why, and one for each freeze (`gc: freeze <n> ms`, the copy into a frozen group, the page directory build included).

A reported `0 ms` means the measured interval was below the timer's
millisecond resolution. A `gc: lazy sweep` line means the collector left
work for later allocations. Adding up the times on the `gc: live` lines
misses that work. Look for `__ablaRuntimeHostLazyStep` in the
[CPU profile](#cpu-profiling-with-perf) too.

Every collection, foreground or with background freeing, also prints a line `gc: directory reason <n>` before its live line.
It says how the collection found the allocation each pointer names: 0 from the registry alone, read only inside the mapped
ranges (`/proc/self/maps` on Linux, a `VirtualQuery` walk on Windows), or through the page directory it built because of
stress (1), `ABLA_GC_LOOKUP` (2), a recent fallback (3), no mapped ranges (4), a heap outside them (5), a pointer the
registry could not answer (6, with a matching `gc: directory miss` line), raw words to scan (7) or the parallel mark (8),
which always builds the directory. The live bytes after a collection are what the next one marks again, so for a long-running server they are its long-lived state: the framework's
own event server (tests/cases/http-peer/server.ab shape, 300,000 requests) keeps 22 KB and collects in 2 ms, so only an
application's caches could make a copy into read-only memory (`docs/design/frozen-heap.md`) worth having.

The `gc: directory miss source <n> result <n>` line of reason 6: source 1 is a root and 2 is a value reached during marking. Result 0
means no tracked allocation contains the pointer, 1 is a payload start, and 2
is an interior pointer.

With adaptive pacing, `ABLA_GC_TRACE=1` also prints `gc: native charge <bytes> next <bytes>`.
These are the native allocation volume accounted for since the preceding
collection and the next pressure threshold.
