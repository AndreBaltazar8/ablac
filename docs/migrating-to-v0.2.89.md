# Migrating to v0.2.89

This page is for changes in v0.2.89 that can stop a build or change what a
program does. The [release notes](https://github.com/AndreBaltazar8/ablac/releases) cover
the release. v0.2.87 was never released and v0.2.88 had no page of its own, so this one covers what
changed since [v0.2.86](migrating-to-v0.2.86.md). If you are coming from an older release, read the v0.2.86
page too, and the pages before it.

| Change | What you may see | Section |
|---|---|---|
| Two imports that expose the same name | an error only where the name is used ambiguously, at the name; functions overload across modules; `--strict-imports=error` keeps the check at the import | [1](#1-import-ambiguity-is-checked-where-a-name-is-used) |
| Generic code can compare with `<`, `>`, `<=`, `>=` through `<T: Ordered>`, and a class can be `Comparable<T>` | nothing changes for code that does not use it; a user interface named `Ordered<T>` keeps its meaning | [2](#2-generic-ordering-ordered-and-comparable) |
| `Text`, an interface a class implements to be written in a string template | nothing changes for a program that does not use it; the error for a class in a template has a new help line and a new editor fix | [3](#3-text-an-interface-for-string-templates) |
| An empty `[]` local takes its element type from its first `append` | its elements read, loop and map with that type; a value of another type appended after the first is `append.value` (it built before) | [4](#4-an-empty--local-takes-its-element-type-from-its-first-append) |
| `removePrefixOrNull` and `removeSuffixOrNull` join the prelude (42 names) | your own extension of the same name and receiver still wins, silently | [5](#5-two-more-prelude-names) |

## 1. Import ambiguity is checked where a name is used

The compiler resolves an unqualified name where it is used. Importing two modules with
overlapping names is allowed: before, the overlap itself was `E_IMPORT_UNQUALIFIED_AMBIGUOUS` at the import,
used or not. Now:

- Functions that share a name overload across imports, and a call's argument list decides which declaration it
  uses. The same rules apply to names passed on by `export import`; an imported module's own declaration of a
  name hides what it passes on under that name.
- A type annotation considers type declarations and a call considers callable declarations.
- A use with equally good candidates from different modules is `E_IMPORT_UNQUALIFIED_AMBIGUOUS` at the name,
  and the diagnostic names the modules (reported once, not for every occurrence).
- Local bindings and the importing module's own declarations still hide imported ones, as in v0.2.86.

Nothing that built before changes meaning: a program that two imports made ambiguous was an error, and either still
is, at the use, or now builds because the arguments choose. Existing import aliases still select the same modules.

**Fix:** none needed for code that built. If a use reports `E_IMPORT_UNQUALIFIED_AMBIGUOUS`, give the intended import an
alias and qualify the name through it (`ablac fix` offers the alias). A script that relied on rejecting overlapping
imports before any use can pass `--strict-imports=error` to keep that check at the import.

## 2. Generic ordering: `Ordered` and `Comparable`

When copies of a generic function differ only in which orderable type they compare, put the comparison in one
`<T: Ordered>` function; callers keep passing the same arguments. Numeric scalars, `char`, strings and nominal types over
those scalars are `Ordered`, with byte order for strings and the usual floating-point rules for NaN and signed zero. A
function that orders values by a caller-supplied key or comparator can keep that API when it needs a different order at
each call site.

For a class with a natural order, import `abla/order` and implement `Comparable<Self>`, using the class name in place of
`Self`. `compareTo(other)` returns a negative value, zero or a positive value; return zero for an ordering tie (equality
still follows the class's usual rules), and use relational tests in a numeric `compareTo` when subtracting keys could
overflow. A class that is `Comparable` over its own type is `Ordered`, and `<`, `>`, `<=` and `>=` compare
`left.compareTo(right)` with zero, the operands evaluated once, left to right. Use `<T: Comparable<T>>` when the body
calls `compareTo` itself.

Existing user interfaces named `Ordered<T>` preserve their meaning. See
[Generic ordering](language.md#generic-ordering).

**Fix:** none needed. To replace copies of one comparison, write it once with `<T: Ordered>`.

## 3. `Text`: an interface for string templates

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
- **`println(p)` and `print(p)` accept a `Text`** with `import "abla/text/render"`. Import `"abla/io"` for strings or a call to `println()`.
- Generic code can require it: `fun <T: Text> show(value: T)`. A `Text` bound is not met by `int`, `string` or the other built-in
  types.

**Fix:** none needed.

## 4. An empty `[]` local takes its element type from its first `append`

`val out = []` followed by `out.append("x")` is now an `array<string>`, as a `Map()` local takes its types from its first
`set`: the elements read, loop and map with that type from there on (`out[0]`, `for (x in out)`, `out.mapped { ... }`). Before,
only `size` and `append` worked on it, so the type had to be written out; writing it out still works.

What can change: a value of another type appended after the first one is now `append.value`. A program that did that built
before and held whatever it was given (`val out = []; out.append(1); out.append("two")`). A read before the first append, or in
a lambda made before it, still has no element type, and a first append of `null` or `[]` gives no type.

**Fix:** for the `append.value` error, give the array the type you meant: `val out: array<string> = []`, or an interface
type if the elements are of different classes.

## 5. Two more prelude names

`removePrefixOrNull(prefix)` and `removeSuffixOrNull(suffix)` on `string` resolve without an import: they return the rest, or
`null` when the text does not start (end) with it. The prelude is 42 names, up from 40 ([the v0.2.86 page](migrating-to-v0.2.86.md#1-library-helpers-on-arrays-and-strings)).
Your own extension of the same name and receiver still wins, silently; one with other parameter types is an overload and both
stay.

**Fix:** none needed.
