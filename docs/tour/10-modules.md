# Modules, packages and the lockfile

A file is a module. Import the declarations you use, and optionally give the
module an alias. The main file below imports its sibling `pricing.ab` and calls
`pricing.withTax`. Copy both files into the same directory to try it.

A package uses the same import model, with a source provider such as
`github("owner/repository")`. In a package project, keep `abla.toml` and commit
`abla.lock`: the lock records immutable dependency revisions. `ablac package
install` materializes those locked packages; `ablac package update` deliberately
changes the resolution. Builds install already locked packages automatically.
An offline build cannot fetch an uncached revision. The local two-file example
needs no network dependency and no lockfile.

To add a GitHub dependency with a compiler that supports the package
commands, run `ablac package add owner/repo` in your project. It adds an
import to the entry module and updates the lock while retaining existing
pins. Use `--tag <tag>` for a specific release. Commit the import and the
lockfile together. Run `ablac package outdated` to see newer tags for
locked Git dependencies before deciding whether to update. These commands
use Git and network access for ordinary GitHub repositories.

When a directory grows, front it with an index: a file that only `export import`s
the others, so a module imports one line for the directory.

```abla fragment
// render/index.ab
export import "mesh.ab"
export import "texture.ab"
export import "camera.ab"

// game.ab
import "render/index.ab"
```

See [modules](../language.md#modules-and-imports) and [packages](../packages.md)
for manifests, resolving the initial lock, vendoring and offline builds.

[Runnable source](../../tests/cases/tour/10-modules.ab):

Save this helper as `pricing.ab`.

```abla file=pricing.ab source=../../tests/cases/tour/pricing.ab
fun withTax(price: int, percent: int): int = price + price * percent / 100
```

Save the next block as `main.ab` beside `pricing.ab`.

```abla run source=../../tests/cases/tour/10-modules.ab
import "abla/io"
import "pricing.ab" as pricing

fun main {
    println("${pricing.withTax(200, 20)}")
}
// output:
// 240
```

Run `ablac run main.ab` from the directory containing both files, or use
the playground's project link where shown.

## Move a class without changing callers

Suppose several files import `model.ab` for a class called `Ticket`. Move
the class to `ticket.ab`, along with the imports it needs. In `model.ab`,
replace the class with `export import "ticket.ab"`. Callers can still
import `model.ab`. A plain `import` makes the class available inside
`model.ab` but doesn't pass it on to those callers.

This also passes on the other public declarations in `ticket.ab`. If you
want callers to depend on that file directly, change their imports instead.
After the move, check the first unknown type or constructor before fixing
errors about missing fields. Restoring the import can clear all of them.

## When imports share a name

Two imports may expose the same name. The call checks which overload
fits its arguments. Here `describe(7)` selects the first module and
`describe("seven")` selects the second. Both modules also define `label`,
which causes no error until a call needs to choose between them.

Save these two modules beside the next example.

```abla file=describe-number.ab source=../../tests/cases/tour/describe-number.ab
fun describe(value: int): string = "number $value"
fun label(): string = "numbers"
```

```abla file=describe-text.ab source=../../tests/cases/tour/describe-text.ab
fun describe(value: string): string = "text $value"
fun label(): string = "words"
```

[Runnable source](../../tests/cases/tour/10-overloads.ab):

```abla run source=../../tests/cases/tour/10-overloads.ab
import "abla/io"
import "describe-number.ab"
import "describe-text.ab"

fun main {
    println(describe(7))
    println(describe("seven"))
}
// output:
// number 7
// text seven
```

A tie is diagnosed at the call. To select a module explicitly, give that
import an alias, such as `import "describe-number.ab" as numbers`, and
call `numbers.label()`. Use `--strict-imports=error` if you also want
unused collisions reported at the imports.

```abla error source=../../tests/cases/tour/10-ambiguous.ab
import "abla/io"
import "describe-number.ab"
import "describe-text.ab"

fun main {
    println(label())
}
// error: E_IMPORT_UNQUALIFIED_AMBIGUOUS
```

[Previous](09-sub-languages.md) · [Tour](README.md) · [Next](11-concurrency.md)
