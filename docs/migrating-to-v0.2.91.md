# Migrating to v0.2.91

If you are upgrading from v0.2.89 or earlier, also read the
[v0.2.90 migration guide](migrating-to-v0.2.90.md).

## Rebuild output generated from generic integer stores

The compile-time interpreter now uses the destination's integer width for
each instance of a generic function or method. A field assignment or array
element assignment in an instance such as `Slot<int>` can now retain values
that were truncated when the interpreter also ran an instance such as
`Slot<u8>`. This can change values computed in `#` expressions even when
the source compiles on both versions.

Regenerate any affected checked-in output, review snapshots of the generated
values, and check whether workarounds for the old truncation are still needed.

## Update snapshots that include compiler help

Unused imports, missing imports, unused locals, hand-built JSON and TCP
descriptor trust diagnostics now give more specific help. For example, an
unused-local warning explains when to remove the binding and how to keep
evaluating its initializer with an underscore-prefixed name.

Update exact-text assertions for those messages. Build log parsers can use
the same diagnostic codes, and the missing-import diagnostic still carries
the suggested `help: add: import "…"` line when an import is available.
