# Coming from C#

## Six differences to check even if the port compiles

### 1. A task waits for you to start it

Calling a C# `async` method runs its synchronous prefix up to the first
incomplete await. An Abla [task](concurrency.md#tasks) runs none of its
body until you await it. Move work that must happen immediately outside
the task, like recording that a job was queued.

```abla
import "abla/io"

fun load(id: int): Task<int> {
    println("queued $id")
    task {
        println("running $id")
        id * id
    }
}

fun main {
    val pending = [load(3), load(1)]
    println("ready")
    for (job in move(pending)) println("done ${await job}")
}
// output:
// queued 3
// queued 1
// ready
// running 3
// done 9
// running 1
// done 1
```

Awaiting one by one is not `Task.WhenAll`. Use [threads](concurrency.md#threads)
for work that should start immediately. A task that nobody uses never runs.

### 2. String sizes and positions count bytes

In C#, `"Zürich📦".Length` is 8 UTF-16 code units and the box starts at
position 6. In Abla both `size` and `indexOf` use byte offsets. You can
pass the offset straight to `slice` on the same text. Use
[`codePointCount`](stdlib/text.md) for Unicode code points.

```abla
import "abla/io"
import "abla/text"

fun main {
    val title = "Zürich📦"
    val box = title.indexOf("📦")
    println("${title.size} $box ${title.codePointCount()}")
    println(title.slice(box))
}
// output:
// 11 7 7
// 📦
```

### 3. `int` is 64 bits

Use `i32` for the width of C#'s `int`. Both widths wrap on overflow in
ordinary addition. Use `addChecked` when overflow must be reported.

```abla
import "abla/io"

fun main {
    val wide: int = 2147483647
    val narrow: i32 = 2147483647
    println("${wide + 1} ${narrow + 1}")
}
// output:
// 2147483648 -2147483648
```

### 4. Case conversion and trimming use ASCII

A nonbreaking space (U+00A0) survives `trim()`, and `uppercase()` leaves
`é` alone. Decide which characters your keys may contain before grouping
or comparing them. Trim ordinary spaces before parsing a number.

```abla
import "abla/io"
import "abla/text"

fun main {
    val padded = " x "
    println("${padded.trim().size} ${"é".uppercase()}")
    println("${" 42 ".trim().parseInt() ?? 0}")
}
// output:
// 5 é
// 42
```

### 5. Missing JSON fields can look like explicit overrides

`asBoolean()` and `getInt` give `false` and `0` for missing fields.
When merging [JSON](json.md), use nullable reads and `??` to keep
a default. These reads also fall back on the wrong type. Validate separately
if a wrong type should reject the configuration.

```abla
import "abla/io"
import "abla/json"

fun main {
    for (text in ["{}", "{\"enabled\":false,\"delay\":0}"]) {
        val parsed = jsonParse(text)
        if (!parsed.succeeded) return
        val patch = parsed.value
        val enabled = patch.boolOrNull("enabled") ?? true
        val delay = patch.intOrNull("delay") ?? 7
        println("$enabled $delay")
    }
}
// output:
// true 7
// false 0
```

### 6. Ordinal sorting can change

C#'s `StringComparer.Ordinal` compares UTF-16 code units. It puts U+10000
before U+E000. Abla compares bytes, so valid UTF-8 strings sort in code
point order. For reports shared across systems, agree on the ordering first.

```abla
import "abla/array"
import "abla/io"

fun main {
    val labels = ["𐀀", "", "a", "Z"]
    val sorted = labels.sortedBy { x, y -> x < y }
    for (label in sorted) println("$label")
}
// output:
// Z
// a
// 
// 𐀀
```

## Short forms

Don't rely on map order after a delete in C#. Sort the keys for display.

| C# | Abla |
| --- | --- |
| `$"Hi {name}"` | `"Hi $name"` or `"Hi ${user.name}"` |
| `foreach (var n in xs)` | `for (n in xs)` |
| `n++` | `n += 1` on a `var` |
| `new List<int>()` | `val xs: array<int> = []` |
| `xs.Add(n)`, `xs.Count` | `xs.append(n)`, `xs.size` |
| `xs.Select(x => x + 1)` | `xs.mapped { x -> x + 1 }` runs immediately |
| `xs.OrderByDescending(x => x.score)` | Import [`abla/array/sort`](stdlib/arrays.md#sort-by-a-key) and use `xs.sortedByKey({ x: Row -> x.score }, descending = true)` for an array of `Row`. |
| `new Dictionary<string, int>()` | `Map<string, int>()` |
| `public int Hits { get; set; } = 0;` | A constructor parameter with a default: `class Counter(val name: string, var hits: int = 0)` |
| `n.ToString()`, `(double)n` | `"$n"`, `f64(n)` |
| `new HashSet<string>()`, `new Queue<int>()` | `set<string>()` from [`abla/collections/set`](stdlib/arrays.md#hash-sets), `deque<int>()` from `abla/collections` |
| `counts.GetValueOrDefault(key)` | `counts.get(key) ?? 0` |
| `File.ReadAllText(path)` | `Path(path).readTextResult()` from `abla/fs`, check `succeeded` |
| `File.ReadLines(path)` | [`fileLines(path)`](stdlib/system.md) from `abla/io/lines`, check the open and each read |
