# Migrating to v0.2.85

This page is for changes in v0.2.85 that can stop a build or change what a
program does. More are added as they land, so it isn't a complete list yet.
The [release notes](https://github.com/AndreBaltazar8/ablac/releases) cover
the release. If you are coming from an older release than v0.2.84, read
[the v0.2.83 page](migrating-to-v0.2.83.md) too (v0.2.83 was tagged but never
published; its changes are in v0.2.84), and the pages before it for an older
release than v0.2.82.

| Change | What you may see | Section |
|---|---|---|
| Something after the expression of a one-line `fun`, `val` or `var` declaration, on its line | `E_PARSE_STATEMENT_SEPARATOR` for text that was skipped without a word | [1](#1-text-after-the-expression-of-a-declaration) |

## 1. Text after the expression of a declaration

The rest of the line after the value of a `fun f() = value`, `val x = value` or `var x = value` was skipped without a word: `fun main(): int = 0 "open` and
`fun main(): int = 0 )` built. It is now `E_PARSE_STATEMENT_SEPARATOR` (`expected a newline, `;`, or `}` after statement`), as it was for a statement in a block. A program
that built with such text had it ignored: the line was written with a typo, or with something that never ran.

**Fix:** delete the text, or put it on a new line (or after a `;`) as its own declaration or statement.
