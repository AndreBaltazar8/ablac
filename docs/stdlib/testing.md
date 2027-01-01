# Testing: `abla/test` and `ablac test`

A test is an ordinary program. `ablac test` builds and runs each test and
summarizes the results. A program passes if it exits successfully and no
`abla/test` check failed. Programs that use only exit codes work too.

Save this as `first.test.ab` in an empty directory and run
`ablac test first.test.ab`. After the three checks you should see
`PASS first.test.ab` and `1 passed, 0 failed`. To run all the tests in
that directory, use `ablac test .`. It selects direct children ending
in `test.ab`. A file named `checks.ab` runs only when you name it.

```abla
import "abla/test"
import "abla/text"

fun main: int {
    expectEqual(1 + 1, 2, "addition")
    expectEqual("rocket".slice(0, 3), "roc", "slice")
    expect("rocket".startsWith("roc"), "startsWith")
    testsPassed()
}
// output:
// 3 checks, 0 failed
```

| Function | Effect |
|---|---|
| `expect(condition, label)` | records a Boolean check and returns whether it held |
| `expectEqual(actual, expected, label)` | compares `int`, `string`, `bool` or `f64` values and shows both values on failure |
| `testsPassed()` | prints the check totals and returns `0` when every check held, or `1` otherwise |

Each check returns whether it held. A failing check lets the program
continue so one run reports every failure. `ablac test` fails the file once
if any check failed, even when `main` returns zero or omits `testsPassed()`.
The runner shows the program's own nonzero status in the `FAIL` line and
exits 1 for a failed suite. Return `testsPassed()` for the
check summary and to signal failure when running the program directly.

