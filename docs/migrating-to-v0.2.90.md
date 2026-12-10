# Migrating to v0.2.90

If you are upgrading from v0.2.88 or earlier, also read the
[v0.2.89 migration guide](migrating-to-v0.2.89.md).

## Assertion failures include a source location

Direct calls to `expect` and `expectEqual` from `abla/test` include the
caller's file and one-based line number in the failure message. For
example, `FAIL addition: expected 3, got 2` becomes
`FAIL tests/math.ab:5: addition: expected 3, got 2`. Update output
snapshots or log parsers that match the old format. Calls through function
values can still omit the location, so parsers that accept both forms
should treat that prefix as optional.

Existing calls still compile. Labels are now optional, and the check totals
and exit status work as before. See the [testing guide](stdlib/testing.md).

## Page-main reserves a maintenance stack

Rebuild custom page-main modules with the matching generated launcher.
The linker reserves one extra stack for the collector's maintenance worker.
If a v0.2.89 module was already near the 64 MiB reservation limit, reduce
`wasmThreadStackSlots` or `wasmThreadStackBytes` in the manifest until
the full reservation fits. The maintenance worker has its own slot outside
the configured child job pool.

If your engine relied on a collection during guest global initialization,
move the call to an export invoked after preparation. In page-main mode
collection requests during global initialization return zero. See the
[page-main embedding guide](wasm-threads.md#embed-a-freestanding-module-on-the-page).
