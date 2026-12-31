# Console, files, processes and time

| Import | What it gives you |
|---|---|
| `abla/io` | `print`, `println`, `eprint`, `eprintln`, line input, buffered writers |
| `abla/io/terminal` | [terminal detection and width](#prompts-colour-and-hidden-input) on Linux and macOS |
| `abla/io/buffered` | a buffered file writer |
| `abla/io/lines/signal` | [interruptible standard input](#interruptible-standard-input) on Linux |
| `abla/io/lines` | [read a file line by line](#buffered-lines) or read standard input |
| `abla/io/stdin` | [`readStdin`](#whole-standard-input) for bounded input through EOF |
| `abla/fs` | `Path`: reading, writing, listing and watching files |
| `abla/process` | arguments, environment, commands, exit, signals and time |
| `abla/process/arguments` | command-line arguments |
| `abla/process/environment` | environment variables |
| `abla/process/command` | [run a command and get its output](#check-a-commands-result) |
| `abla/process/capture` | capturing both streams with a deadline and combined byte limit |
| `abla/process/lines` | reading bounded lines from a running command on Linux, macOS and Windows |
| `abla/process/exit` | `exit` and `panic` |
| `abla/process/signal` | handling a signal: cleaning up on Ctrl-C or TERM (Linux) |
| `abla/process/time` | clocks and `sleep` |
| `abla/process/supervisor` | supervised child processes with logs and process-tree termination |
| `abla/process/metrics` | CPU time, memory, open descriptors, start time and heap of the running process |

These run on Linux and macOS. They talk to the kernel directly, without
libc (`abla/process/metrics` reads macOS's numbers from its system library).
At compile time, file operations and clocks are available with the
corresponding [capabilities](../compile-time.md#capabilities-files-environment-processes-network).
See [paths at compile time](../compile-time.md#paths-at-compile-time) for how
the compiler resolves file names.

## Console: `abla/io`

`println` does not report a failed write. When the output is the result
of a command, check each `writeLine` and the final `flush`. For bulk output,
flush once at the end as below. For a live filter, flush after each record
so the next command can read it while the filter waits for more input.

```abla
import "abla/io"

fun main: int {
    print("no newline, ")
    println("then a newline")
    eprintln("this goes to standard error")
    val out = bufferedStandardOutput()
    for (i in 1..3) {
        if (!out.writeLine("buffered line $i")) return 1
    }
    if (!out.flush()) return 1
    0
}
// output:
// no newline, then a newline
// buffered line 1
// buffered line 2
// buffered line 3
```

| Function | Effect |
|---|---|
| `print(text)`, `println(text = "")` | write to standard output |
| `eprint(text)`, `eprintln(text = "")` | write to standard error |
| `readInputLine()` | the next input line as `InputLine(text, available, errorCode = 0)` with a positive system error number on failure |
| `readLine()` | the next line, or `""` at end of input |
| `bufferedStandardOutput(capacity = 4096)`, `bufferedStandardError(...)` | a `BufferedTextWriter` |
| `writer.write(text)`, `writer.writeLine(text = "")`, `writer.flush()` | buffer text, and write it out; each returns `false` after a failure |
| `writer.errorCode()` | 0 until failure, a positive system error number for standard streams, or -1 for a failure with unknown reason (including a custom sink returning false). Check `!= 0` for failure. |
| `writer.pendingBytes()`, `writer.isHealthy()` | inspect it |
| `bufferedTextWriter(capacity, sink, initiallyFailed)` | a writer over any `(string) -> bool` sink |
| `bufferedFileWriter(path, capacity = 65536, append = false)` | from `abla/io/buffered`: a writer to a file |

`readInputLine()` and `readLine()` remove the ending LF or CRLF. They preserve
an isolated CR, including a CR at the end of input. For example, the bytes
`a\rb\r\n` produce the text `a\rb`. A final line without LF is still available.

Check `errorCode` first. A failed read returns empty text with `available = false`,
even after partial input. A loop that checks only `available` will mistake
failure for EOF. `readLine()` also hides failures. These calls read a byte
at a time so a child inheriting stdin can read everything after the LF.
For large files or pipelines use the [checked reader](#buffered-lines).

A `BufferedTextWriter` is flushed when you call `flush()`, and when its
buffer fills.

### Prompts, colour and hidden input

Import `abla/io/terminal` on Linux or macOS. Check each stream separately.
For example, `isTerminal(0)` checks stdin, `isTerminal(1)` stdout and
`isTerminal(2)` stderr. A redirected stream may be a file or pipe even
when the other two are terminals.

- Fit a table to stdout with `val width = terminalColumns(1) ?? 80`.
  Query again when redrawing after a resize. A terminal can report zero
  columns. In that case `isTerminal` is true but `terminalColumns` returns
  `null`. A string’s `.size` counts bytes. Use printable ASCII if you
  need each byte to occupy one column.
- Keep results on stdout and prompts on stderr. For interactive progress,
  `eprint("\r\x1b[32mWorking\x1b[0m")` returns to the start of the line
  and prints in green. Pad over any longer previous message. Finish with
  `eprintln()`, including before printing an error if a progress line is
  still on screen. Skip escapes when output is piped, when `NO_COLOR` is set
  or when `TERM` is missing or `dumb`.
- For a file, pipe, closed or invalid descriptor, the answers are
  `false` and `null`. Windows and WebAssembly always return those answers.

For a password-style prompt on Linux, use the external `stty` program
on a trusted PATH to save and restore the terminal mode. Disable only
echo so Ctrl-C still works. This example discards a practice value.

```abla build
import "abla/io"
import "abla/io/lines"
import "abla/io/lines/signal"
import "abla/io/terminal"
import "abla/process"
import "abla/result"
import "abla/text"

fun main: int {
    if (!isTerminal(0) || !isTerminal(1) || !isTerminal(2)) return 1
    val watch = watchSignals([signalInterrupt, signalTerminate])
    if (!watch.started) return 1
    defer { watch.close() }
    val state = command("stty").argument("-g").captureBoth()
    if (state.status != 0 || state.output.trim() == "") return 1
    var input = stdinLines()
    defer {
        if (command("stty").argument(state.output.trim()).run() != 0)
            eprintln("Could not restore the terminal. Run stty sane.")
        eprintln()
    }
    if (command("stty").argument("-echo").run() != 0) return 1
    eprint("Practice PIN: ")
    val line = input.readLineWatching(watch, 128)
    if (line is Err) return if (line.error.code == "io.signal") 128 + line.error.status else 1
    if (line.value == null) return 1
    0
}
```

The [watched read](#interruptible-standard-input) lets the block exit on
Ctrl-C or TERM so `defer` restores the saved settings. Run the built
program in the foreground. No cleanup can run after SIGKILL. If echo
stays off, type `stty sane` and press Enter. Hiding echo does not erase
the input from memory. If reading more lines, reuse the same reader
because it may already hold those bytes.

## Buffered lines

Use `fileLines(Path("events.log"))` for a file or `stdinLines()` for standard
input. Opening a file returns a [`ResourceResult`](result.md#a-resource-as-the-value).
Use `when` and move the reader out of the success arm. Only the subsequent
reads return ordinary `Result` values.
Read until `Ok(null)`. A blank line gives `Ok("")`. Check the result of
each read so an error cannot look like the end of the file.
For a file that keeps growing, see [Follow an append-only log](#follow-an-append-only-log).

```text file=items.txt
one
two
```

```abla
import "abla/io"
import "abla/io/lines"
import "abla/fs"
import "abla/result"

fun count(file: Path): Result<int> {
    val opened = fileLines(file)
    when (opened) {
        is ResourceOk<LineReader> -> {
            var reader = move(opened.value)
            while (true) {
                val line = reader.readLine(65536) ?? return
                if (line == null) break
            }
            Ok(reader.lineNumber())
        }
        is ResourceErr<LineReader> -> Err<int>(opened.error)
        else -> failed<int>("input", "Could not open input")
    }
}

fun main {
    val result = count(path("items.txt"))
    if (result is Err) eprintln(result.error.message)
    else println("${result.value}")
}
// output:
// 2
```

`readLine(maximumBytes)` blocks until a line, EOF or failure. The byte limit
excludes LF or CRLF. An isolated CR counts as data, including at EOF.
A final unterminated line is returned once. Embedded zeros and invalid UTF-8
pass through unchanged. `lineNumber()` counts successful lines starting
at zero, so a failed read is on the next line. Reads can see appended
data until EOF. After EOF the result stays `Ok(null)`.

| Failure | Meaning |
|---|---|
| `io.open` | Open failed or the handle was not a regular file. The path is in `detail`. |
| `io.limit` | Negative byte limit. Retry without losing input. |
| `io.read` | Read failed. The system error number is in `status`. |
| `io.too_large` | A line exceeds the limit. No partial data is returned. |
| `io.closed` | The reader was closed. |

Read and size failures persist until close. `reader.close()` is idempotent.
Leaving scope closes the owned file automatically. Standard input stays open,
but the reader can read ahead by up to 64 KiB. Once you start reading from
`stdinLines()`, use that reader exclusively. Switching readers or handing
stdin to a child can lose the buffered bytes, even after close.

Native hosts and WASI support standard input. For files on WASI grant a
[working directory](../targets.md). A browser module has no host filesystem.

### Interruptible standard input

On Linux, use `input.readLineWatching(watch, maximumBytes)` from
`abla/io/lines/signal` to let a watched signal wake a filter waiting for
stdin. Give one reader exclusive use of stdin and one thread exclusive
use of the watch. A pending signal wins even over buffered lines or EOF.
`Err` with code `io.signal` carries the signal number in `status`.
Retry on the same reader to resume a partial line. Its bytes count
toward the limit and the line number advances only on a complete line.
The usual EOF, byte limits and sticky read failures still apply.

An inactive watch, a file reader or an unsupported host gives
`io.unsupported`. A closed watch gives `io.watch`. Neither consumes input.
The watch wakes a wait for input readiness. It cannot interrupt work
already running, such as a write or a disk operation.

The watch checks for a signal before every line, including lines already
buffered. On an i9-13900K efficiency core running Linux, a default build counting a million
lines of `short` plus LF from redirected stdin took about 37 ms of CPU time
with `readLine` and 379 ms with `readLineWatching` (median of four runs
each). That adds about 0.34 µs per watched line. Use the blocking reader
when cancellation between records can wait.

This single-writer filter labels input lines, exits with 130 on Ctrl-C
and treats an early close by `head` as success. It handles SIGPIPE
separately so a pending interrupt cannot be mistaken for a pipe close.

```abla
import "abla/io"
import "abla/io/lines"
import "abla/io/lines/signal"
import "abla/process/signal"
import "abla/result"

fun main: int {
    val watch = watchSignals([signalInterrupt, signalTerminate])
    if (!watch.started) return 1
    defer { watch.close() }
    val pipe = watchSignals([signalPipe])
    if (!pipe.started) return 1
    defer { pipe.close() }
    var input = stdinLines()
    val out = bufferedStandardOutput()
    while (true) {
        val next = input.readLineWatching(watch, 65536)
        if (next is Err) {
            if (next.error.code == "io.signal") return 128 + next.error.status
            eprintln(next.error.message)
            return 1
        }
        val line = next.value ?? break
        if (!out.writeLine("[local] $line") || !out.flush()) {
            if (out.errorCode() == 32) {
                pipe.received(0)
                return 0
            }
            eprintln("Output failed (${out.errorCode()})")
            return 1
        }
    }
    0
}
```

## Whole standard input

Import `abla/io/stdin` and [`abla/result`](result.md).
`readStdin(maxBytes: int = 1048576): Result<string>` reads from the current
position to EOF and leaves standard input open. It preserves every byte
it receives, including CRLF, blank lines and embedded zeros. At EOF it
returns `Ok("")`, even on repeated calls. On a terminal it waits for EOF.
See [the CSV example](csv.md#paste-csv-into-the-playground).

Failures return no partial text. Interrupted reads retry automatically.

| Code | Meaning | Detail |
|---|---|---|
| `stdin.limit` | Negative limit. No input consumed. | Supplied limit |
| `stdin.tooLarge` | Input exceeded the limit. The read consumed exactly one byte beyond it. | Limit in bytes |
| `stdin.read` | The system could not read standard input. | Positive system error number |

## Files: `abla/fs`

Use `readTextResult()` to distinguish a failed read from an empty file. Check
`succeeded` before using `text`. Here `lines()` handles both LF and CRLF.
Run this example locally in a scratch directory. It creates and removes `notes`.

```abla
import "abla/io"
import "abla/fs"
import "abla/text"

fun main {
    val dir = path("notes")
    dir.createDirectories()
    val file = dir.child("todo.txt")
    if (!file.writeText("buy milk\n") || !file.appendText("write docs\n")) {
        println("could not write ${file.text}")
        return
    }
    println("${file.name()} ${file.extension()} exists=${file.exists()} size=${file.info().size}")
    val read = file.readTextResult()
    if (!read.succeeded) {
        println("read failed (code ${read.errorCode})")
        return
    }
    for (line in read.text.lines()) println("- $line")
    // For a complete listing, use entriesResult() as shown below.
    for (entry in dir.entries()) println("entry ${entry.name()}")
    if (!file.writeTextAtomic("done\n")) {
        println("could not replace ${file.text}")
        return
    }
    print(file.readText())
    println("removed ${dir.removeTree()}, exists=${dir.exists()}")
}
// output:
// todo.txt txt exists=true size=20
// - buy milk
// - write docs
// entry todo.txt
// done
// removed true, exists=false
```

`entries()` can give an empty or partial list on failure. For a report that
needs every file, check `entriesResult()` before using the list. This program
counts bytes in regular files directly under the working directory. It skips
symbolic links and stops if it cannot read a child's metadata.

```abla
import "abla/fs"
import "abla/fs/result"
import "abla/result"
import "abla/io"

fun main: int {
    val listing = currentDirectory().entriesResult()
    if (listing is Err) {
        eprintln("${listing.error.code} at ${listing.error.detail}")
        return 1
    }
    var bytes = 0
    for (child in listing.value) {
        val info = child.linkInfo()
        if (!info.exists()) {
            eprintln("cannot inspect ${child.text}")
            return 1
        }
        if (info.isFile()) bytes += info.size
    }
    println("$bytes bytes")
    0
}
// exit: 0
```

| Function | Result |
|---|---|
| `path(text)`, `Path(text)`, `currentDirectory()` | a `Path` |
| `homePath()` | a `Path?`: nonempty `HOME`, then on Linux the effective uid's home in `/etc/passwd`, or `null` |
| `p.child(name)`, `p.parent()`, `p.name()`, `p.extension()`, `p.text` | `extension()` omits the dot. It gives `"gz"` for `a.tar.gz` and `""` for `.env`, `last.` or `README`. |
| `p.exists()`, `p.info()`, `p.revision()`, `p.isSymbolicLink()` | metadata. `FileInfo` has `size`, `kind`, `revision`, `exists()`, `isFile()`, `isDirectory()`, `modifiedMilliseconds()` |
| `p.linkInfo()` | `p.info()` without following a symbolic link: a link is `kind` 4, its `size` the length of its target |
| `p.readTextResult()` | a `FileReadResult`: `text`, `succeeded`, `errorCode` |
| `p.readText()` | the whole file as a string ("" when it can't be read) |
| `p.writeText(text, mode = 0o666)` | write; creation permissions filtered by umask; `bool` success |
| `p.appendText(text)` | append; `bool` success |
| `p.writeTextAtomic(text, mode = 0o666)` | write a temporary file and rename it over `p`, so readers never see a partial file |
| `p.writeTextAtomicResult(text, mode = 0o666)` | the same replacement with a `FileWriteResult` giving `succeeded`, `operation` and `errorCode` |
| `p.createDirectories(mode = 0o777)`, `p.createParentDirectories()` | `mkdir -p`; `mode` applies to each new directory and is filtered by the process umask |
| `p.entries()` | child paths in filesystem order. A failed open looks empty and a read error can leave a partial list |
| `p.entriesResult()` | the same scan as a `Result<array<Path>>`. Only a successful empty scan gives `Ok([])`. A failure gives `directory.open` or `directory.read`, with the path in `detail` and the positive system error number in `status`, never a partial list. Import `abla/fs/result`, and `abla/result` to match `Ok` and `Err` |
| `p.copyTo(destination)`, `p.copyTreeTo(destination, followLinks = false)`, `p.moveTo(destination)` | copy a file; copy a tree into `destination`, merging with what is there, and return the number of files and links copied; move, replacing an existing file, and return `true` on success |
| `p.moveToExclusiveResult(destination)` | create destination parents and move only if the destination is free. Import `abla/fs/result`. Returns `Result<void>` with `move.exists` for an existing entry, `move.unsupported` if an atomic move is unavailable or the system rejects the move as invalid, or `move.failed` for other errors |
| `p.remove()`, `p.removeTree()` | delete a file or empty directory, or a whole tree: a link in it is removed itself, never followed, even if swapped in while the removal runs; it stays on the path's filesystem (a mount point inside is left; on Linux a directory whose mount id cannot be read is refused, so a bind mount is never crossed); it refuses `/`, a path ending in `.` or `..`, and systems without directory-relative calls (WASI) |
| `watchFile(p)`, `watchFiles(paths)` | a `FileWatch`; `changed()` reports a change since the last `refresh()` |

### Rename a file

To rename a file in its own directory, build the destination from the source's
parent. A relative destination such as `Path("a.txt")` starts in the program's
working directory. Check the boolean result of `source.moveTo(target)`. It can
replace an existing file.
Use `source.moveToExclusiveResult(target)` when another process might create
the target during the move and you must keep its file.

```abla
import "abla/fs"
import "abla/io"

fun main {
    val source = Path("photos/a.tmp")
    val target = source.parent().child("a.txt")
    println(target.text)
}
// output:
// photos/a.txt
```

`copyTreeTo` opens every name from the directory above it without following a link, so a link planted in the destination is never
written through. A symbolic link in the source is copied as a link holding the same target (as `cp -a` does; the target is not
checked and may point outside the copy), or as what it names with `followLinks = true`, where a link back to a directory being
copied fails the copy. It merges into a destination that exists (a file is rewritten in place, through a hard link too, as `cp` does; an existing link must hold the same
target) and keeps each file's and directory's permission bits, never setuid, setgid or the sticky bit, creating them private
first; owner, times, ACLs, extended attributes, hard links and holes are not kept. It returns -1, leaving what it copied, when the
destination is the source or inside it, the source is inside the destination, or a file is copied onto itself (or a hard link to it), when the tree is more than 256 directories
deep, for a pipe, device or socket, and on macOS and Windows for a link unless `followLinks` is set.

Both `writeTextAtomic` and `writeTextAtomicResult` create missing parent
directories. Each call replaces one file. If you save a JSON report, then
a CSV report, a failure writing the CSV leaves the new JSON in place.
To publish the pair together, write both under new names and check both
results before atomically replacing one manifest that names them.

`writeTextAtomicResult` returns an empty operation and zero error code on success.
On failure it gives the first failed step and a positive system error number.
The steps are `mode` (invalid creation mode), `parent` (prepare the directory),
`open` (create the temporary file), `chmod` (preserve permissions), `write`,
`sync`, `close` and `rename` (replace the destination).
A write that makes no progress reports error 5.

`writeText`, `writeTextAtomic` and `writeTextAtomicResult` accept creation modes from `0o000` through
`0o777`. Special bits and negative modes fail without writing. For example,
`Path("secret.txt").writeText("secret", mode = 0o600)` creates a private file;
the process umask can further restrict it. These operations preserve an existing
file's permissions. Atomic replacement applies the existing mode with `fchmod`
on the empty temporary's descriptor before writing any bytes, then renames it.
There is no interval in which secret contents have broader permissions.
Compile-time writes use the host filesystem, including during Wasm builds.
A later compile-time error leaves completed writes in place. These operations
work on Linux and Darwin. For runtime access on Wasm see [targets](../targets.md).

| Runtime | File access |
|---|---|
| Browser module | No host filesystem. The playground runs WASI with its own in-memory files. |
| WASI, plain | Relative paths under the preopen named `.`. Reads, plain writes and appends need the corresponding host rights. Regular-file readers such as `csvFile` also need `fd_filestat_get` on the opened file. |
| WASI, atomic replacement | Unsupported. The adapter lacks file sync and rename. Check `writeTextAtomicResult` for the failed operation. |

Boolean write operations return `false` on failure. Use `writeTextAtomicResult`
when you need the reason.
`homePath()` does not consult NSS, so an LDAP/SSSD-only account without `HOME`
does not have a fallback. On macOS it uses only `HOME`.
Directory modes use integer literals too: for example, `0o700`, with a
default of `0o777`. Existing directories keep their permissions.
`readText()` returns `""` for a file that doesn't exist or can't be read, the
same as for an empty file. Use `readTextResult()` when the difference matters.
A missing file’s `info().size` is `-1`.

`p.readTextResult()` returns a `FileReadResult`: `text`, `succeeded`, and the
system's `errorCode` when the read failed (2 for a file that doesn't exist, 13
for permission denied, 21 for a directory). Under `#`, a failed read is
journaled like a successful one, so creating the file later rebuilds.

On both `FileReadResult` and `FileWriteResult`, `errorMessage()` gives a short
reason on failure, including the number for an unknown code. It returns an
empty string on success. A failed read with code 0 went over its size limit.
Use `succeeded` for the check and `errorCode` for
decisions that depend on the cause.

```abla
import "abla/fs"
import "abla/io"

fun main {
    val read = Path("missing-input.txt").readTextResult()
    if (!read.succeeded) println(read.errorMessage())
    println(FileReadResult("", false, 21).errorMessage())
    println(FileReadResult("", false, 0).errorMessage())
    println(FileWriteResult(false, "write", 28).errorMessage())
    println(FileWriteResult(false, "open", 12345).errorMessage())
    val ok = FileReadResult("", true, 0)
    println("${ok.errorMessage() == ""}")
}
// output:
// no such file or directory
// is a directory
// input is over the size limit
// no space left on device
// OS error 12345
// true
```

### Checking for file changes

`watchFile` and `watchFiles` record file metadata. Calling `changed()` checks
against that snapshot without waiting or resetting it. Call `refresh()` to
start comparing against the current files. A write of the same text can
still count as a change. Compare the bytes yourself if that matters.

On Linux the watch checks modification time, size, inode and change time.
Even within one clock tick it can detect a change of size or a replacement
by `writeTextAtomic`. Modification time alone can repeat within a few milliseconds.

```abla
import "abla/io"
import "abla/fs"

fun main {
    val file = path("watch-example.txt")
    if (file.exists()) return
    val watch = watchFile(file)
    if (!file.writeTextAtomic("on")) return
    println(watch.changed())
    println(watch.changed())
    watch.refresh()
    println(watch.changed())
}
// output:
// true
// true
// false
```

### Copy binary data

A string holds bytes. `readTextResult()` and `writeTextAtomicResult()` preserve
them, including zero bytes and invalid UTF-8. To build binary output, use
[`appendByteValue(n)`](text.md#ablabytes-building-strings) for integers from 0 to 255.

```abla
import "abla/fs"
import "abla/io"
import "abla/bytes"

fun main: int {
    val data = byteBuffer()
    for (n in [0, 255, 13, 10]) {
        if (!data.appendByteValue(n)) return 1
    }
    val path = Path("sample.bin")
    val saved = path.writeTextAtomicResult(data.toText())
    if (!saved.succeeded) {
        eprintln("${saved.operation} failed (${saved.errorCode})")
        return 1
    }
    val read = path.readTextResult()
    if (!read.succeeded || read.text != data.toText()) return 1
    println("${read.text.size} bytes")
    return 0
}
// output:
// 4 bytes
```

### Walking a directory tree

On Linux and macOS, import `abla/fs/walk` for `Path.walk(maxDepth = -1, maxPending = 100000)`.
A walk does not support `for`. Keep it in a local and call `next()` in a
`while` loop so you can handle a failed listing separately from the end of
the walk. See [Send file names to a JSON API](../networking.md#send-file-names-to-a-json-api)
for a complete client.

The first `next()` opens the root. Each call returns a `Result<FileInfo?>`.
`Ok(null)` means the walk is finished. Every skipped subtree due to an error
has already been reported. `close()` or dropping the walk releases its handles.
Avoid `walk.next().valueOrNull()` here. It returns `null` for both a failed
listing and the end of the walk, so a tool can silently miss files.

The walk excludes the root itself and includes hidden names. It visits siblings
in byte order, entering each directory before its next sibling. For example,
`a/z` comes before `a.txt`. Call `skipChildren()` just after receiving a
directory to prune it. Depth 0 only checks the root, 1 lists direct children
and -1 requests all depths. An explicit depth cutoff is intentional pruning.
The safety limit is 256 open levels including the root.

Choose a trusted parent for the root. A root link is refused. Links below it
are entries of kind 4, even dangling ones. The walk never follows them.
A file can still change after you receive its metadata. Use
[secure handles](#listing-a-directory-with-ablafssecure) for operations that
must stay anchored to a directory. Names created after a listing may be absent.

The walker buffers sorted sibling names and identities across active directories.
`maxPending` limits the total number still waiting, including the directory
currently being listed. A wide directory can reach that limit by itself.
Names are limited to 255 bytes. A limit failure stops the walk.

Every failure has the affected path in `detail`. A metadata failure also has
the positive system error number in `status` when available.

| What to do | Codes |
|---|---|
| Call again to continue past this entry | `directory.open`, `directory.read`, `walk.stat` (including a vanished entry), `walk.changed` (replacement), `walk.cycle`, `walk.depth` (safety limit) |
| Stop. The failure repeats until close | `walk.root_open`, `walk.root_read`, `walk.root_stat`, `walk.root_link`, `walk.limit` (including invalid bounds), `walk.unsupported` (other hosts), `walk.handle`, `walk.close` |
| After explicit close, every call fails | `walk.closed` |

To stop at the first failure, propagate it with `?? return`. This example
counts regular files in a directory you pass to `countFiles`.

```text file=sample.txt
hello
```

```abla
import "abla/fs"
import "abla/fs/walk"
import "abla/io"
import "abla/result"

fun countFiles(root: Path): Result<int> {
    val walk = root.walk()
    var count = 0
    while (true) {
        val item = walk.next() ?? return
        if (item == null) return Ok<int>(count)
        if (item.isFile()) count += 1
    }
    Ok<int>(count)
}

fun main: int {
    val result = countFiles(Path("."))
    if (result is Err) {
        eprintln(result.error.detail)
        return 1
    }
    if (result.value > 0) 0 else 1
}
// exit: 0
```

For a partial report, print each failure once and continue only for the
recoverable codes. Signal an incomplete report with a nonzero exit status.

```abla
import "abla/fs"
import "abla/fs/walk"
import "abla/io"
import "abla/result"

fun main: int {
    val walk = Path(".").walk()
    var status = 0
    while (true) {
        val step = walk.next()
        if (step is Err) {
            val code = step.error.code
            eprintln("${step.error.detail}: ${step.error.message}")
            status = 1
            if (code == "directory.open" || code == "directory.read" ||
                code == "walk.stat" || code == "walk.changed" ||
                code == "walk.cycle" || code == "walk.depth") continue
            return status
        }
        val item = step.value
        if (item == null) break
        if (item.isDirectory() && item.path.name() == "build") walk.skipChildren()
        if (item.isFile()) println(item.path.text)
    }
    status
}
// exit: 0
```

### Listing a directory with `abla/fs/secure`

Use `secureDirectory(path)` when a failed scan must be distinguishable from
an empty directory. Choose a trusted parent path. The open refuses to follow
a symbolic link in the final component. Check `descriptor < 0` first on this
handle and on each file or directory you open through it. A negative descriptor
means the open failed. Its numeric value is unstable, so do not interpret it
as an error code. Calling `list` on a failed handle reports `"invalid"` and
cannot tell you why the open failed.

Save this file as `note.txt` in the directory where you run the example.

```text file=note.txt
buy milk
```

```abla
import "abla/io"
import "abla/fs/secure"

fun main: int {
    val dir = secureDirectory(".")
    if (dir.descriptor < 0) {
        println("cannot open directory")
        return 1
    }
    val scan = dir.list(10000, 255)
    if (scan.error != "") {
        println("cannot list directory: ${scan.error}")
        return 1
    }
    for (name in scan.names) {
        if (name == "note.txt") println(dir.entryKind(name))
    }
    0
}
// output:
// file
```

`list(maxEntries, maxNameBytes)` limits the number of entries and the byte
length of each name. Only use `names` when `error` is empty. Exceeding either
limit gives `"limit"`.

`dir.entryKind(name)` checks one child without following a symbolic link.
It returns `"file"` for a regular file, `"directory"`, `"symlink"`, or
`"other"` for another kind such as a pipe. It returns `"missing"` when
the child is absent and `"error"` for an invalid handle, invalid name or
other lookup failure. The child can change after the check. Open it through
`dir.openRegularFile(name)` or `dir.openDirectory(name)` and check the new
handle before using it.

### Follow an append-only log

For a regular file, `file.readChunk(4096)` advances the open handle's
offset. Check `chunk.error` first. At `chunk.eof`, wait briefly with
`sleep(50)` from `abla/process/time` and read again on the **same handle**
to pick up later appends. Reopening on every poll would replay old lines.

Keep the bytes after the last LF for the next chunk, even at EOF. A line
or a UTF-8 character can span two writes. Bound the partial line and send
complete lines through a [bounded channel](../concurrency.md#channels).
Decide whether to emit the final partial line when stopping.

This follows the open file through appends only. Replacing the path leaves
the handle on the old file, and truncation does not reset its offset.
For the current size of a [regular file](#files-ablafs), use `p.info().size`
after a successful lookup. `p.text.size` measures the path itself.

### Hash a file in chunks

For a large file use `file.readChunk(maxBytes)` with a positive limit.
Each read returns at most 65,536 bytes, possibly fewer even before EOF.
Check `error` first. Only `eof` means the digest is complete. A failed
read must never produce a hash of just the prefix.

This example reads [the file above](#listing-a-directory-with-ablafssecure)
in three-byte chunks so it takes several reads. Save `note.txt` with
one LF after `buy milk`. For a real scan use `readChunk(65536)`.

```abla
import "abla/crypto"
import "abla/fs/secure"
import "abla/io"

fun fileHash(name: string): string? {
    val dir = secureDirectory(".")
    if (dir.descriptor < 0) return null
    val file = dir.openRegularFile(name)
    if (file.descriptor < 0) return null
    val hash = sha256Stream()
    while (true) {
        val chunk = file.readChunk(3)
        if (chunk.error != "") return null
        if (chunk.eof) break
        hash.update(chunk.data)
    }
    hexEncode(hash.finish())
}

fun main {
    println("${fileHash("note.txt") == hexEncode(sha256("buy milk\n"))}")
    println("${fileHash(".") == null}")
}
// output:
// true
// true
```

For a [worker pool](../concurrency.md#closing-a-results-queue), send paths
through a bounded channel. Open the handles and start a fresh hash inside
each worker for each file. A file can be replaced between walking and
opening it. Only reopen by path in a tree whose parent directories you
trust. Bound the [walk's pending entries](#walking-a-directory-tree)
as well as the queue when scanning wide trees.

## Processes: `abla/process`

```abla
import "abla/io"
import "abla/process"
import "abla/process/environment"

fun main {
    println("${processArgumentCount()} arguments")
    println(processEnvironmentOr("ABLA_DOC_EXAMPLE_UNSET", "fallback"))
    val output = command("echo").argument("hello").argument("child").captureText()
    print(output)
    val status = command("sh").argument("-c").argument("exit 3").run()
    println("status $status")
    val start = monotonicMilliseconds()
    sleep(20)
    println("slept at least 20 ms: ${monotonicMilliseconds() - start >= 20}")
}
// output:
// 0 arguments
// fallback
// hello child
// status 3
// slept at least 20 ms: true
```

| Function | Result |
|---|---|
| `processArguments()` | a fresh `array<string>` of user arguments in order, empty when none were supplied |
| `processArgumentCount()`, `processArgument(i)` | the program's arguments, not counting the program itself. At or past the count, `processArgument(i)` gives `""`, just like an explicitly empty argument. Check the count before applying a default |
| `processExecutable()` | the program's path |
| `processEnvironment(name)` | `string?`: `null` when unset (from `abla/process/environment`) |
| `processEnvironmentOr(name, fallback)` | the value, or `fallback` |
| `command(executable)` | a `Command`, found on `PATH`; `.argument(value)` adds an argument and returns the command |
| `cmd.directory(path)` | set the child's working directory |
| `cmd.input(path)`, `cmd.output(path)`, `cmd.errors(path)` | redirect standard input, output or error to a file |
| `cmd.run()` | run it and wait; its exit status |
| `cmd.captureText()` | run it and wait; its standard output |
| `cmd.captureBoth()` | run it and capture standard output and standard error separately |
| `cmd.captureBothWithin(timeoutMilliseconds, maximumBytes)` | bound time and total captured bytes (import `abla/process/capture`) |
| `cmd.pipe(next)` | a pipeline made from snapshots of the two commands |
| `cmd.start()` | start it; a `ChildProcess`, with `stop(graceMilliseconds = 5000)` |
| `exit(code)` | end the program now (from `abla/process/exit`) |
| `panic(message)` | print the message and a stack trace, and exit with status 101 |

On Windows, file operations support long paths, but the working directory
for the current process or a child must fit in 260 UTF-16 units including
the terminating zero. A longer directory can prevent Windows from starting
children. Changing to it or starting a child there fails with `ENAMETOOLONG`
(`-36` at the system call boundary). Use an absolute file path instead.

`ablac run file.ab -- a b` passes `a` and `b` as `processArgument(0)` and
`processArgument(1)`. `processArguments()` returns `["a", "b"]` for that invocation. It leaves out
`argv[0]` because that identifies the program itself. Read it with `processExecutable()`.

A command's environment is this process's, with `environment(name, value)` set on it and
`removeEnvironment(name)` taken out of it.

### Check a command's result

An empty `captureText()` result alone cannot tell you whether the command
started. Use `captureBoth()` for a command with modest output. Check
`launchError` first. A program that ran and exited with status 127 leaves
it empty. Both streams are buffered in memory. Relative redirect paths
are resolved in the child's directory.

```abla
import "abla/process"
import "abla/io"

fun main: int {
    val r = command("echo").directory(".").argument("ready").captureBoth()
    if (r.launchError != "") {
        eprintln(r.launchError)
        return 1
    }
    if (r.status != 0) {
        eprint(r.errors)
        return 1
    }
    print(r.output)
    return 0
}
// output:
// ready
```

### Bound both output streams

On Linux, macOS and Windows, add `abla/process/capture` and `abla/result`.
`captureBothWithin` drains stdout and stderr together. The limit covers
their combined byte count. Exactly that many bytes fit. The command gets
empty standard input unless you supply `.input(path)`.

```abla
import "abla/process"
import "abla/process/capture"
import "abla/result"
import "abla/io"

fun main: int {
    val result = command("echo").argument("ok").captureBothWithin(5000, 1024)
    if (result is Err) {
        eprintln(result.error.message)
        return 1
    }
    val r = result.value
    if (r.launchError != "") {
        eprintln(r.launchError)
        return 1
    }
    print(r.output)
    return r.status
}
// output:
// ok
```

An `Ok` has the same fields as `captureBoth()`, including a launch error
or a nonzero exit status. An `Err` never returns a partial transcript.
Negative limits give `process.limit`. A zero timeout gives `process.timeout`
without starting the command. Exceeding the byte limit gives
`process.too_large`, and a capture failure gives `process.read`.

One deadline covers launch, both streams reaching EOF and the command
exiting. A descendant that keeps a pipe open can still write after its
parent exits. We wait for that output up to the deadline, then return
`process.timeout`. Synchronous OS operations such as Windows process
creation can delay the return beyond the deadline.

On timeout or overflow the caller kills the Unix process group or closes
the Windows job and collects the direct child. A Unix descendant that
leaves the group can survive. As with timed capture, Ctrl-C at the terminal
can interrupt the Unix caller without interrupting the separate child
group. On Windows the child starts suspended and joins a kill-on-close
job before running. A job setup failure is a launch error. Closing the job
also ends remaining descendants after a successful capture.

### Read lines while a command runs

On Linux, macOS and Windows, import `abla/process/lines` and `abla/result` alongside
`abla/process`. Use `cmd.startLines()` for a `Result<LineChild>`. It pipes
standard output and leaves standard error alone. A failed launch or a command
that already redirects standard output gives `process.launch`. Its `message`
and `detail` both carry the launch report from `captureBoth()`.

Have one reader and always call `child.stop()`, even after end of file.
Like `ChildProcess`, this handle has no automatic shutdown. A child blocks
if its output fills the pipe. Keep reading while you need it to make
progress. You can still stop a blocked writer.

`child.readLine(timeoutMilliseconds, maximumBytes)` returns a
`Result<string?>`. Both arguments must be non-negative (`process.limit`).
The deadline covers the whole line, including pauses between writes.
On Windows the reader checks the pipe at short intervals. The system timer
can delay a wakeup beyond the requested deadline. A descendant that keeps
stdout open can cause a timeout even after the command exits.

| Outcome | Result |
| --- | --- |
| Line, possibly empty | `Ok(text)` without the final LF or CRLF. Only content bytes count against the limit. |
| EOF | Any final unterminated line once, then `Ok(null)` on every read. |
| Deadline reached | `process.timeout`. Call again to continue the partial line. |
| Line too long or read failed | `process.too_large` or `process.read` on this and subsequent reads until stopped. |
| After stop | `process.stopped` |

`child.stop(graceMilliseconds = 5000)` returns the exit status. It collects
an exited child without sending a signal. On Linux and macOS it sends TERM to
a running child, then KILL if the grace period expires. On Windows it ends
a running child with `TerminateProcess` (exit 1). It closes the pipe without waiting
for any descendants that still hold it. Repeating the call gives the same
status. See [A small web service](../web-service.md) for a readiness check.

### Pipelines

`a.pipe(b).pipe(c)` creates a reusable `Pipeline`, connecting each stage's
standard output to the next stage's standard input. The pipeline snapshots its
commands, so later edits to a command do not change it. `pipeline.run()` waits;
`capture()` also collects the last stage's standard output; `captureBoth()`
collects that output and the combined standard error of all stages. The order
in which separate stages' error bytes arrive is unspecified. Capture buffers
the complete streams in memory.

These operations return a result with `statuses` in stage order, `status` for
the last stage, `output`, `errors`, and `launchError` (empty on successful
launch). `allSucceeded()` requires successful launch and a zero status for
every stage. A failed exec has status 127 and a nonempty `launchError`; a
program that itself exits 127 has an empty `launchError`. On Windows a failed
spawn now records 127 at the failed stage. Later stages are left unstarted
and have status -1. Signal exits use
128 plus the signal number. For example, an upstream writer terminated by
SIGPIPE after a consumer exits has status 141.

Blocking operations leave the pipeline in the caller's process group so it
can use the controlling terminal. `pipeline.start()` instead returns a
`RunningPipeline` in its own process group; `wait()` reaps its stages and
`stop(graceMilliseconds = 5000)` sends the group TERM then KILL after the
grace period. Call one of them after `start()`. Asynchronous pipelines do not
capture streams. A pipe conflicts with an explicit redirect on its connected
output or input; capturing conflicts with a redirect of that stream. Such a
conflict is reported in `launchError` before starting any stage.

### Signals: `abla/process/signal`

On Linux a downstream command such as `head` can close its pipe while
the producer is writing. The default SIGPIPE action terminates the producer
before deferred cleanup. In a single-writer filter, watch `signalPipe` before
writing. If a checked write or flush fails, consume the pending signal with
`watch.received(0)` before closing the watch. Use `writer.errorCode() == 32` (broken pipe)
to decide whether this was an expected early end. A full disk gives 28.
The signal alone does not identify which write failed. Report other failures. This
recipe requires a started Linux watch and no other writer or signal consumer.

A signal doesn't interrupt anything here: `watchSignals` blocks those named, and `received` reads them when the program
looks, so cleaning up is ordinary code. A watched signal wakes a waiting
`received` call. It does not wake a blocking `stdinLines().readLine`.
For Linux filters see [interruptible standard input](#interruptible-standard-input).
If you check the watch only between reads, Ctrl-C on idle input can leave
the program waiting for another line or EOF. Check again after reading,
before publishing a result. Children started meanwhile get signals as usual.
On Linux and macOS, a worker started with `thread` blocks HUP, INT and TERM from the start.
Watch these on the main thread. A watch in a worker alone leaves the main thread exposed,
even while it waits in `await`. Without a watch, the usual default actions still apply.

```abla
import "abla/fs"
import "abla/process"

fun main: int {
    val file = Path("/tmp/abla-signal-example")
    val watch = watchSignals([signalInterrupt, signalTerminate])
    if (!file.writeText("edited for a moment")) {
        watch.close()
        return 1
    }
    // The command's status, or 128 + the signal, once the command has been stopped.
    val status = command("true").runWatching(watch)
    file.remove()
    watch.close()
    status
}
```

`received(timeoutMilliseconds)` gives the next signal or 0; -1 waits as long as it takes. Linux uses
`signalfd` and macOS uses a kqueue adapter. Elsewhere the watch's
`started` is false and nothing is blocked.
Closing a watch restores the calling thread's previously blocked signals. Overlapping watches may close in any order;
each signal stays blocked until its last watch closes. Start and close each watch on the same thread. Watches for the
same signal compete to receive it.

## Time: `abla/process/time`

| Function | Result |
|---|---|
| `monotonicMilliseconds()`, `monotonicNanoseconds()` | a clock that never goes backwards, for measuring durations |
| `realtimeMilliseconds()`, `realtimeNanoseconds()` | wall-clock time since 1970 |
| `utcNow()` | the current date as a `UtcDate` ([dates](security-and-dates.md#dates-abladate)) |
| `sleep(milliseconds)`, `sleepNanoseconds(nanoseconds)` | pause the thread |
| `monotonicClock()` | an affine `MonotonicClock` that reuses its buffers, for hot loops |

```abla
import "abla/io"
import "abla/process/time"
import "abla/date"

fun main {
    println(utcNow().iso8601())
}
```

## Resource use: `abla/process/metrics`

What a health endpoint or a metrics exporter reports about the running
process. `abla/process` does not include it; import it on its own.

```abla
import "abla/io"
import "abla/process/metrics"
import "abla/process/time"

fun main {
    val metrics = processMetrics()
    println("resident memory read: ${metrics.residentBytes > 0}")
    println("descriptors open: ${metrics.openDescriptors >= 3}")
    println("limit read: ${metrics.maximumDescriptors != 0}")
    println("heap in use: ${processHeapBytes() > 0}")
    println("started in the past: ${metrics.startTimeMilliseconds <= realtimeMilliseconds()}")
}
// output:
// resident memory read: true
// descriptors open: true
// limit read: true
// heap in use: true
// started in the past: true
```

`processMetrics()` reads everything into a `ProcessMetrics`; each value also
has its own function, which costs one system call or `/proc` read. A value
that cannot be read is `-1`.

| Field | Function | Value |
|---|---|---|
| `cpuUserMicroseconds`, `cpuSystemMicroseconds` | `processCpuMicroseconds()` (`[user, system]`) | CPU time in user code and in the kernel (`getrusage`) |
| `residentBytes`, `virtualBytes` | `processResidentBytes()`, `processVirtualBytes()` | resident set and virtual size (Linux `/proc/self/status`, macOS `proc_pidinfo`) |
| `openDescriptors` | `processOpenDescriptors()` | open file descriptors, sockets included |
| `maximumDescriptors` | `processMaximumDescriptors()` | the soft `RLIMIT_NOFILE`, what `ulimit -n` prints; `-1` when unlimited |
| `startTimeMilliseconds` | `processStartTimeMilliseconds()` | when the process started, in Unix milliseconds |
| `heapBytes` | `processHeapBytes()` | bytes the Abla allocator holds: its own running count (the same as `memoryLiveBytes()` in `abla/memory`), so garbage not yet collected is included |
| `dataBytes` | `processDataBytes()` | the data segment (Linux `VmData`: the heap and private anonymous mappings, what Prometheus reports as `process_heap_bytes`); `-1` on macOS |

`cpuUserSeconds()`, `cpuSystemSeconds()`, `cpuSeconds()` (both together) and
`startTimeSeconds()` give the same numbers as `f64` seconds (print them with
`abla/float/text`). The Linux start time has the kernel's clock-tick
resolution (usually 10 ms); macOS's has microseconds. macOS counts a larger
virtual size than Linux for the same program, since it reserves the shared
library region in every process.
