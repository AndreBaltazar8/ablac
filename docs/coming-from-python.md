# Coming from Python

Three small scripts illustrate where a direct translation can change the
answer even when it compiles.

## Group a CSV report

A [CSV](stdlib/csv.md) row is an array. With a header, look up each column
once with `csvColumnIndex(table.header, "region")`. Use `map.get(key) ?? 0`
for a missing count and `map.set(key, value)` to update it. An Abla `int`
has 64 bits. Ordinary addition wraps on overflow, so check the sum with
`addChecked` when reporting totals.

`padEnd` and `padStart` measure bytes. For Python's `f"{name:<8}"`, add the
difference between bytes and Unicode code points to the requested width.
Neither count tells you how many columns a terminal uses for every glyph.

```abla
import "abla/csv"
import "abla/integer"
import "abla/io"
import "abla/result"
import "abla/text"

fun main: int {
    val table = csvRows("units,region\n2,Évora\n3,Évora", header = true).unwrap()
    val key = csvColumnIndex(table.header, "region").unwrap()
    val units = csvColumnIndex(table.header, "units").unwrap()
    val totals = Map<string, int>()
    for (row in table.rows) {
        val name = row[key].trim()
        val n = row[units].parseInt() ?? return 1
        val total = (totals.get(name) ?? 0).addChecked(n) ?? return 1
        totals.set(name, total)
    }
    for (name in totals.keys().sorted()) {
        val width = 8 + name.size - name.codePointCount()
        println("${name.padEnd(width)}|${totals.get(name) ?? 0}")
    }
    0
}
// output:
// Évora   |5
```

Here the CSV and header are fixed. For user input handle each `Err` from
the reader and column lookup. `trim()` strips ASCII whitespace. A nonbreaking
space stays in the key.

### Group values under a key

Python’s `groups.setdefault(key, []).append(path)` inserts the list on a
miss. In Abla, `groups.get(key) ?? []` only supplies a fallback. Appending
to that temporary array leaves the map empty. Insert first, then read the
stored array. An existing group keeps its earlier paths.

```abla
import "abla/io"

fun main {
    val groups = Map<string, array<string>>()
    val key = "txt"
    for (path in ["a.txt", "b.txt"]) {
        if (!groups.has(key)) groups.set(key, [])
        val paths = groups.get(key) ?? return
        paths.append(path)
    }
    val saved = groups.get(key) ?? return
    println("${saved.size}")
}
// output:
// 2
```

For Python’s `sorted(rows, key=...)`, import [`abla/array/sort`](stdlib/arrays.md#sort-by-a-key)
and use `rows.sortedByKey { r -> r.name }`.

## Calculate a statistic

**`//` starts a comment.** The line `val mid = n // 2` assigns all of `n`.
For a nonnegative count use `n / 2`. Integer division truncates toward
zero. Python's floor division rounds down, and Python's remainder has the
sign of the divisor. For a positive divisor and a negative remainder,
subtract one from the quotient and add the divisor to the remainder.

For a mean, convert to `f64` before dividing. Python's fixed precision
format rounds exact ties to even (`0.125` becomes `0.12` at two places).
Abla's `f64Fixed` rounds ties away from zero. For rounding to a whole
number with ties to even, use `roundEven` from `abla/math`.

```abla
import "abla/array/query"
import "abla/float/fixed"
import "abla/io"

fun main {
    val n = -5
    val d = 2
    val r = n % d
    println("${n / d} $r")
    val adjust = if (r < 0) 1 else 0
    println("${n / d - adjust} ${r + adjust * d}")

    val readings = [1, 0, 0, 0, 0, 0, 0, 0]
    val mean = f64(readings.sum()) / f64(readings.size)
    println(f64Fixed(mean, 2))
}
// output:
// -2 -1
// -3 1
// 0.13
```

For a comprehension such as `[x * 2 for x in xs if x > 0]`, use
`xs.filter { x -> x > 0 }.mapped { x -> x * 2 }`. A single loop avoids
building the intermediate array. Indices start at zero. Check for an empty
array before reading `xs[xs.size - 1]`. A negative index panics. Import `abla/array/slice` to
copy `xs[1:3]` with `xs.slice(1, 3)` or `xs[1:]` with `xs.slice(1)`.
Out-of-range offsets panic instead of being clipped.
For [text](stdlib/text.md), `slice(1)` copies the bytes from offset 1 to the end,
`slice(1, 3)` copies bytes 1 and 2, and
`codePointSlice(1, 3)` copies Unicode code points.

## Find TODO lines in a directory tree

On Linux and macOS, use [`Path.walk()`](stdlib/system.md#walking-a-directory-tree)
for the recursive part of `Path.rglob("*.md")`. This example visits siblings
in byte order, skips links and stops on a failed listing or read. It creates
a sample tree in the current directory. For an existing tree call `report`
with its path instead. `for (i, line in lines)` supplies the zero-based index
like `enumerate`. `lines()` splits on LF and CRLF, keeping isolated CR.

```abla
import "abla/fs"
import "abla/fs/walk"
import "abla/io"
import "abla/result"
import "abla/text"

fun report(root: Path): int {
    val walk = root.walk()
    while (true) {
        val step = walk.next()
        if (step is Err) {
            eprintln("${step.error.detail}: ${step.error.message}")
            return 1
        }
        val info = step.value
        if (info == null) break
        if (!info.isFile() || !info.path.name().endsWith(".md")) continue
        val file = info.path.text
        val read = info.path.readTextResult()
        if (!read.succeeded) return 1
        for (i, line in read.text.lines()) {
            if (line.contains("TODO")) println("$file:${i + 1}: ${line.trim()}")
        }
    }
    0
}

fun main: int {
    val root = Path("sample-notes")
    if (root.linkInfo().exists()) return 1
    val folder = root.child("docs")
    folder.createDirectories()
    if (!folder.child("plan.md").writeText("Plan\n  TODO: review\n")) return 1
    if (!root.child("skip.txt").writeText("TODO: ignored")) return 1
    val status = report(root)
    root.removeTree()
    status
}
// output:
// sample-notes/docs/plan.md:2: TODO: review
```

See [Command lines](stdlib/args.md) for parsing arguments and
[Files](stdlib/system.md) for checked, line-by-line input for larger files.
