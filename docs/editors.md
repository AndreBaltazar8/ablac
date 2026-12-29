# Checking a file in the editor

On save, the [Abla language server](https://github.com/AndreBaltazar8/abla-lsp)
can show conflicting borrows, reads before assignment, uses after a move and
second calls to once-only closures, even in functions you haven't called yet.
It can skip bodies that need compile-time expansion or a concrete type argument.
Run `ablac build` to check the program you ship.

See [save-time ownership checks](design/analysis-queries.md) for the editor protocol.

## Rename a function across files

Use **Rename Symbol** on the declaration in your editor. For a terminal
preview, the separate [abla-refactor tool](https://github.com/AndreBaltazar8/abla-lsp)
can find calls in other files too. From the project root, for a function
named `doubleIt` in `src/actions.ab`, run
`abla-refactor rename src/actions.ab#doubleIt twice`.

Read the diff. Check the declaration, route registration and tests.
A route string such as `"/double"` should stay unchanged. Repeat the command
with `--apply` to write the changes. Then [format](formatter.md) with
`ablac fmt src tests`, run `ablac test tests` and build the entry with
`ablac build --project .`.
