# Text, bytes and number formatting

The built-in `string` type has `size`, byte indexing, `slice` and `+`
([language.md](../language.md#strings)). [Automatic methods](../language.md#methods-of-built-in-types-need-no-import)
such as `trim()`, `split()` and `parseInt()` need no import. Import `abla/text`
for `lines()`, `splitExact()`, `ifEmpty()`, `getOrNull()` and free functions.

| Import | What it gives you |
|---|---|
| `abla/text` | search, split, trim, replace, case, padding, joining; UTF-8 code points |
| `abla/bytes` | `ByteBuffer` for building large strings efficiently; byte slices; stable hashes |
| `abla/float/text` | `f64` to shortest text and back |

All three are pure Abla, work on every target, and work at compile time.

## Display a class as text

Give a class a `text(): string` method and declare that it implements
`Text` from `abla/text/render`. String templates and `println(value)`
both call that method. Import `abla/io` for printing ordinary strings
or a blank line. The [classes tour](../tour/04-classes.md#print-your-own-values)
shows both ways to print a point.

Run this example with `ablac run` to try the console overload directly.

```abla
import "abla/text/render"

class Tag(val name: string) : Text {
    fun text(): string = "[$name]"
}

fun main {
    println(Tag("draft"))
}
// output:
// [draft]
```

## Look up a byte by index

`text.getOrNull(i)` from `abla/text` returns the
same byte as `text[i]`, or `null` when the index is negative or at or
beyond the length. The
[checked indexing example](../tour/07-collections.md#look-up-an-index-that-may-be-missing)
looks inside a multibyte character.

## Classify ASCII bytes

The ASCII helpers in `abla/text` accept an `int` from string indexing,
a character literal such as `'F'`, or a `char`. For example, decode a
pair of hexadecimal digits without allocating a substring.

```abla
import "abla/io"
import "abla/text"

fun hexPair(text: string): int {
    if (text.size != 2) return -1
    val high = asciiHexValue(text[0])
    val low = asciiHexValue(text[1])
    if (high < 0 || low < 0) return -1
    high * 16 + low
}

fun main {
    println("${hexPair("aF")} ${hexPair("G0")}")
}
// output:
// 175 -1
```

| Function | Matches |
|---|---|
| `asciiIsDigit` | `0` through `9` |
| `asciiIsHexDigit` | A digit, `A` through `F` or `a` through `f` |
| `asciiIsUpper`, `asciiIsLower` | `A` through `Z`, or `a` through `z`, respectively |
| `asciiIsLetter`, `asciiIsAlphanumeric` | Either case of letter, or a letter or digit, respectively |
| `asciiIsWhitespace` | Space and bytes 9 through 13, as in `trim()` |

`asciiHexValue` returns 0 through 15 for a hex digit and −1 otherwise.
`asciiToUpper` and `asciiToLower` return an `int` and change only ASCII
letters. Outside ASCII all predicates return false and case conversion
preserves the input, including every byte of a multibyte UTF-8 character.

## Read lines of text

```abla
import "abla/io"
import "abla/text"

fun main {
    for (line in "one\r\n\ntwo\n".lines()) println("[$line]")
}
// output:
// [one]
// []
// [two]
```

## Reading a large simple CSV

For unquoted rows of the form `id,shop,quantity`, take just the two fields
you need. Use the [CSV reader](csv.md) if fields can be quoted or contain
commas or newlines.

```abla
import "abla/integer"
import "abla/io"
import "abla/text"

fun main {
    val input = "1,Porto,3\n2,porto,4\n3,missing\n4,extra,5,6"
    val totals = Map<string, int>()
    for (row in input.lines()) {
        val rest = row.substringAfter(",", "")
        val shop = rest.substringBefore(",").lowercase()
        val quantity = rest.substringAfter(",", "").parseInt() ?? continue
        totals.addTo(shop, quantity)
    }
    println(totals.get("porto") ?? 0)
}
// output:
// 7
```

A missing comma leaves the quantity empty. An extra comma stays in the
quantity. Both fail `parseInt()`, so the loop skips those rows.

On 180,000 rows, reading the file and summing by shop took 13.1 ms with
these slices and 25.0 ms with `row.split(",")` on one Linux x86-64
performance core. Avoiding a fields array per row cut peak memory from
41.25 to 19.25 MiB. Both versions still hold the input and its lines.

## `abla/text`: string helpers

```abla
import "abla/io"
import "abla/text"

fun main {
    val line = "  name=Ada Lovelace; role=analyst  "
    val trimmed = line.trim()
    println("[$trimmed]")
    for (field in trimmed.split("; ")) {
        val eq = field.indexOf("=")
        println("${field.slice(0, eq).uppercase()} -> ${field.slice(eq + 1)}")
    }
    println("${trimmed.startsWith("name")} ${trimmed.contains("Ada")} ${trimmed.lastIndexOf("a")}")
    println(textJoin(["a", "b", "c"], ", "))
    println("ab".repeat(3) + "|" + "7".padStart(3, "0") + "|" + "x".padEnd(3, ".") + "|")
    println("2024-01-02".replace("-", "/"))
}
// output:
// [name=Ada Lovelace; role=analyst]
// NAME -> Ada Lovelace
// ROLE -> analyst
// true true 26
// a, b, c
// ababab|007|x..|
// 2024/01/02
```

| Function | Result |
|---|---|
| `s.startsWith(prefix)`, `s.endsWith(suffix)`, `s.contains(needle)` | `bool` |
| `s.indexOf(needle, from = 0)`, `s.lastIndexOf(needle)` | byte position, or `-1` |
| `s.split(separator)` | the pieces between separators: `n` separators give `n + 1` pieces, empty ones included; an empty separator gives the whole string |
| `s.lines()` | With `abla/text`, split at LF or CRLF and keep blank lines and lone CR bytes. `"a\r\n\nb\n"` gives `["a", "", "b"]`. A final terminator adds no extra line. Empty input gives `[]`. |
| `s.splitExact(separator, count)` | the same pieces, or `null` if there are too many or too few. A count below one returns `null`. |
| `s.splitWhitespace()` | the pieces between runs of ASCII whitespace (space, bytes 9–13): a run is one separator and there are no empty pieces, so `"  a \t b\n".splitWhitespace()` is `["a", "b"]` and a blank string gives `[]`. Unicode spaces (U+00A0, U+2003 and so on) are not separators, as for `trim` |
| `textJoin(parts, separator = "")` | the parts with the separator between them |
| `parts.join(separator = "")` | the same operation as an `array<string>` method |
| `s.trim()`, `s.trimStart()`, `s.trimEnd()` | without ASCII whitespace at the ends |
| `s.ifEmpty("default")` | the fallback for a zero-byte string, otherwise `s`. The fallback argument is evaluated eagerly. |
| `s.removePrefix(p)`, `s.removeSuffix(p)` | without `p` at the start (end), or `s` itself when it is not there |
| `s.removePrefixOrNull(p)`, `s.removeSuffixOrNull(p)` | the same, or `null` when `p` is not there: `val rest = s.removePrefixOrNull("max") ?? return` |
| `s.substringBefore(sep, missing = s)`, `s.substringAfter(sep, missing = s)` | the text before (after) the first `sep`; `missing` when `sep` does not occur |
| `s.substringBeforeLast(sep, missing = s)`, `s.substringAfterLast(sep, missing = s)` | the same around the last `sep` |
| `s.splitOnce(sep)` | `Pair(before, after)` around the first `sep`, or `null`: `val (key, value) = line.splitOnce("=") ?? return` |
| `s.replace(old, replacement)` | every occurrence replaced, left to right; an empty `old` replaces nothing |
| `s.uppercase()`, `s.lowercase()` | ASCII letters mapped; other bytes unchanged |
| `s.repeat(count)` | `count` copies |
| `s.padStart(length, pad = " ")`, `s.padEnd(length, pad = " ")` | padded to `length` bytes with whole code points of `pad`, repeated; a code point that would not fit ends the padding (so the result can be up to 3 bytes short, never a half code point); a longer string is unchanged |
| `textAsciiEqualInsensitive(a, b)` | ASCII case-insensitive equality |
| `percentEncode(s, query = false)` | RFC 3986 percent encoding of the UTF-8 bytes: letters, digits and `- . _ ~` stay, every other byte is `%XX` (uppercase); with `query`, a space is `+` (a literal `+` is `%2B`) |
| `percentDecode(s, query = false)` | the text `s` stands for, or `null` for a `%` not followed by two hex digits (either case) or a result that is not valid UTF-8 (`%C0%80`, `%ED%A0%80`, a stray `%80`); bytes that are not `%` pass as they are; with `query`, `+` is a space |

Positions and lengths are in bytes, matching `size` and `slice`. Case mapping
and trimming are ASCII-only, so UTF-8 text passes through unchanged.

## Align a table

`padEnd` counts bytes. For names like Café, measure the displayed names
first, then add spaces. Show tabs and line breaks as text before measuring.
This assumes one cell per code point. Combining marks, emoji and wide
characters can break that assumption. Reject other control characters
before printing untrusted input to a terminal.

```abla
import "abla/io"
import "abla/math"
import "abla/text"

fun label(s: string): string =
    s.replace("\r", "\\r").replace("\n", "\\n").replace("\t", "\\t")

fun main {
    val names = ["Café", "Tea\nhot", "A\r\tB"]
    val units = [3, 5, 7]
    var width = 0
    for (name in names) width = max(width, label(name).codePointCount())
    for (i in 0 until names.size) {
        val text = label(names[i])
        val gap = " ".repeat(width - text.codePointCount() + 2)
        println("$text$gap${units[i]}")
    }
}
// output:
// Café      3
// Tea\nhot  5
// A\r\tB    7
```

## `abla/text`: Unicode

Strings are byte sequences. These functions read them as UTF-8, explicitly:

```abla
import "abla/io"
import "abla/text"

fun main {
    val word = "naïve"
    println("${word.size} bytes, ${word.codePointCount()} code points")
    println("${word.isValidUtf8()} ${word.codePointAt(2)} ${word.codePointSlice(1, 3)}")
    println(utf8Encode(233))
}
// output:
// 6 bytes, 5 code points
// true 239 aï
// é
```

| Function | Result |
|---|---|
| `s.isValidUtf8()` | rejects overlong encodings, surrogates, truncation and values above U+10FFFF |
| `utf8Info(s)` | `Utf8Info(valid, codePoints, errorOffset)` |
| `s.codePointCount()` | number of code points |
| `s.codePointAt(i)`, `s.codePointSlice(begin, end)` | by code-point position; a position past the end (or invalid UTF-8 before it) gives `-1` and `""` instead of panicking |
| `utf8ByteOffset(s, i)`, `utf8DecodeAt(s, offset)` | convert between code-point and byte positions; `utf8ByteOffset` is `-1` past the end (`i == codePointCount()` gives `size`) |
| `utf8Encode(scalar)` | the UTF-8 encoding of one code point; `""` for a negative value, a surrogate or one above U+10FFFF |

There are no locale-dependent operations and no large Unicode tables.

## `abla/bytes`: building strings

When you know the length and need to write by index, use `byteArray(size, fill)`.
The initial byte must be in 0 through 255. `size()` gives the length.
`get(i)` returns an unsigned byte as an `int`. `set(i, value)` and
`fill(begin, end, value)` return false without writing for an invalid byte.
Indices and ranges are checked and panic if out of bounds. The end is exclusive.
`finish()` returns all the bytes as a string and empties the array.
The bytes need not be UTF-8.

```abla
import "abla/bytes"
import "abla/io"

fun main {
    val row = byteArray(4, 255)
    row.fill(1, 3, 0)
    row.set(2, 128)
    val pixels = row.finish()
    println(pixels[2])
    println(row.size())
}
// output:
// 128
// 0
```


Concatenating in a loop copies the string each time. A `ByteBuffer` collects
pieces and joins them once:

```abla
import "abla/io"
import "abla/bytes"

fun main {
    val buffer = byteBuffer()
    buffer.appendText("id=")
    buffer.appendInt(42)
    buffer.appendText(", price=")
    buffer.appendFixed(1999, 2)
    println("${buffer.toText()} (${buffer.size()} bytes)")
}
// output:
// id=42, price=19.99 (18 bytes)
```

| Function | Effect |
|---|---|
| `byteBuffer()`, `bytes(text)` | an empty buffer, or one holding `text` |
| `appendText(text)`, `appendInt(n)`, `appendFixed(n, decimals)` | append text, an integer, or `n / 10^decimals` as a decimal |
| `appendByteValue(byte)`, `appendBuffer(other)` | append one byte, or another buffer |
| `size()`, `byteAt(i)`, `toText()` | inspect it |
| `slice(begin, end)` | a `ByteSlice` view tied to the buffer |
| `stableTextHash(text)`, `buffer.stableHash()` | a hash that is the same on every target and run |

`abla/float/text` adds `ByteBuffer.appendF64(value)`.

## `abla/float/text`: floats as text

`f64Text` writes the shortest decimal that reads back as exactly the same
value, the way JavaScript's `Number#toString` does. `f64Parse` reads decimal
text as the nearest `f64`, the way `Number()` and `JSON.parse` do. Importing
this module is also what lets a string template insert an `f64` or `f32`.
For prices that must add up exactly, see [Money in cents](numbers.md#money-in-cents).

```abla
import "abla/io"
import "abla/float/text"

fun main {
    val x = f64Parse("1.5e-7")
    println("${f64Text(x)} ${f64Text(f64Parse("0.1") + f64Parse("0.2"))} ${f64Text(1e21)}")
    val bad = f64Parse("oops")
    println("${bad != bad} ${0.25}")
}
// output:
// 1.5e-7 0.30000000000000004 1e+21
// true 0.25
```

- `f64Text` gives `"NaN"`, `"Infinity"`, `"-Infinity"`, and `"0"` for both
  zeros. Whole numbers below 2^53 print without a decimal point.
- `f64Parse` accepts `"0.1"`, `"-12"`, `"1.5e-7"`, `"1E+21"`, `".5"`, `"5."`,
  `"Infinity"` and `"-Infinity"`, and returns NaN for anything else.
  `f64ParseRange(text, begin, end)` parses part of a string.
- The results are identical at compile time and at run time, on every
  target.

### Finite readings

For a measurement, use `isFinite` from `abla/math` to reject both malformed
text (NaN) and values that overflow to infinity. This helper returns `null`
in either case.

```abla
import "abla/float/text"
import "abla/io"
import "abla/math"

fun reading(text: string): f64? {
    val value = f64Parse(text)
    if (isFinite(value)) value else null
}

fun main {
    for (text in ["12.5", "oops", "1e309"]) {
        val value = reading(text)
        if (value == null) println("invalid") else println("$value")
    }
}
// output:
// 12.5
// invalid
// invalid
```

Check the range your application accepts separately. Very small values
such as `1e-400` can round to zero, which passes `isFinite`.

## `abla/float/fixed`: a fixed number of decimals

`f64Fixed(value, decimals)` writes `value` with exactly `decimals` digits after
the point, the way JavaScript's `Number#toFixed` does: the exact binary value is
rounded and a tie goes to the larger magnitude, so `1.005` (a little below) is
`"1.00"` and `2.5` is `"3"`. `decimals` is 0 to 20 (another count is the
nearest of those). NaN, the infinities and a magnitude of `1e21` or more are
written as `f64Text` writes them; `-0.0` is `"0.00"` and a small negative is
`"-0.00"`.

```abla
import "abla/io"
import "abla/float/fixed"

fun main {
    println("${f64Fixed(3.14159, 2)} ${f64Fixed(1.005, 2)} ${f64Fixed(2.5, 0)} ${f64Fixed(-0.001, 2)} ${f64Fixed(1234.5, 3)}")
}
// output:
// 3.14 1.00 3 -0.00 1234.500
```
