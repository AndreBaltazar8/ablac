# Migrating to v0.2.83

This page is for changes in v0.2.83 that can stop a build or change what a
program does. More are added as they land, so it isn't a complete list yet.
The [release notes](https://github.com/AndreBaltazar8/ablac/releases) cover
the release. If you are coming from an older release than v0.2.82, read
[the v0.2.82 page](migrating-to-v0.2.82.md) too.

| Change | What you may see | Section |
|---|---|---|
| `val (a, b) = value` destructures a class; `abla/tuple` has `Pair` and `Triple`; `abla/map` has `MapEntry` and `Map.entries()` | nothing breaks for a program that does not use them; a program that imports `abla/map` and has its own `entries` extension on a `Map` may call the library's instead | [1](#1-destructuring-pair-triple-and-mapentry) |

## 1. Destructuring, Pair, Triple and MapEntry

`val (a, b) = value` and `for ((a, b) in values)` read the fields of a class's primary constructor in order
([language.md](language.md#destructuring)). A `(` after `val` or `var` was a parse error before, so no existing program changes meaning.

The standard library gains three classes and a method:

- `abla/tuple`: `Pair<A, B>` and `Triple<A, B, C>`.
- `abla/map`: `MapEntry<K, V>` and `Map<K, V>.entries(): array<MapEntry<K, V>>`.

**What may break.** A program that imports `abla/map` and declares its own extension `entries` on a `Map` (to list the keys with their values) may
have a call of it resolved to the library's `entries()`, whose result is an `array<MapEntry<K, V>>`: a type error where the result is used. **Fix:** use
the library's (`for ((key, value) in map.entries())`), or rename yours. A program's own class named `Pair`, `Triple` or `MapEntry` is not affected: its
own declaration is the one its code names, also when it imports `abla/tuple` or `abla/map`. A program that imports neither module is unchanged.
