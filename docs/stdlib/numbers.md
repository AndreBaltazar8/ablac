# Numbers, bits and randomness

| Import | What it gives you |
|---|---|
| `abla/core` | `int.abs`, `int.sign` |
| `abla/math` | integer `min`/`max`/`clamp`; `f64` functions and constants |
| `abla/math/v8` | the same declarations as `abla/math`, with the results of JavaScript's `Math` in V8 |
| `abla/float` | conversions between integers and floats, and float bit patterns |
| `abla/float/text` | float formatting and parsing ([text.md](text.md#ablafloattext-floats-as-text)) |
| `abla/bits` | named bit operations (`bitAnd`, `bitShiftLeft`, ...) |
| `abla/integer` | `u32.countLeadingZeros()`, `string.parseInt()` (both [automatic](../language.md#methods-of-built-in-types-need-no-import)), plus `string.parseDigits()` and checked `int` arithmetic with an explicit import |
| [`abla/uint256`](uint256.md) | unsigned 256-bit integers |
| [`abla/int256`](int256.md) | signed 256-bit integers |
| [`abla/uint128`](uint128.md) | unsigned 128-bit integers |
| [`abla/int128`](int128.md) | signed 128-bit integers |
| `abla/random` | cryptographically secure random bytes |

Integer arithmetic, widths and conversions are part of the language
([integers](../language.md#integers)). Everything here except
`abla/random` is pure arithmetic: it works on every target and gives the
same results at compile time.

## `abla/integer`
Import `abla/integer` for `a.addChecked(b)`, `a.subChecked(b)` and `a.mulChecked(b)`.
Each takes two `int` values and returns the exact result as `int?`, or `null`
if the sum, difference or product falls outside the signed 64-bit range.
See [the CSV total](csv.md#paste-csv-into-the-playground) for an example.

`text.parseInt()` returns an `int?`. It accepts an optional ASCII `+` or `-`
followed by one or more ASCII decimal digits, including leading zeros. It
returns `null` for empty text, whitespace, other characters, and values
outside the signed 64-bit `int` range. Trim explicitly first when desired:
`text.trim().parseInt()` without importing either module.
For floats, [`f64Parse`](text.md#finite-readings) returns NaN for malformed text and positive or negative infinity on overflow instead of `null`.

Import `abla/integer` for `text.parseDigits(): int?` when a setting must
contain only ASCII digits. It accepts zero and leading zeros. Empty input,
signs (even `+1` or `-0`), whitespace, other characters and values above
`9223372036854775807` return `null`. Check any narrower range separately.

```abla
import "abla/integer"
val count: int? = "-42".parseInt()
val jobs = "004".parseDigits() ?? 1
```

### Money in cents

Abla has no general exact decimal type. For prices with two decimal places,
store cents as integers. With `f64`, multiplying `0.29` by 100 gives
`28.999999999999996`. Converting that to an integer truncates it to 28 cents.

If you control the CSV format, use a `price_cents` column. Read `29` with
`parseDigits()` for a nonnegative price, or use `parseInt()` for signed
amounts such as refunds. Check for overflow when multiplying and adding.
Here three items at 29 cents plus one at 1,250 cents cost 13.37.

```abla
import "abla/bytes"
import "abla/float"
import "abla/float/text"
import "abla/integer"
import "abla/io"

fun totalCents(price: string): int? {
    val cents = price.parseDigits() ?? return null
    val subtotal = cents.mulChecked(3) ?? return null
    subtotal.addChecked(1250)
}

fun main {
    val truncated = f64ToInt(f64Parse("0.29") * 100.0)
    println("$truncated")
    val total = totalCents("29")
    if (total == null) {
        println("Invalid price or total out of range")
        return
    }
    val out = byteBuffer()
    out.appendFixed(total, 2)
    println(out.toText())
}
// output:
// 28
// 13.37
```

For a field like `12.50`, agree on the spelling first. This reader accepts
an optional `+` or `-`, one or more ASCII digits, a dot and exactly two
ASCII digits. It keeps the sign when it removes the dot, so the most
negative `int` works too. A missing digit or overflow gives `null`.

```abla
import "abla/io"
import "abla/text"

fun cents(text: string): int? {
    val dot = text.size - 3
    val start = if (text.startsWith("-") || text.startsWith("+")) 1 else 0
    if (dot <= start || text[dot] != 46) return null
    for (i in start until text.size) {
        if (i != dot && (text[i] < 48 || text[i] > 57)) return null
    }
    (text.slice(0, dot) + text.slice(dot + 1, text.size)).parseInt()
}

fun main {
    for (price in ["0.29", "-12.50", "+0.05", "12.5", "1.234", ".99",
                   "--1.00", "1.2x", "92233720368547758.07",
                   "92233720368547758.08", "-92233720368547758.08",
                   "-92233720368547758.09"]) {
        val amount = cents(price)
        if (amount == null) println("$price rejected")
        else println("$price = $amount cents")
    }
}
// output:
// 0.29 = 29 cents
// -12.50 = -1250 cents
// +0.05 = 5 cents
// 12.5 rejected
// 1.234 rejected
// .99 rejected
// --1.00 rejected
// 1.2x rejected
// 92233720368547758.07 = 9223372036854775807 cents
// 92233720368547758.08 rejected
// -92233720368547758.08 = -9223372036854775808 cents
// -92233720368547758.09 rejected
```

To print an amount as decimal text,
[`appendFixed(total, 2)`](text.md#ablabytes-building-strings) puts the point back.

### Prices typed by people

Decide which punctuation you accept before removing any of it. This
example requires two decimal places. That makes both `1,234.50` and
`1.234,50` unambiguous. It rejects `1,234` and checks the groups so a
mistyped `12,34.50` cannot silently become 1234.50.

```abla
import "abla/io"
import "abla/integer"
import "abla/text"

fun cents(raw: string): int? {
    val s = raw.trim()
    val cut = s.size - 3
    val sign = if (s.startsWith("+") || s.startsWith("-")) 1 else 0
    if (cut <= sign || (s[cut] != 46 && s[cut] != 44)) return null
    val sep = if (s[cut] == 46) "," else "."
    val parts = s.slice(sign, cut).split(sep)
    for (i in 0 until parts.size) {
        val n = parts[i].size
        if (n == 0 || (i > 0 && n != 3) || (i == 0 && parts.size > 1 && n > 3)) return null
        if (parts[i].parseDigits() == null) return null
    }
    val tail = s.slice(cut + 1)
    if (tail.parseDigits() == null) return null
    (s.slice(0, sign) + parts.join("") + tail).parseInt()
}

fun main {
    for (s in ["1,234.50", "1.234,50", "1,234", "12,34.50", "-0,05"]) {
        val n = cents(s)
        if (n == null) println("invalid")
        else println("$n cents")
    }
}
// output:
// 123450 cents
// 123450 cents
// invalid
// invalid
// -5 cents
```

### Rounding tax and splitting a bill

Choose **when** to round and **which way** to round a tie. Here the tax
applies once to the whole invoice and half a cent rounds away from zero,
including on refunds. For a whole percentage from 0 to 100, multiply the
whole units and remaining cents separately. This avoids overflowing
`n * rate` even when the tax fits. Check the final addition too.

To divide the bill, give the first few people the leftover cents.
Integer division rounds toward zero, so a refund has a negative remainder.

```abla
import "abla/integer"
import "abla/io"

fun vat(n: int, rate: int): int? {
    if (rate < 0 || rate > 100) return null
    val rest = n % 100 * rate
    val adjustment = if (rest < 0) -50 else 50
    n / 100 * rate + (rest + adjustment) / 100
}

fun gross(n: int, rate: int): int? {
    val tax = vat(n, rate) ?? return null
    n.addChecked(tax)
}

fun share(n: int, count: int, index: int): int? {
    if (index < 0 || index >= count) return null
    val r = n % count
    n / count + (if (index < r) 1 else if (index < -r) -1 else 0)
}

fun main {
    val total = gross(50, 23) ?? return
    for (i in 0 until 3) {
        val part = share(total, 3, i) ?? return
        println("$part cents")
    }
    val refund = gross(-50, 23) ?? return
    println("$refund cents refunded")
    println("overflow: ${gross(9223372036854775807, 23) == null}")
}
// output:
// 21 cents
// 21 cents
// 20 cents
// -62 cents refunded
// overflow: true
```

## `abla/math`

For `int` values use `min(length, capacity)` to cap a length,
`max(count, 0)` to keep a count nonnegative, or `clamp(value, low, high)`
to apply both bounds.

```abla
import "abla/io"
import "abla/math"
import "abla/float/text"

fun main {
    println("${min(3, 7)} ${max(3, 7)} ${clamp(15, 0, 10)}")
    println("${sqrt(2.0)} ${pow(2.0, 10.0)} ${floor(-1.5)} ${ceil(-1.5)}")
    println("${sin(mathPi / 2.0)} ${atan2(1.0, 1.0) == mathQuarterPi} ${hypot(3.0, 4.0)}")
    println("${exp(1.0) == mathE} ${log(mathE)} ${lerp(0.0, 10.0, 0.25)} ${roundEven(2.5)}")
    println("${1.0 / fmin(0.0, -0.0)} ${fmax(-1.0, 0.0 / 0.0)}")
}
// output:
// 3 7 10
// 1.4142135623730951 1024 -2 -1
// 1 true 5
// true 1 2.5 2
// -Infinity NaN
```

| Function | Notes |
|---|---|
| `min(a, b)`, `max(a, b)`, `clamp(value, minimum, maximum)` | `int` |
| `fmin`, `fmax`, `fclamp`, `fabs` | the `f64` versions; `fmin` and `fmax` are IEEE 754 minimum and maximum (NaN if either argument is NaN, and `-0.0` below `0.0`), and `fclamp(x, lo, hi)` is `fmin(fmax(x, lo), hi)`; single instructions on AArch64 and Wasm |
| `fma(x, y, z)` | `x * y + z` rounded once: the hardware's fused multiply-add on AArch64, an exact software one elsewhere (baseline x86-64, Wasm, compile time), with the same bits everywhere |
| `sqrt`, `pow(x, y)`, `exp`, `log` | `log` is the natural logarithm; all four are correctly rounded (the double nearest the exact result); `pow` follows C's special cases, so `pow(x, 0.0)` and `pow(1.0, y)` are 1 even for a quiet NaN and `pow(-1.0, ±inf)` is 1 |
| `sin`, `cos`, `tan`, `atan`, `atan2(y, x)` | radians; all five are correctly rounded, for every finite argument however large |
| `floor`, `ceil`, `trunc`, `roundEven` | `roundEven` rounds halves to even; there is no other rounding mode |
| `hypot(x, y)`, `lerp(from, to, t)` | `hypot` is correctly rounded (the double nearest the exact root), never overflows or underflows on the way, and gives infinity when either argument is infinite, even if the other is NaN |
| `isNaN`, `isFinite` | `isNaN` detects NaN alone. `isFinite` rejects both NaN and infinities. |
| `mathPi`, `mathHalfPi`, `mathQuarterPi`, `mathTau`, `mathE`, `mathLn2` | constants |

Every function above that takes `f64`s also has an `f32` overload, which a float
literal among its arguments fits (`fclamp(a, 0.0, 1.0)`). `lerp` computes in
`f32`; the rest compute through their `f64` namesake and narrow. `sqrt` and the
roundings are then correctly rounded `f32`s; the others can be a unit off in the
last place, rarely, from rounding twice. `abla/math/fast` and `abla/math/v8` have
the same overloads, over their own `f64` functions. A name with an overload is no
longer one function to `compiler.findFunction`.

The functions are implemented in Abla, so results are bit-for-bit identical
on every target and at compile time.

## `abla/math/v8`

`abla/math/v8` declares exactly what `abla/math` declares (every function with
its parameter names and types, every constant), and computes the results
Node 22's `Math` gives on x86-64: a program moves from one to the other by its
import alone. Use it where Abla code must agree with JavaScript to the bit, such
as a simulation that a browser replays in JavaScript.

```abla
import "abla/io"
import "abla/float/text"
import "abla/math" as correct
import "abla/math/v8" as v8

fun main {
    val nan = 0.0 / 0.0
    val inf = 1.0 / 0.0
    println("${correct.pow(1.0, nan)} ${v8.pow(1.0, nan)} ${correct.pow(-1.0, inf)} ${v8.pow(-1.0, inf)}")
    println("${correct.fmin(nan, 1.0)} ${v8.fmin(nan, 1.0)} ${1.0 / correct.fmin(-0.0, 0.0)} ${1.0 / v8.fmin(-0.0, 0.0)}")
    println("${correct.hypot(inf, nan)} ${v8.hypot(inf, nan)} ${v8.hypot(1e300, 1e300)}")
    println("${v8.sin(1e300)} ${v8.tan(1e10)} ${v8.pow(2.5, 3.1)}")
}
// output:
// 1 NaN 1 NaN
// NaN NaN -Infinity -Infinity
// Infinity Infinity 1.4142135623730952e+300
// -0.8178819121159085 -0.5583496378112418 17.12434728726902
```

- `sin`, `cos`, `tan`, `atan`, `atan2`, `exp`, `log` and `pow` are ports of
  V8's `src/base/ieee754.cc` (fdlibm 5.3 as V8 changed it), the argument
  reduction of huge angles included; `hypot` is V8's `Math.hypot` (scaled by
  the larger magnitude, Kahan-summed), and `fmin`/`fmax` are `Math.min` and
  `Math.max`. `sqrt`, `floor`, `ceil`, `trunc`, `fabs`, `isNaN` and `isFinite`
  are exact in both modules, and the constants are the same values.
- Where JavaScript and `abla/math` disagree, this module answers as JavaScript
  does: `pow(1, NaN)` and `pow(±1, ±inf)` are NaN, and the other functions
  round as V8's ports do rather than correctly. Both agree that `fmin` and
  `fmax` return NaN when either argument is NaN and order -0 below +0, and
  that `hypot` of an infinity and a NaN is infinity.
- The functions without a JavaScript counterpart (`min`, `max`, `clamp`,
  `fclamp`, `lerp`, `roundEven`, `fma`) are `abla/math`'s. JavaScript has no
  `Math.fma`: `fma` here is the exact IEEE fused multiply-add, rounded once, not
  a port.
- The reference is V8's code as written, as Node 22.14 (V8 12.4.254.21) runs
  it on x86-64: no fused multiply-adds, and a correctly rounded `scalbn`. Node
  and browsers on Arm64 or macOS can differ from it by 1 ulp in about 0.07–0.1%
  of results (Node 22.14: 0.070% on Linux Arm64, 0.094% on macOS Arm64, over 16
  million cases), where the C compiler fuses multiply-adds in that code or the
  C library's `scalbn` truncates `pow`'s subnormal results. V8 built with
  Chromium's configuration computes `sin` and `cos` with a port of glibc's
  instead of fdlibm's, so browsers' `Math.sin` and `Math.cos` are not these.
  A NaN's payload is not part of the contract, as JavaScript doesn't show it.
- Like `abla/math`, the module uses only `+`, `-`, `*`, `/` and exact
  operations, so native, Wasm and compile-time results are the same bits.
  Angles beyond 2^19 · pi/2 reduce through scratch arrays in a
  [region](../regions.md), so no call leaves garbage behind.

`tools/test-math-v8.sh` checks both claims: the two modules' declarations,
read from the compiler, must match, and every function's results over a
seeded set of inputs (random bit patterns, each function's branch points and
their neighbours, huge, subnormal and special arguments) must have the bits
recorded from Node 22.14 on x86-64, natively at every optimization level, as
release and development WebAssembly, and under `#` in both tiers. The harness
compares against those recorded digests, so it runs on any Node (`MATH_V8_NODE`,
else the one on `PATH`); without one the test says so and is skipped.

## `abla/math/fast`

`abla/math/fast` declares exactly what `abla/math` declares, with the results
`abla/math` gave before it became correctly rounded: fdlibm-style functions
within about 1 ulp, a fraction of the size and, for `sin`, `cos`, `tan`,
`atan2` and `hypot`, several times faster. `fmin`, `fmax` and `fclamp` follow
`abla/math`'s IEEE 754-2019 rules here too, and `fma` is the same exact one, so
switching the import changes only how the other functions round.

```abla
import "abla/io"
import "abla/math" as correct
import "abla/math/fast" as fast

fun main {
    println("${correct.sqrt(2.0) == fast.sqrt(2.0)} ${correct.fmin(0.0, -0.0) == fast.fmin(0.0, -0.0)}")
}
// true true
```

## Choosing between the three

The three modules declare the same names, so a program picks one by its import:

- `abla/math`, the default: every function correctly rounded (the double
  nearest the exact result), the same bits on every target and at compile time.
- `abla/math/v8`: JavaScript's results, bit for bit, where Abla code must agree
  with code running in a browser's or Node's `Math`.
- `abla/math/fast`: within about 1 ulp, for code where download size or speed
  matters more than the last bit (a game client, a hot inner loop); still the
  same bits on every target.

### Cost

Nanoseconds per call on an Apple M-series machine, in loops over typical
arguments, natively and as WebAssembly under Node 22. The machine was loaded
while these ran, so the WebAssembly figures are rough (some moved by 2x between
runs); the native ones hold to about 0.5 ns.

| Function | `abla/math` native | `abla/math/fast` native | `abla/math/v8` native | `abla/math` Wasm | `abla/math/fast` Wasm | `abla/math/v8` Wasm |
|---|---|---|---|---|---|---|
| `sin` | 8.0 | 3.5 | 23 | 17 | 3.7 | 15 |
| `cos` | 7.5 | 3.5 | 23 | 20 | 4.4 | 12 |
| `tan` | 37.5 | 7.5 | 36 | 65 | 12 | 23 |
| `atan2` | 11 | 6.5 | 12 | 16 | 7.9 | 22 |
| `exp` | 4.5 | 4.5 | 5.0 | 7.5 | 7.2 | 6.7 |
| `log` | 5.0 | 4.5 | 5.0 | 10 | 5.8 | 5.5 |
| `pow` | 16 | 42 | 39 | 39 | 46 | 34 |
| `hypot` | 4.0 | 1.0 | 3.5 | 17 | 2.1 | 7.4 |

A module using `sin`, `cos`, `tan`, `atan2`, `exp`, `log`, `pow`, `hypot` and
`sqrt` is 71,817 bytes of WebAssembly with `abla/math` (34,433 with brotli),
44,889 (13,473) with `abla/math/v8` and 13,257 (4,648) with `abla/math/fast`.
Correct rounding needs exact products and a test that falls back to a slower,
more precise path near a rounding boundary; WebAssembly has no fused
multiply-add, so its exact products cost several instructions each, which is
why `abla/math` is further behind there.

Pick `abla/math` unless a profile says otherwise: most code calls these
functions far less often than the table suggests, and its results are the same
everywhere. Pick `abla/math/fast` for code that calls `sin`, `cos`, `tan` or
`hypot` in a hot loop, or where a few tens of kilobytes of download matter.
Pick `abla/math/v8` only to agree with JavaScript.

## `abla/float`

`f64(n)`, `f32(n)`, `int(x)`, `u8(x)` and the other type names convert the same way, without an import ([language](../language.md#floating-point)); the functions below are the long forms and stay.

| Function | Converts |
|---|---|
| `f64FromInt(n)`, `f64ToInt(x)` | `int` and `f64` (`f64ToInt` truncates toward zero, saturates out-of-range values to the `int` limits, and gives 0 for NaN) |
| `f64ToF32(x)`, `f32ToF64(x)` | between float widths |
| `f32FromInt(n)`, `f32ToInt(x)` | `int` and `f32`: the nearest `f32` (ties to even), and toward zero with `f64ToInt`'s saturation and NaN as 0 |
| `f32FromI32`, `f32FromU32`, `f32ToI32`, `f32ToU32` | between `f32` and 32-bit integers; `f32ToI32`/`f32ToU32` truncate toward zero, saturate and give 0 for NaN, like `f64ToInt` |
| `f64ToBits(x)`, `f64FromBits(n)`, `f32ToBits(x)`, `f32FromBits(n)` | to and from IEEE bit patterns |

```abla
import "abla/io"
import "abla/float"

fun main {
    val nan = f64ToF32(0.0 / 0.0)
    val big = f64ToF32(1.0e20)
    val small = f64ToF32(-1.0e20)
    println("${f32ToI32(nan)} ${f32ToI32(big)} ${f32ToI32(small)} ${f32ToI32(f64ToF32(-7.9))}")
    println("${f32ToU32(nan)} ${f32ToU32(big)} ${f32ToU32(small)}")
}
// output:
// 0 2147483647 -2147483648 -7
// 0 4294967295 0
```

The same values come out at run time and under `#`.

## `abla/bits` and `abla/integer`

`bitAnd`, `bitOr`, `bitXor`, `bitNot`, `bitShiftLeft`, `bitShiftRight` and
`bitShiftRightUnsigned` are named forms of `&`, `|`, `^`, `~`, `<<`, `>>`
and `>>>` on `int`. `abla/integer` adds `u32.countLeadingZeros()`, which
compiles to the processor's instruction.

## `abla/random`

### Roll a die or pick an array element

Import `abla/random/integer`. A roll of `secureRandomInt(1, 6)` can give
**both 1 and 6**. Each face is equally likely. Taking a random byte
modulo 6 would favour four faces because 256 isn't divisible by 6.

```abla
import "abla/io"
import "abla/random/integer"
import "abla/result"

fun main {
    val die = secureRandomInt(1, 6)
    when (die) {
        is Ok<int> -> println("Rolled ${die.value}")
        is Err<int> -> eprintln(die.error.message)
    }
}
```

For an array, draw an index from 0 through `size - 1`. On an empty
array that's 0 through −1, so the call returns `Err` before indexing.

```abla
import "abla/io"
import "abla/random/integer"
import "abla/result"

fun pick(items: array<string>): Result<string> {
    val index = secureRandomInt(0, items.size - 1) ?? return
    Ok(items[index])
}

fun main {
    val colours = ["red", "green", "blue"]
    val colour = pick(colours)
    when (colour) {
        is Ok<string> -> println(colour.value)
        is Err<string> -> eprintln(colour.error.message)
    }
    println(pick([]).failureOrNull()?.code ?? "unexpected success")
}
```

The system's secure random source makes this suitable for secrets such
as one-time codes. On WebAssembly the host must supply secure random
bytes. Never substitute a fixed code on failure.

- Equal endpoints return that number without reading random bytes.
  Reversed endpoints give `random.range`.
- A failed read gives `random.source` with the system error in `status`.
- To avoid bias, some ranges require discarding a draw and trying again.
  After 128 consecutive rejected draws the error is `random.rejected`.

### Random bytes

```abla
import "abla/io"
import "abla/random"
import "abla/crypto"

fun main {
    val random = secureRandomBytes(16)
    if (random.succeeded) println("${random.bytes.size} bytes, ${hexEncode(random.bytes).size} hex digits")
}
// output:
// 16 bytes, 32 hex digits
```

`secureRandomBytes(count)` returns a `SecureRandomResult(bytes, succeeded,
errorCode)` with `count` bytes from the operating system's secure
generator (up to 1 MiB per call). It never falls back to a weaker source:
on failure `succeeded` is `false`. `abla/random/hosted` provides the same
function as `hostedSecureRandomBytes`. Compile-time code uses
`compilerRandomInteger` instead, which needs the `random` capability
([compile-time.md](../compile-time.md#capabilities-files-environment-processes-network)).
