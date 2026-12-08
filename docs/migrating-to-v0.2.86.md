# Migrating to v0.2.86

This page is for changes in v0.2.86 that can stop a build or change what a
program does. More are added as they land, so it isn't a complete list yet.
The [release notes](https://github.com/AndreBaltazar8/ablac/releases) cover
the release. If you are coming from an older release than v0.2.85, read
[the v0.2.85 page](migrating-to-v0.2.85.md) too, and the pages before it for an
older release than v0.2.84.

| Change | What you may see | Section |
|---|---|---|
| New library functions: `filter`, `count`, `firstOrNull`, `indexOfFirst`, `sum`, `sumOf`, `maxOf`, `minOf`, `maxOfOrNull`, `minOfOrNull` on arrays (the new module `abla/array/query`) and `removePrefix`, `removeSuffix`, `substringBefore`, `substringAfter` (and `Last`), `splitOnce` on strings (`abla/text`) | the string ones build without an import; the array ones need `import "abla/array/query"`; your own extension of the same name and receiver still wins over the string ones, silently | [1](#1-library-helpers-on-arrays-and-strings) |

## 1. Library helpers on arrays and strings

The new module `abla/array/query` has `filter`, `count`, `firstOrNull`, `indexOfFirst`, `sum` (of an `array<int>` or `array<f64>`), `sumOf`, `maxOf`, `minOf`, `maxOfOrNull` and
`minOfOrNull`; `abla/text` gains `removePrefix`, `removeSuffix`, `substringBefore`, `substringAfter`, `substringBeforeLast`, `substringAfterLast` and `splitOnce`. Nothing that built
before stops building, and these can change:

- **The text ones need no import**, like the other extension functions on built-in types ([the v0.2.85 page](migrating-to-v0.2.85.md#3-library-extension-functions-on-built-in-types-need-no-import)),
  which makes the prelude 40 names, up from 33. Your own extension of the same name and receiver wins, silently, as there; one with other parameter types is an overload and both stay.
- **The array ones need `import "abla/array/query"`**: a call without it is `method.unknown` and the help names the import. `sumOf`, `maxOf` and `minOf` take a block that returns
  an `int`; for floats and strings write a loop for now (`sum()` does take an `array<f64>`). They are meant to become one generic function each, once the language has an `Ordered`
  bound, which will accept every program that uses them today.
- **`filter` needs copyable elements** (numbers, strings, classes of plain fields; not a resource or a generic class's instance): build the result in a loop for those.

**Fix:** none needed. To use the array helpers, add the import.
