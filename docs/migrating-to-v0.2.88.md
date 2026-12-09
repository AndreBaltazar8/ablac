# Migrating to v0.2.88

This page is for changes in v0.2.88 that can stop a build or change what a
program does. The [release notes](https://github.com/AndreBaltazar8/ablac/releases) cover
the release. If you are coming from an older release than v0.2.86, read
[the v0.2.86 page](migrating-to-v0.2.86.md) too, and the pages before it for an
older release than v0.2.85.

| Change | What you may see | Section |
|---|---|---|
| `Text`, an interface a class implements to be written in a string template | nothing changes for a program that does not use it; the error for a class in a template has a new help line and a new editor fix | [1](#1-text-an-interface-for-string-templates) |

## 1. `Text`: an interface for string templates

A class could not be put in a template (`"${point}"` is `string.interpolation:Point`). It can now, when it
implements `Text`:

```abla fragment
import "abla/text/render"

class Point(val x: int, val y: int) : Text {
    fun text(): string = "(${x}, ${y})"
}
// "${point}" is "(1, 2)"
```

Nothing that built before changes meaning. The opt-in is the declaration: a class with a `text()` method that does not
declare `: Text` is still refused, as is a nullable (`${p ?? ...}` or check it first). If you wrote `fun P.text()` and `${p.text()}` as
the old help said, it keeps working; adding `: Text` lets you drop the `.text()`. The editor's fix on the error writes the
`: Text`, the method and the import.

- **The import is needed.** `Text` is in `abla/text/render`, not in the prelude: a name declared by a module every program loads
  would clash with any program's own `class Text`, so only the programs that ask for it load it. A program with a `Text` of its
  own is not affected.
- **A resource class can't be a `Text`**: the language does not let a resource class declare a plain interface. Write
  `${r.text()}`.
- **`println(p)` still needs `println("${p}")`.** An overload of `println` for a `Text` waits for imports that expose one name to
  overload, which is a separate change.
- Generic code can require it: `fun <T: Text> show(value: T)`. A `Text` bound is not met by `int`, `string` or the other built-in
  types.
