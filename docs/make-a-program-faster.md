# Make a program faster

The ledger groups two million CSV rows by account and month. Its helpers do
two reasonable things on every row. They parse a date and format it again
to get `YYYY-MM`, and they remove the decimal point from an amount before
parsing the cents. Can we keep the checks and do less work?

## Get a baseline

Start in a compiler checkout with Node and Linux `perf` installed. Work on
a copy of the [ledger benchmark](measurements/ledger-2026-12-27.md) so you
can keep the input and both versions of the output.

```sh
work=$(mktemp -d)
cp tests/benchmarks/languages/abla/ledger.ab "$work/ledger.ab"
cp tests/benchmarks/languages/ledger.mjs "$work/generate.mjs"
cd "$work"
node --input-type=module -e 'import {generate} from "./generate.mjs"; generate("plain", false)'
ablac build ledger.ab -o before
./before ledger.csv accounts.json original
perf stat -r 5 -e instructions:u -- ./before ledger.csv accounts.json original
```

The default build is optimized. Keep it for timing. The first run warms
the file cache. Read both elapsed time and instructions from `perf stat`.
[Counting instructions](performance.md#measuring) helps distinguish less
work from a quieter machine.

## Find a place to look

Add `-g` for names and source lines. This still optimizes the program
and can change the machine code slightly. `--fast` turns off most
optimization, so leave it off.

```sh
ablac build ledger.ab -g -o profile
perf record -e cpu-clock:u --call-graph fp -- ./profile ledger.csv accounts.json debug
perf report --stdio --no-children >report
grep -E '^ *[0-9.]+%' report | head -7
```

Check the sample count printed by `perf record`. If you got only a few
dozen samples, repeat the work more times in the program and record again.
When a hot symbol looks unfamiliar, try `perf script -F +srcline` and
search the stacks for your source file, such as `ledger.ab`. For the
[allocation count](#count-what-the-loop-creates), go back to a small
batch so a collection cannot erase what you want to count.

On this run, 21% of samples landed in `__ablaRuntimeHostLazyStep`
(deferred sweeping), 18% in `CsvReader.nextRow`, 17% in `ledger.summarize`
and 13% in `__ablaRuntimeAllocateOutOfLine`. These are samples in each
function itself. Small helpers can disappear into their callers when
inlined. See [reading a profile](debugging.md#cpu-profiling-with-perf)
for stacks, runtime names and inline locations.

Allocation and sweeping together suggest looking for temporary objects
in the row loop. The profile alone can't tell us which expressions made
them. Here are the two helpers from `ledger.ab` with just their imports.

```abla file=ledger.ab
import "abla/date"
import "abla/integer"
import "abla/text"

fun cents(text: string): int? {
    val dot = text.indexOf(".")
    if (dot <= 0 || dot != text.size - 3) return null
    val start = if (text.startsWith("-")) 1 else 0
    if (dot == start) return null
    for (i in start until text.size) {
        if (i != dot && (text[i] < 48 || text[i] > 57)) return null
    }
    (text.slice(0, dot) + text.slice(dot + 1, text.size)).parseInt()
}

fun month(text: string): string? {
    if (text.size != 10) return null
    val stamp = utcIso8601Parse(text) ?? return null
    utcDate(stamp).isoDate().slice(0, 7)
}
```

## Count what the loop creates

Save this as `probe.ab` beside `ledger.ab`. Run a small batch in a fresh
process. [memoryCensus()](standard-library.md#architecture-notes) counts
blocks on the tracked heap. Subtract an empty run to take out the cost
of the measurement itself. Keep the checksum so the result gets used.

```abla run
import "ledger.ab"
import "abla/memory"
import "abla/io"

fun count(n: int): void {
    val dates = ["2024-01-01", "2024-02-29"]
    val amounts = ["1.25", "-0.09"]
    val start = memoryCensus()
    val collections = memoryHeapStat(14)
    var check = 0
    for (i in 0 until n) {
        val key = month(dates[i % 2]) ?? return
        val price = cents(amounts[i % 2]) ?? return
        check += key[6] + price
    }
    val end = memoryCensus()
    val gc = memoryHeapStat(14) - collections
    println("$n ${end.counts[1] - start.counts[1]} ${end.counts[5] - start.counts[5]} $gc $check")
}

fun main {
    count(0)
    count(1000)
}
```

```sh
ablac build probe.ab -o probe
./probe
```

```text
0 4 1 0 0
1000 2004 1001 0 107500
```

The columns are rows, byte blocks, class instances, completed collections
and checksum. If the fourth column is nonzero, reduce the batch. A
collection can remove the very objects you're counting. This technique
misses storage released between snapshots, including regions.

Subtracting gives two byte blocks and one instance per row. Running each
helper alone attributed one instance and one byte block to `month`, and
the other byte block to `cents`.

## Keep the checks and skip the round trip

Copy `ledger.ab` to `after.ab`. Replace the two functions with these,
keep the rest of the program and remove the unused `import "abla/text"`.
The two imports below are already present.

```abla file=after.ab
import "abla/date"
import "abla/integer"

fun month(text: string): string? {
    if (text.size != 10 || utcIso8601Parse(text) == null) return null
    text.slice(0, 7)
}

fun cents(text: string): int? {
    val dot = text.size - 3
    if (dot <= 0 || text[dot] != 46) return null
    val negative = text[0] == 45
    val start = if (negative) 1 else 0
    val whole = text.slice(start, dot).parseDigits() ?? return null
    val fraction = text.slice(dot + 1).parseDigits() ?? return null
    val scaled = whole.mulChecked(100) ?? return null
    if (negative) (-scaled).subChecked(fraction) else scaled.addChecked(fraction)
}
```

Only a validated ten-byte date reaches the slice, so its first seven
bytes already give the month. For cents, check the point (byte 46) and
parse both digit runs. The minus sign (45) applies even to `-0.09`.
Subtracting the fraction from the negative whole also lets the smallest
signed integer through without forming its positive magnitude.

Try boundary cases separately. Matching two reports on clean data would
miss a change in what gets rejected.

```abla run
import "after.ab"

fun main: int {
    if (month("1900-02-29") != null || month("2000-02-29") != "2000-02") return 1
    if (cents("-0.09") != -9 || cents("1.2") != null) return 1
    if (cents("92233720368547758.08") != null) return 1
    if (cents("-92233720368547758.08") == null) return 1
    0
}
// exit: 0
```

## Check the result and measure again

```sh
sed 's/"ledger.ab"/"after.ab"/' probe.ab >again.ab
ablac build again.ab -o again
./again
ablac build after.ab -o after
./after ledger.csv accounts.json changed
cmp original.json changed.json
cmp original.csv changed.csv
perf stat -r 5 -e instructions:u -- ./after ledger.csv accounts.json changed
```

The second probe printed `1000 4 1 0 107500` on its last line. The
checksum stayed the same and all three extra blocks per row disappeared.
Both comparisons passed. Here are five-run means for the full 100 MB
input on Linux, one Intel Core i9-13900K efficiency core (CPU 25),
compiler `c2138b2e1`, 2026-12-27.

| Default build | Elapsed | User instructions |
| --- | ---: | ---: |
| Original | 931 ms | 10.76 billion |
| Changed | 635 ms | 7.93 billion |

Repeating the walkthrough in a fresh directory gave 1,129 ms and
730 ms, with the same instruction counts to the precision shown.
The full program also does less parsing and formatting. The timing
includes all of those changes.

## Which expressions allocate?

To check another expression, set up its inputs before the first census,
use its result in the loop and compare with the empty run. These are
extra tracked blocks for 1,000 iterations on the same build, with no
collection. Other builds and inputs can give different counts.

| Operation | Extra blocks |
| --- | --- |
| `key = date.slice(0, 7)` on a flat date string | 0 |
| `key + text` for two nonempty strings | 1,000 byte blocks |
| `"$key:$text"` | 1,000 byte blocks |
| `"row=${i+1000}"` | 2,000 byte blocks |
| Fresh `byteBuffer()` each time | 1,000 arrays and 1,000 instances |
| `appendText` on one reused buffer, alternating `1.25` and `-0.09` | 8 byte blocks and 1 array storage block, before conversion to text |
| `map.get(key)` or updating an existing string key and reading it back | 0 |
| `map.keys()` on a two-entry map | 1,000 arrays and 1,000 array storage blocks |
| Returning alternating `int` and `null` as `int?` and using `?? -1` | 0, including zero heap boxes |
| `date.slice(0, 4).parseInt() ?? -1` | 0 |

## When to stop

Keep the simpler version if the work is rare or the difference fits
inside run-to-run variation. Stop once the program is fast enough for
the people using it.
