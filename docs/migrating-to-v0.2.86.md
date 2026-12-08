# Migrating to v0.2.86

This page is for changes in v0.2.86 that can stop a build or change what a
program does. The [release notes](https://github.com/AndreBaltazar8/ablac/releases) cover
the release. If you are coming from an older release than v0.2.85, read
[the v0.2.85 page](migrating-to-v0.2.85.md) too, and the pages before it for an
older release than v0.2.84.

| Change | What you may see | Section |
|---|---|---|
| New library functions: `filter`, `count`, `firstOrNull`, `indexOfFirst`, `sum`, `sumOf`, `maxOf`, `minOf`, `maxOfOrNull`, `minOfOrNull` on arrays (the new module `abla/array/query`) and `removePrefix`, `removeSuffix`, `substringBefore`, `substringAfter` (and `Last`), `splitOnce` on strings (`abla/text`) | the string ones build without an import; the array ones need `import "abla/array/query"`; your own extension of the same name and receiver still wins over the string ones, silently | [1](#1-library-helpers-on-arrays-and-strings) |
| A module's own declaration with the name of something two unaliased imports both expose | builds, as the language docs say; it was `E_IMPORT_UNQUALIFIED_AMBIGUOUS`; the module's own is the one used | [2](#2-a-modules-own-declaration-hides-two-unaliased-imports) |
| A subparser's handler calls `isEmpty` and the other members every program has | it builds and calls the member of the receiver's own type; it was `E_EVAL_EXPRESSION` at the call, or `string.isEmpty` and `Map.isEmpty` were `array<T>.isEmpty` there | [3](#3-a-subparsers-handler-and-the-members-of-its-receiver) |
| `--target wasm32-wasi-threads` needs Binaryen 132 or newer | `E_BUILD_WASM_OPT_VERSION` when `wasm-opt` is older, absent or prints no version; `wasm32-wasi` builds are not asked | [4](#4-the-threaded-webassembly-target-needs-binaryen-132) |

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

## 2. A module's own declaration hides two unaliased imports

When two unaliased imports expose the same name, using it is `E_IMPORT_UNQUALIFIED_AMBIGUOUS`. The language docs say that a module's own declaration of that name hides both, and now it does: `fun pick()` in your module beside two imports that each declare `pick` builds, and a call means yours (a class works the same). Nothing that built before changes meaning, since this was an error; an alias you added to get past the error stays valid, and `ablac fix` offers one alias per import for a name that is still ambiguous.

**Fix:** none needed. To use an import's declaration instead, give the import an alias and write `alias.name`.

## 3. A subparser's handler and the members of its receiver

A handler (the function a subparser runs at compile time) that called `isEmpty`, `isNotEmpty` or another member every program has failed (`E_EVAL_EXPRESSION` at the call: a build loaded those members after the program, so they had no bodies yet), or, on a `string` or a `Map`, got the one for `array<T>`: a module's declarations were told apart by name and kind only, not by receiver, so `string.isEmpty` and `Map.isEmpty` were `array<T>.isEmpty` there (and `string.f` was `int.f` in a module declaring both). They are told apart by receiver now, and a build loads the members before the program, as `--emit-llvm` did. Code that failed builds; a handler written around the wrong member (a loop that works only because the array one answered) can change what it does.

**Fix:** none needed for a handler that meant the member of its receiver's type. `ablac fix` leaves a function run at compile time (a handler, a `compile fun`, what a `#` site calls) as it is, as the analysis does not expand it.

## 4. The threaded WebAssembly target needs Binaryen 132

Only the new target `wasm32-wasi-threads` asks: a release build runs `wasm-opt --version` once and refuses a version below 132, a missing `wasm-opt` or one that prints no version, with `E_BUILD_WASM_OPT_VERSION` naming the version found, the minimum and the path. `wasm32-wasi` builds are unchanged. `nix-shell` provides the pinned Binaryen 132.

**Fix:** run the build inside `nix-shell`, or put a Binaryen 132 or newer `wasm-opt` first on `PATH`.
