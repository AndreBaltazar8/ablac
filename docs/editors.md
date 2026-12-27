# Checking a file in the editor

On save, the [Abla language server](https://github.com/AndreBaltazar8/abla-lsp)
can show conflicting borrows, reads before assignment, uses after a move and
second calls to once-only closures, even in functions you haven't called yet.
It can skip bodies that need compile-time expansion or a concrete type argument.
Run `ablac build` to check the program you ship.

See [save-time ownership checks](design/analysis-queries.md) for the editor protocol.
