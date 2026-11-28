# Migrating to v0.2.81

This page lists every change in v0.2.81 that can stop a build or change what
a program does, each with code that hits it and the fix. The
[release notes](https://github.com/AndreBaltazar8/ablac/releases) list
everything else.

| Change | What you may see | Section |
|---|---|---|
| `by lazy` values, and class bodies may now declare lazy vals | nothing breaks | [1](#1-by-lazy-and-class-bodies-may-now-declare-lazy-vals) |

## 1. `by lazy`, and class bodies may now declare lazy vals

`val name: T by lazy { body }` is new ([language.md](language.md#lazy-values-by-lazy)):
the body runs at the first read, once (also when threads read it first at
the same time), and the value is kept. It is written at top level or in a
class body, and **class bodies may now declare lazy vals**: until v0.2.80 a
class body held methods only. That is the one addition there: any other
property in a class body is still `E_PARSE_CLASS_MEMBER`.

```abla
import "abla/io"

class Request(val raw: string) {
    val words: array<string> by lazy { [raw + "-a", raw + "-b"] }
}

fun main {
    println(Request("x").words[1])
}
// output:
// x-b
```

A program that declares its own `lazy` keeps it: a top-level `by lazy` then
calls that one, as any `by` does, and the standard library's isn't loaded
(a class body's lazy property then needs it, and fails to build).