For an `int?`, choose a fallback outside the valid range before comparing
with an `int`. The [stock test](../web-service.md#test-a-handler-without-a-socket)
uses `-1` for a missing count. If every integer is valid, check for null
separately before comparing the value.

## Run one test on save

`ablac test` selects whole files. To run just one check, put it in its own
file. Save this as `zero.test.ab` and run `ablac test zero.test.ab --fast`.

```abla
import "abla/test"

fun doubleIt(n: int): int = n * 2

fun main: int {
    expectEqual(doubleIt(0), 0, "zero")
    testsPassed()
}
// output:
// 1 check, 0 failed
```

Run `ablac test zero.test.ab --watch --fast` and change the expected
answer to 1. Save to see the failure, then put 0 back and save again.
In a project, import the function under test instead of defining it here.
The [watcher](../toolchain.md) also reruns the test when an imported
module changes. A fixture read at runtime needs a manual rerun.

## Reproduce an intermittent failure

Run `ablac test first.test.ab --repeat 20`. Each selected file is built
once and run in a fresh process up to 20 times before the next file. The
first failed run stops the suite and reports its number and how many passed.
A timeout applies separately to each run. Files on disk persist between runs.

Include the input in the check label, for example
`expectEqual(bucket(ms), expected, "bucket ms=$ms")`. When a clock or a
random choice triggers a failure, try that exact input again in a fixed test.

## Read a failure location

Direct calls include the caller's file and the
one-based line number. The label is optional. Calls through function values
still record the check and report its label or values.

Save this as `checks.ab` and run `ablac test checks.ab`. The second check
still runs, and the program exits with status 1.

```abla
import "abla/test"

fun main: int {
    expectEqual(2 + 2, 5, "arithmetic")
    expect(true)
    testsPassed()
}
// exit: 1
```

The first line below shows the failure. The path may include the
directory from which you ran the test.

```text
$ ablac test checks.ab
FAIL checks.ab:4: arithmetic: expected 5, got 4
2 checks, 1 failed
FAIL checks.ab (exit 1)
0 passed, 1 failed
```

## Rerun one failure

Select a file by path. For `FAIL tests/age.test.ab:6: adult: expected 300, got 150`,
run `ablac test tests/age.test.ab` from the same directory. Open line 6 to
find the check. The runner runs the whole file. Neither the line number
nor the label (`adult`) is a filter. Pass several paths to run a subset.

| What you see | What to do next |
|---|---|
| A failed check | Read the expected and actual values. Check the order in `expectEqual(actual, expected)`. |
| A panic with an executable path | On Linux or macOS, rerun the file with `--fast`. Look for `-->` below the stack for the first project line the runner could resolve. |
| No progress | Run `ablac test -v --timeout 10 tests`. The last `RUN` names the active file. |

For a wrong value, [debug the test](../debugging.md) as an ordinary
program. For example, run
`ablac build tests/age.test.ab --fast -g -o build/age`
and run `gdb -q build/age -ex 'directory tests'` from the project root.
This keeps relative fixture paths working. Set a breakpoint on the line
that uses the suspect value and type `run`.

## Running a suite

If tests import only the router, they can pass while server startup fails
to compile. [Check the application entry too](#check-the-application-as-well-as-the-tests).

`ablac test` builds each file (into `build/abla-test/`), runs it, prints
`PASS <file>` or `FAIL <file> (exit <status>)`, and ends with a summary. Its
exit status is 1 when any program failed, even if a line such as
`FAIL tests/bounds.test.ab (exit 101)` shows a different status for the
test process. The summary counts files, while `testsPassed()` counts checks.
An empty selection exits 2.
Use `--offline` to install locked
packages from local copies only. Unknown options exit 2 before installation
or testing. For a file name starting with a dash, put `./` before it.
The runner accepts `--no-cache` and `--cache-dir <dir>` like `ablac build`.

For a directory, the runner selects only direct children whose names end in `test.ab`.
It warns about nested tests and shows how to run them. To include a second
directory, pass both explicitly, as in `ablac test tests tests/integration`.
It lists up to five other regular `.ab` files in that directory with a
top-level `fun main`, even if they just return an exit code. This note
doesn't affect the result. Run a skipped file by name, e.g.
`ablac test tests/greeting.ab`, or rename it to `greeting.test.ab`.

Test programs are built with the `--o1` profile (inlining and local
cleanup), since a suite's time is mostly its tests running; `--fast` builds them
with the development profile, for tests that run for less time than their build
takes.

Several files build as few programs as possible, so the modules they share
are compiled once rather than once per test. A generated program imports each
file under an alias (so files may reuse names such as `main` or a helper's)
and uses a numeric argument to select one test per process. Each test's
globals start fresh and its crash or exit status is its own, exactly as
when it is built alone. Files that declare the same extension member,
`extend` conformance or extern go to separate programs, and so do files whose
imports would bring two declarations of one name into a program: two modules
that each declare a public `ApiResult` (or the same extension member), one
imported by some tests and the other by others. Overloads (the same function
name with other parameter types) and private names don't keep files apart. A
file whose build fails (or whose imports do) is built and run on its own,
which reports its errors; the others still share their program. `--each`
builds every file on its own; `-v` prints how many programs the files make
(and how many modules were read to tell) and lists which files share one.
It prints `RUN <file>` immediately before each program starts, so you can
see which test is still running.

`ablac test -v --timeout 30 tests` gives each test file 30 seconds
to run, excluding the build. Choose a positive whole number of seconds.
There is no deadline by default.

On expiry the runner sends TERM to the test's process group, then KILL
after one second. It prints `FAIL tests/slow.test.ab (timeout after 30s)`,
counts one failure and continues with the next file. A run with a timeout
exits 1. With `--watch` the run fails and the watcher waits for edits.

Timed tests inherit standard input and run in a separate session. The
terminal's foreground group stays with the runner. Interrupting the runner
or hanging up also stops the test group. A descendant that leaves the group
(for example with `setsid`) is outside this guarantee. The runner does not
wait for such a descendant to close its inherited stderr pipe.

On Windows there is no TERM: on expiry the test and everything it started
end at once. They also end when the runner does, and whatever a timed test
left running ends when the test does.

## Reading a fixture

Run `ablac test tests` from the project root. A test inherits the directory
where you started the runner. A relative path like `tests/fixtures/name.txt`
starts there, even when the test itself is in `tests/`.

Save this as `tests/fixtures/name.txt`.

```text file=tests/fixtures/name.txt
Ada
```

In `tests/name.test.ab`, check the read before comparing the text.
`readText()` alone would give the same empty string for a missing file
and an empty one.

```abla
import "abla/fs"
import "abla/test"
import "abla/text"

fun main: int {
    val file = path("tests/fixtures/name.txt")
    val read = file.readTextResult()
    if (expect(read.succeeded, "${file.text} (error ${read.errorCode})")) {
        expectEqual(read.text.trim(), "Ada", "fixture name")
    }
    testsPassed()
}
// output:
// 2 checks, 0 failed
```

## Give a test a private directory

For a test that writes files, create a fresh directory per run. Save this
as `tests/save.test.ab`. Refuse an unset or empty path before writing.

```abla run driver=private-dir
import "abla/fs"
import "abla/process/environment"
import "abla/test"

fun main: int {
    val dir = processEnvironment("TEST_DIR")
    if (dir == null || dir == "") return 2
    val file = Path("$dir/note.txt")
    val saved = file.writeTextAtomicResult("Ada")
    if (expect(saved.succeeded, saved.errorMessage())) {
        expectEqual(file.readText(), "Ada", "saved name")
    }
    testsPassed()
}
// output:
// 2 checks, 0 failed
```

Run from the project root with `sh test.sh` on Linux or macOS. If the test
starts your service, build it first so a failed build stops the script.
The shell removes the known file and then the directory even if the test
fails. An unexpected file makes `rmdir` complain instead of deleting it.

```sh
# test.sh
set -eu
# For a service, put ablac build api.ab --fast -o api here.
TEST_DIR=$(mktemp -d)
export TEST_DIR
trap 'rm -f "$TEST_DIR/note.txt"; rmdir "$TEST_DIR"' EXIT
ablac test tests
```

## Test across files

Each test imports the declarations it names. Here the test can pass the
result of `sample()` to `total` without spelling its type. To call `net`
itself the test needs the second import, even though `bill.ab` already
imports `prices.ab`. Save these files together and run `ablac test bill.test.ab`.

```abla file=prices.ab
// prices.ab
class Item(val cents: int, val count: int)

fun net(item: Item): int = item.cents * item.count
```

```abla file=bill.ab
// bill.ab
import "./prices.ab"

fun sample(): Item = Item(105, 2)
fun total(item: Item): int = net(item) + 10
```

```abla
// bill.test.ab
import "./bill.ab"
import "./prices.ab"
import "abla/test"

fun main: int {
    val item = sample()
    expectEqual(total(item), 220, "with delivery")
    expectEqual(net(item), 210, "before delivery")
    testsPassed()
}
// output:
// 2 checks, 0 failed
```

For a library's public API, [test through its entry](../library-author.md#test-the-public-entry)
instead. Use `export import` there for modules that callers should see.

## Check the application as well as the tests

`ablac test tests` builds the test files and their imports. If a test imports
`booking.ab` directly, it can still pass after you accidentally remove the
import from `src/main.ab`. Build the project entry in CI to catch that error.
During development, run `ablac check --project . && ablac test tests --fast`
to check both after an edit. In CI the build already reports everything `check` does.
An unchanged build can reuse a cached executable.
Even a one-line change to a return value can require optimizing the program
again in the default build.

For a project with a lock file and all dependencies already cached, run
these commands from the project root and stop at the first failure.

```sh
set -e
ablac package install --offline
ablac build --project . --offline
ablac test tests --offline
ablac fmt --check src tests
ablac fix --check src tests
```

On a fresh machine, omit `--offline` to allow downloads. Skip the install
step if the project has no packages. `fix --check` leaves files unchanged.
It exits 1 for applicable fixes and 2 if it could not check every selected
file, even when it also found fixes.
